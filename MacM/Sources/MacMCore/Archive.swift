import Foundation

/// zip 압축과 압축 풀기. macOS에 들어 있는 zip·ditto·tar를 쓴다.
public enum Archive {
    public static let extractable: Set<String> = ["zip", "tar", "gz", "tgz", "bz2", "tbz", "xz", "txz"]

    public static func canExtract(_ url: URL) -> Bool { extractable.contains(url.pathExtension.lowercased()) }

    /// 원본들을 목적지 폴더의 zip 하나로 묶는다. 한 개면 ‘이름.zip’, 여러 개면 ‘압축.zip’.
    static func compress(
        _ request: OperationRequest, cancel: CancellationFlag, progress: @escaping @Sendable (OperationProgress) -> Void
    ) -> OperationReport {
        var state = OperationProgress(totalItems: request.sources.count)
        state.currentName = request.sources.first?.lastPathComponent ?? ""
        progress(state)
        guard let destination = request.destination, let first = request.sources.first else {
            return OperationReport(results: [], stopReason: nil)
        }
        let folder = first.deletingLastPathComponent()
        let base = request.sources.count == 1 ? first.lastPathComponent : "압축"
        let target = destination.appending(path: FileNaming.uniqueName(for: base + ".zip", in: destination))
        let temp = destination.appending(path: ".\(target.lastPathComponent).macm-\(UUID().uuidString.prefix(8))")
        let outcome: ItemOutcome
        var stopReason: StopReason?
        do {
            // -y: 링크는 링크로 담는다. 경로는 원본 폴더 기준 상대 경로로 담는다.
            try run("/usr/bin/zip", ["-q", "-r", "-y", temp.path] + request.sources.map(\.lastPathComponent),
                    in: folder, cancel: cancel)
            try FileManager.default.moveItem(at: temp, to: target)
            outcome = .done(target)
        } catch is OperationExecutor.Cancelled {
            stopReason = .cancelled
            outcome = .notStarted
        } catch {
            outcome = .failed(error.localizedDescription)
        }
        try? FileManager.default.removeItem(at: temp)
        // 결과 파일은 첫 항목에만 단다(실행 취소 때 한 번만 지운다).
        let results = request.sources.enumerated().map { index, source -> ItemResult in
            if index > 0, case .done = outcome { return ItemResult(source: source, outcome: .done(nil)) }
            return ItemResult(source: source, outcome: outcome)
        }
        return OperationReport(results: results, stopReason: stopReason)
    }

    /// 목적지 폴더에 푼다. 맨 위 항목이 하나면 그대로, 여럿이면 압축 파일 이름의 폴더에 담는다(Finder와 같다).
    static func extract(_ archive: URL, into destination: URL, cancel: CancellationFlag) throws -> URL {
        let fm = FileManager.default
        let temp = destination.appending(path: ".macm-extract-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        if archive.pathExtension.lowercased() == "zip" {
            try run("/usr/bin/ditto", ["-x", "-k", archive.path, temp.path], in: nil, cancel: cancel)
        } else {
            try run("/usr/bin/tar", ["-xf", archive.path, "-C", temp.path], in: nil, cancel: cancel)
        }
        let top = try fm.contentsOfDirectory(atPath: temp.path).filter { $0 != "__MACOSX" }
        let source: URL
        let name: String
        if top.count == 1 {
            source = temp.appending(path: top[0])
            name = top[0]
        } else {
            source = temp
            var stem = archive.deletingPathExtension()
            if stem.pathExtension.lowercased() == "tar" { stem = stem.deletingPathExtension() }
            name = stem.lastPathComponent
            try? fm.removeItem(at: temp.appending(path: "__MACOSX"))
        }
        let target = destination.appending(path: FileNaming.uniqueName(for: name, in: destination))
        try fm.moveItem(at: source, to: target)
        return target
    }

    /// 외부 도구를 실행한다. 취소되면 프로세스를 끝내고 Cancelled를 던진다.
    private static func run(_ tool: String, _ arguments: [String], in folder: URL?, cancel: CancellationFlag) throws {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        if let folder { process.currentDirectoryURL = folder }
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        while process.isRunning {
            if cancel.isCancelled {
                process.terminate()
                process.waitUntilExit()
                throw OperationExecutor.Cancelled()
            }
            usleep(50_000)
        }
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw FileActionError(message.isEmpty ? "\(tool) 실패(\(process.terminationStatus))" : message)
        }
    }
}
