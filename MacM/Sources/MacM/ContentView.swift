import MacMCore
import SwiftUI

struct ContentView: View {
    let workspace: Workspace
    @AppStorage("sidebarWidth") private var sidebarWidth: Double = SidebarResizer.defaultWidth

    var body: some View {
        HStack(spacing: 0) {
            if workspace.showsSidebar {
                // 분할 막대(HSplitView)는 처음 너비가 창의 4분의 1쯤으로 잡혀 너무 넓다.
                // 직접 너비를 정하고 경계선을 끌어 조절한다. 두 번 누르면 기본 너비로 돌아간다.
                Sidebar(workspace: workspace)
                    .frame(width: sidebarWidth)
                SidebarResizer(width: $sidebarWidth)
            }
            panels
        }
        .navigationTitle(workspace.active.displayName)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    workspace.showsSidebar.toggle()
                } label: {
                    Label("사이드바", systemImage: "sidebar.left")
                }
                .help("즐겨찾기 사이드바 보기/가리기 (⌃⌘S)")
            }
            ToolbarItemGroup(placement: .navigation) {
                navigationButtons
            }
            ToolbarItem(placement: .primaryAction) {
                LayoutPicker(workspace: workspace)
            }
            ToolbarItem(placement: .primaryAction) {
                if !workspace.queue.entries.isEmpty {
                    QueueButton(queue: workspace.queue)
                }
            }
        }
        .sheet(item: Bindable(workspace).dialog) { dialog in
            DialogView(dialog: dialog, workspace: workspace)
        }
    }

    private var panels: some View {
        VStack(spacing: 0) {
            switch workspace.layout {
            case .sideBySide:
                HSplitView {
                    PanelHost(workspace: workspace, side: .left)
                        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                    PanelHost(workspace: workspace, side: .right)
                        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                }
            case .stacked:
                VSplitView {
                    PanelHost(workspace: workspace, side: .left)
                        .frame(maxWidth: .infinity, minHeight: 180, maxHeight: .infinity)
                    PanelHost(workspace: workspace, side: .right)
                        .frame(maxWidth: .infinity, minHeight: 180, maxHeight: .infinity)
                }
            }
            Divider()
            StatusBar(workspace: workspace)
        }
    }

    @ViewBuilder
    private var navigationButtons: some View {
                Button {
                    workspace.active.navigate(.back)
                } label: {
                    Label("뒤로", systemImage: "chevron.left")
                }
                .help("뒤로 (⌘[)")
                .disabled(workspace.active.state.backStack.isEmpty)

                Button {
                    workspace.active.navigate(.forward)
                } label: {
                    Label("앞으로", systemImage: "chevron.right")
                }
                .help("앞으로 (⌘])")
                .disabled(workspace.active.state.forwardStack.isEmpty)
    }
}

/// 사이드바와 패널 사이 경계선. 끌면 사이드바 너비가 바뀌고 두 번 누르면 기본 너비가 된다.
struct SidebarResizer: View {
    static let defaultWidth: Double = 170
    static let range: ClosedRange<Double> = 130...320
    @Binding var width: Double
    @State private var startWidth: Double?

    var body: some View {
        Divider()
            .overlay {
                // 1pt 선 위에 잡기 쉬운 8pt 폭의 손잡이를 겹친다.
                Color.clear
                    .frame(width: 8)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let start = startWidth ?? width
                                startWidth = start
                                width = min(max(start + value.translation.width, Self.range.lowerBound), Self.range.upperBound)
                            }
                            .onEnded { _ in startWidth = nil }
                    )
                    .onTapGesture(count: 2) { width = Self.defaultWidth }
            }
            .accessibilityLabel("사이드바 너비 조절")
    }
}

/// Finder처럼 늘 보이는 즐겨찾기와 볼륨. 누르면 활성 패널이 그 폴더로 간다.
/// 폴더를 끌어다 놓으면 즐겨찾기에 넣고, 끌어서 순서를 바꾸고, 우클릭으로 뺀다.
struct Sidebar: View {
    let workspace: Workspace

