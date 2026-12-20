import MacMCore
import SwiftUI

/// 창에 붙는 시트. Return은 기본 버튼, Esc는 취소.
struct DialogView: View {
    let dialog: Dialog
    let workspace: Workspace

    var body: some View {
        switch dialog {
        case .confirm(let draft):
            ConfirmSheet(draft: draft, onCancel: cancel) { workspace.confirm(draft) }
        case .conflicts(let draft, let conflicts):
            ConflictSheet(draft: draft, conflicts: conflicts, onCancel: cancel) {
                workspace.enqueue(draft, resolutions: $0)
            }
        case .crossVolume(let draft):
            CrossVolumeSheet(draft: draft, onCancel: cancel) { workspace.confirm(draft.with(kind: .copy)) }
        case .deleteConfirm(let draft):
            DeleteSheet(draft: draft, onCancel: cancel) { workspace.enqueue(draft) }
        case .search(let side):
            SearchSheet(workspace: workspace, side: side)
        case .goToPath(let side):
            GoToPathSheet(workspace: workspace, side: side)
        case .batchRename(let items):
            BatchRenameSheet(workspace: workspace, items: items)
        case .connectServer:
            ConnectServerSheet(workspace: workspace)
        case .info(let item):
            InfoSheet(item: item) { workspace.dialog = nil }
        }
    }

    private func cancel() { workspace.dialog = nil }
}

private struct ItemList: View {
    let items: [FileItem]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items) { item in
                    Label(item.name, systemImage: item.isFolder ? "folder" : "doc")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
        .frame(maxHeight: 180)
        .fixedSize(horizontal: false, vertical: true)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct HiddenNote: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Label("필터나 숨김 설정으로 목록에서 가려진 \(count)개가 포함되어 있습니다.", systemImage: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .font(.callout)
        }
    }
}

