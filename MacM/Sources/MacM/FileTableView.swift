import AppKit
import MacMCore

/// 목록이 포커스를 가진 동안에만 키를 명령으로 해석한다. 전역 키 감시는 하지 않는다.
final class FileTableView: NSTableView {
    var onCommand: ((Command) -> Bool)?
    var onFocus: (() -> Void)?
    var onCopy: (() -> Bool)?
    var onPaste: (() -> Void)?
    var onSelectAll: (() -> Void)?
    /// 파일 작업의 실행 취소 기록. 편집 메뉴의 실행 취소(⌘Z)·실행 복귀(⇧⌘Z)가 이것을 쓴다.
    var onUndo: UndoManager?

    @objc func undo(_ sender: Any?) {
        if onUndo?.canUndo == true { onUndo?.undo() } else { NSSound.beep() }
    }

    @objc func redo(_ sender: Any?) {
        if onUndo?.canRedo == true { onUndo?.redo() } else { NSSound.beep() }
    }

    // 편집 메뉴의 표준 명령(⌘C·⌘V·⌘A). 글자 칸에 포커스가 있으면 그 칸이 먼저 받으므로 글자 복사와 겹치지 않는다.
    @objc func copy(_ sender: Any?) {
        if onCopy?() != true { NSSound.beep() }
    }

    @objc func paste(_ sender: Any?) {
        onPaste?()
    }

    // 창이 뒤에 있을 때의 첫 클릭도 항목을 고르게 한다(Finder와 같다).
    // 셀 안의 글자·아이콘은 첫 클릭을 받지 않으므로, 창이 키 창이 아닐 때는 목록이 직접 받는다.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let view = super.hitTest(point)
        if window?.isKeyWindow == false, let view, view !== self, view.isDescendant(of: self) { return self }
        return view
    }

    override func selectAll(_ sender: Any?) {
        onSelectAll?()
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)) { return !Workspace.pasteboardFiles.isEmpty }
        if item.action == #selector(undo(_:)) || item.action == #selector(redo(_:)) {
            let isUndo = item.action == #selector(undo(_:))
            if let menuItem = item as? NSMenuItem, let manager = onUndo {
                menuItem.title = isUndo ? manager.undoMenuItemTitle : manager.redoMenuItemTitle
            }
            return isUndo ? onUndo?.canUndo == true : onUndo?.canRedo == true
        }
        if item.action == #selector(copy(_:)) || item.action == #selector(selectAll(_:)) { return true }
        return super.validateUserInterfaceItem(item)
    }

    private func command(for event: NSEvent) -> Command? {
        KeyMap.command(keyCode: event.keyCode, modifiers: KeyModifiers(event.modifierFlags), mode: KeyMode.current)
    }

    override func keyDown(with event: NSEvent) {
        // 클래식 모드의 한 글자 명령이 이름 타이핑 선택과 겹치지 않게 한다.
        allowsTypeSelect = KeyMode.current == .mac
        if let command = command(for: event), onCommand?(command) == true { return }
        super.keyDown(with: event)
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
}
