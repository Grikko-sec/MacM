import AppKit
import MacMCore
import Observation
import UserNotifications

/// 두 패널을 놓는 방식. 좌우(가로)나 위아래(세로).
enum PanelLayout: String {
    case sideBySide, stacked
}

enum ViewMode: String {
    case list, icons
}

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
    /// 탭마다의 상태. 선택된 탭의 최신 상태는 `state`에 있고, 이 배열의 같은 자리는 탭을 바꿀 때 갱신한다.
    private(set) var tabs: [PanelState] = []
    private(set) var selectedTab = 0
    nonisolated static let maxTabs = 5
    /// 목록 보기·아이콘 보기. 패널마다 기억한다.
    var viewMode: ViewMode = .list {
        didSet { UserDefaults.standard.set(viewMode.rawValue, forKey: defaultsKey + "View") }
    }
    /// 현재 폴더가 있는 볼륨의 남은 공간.
    private(set) var freeSpace: Int64?
    /// 마지막 폴더를 기억하는 키. 다음 실행 때 이 폴더에서 시작한다.
    @ObservationIgnored private let defaultsKey: String
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var watchedPath: String?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var sizeCancel: CancellationFlag?
    /// 다른 폴더로 옮겨 갈 때마다 부른다(최근 폴더 기록).
    @ObservationIgnored var onVisit: ((URL) -> Void)?

    init(defaultsKey: String) {
        self.defaultsKey = defaultsKey
        // 시작 폴더: 실행 인자(-leftFolder 경로) → 설정에서 지정한 폴더 → 지난번 폴더 → 홈. 사라진 폴더는 건너뛴다.
        let defaults = UserDefaults.standard
        let candidates = [
            defaults.volatileDomain(forName: UserDefaults.argumentDomain)[defaultsKey] as? String,
            defaults.string(forKey: Self.startKey(defaultsKey)),
            defaults.string(forKey: defaultsKey),
        ]
        let folder = candidates.compactMap { $0 }.filter { !$0.isEmpty }
            .map { URL(filePath: $0, directoryHint: .isDirectory) }
            .first { FileSystem.isDirectory($0.resolvingSymlinksInPath()) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        state = PanelState(folder: folder)
        viewMode = ViewMode(rawValue: defaults.string(forKey: defaultsKey + "View") ?? "") ?? .list
        // 지난번 탭들. 선택된 탭은 위에서 정한 폴더로 연다.
        let savedTabs = (defaults.stringArray(forKey: defaultsKey + "Tabs") ?? [])
            .map { URL(filePath: $0, directoryHint: .isDirectory) }
            .filter { FileSystem.isDirectory($0.resolvingSymlinksInPath()) }
            .prefix(Self.maxTabs)
        tabs = savedTabs.map { PanelState(folder: $0) }
        selectedTab = min(defaults.integer(forKey: defaultsKey + "Tab"), max(0, tabs.count - 1))
        if tabs.isEmpty { tabs = [state] } else { tabs[selectedTab] = state }
        navigate(.reload)
    }

    /// 설정 → 일반의 시작 폴더 키. 값이 없거나 비어 있으면 마지막으로 본 폴더에서 시작한다.
    static func startKey(_ defaultsKey: String) -> String { defaultsKey + "Start" }

    /// 탭 제목에 쓸 폴더 이름. 선택된 탭은 현재 상태를 쓴다.
    func tabFolder(_ index: Int) -> URL { index == selectedTab ? state.folder : tabs[index].folder }

    func newTab() -> Bool {
        guard tabs.count < Self.maxTabs else { return false }
        tabs[selectedTab] = state
        tabs.insert(PanelState(folder: state.folder), at: selectedTab + 1)
        select(tab: selectedTab + 1, saving: false)
        return true
    }

    func closeTab(_ index: Int? = nil) -> Bool {
        let index = index ?? selectedTab
        guard tabs.count > 1, tabs.indices.contains(index) else { return false }
        tabs[selectedTab] = state
        tabs.remove(at: index)
        // 앞쪽 탭을 닫으면 번호가 당겨지고, 선택된 탭을 닫으면 그 자리(끝이면 앞) 탭으로 간다.
        let next = index < selectedTab ? selectedTab - 1 : min(selectedTab, tabs.count - 1)
        select(tab: next, saving: false)
        return true
    }

    func select(tab index: Int, saving: Bool = true) {
        guard tabs.indices.contains(index) else { return }
        if saving, tabs.indices.contains(selectedTab) { tabs[selectedTab] = state }
        selectedTab = index
        state = tabs[index]
        isFilterVisible = false
        saveTabs()
        navigate(.reload)
    }

    /// 즐겨찾기를 열 탭으로 간다. 그 번호의 탭이 없으면 빈 탭을 늘려 만든다(최대 5개).
    func showTab(_ index: Int) {
        let index = min(index, Self.maxTabs - 1)
        while tabs.count <= index { tabs.append(PanelState(folder: state.folder)) }
        if index != selectedTab { select(tab: index) }
    }

    func cycleTab(by step: Int) -> Bool {
        guard tabs.count > 1 else { return false }
        select(tab: (selectedTab + step + tabs.count) % tabs.count)
        return true
    }

    private func saveTabs() {
        var folders = tabs.map(\.folder.path)
        if folders.indices.contains(selectedTab) { folders[selectedTab] = state.folder.path }
        UserDefaults.standard.set(folders, forKey: defaultsKey + "Tabs")
        UserDefaults.standard.set(selectedTab, forKey: defaultsKey + "Tab")
        UserDefaults.standard.set(state.folder.path, forKey: defaultsKey)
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
                saveTabs()
                onVisit?(state.folder)
            }
            watch(state.folder)
            updateFreeSpace()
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
            if folder.lastPathComponent == ".Trash" {
                return "휴지통을 보려면 설정 → 권한에서 ‘전체 디스크 접근’을 켜세요."
            }
            return "‘\(name)’ 폴더를 열 권한이 없습니다."
        }
        return "‘\(name)’ 폴더를 열 수 없습니다. \(nsError.localizedDescription)"
    }

    private func updateFreeSpace() {
        let folder = state.folder
        Task {
            let space = await Task.detached {
                (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                    .volumeAvailableCapacityForImportantUsage
            }.value
            if state.folder == folder { freeSpace = space }
        }
    }

    /// 폴더 크기를 하나씩 계산해 목록에 채운다. 다른 폴더로 가면 그만둔다.
    func calculateSizes(_ folders: [FileItem]) {
        sizeCancel?.cancel()
        let cancel = CancellationFlag()
        sizeCancel = cancel
        let parent = state.folder
        Task {
            for item in folders {
                let url = item.url
                let size = await Task.detached(priority: .utility) { FolderSize.measure(url, cancel: cancel) }.value
                guard let size, !cancel.isCancelled, state.folder == parent else { return }
                state.setFolderSize(size, for: item.id)
            }
        }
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
    func clearCursor() { state.clearCursor() }
    func setMarks(_ ids: Set<FileItem.ID>) { state.setMarks(ids) }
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
    case batchRename([FileItem])
    case info(FileItem)
    case connectServer

    var id: String {
        switch self {
        case .connectServer: "connectServer"
        case .batchRename: "batchRename"
        case .info: "info"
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
    /// 파일 작업 실행 취소. 목록이 포커스를 가지면 편집 메뉴의 실행 취소·실행 복귀가 이것을 쓴다.
    let undoManager = UndoManager()
    /// 연결된 볼륨(외장 디스크·NAS). 연결·해제 알림 때 다시 읽는다.
    private(set) var volumes: [URL] = []
    /// 사이드바 ‘위치’: iCloud Drive, 클라우드 저장소, 외장·네트워크 볼륨, 휴지통.
    private(set) var locations: [SidebarLocation] = []
    var dialog: Dialog?
    /// 이름·필터·시트에서 글자를 입력하는 중. 이때는 ⌘⌫ 같은 파일 명령 메뉴를 꺼서 글자 편집 키로 쓰게 한다.
    var isEditingText = false
    var commandsEnabled: Bool { dialog == nil && !isEditingText }

    /// 왼쪽 사이드바(즐겨찾기·볼륨).
    var showsSidebar = UserDefaults.standard.object(forKey: "showsSidebar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsSidebar, forKey: "showsSidebar") }
    }

    var layout = PanelLayout(rawValue: UserDefaults.standard.string(forKey: "panelLayout") ?? "") ?? .sideBySide {
        didSet { UserDefaults.standard.set(layout.rawValue, forKey: "panelLayout") }
    }

    static let fontRange: ClosedRange<Double> = 12...20
    static let defaultFontSize: Double = 15
    var fontSize: Double = UserDefaults.standard.object(forKey: "fontSize") as? Double ?? Workspace.defaultFontSize {
        didSet { UserDefaults.standard.set(fontSize, forKey: "fontSize") }
    }
    /// 왼쪽 사이드바 글자 크기. 목록 글자 크기(⌘+ / ⌘−)와 따로 정한다.
    var sidebarFontSize: Double = UserDefaults.standard.object(forKey: "sidebarFontSize") as? Double ?? 14 {
        didSet { UserDefaults.standard.set(sidebarFontSize, forKey: "sidebarFontSize") }
    }

    /// 메뉴에서 온 명령을 활성 패널에 넘기는 통로. 패널 화면이 등록한다.
    @ObservationIgnored var handlers: [Side: (Command) -> Bool] = [:]
    @ObservationIgnored private var activationObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var volumeObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private var askedNotificationPermission = false
    var activeSide: Side = .left
    /// 최근에 연 폴더(두 패널 함께, 새것부터). 이동 메뉴와 뒤로 버튼 우클릭에서 보인다.
    private(set) var recentFolders: [URL] = (UserDefaults.standard.stringArray(forKey: "recentFolders") ?? [])
        .map { URL(filePath: $0, directoryHint: .isDirectory) }
    private(set) var notice: String?
    private var noticeToken = 0

    init() {
        // 시작 폴더는 실행 인자(-leftFolder 경로 -rightFolder 경로)나 지난번 폴더. 기본은 홈.
        left = PanelModel(defaultsKey: "leftFolder")
        right = PanelModel(defaultsKey: "rightFolder")
        queue.onFinish = { [weak self] request, report in self?.operationFinished(request, report) }
        undoManager.levelsOfUndo = 50
        left.onVisit = { [weak self] in self?.noteVisit($0) }
        right.onVisit = { [weak self] in self?.noteVisit($0) }
        reloadVolumes()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            volumeObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadVolumes() }
            })
        }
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

    /// 반대편 패널을 이 패널의 폴더로 연다.
    func syncOtherPanel(from side: Side) {
        panel(side.other).navigate(.open, to: panel(side).state.folder)
    }

    /// 왼쪽·오른쪽 패널의 폴더를 서로 바꾼다. 활성 패널은 그대로 둔다.
    func swapPanels() {
        let leftFolder = left.state.folder, rightFolder = right.state.folder
        guard leftFolder.path != rightFolder.path else { return }
        left.navigate(.open, to: rightFolder)
        right.navigate(.open, to: leftFolder)
    }

    private func noteVisit(_ folder: URL) {
        let paths = RecentFolders.adding(folder.path, to: recentFolders.map(\.path))
        recentFolders = paths.map { URL(filePath: $0, directoryHint: .isDirectory) }
        UserDefaults.standard.set(paths, forKey: "recentFolders")
    }

    func clearRecentFolders() {
        recentFolders = []
        UserDefaults.standard.removeObject(forKey: "recentFolders")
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
        var items = panel.state.targets
        if kind == .extract {
            items = items.filter { Archive.canExtract($0.url) }
            guard !items.isEmpty else {
                NSSound.beep()
                show("풀 수 있는 압축 파일(zip, tar, gz 등)을 고르세요.")
                return
            }
        }
        let usesOtherPanel = [.copy, .move, .compress, .extract].contains(kind)
        let destination = usesOtherPanel ? self.panel(side.other).state.folder : nil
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
        case .trash, .compress, .extract: enqueue(draft)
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

    private func operationFinished(_ request: OperationRequest, _ report: OperationReport) {
        left.refresh()
        right.refresh()
        if let undo = ReversibleChange.undoing(request.kind, report: report) { record(undo) }
        if !NSApp.isActive { notify(title: queue.entries.first { $0.id == request.id }?.title ?? request.kind.verb, report) }
        if let reason = report.stopReason {
            show(reason.message)
        } else if report.failedCount > 0 {
            show("일부 항목을 처리하지 못했습니다: \(report.summary). 툴바의 작업 목록에서 확인하세요.")
        }
    }

    // MARK: 실행 취소

    /// 이미 한 변경을 되돌릴 수 있게 등록한다. 실행 취소 중에 등록하면 실행 복귀가 된다.
    func record(_ undo: ReversibleChange) {
        guard !undo.isEmpty else { return }
        undoManager.registerUndo(withTarget: self) { workspace in
            MainActor.assumeIsolated { workspace.apply(undo) }
        }
        undoManager.setActionName(undo.name)
    }

    /// 변경을 실행하고 되돌리는 변경을 등록한다(실행 취소·실행 복귀·일괄 이름 변경).
    func apply(_ change: ReversibleChange) {
        let (inverse, failures) = change.apply()
        record(inverse)
        left.refresh()
        right.refresh()
        if !failures.isEmpty {
            NSSound.beep()
            show(failures.count == 1 ? failures[0] : "\(failures.count)개 항목을 처리하지 못했습니다: \(failures[0])")
        }
    }

    // MARK: 즐겨찾기

    /// 즐겨찾기에 넣을 폴더: 고른(커서·표시) 폴더가 있으면 그 폴더들, 없으면 패널의 현재 폴더.
    func favoriteCandidates(_ side: Side) -> (folders: [URL], selected: Bool) {
        let state = panel(side).state
        let folders = state.targets.filter(\.isFolder).map(\.url)
        return folders.isEmpty ? ([state.folder], false) : (folders, true)
    }

    /// 지금 이 패널에서 보고 있는 탭. 즐겨찾기를 넣을 때 함께 저장한다.
    func place(_ side: Side) -> FavoritePlace { FavoritePlace(side: side, tab: panel(side).selectedTab) }

    /// 즐겨찾기를 연다. 넣을 때의 패널·탭이 있으면 그 탭에서, 없으면(예전·Finder에서 가져온 것) side 패널의 지금 탭에서.
    func openFavorite(_ folder: URL, side: Side? = nil) {
        guard let place = favorites.places[folder.path] else {
            go(to: folder, side: side)
            return
        }
        panel(place.side).showTab(place.tab)
        go(to: folder, side: place.side)
    }

    /// 모두 즐겨찾기에 있으면 빼고, 아니면 없는 것을 넣는다. 넣을 때 지금 패널·탭을 함께 저장한다.
    func toggleFavorites(from side: Side) {
        let (folders, _) = favoriteCandidates(side)
        let remove = folders.allSatisfy(favorites.contains)
        for folder in folders where favorites.contains(folder) == remove { favorites.toggle(folder, place: place(side)) }
        let subject = folders.count == 1 ? "‘\(FavoritesStore.name(for: folders[0]))’" : "폴더 \(folders.count)개"
        show(remove ? "\(subject)을(를) 즐겨찾기에서 뺐습니다." : "\(subject)을(를) 즐겨찾기에 추가했습니다.")
    }

    // MARK: 비교·볼륨·터미널

    /// 두 패널에서 한쪽에만 있거나 더 새로운 항목을 표시한다.
    func compareFolders() {
        let marks = FolderCompare.differences(left.state.visible, right.state.visible)
        left.setMarks(marks.left)
        right.setMarks(marks.right)
        show(marks.left.isEmpty && marks.right.isEmpty
            ? "두 폴더의 항목이 같습니다(같은 이름 폴더의 내용은 비교하지 않습니다)."
            : "다른 항목을 표시했습니다: 왼쪽 \(marks.left.count)개 · 오른쪽 \(marks.right.count)개")
    }

    private func reloadVolumes() {
        volumes = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeLocalizedNameKey], options: [.skipHiddenVolumes]) ?? []
        locations = SidebarLocation.load(volumes: volumes)
    }

    /// 사이드바 ‘위치’에서 숨기거나(경로), nil이면 숨긴 것을 모두 되살린다.
    func hideLocation(_ url: URL?) {
        var hidden = UserDefaults.standard.stringArray(forKey: SidebarLocation.hiddenKey) ?? []
        if let url { hidden.append(url.path) } else { hidden = [] }
        UserDefaults.standard.set(hidden, forKey: SidebarLocation.hiddenKey)
        reloadVolumes()
    }

    /// 사이드바 AirDrop: 고른 항목을 AirDrop으로 보낸다.
    func airDrop(from side: Side) {
        let urls = panel(side).state.targets.map(\.url)
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else {
            NSSound.beep()
            show("AirDrop으로 보낼 항목을 목록에서 고르세요.")
            return
        }
        service.perform(withItems: urls)
    }

    /// 패널 폴더가 있는 볼륨을 꺼낸다. 그 볼륨을 보던 패널은 홈으로 옮긴다.
    func eject(from side: Side) {
        let folder = panel(side).state.folder
        let values = try? folder.resourceValues(forKeys: [.volumeURLKey, .volumeIsRootFileSystemKey, .volumeLocalizedNameKey])
        guard let volume = values?.volume, values?.volumeIsRootFileSystem != true else {
            NSSound.beep()
            show("시동 디스크는 꺼낼 수 없습니다.")
            return
        }
        let name = values?.volumeLocalizedName ?? volume.lastPathComponent
        for model in [left, right] where model.state.folder.path.hasPrefix(volume.path) {
            model.navigate(.open, to: FileManager.default.homeDirectoryForCurrentUser)
        }
        show("‘\(name)’을(를) 꺼내는 중…")
        Task {
            let error = await Task.detached { () -> String? in
                do {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let error {
                NSSound.beep()
                show("‘\(name)’을(를) 꺼내지 못했습니다. 사용 중인 앱이 있는지 확인하세요. \(error)")
            } else {
                show("‘\(name)’을(를) 꺼냈습니다.")
            }
        }
    }

    func openTerminal(at folder: URL) {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.open([folder], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: 완료 알림

    /// 다른 앱을 쓰는 동안 작업이 끝나면 알림 센터로 알린다. 처음 한 번 권한을 묻는다.
    private func notify(title: String, _ report: OperationReport) {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = report.stopReason == nil && report.failedCount == 0 ? "작업을 마쳤습니다" : "작업에 문제가 있었습니다"
        content.body = "\(title) · \(report.summary)"
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        let ask = !askedNotificationPermission
        askedNotificationPermission = true
        Task {
            if ask, (try? await center.requestAuthorization(options: [.alert, .sound])) != true { return }
            try? await center.add(request)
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
    /// 즐겨찾기마다 열 패널·탭(경로 → 자리). 없으면 누를 때 보고 있는 탭에서 연다.
    private(set) var places: [String: FavoritePlace] = [:]
    private let key = "favorites"
    private let placesKey = "favoritePlaces"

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
        let savedPlaces = UserDefaults.standard.dictionary(forKey: placesKey) as? [String: String] ?? [:]
        places = savedPlaces.compactMapValues(FavoritePlace.init(text:))
        // Finder 사이드바 즐겨찾기를 한 번 가져와 Finder와 같은 순서로 맞춘다.
        // 그 파일은 ‘전체 디스크 접근’이 있어야 읽히므로, 읽힐 때까지 실행할 때마다 다시 시도한다.
        if !UserDefaults.standard.bool(forKey: "importedFinderFavorites"), importFinderFavorites() > 0 {
            UserDefaults.standard.set(true, forKey: "importedFinderFavorites")
        }
    }

    /// Finder 즐겨찾기를 앞에 Finder 순서대로 두고, MacM에만 있던 항목은 뒤에 남긴다. 가져온 개수를 돌려준다.
    @discardableResult
    func importFinderFavorites() -> Int {
        let finder = Self.finderFavorites()
        guard !finder.isEmpty else { return 0 }
        let extras = folders.filter { folder in !finder.contains { $0.path == folder.path } }
        folders = finder + extras
        save()
        return finder.count
    }

    /// Finder 사이드바 즐겨찾기 폴더(~/Library/Application Support/com.apple.sharedfilelist). AirDrop 같은 특수 항목은 뺀다.
    static func finderFavorites() -> [URL] {
        guard let items = finderSidebarItems("FavoriteItems") else { return [] }
        return items.compactMap { item in
                let custom = item["CustomItemProperties"] as? [String: Any] ?? [:]
                if custom["com.apple.LSSharedFileList.SpecialItemIdentifier"] != nil { return nil }
                if custom["com.apple.LSSharedFileList.ItemIsHidden"] as? Bool == true { return nil }
                guard let bookmark = item["Bookmark"] as? Data else { return nil }
                var stale = false
                return try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale)
        }
    }

    /// Finder 사이드바 목록 파일(FavoriteItems, FavoriteVolumes)의 항목. ‘전체 디스크 접근’이 없으면 nil.
    nonisolated static func finderSidebarItems(_ list: String) -> [[String: Any]]? {
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/com.apple.sharedfilelist")
        for ext in ["sfl4", "sfl3"] {
            guard let data = try? Data(contentsOf: folder.appending(path: "com.apple.LSSharedFileList.\(list).\(ext)")),
                let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data)
            else { continue }
            unarchiver.requiresSecureCoding = false
            if let root = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? [String: Any],
                let items = root["items"] as? [[String: Any]]
            {
                return items
            }
        }
        return nil
    }

    func contains(_ folder: URL) -> Bool { folders.contains { $0.path == folder.path } }

    static func isHome(_ folder: URL) -> Bool {
        folder.standardizedFileURL.path == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    }

    /// 즐겨찾기·볼륨 아이콘. Finder 사이드바처럼 기호를 쓴다.
    /// 폴더의 실제 아이콘을 읽으면 데스크탑·문서·다운로드 접근 권한을 묻는 창이 뜨므로 디스크를 읽지 않는다.
    static func symbol(for folder: URL) -> String {
        if isHome(folder) { return "house" }
        let fm = FileManager.default
        let known: [(FileManager.SearchPathDirectory, String)] = [
            (.desktopDirectory, "menubar.dock.rectangle"), (.documentDirectory, "doc"),
            (.downloadsDirectory, "arrow.down.circle"), (.picturesDirectory, "photo"),
            (.musicDirectory, "music.note"), (.moviesDirectory, "film"),
        ]
        for (directory, symbol) in known where fm.urls(for: directory, in: .userDomainMask).first?.path == folder.path {
            return symbol
        }
        if folder.path == "/Applications" { return "a.square" }
        if folder.path == "/" { return "internaldrive" }
        if folder.path.hasPrefix("/Volumes/"), folder.deletingLastPathComponent().path == "/Volumes" { return "externaldrive" }
        return "folder"
    }

    /// 즐겨찾기에 보일 이름. 홈 폴더는 계정 이름 대신 ‘홈’.
    static func name(for folder: URL) -> String {
        isHome(folder) ? "홈" : FileManager.default.displayName(atPath: folder.path)
    }

    /// 있으면 빼고 없으면 넣는다. 넣었으면 true.
    @discardableResult
    func toggle(_ folder: URL, place: FavoritePlace? = nil) -> Bool {
        let added = !contains(folder)
        if added { folders.append(folder) } else { folders.removeAll { $0.path == folder.path } }
        places[folder.path] = added ? place : nil
        save()
        return added
    }

    /// 즐겨찾기를 열 패널·탭을 바꾼다. nil이면 지정을 없앤다(누를 때 보고 있는 탭에서 열림).
    func setPlace(_ place: FavoritePlace?, for folder: URL) {
        places[folder.path] = place
        save()
    }

    /// 사이드바에 끌어다 놓은 폴더를 그 자리에 넣는다. 이미 있으면 그 자리로 옮긴다.
    func insert(_ folder: URL, at index: Int, place: FavoritePlace) {
        let position = folders.firstIndex { $0.path == folder.path }
        if let position { folders.remove(at: position) } else { places[folder.path] = place }
        let target = position.map { $0 < index ? index - 1 : index } ?? index
        folders.insert(folder, at: min(max(target, 0), folders.count))
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        folders.move(fromOffsets: source, toOffset: destination)
        save()
    }

    private func save() {
        UserDefaults.standard.set(folders.compactMap { try? $0.bookmarkData() }, forKey: key)
        let paths = Set(folders.map(\.path))
        places = places.filter { paths.contains($0.key) }
        UserDefaults.standard.set(places.mapValues(\.text), forKey: placesKey)
    }
}

/// 즐겨찾기를 열 자리: 왼쪽·오른쪽 패널과 탭 번호(0부터). 저장은 "left:1" 꼴.
struct FavoritePlace: Equatable {
    let side: Side
    let tab: Int

    var text: String { "\(side == .left ? "left" : "right"):\(tab)" }
    /// 사이드바·메뉴에 보일 꼴: ‘왼쪽 2’.
    var label: String { "\(side == .left ? "왼쪽" : "오른쪽") \(tab + 1)" }

    init(side: Side, tab: Int) {
        self.side = side
        self.tab = tab
    }

    init?(text: String) {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let tab = Int(parts[1]), (0..<PanelModel.maxTabs).contains(tab) else { return nil }
        switch parts[0] {
        case "left": side = .left
        case "right": side = .right
        default: return nil
        }
        self.tab = tab
    }
}

/// 사이드바 ‘위치’ 항목. Finder처럼 iCloud Drive, 클라우드 저장소, 외장·네트워크 볼륨, 휴지통 순서.
struct SidebarLocation: Hashable {
    let url: URL
    let name: String
    let symbol: String
    static let hiddenKey = "hiddenLocations"

    static func load(volumes: [URL]) -> [SidebarLocation] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var result: [SidebarLocation] = []
        let iCloud = home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs")
        // iCloud Drive 폴더를 실행 때 건드리면 권한 창이 뜨거나 멈출 수 있어, 로그인 여부만 본다.
        if fm.ubiquityIdentityToken != nil { result.append(.init(url: iCloud, name: "iCloud Drive", symbol: "icloud")) }

        // 클라우드 저장소(구글 드라이브, 원드라이브, 시놀로지 드라이브 등). 폴더 이름은 ‘공급자-계정’ 꼴이다.
        let cloud = home.appending(path: "Library/CloudStorage")
        // Finder 목록을 읽을 수 있으면(전체 디스크 접근) Finder가 보여 주는 것만: 목록에 있고 숨김 표시가 없는 것.
        let shown: Set<String>? = FavoritesStore.finderSidebarItems("FavoriteVolumes").map { items in
            Set(items.compactMap { item in
                let custom = item["CustomItemProperties"] as? [String: Any] ?? [:]
                guard custom["com.apple.finder.kLSSharedFileListItemIsFileProviderHidden"] == nil,
                    let bookmark = item["Bookmark"] as? Data
                else { return nil }
                return URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: bookmark)?.path
            })
        }
        let entries = ((try? fm.contentsOfDirectory(at: cloud, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") && shown?.contains($0.path) != false }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let providers = entries.map { providerName($0.lastPathComponent).provider }
        for (entry, provider) in zip(entries, providers) {
            let account = providerName(entry.lastPathComponent).account
            // 같은 공급자가 여럿이면 계정을 붙여 구분한다(Finder의 ‘OneDrive - 회사’처럼).
            let name = providers.filter { $0 == provider }.count > 1 && !account.isEmpty ? "\(provider) - \(account)" : provider
            result.append(.init(url: entry, name: name, symbol: "cloud"))
        }

        for volume in volumes where volume.path != "/" {
            let values = try? volume.resourceValues(forKeys: [.volumeLocalizedNameKey, .volumeIsLocalKey])
            result.append(.init(
                url: volume, name: values?.volumeLocalizedName ?? volume.lastPathComponent,
                symbol: values?.volumeIsLocal == false ? "network" : "externaldrive"))
        }
        result.append(.init(url: home.appending(path: ".Trash"), name: "휴지통", symbol: "trash"))
        let hidden = Set(UserDefaults.standard.stringArray(forKey: hiddenKey) ?? [])
        return result.filter { !hidden.contains($0.url.path) }
    }

    /// ‘GoogleDrive-계정’ → (‘Google Drive’, ‘계정’)
    static func providerName(_ folderName: String) -> (provider: String, account: String) {
        let parts = folderName.split(separator: "-", maxSplits: 1).map(String.init)
        let known = ["GoogleDrive": "Google Drive", "OneDrive": "OneDrive", "SynologyDrive": "SynologyDrive", "Dropbox": "Dropbox", "Box": "Box"]
        let provider = known[parts[0]] ?? parts[0]
        return (provider, parts.count > 1 ? parts[1] : "")
    }
}
