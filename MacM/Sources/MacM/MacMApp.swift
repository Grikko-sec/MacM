import MacMCore
import Sparkle
import SwiftUI

@main
struct MacMApp: App {
    @State private var workspace = Workspace()
    /// GitHub Releases의 appcast.xml을 한 시간마다 확인하고, 새 버전은 받아 두었다가 앱을 끌 때 설치한다(Info.plist의 SU 키).
    private let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    var body: some Scene {
        Window("MacM", id: "main") {
            ContentView(workspace: workspace)
                .frame(minWidth: 720, minHeight: 420)
        }
        .defaultSize(Self.defaultWindowSize)
        .commands {
            AppCommands(workspace: workspace)
            CommandGroup(after: .appInfo) {
                Button("업데이트 확인…") { updater.checkForUpdates(nil) }
            }
        }

        Settings {
            TabView {
                SettingsView(workspace: workspace)
                    .tabItem { Label("일반", systemImage: "gearshape") }
                PermissionsView()
                    .tabItem { Label("권한", systemImage: "lock.shield") }
            }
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
