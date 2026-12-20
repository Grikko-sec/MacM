import MacMCore
import SwiftUI

struct ContentView: View {
    let workspace: Workspace

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                PanelHost(workspace: workspace, side: .left)
                    .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                PanelHost(workspace: workspace, side: .right)
                    .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            StatusBar(workspace: workspace)
        }
        .navigationTitle(workspace.active.displayName)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    workspace.active.navigate(.back)
                } label: {
                    Label("뒤로", systemImage: "chevron.left")
                }
                .help("뒤로 (⌘[)")
                .disabled(workspace.active.state.backStack.isEmpty)

                Button {
                    workspace.active.navigate(.forward)
                } label: {
                    Label("앞으로", systemImage: "chevron.right")
                }
                .help("앞으로 (⌘])")
                .disabled(workspace.active.state.forwardStack.isEmpty)
            }
            ToolbarItem(placement: .primaryAction) {
                if !workspace.queue.entries.isEmpty {
                    QueueButton(queue: workspace.queue)
                }
            }
        }
        .sheet(item: Bindable(workspace).dialog) { dialog in
            DialogView(dialog: dialog, workspace: workspace)
        }
    }
}

struct PanelHost: NSViewRepresentable {
    let workspace: Workspace
    let side: Side

    func makeNSView(context: Context) -> PanelView { PanelView(workspace: workspace, side: side) }
    func updateNSView(_ nsView: PanelView, context: Context) {}
}

struct StatusBar: View {
    let workspace: Workspace
    @AppStorage(KeyMode.defaultsKey) private var mode: KeyMode = .mac

    var body: some View {
        HStack(spacing: 12) {
            Text(summary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 12)
            if let free = workspace.active.freeSpace {
                Text("남은 공간 \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file))").lineLimit(1)
            }
            if let queueText {
                Text(queueText).lineLimit(1)
            }
            Text(KeyMap.hints(for: mode))
                .lineLimit(1)
                .layoutPriority(-1)
        }
        .font(.system(size: max(11, workspace.fontSize - 3)))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(minHeight: 24)
        .padding(.vertical, 2)
    }

    private var queueText: String? {
        guard let running = workspace.queue.running else { return nil }
        let p = running.progress
        var text = "\(running.request.kind.verb) 중 \(p.completedItems)/\(p.totalItems) · \(Int(p.fraction * 100))%"
        if workspace.queue.waitingCount > 0 { text += " · 대기 \(workspace.queue.waitingCount)" }
        return text
    }

    private var summary: String {
        if let notice = workspace.notice { return notice }
        let panel = workspace.active
        if let error = panel.errorMessage { return error }
        if panel.isSlowLoading { return "불러오는 중…" }
        return StatusText.summary(for: panel.state, destination: workspace.inactive.displayName)
    }
}

struct SettingsView: View {
    let workspace: Workspace
    @AppStorage(KeyMode.defaultsKey) private var mode: KeyMode = .mac

    var body: some View {
        Form {
            Picker("조작 방식:", selection: $mode) {
                Text("Mac").tag(KeyMode.mac)
                Text("클래식").tag(KeyMode.classic)
            }
            .pickerStyle(.radioGroup)
            Text(description)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LabeledContent("글자 크기:") {
                HStack {
                    Slider(
                        value: Bindable(workspace).fontSize, in: Workspace.fontRange, step: 1,
                        label: { EmptyView() },
                        minimumValueLabel: { Text("가").font(.system(size: 11)) },
                        maximumValueLabel: { Text("가").font(.system(size: 18)) })
                    Text("\(Int(workspace.fontSize))pt").monospacedDigit().frame(width: 40, alignment: .trailing)
                }
            }
            Text("보기 메뉴의 ⌘+ / ⌘− / ⌘0으로도 바꿀 수 있습니다. 행 높이와 아이콘도 함께 바뀝니다.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 460)
    }

    private var description: String {
        switch mode {
        case .mac:
            "Finder와 같은 키를 씁니다. Space는 미리보기, ⌘T는 표시, ⌘↓는 열기입니다."
        case .classic:
            "Mdir처럼 한 글자 키를 씁니다. Space는 표시, V는 미리보기, Return은 열기입니다. 영문 키는 QWERTY 자판 위치 기준이라 한글 입력 상태에서도 동작합니다."
        }
    }
}
