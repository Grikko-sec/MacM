import AppKit
import MacMCore
import QuickLookUI
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// 패널 하나: 경로 막대와 전체 경로, 필터 칸, 파일 목록. 시스템 컨트롤과 의미 기반 색만 쓴다.
final class PanelView: NSView {
    private let workspace: Workspace
    private let side: Side
    private var panel: PanelModel { workspace.panel(side) }

    private let tabControl = NSSegmentedControl()
    private let newTabButton = NSButton()
    private let closeTabButton = NSButton()
    private let pathControl = NSPathControl()
    private let favoriteButton = NSButton()
    private let backButton = NSButton()
    private let forwardButton = NSButton()
    private let pathLabel = NSTextField(wrappingLabelWithString: "")
    private let searchField = NSSearchField()
    private let scrollView = NSScrollView()
    private let table = FileTableView()
    private let gridScroll = NSScrollView()
    private let grid = FileGridView()
    private let gridLayout = NSCollectionViewFlowLayout()
    private let viewControl = NSSegmentedControl()
    private var shownGridSize: CGFloat = 0
    private var isIcons: Bool { panel.viewMode == .icons }
    /// 키 입력을 받는 쪽: 목록 보기면 표, 아이콘 보기면 격자.
    private var focusView: NSView { isIcons ? grid : table }
    private let markColumn = NSTableColumn(identifier: .init("mark"))
    private let nameColumn = NSTableColumn(identifier: .init("name"))
    private let sizeColumn = NSTableColumn(identifier: .init("size"))
    private let dateColumn = NSTableColumn(identifier: .init("date"))

    private var shownItems: [FileItem] = []
    /// 목록 보기 맨 위의 ‘..’ 행(상위 폴더). 최상위(/)와 아이콘 보기에는 없다. 있으면 항목 행 번호가 하나씩 밀린다.
    private var hasParentRow = false
    private var rowOffset: Int { hasParentRow ? 1 : 0 }
    /// 표의 행 번호 → 항목 번호. ‘..’ 행이면 nil.
    private func itemIndex(row: Int) -> Int? {
        let index = row - rowOffset
        return index >= 0 && index < shownItems.count ? index : nil
    }
    private var shownMarks: Set<FileItem.ID> = []
    private var shownCursor: FileItem.ID?
    private var shownSizes: [FileItem.ID: Int64] = [:]
    private var shownTabs: [String] = []
    private var shownFontSize: Double = 0
    private var wasActive: Bool?
    private var isSyncingSelection = false
    private var isSyncingSort = false
    /// 목록 안에서 이름을 바꾸는 중인 항목과 그 칸.
    private var renaming: (item: FileItem, field: NSTextField)?
    /// 새 폴더를 만든 뒤 목록에 나타나면 바로 이름 변경을 시작할 항목.
    private var pendingRenameID: FileItem.ID?
    /// Quick Look에 보여 줄 항목.
    private var previewURLs: [URL] = []
    private var folderPeek: NSPopover?
    private var shownFavorite: Bool?
    private var peekMonitor: Any?
    private var peekResignObserver: (any NSObjectProtocol)?
    /// 뒤로·앞으로 버튼을 우클릭하면 보이는 최근 폴더 목록.
    private let recentMenu = NSMenu()
    private var peekedID: FileItem.ID?
    /// 마우스 옆 버튼(뒤로·앞으로). 이 앱 안의 클릭만 본다.
    private var mouseMonitor: Any?

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    init(workspace: Workspace, side: Side) {
        self.workspace = workspace
        self.side = side
        super.init(frame: .zero)
        setUp()
        workspace.handlers[side] = { [weak self] in self?.handle($0) ?? false }
        observe()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var fontSize: CGFloat { CGFloat(workspace.fontSize) }

    // MARK: 구성

    private func setUp() {
        // 탭 막대: 패널마다 최대 5개. 탭을 우클릭하면 닫을 수 있다.
        tabControl.trackingMode = .selectOne
        tabControl.segmentDistribution = .fillEqually
        tabControl.refusesFirstResponder = true
        tabControl.target = self
        tabControl.action = #selector(tabClicked)
        tabControl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tabControl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        newTabButton.bezelStyle = .accessoryBarAction
        newTabButton.isBordered = false
        newTabButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "새 탭")
        newTabButton.refusesFirstResponder = true
        newTabButton.target = self
        newTabButton.action = #selector(newTabClicked)
        newTabButton.toolTip = "새 탭 (⌥⌘T) · 최대 \(PanelModel.maxTabs)개"
        closeTabButton.bezelStyle = .accessoryBarAction
        closeTabButton.isBordered = false
        closeTabButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "탭 닫기")
        closeTabButton.refusesFirstResponder = true
        closeTabButton.target = self
        closeTabButton.action = #selector(closeTabClicked)
        closeTabButton.toolTip = "선택한 탭 닫기 (⌘W) · 탭을 우클릭해도 닫을 수 있습니다"

        pathControl.pathStyle = .standard
        pathControl.refusesFirstResponder = true
        pathControl.target = self
        pathControl.action = #selector(pathClicked)
        pathControl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        favoriteButton.bezelStyle = .accessoryBarAction
        favoriteButton.isBordered = false
        favoriteButton.image = NSImage(systemSymbolName: "star", accessibilityDescription: "즐겨찾기")
        favoriteButton.refusesFirstResponder = true
        favoriteButton.target = self
        favoriteButton.action = #selector(showFavorites)
        favoriteButton.toolTip = "즐겨찾기"

        // 경로 막대 왼쪽: 이 패널에서 뒤로(⌘[)·앞으로(⌘]).
        for (button, symbol, title, action) in [
            (backButton, "chevron.left", "뒤로 (⌘[)", #selector(backClicked)),
            (forwardButton, "chevron.right", "앞으로 (⌘])", #selector(forwardClicked)),
        ] {
            button.bezelStyle = .accessoryBarAction
            button.isBordered = false
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            button.refusesFirstResponder = true
            button.target = self
            button.action = action
            button.toolTip = title + " · 우클릭: 최근 폴더"
            button.menu = recentMenu
        }
        recentMenu.delegate = self

        viewControl.segmentCount = 2
        viewControl.setImage(NSImage(systemSymbolName: "list.bullet", accessibilityDescription: "목록 보기"), forSegment: 0)
        viewControl.setImage(NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: "아이콘 보기"), forSegment: 1)
        viewControl.setToolTip("목록 보기", forSegment: 0)
        viewControl.setToolTip("아이콘 보기 (⌃⌘I로 전환)", forSegment: 1)
        viewControl.trackingMode = .selectOne
        viewControl.segmentStyle = .separated
        viewControl.controlSize = .small
        viewControl.refusesFirstResponder = true
        viewControl.target = self
        viewControl.action = #selector(viewModeClicked)

        // 하단 전체 경로: 커서가 있는 항목의 경로를 줄여 쓰지 않고 줄을 바꿔 끝까지 보여 준다. 드래그해 복사할 수 있다.
        pathLabel.isSelectable = true
        pathLabel.textColor = .secondaryLabelColor
        pathLabel.lineBreakMode = .byCharWrapping
        pathLabel.maximumNumberOfLines = 0
        pathLabel.refusesFirstResponder = true
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        searchField.placeholderString = "현재 목록 필터"
        searchField.sendsSearchStringImmediately = true
        searchField.delegate = self
        searchField.isHidden = true

        markColumn.title = ""
        markColumn.resizingMask = []
        nameColumn.title = "이름"
        nameColumn.minWidth = 160
        nameColumn.resizingMask = .autoresizingMask
        nameColumn.sortDescriptorPrototype = NSSortDescriptor(key: SortKey.name.rawValue, ascending: true)
        sizeColumn.title = "크기"
        sizeColumn.width = 90
        sizeColumn.minWidth = 60
        sizeColumn.resizingMask = .userResizingMask
        sizeColumn.headerCell.alignment = .right
        sizeColumn.sortDescriptorPrototype = NSSortDescriptor(key: SortKey.size.rawValue, ascending: false)
        dateColumn.title = "수정일"
        dateColumn.width = 170
        dateColumn.minWidth = 100
        dateColumn.resizingMask = .userResizingMask
        dateColumn.sortDescriptorPrototype = NSSortDescriptor(key: SortKey.modified.rawValue, ascending: false)
        [markColumn, nameColumn, sizeColumn, dateColumn].forEach(table.addTableColumn)

        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.allowsMultipleSelection = false
        table.allowsColumnReordering = false
        table.focusRingType = .none
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.setAccessibilityLabel(side == .left ? "왼쪽 패널" : "오른쪽 패널")
        table.onCommand = { [weak self] in self?.handle($0) ?? false }
        table.onFocus = { [weak self] in
            self?.activate()
            self?.workspace.isEditingText = false
        }
        table.onCopy = { [weak self] in self.map { $0.workspace.copyToPasteboard(from: $0.side) } ?? false }
        table.onPaste = { [weak self] in self.map { $0.workspace.paste(into: $0.side, move: false) } }
        table.onSelectAll = { [weak self] in self?.panel.markAllVisible() }
        table.onUndo = workspace.undoManager
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        // 끌어서 놓기: Finder·다른 앱·반대편 패널과 주고받는다.
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        table.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: false)
        table.draggingDestinationFeedbackStyle = .regular

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false

