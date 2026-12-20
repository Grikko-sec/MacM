import AppKit
import MacMCore
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

/// 패널 하나: 경로 막대와 전체 경로, 필터 칸, 파일 목록. 시스템 컨트롤과 의미 기반 색만 쓴다.
final class PanelView: NSView {
    private let workspace: Workspace
    private let side: Side
    private var panel: PanelModel { workspace.panel(side) }

    private let tabControl = NSSegmentedControl()
    private let newTabButton = NSButton()
    private let pathControl = NSPathControl()
    private let favoriteButton = NSButton()
    private let pathLabel = NSTextField(wrappingLabelWithString: "")
    private let searchField = NSSearchField()
    private let scrollView = NSScrollView()
    private let table = FileTableView()
    private let markColumn = NSTableColumn(identifier: .init("mark"))
    private let nameColumn = NSTableColumn(identifier: .init("name"))
    private let sizeColumn = NSTableColumn(identifier: .init("size"))
    private let dateColumn = NSTableColumn(identifier: .init("date"))

    private var shownItems: [FileItem] = []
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

        let pathRow = NSStackView(views: [pathControl, favoriteButton])
        pathRow.orientation = .horizontal
        pathRow.spacing = 4

        let tabRow = NSStackView(views: [tabControl, newTabButton])
        tabRow.orientation = .horizontal
        tabRow.distribution = .fill
        tabRow.spacing = 4

        let stack = NSStackView(views: [tabRow, pathRow, searchField, scrollView, pathLabel])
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
        if pathControl.url?.path != state.folder.path { pathControl.url = state.folder }
        let fullPath = state.cursorItem?.url.path ?? state.folder.path
        if pathLabel.stringValue != fullPath { pathLabel.stringValue = fullPath }
        let isFavorite = workspace.favorites.contains(state.folder)
        favoriteButton.image = NSImage(
            systemSymbolName: isFavorite ? "star.fill" : "star",
            accessibilityDescription: isFavorite ? "즐겨찾기에 있음" : "즐겨찾기")
        favoriteButton.contentTintColor = isFavorite ? .systemYellow : .secondaryLabelColor

        let sort = [NSSortDescriptor(key: state.sortKey.rawValue, ascending: state.ascending)]
        if table.sortDescriptors != sort {
            isSyncingSort = true
            table.sortDescriptors = sort
            isSyncingSort = false
        }

        markColumn.isHidden = state.marked.isEmpty
        if renaming == nil, state.visible != shownItems {
            shownItems = state.visible
            shownMarks = state.marked
            shownSizes = state.folderSizes
            isSyncingSelection = true
            table.reloadData()
            isSyncingSelection = false
        } else if state.folderSizes != shownSizes {
            shownSizes = state.folderSizes
            shownMarks = state.marked
            table.reloadData(
                forRowIndexes: IndexSet(integersIn: 0..<shownItems.count),
                columnIndexes: IndexSet([markColumn, sizeColumn].map { table.column(withIdentifier: $0.identifier) }))
        } else if state.marked != shownMarks {
            shownMarks = state.marked
            table.reloadData(
                forRowIndexes: IndexSet(integersIn: 0..<shownItems.count),
                columnIndexes: IndexSet(integer: table.column(withIdentifier: markColumn.identifier)))
        }
        let cursorChanged = state.cursor != shownCursor
        syncSelection(to: state.cursor)
        if let id = pendingRenameID, id == state.cursor, shownItems.contains(where: { $0.id == id }) {
            pendingRenameID = nil
            startRename()
        }
        if cursorChanged, isControllingPreview { reloadPreview() }

        let showSearch = filterVisible || !state.filter.isEmpty
        if searchField.isHidden == showSearch { searchField.isHidden = !showSearch }
        if searchField.currentEditor() == nil, searchField.stringValue != state.filter {
            searchField.stringValue = state.filter
        }

