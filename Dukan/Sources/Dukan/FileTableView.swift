import AppKit
import DukanCore

/// 목록이 포커스를 가진 동안에만 키를 명령으로 해석한다. 전역 키 감시는 하지 않는다.
final class FileTableView: NSTableView {
    var onCommand: ((Command) -> Bool)?
    var onFocus: (() -> Void)?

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