        // 아이콘 보기. 끌어서 놓기는 목록 보기에서만 한다.
        gridLayout.minimumInteritemSpacing = 6
        gridLayout.minimumLineSpacing = 8
        gridLayout.sectionInset = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        grid.collectionViewLayout = gridLayout
        grid.register(FileGridItem.self, forItemWithIdentifier: FileGridItem.identifier)
        grid.isSelectable = true
        grid.allowsMultipleSelection = false
        grid.backgroundColors = [.clear]
        grid.dataSource = self
        grid.delegate = self
        grid.setAccessibilityLabel(side == .left ? "왼쪽 패널 아이콘" : "오른쪽 패널 아이콘")
        grid.onCommand = { [weak self] in self?.handle($0) ?? false }
        grid.onFocus = { [weak self] in
            self?.activate()
            self?.workspace.isEditingText = false
        }
        grid.onCopy = table.onCopy
        grid.onPaste = table.onPaste
        grid.onSelectAll = table.onSelectAll
        grid.onUndo = workspace.undoManager
        grid.onDoubleClick = { [weak self] in self?.openCursorItem() }
        let gridMenu = NSMenu()
        gridMenu.delegate = self
        grid.menu = gridMenu
        gridScroll.documentView = grid
        gridScroll.hasVerticalScroller = true
        gridScroll.autohidesScrollers = true
        gridScroll.drawsBackground = false
        gridScroll.isHidden = true

        let pathRow = NSStackView(views: [backButton, forwardButton, pathControl, favoriteButton, viewControl])
        pathRow.orientation = .horizontal
        pathRow.spacing = 4

        let tabRow = NSStackView(views: [tabControl, closeTabButton, newTabButton])
        tabRow.orientation = .horizontal
        tabRow.distribution = .fill
        tabRow.spacing = 4

