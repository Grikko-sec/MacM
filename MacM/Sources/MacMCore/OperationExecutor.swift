import Darwin
import Foundation
import os

public final class CancellationFlag: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)
    public init() {}
    public func cancel() { state.withLock { $0 = true } }
    public var isCancelled: Bool { state.withLock { $0 } }
}

public struct OperationProgress: Sendable, Equatable {
    public var completedItems = 0
    public var totalItems = 0
    public var completedBytes: Int64 = 0
    public var totalBytes: Int64 = 0
    public var currentName = ""

    public init(totalItems: Int = 0) {
        self.totalItems = totalItems
    }

    public var fraction: Double {
        if totalBytes > 0 { return min(1, Double(completedBytes) / Double(totalBytes)) }
        return totalItems > 0 ? Double(completedItems) / Double(totalItems) : 0
    }
}

public enum ItemOutcome: Sendable, Equatable {
    case done(URL?)
    case skipped
    case failed(String)
    case notStarted
}

public struct ItemResult: Sendable, Equatable {
    public let source: URL
    public let outcome: ItemOutcome
}

public enum StopReason: Sendable, Equatable {
    case cancelled
    case trashUnsupported
    case destinationLost

    public var message: String {
        switch self {
        case .cancelled: "취소했습니다. 완료된 항목은 그대로 둡니다."
        case .trashUnsupported: "이 위치는 휴지통을 쓸 수 없어 중단했습니다. 영구 삭제하려면 ⌘⌥Delete를 누르세요."
        case .destinationLost: "목적지에 연결할 수 없어 중단했습니다. 완료되지 않은 항목은 다시 시도할 수 있습니다."
        }
    }
}

public struct OperationReport: Sendable, Equatable {
    public let results: [ItemResult]
    public let stopReason: StopReason?

    public func count(_ match: (ItemOutcome) -> Bool) -> Int { results.filter { match($0.outcome) }.count }
    public var doneCount: Int { count { if case .done = $0 { true } else { false } } }
    public var skippedCount: Int { count { $0 == .skipped } }
    public var failedCount: Int { count { if case .failed = $0 { true } else { false } } }
    public var notStartedCount: Int { count { $0 == .notStarted } }

    /// 예: ‘완료 3 · 건너뜀 1 · 실패 1 · 미완료 5’
    public var summary: String {
        var parts = ["완료 \(doneCount)"]
        if skippedCount > 0 { parts.append("건너뜀 \(skippedCount)") }
        if failedCount > 0 { parts.append("실패 \(failedCount)") }
        if notStartedCount > 0 { parts.append("미완료 \(notStartedCount)") }
        return parts.joined(separator: " · ")
    }
}

/// 한 작업을 처음부터 끝까지 실행한다. 메인 스레드 밖에서 호출한다.
public enum OperationExecutor {
    public static func run(
        _ request: OperationRequest,
        cancel: CancellationFlag,
        progress: @escaping @Sendable (OperationProgress) -> Void
    ) -> OperationReport {
        if request.kind == .compress { return Archive.compress(request, cancel: cancel, progress: progress) }
        var state = OperationProgress(totalItems: request.sources.count)
        if request.kind == .copy {
            state.totalBytes = request.sources.reduce(0) { $0 + byteSize(of: $1) }
        }
        progress(state)

        var results: [ItemResult] = []
        var stopReason: StopReason?
        for source in request.sources {
            if stopReason == nil, cancel.isCancelled { stopReason = .cancelled }
            if stopReason != nil {
                results.append(ItemResult(source: source, outcome: .notStarted))
                continue
            }
            state.currentName = source.lastPathComponent
            progress(state)
            let bytesBefore = state.completedBytes

            let outcome: ItemOutcome
            if !FileSystem.exists(source) {
                outcome = .failed("원본이 없습니다.")
            } else {
                do {
                    outcome = try perform(request, source: source, cancel: cancel) { copied in
                        var update = state
                        update.completedBytes = bytesBefore + copied
                        progress(update)
                    }
                } catch is Cancelled {
                    stopReason = .cancelled
                    results.append(ItemResult(source: source, outcome: .notStarted))
                    continue
                } catch {
                    let nsError = error as NSError
                    if request.kind == .trash, nsError.domain == NSCocoaErrorDomain,
                        nsError.code == NSFeatureUnsupportedError
                    {
                        stopReason = .trashUnsupported
                        results.append(ItemResult(source: source, outcome: .notStarted))
                        continue
                    }
                    if let destination = request.destination, !FileSystem.exists(destination) {
                        stopReason = .destinationLost
                        results.append(ItemResult(source: source, outcome: .notStarted))
                        continue
                    }
                    outcome = .failed(error.localizedDescription)
                }
            }
            results.append(ItemResult(source: source, outcome: outcome))
            state.completedItems += 1
            if request.kind == .copy { state.completedBytes = bytesBefore + byteSize(of: source) }
            progress(state)
        }
        return OperationReport(results: results, stopReason: stopReason)
    }

