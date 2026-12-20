import DukanCore
import SwiftUI

/// 창에 붙는 시트. Return은 기본 버튼, Esc는 취소.
struct DialogView: View {
    let dialog: Dialog
    let workspace: Workspace

    var body: some View {
        switch dialog {
        case .confirm(let draft):
            ConfirmSheet(draft: draft, onCancel: cancel) { workspace.confirm(draft) }
        case .conflicts(let draft, let conflicts):
            ConflictSheet(draft: draft, conflicts: conflicts, onCancel: cancel) {
                workspace.enqueue(draft, resolutions: $0)
            }
        case .crossVolume(let draft):
            CrossVolumeSheet(draft: draft, onCancel: cancel) { workspace.confirm(draft.with(kind: .copy)) }
        case .deleteConfirm(let draft):
            DeleteSheet(draft: draft, onCancel: cancel) { workspace.enqueue(draft) }
        }
    }

    private func cancel() { workspace.dialog = nil }
}

private struct ItemList: View {
    let items: [FileItem]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items) { item in
                    Label(item.name, systemImage: item.isFolder ? "folder" : "doc")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
        .frame(maxHeight: 180)
        .fixedSize(horizontal: false, vertical: true)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct HiddenNote: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Label("필터나 숨김 설정으로 목록에서 가려진 \(count)개가 포함되어 있습니다.", systemImage: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .font(.callout)
        }
    }
}

