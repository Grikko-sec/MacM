import Foundation
import Testing
@testable import MacMCore

private func folder(_ path: String) -> URL { URL(filePath: path, directoryHint: .isDirectory) }
private func dir(_ path: String) -> FileItem { FileItem(url: folder(path), isFolder: true) }
private func file(_ path: String, size: Int64 = 100, hidden: Bool = false) -> FileItem {
    FileItem(url: URL(filePath: path), isFolder: false, isHidden: hidden, size: size)
}

/// /root 를 읽은 상태로 시작한다.
private func loaded(_ items: [FileItem], at path: String = "/root") -> PanelState {
    var state = PanelState(folder: folder(path))
    let request = state.begin(.reload)!
    state.complete(request, items: items)
    return state
}

@Suite struct PanelStateTests {
    @Test func 폴더가_먼저_이름순으로_정렬된다() {
        let state = loaded([file("/root/b.txt"), dir("/root/z"), file("/root/a.txt"), dir("/root/k")])
        #expect(state.visible.map(\.name) == ["k", "z", "a.txt", "b.txt"])
        #expect(state.cursor == "/root/k")
    }

    @Test func 늦게_도착한_이전_결과는_버린다() {
        var state = loaded([dir("/root/nas"), dir("/root/local")])
        let slow = state.begin(.open, to: folder("/root/nas"))!
        let fast = state.begin(.open, to: folder("/root/local"))!
        let appliedFast = state.complete(fast, items: [file("/root/local/a")])
        let appliedSlow = state.complete(slow, items: [file("/root/nas/x")])
        #expect(appliedFast)
        #expect(!appliedSlow)
        #expect(state.folder.path == "/root/local")
        #expect(state.visible.map(\.name) == ["a"])
    }

    @Test func 상위로_가면_방금_나온_폴더에_커서가_간다() {
        var state = loaded([dir("/root/a"), dir("/root/b"), dir("/root/c")])
        state.complete(state.begin(.open, to: folder("/root/c"))!, items: [file("/root/c/x")])
        state.complete(state.begin(.parent)!, items: [dir("/root/a"), dir("/root/b"), dir("/root/c")])
        #expect(state.cursor == "/root/c")
    }

    @Test func 뒤로_가면_마지막_커서를_복원하고_표시는_초기화된다() {
        var state = loaded([file("/root/1"), file("/root/2"), file("/root/3"), dir("/root/sub")])
        state.setCursor("/root/2")
        state.toggleMarkAndAdvance()
        #expect(state.marked == ["/root/2"])
        #expect(state.cursor == "/root/3")
        state.complete(state.begin(.open, to: folder("/root/sub"))!, items: [])
        #expect(state.marked.isEmpty)
        state.complete(state.begin(.back)!, items: [file("/root/1"), file("/root/2"), file("/root/3"), dir("/root/sub")])
        #expect(state.cursor == "/root/3")
        #expect(state.marked.isEmpty)
        #expect(state.forwardStack.map(\.path) == ["/root/sub"])
    }

    @Test func 상위_행에_있으면_작업_대상이_없고_다시_읽어도_그대로다() {
        var state = loaded([file("/root/1"), file("/root/2")])
        state.clearCursor()
        #expect(state.cursorItem == nil)
        #expect(state.targets.isEmpty)
        state.complete(state.begin(.reload)!, items: [file("/root/1"), file("/root/2"), file("/root/3")])
        #expect(state.cursor == nil)
        state.setCursor("/root/1")
        #expect(state.targets.map(\.name) == ["1"])
    }

    @Test func 다른_폴더로_가면_상위_행이_아니라_첫_항목에_커서가_간다() {
        var state = loaded([dir("/root/sub")])
        state.clearCursor()
        state.complete(state.begin(.open, to: folder("/root/sub"))!, items: [file("/root/sub/x")])
        #expect(state.cursor == "/root/sub/x")
    }

    @Test func 다시_읽기는_표시와_커서를_유지한다() {
        var state = loaded([file("/root/1"), file("/root/2"), file("/root/3")])
        state.setCursor("/root/1")
        state.toggleMarkAndAdvance()
        state.toggleMarkAndAdvance()
        state.complete(state.begin(.reload)!, items: [file("/root/1"), file("/root/3"), file("/root/4")])
        #expect(state.marked == ["/root/1"])  // 사라진 2는 표시에서 빠진다
        #expect(state.cursor == "/root/3")
    }

    @Test func 한글_NFD_이름을_NFC_필터로_찾는다() {
        let nfd = "보고서.txt".decomposedStringWithCanonicalMapping
        var state = loaded([file("/root/\(nfd)"), file("/root/memo.txt")])
        state.setFilter("보고")
        #expect(state.visible.count == 1)
        state.setFilter("MEMO")
        #expect(state.visible.map(\.name) == ["memo.txt"])
    }