        let stack = NSStackView(views: [tabRow, pathRow, searchField, scrollView, gridScroll, pathLabel])
        stack.orientation = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            tabRow.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 10),
            tabRow.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -10),
            pathRow.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 12),
            pathRow.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -10),
            pathLabel.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 14),
            pathLabel.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -12),
            searchField.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -10),
            scrollView.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            gridScroll.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            gridScroll.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
        ])
    }

    override func layout() {
        super.layout()
        // 좁아지면 수정일을 먼저 숨긴다.
        let hideDate = bounds.width < 300 + fontSize * 16
        if dateColumn.isHidden != hideDate { dateColumn.isHidden = hideDate }
        pathLabel.preferredMaxLayoutWidth = max(0, bounds.width - 26)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        wasActive = nil
        render()
        if window == nil, let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        } else if window != nil, mouseMonitor == nil {
            // Logi Options+ 같은 마우스 프로그램은 옆 버튼을 '쓸어넘기기(swipe)'로 보낸다.
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .swipe]) { [weak self] event in
                MainActor.assumeIsolated { self?.handleMouseSideButton(event) ?? false } ? nil : event
            }
        }
    }

    /// 마우스 뒤로(3번)·앞으로(4번) 버튼과 좌우 쓸어넘기기: 포인터가 있는 패널에서 뒤로·앞으로 간다.
    private func handleMouseSideButton(_ event: NSEvent) -> Bool {
        guard event.window === window, bounds.contains(convert(event.locationInWindow, from: nil)) else { return false }
        if event.type == .swipe {
            // 사파리처럼 deltaX가 양수면 뒤로, 음수면 앞으로.
            guard event.deltaX != 0 else { return false }
            historyClicked(event.deltaX > 0 ? .back : .forward)
            return true
        }
        switch event.buttonNumber {
        case 3: historyClicked(.back)
        case 4: historyClicked(.forward)
        default: return false
        }
        return true
    }

    // MARK: 상태 반영

    private func observe() {
        withObservationTracking {
            render()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func applyFontSize() {
        let size = fontSize
        guard Double(size) != shownFontSize else { return }
        shownFontSize = Double(size)
        table.rowHeight = (size * 1.75).rounded()
        markColumn.width = size + 8
        markColumn.minWidth = size + 8
        markColumn.maxWidth = size + 8
        pathControl.font = .systemFont(ofSize: size - 2)
        // 뒤로·앞으로 버튼은 목록 글자 크기만큼 크게.
        for (button, symbol, title) in [
            (backButton, "chevron.left", "뒤로"), (forwardButton, "chevron.right", "앞으로"),
        ] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
                .withSymbolConfiguration(.init(pointSize: size + 3, weight: .semibold))
        }
        tabControl.font = .systemFont(ofSize: size - 3)
        shownTabs = []
        pathLabel.font = .systemFont(ofSize: size - 2)
        searchField.font = .systemFont(ofSize: size - 1)
        shownItems = []  // 셀을 새 크기로 다시 만든다.
        needsLayout = true
    }

    private func render() {
        let state = panel.state
        let isActive = workspace.activeSide == side
        let filterVisible = panel.isFilterVisible
        applyFontSize()

        renderTabs()
        renderViewMode()
        if pathControl.url?.path != state.folder.path {
            pathControl.url = state.folder
            applyPathIcons()
        }
        if backButton.isEnabled == state.backStack.isEmpty { backButton.isEnabled = !state.backStack.isEmpty }
        if forwardButton.isEnabled == state.forwardStack.isEmpty { forwardButton.isEnabled = !state.forwardStack.isEmpty }
        let fullPath = state.cursorItem?.url.path ?? state.folder.path
        if pathLabel.stringValue != fullPath { pathLabel.stringValue = fullPath }
        let isFavorite = workspace.favorites.contains(state.folder)
        // 바뀐 때만 그림을 바꾼다. 매번 바꾸면 커서만 움직여도 창 전체 배치를 다시 계산한다.
        if isFavorite != shownFavorite {
            shownFavorite = isFavorite
            favoriteButton.image = NSImage(
                systemSymbolName: isFavorite ? "star.fill" : "star",
                accessibilityDescription: isFavorite ? "즐겨찾기에 있음" : "즐겨찾기")
            favoriteButton.contentTintColor = isFavorite ? .systemYellow : .secondaryLabelColor
        }

        let sort = [NSSortDescriptor(key: state.sortKey.rawValue, ascending: state.ascending)]
        if table.sortDescriptors != sort {
            isSyncingSort = true
            table.sortDescriptors = sort
            isSyncingSort = false
        }

        markColumn.isHidden = state.marked.isEmpty
        if isIcons, renaming == nil, state.visible != shownItems || state.marked != shownMarks {
            shownItems = state.visible
            hasParentRow = false
            shownMarks = state.marked
            isSyncingSelection = true
            grid.reloadData()
            isSyncingSelection = false
            shownCursor = nil  // 다시 읽은 뒤 커서 칸이 보이게 한다.
        } else if renaming == nil, hasParentRow == (state.folder.path != "/"), state.visible != shownItems,
            state.marked == shownMarks, state.folderSizes == shownSizes, state.visible.map(\.id) == shownItems.map(\.id)
        {
            // 같은 항목이 같은 순서로 있고 크기·날짜 같은 내용만 바뀌었다(동기화·다른 앱의 저장 등).
            // 바뀐 행만 다시 그려서, 그 사이의 클릭·더블클릭이 끊기지 않게 한다.
            let changed = IndexSet(state.visible.indices.filter { state.visible[$0] != shownItems[$0] }.map { $0 + rowOffset })
            shownItems = state.visible
            table.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
        } else if renaming == nil, state.visible != shownItems || hasParentRow != (state.folder.path != "/") {
            shownItems = state.visible
            hasParentRow = state.folder.path != "/"
            shownMarks = state.marked
            shownSizes = state.folderSizes
            isSyncingSelection = true
            table.reloadData()
            isSyncingSelection = false
        } else if state.folderSizes != shownSizes {
            shownSizes = state.folderSizes
            shownMarks = state.marked
            table.reloadData(
                forRowIndexes: IndexSet(integersIn: 0..<shownItems.count + rowOffset),
                columnIndexes: IndexSet([markColumn, sizeColumn].map { table.column(withIdentifier: $0.identifier) }))
        } else if state.marked != shownMarks {
            shownMarks = state.marked
            table.reloadData(
                forRowIndexes: IndexSet(integersIn: 0..<shownItems.count + rowOffset),
                columnIndexes: IndexSet(integer: table.column(withIdentifier: markColumn.identifier)))
        }
        let cursorChanged = state.cursor != shownCursor
        syncSelection(to: state.cursor)
        if let id = pendingRenameID, id == state.cursor, shownItems.contains(where: { $0.id == id }) {
            pendingRenameID = nil
            startRename()
        }
        if cursorChanged, isControllingPreview { reloadPreview() }
        if cursorChanged, folderPeek != nil, peekedID != state.cursor { closeFolderPeek() }

        let showSearch = filterVisible || !state.filter.isEmpty
        if searchField.isHidden == showSearch { searchField.isHidden = !showSearch }
        if searchField.currentEditor() == nil, searchField.stringValue != state.filter {
            searchField.stringValue = state.filter
        }

        if isActive != wasActive, window != nil {
            wasActive = isActive
            if isActive, searchField.currentEditor() == nil { window?.makeFirstResponder(focusView) }
        }
    }

    private func renderViewMode() {
        let icons = isIcons
        if viewControl.selectedSegment != (icons ? 1 : 0) { viewControl.selectedSegment = icons ? 1 : 0 }
        guard gridScroll.isHidden == icons else {
            if icons { updateGridSize() }
            return
        }
        let hadFocus = window?.firstResponder === table || window?.firstResponder === grid
        scrollView.isHidden = icons
        gridScroll.isHidden = !icons
        shownItems = []  // 새 보기에 처음부터 채운다.
        shownCursor = nil
        if icons { updateGridSize() }
        if hadFocus { window?.makeFirstResponder(focusView) }
    }

    /// 칸 크기는 글자 크기를 따른다.
    private func updateGridSize() {
        let side = (fontSize * 6).rounded()
        guard side != shownGridSize else { return }
        shownGridSize = side
        gridLayout.itemSize = NSSize(width: side + 24, height: side + 12 + fontSize * 2.8)
        shownItems = []
    }

    @objc private func viewModeClicked() {
        activate()
        panel.viewMode = viewControl.selectedSegment == 1 ? .icons : .list
    }

    private func renderTabs() {
        let titles = panel.tabs.indices.map { FileManager.default.displayName(atPath: panel.tabFolder($0).path) }
        if titles != shownTabs {
            shownTabs = titles
            tabControl.segmentCount = titles.count
            for (index, title) in titles.enumerated() {
                tabControl.setLabel(title, forSegment: index)
                tabControl.setToolTip(panel.tabFolder(index).path, forSegment: index)
                let menu = NSMenu()
                let close = NSMenuItem(title: "탭 닫기", action: #selector(closeTabFromMenu(_:)), keyEquivalent: "")
                close.tag = index
                close.target = self
                menu.addItem(close)
                tabControl.setMenu(menu, forSegment: index)
            }
        }
        if tabControl.selectedSegment != panel.selectedTab { tabControl.selectedSegment = panel.selectedTab }
        newTabButton.isEnabled = panel.tabs.count < PanelModel.maxTabs
        // 탭이 하나뿐이면 닫을 탭이 없으니 숨긴다.
        closeTabButton.isHidden = panel.tabs.count < 2
    }

    @objc private func tabClicked() {
        activate()
        if tabControl.selectedSegment != panel.selectedTab { panel.select(tab: tabControl.selectedSegment) }
        window?.makeFirstResponder(focusView)
    }

    @objc private func newTabClicked() { _ = handle(.newTab) }

    @objc private func closeTabClicked() {
        activate()
        if !panel.closeTab() { NSSound.beep() }
        window?.makeFirstResponder(focusView)
    }

    @objc private func closeTabFromMenu(_ sender: NSMenuItem) {
        activate()
        if !panel.closeTab(sender.tag) { NSSound.beep() }
    }

    private func syncSelection(to cursor: FileItem.ID?) {
        let row = cursor.flatMap { id in shownItems.firstIndex { $0.id == id } } ?? -1
        if isIcons {
            let paths: Set<IndexPath> = row >= 0 ? [IndexPath(item: row, section: 0)] : []
            if grid.selectionIndexPaths != paths {
                isSyncingSelection = true
                grid.selectionIndexPaths = paths
                isSyncingSelection = false
            }
            if cursor != shownCursor {
                shownCursor = cursor
                if row >= 0 { grid.scrollToItems(at: paths, scrollPosition: .nearestHorizontalEdge) }
            }
            return
        }
        // 커서가 없으면 ‘..’ 행, 있으면 ‘..’ 행만큼 밀린 자리.
        let tableRow = row >= 0 ? row + rowOffset : (hasParentRow && cursor == nil ? 0 : -1)
        if table.selectedRow != tableRow {
            isSyncingSelection = true
            if tableRow >= 0 {
                table.selectRowIndexes(IndexSet(integer: tableRow), byExtendingSelection: false)
            } else {
                table.deselectAll(nil)
            }
            isSyncingSelection = false
        }
        if cursor != shownCursor {
            shownCursor = cursor
            if tableRow >= 0 { table.scrollRowToVisible(tableRow) }
        }
    }

    // MARK: 명령

    private func activate() {
        if workspace.activeSide != side { workspace.activeSide = side }
    }

    private func handle(_ command: Command) -> Bool {
        activate()
        switch command {
        case .switchPanel: workspace.toggleActive()
        case .enter: openCursorItem()
        case .parent: panel.navigate(.parent)
        case .back: panel.navigate(.back)
        case .forward: panel.navigate(.forward)
        case .toggleMark: panel.toggleMarkAndAdvance()
        case .refresh: panel.navigate(.reload)
        case .filter: showFilter()
        case .toggleHidden: panel.toggleHidden()
        case .escape:
            if folderPeek != nil {
                closeFolderPeek()
            } else if !panel.escape() {
                return false
            }
        case .copy: workspace.request(.copy, from: side)
        case .move: workspace.request(.move, from: side)
        case .trash: workspace.request(.trash, from: side)
        case .deletePermanently: workspace.request(.deletePermanently, from: side)
        case .rename: startRename()
        case .newFolder: createFolder()
        case .newFile: createFile()
        case .duplicate: duplicateTargets()
        case .syncOtherPanel: workspace.syncOtherPanel(from: side)
        case .swapPanels: workspace.swapPanels()
        case .preview: togglePreview()
        case .recursiveSearch: workspace.dialog = .search(side)
        case .goToPath: workspace.dialog = .goToPath(side)
        case .pasteMove: workspace.paste(into: side, move: true)
        case .copyPath: copyPaths()
        case .revealInFinder:
            let urls = panel.state.targets.map(\.url)
            NSWorkspace.shared.activateFileViewerSelecting(urls.isEmpty ? [panel.state.folder] : urls)
        case .calculateSizes:
            var folders = panel.state.targets.filter(\.isFolder)
            if panel.state.marked.isEmpty { folders = panel.state.visible.filter(\.isFolder) }
            guard !folders.isEmpty else { return false }
            panel.calculateSizes(folders)
            workspace.show("폴더 \(folders.count)개의 크기를 계산합니다.")
        case .compare: workspace.compareFolders()
        case .batchRename:
            let items = panel.state.targets
            guard !items.isEmpty else { return false }
            workspace.dialog = .batchRename(items)
        case .compress: workspace.request(.compress, from: side)
        case .extract: workspace.request(.extract, from: side)
        case .info:
            workspace.dialog = .info(panel.state.cursorItem ?? DirectoryReader.item(for: panel.state.folder))
        case .openTerminal: workspace.openTerminal(at: panel.state.folder)
        case .eject: workspace.eject(from: side)
        case .newTab:
            if !panel.newTab() {
                NSSound.beep()
                workspace.show("탭은 패널마다 최대 \(PanelModel.maxTabs)개까지 열 수 있습니다.")
            }
        case .closeTab: return panel.closeTab()
        case .nextTab: return panel.cycleTab(by: 1)
        case .previousTab: return panel.cycleTab(by: -1)
        case .addFavorite: workspace.toggleFavorites(from: side)
        case .toggleView: panel.viewMode = isIcons ? .list : .icons
        }
        return true
    }

    private func openCursorItem() {
        guard let item = panel.state.cursorItem else {
            // ‘..’ 행에서 열기: 상위 폴더로.
            if hasParentRow { panel.navigate(.parent) } else { NSSound.beep() }
            return
        }
        if item.isFolder {
            panel.navigate(.open, to: item.url)
        } else {
            NSWorkspace.shared.open(item.url)
        }
    }

    private func copyPaths() {
        let paths = panel.state.targets.map(\.url.path)
        let text = paths.isEmpty ? panel.state.folder.path : paths.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        workspace.show(paths.count > 1 ? "경로 \(paths.count)개를 복사했습니다." : "경로를 복사했습니다: \(text)")
    }

    // MARK: 이름 변경·새 폴더

    private func startRename() {
        if isIcons {
            renameWithAlert()
            return
        }
        guard renaming == nil, let item = panel.state.cursorItem,
            let row = shownItems.firstIndex(where: { $0.id == item.id }).map({ $0 + rowOffset })
        else {
            NSSound.beep()
            return
        }
        table.scrollRowToVisible(row)
        let column = table.column(withIdentifier: nameColumn.identifier)
        guard let cell = table.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView,
            let field = cell.textField
        else { return }
        let name = item.url.lastPathComponent
        renaming = (item, field)
        workspace.isEditingText = true
        field.stringValue = name
        field.isEditable = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.delegate = self
        window?.makeFirstResponder(field)
        // Finder처럼 확장자를 뺀 부분만 선택한다.
        let base = item.isFolder ? name : (name as NSString).deletingPathExtension
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: (base.isEmpty ? name : base).utf16.count)
    }

    private func finishRename(commit: Bool) {
        guard let (item, field) = renaming else { return }
        let newName = field.stringValue
        renaming = nil
        workspace.isEditingText = false
        if field.currentEditor() != nil { window?.makeFirstResponder(focusView) }
        field.isEditable = false
        field.drawsBackground = false
        field.delegate = nil
        field.stringValue = item.name
        if commit, newName != item.url.lastPathComponent {
            do {
                let renamed = try FileActions.rename(item.url, to: newName)
                workspace.record(ReversibleChange(name: "이름 변경", moves: [.init(from: renamed, to: item.url)]))
                panel.refresh(select: renamed.path)
            } catch {
                NSSound.beep()
                workspace.show(error.localizedDescription)
            }
        }
        render()
    }

    /// 아이콘 보기의 이름 변경: 칸 안에서 고치는 대신 입력 창을 띄운다.
    private func renameWithAlert() {
        guard let item = panel.state.cursorItem, let window else {
            NSSound.beep()
            return
        }
        let name = item.url.lastPathComponent
        let alert = NSAlert()
        alert.messageText = "이름 변경"
        alert.addButton(withTitle: "변경")
        alert.addButton(withTitle: "취소")
        let field = NSTextField(string: name)
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        workspace.isEditingText = true
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.workspace.isEditingText = false
                self.window?.makeFirstResponder(self.focusView)
                let newName = field.stringValue
                guard response == .alertFirstButtonReturn, newName != name else { return }
                do {
                    let renamed = try FileActions.rename(item.url, to: newName)
                    self.workspace.record(ReversibleChange(name: "이름 변경", moves: [.init(from: renamed, to: item.url)]))
                    self.panel.refresh(select: renamed.path)
                } catch {
                    NSSound.beep()
                    self.workspace.show(error.localizedDescription)
                }
            }
        }
        // 확장자를 뺀 부분만 선택한다.
        let base = item.isFolder ? name : (name as NSString).deletingPathExtension
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: (base.isEmpty ? name : base).utf16.count)
    }

    private func createFolder() {
        do {
            let folder = try FileActions.createFolder(in: panel.state.folder)
            workspace.record(ReversibleChange(name: "새로운 폴더", trash: [folder]))
            pendingRenameID = folder.path
            panel.refresh(select: folder.path)
        } catch {
            NSSound.beep()
            workspace.show(error.localizedDescription)
        }
    }

    private func createFile() {
        do {
            let file = try FileActions.createFile(in: panel.state.folder)
            workspace.record(ReversibleChange(name: "새로운 텍스트 파일", trash: [file]))
            pendingRenameID = file.path
            panel.refresh(select: file.path)
        } catch {
            NSSound.beep()
            workspace.show(error.localizedDescription)
        }
    }

    /// ⌘D: 고른 항목을 같은 폴더에 ‘복사본’으로 복제한다. 큰 폴더도 멈추지 않게 따로 복사한다.
    private func duplicateTargets() {
        let sources = panel.state.targets.map(\.url)
        guard !sources.isEmpty else {
            NSSound.beep()
            return
        }
        Task {
            let results = await Task.detached(priority: .userInitiated) {
                sources.map { source in Result(catching: { try FileActions.duplicate(source) }) }
            }.value
            let copies = results.compactMap { try? $0.get() }
            let failures = results.count - copies.count
            workspace.record(ReversibleChange(name: "복제", trash: copies))
            panel.refresh(select: copies.first?.path)
            if failures > 0 {
                NSSound.beep()
                workspace.show("\(failures)개 항목을 복제하지 못했습니다.")
            } else if copies.count > 1 {
                workspace.show("\(copies.count)개 항목을 복제했습니다.")
            }
        }
    }

    private func showFilter() {
        panel.isFilterVisible = true
        searchField.isHidden = false
        workspace.isEditingText = true
        window?.makeFirstResponder(searchField)
    }

    // MARK: 즐겨찾기

    @objc private func showFavorites() {
        activate()
        let menu = NSMenu()
        for (index, folder) in workspace.favorites.folders.enumerated() {
            let item = NSMenuItem(
                title: FavoritesStore.name(for: folder), action: #selector(openFavorite(_:)),
                keyEquivalent: index < 9 ? "\(index + 1)" : "")
            item.keyEquivalentModifierMask = .command
            item.representedObject = folder
            item.target = self
            item.image = NSImage(systemSymbolName: FavoritesStore.symbol(for: folder), accessibilityDescription: nil)
            item.toolTip = folder.path
            menu.addItem(item)
        }
        if !workspace.volumes.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "볼륨"))
            for volume in workspace.volumes {
                let name = (try? volume.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName ?? volume.lastPathComponent
                let item = NSMenuItem(title: name, action: #selector(openFavorite(_:)), keyEquivalent: "")
                item.representedObject = volume
                item.target = self
                item.image = NSImage(systemSymbolName: FavoritesStore.symbol(for: volume), accessibilityDescription: nil)
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        let isFavorite = workspace.favorites.contains(panel.state.folder)
        let toggle = NSMenuItem(
            title: isFavorite ? "현재 폴더를 즐겨찾기에서 빼기" : "현재 폴더를 즐겨찾기에 추가",
            action: #selector(toggleFavorite), keyEquivalent: "t")
        toggle.keyEquivalentModifierMask = [.command, .control]
        toggle.target = self
        menu.addItem(toggle)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: favoriteButton.bounds.maxY + 4), in: favoriteButton)
    }

    private func fillRecentMenu(_ menu: NSMenu) {
        menu.addItem(.sectionHeader(title: "최근 폴더"))
        let folders = workspace.recentFolders.filter { $0.path != panel.state.folder.path }
        if folders.isEmpty {
            let empty = NSMenuItem(title: "없음", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        for folder in folders {
            let item = NSMenuItem(
                title: FileManager.default.displayName(atPath: folder.path), action: #selector(openRecent(_:)), keyEquivalent: "")
            item.representedObject = folder
            item.target = self
            item.image = NSWorkspace.shared.icon(forFile: folder.path)
            item.image?.size = NSSize(width: 16, height: 16)
            item.toolTip = folder.path
            menu.addItem(item)
        }
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let folder = sender.representedObject as? URL else { return }
        workspace.go(to: folder, side: side)
    }

    @objc private func openFavorite(_ sender: NSMenuItem) {
        guard let folder = sender.representedObject as? URL else { return }
        workspace.openFavorite(folder, side: side)
    }

    /// ☆ 메뉴: 경로 옆 별이라 현재 폴더에만 적용한다.
    @objc private func toggleFavorite() {
        let folder = panel.state.folder
        let added = workspace.favorites.toggle(folder, place: workspace.place(side))
        workspace.show("‘\(FavoritesStore.name(for: folder))’을(를) 즐겨찾기\(added ? "에 추가했습니다" : "에서 뺐습니다").")
    }

    /// 우클릭한 폴더(표시가 있으면 표시한 폴더들)를 즐겨찾기에 넣는다. 모두 이미 있으면 뺀다.
    @objc private func toggleFavoriteFolders() { workspace.toggleFavorites(from: side) }

    // MARK: 미리보기

    private var isControllingPreview: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
            && (QLPreviewPanel.shared().dataSource as AnyObject?) === self
    }

    /// Space(클래식 V)·⌘Y: 파일은 Quick Look, 폴더는 직계 항목 목록을 보여 준다. 다시 누르면 닫는다.
    private func togglePreview() {
        let item = panel.state.cursorItem
        let wantsPeek = panel.state.marked.isEmpty && item?.isFolder == true
        // 떠 있는 미리보기는 닫는다. 같은 것을 다시 누른 때만 여기서 끝내고,
        // 다른 항목(파일 미리보기가 떠 있는데 폴더에서 누름 등)이면 닫고 새로 띄운다.
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().orderOut(nil)
            if !wantsPeek { return }
        }
        if folderPeek != nil {
            closeFolderPeek()
            if peekedID == item?.id { return }
        }
        guard let item else {
            NSSound.beep()
            return
        }
        if wantsPeek {
            showFolderPeek(item)
        } else {
            QLPreviewPanel.shared().makeKeyAndOrderFront(nil)
        }
    }

    private func reloadPreview() {
        previewURLs = panel.state.targets.filter { !$0.isFolder }.map(\.url)
        QLPreviewPanel.shared().reloadData()
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    // Quick Look이 메인 스레드에서 부른다.
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
            previewURLs = self.panel.state.targets.filter { !$0.isFolder }.map(\.url)
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }

    private func showFolderPeek(_ item: FileItem) {
        guard let row = shownItems.firstIndex(where: { $0.id == item.id }) else { return }
        let popover = NSPopover()
        // 스스로 닫히는 방식(transient)은 바깥을 누른 첫 클릭을 닫는 데만 쓰고 삼켜서,
        // 미리보기를 띄운 뒤 다른 폴더를 누르면 그 클릭이 씹혔다. 직접 닫고 클릭은 그대로 보낸다.
        popover.behavior = .applicationDefined
        popover.contentViewController = NSHostingController(
            rootView: FolderPeekView(folder: item.url, showHidden: panel.state.showHidden, fontSize: workspace.fontSize))
        if isIcons {
            let frame = grid.frameForItem(at: row)
            popover.show(relativeTo: frame, of: grid, preferredEdge: .maxX)
        } else {
            // 폴더 이름 바로 아래에 띄운다(행 오른쪽 끝에 띄우면 반대편 패널을 가린다).
            let rect = table.rect(ofRow: row + rowOffset)
            let anchor = NSRect(x: rect.minX + fontSize * 2, y: rect.minY, width: fontSize * 8, height: rect.height)
            popover.show(relativeTo: anchor, of: table, preferredEdge: .maxY)
        }
        folderPeek = popover
        peekedID = item.id
        peekMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            MainActor.assumeIsolated {
                // 미리보기 안(목록 스크롤 등)을 누른 것은 그대로 둔다.
                if let self, event.window !== self.folderPeek?.contentViewController?.view.window { self.closeFolderPeek() }
            }
            return event
        }
        peekResignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeFolderPeek() }
        }
    }

    private func closeFolderPeek() {
        folderPeek?.close()
        folderPeek = nil
        if let peekMonitor { NSEvent.removeMonitor(peekMonitor) }
        peekMonitor = nil
        if let peekResignObserver { NotificationCenter.default.removeObserver(peekResignObserver) }
        peekResignObserver = nil
    }

    // MARK: 마우스

    @objc private func backClicked() { historyClicked(.back) }
    @objc private func forwardClicked() { historyClicked(.forward) }

    private func historyClicked(_ kind: PanelState.NavigationKind) {
        activate()
        panel.navigate(kind)
        window?.makeFirstResponder(focusView)
    }

    /// 경로 막대가 디스크·특수 폴더 아이콘을 그릴 때 화면이 0.4초쯤 멈추므로(응용 프로그램 폴더 등),
    /// 아이콘은 따로 만들어 둔 그림으로 바꿔 끼운다. 아직 없으면 기본 폴더 그림을 쓰고, 다 되면 다시 끼운다.
    private func applyPathIcons() {
        let shown = pathControl.url?.path
        for item in pathControl.pathItems {
            guard let url = item.url else { continue }
            item.image = PathIcons.image(for: url) { [weak self] in
                guard let self, self.pathControl.url?.path == shown else { return }
                self.applyPathIcons()
            }
        }
    }

    @objc private func pathClicked() {
        guard let url = pathControl.clickedPathItem?.url, url.path != panel.state.folder.path else { return }
        activate()
        panel.navigate(.open, to: url)
    }

    @objc private func doubleClicked() {
        guard table.clickedRow >= 0 else { return }
        if hasParentRow, table.clickedRow == 0 {
            panel.navigate(.parent)
            return
        }
        openCursorItem()
    }

    @objc private func contextCommand(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let command = Command(rawValue: raw) else { return }
        _ = handle(command)
    }

    @objc private func contextCopy() { _ = workspace.copyToPasteboard(from: side) }
    @objc private func contextPaste() { workspace.paste(into: side, move: false) }
}

