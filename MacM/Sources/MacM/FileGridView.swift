import AppKit
import MacMCore
import QuickLookThumbnailing

/// 아이콘 보기. 목록(FileTableView)과 같은 키·편집 명령을 쓰고, 사진·PDF·동영상은 미리보기 썸네일을 보여 준다.
final class FileGridView: NSCollectionView, NSUserInterfaceValidations {
    var onCommand: ((Command) -> Bool)?
    var onFocus: (() -> Void)?
    var onCopy: (() -> Bool)?
    var onPaste: (() -> Void)?
    var onSelectAll: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onUndo: UndoManager?
    /// 우클릭한 칸. 빈 곳이면 -1.
    private(set) var clickedIndex = -1

    // 창이 뒤에 있을 때의 첫 클릭도 항목을 고르게 한다(Finder와 같다).
    // 셀 안의 글자·아이콘은 첫 클릭을 받지 않으므로, 창이 키 창이 아닐 때는 목록이 직접 받는다.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let view = super.hitTest(point)
        if window?.isKeyWindow == false, let view, view !== self, view.isDescendant(of: self) { return self }
        return view
    }

    @objc func undo(_ sender: Any?) {
        if onUndo?.canUndo == true { onUndo?.undo() } else { NSSound.beep() }
    }

    @objc func redo(_ sender: Any?) {
        if onUndo?.canRedo == true { onUndo?.redo() } else { NSSound.beep() }
    }

    @objc func copy(_ sender: Any?) {
        if onCopy?() != true { NSSound.beep() }
    }

    @objc func paste(_ sender: Any?) { onPaste?() }

    override func selectAll(_ sender: Any?) { onSelectAll?() }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)) { return !Workspace.pasteboardFiles.isEmpty }
        if item.action == #selector(undo(_:)) || item.action == #selector(redo(_:)) {
            let isUndo = item.action == #selector(undo(_:))
            if let menuItem = item as? NSMenuItem, let manager = onUndo {
                menuItem.title = isUndo ? manager.undoMenuItemTitle : manager.redoMenuItemTitle
            }
            return isUndo ? onUndo?.canUndo == true : onUndo?.canRedo == true
        }
        if item.action == #selector(copy(_:)) || item.action == #selector(selectAll(_:)) { return true }
        return item.action.map(responds(to:)) ?? false
    }

    private func command(for event: NSEvent) -> Command? {
        KeyMap.command(keyCode: event.keyCode, modifiers: KeyModifiers(event.modifierFlags), mode: KeyMode.current)
    }

    override func keyDown(with event: NSEvent) {
        if let command = command(for: event), onCommand?(command) == true { return }
        super.keyDown(with: event)  // 화살표는 칸 사이를 움직인다.
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.modifierFlags.contains(.command),
            let command = command(for: event), onCommand?(command) == true
        {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
        if event.clickCount == 2, indexPathForItem(at: convert(event.locationInWindow, from: nil)) != nil {
            onDoubleClick?()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        clickedIndex = indexPathForItem(at: convert(event.locationInWindow, from: nil))?.item ?? -1
        return super.menu(for: event)
    }
}

/// 아이콘 보기의 한 칸: 아이콘(또는 썸네일), 두 줄 이름, 표시 배지.
final class FileGridItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("FileGridItem")
    private let icon = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private let mark = NSImageView()
    private var path: String?

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.cornerRadius = 8
        icon.imageScaling = .scaleProportionallyUpOrDown
        label.alignment = .center
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        mark.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "표시됨")?
            .withSymbolConfiguration(.init(paletteColors: [.white, .controlAccentColor]))
        for view in [icon, label, mark] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            icon.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            icon.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            label.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 4),
            label.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -2),
            mark.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
            mark.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -4),
            mark.widthAnchor.constraint(equalToConstant: 18),
            mark.heightAnchor.constraint(equalToConstant: 18),
        ])
        view = root
    }

    override var isSelected: Bool {
        didSet { updateBackground() }
    }

    private func updateBackground() {
        view.layer?.backgroundColor = isSelected ? NSColor.controlAccentColor.withAlphaComponent(0.3).cgColor : nil
    }

    func configure(_ item: FileItem, marked: Bool, fontSize: CGFloat) {
        path = item.id
        label.attributedStringValue = Tags.title(item.name, tags: item.tags, size: fontSize - 1, cloud: item.cloud)
        label.alignment = .center
        mark.isHidden = !marked
        view.toolTip = item.url.path
        updateBackground()
        icon.image = Thumbnails.cached(item) ?? IconCache.icon(for: item)
        guard !item.isFolder, Thumbnails.cached(item) == nil else { return }
        Thumbnails.load(item, size: fontSize * 6) { [weak self] image in
            if self?.path == item.id { self?.icon.image = image }
        }
    }
}

/// Quick Look 썸네일. 파일 경로와 수정일로 기억해 두고, 만들 수 없는 종류는 다시 시도하지 않는다.
@MainActor
enum Thumbnails {
    private static let cache = NSCache<NSString, NSImage>()
    private static var failed: Set<String> = []

    private static func key(_ item: FileItem) -> String {
        "\(item.id)|\(item.modified?.timeIntervalSince1970 ?? 0)"
    }

    static func cached(_ item: FileItem) -> NSImage? { cache.object(forKey: key(item) as NSString) }

    static func load(_ item: FileItem, size: CGFloat, done: @escaping @MainActor (NSImage) -> Void) {
        let key = key(item)
        // 클라우드에만 있는 파일은 썸네일을 만들려고 내려받지 않게 건너뛴다.
        guard !failed.contains(key), item.cloud != .cloudOnly else { return }
        let request = QLThumbnailGenerator.Request(
            fileAt: item.url, size: CGSize(width: size, height: size),
            scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
            let image = representation?.nsImage
            Task { @MainActor in
                guard let image else {
                    failed.insert(key)
                    return
                }
                cache.setObject(image, forKey: key as NSString)
                done(image)
            }
        }
    }
}
