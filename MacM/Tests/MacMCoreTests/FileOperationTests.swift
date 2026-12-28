import Foundation
import Testing
import os
@testable import MacMCore

/// 테스트마다 임시 폴더에 src/ dst/ 를 만든다.
private final class Sandbox {
    let root: URL
    let src: URL
    let dst: URL
    private let fm = FileManager.default

    init() throws {
        root = fm.temporaryDirectory.appending(path: "macm-op-\(UUID().uuidString)")
        src = root.appending(path: "src")
        dst = root.appending(path: "dst")
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func file(_ folder: URL, _ name: String, _ text: String = "data") throws -> URL {
        let url = folder.appending(path: name)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    func names(_ folder: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
}

private func run(_ request: OperationRequest, cancel: CancellationFlag = CancellationFlag()) -> OperationReport {
    OperationExecutor.run(request, cancel: cancel) { _ in }
}

@Suite struct OperationCheckTests {
    @Test func 같은_폴더와_하위_폴더로의_복사를_막는다() throws {
        let box = try Sandbox()
        let a = try box.file(box.src, "a.txt")
        let folder = box.src.appending(path: "f")
        try box.file(folder, "inner.txt")
        #expect(OperationCheck.problem(kind: .copy, sources: [a], destination: box.src) == .sameFolder)
        #expect(OperationCheck.problem(kind: .copy, sources: [folder], destination: folder) == .intoItself("f"))
        let sub = folder.appending(path: "sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        #expect(OperationCheck.problem(kind: .move, sources: [folder], destination: sub) == .intoItself("f"))
        #expect(OperationCheck.problem(kind: .copy, sources: [a], destination: box.dst) == nil)
        #expect(OperationCheck.problem(kind: .copy, sources: [], destination: box.dst) == .noTargets)
    }

    @Test func 같은_볼륨_이동은_허용한다() throws {
        let box = try Sandbox()
        let a = try box.file(box.src, "a.txt")
        #expect(OperationCheck.sameVolume(box.src, box.dst))
        #expect(OperationCheck.problem(kind: .move, sources: [a], destination: box.dst) == nil)
    }

    @Test func 충돌을_찾고_폴더는_교체할_수_없다고_표시한다() throws {
        let box = try Sandbox()
        let a = try box.file(box.src, "a.txt")
        try box.file(box.src.appending(path: "f"), "x")
        let b = try box.file(box.src, "b.txt")
        try box.file(box.dst, "a.txt", "old")
        try box.file(box.dst.appending(path: "f"), "y")
        let conflicts = OperationCheck.conflicts(sources: [a, box.src.appending(path: "f"), b], destination: box.dst)
        #expect(conflicts.map(\.source.lastPathComponent) == ["a.txt", "f"])
        #expect(conflicts.map(\.involvesFolder) == [false, true])
    }
}

@Suite struct OperationExecutorTests {
    @Test func 파일과_폴더를_복사하고_임시_파일을_남기지_않는다() throws {
        let box = try Sandbox()
        let a = try box.file(box.src, "a.txt", "hello")
        let folder = box.src.appending(path: "f")
        try box.file(folder.appending(path: "deep"), "x.txt", "x")
        let report = run(OperationRequest(kind: .copy, sources: [a, folder], destination: box.dst))
        #expect(report.doneCount == 2)
        #expect(box.names(box.dst) == ["a.txt", "f"])
        #expect(box.text(box.dst.appending(path: "f/deep/x.txt")) == "x")
        #expect(box.text(a) == "hello")  // 원본 보존
    }

    @Test func 충돌_기본값은_건너뛰기다() throws {
        let box = try Sandbox()
        let a = try box.file(box.src, "a.txt", "new")
        try box.file(box.dst, "a.txt", "old")
        let report = run(OperationRequest(kind: .copy, sources: [a], destination: box.dst))
        #expect(report.skippedCount == 1)
        #expect(box.text(box.dst.appending(path: "a.txt")) == "old")
    }

    @Test func 둘_다_유지는_번호를_붙인다() throws {
        let box = try Sandbox()
        let a = try box.file(box.src, "a.txt", "new")
        try box.file(box.dst, "a.txt", "old")
        try box.file(box.dst, "a 2.txt", "old2")
        let report = run(OperationRequest(kind: .copy, sources: [a], destination: box.dst, resolutions: [a.path: .keepBoth]))
        #expect(report.doneCount == 1)
        #expect(box.text(box.dst.appending(path: "a 3.txt")) == "new")
        #expect(box.text(box.dst.appending(path: "a.txt")) == "old")
    }

    @Test func 파일_교체는_새_내용으로_바꾸고_폴더_교체는_건너뛴다() throws {
        let box = try Sandbox()
        let a = try box.file(box.src, "a.txt", "new")
        let folder = box.src.appending(path: "f")
        try box.file(folder, "x", "x")
        try box.file(box.dst, "a.txt", "old")
        try box.file(box.dst.appending(path: "f"), "keep", "keep")
        let report = run(OperationRequest(
            kind: .copy, sources: [a, folder], destination: box.dst,
            resolutions: [a.path: .replace, folder.path: .replace]))
        #expect(box.text(box.dst.appending(path: "a.txt")) == "new")
        #expect(box.names(box.dst.appending(path: "f")) == ["keep"])
        #expect(report.results.map(\.outcome).last == .skipped)
        #expect(box.names(box.dst) == ["a.txt", "f"])  // 임시 파일 없음
    }

    @Test func 심볼릭_링크는_링크_자체를_복사한다() throws {
        let box = try Sandbox()
        let target = try box.file(box.root, "target.txt", "t")
        let link = box.src.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        run(OperationRequest(kind: .copy, sources: [link], destination: box.dst))
        let copied = box.dst.appending(path: "link")
        let type = try FileManager.default.attributesOfItem(atPath: copied.path)[.type] as? FileAttributeType
        #expect(type == .typeSymbolicLink)
    }

    @Test func 같은_볼륨_이동() throws {
        let box = try Sandbox()
        let a = try box.file(box.src, "a.txt", "m")
        let report = run(OperationRequest(kind: .move, sources: [a], destination: box.dst))
        #expect(report.doneCount == 1)
        #expect(!FileSystem.exists(a))
        #expect(box.text(box.dst.appending(path: "a.txt")) == "m")
    }

    @Test func 취소하면_남은_항목은_미완료로_남고_원본은_보존된다() throws {
        let box = try Sandbox()
        let files = try (1...3).map { try box.file(box.src, "\($0).txt") }
        let cancel = CancellationFlag()
        cancel.cancel()
        let report = run(OperationRequest(kind: .copy, sources: files, destination: box.dst), cancel: cancel)
        #expect(report.stopReason == .cancelled)
        #expect(report.notStartedCount == 3)
        #expect(box.names(box.dst).isEmpty)
        #expect(box.names(box.src).count == 3)
    }

    @Test func 큰_파일_복사_도중_취소하면_부분_파일을_지운다() throws {
        let box = try Sandbox()
        let big = box.src.appending(path: "big.bin")
        try Data(count: 64 * 1024 * 1024).write(to: big)
        let cancel = CancellationFlag()
        let report = OperationExecutor.run(OperationRequest(kind: .copy, sources: [big], destination: box.dst), cancel: cancel) { progress in
            if progress.completedBytes > 0 { cancel.cancel() }
        }
        #expect(report.stopReason == .cancelled)
        #expect(box.names(box.dst).isEmpty)
    }

    @Test func 진행률을_바이트로_보고한다() throws {
        let box = try Sandbox()
        let big = box.src.appending(path: "big.bin")
        try Data(count: 8 * 1024 * 1024).write(to: big)
        let last = OSAllocatedUnfairLock(initialState: OperationProgress())
        run(OperationRequest(kind: .copy, sources: [big], destination: box.dst))
        _ = OperationExecutor.run(OperationRequest(kind: .copy, sources: [big], destination: box.root), cancel: CancellationFlag()) { p in
            last.withLock { $0 = p }
        }
        let final = last.withLock { $0 }
        #expect(final.totalBytes == 8 * 1024 * 1024)
        #expect(final.completedBytes == final.totalBytes)
        #expect(final.fraction == 1)
    }

    @Test func 원본이_사라졌으면_실패로_기록하고_계속한다() throws {
        let box = try Sandbox()
        let a = try box.file(box.src, "a.txt")
        let gone = box.src.appending(path: "gone.txt")
        let report = run(OperationRequest(kind: .copy, sources: [gone, a], destination: box.dst))
        #expect(report.failedCount == 1)
        #expect(report.doneCount == 1)
        #expect(report.summary == "완료 1 · 실패 1")
    }

    @Test func 목적지가_사라지면_중단하고_미완료를_남긴다() throws {
        let box = try Sandbox()
        let files = try (1...3).map { try box.file(box.src, "\($0).txt") }
        try FileManager.default.removeItem(at: box.dst)
        let report = run(OperationRequest(kind: .copy, sources: files, destination: box.dst))
        #expect(report.stopReason == .destinationLost)
        #expect(report.notStartedCount == 3)
        #expect(box.names(box.src).count == 3)
    }

    @Test func 영구_삭제() throws {
        let box = try Sandbox()
        let a = try box.file(box.src, "a.txt")
        let report = run(OperationRequest(kind: .deletePermanently, sources: [a]))
        #expect(report.doneCount == 1)
        #expect(!FileSystem.exists(a))
    }
}

@Suite struct FileActionTests {
    @Test func 이름_변경과_대소문자만_바꾸기() throws {
        let box = try Sandbox()
        let a = try box.file(box.src, "a.txt", "1")
        let renamed = try FileActions.rename(a, to: "b.txt")
        #expect(box.names(box.src) == ["b.txt"])
        try FileActions.rename(renamed, to: "B.txt")
        #expect(box.names(box.src) == ["B.txt"])
    }

    @Test func 이미_있는_이름이나_잘못된_이름은_거부한다() throws {
        let box = try Sandbox()
        let a = try box.file(box.src, "a.txt")
        try box.file(box.src, "b.txt")
        #expect(throws: FileActionError.self) { try FileActions.rename(a, to: "b.txt") }
        #expect(throws: FileActionError.self) { try FileActions.rename(a, to: "x/y") }
        #expect(throws: FileActionError.self) { try FileActions.rename(a, to: "  ") }
        #expect(box.names(box.src) == ["a.txt", "b.txt"])
    }

    @Test func 새로운_폴더는_빈_이름을_찾는다() throws {
        let box = try Sandbox()
        let first = try FileActions.createFolder(in: box.dst)
        let second = try FileActions.createFolder(in: box.dst)
        #expect(first.lastPathComponent == "새로운 폴더")
        #expect(second.lastPathComponent == "새로운 폴더 2")
    }

    @Test func 새_파일은_비어_있고_빈_이름을_찾는다() throws {
        let box = try Sandbox()
        let first = try FileActions.createFile(in: box.dst)
        let second = try FileActions.createFile(in: box.dst)
        #expect(first.lastPathComponent == "새로운 텍스트 파일.txt")
        #expect(second.lastPathComponent == "새로운 텍스트 파일 2.txt")
        #expect(try Data(contentsOf: first).isEmpty)
    }

    @Test func 복제는_복사본_이름을_붙인다() throws {
        let box = try Sandbox()
        let file = box.src.appending(path: "보고서.txt")
        try Data("내용".utf8).write(to: file)
        let folder = try FileActions.createFolder(in: box.src, name: "폴더")
        try Data("x".utf8).write(to: folder.appending(path: "안.txt"))
        let env = box.src.appending(path: ".env")
        try Data().write(to: env)

        let copy1 = try FileActions.duplicate(file)
        let copy2 = try FileActions.duplicate(file)
        #expect(copy1.lastPathComponent == "보고서 복사본.txt")
        #expect(copy2.lastPathComponent == "보고서 복사본 2.txt")
        #expect(try String(contentsOf: copy1, encoding: .utf8) == "내용")
        let folderCopy = try FileActions.duplicate(folder)
        #expect(folderCopy.lastPathComponent == "폴더 복사본")
        #expect(FileManager.default.fileExists(atPath: folderCopy.appending(path: "안.txt").path))
        #expect(try FileActions.duplicate(env).lastPathComponent == ".env 복사본")
    }

    @Test func 번호_규칙() {
        let taken: Set = ["a.txt", "a 2.txt", "폴더", ".env"]
        #expect(FileNaming.uniqueName(for: "a.txt") { taken.contains($0) } == "a 3.txt")
        #expect(FileNaming.uniqueName(for: "폴더") { taken.contains($0) } == "폴더 2")
        #expect(FileNaming.uniqueName(for: ".env") { taken.contains($0) } == ".env 2")
        #expect(FileNaming.uniqueName(for: "new.txt") { taken.contains($0) } == "new.txt")
    }
}