// MARK: - 목록

extension PanelView: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { shownItems.count + rowOffset }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn else { return nil }
        let size = fontSize
        if hasParentRow, row == 0 { return parentRowCell(tableColumn) }
        guard let index = itemIndex(row: row) else { return nil }
        let item = shownItems[index]
        switch tableColumn.identifier {
        case markColumn.identifier:
            let cell = makeCell("mark", text: false, image: size)
            let isMarked = shownMarks.contains(item.id)
            cell.imageView?.image = isMarked ? Self.markImage : nil
            cell.setAccessibilityLabel(isMarked ? "표시됨" : nil)
            return cell
        case nameColumn.identifier:
            let cell = makeCell("name", text: true, image: size + 3)
            cell.textField?.font = .systemFont(ofSize: size)
            cell.textField?.attributedStringValue = Tags.title(item.name, tags: item.tags, size: size, cloud: item.cloud)
            cell.textField?.lineBreakMode = .byTruncatingMiddle  // 확장자가 남도록 가운데를 줄인다
            cell.imageView?.image = IconCache.icon(for: item)
            cell.imageView?.contentTintColor = nil  // ‘..’ 행에 썼던 셀을 다시 쓸 때
            cell.toolTip = item.url.path
            return cell
        case sizeColumn.identifier:
            let cell = makeCell("size", text: true, image: nil)
            cell.textField?.stringValue = panel.state.size(of: item).map {
                ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
            } ?? "--"
            cell.textField?.alignment = .right
            cell.textField?.textColor = .secondaryLabelColor
            cell.textField?.font = .monospacedDigitSystemFont(ofSize: size - 1, weight: .regular)
            return cell
        case dateColumn.identifier:
            let cell = makeCell("date", text: true, image: nil)
            cell.textField?.stringValue = item.modified.map(Self.dateFormatter.string(from:)) ?? "--"
            cell.textField?.textColor = .secondaryLabelColor
            cell.textField?.font = .monospacedDigitSystemFont(ofSize: size - 1, weight: .regular)
            return cell
        default:
            return nil
        }
    }

    // MARK: 끌어서 놓기

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        itemIndex(row: row).map { shownItems[$0].url as NSURL }
    }

    /// 표시된 항목을 끌면 표시 항목 전체를 넘긴다.
    func tableView(
        _ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
        forRowIndexes rowIndexes: IndexSet
    ) {
        guard let row = rowIndexes.first, let index = itemIndex(row: row), shownMarks.contains(shownItems[index].id) else { return }
        session.draggingPasteboard.clearContents()
        session.draggingPasteboard.writeObjects(panel.state.targets.map { $0.url as NSURL })
        session.draggingFormation = .stack
    }

    func tableView(
        _ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
        proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        let urls = Self.draggedURLs(info)
        guard !urls.isEmpty else { return [] }
        let target = dropTarget(row: row, operation: dropOperation, urls: urls)
        if target == panel.state.folder { tableView.setDropRow(-1, dropOperation: .on) }
        if OperationCheck.problem(kind: .copy, sources: urls, destination: target) != nil { return [] }
        return Self.dropKind(info, urls: urls, target: target) == .move ? .move : .copy
    }

    func tableView(
        _ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
        dropOperation: NSTableView.DropOperation
    ) -> Bool {
        let urls = Self.draggedURLs(info)
        guard !urls.isEmpty else { return false }
        let target = dropTarget(row: row, operation: dropOperation, urls: urls)
        let sourceFolder = urls[0].deletingLastPathComponent().path
        let sourceSide = [side, side.other].first { workspace.panel($0).state.folder.path == sourceFolder }
        activate()
        workspace.confirm(OperationDraft(
            kind: Self.dropKind(info, urls: urls, target: target), items: urls.map(DirectoryReader.item(for:)),
            destination: target, hiddenCount: 0, sourceSide: sourceSide))
        return true
    }

    /// 폴더 행 위에 놓으면 그 폴더, 그 밖에는 패널의 현재 폴더.
    private func dropTarget(row: Int, operation: NSTableView.DropOperation, urls: [URL]) -> URL {
        // ‘..’ 행에 놓으면 상위 폴더로.
        if operation == .on, hasParentRow, row == 0 { return panel.state.folder.deletingLastPathComponent() }
        if operation == .on, let index = itemIndex(row: row), shownItems[index].isFolder,
            !urls.contains(where: { $0.path == shownItems[index].url.path })
        {
            return shownItems[index].url
        }
        return panel.state.folder
    }

    /// Finder와 같은 규칙: 같은 볼륨이면 이동, 다른 볼륨이면 복사. ⌥는 복사, ⌘는 (같은 볼륨이면) 이동.
    private static func dropKind(_ info: any NSDraggingInfo, urls: [URL], target: URL) -> OperationKind {
        let mask = info.draggingSourceOperationMask
        if mask == .copy { return .copy }
        return OperationCheck.sameVolume(urls[0].deletingLastPathComponent(), target) ? .move : .copy
    }

    private static func draggedURLs(_ info: any NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard !isSyncingSelection, row >= 0 else { return }
        if hasParentRow, row == 0 {
            if panel.state.cursor != nil { panel.clearCursor() }
        } else if let index = itemIndex(row: row) {
            panel.setCursor(shownItems[index].id)
        }
    }

    /// ‘..’ 행: 이름 칸에만 ‘..’과 위쪽 화살표, 나머지 칸은 비운다.
    private func parentRowCell(_ column: NSTableColumn) -> NSView? {
        let size = fontSize
        switch column.identifier {
        case nameColumn.identifier:
            let cell = makeCell("name", text: true, image: size + 3)
            cell.textField?.font = .systemFont(ofSize: size)
            cell.textField?.stringValue = ".."
            cell.imageView?.image = NSImage(systemSymbolName: "arrow.turn.left.up", accessibilityDescription: "상위 폴더")
            cell.imageView?.contentTintColor = .secondaryLabelColor
            cell.toolTip = "상위 폴더: " + panel.state.folder.deletingLastPathComponent().path
            return cell
        case markColumn.identifier:
            let cell = makeCell("mark", text: false, image: size)
            cell.imageView?.image = nil
            return cell
        default:
            let cell = makeCell(column.identifier.rawValue, text: true, image: nil)
            cell.textField?.stringValue = ""
            return cell
        }
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !isSyncingSort, let first = table.sortDescriptors.first,
            let key = first.key.flatMap(SortKey.init(rawValue:))
        else { return }
        panel.setSort(key, ascending: first.ascending)
    }

    private static let markImage: NSImage? = NSImage(
        systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "표시됨"
    )?.withSymbolConfiguration(.init(paletteColors: [.white, .controlAccentColor]))

    /// 셀 식별자에 글자 크기를 넣어, 크기를 바꾸면 새 크기의 셀을 만든다.
    private func makeCell(_ id: String, text: Bool, image: CGFloat?) -> NSTableCellView {
        let identifier = NSUserInterfaceItemIdentifier("\(id)-\(Int(fontSize))")
        if let reused = table.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView { return reused }

        let cell = NSTableCellView()
        cell.identifier = identifier
        var leading = cell.leadingAnchor
        var constraints: [NSLayoutConstraint] = []
        if let image {
            let imageView = NSImageView()
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(imageView)
            cell.imageView = imageView
            constraints += [
                imageView.widthAnchor.constraint(equalToConstant: image),
                imageView.heightAnchor.constraint(equalToConstant: image),
                imageView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                text
                    ? imageView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2)
                    : imageView.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
            ]
            leading = imageView.trailingAnchor
        }
        if text {
            let field = NSTextField(labelWithString: "")
            field.translatesAutoresizingMaskIntoConstraints = false
            field.lineBreakMode = .byTruncatingTail
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            cell.addSubview(field)
            cell.textField = field
            constraints += [
                field.leadingAnchor.constraint(equalTo: leading, constant: image == nil ? 2 : 6),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ]
        }
        NSLayoutConstraint.activate(constraints)
        return cell
    }
}