        if isActive != wasActive, window != nil {
            wasActive = isActive
            if isActive, searchField.currentEditor() == nil { window?.makeFirstResponder(table) }
        }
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
    }

    @objc private func tabClicked() {
        activate()
        if tabControl.selectedSegment != panel.selectedTab { panel.select(tab: tabControl.selectedSegment) }
        window?.makeFirstResponder(table)
    }

    @objc private func newTabClicked() { _ = handle(.newTab) }

    @objc private func closeTabFromMenu(_ sender: NSMenuItem) {
        activate()
        if !panel.closeTab(sender.tag) { NSSound.beep() }
    }

    private func syncSelection(to cursor: FileItem.ID?) {
        let row = cursor.flatMap { id in shownItems.firstIndex { $0.id == id } } ?? -1
        if table.selectedRow != row {
            isSyncingSelection = true
            if row >= 0 {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            } else {
                table.deselectAll(nil)
            }
            isSyncingSelection = false
        }
        if cursor != shownCursor {
            shownCursor = cursor
            if row >= 0 { table.scrollRowToVisible(row) }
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
            if !panel.escape() { return false }
        case .copy: workspace.request(.copy, from: side)
        case .move: workspace.request(.move, from: side)
        case .trash: workspace.request(.trash, from: side)
        case .deletePermanently: workspace.request(.deletePermanently, from: side)
        case .rename: startRename()
        case .newFolder: createFolder()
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
        case .addFavorite:
            let added = workspace.favorites.toggle(panel.state.folder)
            workspace.show(added ? "‘\(panel.displayName)’을(를) 즐겨찾기에 추가했습니다." : "‘\(panel.displayName)’을(를) 즐겨찾기에서 뺐습니다.")
        }
        return true
    }

    private func openCursorItem() {
        guard let item = panel.state.cursorItem else {
            NSSound.beep()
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
        guard renaming == nil, let item = panel.state.cursorItem,
            let row = shownItems.firstIndex(where: { $0.id == item.id })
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
        if field.currentEditor() != nil { window?.makeFirstResponder(table) }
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

    @objc private func openFavorite(_ sender: NSMenuItem) {
        guard let folder = sender.representedObject as? URL else { return }
        panel.navigate(.open, to: folder)
    }

    @objc private func toggleFavorite() { _ = handle(.addFavorite) }

    /// 우클릭한 폴더(표시가 있으면 표시한 폴더들)를 즐겨찾기에 넣는다. 모두 이미 있으면 뺀다.
    @objc private func toggleFavoriteFolders() {
        let folders = panel.state.targets.filter(\.isFolder)
        let remove = folders.allSatisfy { workspace.favorites.contains($0.url) }
        for folder in folders where workspace.favorites.contains(folder.url) == remove {
            workspace.favorites.toggle(folder.url)
        }
        let subject = folders.count == 1 ? "‘\(folders[0].name)’" : "폴더 \(folders.count)개"
        workspace.show(remove ? "\(subject)을(를) 즐겨찾기에서 뺐습니다." : "\(subject)을(를) 즐겨찾기에 추가했습니다.")
    }

    // MARK: 미리보기

    private var isControllingPreview: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
            && (QLPreviewPanel.shared().dataSource as AnyObject?) === self
    }

    /// Space(클래식 V)·⌘Y: 파일은 Quick Look, 폴더는 직계 항목 목록을 보여 준다. 다시 누르면 닫는다.
    private func togglePreview() {
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().orderOut(nil)
            return
        }
        if let peek = folderPeek, peek.isShown {
            peek.close()
            return
        }
        guard let item = panel.state.cursorItem else {
            NSSound.beep()
            return
        }
        if panel.state.marked.isEmpty, item.isFolder {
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
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(
            rootView: FolderPeekView(folder: item.url, showHidden: panel.state.showHidden, fontSize: workspace.fontSize))
        popover.show(relativeTo: table.rect(ofRow: row), of: table, preferredEdge: .maxX)
        folderPeek = popover
    }

    // MARK: 마우스

    @objc private func pathClicked() {
        guard let url = pathControl.clickedPathItem?.url, url.path != panel.state.folder.path else { return }
        activate()
        panel.navigate(.open, to: url)
    }

    @objc private func doubleClicked() {
        guard table.clickedRow >= 0 else { return }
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
    func numberOfRows(in tableView: NSTableView) -> Int { shownItems.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, row < shownItems.count else { return nil }
        let item = shownItems[row]
        let size = fontSize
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
            cell.textField?.attributedStringValue = Tags.title(item.name, tags: item.tags, size: size)
            cell.textField?.lineBreakMode = .byTruncatingMiddle  // 확장자가 남도록 가운데를 줄인다
            cell.imageView?.image = IconCache.icon(for: item)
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
        row < shownItems.count ? shownItems[row].url as NSURL : nil
    }

    /// 표시된 항목을 끌면 표시 항목 전체를 넘긴다.
    func tableView(
        _ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
        forRowIndexes rowIndexes: IndexSet
    ) {
        guard let row = rowIndexes.first, row < shownItems.count, shownMarks.contains(shownItems[row].id) else { return }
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
        if operation == .on, row >= 0, row < shownItems.count, shownItems[row].isFolder,
            !urls.contains(where: { $0.path == shownItems[row].url.path })
        {
            return shownItems[row].url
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
        guard !isSyncingSelection, row >= 0, row < shownItems.count else { return }
        panel.setCursor(shownItems[row].id)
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
        let row = table.clickedRow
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
            add("미리보기", .preview)
            add("Finder에서 보기", .revealInFinder)
            add("경로 복사", .copyPath)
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
            let paste = NSMenuItem(title: "붙여넣기", action: #selector(contextPaste), keyEquivalent: "")
            paste.target = self
            paste.isEnabled = !Workspace.pasteboardFiles.isEmpty
            menu.autoenablesItems = false
            menu.addItem(paste)
            add("Finder에서 보기", .revealInFinder)
            add("경로 복사", .copyPath)
            menu.addItem(.separator())
            add(workspace.favorites.contains(panel.state.folder) ? "현재 폴더를 즐겨찾기에서 빼기" : "현재 폴더를 즐겨찾기에 추가", .addFavorite)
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
        table.keyDown(with: event)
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
            window?.makeFirstResponder(table)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            searchField.stringValue = ""
            panel.setFilter("")
            panel.isFilterVisible = false
            window?.makeFirstResponder(table)
            return true
        default:
            return false
        }
    }
}

// MARK: - 폴더 미리보기

/// 폴더의 직계 항목을 최대 50개까지 보여 준다. 하위 폴더 용량은 계산하지 않는다.
struct FolderPeekView: View {
    let folder: URL
    let showHidden: Bool
    let fontSize: Double
    @State private var items: [FileItem]?
    @State private var total = 0
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(FileManager.default.displayName(atPath: folder.path), systemImage: "folder")
                .font(.system(size: fontSize, weight: .semibold))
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
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 360)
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
        .frame(width: 320)
        .task {
            let folder = folder
            let result = await Task.detached { Result(catching: { try DirectoryReader.read(folder) }) }.value
            switch result {
            case .success(let all):
                let visible = all.filter { showHidden || !$0.isHidden }.sorted(by: FileItem.order(by: .name, ascending: true))
                total = visible.count
                items = Array(visible.prefix(50))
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
    static func title(_ name: String, tags: [FileTag], size: CGFloat) -> NSAttributedString {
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
