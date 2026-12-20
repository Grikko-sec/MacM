import AppKit
import MacMCore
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
    /// 마지막 폴더를 기억하는 키. 다음 실행 때 이 폴더에서 시작한다.
    @ObservationIgnored private let defaultsKey: String
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var watchedPath: String?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    init(defaultsKey: String) {
        self.defaultsKey = defaultsKey
        // 실행 인자(-leftFolder 경로)나 지난번 폴더. 없거나 사라졌으면 홈.
        let saved = UserDefaults.standard.string(forKey: defaultsKey).map { URL(filePath: $0, directoryHint: .isDirectory) }
        let folder = saved.flatMap { FileSystem.isDirectory($0.resolvingSymlinksInPath()) ? $0 : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser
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
            if request.kind != .reload {
                isFilterVisible = false
                UserDefaults.standard.set(state.folder.path, forKey: defaultsKey)
            }
            watch(state.folder)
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

    /// 열린 폴더의 항목이 바뀌면(Finder 등 다른 앱 포함) 0.3초 뒤 다시 읽는다.
    /// 네트워크 볼륨처럼 알림이 오지 않는 곳은 앱이 다시 활성화될 때 새로 고친다.
    private func watch(_ folder: URL) {
        guard folder.path != watchedPath else { return }
        watcher?.cancel()
        watcher = nil
        watchedPath = folder.path
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .delete, .rename, .link], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watcher = source
    }

    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            refresh()
        }
    }

    func setCursor(_ id: FileItem.ID) { state.setCursor(id) }
    func setSort(_ key: SortKey, ascending: Bool) { state.setSort(key, ascending: ascending) }
    func markAllVisible() { state.markAllVisible() }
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
    /// 표시를 해제할 패널. Finder에서 붙여넣은 경우는 nil.
    let sourceSide: Side?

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
    case search(Side)
    case goToPath(Side)

    var id: String {
        switch self {
        case .search: "search"
        case .goToPath: "goToPath"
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
    let favorites = FavoritesStore()
    var dialog: Dialog?
    /// 이름·필터·시트에서 글자를 입력하는 중. 이때는 ⌘⌫ 같은 파일 명령 메뉴를 꺼서 글자 편집 키로 쓰게 한다.
    var isEditingText = false
    var commandsEnabled: Bool { dialog == nil && !isEditingText }

    static let fontRange: ClosedRange<Double> = 12...20
    static let defaultFontSize: Double = 15
    var fontSize: Double = UserDefaults.standard.object(forKey: "fontSize") as? Double ?? Workspace.defaultFontSize {
        didSet { UserDefaults.standard.set(fontSize, forKey: "fontSize") }
    }

    /// 메뉴에서 온 명령을 활성 패널에 넘기는 통로. 패널 화면이 등록한다.
    @ObservationIgnored var handlers: [Side: (Command) -> Bool] = [:]
    @ObservationIgnored private var activationObserver: (any NSObjectProtocol)?
    var activeSide: Side = .left
    private(set) var notice: String?
    private var noticeToken = 0

    init() {
        // 시작 폴더는 실행 인자(-leftFolder 경로 -rightFolder 경로)나 지난번 폴더. 기본은 홈.
        left = PanelModel(defaultsKey: "leftFolder")
        right = PanelModel(defaultsKey: "rightFolder")
        queue.onFinish = { [weak self] _, report in self?.operationFinished(report) }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.left.refresh()
                self?.right.refresh()
            }
        }
    }

    func panel(_ side: Side) -> PanelModel { side == .left ? left : right }
    var active: PanelModel { panel(activeSide) }
    var inactive: PanelModel { panel(activeSide.other) }

    func toggleActive() { activeSide = activeSide.other }

    func perform(_ command: Command) {
        if handlers[activeSide]?(command) != true { NSSound.beep() }
    }

    /// 폴더로 이동하며 항목을 선택한다. side를 주지 않으면 활성 패널.
    func go(to folder: URL, select: FileItem.ID? = nil, side: Side? = nil) {
        let side = side ?? activeSide
        activeSide = side
        panel(side).navigate(.open, to: folder, select: select)
    }

    func adjustFont(by delta: Double) {
        fontSize = min(max(fontSize + delta, Self.fontRange.lowerBound), Self.fontRange.upperBound)
    }

    // MARK: Finder 클립보드

    /// ⌘C: 대상 파일을 Finder와 같은 형식으로 클립보드에 넣는다.
    func copyToPasteboard(from side: Side) -> Bool {
        let urls = panel(side).state.targets.map { $0.url as NSURL }
        guard !urls.isEmpty else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls)
        show("\(urls.count)개 항목을 클립보드에 복사했습니다. 다른 폴더나 Finder에서 붙여넣을 수 있습니다.")
        return true
    }

    static var pasteboardFiles: [URL] {
        (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    /// ⌘V / ⌘⌥V: 클립보드의 파일을 패널의 폴더로 복사하거나 이동한다. 충돌이 있을 때만 묻는다.
    func paste(into side: Side, move: Bool) {
        let urls = Self.pasteboardFiles
        guard !urls.isEmpty else {
            NSSound.beep()
            show("클립보드에 파일이 없습니다.")
            return
        }
        let kind: OperationKind = move ? .move : .copy
        let draft = OperationDraft(
            kind: kind, items: urls.map(DirectoryReader.item(for:)), destination: panel(side).state.folder,
            hiddenCount: 0, sourceSide: nil)
        if let problem = OperationCheck.problem(kind: kind, sources: urls, destination: draft.destination) {
            if problem == .crossVolumeMove {
                dialog = .crossVolume(draft)
            } else {
                NSSound.beep()
                show(problem.message)
            }
            return
        }
        confirm(draft)
    }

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
        if let side = draft.sourceSide { panel(side).clearMarks() }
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

/// 즐겨찾기 폴더. 이름이 바뀌거나 옮겨져도 따라가도록 북마크 데이터로 저장한다.
@MainActor @Observable
final class FavoritesStore {
    private(set) var folders: [URL] = []
    private let key = "favorites"

    init() {
        if let saved = UserDefaults.standard.array(forKey: key) as? [Data] {
            folders = saved.compactMap { data in
                var stale = false
                return try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale)
            }
        } else {
            let fm = FileManager.default
            folders = [fm.homeDirectoryForCurrentUser]
                + [.desktopDirectory, .documentDirectory, .downloadsDirectory].compactMap {
                    fm.urls(for: $0, in: .userDomainMask).first
                }
                + [URL(filePath: "/Applications", directoryHint: .isDirectory)]
        }
    }

    func contains(_ folder: URL) -> Bool { folders.contains { $0.path == folder.path } }

    /// 있으면 빼고 없으면 넣는다. 넣었으면 true.
    @discardableResult
    func toggle(_ folder: URL) -> Bool {
        let added = !contains(folder)
        if added { folders.append(folder) } else { folders.removeAll { $0.path == folder.path } }
        UserDefaults.standard.set(folders.compactMap { try? $0.bookmarkData() }, forKey: key)
        return added
    }
}