    var body: some View {
        let current = workspace.active.state.folder.path
        List {
            Section {
                action("AirDrop", symbol: "dot.radiowaves.left.and.right", help: "목록에서 고른 항목을 AirDrop으로 보냅니다") {
                    workspace.airDrop(from: workspace.activeSide)
                }
                ForEach(workspace.favorites.folders, id: \.self) { folder in
                    let place = workspace.favorites.places[folder.path]
                    let here = workspace.place(workspace.activeSide)
                    item(FavoritesStore.name(for: folder), symbol: FavoritesStore.symbol(for: folder),
                        badge: place?.label, selected: current == folder.path) { workspace.openFavorite(folder) }
                        .help(folder.path + "\n" + (place.map { "\($0.label)번 탭에서 열림" } ?? "보고 있는 탭에서 열림"))
                        .contextMenu {
                            Button("왼쪽 패널에서 열기") { workspace.go(to: folder, side: .left) }
                            Button("오른쪽 패널에서 열기") { workspace.go(to: folder, side: .right) }
                            Divider()
                            Button("\(here.label)번 탭에서 열리게 지정") { workspace.favorites.setPlace(here, for: folder) }
                                .disabled(place == here)
                            Button("열 탭 지정 없애기") { workspace.favorites.setPlace(nil, for: folder) }
                                .disabled(place == nil)
                            Divider()
                            Button("즐겨찾기에서 빼기") { workspace.favorites.toggle(folder) }
                        }
                }
                .onMove { workspace.favorites.move(from: $0, to: $1) }
                .onInsert(of: [.fileURL]) { index, providers in
                    for provider in providers {
                        _ = provider.loadObject(ofClass: URL.self) { url, _ in
                            guard let url, FileSystem.isDirectory(url.resolvingSymlinksInPath()) else { return }
                            Task { @MainActor in
                                workspace.favorites.insert(url, at: index, place: workspace.place(workspace.activeSide))
                            }
                        }
                    }
                }
                let (candidates, selected) = workspace.favoriteCandidates(workspace.activeSide)
                let remove = candidates.allSatisfy(workspace.favorites.contains)
                Button {
                    workspace.toggleFavorites(from: workspace.activeSide)
                } label: {
                    Label("\(selected ? "선택한" : "현재") 폴더 \(remove ? "빼기" : "추가")", systemImage: remove ? "star.slash" : "plus")
                        .font(.system(size: workspace.sidebarFontSize - 1))
                }
                .help(candidates.map(\.path).joined(separator: "\n"))
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            } header: {
                Text("즐겨찾기")
                    .contextMenu {
                        Button("Finder 즐겨찾기 다시 가져오기") {
                            let count = workspace.favorites.importFinderFavorites()
                            workspace.show(count > 0 ? "Finder 즐겨찾기 \(count)개를 가져왔습니다."
                                : "Finder 즐겨찾기를 읽으려면 설정 → 권한에서 ‘전체 디스크 접근’을 켜세요.")
                        }
                    }
            }
            // Finder처럼 iCloud Drive → 클라우드 저장소 → 외장·네트워크 볼륨 → 네트워크 → 휴지통.
            Section {
                ForEach(workspace.locations.filter { $0.symbol != "trash" }, id: \.self) { location in
                    locationRow(location, current: current)
                }
                action("네트워크", symbol: "network", help: "서버에 연결(smb://, afp://)") { workspace.dialog = .connectServer }
                ForEach(workspace.locations.filter { $0.symbol == "trash" }, id: \.self) { location in
                    locationRow(location, current: current)
                }
            } header: {
                Text("위치")
                    .contextMenu {
                        Button("숨긴 위치 모두 보이기") { workspace.hideLocation(nil) }
                    }
            }
        }
        .listStyle(.sidebar)
    }

    private func row(_ folder: URL, name: String, symbol: String, current: String) -> some View {
        item(name, symbol: symbol, selected: current == folder.path) { workspace.go(to: folder) }
            .help(folder.path)
    }