// MARK: - 우클릭 메뉴

extension PanelView: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        activate()
        if menu === recentMenu {
            fillRecentMenu(menu)
            return
        }
        // ‘..’ 행을 우클릭하면 빈 곳과 같은 메뉴.
        let row = isIcons ? grid.clickedIndex : (itemIndex(row: table.clickedRow) ?? -1)
        // 표시되지 않은 행을 누르면 그 행으로 커서를 옮긴다(Finder와 같다).
        if row >= 0, row < shownItems.count, !shownMarks.contains(shownItems[row].id) {
            panel.setCursor(shownItems[row].id)
        }
        func add(_ title: String, _ command: Command) {
            let item = NSMenuItem(title: title, action: #selector(contextCommand(_:)), keyEquivalent: "")
            item.representedObject = command.rawValue
            item.target = self
            menu.addItem(item)
        }
        if row >= 0 {
            add("열기", .enter)
            if let openWith = openWithMenu() { menu.addItem(openWith) }
            add("미리보기", .preview)
            add("Finder에서 보기", .revealInFinder)
            add("경로 복사", .copyPath)
            addCloudItems(to: menu)
            let folders = panel.state.targets.filter(\.isFolder).map(\.url)
            if !folders.isEmpty {
                let allFavorite = folders.allSatisfy(workspace.favorites.contains)
                let favorite = NSMenuItem(
                    title: allFavorite ? "즐겨찾기에서 빼기" : "즐겨찾기에 추가", action: #selector(toggleFavoriteFolders),
                    keyEquivalent: "")
                favorite.target = self
                menu.addItem(favorite)
            }
            menu.addItem(.separator())
            add("이름 변경", .rename)
            add("복제", .duplicate)
            add("반대편에 복사…", .copy)
            add("반대편으로 이동…", .move)
            add("반대편에 압축", .compress)
            if panel.state.targets.contains(where: { Archive.canExtract($0.url) }) { add("반대편에 압축 풀기", .extract) }
            add("일괄 이름 변경…", .batchRename)
            let copy = NSMenuItem(title: "클립보드에 복사", action: #selector(contextCopy), keyEquivalent: "")
            copy.target = self
            menu.addItem(copy)
            menu.addItem(.separator())
            add("휴지통으로 이동", .trash)
            add("영구 삭제…", .deletePermanently)
            menu.addItem(.separator())
            add("정보 보기", .info)
            menu.addItem(tagMenu())
        } else {
            add("새로운 폴더", .newFolder)
            add("새로운 텍스트 파일", .newFile)
            let paste = NSMenuItem(title: "붙여넣기", action: #selector(contextPaste), keyEquivalent: "")
            paste.target = self
            paste.isEnabled = !Workspace.pasteboardFiles.isEmpty
            menu.autoenablesItems = false
            menu.addItem(paste)
            add("Finder에서 보기", .revealInFinder)
            add("경로 복사", .copyPath)
            menu.addItem(.separator())
            let current = NSMenuItem(
                title: workspace.favorites.contains(panel.state.folder) ? "현재 폴더를 즐겨찾기에서 빼기" : "현재 폴더를 즐겨찾기에 추가",
                action: #selector(toggleFavorite), keyEquivalent: "")
            current.target = self
            menu.addItem(current)
            add("터미널에서 열기", .openTerminal)
            add("폴더 크기 계산", .calculateSizes)
            add("두 폴더 비교", .compare)
            add("새 탭", .newTab)
        }
    }

    /// Finder 색상 태그를 켜고 끈다. 대상이 모두 가진 태그에는 체크가 붙는다.
    private func tagMenu() -> NSMenuItem {
        let targets = panel.state.targets
        let root = NSMenuItem(title: "태그", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for (tag, color) in Tags.labels {
            let item = NSMenuItem(title: tag.name, action: #selector(toggleTag(_:)), keyEquivalent: "")
            item.target = self
            item.tag = tag.color
            item.representedObject = tag.name
            item.image = Tags.dot(color, size: 12)
            item.state = !targets.isEmpty && targets.allSatisfy { $0.tags.contains { $0.color == tag.color } } ? .on : .off
            submenu.addItem(item)
        }
        root.submenu = submenu
        return root
    }

    @objc private func toggleTag(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        do {
            try FileTags.toggle(FileTag(name: name, color: sender.tag), on: panel.state.targets.map { ($0.url, $0.tags) })
        } catch {
            NSSound.beep()
            workspace.show("태그를 바꾸지 못했습니다. \(error.localizedDescription)")
        }
        panel.refresh()
    }
}

// MARK: - Quick Look

extension PanelView: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURLs.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        previewURLs[index] as NSURL
    }

    /// 미리보기가 떠 있는 동안에도 화살표·표시 키는 목록이 받는다.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        focusView.keyDown(with: event)
        return true
    }
}

// MARK: - 필터 칸

extension PanelView: NSSearchFieldDelegate {
    func controlTextDidBeginEditing(_ obj: Notification) {
        activate()
        workspace.isEditingText = true
    }

    func controlTextDidChange(_ obj: Notification) {
        guard obj.object as AnyObject? === searchField else { return }
        panel.setFilter(searchField.stringValue)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard obj.object as AnyObject? === searchField else {
            // 이름 칸에서 다른 곳을 누르면 Finder처럼 확정한다.
            finishRename(commit: true)
            return
        }
        workspace.isEditingText = false
        if searchField.stringValue.isEmpty { panel.isFilterVisible = false }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // 한글 조합 중인 Return·Esc는 입력기에 맡긴다. 조합 확정이 열기·복사로 이어지지 않는다.
        if textView.hasMarkedText() { return false }
        if control !== searchField {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                finishRename(commit: true)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                finishRename(commit: false)
                return true
            default:
                return false
            }
        }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)):
            // Return은 목록으로 돌아가기만 한다. 파일을 열지 않는다.
            window?.makeFirstResponder(focusView)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            searchField.stringValue = ""
            panel.setFilter("")
            panel.isFilterVisible = false
            window?.makeFirstResponder(focusView)
            return true
        default:
            return false
        }
    }
}

