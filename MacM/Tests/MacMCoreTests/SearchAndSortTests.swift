import Foundation
import Testing
@testable import MacMCore

@Suite struct SortTests {
    private func item(_ name: String, folder: Bool = false, size: Int64? = nil, days: Double = 0) -> FileItem {
        FileItem(url: URL(filePath: "/r/\(name)"), isFolder: folder, size: folder ? nil : size,
                 modified: Date(timeIntervalSince1970: days * 86_400))
    }

    @Test func 크기순과_역순에서도_폴더가_먼저다() {
        var state = PanelState(folder: URL(filePath: "/r"))
        state.complete(state.begin(.reload)!, items: [
            item("big", size: 900), item("small", size: 10), item("dir", folder: true), item("mid", size: 50),
        ])
        state.setSort(.size, ascending: true)
        #expect(state.visible.map(\.name) == ["dir", "small", "mid", "big"])
        state.setSort(.size, ascending: false)
        #expect(state.visible.map(\.name) == ["dir", "big", "mid", "small"])
    }

    @Test func 수정일순이_다시_읽기에도_유지된다() {
        var state = PanelState(folder: URL(filePath: "/r"))
        state.complete(state.begin(.reload)!, items: [])
        state.setSort(.modified, ascending: false)
        state.complete(state.begin(.reload)!, items: [item("old", days: 1), item("new", days: 9), item("mid", days: 5)])
        #expect(state.visible.map(\.name) == ["new", "mid", "old"])
    }
}

@Suite struct RecursiveSearchTests {
    @Test func 하위_폴더에서_찾고_숨김과_앱_내부는_건너뛴다() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "macm-search-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        for path in ["a/b/보고서.txt".decomposedStringWithCanonicalMapping, "a/메모.txt", ".hidden/보고서2.txt", "Tool.app/Contents/보고서3.txt"] {
            let url = root.appending(path: path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        var found: [FileItem] = []
        RecursiveSearch.run(in: root, query: "보고서", includeHidden: false, limit: 100, cancel: CancellationFlag()) {
            found += $0
        }
        #expect(found.map(\.url.lastPathComponent).map { $0.precomposedStringWithCanonicalMapping } == ["보고서.txt"])

        found = []
        RecursiveSearch.run(in: root, query: "보고서", includeHidden: true, limit: 100, cancel: CancellationFlag()) {
            found += $0
        }
        #expect(found.count == 2)
    }

    @Test func 한도에_닿으면_멈춘다() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "macm-search-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for i in 0..<20 { try Data().write(to: root.appending(path: "log\(i).txt")) }
        var count = 0
        let limited = RecursiveSearch.run(in: root, query: "log", includeHidden: false, limit: 5, cancel: CancellationFlag()) {
            count += $0.count
        }
        #expect(limited)
        #expect(count == 5)
    }
}

@Suite struct PathInputTests {
    @Test func 물결표_절대_상대_경로() {
        let here = URL(filePath: "/Users/me/Documents", directoryHint: .isDirectory)
        #expect(PathInput.resolve("/tmp", relativeTo: here)?.path == "/tmp")
        #expect(PathInput.resolve("../Desktop", relativeTo: here)?.path == "/Users/me/Desktop")
        #expect(PathInput.resolve("  sub/x ", relativeTo: here)?.path == "/Users/me/Documents/sub/x")
        #expect(PathInput.resolve("~", relativeTo: here)?.path == NSHomeDirectory())
        #expect(PathInput.resolve("   ", relativeTo: here) == nil)
    }
}