private struct SheetFrame<Content: View, Buttons: View>: View {
    let title: String
    var message: String?
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            if let message {
                Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            content
            HStack {
                Spacer()
                buttons
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

struct ConfirmSheet: View {
    let draft: OperationDraft
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        SheetFrame(title: "\(draft.items.count)개 항목을 \(draft.kind.verb)합니다") {
            ItemList(items: draft.items)
            if let destination = draft.destination {
                LabeledContent("목적지") {
                    Text(destination.path).lineLimit(1).truncationMode(.head).textSelection(.enabled)
                }
            }
            HiddenNote(count: draft.hiddenCount)
        } buttons: {
            Button("취소", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
            Button(draft.kind.verb, action: onConfirm).keyboardShortcut(.defaultAction)
        }
    }
}

struct ConflictSheet: View {
    let draft: OperationDraft
    let conflicts: [Conflict]
    let onCancel: () -> Void
    let onContinue: ([String: ConflictResolution]) -> Void
    @State private var choices: [String: ConflictResolution] = [:]

    var body: some View {
        SheetFrame(
            title: "목적지에 같은 이름이 \(conflicts.count)개 있습니다",
            message: "항목마다 처리 방법을 고르세요. 폴더는 교체할 수 없습니다."
        ) {
            HStack {
                Text("모두:").foregroundStyle(.secondary)
                Button("건너뛰기") { setAll(.skip) }
                Button("둘 다 유지") { setAll(.keepBoth) }
                Button("파일 교체") { setAll(.replace) }
            }
            .controlSize(.small)
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(conflicts) { conflict in
                        HStack {
                            Label(conflict.source.lastPathComponent, systemImage: conflict.involvesFolder ? "folder" : "doc")
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Picker("", selection: binding(for: conflict)) {
                                Text("건너뛰기").tag(ConflictResolution.skip)
                                Text("둘 다 유지").tag(ConflictResolution.keepBoth)
                                if !conflict.involvesFolder {
                                    Text("교체").tag(ConflictResolution.replace)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 220)
            .fixedSize(horizontal: false, vertical: true)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
        } buttons: {
            Button("취소", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
            Button("계속") { onContinue(choices) }.keyboardShortcut(.defaultAction)
        }
    }

    private func binding(for conflict: Conflict) -> Binding<ConflictResolution> {
        Binding(
            get: { choices[conflict.id] ?? .skip },
            set: { choices[conflict.id] = $0 })
    }

    private func setAll(_ resolution: ConflictResolution) {
        for conflict in conflicts {
            choices[conflict.id] = (resolution == .replace && conflict.involvesFolder) ? .skip : resolution
        }
    }
}

struct CrossVolumeSheet: View {
    let draft: OperationDraft
    let onCancel: () -> Void
    let onCopy: () -> Void

    var body: some View {
        SheetFrame(
            title: "다른 볼륨으로는 이동할 수 없습니다",
            message: "대신 복사할 수 있습니다. 원본은 그대로 남으므로, 복사가 끝난 뒤 확인하고 직접 지우세요."
        ) {
            ItemList(items: draft.items)
        } buttons: {
            Button("취소", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
            Button("대신 복사", action: onCopy).keyboardShortcut(.defaultAction)
        }
    }
}

struct DeleteSheet: View {
    let draft: OperationDraft
    let onCancel: () -> Void
    let onDelete: () -> Void
    /// 첫 키보드 포커스를 취소에 둔다. Space로 바로 삭제되지 않게 한다.
    @FocusState private var cancelFocused: Bool

    var body: some View {
        SheetFrame(
            title: "\(draft.items.count)개 항목을 영구 삭제합니다",
            message: "휴지통을 거치지 않으며 되돌릴 수 없습니다."
        ) {
            ItemList(items: draft.items)
            HiddenNote(count: draft.hiddenCount)
        } buttons: {
            Button("영구 삭제", role: .destructive, action: onDelete)
            // Return을 눌러도 취소된다.
            Button("취소", role: .cancel, action: onCancel)
                .keyboardShortcut(.defaultAction)
                .focused($cancelFocused)
        }
        .defaultFocus($cancelFocused, true)
        .onAppear { cancelFocused = true }
        .onExitCommand(perform: onCancel)
    }
}

// MARK: - 작업 대기열

struct QueueButton: View {
    let queue: OperationQueueStore
    @State private var isShowingList = false

    var body: some View {
        Button {
            isShowingList.toggle()
        } label: {
            if let running = queue.running {
                ProgressView(value: running.progress.fraction)
                    .progressViewStyle(.circular)
                    .controlSize(.small)
            } else {
                Image(systemName: queue.hasProblems ? "exclamationmark.circle" : "checkmark.circle")
            }
        }
        .help("작업 목록")
        .popover(isPresented: $isShowingList, arrowEdge: .bottom) {
            QueueList(queue: queue)
        }
    }
}

private struct QueueList: View {
    let queue: OperationQueueStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(queue.entries.reversed()) { entry in
                QueueRow(entry: entry, isRunning: entry.id == queue.runningID) { queue.cancel(entry.id) }
                Divider()
            }
            HStack {
                Spacer()
                Button("완료된 작업 지우기") { queue.clearFinished() }
                    .disabled(!queue.hasFinished)
            }
        }
        .padding(14)
        .frame(width: 380)
    }
}

private struct QueueRow: View {
    let entry: OperationQueueStore.Entry
    let isRunning: Bool
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(entry.title).lineLimit(1).truncationMode(.middle)
                Spacer()
                if entry.report == nil {
                    Button(action: onCancel) {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .disabled(entry.isCancelling)
                    .help("취소")
                }
            }
            if let report = entry.report {
                Text(report.summary).font(.callout).foregroundStyle(.secondary)
                if let reason = report.stopReason {
                    Text(reason.message).font(.callout)
                }
                ForEach(Array(report.results.enumerated()), id: \.offset) { _, result in
                    if case .failed(let message) = result.outcome {
                        Text("\(result.source.lastPathComponent): \(message)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            } else {
                ProgressView(value: entry.progress.fraction)
                Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    private var detail: String {
        let p = entry.progress
        if entry.isCancelling { return isRunning ? "취소하는 중…" : "취소됨" }
        if !isRunning { return "대기 중" }
        var text = "\(p.completedItems)/\(p.totalItems)"
        if p.totalBytes > 0 {
            text += " · " + ByteCountFormatter.string(fromByteCount: p.completedBytes, countStyle: .file)
                + " / " + ByteCountFormatter.string(fromByteCount: p.totalBytes, countStyle: .file)
        }
        if !p.currentName.isEmpty { text += " · \(p.currentName)" }
        return text
    }
}

// MARK: - 하위 폴더 검색

@MainActor @Observable
final class SearchModel {
    var results: [FileItem] = []
    var isRunning = false
    var hitLimit = false
    private var flag: CancellationFlag?
    static let limit = 2000

    func start(in root: URL, query: String, includeHidden: Bool) {
        flag?.cancel()
        let flag = CancellationFlag()
        self.flag = flag
        results = []
        hitLimit = false
        isRunning = true
        let limit = Self.limit
        let deliver: @Sendable ([FileItem]) -> Void = { [weak self] batch in
            Task { @MainActor in
                if self?.flag === flag { self?.results += batch }
            }
        }
        Task {
            let limited = await Task.detached(priority: .userInitiated) {
                RecursiveSearch.run(in: root, query: query, includeHidden: includeHidden, limit: limit, cancel: flag, found: deliver)
            }.value
            guard self.flag === flag else { return }
            hitLimit = limited
            isRunning = false
        }
    }

    func cancel() {
        flag?.cancel()
        stopSpotlight()
        isRunning = false
    }

    // MARK: Spotlight

    @ObservationIgnored private var spotlight: NSMetadataQuery?
    @ObservationIgnored private var spotlightObserver: (any NSObjectProtocol)?

    /// Finder의 ⌘F처럼 Spotlight 색인으로 이름이나 내용에 글자가 들어 있는 항목을 찾는다.
    func startSpotlight(in root: URL, text: String) {
        cancel()
        results = []
        hitLimit = false
        let escaped = text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        guard !escaped.isEmpty,
            let predicate = NSPredicate(fromMetadataQueryString:
                "(kMDItemFSName == \"*\(escaped)*\"cd) || (kMDItemTextContent == \"\(escaped)*\"cdw)")
        else { return }
        let query = NSMetadataQuery()
        query.predicate = predicate
        query.searchScopes = [root]
        spotlightObserver = NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering, object: query, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishSpotlight() }
        }
        spotlight = query
        isRunning = true
        if !query.start() {
            stopSpotlight()
            isRunning = false
        }
    }

    private func finishSpotlight() {
        guard let query = spotlight else { return }
        query.disableUpdates()
        let count = query.resultCount
        let paths = (0..<min(count, Self.limit)).compactMap {
            (query.result(at: $0) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String
        }
        results = paths.map { DirectoryReader.item(for: URL(filePath: $0)) }
        hitLimit = count > Self.limit
        stopSpotlight()
        isRunning = false
    }

    private func stopSpotlight() {
        spotlight?.stop()
        spotlight = nil
        if let spotlightObserver { NotificationCenter.default.removeObserver(spotlightObserver) }
        spotlightObserver = nil
    }
}

/// ⌘⇧F: 현재 폴더 아래에서 이름으로 찾는다. 명시적으로 시작하고 결과를 나눠 보여 준다.
struct SearchSheet: View {
    let workspace: Workspace
    let side: Side
    @State private var query = ""
    @State private var model = SearchModel()
    /// true면 Spotlight로 이름과 내용을 찾는다.
    @AppStorage("searchContents") private var searchContents = false
    @State private var selection: FileItem.ID?

    private var root: URL { workspace.panel(side).state.folder }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("‘\(FileManager.default.displayName(atPath: root.path))’ 아래에서 검색").font(.headline)
                Spacer()
                Picker("", selection: $searchContents) {
                    Text("이름").tag(false)
                    Text("이름·내용 (Spotlight)").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .onChange(of: searchContents) { if !query.isEmpty { start() } }
            }
            HStack {
                TextField("찾을 이름 (Return으로 검색)", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(start)
                if model.isRunning {
                    ProgressView().controlSize(.small)
                    Button("중지") { model.cancel() }
                } else {
                    Button("검색", action: start).disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            List(model.results, selection: $selection) { item in
                HStack {
                    Image(nsImage: IconCache.icon(for: item)).resizable().frame(width: 18, height: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                        Text(relativeFolder(of: item)).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.head)
                    }
                }
            }
            .contextMenu(forSelectionType: FileItem.ID.self) { _ in
            } primaryAction: { ids in
                open(ids.first)
            }
            .frame(minHeight: 320)
            HStack {
                Text(status).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("닫기") { close() }.keyboardShortcut(.cancelAction)
                Button("위치로 이동") { open(selection) }.disabled(selection == nil)
            }
        }
        .padding(20)
        .frame(width: 620)
        .onDisappear { model.cancel() }
    }

    private var status: String {
        if model.isRunning { return "찾는 중… \(model.results.count)개" }
        if model.hitLimit { return "\(SearchModel.limit)개에서 멈췄습니다. 검색어를 더 구체적으로 입력하세요." }
        if query.isEmpty {
            return searchContents
                ? "Spotlight 색인으로 파일 이름과 내용(문서·PDF 글자)을 찾습니다. 색인되지 않은 곳은 찾지 못합니다."
                : "앱 번들 내부와 링크된 폴더는 찾지 않습니다."
        }
        return "\(model.results.count)개 찾음 · 더블클릭하거나 Return으로 위치로 이동"
    }

    private func start() {
        selection = nil
        let hidden = workspace.panel(side).state.showHidden
        if searchContents {
            model.startSpotlight(in: root, text: query)
        } else {
            model.start(in: root, query: query, includeHidden: hidden)
        }
    }

    private func relativeFolder(of item: FileItem) -> String {
        let parent = item.url.deletingLastPathComponent().path
        let base = root.path
        if parent == base { return "./" }
        return parent.hasPrefix(base + "/") ? "./" + parent.dropFirst(base.count + 1) : parent
    }

    private func open(_ id: FileItem.ID?) {
        guard let id, let item = model.results.first(where: { $0.id == id }) else { return }
        close()
        workspace.go(to: item.url.deletingLastPathComponent(), select: item.id, side: side)
    }

    private func close() {
        model.cancel()
        workspace.dialog = nil
    }
}

// MARK: - 경로로 이동

/// ⌘⇧G: 경로를 입력해 이동한다. 파일 경로면 그 폴더로 가서 파일을 선택한다.
struct GoToPathSheet: View {
    let workspace: Workspace
    let side: Side
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("경로로 이동").font(.headline)
            TextField("/경로 또는 ~/폴더", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 14, design: .monospaced))
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            } else {
                Text("~ 는 홈 폴더, 상대 경로는 현재 폴더 기준입니다.").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("취소") { workspace.dialog = nil }.keyboardShortcut(.cancelAction)
                Button("이동", action: go).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { text = workspace.panel(side).state.folder.path }
    }

    private func go() {
        let current = workspace.panel(side).state.folder
        guard let url = PathInput.resolve(text, relativeTo: current) else {
            error = "경로를 입력하세요."
            return
        }
        if FileSystem.isDirectory(url.resolvingSymlinksInPath()) {
            workspace.dialog = nil
            workspace.go(to: url, side: side)
        } else if FileSystem.exists(url) {
            workspace.dialog = nil
            workspace.go(to: url.deletingLastPathComponent(), select: url.path, side: side)
        } else {
            error = "‘\(url.path)’을(를) 찾을 수 없습니다."
        }
    }
}

// MARK: - 일괄 이름 변경

struct BatchRenameSheet: View {
    let workspace: Workspace
    let items: [FileItem]
    @State private var rule = BatchRenameRule()

    private var plan: [BatchRenameRule.Entry] {
        let folder = items.first?.url.deletingLastPathComponent()
        let existing = folder.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? []
        return rule.plan(items, existing: Set(existing))
    }

    var body: some View {
        let plan = plan
        let problems = plan.filter { $0.problem != nil }.count
        let changes = plan.filter(\.changes).count
        VStack(alignment: .leading, spacing: 12) {
            Text("\(items.count)개 항목 이름 바꾸기").font(.headline)
            Form {
                TextField("찾을 글자:", text: $rule.find)
                TextField("바꿀 글자:", text: $rule.replacement)
                Toggle("번호 붙이기", isOn: $rule.numbering)
                if rule.numbering {
                    TextField("기본 이름:", text: $rule.baseName, prompt: Text("비우면 원래 이름 뒤에 번호"))
                    Stepper("시작 번호: \(rule.start)", value: $rule.start, in: 0...99_999)
                    Stepper("자릿수: \(rule.digits)", value: $rule.digits, in: 1...6)
                }
            }
            Text("확장자는 그대로 둡니다. 번호는 목록 순서대로 붙습니다.").font(.callout).foregroundStyle(.secondary)
            List(plan, id: \.item.id) { entry in
                HStack {
                    Text(entry.item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Text(entry.newName).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(entry.problem != nil ? .red : (entry.changes ? .primary : .secondary))
                    Spacer()
                    if let problem = entry.problem {
                        Text(problem).font(.caption).foregroundStyle(.red)
                    }
                }
            }
            .frame(height: 220)
            HStack {
                Text(problems > 0 ? "문제 \(problems)개를 고쳐야 바꿀 수 있습니다." : "\(changes)개 이름이 바뀝니다.")
                    .font(.callout).foregroundStyle(problems > 0 ? .red : .secondary)
                Spacer()
                Button("취소") { workspace.dialog = nil }.keyboardShortcut(.cancelAction)
                Button("이름 바꾸기") {
                    workspace.dialog = nil
                    workspace.apply(BatchRenameRule.change(for: plan))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problems > 0 || changes == 0)
            }
        }
        .padding(20)
        .frame(width: 600)
    }
}

// MARK: - 정보 보기

struct InfoSheet: View {
    let item: FileItem
    let onClose: () -> Void
    @State private var folderSize: Int64?

    var body: some View {
        let values = try? item.url.resourceValues(forKeys: [.creationDateKey, .localizedTypeDescriptionKey])
        let attributes = try? FileManager.default.attributesOfItem(atPath: item.url.path)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                    .resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading) {
                    Text(item.name).font(.headline).textSelection(.enabled)
                    Text(values?.localizedTypeDescription ?? "").foregroundStyle(.secondary)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                row("크기", sizeText)
                row("만든 날짜", values?.creationDate.map(Self.date) ?? "--")
                row("수정일", item.modified.map(Self.date) ?? "--")
                row("위치", item.url.deletingLastPathComponent().path)
                row("권한", Self.permissions(attributes?[.posixPermissions] as? Int, folder: item.isFolder))
                row("소유자", attributes?[.ownerAccountName] as? String ?? "--")
                if !item.tags.isEmpty { row("태그", item.tags.map(\.name).joined(separator: ", ")) }
                if item.isSymlink, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: item.url.path) {
                    row("원본", target)
                }
            }
            HStack {
                Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                Spacer()
                Button("닫기", action: onClose).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .task {
            guard item.isFolder || item.isPackage else { return }
            let url = item.url
            folderSize = await Task.detached { FolderSize.measure(url, cancel: CancellationFlag()) }.value
        }
    }

    private var sizeText: String {
        if let size = item.size ?? folderSize {
            return "\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) (\(size.formatted())바이트)"
        }
        return item.isFolder || item.isPackage ? "계산 중…" : "--"
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).textSelection(.enabled).lineLimit(3).truncationMode(.middle)
        }
    }

    private static func date(_ date: Date) -> String { date.formatted(date: .long, time: .shortened) }

    /// 예: ‘rwxr-xr-x (755)’
    private static func permissions(_ mode: Int?, folder: Bool) -> String {
        guard let mode else { return "--" }
        let flags = (0..<9).map { bit -> Character in
            mode & (1 << (8 - bit)) == 0 ? "-" : Array("rwx")[bit % 3]
        }
        return "\(folder ? "d" : "-")\(String(flags)) (\(String(mode & 0o777, radix: 8)))"
    }
}

// MARK: - 서버에 연결

/// 사이드바 ‘네트워크’: smb·afp·nfs 서버 주소를 열면 macOS가 로그인 창을 띄우고 볼륨을 연결한다.
/// 연결된 볼륨은 사이드바 ‘위치’에 나타난다.
struct ConnectServerSheet: View {
    let workspace: Workspace
    @AppStorage("lastServer") private var address = "smb://"
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("서버에 연결").font(.headline)
            TextField("smb://서버 주소/공유 폴더", text: $address)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 14, design: .monospaced))
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            } else {
                Text("예: smb://nas.local, smb://192.168.0.10/공유. 연결되면 사이드바 ‘위치’에 볼륨이 나타납니다.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("취소") { workspace.dialog = nil }.keyboardShortcut(.cancelAction)
                Button("연결", action: connect).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func connect() {
        let text = address.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: text.contains("://") ? text : "smb://\(text)"), let host = url.host(), !host.isEmpty,
            ["smb", "afp", "nfs", "cifs"].contains(url.scheme?.lowercased() ?? "")
        else {
            error = "smb://서버 주소 형식으로 입력하세요."
            return
        }
        address = url.absoluteString
        workspace.dialog = nil
        NSWorkspace.shared.open(url)
        workspace.show("‘\(host)’에 연결하는 중… 연결되면 사이드바 ‘위치’에 나타납니다.")
    }
}