// MARK: - 폴더 미리보기

/// Space로 보는 폴더 미리보기: 직계 항목을 최대 200개까지 크기·수정일과 함께 보여 준다. 하위 폴더 용량은 계산하지 않는다.
struct FolderPeekView: View {
    let folder: URL
    let showHidden: Bool
    let fontSize: Double
    @State private var items: [FileItem]?
    @State private var total = 0
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(FileManager.default.displayName(atPath: folder.path), systemImage: "folder")
                    .font(.system(size: fontSize, weight: .semibold))
                Spacer()
                if items != nil { Text("항목 \(total)개").foregroundStyle(.secondary) }
            }
            if let error {
                Text(error).foregroundStyle(.secondary)
            } else if let items {
                if items.isEmpty {
                    Text("비어 있음").foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(items) { item in
                                HStack {
                                    Image(nsImage: IconCache.icon(for: item))
                                        .resizable()
                                        .frame(width: fontSize + 2, height: fontSize + 2)
                                    Text(item.name).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 12)
                                    Text(item.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "--")
                                        .foregroundStyle(.secondary).monospacedDigit()
                                        .frame(width: fontSize * 5, alignment: .trailing)
                                    Text(item.modified.map { $0.formatted(date: .numeric, time: .omitted) } ?? "")
                                        .foregroundStyle(.secondary).monospacedDigit()
                                        .frame(width: fontSize * 6.5, alignment: .trailing)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // 스크롤 칸은 스스로 높이를 정하지 않아 한 줄로 줄어드므로, 항목 수만큼 높이를 준다(최대 480).
                    .frame(height: min(480, CGFloat(items.count) * (fontSize * 1.35 + 4) + 4))
                }
                if total > items.count {
                    Text("외 \(total - items.count)개").foregroundStyle(.secondary)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .font(.system(size: fontSize - 1))
        .padding(14)
        .frame(width: max(460, fontSize * 32))
        .task {
            let folder = folder
            let result = await Task.detached { Result(catching: { try DirectoryReader.read(folder) }) }.value
            switch result {
            case .success(let all):
                let visible = all.filter { showHidden || !$0.isHidden }.sorted(by: FileItem.order(by: .name, ascending: true))
                total = visible.count
                items = Array(visible.prefix(200))
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
    }
}

// MARK: - 태그

/// Finder의 색상 태그(빨간색·주황색 …). 색 번호(1~7)와 이름은 시스템 설정을 따른다.
@MainActor
enum Tags {
    /// (태그, 색) 일곱 가지. 번호 0(색 없음)은 뺀다.
    static var labels: [(FileTag, NSColor)] {
        let workspace = NSWorkspace.shared
        return zip(workspace.fileLabels, workspace.fileLabelColors).enumerated().dropFirst().map {
            (FileTag(name: $1.0, color: $0), $1.1)
        }
    }

    static func color(_ number: Int) -> NSColor? {
        let colors = NSWorkspace.shared.fileLabelColors
        return number > 0 && number < colors.count ? colors[number] : nil
    }

    /// 이름 뒤에 색상 태그 점을 붙인다. 가운데를 줄여 점이 잘리지 않게 한다.
    static func title(_ name: String, tags: [FileTag], size: CGFloat, cloud: CloudStatus? = nil) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        let text = NSMutableAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
        ])
        let colors = tags.compactMap { color($0.color) }
        if !colors.isEmpty {
            text.append(NSAttributedString(string: " "))
            for color in colors {
                text.append(NSAttributedString(string: "●", attributes: [
                    .font: NSFont.systemFont(ofSize: size * 0.7), .foregroundColor: color, .paragraphStyle: paragraph,
                ]))
            }
        }
        // 클라우드 동기화 상태: 클라우드에만 있음·내려받는 중·올리는 중. 내려받아 둔 파일은 표시하지 않는다(Finder와 같다).
        let symbol: (String, String)? = switch cloud {
        case .cloudOnly: ("icloud", "클라우드에만 있음")
        case .downloading: ("icloud.and.arrow.down", "내려받는 중")
        case .uploading: ("icloud.and.arrow.up", "올리는 중")
        case .downloaded, nil: nil
        }
        if let (name, label) = symbol,
            let image = NSImage(systemSymbolName: name, accessibilityDescription: label)?
                .withSymbolConfiguration(.init(pointSize: size * 0.85, weight: .regular))?
                .withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor]))
        {
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(x: 0, y: -size * 0.15, width: image.size.width, height: image.size.height)
            text.append(NSAttributedString(string: "  "))
            text.append(NSAttributedString(attachment: attachment))
        }
        return text
    }

    static func dot(_ color: NSColor, size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }
}

