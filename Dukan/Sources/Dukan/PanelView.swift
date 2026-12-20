import AppKit
import DukanCore
import UniformTypeIdentifiers

/// 패널 하나: 경로 막대, 필터 칸, 파일 목록. 시스템 컨트롤과 의미 기반 색만 쓴다.
final class PanelView: NSView {
    private let workspace: Workspace
    private let side: Side
    private var panel: PanelModel { workspace.panel(side) }

    private let pathControl = NSPathControl()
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
    private var wasActive: Bool?
    private var isSyncingSelection = false
    /// 목록 안에서 이름을 바꾸는 중인 항목과 그 칸.
    private var renaming: (item: FileItem, field: NSTextField)?
    /// 새 폴더를 만든 뒤 목록에 나타나면 바로 이름 변경을 시작할 항목.
    private var pendingRenameID: FileItem.ID?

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
        observe()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: 구성

    private func setUp() {
        pathControl.pathStyle = .standard
        pathControl.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        pathControl.controlSize = .small
        pathControl.refusesFirstResponder = true
        pathControl.target = self
        pathControl.action = #selector(pathClicked)

        searchField.placeholderString = "현재 목록 필터"
        searchField.sendsSearchStringImmediately = true
        searchField.delegate = self
        searchField.isHidden = true

        markColumn.title = ""
        markColumn.width = 22
        markColumn.minWidth = 22
        markColumn.maxWidth = 22
        markColumn.resizingMask = []
        nameColumn.title = "이름"
        nameColumn.minWidth = 140
        nameColumn.resizingMask = .autoresizingMask
        sizeColumn.title = "크기"
        sizeColumn.width = 80
        sizeColumn.minWidth = 60
        sizeColumn.resizingMask = .userResizingMask
        sizeColumn.headerCell.alignment = .right
        dateColumn.title = "수정일"
        dateColumn.width = 150
        dateColumn.minWidth = 100
        dateColumn.resizingMask = .userResizingMask
        [markColumn, nameColumn, sizeColumn, dateColumn].forEach(table.addTableColumn)

        table.style = .inset
        table.rowHeight = 26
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
        table.onFocus = { [weak self] in self?.activate() }

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false

        let stack = NSStackView(views: [pathControl, searchField, scrollView])
        stack.orientation = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            pathControl.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 12),
            pathControl.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -12),
            searchField.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -10),
            scrollView.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
        ])
    }

    override func layout() {
        super.layout()
        // 좁아지면 수정일을 먼저 숨긴다.
        let hideDate = bounds.width < 460
        if dateColumn.isHidden != hideDate { dateColumn.isHidden = hideDate }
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

    private func render() {
        let state = panel.state
        let isActive = workspace.activeSide == side
        let filterVisible = panel.isFilterVisible

        if pathControl.url?.path != state.folder.path { pathControl.url = state.folder }

        markColumn.isHidden = state.marked.isEmpty
        if renaming == nil, state.visible != shownItems {
            shownItems = state.visible
            shownMarks = state.marked
            isSyncingSelection = true
            table.reloadData()
            isSyncingSelection = false
        } else if state.marked != shownMarks {
            shownMarks = state.marked
            table.reloadData(
                forRowIndexes: IndexSet(integersIn: 0..<shownItems.count),
                columnIndexes: IndexSet(integer: table.column(withIdentifier: markColumn.identifier)))
        }
        syncSelection(to: state.cursor)
        if let id = pendingRenameID, id == state.cursor, shownItems.contains(where: { $0.id == id }) {
            pendingRenameID = nil
            startRename()
        }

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
        case .preview, .recursiveSearch, .goToPath:
            NSSound.beep()
            workspace.show("미리보기·하위 폴더 검색·경로 입력은 다음 단계에서 추가됩니다.")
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
        if field.currentEditor() != nil { window?.makeFirstResponder(table) }
        field.isEditable = false
        field.drawsBackground = false
        field.delegate = nil
        field.stringValue = item.name
        if commit, newName != item.url.lastPathComponent {
            do {
                let renamed = try FileActions.rename(item.url, to: newName)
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
        window?.makeFirstResponder(searchField)
    }

    @objc private func pathClicked() {
        guard let url = pathControl.clickedPathItem?.url, url.path != panel.state.folder.path else { return }
        activate()
        panel.navigate(.open, to: url)
    }

    @objc private func doubleClicked() {
        guard table.clickedRow >= 0 else { return }
        openCursorItem()
    }
}

// MARK: - 목록

extension PanelView: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { shownItems.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, row < shownItems.count else { return nil }
        let item = shownItems[row]
        switch tableColumn.identifier {
        case markColumn.identifier:
            let cell = makeCell("mark", text: false, image: 14)
            let isMarked = shownMarks.contains(item.id)
            cell.imageView?.image = isMarked ? Self.markImage : nil
            cell.setAccessibilityLabel(isMarked ? "표시됨" : nil)
            return cell
        case nameColumn.identifier:
            let cell = makeCell("name", text: true, image: 16)
            cell.textField?.stringValue = item.name
            cell.textField?.lineBreakMode = .byTruncatingMiddle  // 확장자가 남도록 가운데를 줄인다
            cell.imageView?.image = IconCache.icon(for: item)
            return cell
        case sizeColumn.identifier:
            let cell = makeCell("size", text: true, image: nil)
            cell.textField?.stringValue = item.size.map {
                ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
            } ?? "--"
            cell.textField?.alignment = .right
            cell.textField?.textColor = .secondaryLabelColor
            cell.textField?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            return cell
        case dateColumn.identifier:
            let cell = makeCell("date", text: true, image: nil)
            cell.textField?.stringValue = item.modified.map(Self.dateFormatter.string(from:)) ?? "--"
            cell.textField?.textColor = .secondaryLabelColor
            cell.textField?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            return cell
        default:
            return nil
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard !isSyncingSelection, row >= 0, row < shownItems.count else { return }
        panel.setCursor(shownItems[row].id)
    }

    private static let markImage: NSImage? = NSImage(
        systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "표시됨"
    )?.withSymbolConfiguration(.init(paletteColors: [.white, .controlAccentColor]))

    private func makeCell(_ id: String, text: Bool, image: CGFloat?) -> NSTableCellView {
        let identifier = NSUserInterfaceItemIdentifier(id)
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

// MARK: - 필터 칸

extension PanelView: NSSearchFieldDelegate {
    func controlTextDidBeginEditing(_ obj: Notification) { activate() }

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
