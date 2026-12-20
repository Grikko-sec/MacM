import AppKit
import DukanCore
import Observation

enum Side {
    case left, right
    var other: Side { self == .left ? .right : .left }
}

@MainActor @Observable
final class PanelModel {
    private(set) var state: PanelState
    private(set) var errorMessage: String?
    /// 300ms 이상 걸리는 탐색만 ‘불러오는 중’으로 보여 줘서 로컬 이동 때 깜박이지 않게 한다.
    private(set) var isSlowLoading = false
    var isFilterVisible = false

    init(folder: URL) {
        state = PanelState(folder: folder)
        navigate(.reload)
    }

    var displayName: String { FileManager.default.displayName(atPath: state.folder.path) }

    func navigate(_ kind: PanelState.NavigationKind, to target: URL? = nil, select: FileItem.ID? = nil) {
        guard let request = state.begin(kind, to: target, select: select) else {
            NSSound.beep()
            return
        }
        let folder = request.folder
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result(catching: { try DirectoryReader.read(folder) })
            }.value
            finish(request, result)
        }
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            if state.pending == request { isSlowLoading = true }
        }
    }

    private func finish(_ request: PanelState.Request, _ result: Result<[FileItem], any Error>) {
        switch result {
        case .success(let items):
            guard state.complete(request, items: items) else { return }
            errorMessage = nil
            if request.kind != .reload { isFilterVisible = false }
        case .failure(let error):
            guard state.fail(request) else { return }
            errorMessage = Self.message(for: error, folder: request.folder)
        }
        isSlowLoading = false
    }

    private static func message(for error: any Error, folder: URL) -> String {
        let name = FileManager.default.displayName(atPath: folder.path)
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileReadNoPermissionError {
            return "‘\(name)’ 폴더를 열 권한이 없습니다."
        }
        return "‘\(name)’ 폴더를 열 수 없습니다. \(nsError.localizedDescription)"
    }

    /// 파일 작업 뒤 다시 읽는다. 사용자가 다른 폴더로 이동 중이면 그 결과를 기다린다.
    func refresh(select: FileItem.ID? = nil) {
        guard !state.isLoading else { return }
        navigate(.reload, select: select)
    }

    func setCursor(_ id: FileItem.ID) { state.setCursor(id) }
    func clearMarks() { state.clearMarks() }
    func toggleMarkAndAdvance() { state.toggleMarkAndAdvance() }
    func toggleHidden() { state.toggleHidden() }
    func setFilter(_ text: String) { state.setFilter(text) }

    /// Esc: 필터 → 표시 순서로 한 단계씩 해제한다. 해제할 것이 없으면 false.
    func escape() -> Bool {
        if isFilterVisible || !state.filter.isEmpty {
            state.setFilter("")
            isFilterVisible = false
            return true
        }
        if !state.marked.isEmpty {
            state.clearMarks()
            return true
        }
        return false
    }
}

/// 작업 요청을 시트에 넘기기 위한 초안. 대상과 목적지는 요청 시점에 고정한다.
struct OperationDraft {
    let kind: OperationKind
    let items: [FileItem]
    let destination: URL?
    let hiddenCount: Int
    let sourceSide: Side

    var sources: [URL] { items.map(\.url) }

    func with(kind: OperationKind) -> OperationDraft {
        OperationDraft(kind: kind, items: items, destination: destination, hiddenCount: hiddenCount, sourceSide: sourceSide)
    }

    var title: String {
        let first = items.first.map { "‘\($0.name)’" } ?? ""
        let subject = items.count > 1 ? "\(first) 외 \(items.count - 1)개" : first
        if let destination {
            return "\(subject) \(kind.verb) → \(FileManager.default.displayName(atPath: destination.path))"
        }
        return "\(subject) \(kind.verb)"
    }
}

enum Dialog: Identifiable {
    case confirm(OperationDraft)
    case conflicts(OperationDraft, [Conflict])
    case crossVolume(OperationDraft)
    case deleteConfirm(OperationDraft)