    private static func perform(
        _ request: OperationRequest, source: URL, cancel: CancellationFlag,
        copied: @escaping (Int64) -> Void
    ) throws -> ItemOutcome {
        let fm = FileManager.default
        switch request.kind {
        case .trash:
            var trashed: NSURL?
            try fm.trashItem(at: source, resultingItemURL: &trashed)
            return .done(trashed as URL?)
        case .deletePermanently:
            try fm.removeItem(at: source)
            return .done(nil)
        case .compress:
            return .skipped  // run()에서 한 번에 처리한다.
        case .extract:
            guard let destination = request.destination else { throw FileActionError("목적지가 없습니다.") }
            return .done(try Archive.extract(source, into: destination, cancel: cancel))
        case .copy, .move:
            guard let destination = request.destination else { throw FileActionError("목적지가 없습니다.") }
            var target = destination.appending(path: source.lastPathComponent)
            var replacing = false
            if FileSystem.exists(target) {
                switch request.resolutions[source.path] ?? .skip {
                case .skip:
                    return .skipped
                case .keepBoth:
                    target = destination.appending(path: FileNaming.uniqueName(for: source.lastPathComponent, in: destination))
                case .replace:
                    if FileSystem.isDirectory(source) || FileSystem.isDirectory(target) { return .skipped }
                    replacing = true
                }
            }
            if request.kind == .move {
                if replacing {
                    _ = try fm.replaceItemAt(target, withItemAt: source)
                } else {
                    try fm.moveItem(at: source, to: target)
                }
                return .done(target)
            }
            // 임시 이름으로 끝까지 복사한 뒤에만 최종 이름을 붙인다. 교체 시 기존 파일은 그때까지 보존된다.
            let temp = destination.appending(path: ".\(source.lastPathComponent).macm-\(UUID().uuidString.prefix(8))")
            do {
                try copyItem(from: source, to: temp, cancel: cancel, copied: copied)
                if replacing {
                    _ = try fm.replaceItemAt(target, withItemAt: temp)
                } else {
                    try fm.moveItem(at: temp, to: target)
                }
            } catch {
                try? fm.removeItem(at: temp)
                throw error
            }
            return .done(target)
        }
    }

    // MARK: copyfile(3)

    struct Cancelled: Error {}

    private final class CopyContext {
        let cancel: CancellationFlag
        let report: (Int64) -> Void
        var finishedFiles: Int64 = 0
        var currentFile: Int64 = 0
        var lastReport = Date.distantPast
        var cancelled = false

        init(cancel: CancellationFlag, report: @escaping (Int64) -> Void) {
            self.cancel = cancel
            self.report = report
        }
    }

    private static let copyAll: UInt32 = 0xF  // ACL | STAT | XATTR | DATA
    private static let copyFlags = copyfile_flags_t(
        copyAll | UInt32(COPYFILE_RECURSIVE) | UInt32(COPYFILE_NOFOLLOW_SRC) | UInt32(COPYFILE_EXCL))

    private static let callback: copyfile_callback_t = { what, stage, state, _, _, ctx in
        guard let ctx else { return COPYFILE_CONTINUE }
        let context = Unmanaged<CopyContext>.fromOpaque(ctx).takeUnretainedValue()
        if context.cancel.isCancelled {
            context.cancelled = true
            return COPYFILE_QUIT
        }
        switch (what, stage) {
        case (COPYFILE_RECURSE_FILE, COPYFILE_START):
            context.finishedFiles += context.currentFile
            context.currentFile = 0
        case (COPYFILE_COPY_DATA, COPYFILE_PROGRESS):
            var copied: off_t = 0
            if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0 {
                context.currentFile = Int64(copied)
            }
            let now = Date()
            if now.timeIntervalSince(context.lastReport) > 0.1 {
                context.lastReport = now
                context.report(context.finishedFiles + context.currentFile)
            }
        case (COPYFILE_RECURSE_ERROR, _), (_, COPYFILE_ERR):
            return COPYFILE_QUIT
        default:
            break
        }
        return COPYFILE_CONTINUE
    }

    private static func copyItem(
        from source: URL, to target: URL, cancel: CancellationFlag, copied: @escaping (Int64) -> Void
    ) throws {
        let context = CopyContext(cancel: cancel, report: copied)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        let unmanaged = Unmanaged.passRetained(context)
        defer { unmanaged.release() }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), unmanaged.toOpaque())

        let result = source.withUnsafeFileSystemRepresentation { src in
            target.withUnsafeFileSystemRepresentation { dst in
                copyfile(src, dst, state, copyFlags)
            }
        }
        if context.cancelled || cancel.isCancelled { throw Cancelled() }
        if result != 0 {
            let code = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code == 0 ? EIO : code))
        }
    }

    /// 복사 진행률 계산용 크기. 링크는 따라가지 않는다.
    static func byteSize(of url: URL) -> Int64 {
        let fm = FileManager.default
        guard FileSystem.isDirectory(url) else {
            return ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        var total: Int64 = 0
        let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        while let child = enumerator?.nextObject() as? URL {
            let values = try? child.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
    }
}