    @Test func 필터로_가려진_표시를_센다_그리고_대상은_표시_항목이다() {
        var state = loaded([file("/root/a.log"), file("/root/b.txt")])
        state.toggleMarkAndAdvance()
        state.toggleMarkAndAdvance()
        state.setFilter("log")
        #expect(state.hiddenMarkedCount == 1)
        #expect(state.targets.count == 2)
    }

    @Test func 표시가_없으면_커서_한_건이_대상이다() {
        var state = loaded([file("/root/a"), file("/root/b")])
        state.setCursor("/root/b")
        #expect(state.targets.map(\.name) == ["b"])
    }

    @Test func 숨김_항목은_전환할_때만_보인다() {
        var state = loaded([file("/root/.env", hidden: true), file("/root/a")])
        #expect(state.visible.map(\.name) == ["a"])
        state.toggleHidden()
        #expect(state.visible.count == 2)
    }

    @Test func 경로로_이동하면서_항목을_선택한다() {
        var state = loaded([dir("/root/a")])
        state.complete(state.begin(.open, to: folder("/root/a"), select: "/root/a/y")!, items: [file("/root/a/x"), file("/root/a/y")])
        #expect(state.cursor == "/root/a/y")
    }

    @Test func 루트에는_상위가_없다() {
        var state = PanelState(folder: folder("/"))
        let parent = state.begin(.parent)
        let back = state.begin(.back)
        #expect(parent == nil)
        #expect(back == nil)
    }

    @Test func 실패하면_현재_폴더에_남는다() {
        var state = loaded([dir("/root/locked")])
        let request = state.begin(.open, to: folder("/root/locked"))!
        let failed = state.fail(request)
        #expect(failed)
        #expect(state.folder.path == "/root")
        #expect(!state.isLoading)
    }
}

@Suite struct KeyMapTests {
    @Test func 클래식은_한_글자_키를_쓴다() {
        #expect(KeyMap.command(keyCode: KeyCode.c, modifiers: [], mode: .classic) == .copy)
        #expect(KeyMap.command(keyCode: KeyCode.space, modifiers: [], mode: .classic) == .toggleMark)
        #expect(KeyMap.command(keyCode: KeyCode.returnKey, modifiers: [], mode: .classic) == .enter)
        #expect(KeyMap.command(keyCode: KeyCode.slash, modifiers: [], mode: .classic) == .filter)
    }

    @Test func Mac은_한_글자_키를_가로채지_않는다() {
        #expect(KeyMap.command(keyCode: KeyCode.c, modifiers: [], mode: .mac) == nil)
        #expect(KeyMap.command(keyCode: KeyCode.c, modifiers: [.command, .shift], mode: .mac) == .copy)
        #expect(KeyMap.command(keyCode: KeyCode.t, modifiers: .command, mode: .mac) == .toggleMark)
        #expect(KeyMap.command(keyCode: KeyCode.space, modifiers: [], mode: .mac) == .preview)
        #expect(KeyMap.command(keyCode: KeyCode.returnKey, modifiers: [], mode: .mac) == .rename)
    }

    @Test func 공통_키() {
        for mode in KeyMode.allCases {
            #expect(KeyMap.command(keyCode: KeyCode.tab, modifiers: [], mode: mode) == .switchPanel)
            #expect(KeyMap.command(keyCode: KeyCode.delete, modifiers: [.command, .option], mode: mode) == .deletePermanently)
            #expect(KeyMap.command(keyCode: KeyCode.period, modifiers: [.command, .shift], mode: mode) == .toggleHidden)
        }
    }
}

@Suite struct StatusTextTests {
    @Test func 표시가_없으면_항목_수() {
        let state = loaded([file("/root/a"), file("/root/b")])
        #expect(StatusText.summary(for: state, destination: "NAS") == "항목 2개")
    }

    @Test func 폴더가_섞이면_구분한다() {
        var state = loaded([dir("/root/d"), file("/root/a", size: 2_000_000)])
        state.toggleMarkAndAdvance()
        state.toggleMarkAndAdvance()
        let text = StatusText.summary(for: state, destination: "12월")
        #expect(text.hasPrefix("표시 2개 · 파일 "))
        #expect(text.hasSuffix(" + 폴더 1개 → 12월"))
    }
}

@Suite struct DirectoryReaderTests {
    @Test func 종류를_구분해_읽는다() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "macm-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appending(path: "sub"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appending(path: "Tool.app/Contents"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: root.appending(path: "a.txt"))
        try Data().write(to: root.appending(path: ".hidden"))
        try fm.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: root.appending(path: "sub"))

        let items = Dictionary(uniqueKeysWithValues: try DirectoryReader.read(root).map { ($0.url.lastPathComponent, $0) })
        #expect(items["sub"]?.isFolder == true)
        #expect(items["Tool.app"]?.isFolder == false)
        #expect(items["Tool.app"]?.isPackage == true)
        #expect(items["a.txt"]?.size == 5)
        #expect(items[".hidden"]?.isHidden == true)
        #expect(items["link"]?.isSymlink == true)
        #expect(items["link"]?.isFolder == true)
    }
}
