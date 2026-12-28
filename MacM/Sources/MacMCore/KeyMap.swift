import Foundation

public enum KeyMode: String, CaseIterable, Sendable {
    case mac, classic
}

public enum Command: String, Sendable {
    case switchPanel, enter, parent, back, forward, toggleMark, preview
    case copy, move, rename, newFolder, trash, deletePermanently
    case refresh, filter, recursiveSearch, goToPath, toggleHidden, escape
    case copyPath, pasteMove, revealInFinder, addFavorite
    case calculateSizes, compare, batchRename, compress, extract, info, openTerminal, eject
    case newTab, closeTab, nextTab, previousTab, toggleView
    case duplicate, newFile, syncOtherPanel, swapPanels
}

public struct KeyModifiers: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let command = KeyModifiers(rawValue: 1 << 0)
    public static let shift = KeyModifiers(rawValue: 1 << 1)
    public static let option = KeyModifiers(rawValue: 1 << 2)
    public static let control = KeyModifiers(rawValue: 1 << 3)
}

/// 물리 키 위치(QWERTY 기준, macOS 가상 키 코드). 한글 입력 상태와 관계없이 같은 키로 인식한다.
public enum KeyCode {
    public static let s: UInt16 = 1
    public static let d: UInt16 = 2
    public static let o: UInt16 = 31
    public static let u: UInt16 = 32
    public static let f: UInt16 = 3
    public static let w: UInt16 = 13
    public static let e: UInt16 = 14
    public static let i: UInt16 = 34
    public static let k: UInt16 = 40
    public static let g: UInt16 = 5
    public static let y: UInt16 = 16
    public static let c: UInt16 = 8
    public static let v: UInt16 = 9
    public static let r: UInt16 = 15
    public static let t: UInt16 = 17
    public static let rightBracket: UInt16 = 30
    public static let leftBracket: UInt16 = 33
    public static let returnKey: UInt16 = 36
    public static let slash: UInt16 = 44
    public static let n: UInt16 = 45
    public static let m: UInt16 = 46
    public static let period: UInt16 = 47
    public static let tab: UInt16 = 48
    public static let space: UInt16 = 49
    public static let delete: UInt16 = 51
    public static let escape: UInt16 = 53
    public static let left: UInt16 = 123
    public static let right: UInt16 = 124
    public static let down: UInt16 = 125
    public static let up: UInt16 = 126
}

/// 기획안 4장의 키 표.
public enum KeyMap {
    private struct Chord: Hashable {
        let code: UInt16
        let modifiers: KeyModifiers
        init(_ code: UInt16, _ modifiers: KeyModifiers = []) {
            self.code = code
            self.modifiers = modifiers
        }
    }

    private static let common: [Chord: Command] = [
        Chord(KeyCode.tab): .switchPanel,
        Chord(KeyCode.tab, .shift): .switchPanel,
        Chord(KeyCode.escape): .escape,
        Chord(KeyCode.delete, .command): .trash,
        Chord(KeyCode.delete, [.command, .option]): .deletePermanently,
        Chord(KeyCode.r, .command): .refresh,
        Chord(KeyCode.f, .command): .filter,
        Chord(KeyCode.f, [.command, .shift]): .recursiveSearch,
        Chord(KeyCode.g, [.command, .shift]): .goToPath,
        Chord(KeyCode.period, [.command, .shift]): .toggleHidden,
        Chord(KeyCode.leftBracket, .command): .back,
        Chord(KeyCode.rightBracket, .command): .forward,
        Chord(KeyCode.c, [.command, .option]): .copyPath,
        Chord(KeyCode.v, [.command, .option]): .pasteMove,
        Chord(KeyCode.y, .command): .preview,
        Chord(KeyCode.t, [.command, .control]): .addFavorite,
        Chord(KeyCode.s, [.command, .option]): .calculateSizes,
        Chord(KeyCode.k, .command): .compare,
        Chord(KeyCode.r, [.command, .shift]): .batchRename,
        Chord(KeyCode.i, .command): .info,
        Chord(KeyCode.t, [.command, .shift]): .openTerminal,
        Chord(KeyCode.e, .command): .eject,
        Chord(KeyCode.t, [.command, .option]): .newTab,
        Chord(KeyCode.w, .command): .closeTab,
        Chord(KeyCode.tab, .control): .nextTab,
        Chord(KeyCode.tab, [.control, .shift]): .previousTab,
        Chord(KeyCode.i, [.command, .control]): .toggleView,
        Chord(KeyCode.d, .command): .duplicate,
        Chord(KeyCode.n, [.command, .option]): .newFile,
        Chord(KeyCode.o, [.command, .control]): .syncOtherPanel,
        Chord(KeyCode.u, [.command, .control]): .swapPanels,
    ]

    private static let mac: [Chord: Command] = [
        Chord(KeyCode.down, .command): .enter,
        Chord(KeyCode.up, .command): .parent,
        Chord(KeyCode.t, .command): .toggleMark,
        Chord(KeyCode.space): .preview,
        Chord(KeyCode.c, [.command, .shift]): .copy,
        Chord(KeyCode.m, [.command, .shift]): .move,
        Chord(KeyCode.returnKey): .rename,
        Chord(KeyCode.n, [.command, .shift]): .newFolder,
    ]

    private static let classic: [Chord: Command] = [
        Chord(KeyCode.returnKey): .enter,
        Chord(KeyCode.right): .enter,
        Chord(KeyCode.left): .parent,
        Chord(KeyCode.space): .toggleMark,
        Chord(KeyCode.v): .preview,
        Chord(KeyCode.c): .copy,
        Chord(KeyCode.m): .move,
        Chord(KeyCode.r): .rename,
        Chord(KeyCode.n): .newFolder,
        Chord(KeyCode.slash): .filter,
    ]

    public static func command(keyCode: UInt16, modifiers: KeyModifiers, mode: KeyMode) -> Command? {
        let chord = Chord(keyCode, modifiers)
        if let command = common[chord] { return command }
        return (mode == .mac ? mac : classic)[chord]
    }

    /// 하단 막대에 보여 줄, 지금 실제로 쓸 수 있는 키.
    public static func hints(for mode: KeyMode) -> String {
        switch mode {
        case .mac: "⌘T 표시 · ⌘↓ 열기 · ⌘↑ 상위 · ⇥ 패널 · ⌘⇧C 복사 · ⌘⇧M 이동 · ↩ 이름 · ⌘⌫ 휴지통 · ⌘F 필터"
        case .classic: "Space 표시 · ↩ 열기 · ← 상위 · ⇥ 패널 · C 복사 · M 이동 · R 이름 · N 새 폴더 · / 필터"
        }
    }
}