    private func locationRow(_ location: SidebarLocation, current: String) -> some View {
        row(location.url, name: location.name, symbol: location.symbol, current: current)
            .contextMenu {
                Button("왼쪽 패널에서 열기") { workspace.go(to: location.url, side: .left) }
                Button("오른쪽 패널에서 열기") { workspace.go(to: location.url, side: .right) }
                Divider()
                Button("사이드바에서 숨기기") { workspace.hideLocation(location.url) }
            }
    }

    private func action(_ name: String, symbol: String, help: String, perform: @escaping () -> Void) -> some View {
        item(name, symbol: symbol, selected: false, perform: perform).help(help)
    }

    private func item(
        _ name: String, symbol: String, badge: String? = nil, selected: Bool, perform: @escaping () -> Void
    ) -> some View {
        Button(action: perform) {
            Label {
                HStack(spacing: 4) {
                    // 사이드바 목록은 목록 전체에 준 글자 크기를 무시하므로 항목마다 준다.
                    Text(name).font(.system(size: workspace.sidebarFontSize)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    // 즐겨찾기를 열 패널·탭(‘왼쪽 2’).
                    if let badge {
                        Text(badge).font(.caption2).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    }
                }
            } icon: {
                // 아이콘은 글자 크기에 맞춰 칸 안에 들어가게 줄이고 늘린다.
                let side = max(16, (workspace.sidebarFontSize * 1.15).rounded())
                Image(systemName: symbol)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(Color.accentColor)
                    .frame(width: side, height: side)
            }
            // 여백까지 눌리는 자리에 넣고, 목록 행의 바깥 여백은 없앤다.
            // (여백이 단추 밖에 있으면 행의 위아래·양옆을 눌러도 아무 일도 일어나지 않았다.)
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets())
    }
}

/// 툴바의 패널 배치 버튼: 좌우(가로) · 위아래(세로).
struct LayoutPicker: View {
    let workspace: Workspace

    var body: some View {
        Picker("패널 배치", selection: Bindable(workspace).layout) {
            Label("좌우로 놓기", systemImage: "rectangle.split.2x1").tag(PanelLayout.sideBySide)
            Label("위아래로 놓기", systemImage: "rectangle.split.1x2").tag(PanelLayout.stacked)
        }
        .pickerStyle(.segmented)
        .labelStyle(.iconOnly)
        .help("패널 배치: 좌우 또는 위아래")
    }
}

struct PanelHost: NSViewRepresentable {
    let workspace: Workspace
    let side: Side

    func makeNSView(context: Context) -> PanelView { PanelView(workspace: workspace, side: side) }
    func updateNSView(_ nsView: PanelView, context: Context) {}
    /// 패널은 받은 자리를 그대로 채운다. 크기를 바로 알려 줘서, 갱신 때마다
    /// SwiftUI가 패널 안의 자동 배치를 다시 풀어 크기를 묻지 않게 한다.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PanelView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 400, height: 300))
    }
}

struct StatusBar: View {
    let workspace: Workspace
    @AppStorage(KeyMode.defaultsKey) private var mode: KeyMode = .mac

    var body: some View {
        HStack(spacing: 12) {
            Text(summary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 12)
            if let free = workspace.active.freeSpace {
                Text("남은 공간 \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file))").lineLimit(1)
            }
            if let queueText {
                Text(queueText).lineLimit(1)
            }
            Text(KeyMap.hints(for: mode))
                .lineLimit(1)
                .layoutPriority(-1)
        }
        .font(.system(size: max(11, workspace.fontSize - 3)))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(minHeight: 24)
        .padding(.vertical, 2)
    }

    private var queueText: String? {
        guard let running = workspace.queue.running else { return nil }
        let p = running.progress
        var text = "\(running.request.kind.verb) 중 \(p.completedItems)/\(p.totalItems) · \(Int(p.fraction * 100))%"
        if workspace.queue.waitingCount > 0 { text += " · 대기 \(workspace.queue.waitingCount)" }
        return text
    }

    private var summary: String {
        if let notice = workspace.notice { return notice }
        let panel = workspace.active
        if let error = panel.errorMessage { return error }
        if panel.isSlowLoading { return "불러오는 중…" }
        return StatusText.summary(for: panel.state, destination: workspace.inactive.displayName)
    }
}