// MARK: - 아이콘

/// 경로 막대용 작은 아이콘. Quick Look으로 따로 만들어 비트맵으로 들고 있는다.
@MainActor
enum PathIcons {
    private static var cache: [String: NSImage] = [:]
    private static var loading: Set<String> = []
    /// 기본 폴더 그림. 한 번만 비트맵으로 만든다.
    private static let placeholder: NSImage = {
        let size = NSSize(width: 16, height: 16)
        let image = NSImage(size: size, flipped: false) { rect in
            NSWorkspace.shared.icon(for: .folder).draw(in: rect)
            return true
        }
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        return NSImage(cgImage: cg, size: size)
    }()

    static func image(for url: URL, loaded: @escaping @MainActor () -> Void) -> NSImage {
        if let cached = cache[url.path] { return cached }
        if !loading.contains(url.path) {
            loading.insert(url.path)
            let request = QLThumbnailGenerator.Request(
                fileAt: url, size: CGSize(width: 16, height: 16),
                scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .icon)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                let cgImage = representation?.cgImage
                Task { @MainActor in
                    loading.remove(url.path)
                    guard let cgImage else { return }
                    cache[url.path] = NSImage(cgImage: cgImage, size: NSSize(width: 16, height: 16))
                    loaded()
                }
            }
        }
        return placeholder
    }
}