    var id: String {
        switch self {
        case .confirm: "confirm"
        case .conflicts: "conflicts"
        case .crossVolume: "crossVolume"
        case .deleteConfirm: "deleteConfirm"
        }
    }
}

@MainActor @Observable
final class Workspace {
    let left: PanelModel
    let right: PanelModel
    let queue = OperationQueueStore()
    var dialog: Dialog?
    var activeSide: Side = .left
    private(set) var notice: String?
    private var noticeToken = 0

    init() {
        // 시작 폴더는 실행 인자(-leftFolder 경로 -rightFolder 경로)로 바꿀 수 있다. 기본은 홈.
        let home = FileManager.default.homeDirectoryForCurrentUser
        func folder(_ key: String) -> URL {
            UserDefaults.standard.string(forKey: key).map { URL(filePath: $0, directoryHint: .isDirectory) } ?? home
        }
        left = PanelModel(folder: folder("leftFolder"))
        right = PanelModel(folder: folder("rightFolder"))
        queue.onFinish = { [weak self] _, report in self?.operationFinished(report) }
    }

    func panel(_ side: Side) -> PanelModel { side == .left ? left : right }
    var active: PanelModel { panel(activeSide) }
    var inactive: PanelModel { panel(activeSide.other) }

    func toggleActive() { activeSide = activeSide.other }

    // MARK: 파일 작업

    /// 패널의 대상(표시 항목 또는 커서)으로 작업을 요청한다. 복사·이동의 목적지는 반대편 패널이다.
    func request(_ kind: OperationKind, from side: Side) {
        let panel = panel(side)
        let items = panel.state.targets
        let destination = (kind == .copy || kind == .move) ? self.panel(side.other).state.folder : nil
        let draft = OperationDraft(
            kind: kind, items: items, destination: destination,
            hiddenCount: panel.state.marked.isEmpty ? 0 : panel.state.hiddenMarkedCount, sourceSide: side)
        if let problem = OperationCheck.problem(kind: kind, sources: draft.sources, destination: destination) {
            if problem == .crossVolumeMove {
                dialog = .crossVolume(draft)
            } else {
                NSSound.beep()
                show(problem.message)
            }
            return
        }
        switch kind {
        case .trash: enqueue(draft)
        case .deletePermanently: dialog = .deleteConfirm(draft)
        case .copy, .move: dialog = .confirm(draft)
        }
    }

    /// 확인 시트에서 승인한 뒤: 충돌이 있으면 충돌 시트로, 없으면 대기열로.
    func confirm(_ draft: OperationDraft) {
        if let problem = OperationCheck.problem(kind: draft.kind, sources: draft.sources, destination: draft.destination) {
            dialog = nil
            NSSound.beep()
            show(problem.message)
            return
        }
        if let destination = draft.destination {
            let conflicts = OperationCheck.conflicts(sources: draft.sources, destination: destination)
            if !conflicts.isEmpty {
                dialog = .conflicts(draft, conflicts)
                return
            }
        }
        dialog = nil
        enqueue(draft)
    }

    func enqueue(_ draft: OperationDraft, resolutions: [String: ConflictResolution] = [:]) {
        dialog = nil
        queue.enqueue(
            OperationRequest(kind: draft.kind, sources: draft.sources, destination: draft.destination, resolutions: resolutions),
            title: draft.title)
        panel(draft.sourceSide).clearMarks()
    }

    private func operationFinished(_ report: OperationReport) {
        left.refresh()
        right.refresh()
        if let reason = report.stopReason {
            show(reason.message)
        } else if report.failedCount > 0 {
            show("일부 항목을 처리하지 못했습니다: \(report.summary). 툴바의 작업 목록에서 확인하세요.")
        }
    }

    func show(_ text: String) {
        notice = text
        noticeToken += 1
        let token = noticeToken
        Task {
            try? await Task.sleep(for: .seconds(4))
            if noticeToken == token { notice = nil }
        }
    }
}