/// 패널 하나의 시작 폴더: 마지막으로 본 폴더, 또는 직접 고른 폴더.
struct StartFolderRow: View {
    let title: String
    let key: String
    let workspace: Workspace
    let side: Side
    @AppStorage private var path: String

    init(title: String, key: String, workspace: Workspace, side: Side) {
        self.title = title
        self.key = key
        self.workspace = workspace
        self.side = side
        _path = AppStorage(wrappedValue: "", key)
    }

    var body: some View {
        LabeledContent(title) {
            VStack(alignment: .leading, spacing: 4) {
                Picker("", selection: Binding(
                    get: { path.isEmpty ? 0 : 1 },
                    set: { choice in
                        if choice == 0 { path = "" } else if path.isEmpty { choose() }
                    })
                ) {
                    Text("마지막으로 본 폴더").tag(0)
                    Text("지정한 폴더").tag(1)
                }
                .labelsHidden()
                .fixedSize()
                if !path.isEmpty {
                    HStack {
                        Image(systemName: FavoritesStore.symbol(for: URL(filePath: path))).foregroundStyle(Color.accentColor)
                        Text(FavoritesStore.name(for: URL(filePath: path)))
                            .help(path)
                        Button("변경…", action: choose)
                        Button("현재 폴더로") { path = workspace.panel(side).state.folder.path }
                    }
                    .font(.callout)
                }
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "선택"
        panel.message = "앱을 열 때 처음 보여 줄 폴더를 고르세요."
        panel.directoryURL = URL(filePath: path.isEmpty ? workspace.panel(side).state.folder.path : path)
        if panel.runModal() == .OK, let url = panel.url { path = url.path }
    }
}

struct SettingsView: View {
    let workspace: Workspace
    @AppStorage(KeyMode.defaultsKey) private var mode: KeyMode = .mac

    var body: some View {
        Form {
            Picker("조작 방식:", selection: $mode) {
                Text("Mac").tag(KeyMode.mac)
                Text("클래식").tag(KeyMode.classic)
            }
            .pickerStyle(.radioGroup)
            Text(description)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            fontSlider("글자 크기:", value: Bindable(workspace).fontSize)
            fontSlider("사이드바 글자 크기:", value: Bindable(workspace).sidebarFontSize)
            Text("글자 크기는 파일 목록에 쓰며 보기 메뉴의 ⌘+ / ⌘− / ⌘0으로도 바꿀 수 있습니다. 행 높이와 아이콘도 함께 바뀝니다. 사이드바 글자 크기는 왼쪽 즐겨찾기·위치 목록에만 쓰입니다.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            StartFolderRow(title: "왼쪽 패널 시작 폴더:", key: PanelModel.startKey("leftFolder"), workspace: workspace, side: .left)
            StartFolderRow(title: "오른쪽 패널 시작 폴더:", key: PanelModel.startKey("rightFolder"), workspace: workspace, side: .right)
            Text("앱을 열 때 처음 보여 줄 폴더입니다. 지정한 폴더가 사라졌으면 마지막으로 본 폴더에서 시작합니다.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 460)
    }

    private func fontSlider(_ title: String, value: Binding<Double>) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(
                    value: value, in: Workspace.fontRange, step: 1,
                    label: { EmptyView() },
                    minimumValueLabel: { Text("가").font(.system(size: 11)) },
                    maximumValueLabel: { Text("가").font(.system(size: 18)) })
                Text("\(Int(value.wrappedValue))pt").monospacedDigit().frame(width: 40, alignment: .trailing)
            }
        }
    }

    private var description: String {
        switch mode {
        case .mac:
            "Finder와 같은 키를 씁니다. Space는 미리보기, ⌘T는 표시, ⌘↓는 열기입니다."
        case .classic:
            "Mdir처럼 한 글자 키를 씁니다. Space는 표시, V는 미리보기, Return은 열기입니다. 영문 키는 QWERTY 자판 위치 기준이라 한글 입력 상태에서도 동작합니다."
        }
    }
}
