import SwiftUI
import UserNotifications

/// 설정 → 권한: MacM이 쓰는 macOS 개인정보 보호 권한의 상태와 시스템 설정 바로 가기.
/// 임시 서명 앱은 업데이트 뒤 권한이 풀릴 수 있어, 여기서 다시 확인한다.
struct PermissionsView: View {
    enum Status {
        case allowed, denied, unknown

        var label: String {
            switch self {
            case .allowed: "허용됨"
            case .denied: "허용 안 됨"
            case .unknown: "확인 전"
            }
        }

        var symbol: String {
            switch self {
            case .allowed: "checkmark.circle.fill"
            case .denied: "xmark.circle.fill"
            case .unknown: "questionmark.circle"
            }
        }

        var color: Color {
            switch self {
            case .allowed: .green
            case .denied: .red
            case .unknown: .secondary
            }
        }
    }

    struct Item: Identifiable {
        let id: String
        let title: String
        let detail: String
        let settingsURL: String
        var status: Status = .unknown
    }

    @State private var items: [Item] = [
        Item(id: "fullDisk", title: "전체 디스크 접근",
             detail: "메일·사파리 데이터, 다른 사용자 폴더, Time Machine 등 보호된 위치를 볼 때 필요합니다.",
             settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"),
        Item(id: "desktop", title: "데스크탑 폴더", detail: "데스크탑의 파일을 보고 다룹니다.",
             settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"),
        Item(id: "documents", title: "문서 폴더", detail: "문서 폴더의 파일을 보고 다룹니다.",
             settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"),
        Item(id: "downloads", title: "다운로드 폴더", detail: "다운로드 폴더의 파일을 보고 다룹니다.",
             settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"),
        Item(id: "notifications", title: "알림", detail: "다른 앱을 쓰는 동안 복사·이동 같은 작업이 끝나면 알려 줍니다.",
             settingsURL: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=io.github.grikko-sec.MacM"),
    ]
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(items) { item in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: item.status.symbol)
                        .foregroundStyle(item.status.color)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(item.title).font(.headline)
                            Text(item.status.label).font(.callout).foregroundStyle(item.status.color)
                        }
                        Text(item.detail).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if item.status != .allowed {
                        Button(buttonTitle(item)) { open(item) }
                    }
                }
            }
            Divider()
            HStack {
                Text("임시 서명으로 배포 중이라 업데이트 뒤 권한을 다시 물을 수 있습니다. 문제가 있으면 여기서 확인하세요.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("다시 확인") { Task { await check() } }.disabled(checking)
            }
        }
        .padding(20)
        .frame(width: 520)
        .task { await check() }
        // 시스템 설정에서 바꾸고 돌아오면 다시 확인한다.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await check() }
        }
    }

    private static let folders = ["desktop": "Desktop", "documents": "Documents", "downloads": "Downloads"]

    private func buttonTitle(_ item: Item) -> String {
        guard item.status == .unknown else { return "시스템 설정 열기" }
        return item.id == "notifications" ? "요청" : "확인"
    }

    private func open(_ item: Item) {
        // 폴더는 눌렀을 때만 읽어 본다. 아직 묻지 않았다면 이때 시스템이 한 번 묻는다.
        if let name = Self.folders[item.id], item.status == .unknown {
            let path = FileManager.default.homeDirectoryForCurrentUser.appending(path: name).path
            let ok = (try? FileManager.default.contentsOfDirectory(atPath: path)) != nil
            if let index = items.firstIndex(where: { $0.id == item.id }) { items[index].status = ok ? .allowed : .denied }
            return
        }
        if item.id == "notifications", item.status == .unknown {
            Task {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                await check()
            }
            return
        }
        if let url = URL(string: item.settingsURL) { NSWorkspace.shared.open(url) }
    }

    private func check() async {
        checking = true
        defer { checking = false }
        // 전체 디스크 접근은 묻는 창 없이 확인된다. 허용돼 있으면 세 폴더도 함께 허용된 것이다.
        // 폴더를 미리 읽으면 데스크탑·문서·다운로드마다 묻는 창이 떠서, 폴더는 ‘확인’을 누를 때만 읽는다.
        let fullDisk = await Task.detached {
            (try? FileManager.default.contentsOfDirectory(atPath: "/Library/Application Support/com.apple.TCC")) != nil
        }.value
        let notification = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        for index in items.indices {
            let id = items[index].id
            if id == "notifications" {
                items[index].status = switch notification {
                case .authorized, .provisional, .ephemeral: .allowed
                case .denied: .denied
                default: .unknown
                }
            } else if id == "fullDisk" {
                items[index].status = fullDisk ? .allowed : .denied
            } else if fullDisk {
                items[index].status = .allowed
            }
        }
    }
}
