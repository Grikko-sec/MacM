import Foundation
import Testing
@testable import MacMCore

private final class Folder {
    let root: URL
    private let fm = FileManager.default

    init() throws {
        root = fm.temporaryDirectory.appending(path: "macm-tools-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func file(_ path: String, _ text: String = "data") throws -> URL {
        let url = root.appending(path: path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    func names(_ path: String = "") -> [String] {
        ((try? fm.contentsOfDirectory(atPath: root.appending(path: path).path)) ?? []).filter { $0 != ".DS_Store" }.sorted()
    }
}

private func item(_ name: String, folder: Bool = false, size: Int64? = 1, modified: TimeInterval = 0) -> FileItem {
    FileItem(url: URL(filePath: "/x/\(name)"), isFolder: folder, size: folder ? nil : size, modified: Date(timeIntervalSince1970: modified))
}

@Suite struct ReversibleChangeTests {
    @Test func 이동을_되돌리고_다시_실행한다() throws {
        let f = try Folder()
        let a = try f.file("a/파일.txt")
        try FileManager.default.createDirectory(at: f.root.appending(path: "b"), withIntermediateDirectories: true)
        let moved = f.root.appending(path: "b/파일.txt")
        try FileManager.default.moveItem(at: a, to: moved)
        let report = OperationReport(results: [ItemResult(source: a, outcome: .done(moved))], stopReason: nil)

        let undo = try #require(ReversibleChange.undoing(.move, report: report))
        let (redo, failures) = undo.apply()
        #expect(failures.isEmpty)
        #expect(f.names("a") == ["파일.txt"])
        #expect(f.names("b").isEmpty)

        let (_, redoFailures) = redo.apply()
        #expect(redoFailures.isEmpty)
        #expect(f.names("b") == ["파일.txt"])
    }

    @Test func 복사를_되돌리면_사본을_휴지통으로_보낸다() throws {
        let f = try Folder()
        let copy = try f.file("사본.txt")
        let report = OperationReport(results: [ItemResult(source: URL(filePath: "/원본.txt"), outcome: .done(copy))], stopReason: nil)
        let undo = try #require(ReversibleChange.undoing(.copy, report: report))
        let (redo, failures) = undo.apply()
        #expect(failures.isEmpty)
        #expect(f.names().isEmpty)
        // 다시 실행하면 휴지통에서 꺼내 온다.
        #expect(redo.apply().failures.isEmpty)
        #expect(f.names() == ["사본.txt"])
    }

    @Test func 영구_삭제는_되돌릴_수_없다() {
        let report = OperationReport(results: [ItemResult(source: URL(filePath: "/a"), outcome: .done(nil))], stopReason: nil)
        #expect(ReversibleChange.undoing(.deletePermanently, report: report) == nil)
    }

    @Test func 이름이_이어서_바뀌어도_순서를_맞춰_옮긴다() throws {
        let f = try Folder()
        let a = try f.file("a.txt", "A")
        let b = try f.file("b.txt", "B")
        let c = f.root.appending(path: "c.txt")
        // a→b 는 b가 먼저 c로 비켜야 가능하다.
        let change = ReversibleChange(name: "t", moves: [.init(from: a, to: b), .init(from: b, to: c)])
        let (inverse, failures) = change.apply()
        #expect(failures.isEmpty)
        #expect(try String(contentsOf: b, encoding: .utf8) == "A")
        #expect(try String(contentsOf: c, encoding: .utf8) == "B")
        #expect(inverse.apply().failures.isEmpty)
        #expect(f.names() == ["a.txt", "b.txt"])
        #expect(try String(contentsOf: a, encoding: .utf8) == "A")
    }

    @Test func 막힌_자리는_실패로_알린다() throws {
        let f = try Folder()
        let a = try f.file("a.txt")
        let b = try f.file("b.txt")
        let (_, failures) = ReversibleChange(name: "t", moves: [.init(from: a, to: b)]).apply()
        #expect(failures.count == 1)
        #expect(f.names() == ["a.txt", "b.txt"])
    }
}

@Suite struct ArchiveTests {
    @Test func 압축하고_풀면_같은_내용이다() throws {
        let f = try Folder()
        try f.file("src/한글 문서.txt", "가나다")
        try f.file("src/폴더/안.txt", "in")
        try FileManager.default.createDirectory(at: f.root.appending(path: "out"), withIntermediateDirectories: true)
        let sources = [f.root.appending(path: "src/한글 문서.txt"), f.root.appending(path: "src/폴더")]
        let out = f.root.appending(path: "out")

        let report = OperationExecutor.run(
            OperationRequest(kind: .compress, sources: sources, destination: out), cancel: CancellationFlag()) { _ in }
        #expect(report.doneCount == 2)
        #expect(f.names("out") == ["압축.zip"])

        let extracted = OperationExecutor.run(
            OperationRequest(kind: .extract, sources: [out.appending(path: "압축.zip")], destination: out),
            cancel: CancellationFlag()) { _ in }
        #expect(extracted.doneCount == 1)
        // 맨 위 항목이 둘이라 압축 파일 이름의 폴더에 푼다.
        #expect(f.names("out") == ["압축", "압축.zip"])
        #expect(f.names("out/압축").map { $0.precomposedStringWithCanonicalMapping } == ["폴더", "한글 문서.txt"])
        #expect(try String(contentsOf: out.appending(path: "압축/폴더/안.txt"), encoding: .utf8) == "in")
    }

    @Test func 항목이_하나면_그_이름으로_압축하고_그대로_푼다() throws {
        let f = try Folder()
        let source = try f.file("보고서.txt", "x")
        let report = OperationExecutor.run(
            OperationRequest(kind: .compress, sources: [source], destination: f.root), cancel: CancellationFlag()) { _ in }
        #expect(report.doneCount == 1)
        let zip = f.root.appending(path: "보고서.txt.zip")
        #expect(FileSystem.exists(zip))
        let extracted = OperationExecutor.run(
            OperationRequest(kind: .extract, sources: [zip], destination: f.root), cancel: CancellationFlag()) { _ in }
        // 같은 이름이 있으므로 ‘보고서 2.txt’로 푼다.
        #expect(extracted.doneCount == 1)
        #expect(f.names() == ["보고서 2.txt", "보고서.txt", "보고서.txt.zip"])
    }

    @Test func 깨진_압축_파일은_실패로_남기고_흔적을_지운다() throws {
        let f = try Folder()
        let bad = try f.file("깨짐.zip", "not a zip")
        let report = OperationExecutor.run(
            OperationRequest(kind: .extract, sources: [bad], destination: f.root), cancel: CancellationFlag()) { _ in }
        #expect(report.failedCount == 1)
        #expect(f.names() == ["깨짐.zip"])
    }
}

@Suite struct FolderCompareTests {
    @Test func 한쪽에만_있거나_더_새로운_항목을_고른다() {
        let left = [item("같음.txt", modified: 100), item("왼쪽만.txt"), item("새것.txt", modified: 500),
                    item("폴더", folder: true), item("크기다름.txt", size: 1, modified: 100)]
        let right = [item("같음.txt", modified: 101), item("오른쪽만", folder: true), item("새것.txt", modified: 100),
                     item("폴더", folder: true), item("크기다름.txt", size: 2, modified: 100)]
        let marks = FolderCompare.differences(left, right)
        #expect(marks.left == ["/x/왼쪽만.txt", "/x/새것.txt", "/x/크기다름.txt"])
        #expect(marks.right == ["/x/오른쪽만", "/x/크기다름.txt"])
    }

    @Test func 한글_이름은_정규화해_비교한다() {
        let nfd = "가".decomposedStringWithCanonicalMapping + ".txt"
        let marks = FolderCompare.differences([item("가.txt")], [item(nfd)])
        #expect(marks.left.isEmpty && marks.right.isEmpty)
    }
}

@Suite struct BatchRenameTests {
    @Test func 바꾸기와_번호_붙이기() {
        var rule = BatchRenameRule()
        rule.find = "IMG"
        rule.replacement = "사진"
        #expect(rule.newName(for: "IMG_01.jpg", isFolder: false, index: 0) == "사진_01.jpg")
        rule.find = ""
        rule.numbering = true
        rule.baseName = "여행 "
        rule.start = 9
        #expect(rule.newName(for: "a.jpg", isFolder: false, index: 1) == "여행 10.jpg")
        rule.baseName = ""
        rule.digits = 3
        #expect(rule.newName(for: "폴더.v2", isFolder: true, index: 0) == "폴더.v2 009")
    }

    @Test func 겹치거나_이미_있는_이름을_찾는다() {
        var rule = BatchRenameRule()
        rule.find = "a"
        rule.replacement = "b"
        let items = [item("a.txt"), item("ab.txt"), item("bb.txt"), item("c.txt")]
        let plan = rule.plan(Array(items.prefix(2)) + [items[3]], existing: ["a.txt", "ab.txt", "bb.txt", "c.txt", "b.txt"])
        #expect(plan[0].problem == "이 이름의 항목이 이미 있습니다.")  // b.txt
        #expect(plan[1].problem == "이 이름의 항목이 이미 있습니다.")  // bb.txt
        #expect(plan[2].problem == nil && !plan[2].changes)
    }

    @Test func 계획대로_바꾸고_되돌린다() throws {
        let f = try Folder()
        let a = try f.file("1.txt")
        let b = try f.file("2.txt")
        var rule = BatchRenameRule()
        rule.numbering = true
        rule.baseName = "문서"
        rule.digits = 1
        let items = [a, b].map(DirectoryReader.item(for:))
        let plan = rule.plan(items, existing: Set(f.names()))
        #expect(plan.allSatisfy { $0.problem == nil })
        let (undo, failures) = BatchRenameRule.change(for: plan).apply()
        #expect(failures.isEmpty)
        #expect(f.names() == ["문서1.txt", "문서2.txt"])
        #expect(undo.apply().failures.isEmpty)
        #expect(f.names() == ["1.txt", "2.txt"])
    }
}

@Suite struct FolderSizeTests {
    @Test func 하위_파일_크기를_더한다() throws {
        let f = try Folder()
        try f.file("a/1.bin", String(repeating: "x", count: 100))
        try f.file("a/b/2.bin", String(repeating: "y", count: 50))
        #expect(FolderSize.measure(f.root.appending(path: "a"), cancel: CancellationFlag()) == 150)
        let cancel = CancellationFlag()
        cancel.cancel()
        #expect(FolderSize.measure(f.root.appending(path: "a"), cancel: cancel) == nil)
    }

    @Test func 계산한_폴더_크기를_표시_요약에_더한다() {
        var state = PanelState(folder: URL(filePath: "/x"))
        let request = state.begin(.reload)!
        state.complete(request, items: [item("폴더", folder: true), item("a.txt", size: 1000)])
        state.setMarks(["/x/폴더", "/x/a.txt", "/x/없음"])
        #expect(state.marked == ["/x/폴더", "/x/a.txt"])
        #expect(StatusText.summary(for: state, destination: "d").contains("폴더 1개"))
        state.setFolderSize(2000, for: "/x/폴더")
        #expect(StatusText.summary(for: state, destination: "d") == "표시 2개 · 3 KB → d")
    }
}

@Suite struct FileTagsTests {
    @Test func 색_번호로_태그를_쓰고_읽고_전환한다() throws {
        let f = try Folder()
        let a = try f.file("a.txt")
        let b = try f.file("b.txt")
        let red = FileTag(name: "빨간색", color: 6)
        try FileTags.write([red, FileTag(name: "업무", color: 0)], to: a)
        #expect(FileTags.read(a) == [red, FileTag(name: "업무", color: 0)])
        // 한쪽에만 있으면 모두에 넣고, 모두에 있으면 모두에서 뺀다. 이름이 달라도 색 번호로 맞춘다.
        try FileTags.toggle(FileTag(name: "Red", color: 6), on: [(a, FileTags.read(a)), (b, FileTags.read(b))])
        #expect(FileTags.read(b).map(\.color) == [6])
        try FileTags.toggle(red, on: [(a, FileTags.read(a)), (b, FileTags.read(b))])
        #expect(FileTags.read(a) == [FileTag(name: "업무", color: 0)])
        #expect(FileTags.read(b).isEmpty)
    }
}

struct RecentFoldersTests {
    @Test func 새_폴더는_맨_앞에_오고_중복은_없어지고_개수는_제한된다() {
        var list: [String] = []
        for path in ["/a", "/b", "/c", "/b"] { list = RecentFolders.adding(path, to: list, limit: 3) }
        #expect(list == ["/b", "/c", "/a"])
        list = RecentFolders.adding("/d", to: list, limit: 3)
        #expect(list == ["/d", "/b", "/c"])
    }
}
