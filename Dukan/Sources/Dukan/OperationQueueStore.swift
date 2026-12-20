import DukanCore
import Foundation
import Observation

/// 작업 대기열. 한 번에 한 작업만 실행하고, 실제 입출력은 메인 스레드 밖에서 한다.
@MainActor @Observable
final class OperationQueueStore {
    struct Entry: Identifiable {
        let request: OperationRequest
        let title: String
        var progress = OperationProgress()
        var report: OperationReport?
        var isCancelling = false
        var id: UUID { request.id }
    }

    private(set) var entries: [Entry] = []
    private(set) var runningID: UUID?
    private var flags: [UUID: CancellationFlag] = [:]
    var onFinish: ((OperationRequest, OperationReport) -> Void)?

    var running: Entry? { entries.first { $0.id == runningID } }
    var waitingCount: Int { entries.filter { $0.report == nil && $0.id != runningID }.count }
    var hasFinished: Bool { entries.contains { $0.report != nil } }
    var hasProblems: Bool {
        entries.contains { ($0.report?.failedCount ?? 0) > 0 || ($0.report?.stopReason).map { $0 != .cancelled } == true }
    }

    func enqueue(_ request: OperationRequest, title: String) {
        entries.append(Entry(request: request, title: title))
        flags[request.id] = CancellationFlag()
        startNextIfIdle()
    }

    func cancel(_ id: UUID) {
        flags[id]?.cancel()
        if let index = entries.firstIndex(where: { $0.id == id }) { entries[index].isCancelling = true }
    }

    func clearFinished() {
        entries.removeAll { $0.report != nil }
    }

    private func startNextIfIdle() {
        guard runningID == nil, let next = entries.first(where: { $0.report == nil }), let flag = flags[next.id] else {
            return
        }
        runningID = next.id
        let request = next.request
        let report: @Sendable (OperationProgress) -> Void = { [weak self] progress in
            Task { @MainActor in self?.update(request.id, progress) }
        }
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                OperationExecutor.run(request, cancel: flag, progress: report)
            }.value
            finish(request, result)
        }
    }

    private func update(_ id: UUID, _ progress: OperationProgress) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].report == nil else { return }
        entries[index].progress = progress
    }

    private func finish(_ request: OperationRequest, _ report: OperationReport) {
        if let index = entries.firstIndex(where: { $0.id == request.id }) {
            entries[index].report = report
            entries[index].progress.completedItems = report.results.count - report.notStartedCount
        }
        flags[request.id] = nil
        runningID = nil
        onFinish?(request, report)
        startNextIfIdle()
    }
}