private struct SheetFrame<Content: View, Buttons: View>: View {
    let title: String
    var message: String?
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            if let message {
                Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            content
            HStack {
                Spacer()
                buttons
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

struct ConfirmSheet: View {
    let draft: OperationDraft
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        SheetFrame(title: "\(draft.items.count)개 항목을 \(draft.kind.verb)합니다") {
            ItemList(items: draft.items)
            if let destination = draft.destination {
                LabeledContent("목적지") {
                    Text(destination.path).lineLimit(1).truncationMode(.head).textSelection(.enabled)
                }
            }
            HiddenNote(count: draft.hiddenCount)
        } buttons: {
            Button("취소", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
            Button(draft.kind.verb, action: onConfirm).keyboardShortcut(.defaultAction)
        }
    }
}

struct ConflictSheet: View {
    let draft: OperationDraft
    let conflicts: [Conflict]
    let onCancel: () -> Void
    let onContinue: ([String: ConflictResolution]) -> Void
    @State private var choices: [String: ConflictResolution] = [:]

    var body: some View {
        SheetFrame(
            title: "목적지에 같은 이름이 \(conflicts.count)개 있습니다",
            message: "항목마다 처리 방법을 고르세요. 폴더는 교체할 수 없습니다."
        ) {
            HStack {
                Text("모두:").foregroundStyle(.secondary)
                Button("건너뛰기") { setAll(.skip) }
                Button("둘 다 유지") { setAll(.keepBoth) }
                Button("파일 교체") { setAll(.replace) }
            }
            .controlSize(.small)
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(conflicts) { conflict in
                        HStack {
                            Label(conflict.source.lastPathComponent, systemImage: conflict.involvesFolder ? "folder" : "doc")
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Picker("", selection: binding(for: conflict)) {
                                Text("건너뛰기").tag(ConflictResolution.skip)
                                Text("둘 다 유지").tag(ConflictResolution.keepBoth)
                                if !conflict.involvesFolder {
                                    Text("교체").tag(ConflictResolution.replace)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 220)
            .fixedSize(horizontal: false, vertical: true)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
        } buttons: {
            Button("취소", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
            Button("계속") { onContinue(choices) }.keyboardShortcut(.defaultAction)
        }
    }

    private func binding(for conflict: Conflict) -> Binding<ConflictResolution> {
        Binding(
            get: { choices[conflict.id] ?? .skip },
            set: { choices[conflict.id] = $0 })
    }

    private func setAll(_ resolution: ConflictResolution) {
        for conflict in conflicts {
            choices[conflict.id] = (resolution == .replace && conflict.involvesFolder) ? .skip : resolution
        }
    }
}

struct CrossVolumeSheet: View {
    let draft: OperationDraft
    let onCancel: () -> Void
    let onCopy: () -> Void

    var body: some View {
        SheetFrame(
            title: "다른 볼륨으로는 이동할 수 없습니다",
            message: "대신 복사할 수 있습니다. 원본은 그대로 남으므로, 복사가 끝난 뒤 확인하고 직접 지우세요."
        ) {
            ItemList(items: draft.items)
        } buttons: {
            Button("취소", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
            Button("대신 복사", action: onCopy).keyboardShortcut(.defaultAction)
        }
    }
}

struct DeleteSheet: View {
    let draft: OperationDraft
    let onCancel: () -> Void
    let onDelete: () -> Void
    /// 첫 키보드 포커스를 취소에 둔다. Space로 바로 삭제되지 않게 한다.
    @FocusState private var cancelFocused: Bool

    var body: some View {
        SheetFrame(
            title: "\(draft.items.count)개 항목을 영구 삭제합니다",
            message: "휴지통을 거치지 않으며 되돌릴 수 없습니다."
        ) {
            ItemList(items: draft.items)
            HiddenNote(count: draft.hiddenCount)
        } buttons: {
            Button("영구 삭제", role: .destructive, action: onDelete)
            // Return을 눌러도 취소된다.
            Button("취소", role: .cancel, action: onCancel)
                .keyboardShortcut(.defaultAction)
                .focused($cancelFocused)
        }
        .defaultFocus($cancelFocused, true)
        .onAppear { cancelFocused = true }
        .onExitCommand(perform: onCancel)
    }
}

// MARK: - 작업 대기열

struct QueueButton: View {
    let queue: OperationQueueStore
    @State private var isShowingList = false

    var body: some View {
        Button {
            isShowingList.toggle()
        } label: {
            if let running = queue.running {
                ProgressView(value: running.progress.fraction)
                    .progressViewStyle(.circular)
                    .controlSize(.small)
            } else {
                Image(systemName: queue.hasProblems ? "exclamationmark.circle" : "checkmark.circle")
            }
        }
        .help("작업 목록")
        .popover(isPresented: $isShowingList, arrowEdge: .bottom) {
            QueueList(queue: queue)
        }
    }
}

private struct QueueList: View {
    let queue: OperationQueueStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(queue.entries.reversed()) { entry in
                QueueRow(entry: entry, isRunning: entry.id == queue.runningID) { queue.cancel(entry.id) }
                Divider()
            }
            HStack {
                Spacer()
                Button("완료된 작업 지우기") { queue.clearFinished() }
                    .disabled(!queue.hasFinished)
            }
        }
        .padding(14)
        .frame(width: 380)
    }
}

private struct QueueRow: View {
    let entry: OperationQueueStore.Entry
    let isRunning: Bool
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(entry.title).lineLimit(1).truncationMode(.middle)
                Spacer()
                if entry.report == nil {
                    Button(action: onCancel) {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .disabled(entry.isCancelling)
                    .help("취소")
                }
            }
            if let report = entry.report {
                Text(report.summary).font(.callout).foregroundStyle(.secondary)
                if let reason = report.stopReason {
                    Text(reason.message).font(.callout)
                }
                ForEach(Array(report.results.enumerated()), id: \.offset) { _, result in
                    if case .failed(let message) = result.outcome {
                        Text("\(result.source.lastPathComponent): \(message)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            } else {
                ProgressView(value: entry.progress.fraction)
                Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    private var detail: String {
        let p = entry.progress
        if entry.isCancelling { return isRunning ? "취소하는 중…" : "취소됨" }
        if !isRunning { return "대기 중" }
        var text = "\(p.completedItems)/\(p.totalItems)"
        if p.totalBytes > 0 {
            text += " · " + ByteCountFormatter.string(fromByteCount: p.completedBytes, countStyle: .file)
                + " / " + ByteCountFormatter.string(fromByteCount: p.totalBytes, countStyle: .file)
        }
        if !p.currentName.isEmpty { text += " · \(p.currentName)" }
        return text
    }
}