/// 파일마다 디스크를 읽지 않도록 종류별로 아이콘을 재사용한다. 앱 번들만 개별 아이콘을 읽는다.
@MainActor
enum IconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(for item: FileItem) -> NSImage {
        let key: String
        if item.isFolder {
            key = "public.folder"
        } else if item.isPackage {
            key = item.id
        } else {
            key = "ext:" + item.url.pathExtension.lowercased()
        }
        if let cached = cache[key] { return cached }

        let icon: NSImage
        if item.isFolder {
            icon = NSWorkspace.shared.icon(for: .folder)
        } else if item.isPackage {
            icon = NSWorkspace.shared.icon(forFile: item.url.path)
        } else {
            let type = UTType(filenameExtension: item.url.pathExtension) ?? .data
            icon = NSWorkspace.shared.icon(for: type)
        }
        cache[key] = icon
        return icon
    }
}

// MARK: - 아이콘 보기

extension PanelView: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { shownItems.count }

    func collectionView(
        _ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath
    ) -> NSCollectionViewItem {
        let cell = collectionView.makeItem(withIdentifier: FileGridItem.identifier, for: indexPath)
        if let cell = cell as? FileGridItem, indexPath.item < shownItems.count {
            let item = shownItems[indexPath.item]
            cell.configure(item, marked: shownMarks.contains(item.id), fontSize: fontSize)
        }
        return cell
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard !isSyncingSelection, let index = indexPaths.first?.item, index < shownItems.count else { return }
        panel.setCursor(shownItems[index].id)
    }
}

// MARK: - 다음으로 열기·클라우드

extension PanelView {
    /// 우클릭 ‘다음으로 열기’: 고른 파일을 열 수 있는 앱들. 기본 앱이 맨 위.
    fileprivate func openWithMenu() -> NSMenuItem? {
        let files = panel.state.targets.filter { !$0.isFolder }.map(\.url)
        guard let first = files.first else { return nil }
        let system = NSWorkspace.shared
        let preferred = system.urlForApplication(toOpen: first)
        var seen: Set<String> = []
        let apps = ([preferred].compactMap { $0 } + system.urlsForApplications(toOpen: first))
            .filter { seen.insert($0.path).inserted }
            .prefix(30)
        let root = NSMenuItem(title: "다음으로 열기", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for app in apps {
            let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
            let item = NSMenuItem(
                title: app == preferred ? "\(name) (기본)" : name, action: #selector(openWithApp(_:)), keyEquivalent: "")
            item.representedObject = app
            item.target = self
            let icon = system.icon(forFile: app.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            submenu.addItem(item)
            if app == preferred, apps.count > 1 { submenu.addItem(.separator()) }
        }
        submenu.addItem(.separator())
        let other = NSMenuItem(title: "다른 앱…", action: #selector(openWithOtherApp), keyEquivalent: "")
        other.target = self
        submenu.addItem(other)
        root.submenu = submenu
        return root
    }

    @objc private func openWithApp(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? URL else { return }
        open(files: panel.state.targets.filter { !$0.isFolder }.map(\.url), with: app)
    }

    @objc private func openWithOtherApp() {
        let files = panel.state.targets.filter { !$0.isFolder }.map(\.url)
        guard !files.isEmpty, let window else { return }
        let chooser = NSOpenPanel()
        chooser.directoryURL = URL(filePath: "/Applications", directoryHint: .isDirectory)
        chooser.allowedContentTypes = [.application]
        chooser.prompt = "열기"
        chooser.message = "\(files.count == 1 ? "‘\(files[0].lastPathComponent)’" : "파일 \(files.count)개")을(를) 열 앱을 고르세요."
        chooser.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let app = chooser.url else { return }
                self?.open(files: files, with: app)
            }
        }
    }

    private func open(files: [URL], with app: URL) {
        let workspace = workspace
        NSWorkspace.shared.open(files, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let message = error?.localizedDescription else { return }
            Task { @MainActor in workspace.show("열지 못했습니다. \(message)") }
        }
    }

    /// 클라우드 폴더에서: 클라우드에만 있는 항목은 ‘지금 내려받기’, 내려받은 항목은 ‘다운로드 제거’.
    fileprivate func addCloudItems(to menu: NSMenu) {
        let targets = panel.state.targets
        if targets.contains(where: { $0.cloud == .cloudOnly }) {
            let item = NSMenuItem(title: "지금 내려받기", action: #selector(downloadFromCloud), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        if targets.contains(where: { $0.cloud == .downloaded }) {
            let item = NSMenuItem(title: "다운로드 제거", action: #selector(evictFromCloud), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
    }

    @objc private func downloadFromCloud() {
        let urls = panel.state.targets.filter { $0.cloud == .cloudOnly }.map(\.url)
        let failures = urls.filter { (try? FileManager.default.startDownloadingUbiquitousItem(at: $0)) == nil }
        workspace.show(failures.isEmpty
            ? "\(urls.count)개 항목을 내려받기 시작했습니다."
            : "‘\(failures[0].lastPathComponent)’을(를) 내려받지 못했습니다.")
        refreshWhileSyncing()
    }

    @objc private func evictFromCloud() {
        let urls = panel.state.targets.filter { $0.cloud == .downloaded }.map(\.url)
        let failures = urls.filter { (try? FileManager.default.evictUbiquitousItem(at: $0)) == nil }
        workspace.show(failures.isEmpty
            ? "\(urls.count)개 항목의 다운로드를 제거했습니다. 파일은 클라우드에 남아 있습니다."
            : "‘\(failures[0].lastPathComponent)’의 다운로드를 제거하지 못했습니다. 동기화가 끝나지 않았거나 열려 있을 수 있습니다.")
        refreshWhileSyncing()
    }

    /// 동기화 상태 변화는 폴더 감시로 알 수 없어, 잠시 몇 번 다시 읽는다.
    private func refreshWhileSyncing() {
        let panel = panel
        let folder = panel.state.folder
        Task {
            for seconds in [1, 3, 8, 20] {
                try? await Task.sleep(for: .seconds(seconds))
                guard panel.state.folder == folder else { return }
                panel.refresh()
            }
        }
    }
}
