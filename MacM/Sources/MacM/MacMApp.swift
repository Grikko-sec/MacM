import MacMCore
import SwiftUI

@main
struct MacMApp: App {
    @State private var workspace = Workspace()

    var body: some Scene {
        Window("MacM", id: "main") {
            ContentView(workspace: workspace)
                .frame(minWidth: 720, minHeight: 420)
        }
        .defaultSize(Self.defaultWindowSize)
        .commands { AppCommands(workspace: workspace) }

        Settings {
            SettingsView(workspace: workspace)
        }
    }

    /// 첫 실행 창 크기: 화면 가용 영역의 85%. 이후에는 사용자가 조절한 크기를 시스템이 기억한다.
    private static var defaultWindowSize: CGSize {
        let visible = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        return CGSize(width: max(1100, visible.width * 0.85), height: max(700, visible.height * 0.85))
    }
}

extension KeyMode {
    static let defaultsKey = "keyMode"

    static var current: KeyMode {
        KeyMode(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .mac
    }
}

extension KeyModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.control) { insert(.control) }
    }
}
