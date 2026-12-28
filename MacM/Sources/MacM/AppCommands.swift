import MacMCore
import SwiftUI

/// 메뉴 막대. 모든 명령을 단축키 표기와 함께 둔다(Mac 모드 기준 키).
/// 글자를 편집하거나 시트가 떠 있는 동안에는 파일 명령을 꺼서 ⌘⌫·⌘↓ 같은 키가 글자 편집에 쓰이게 한다.
struct AppCommands: Commands {
    let workspace: Workspace

    private func run(_ command: Command) { workspace.perform(command) }
    private var off: Bool { !workspace.commandsEnabled }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("새로운 폴더") { run(.newFolder) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(off)
            Button("새로운 텍스트 파일") { run(.newFile) }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(off)
            Button("새 탭") { run(.newTab) }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(off || workspace.active.tabs.count >= PanelModel.maxTabs)
            Button("탭 닫기 (⌘W)") { run(.closeTab) }.disabled(off || workspace.active.tabs.count < 2)
        }
        CommandGroup(after: .newItem) {
            Divider()
            Button("열기") { run(.enter) }.keyboardShortcut(.downArrow, modifiers: .command).disabled(off)
            Button("이름 변경") { run(.rename) }.disabled(off)
            Button("복제") { run(.duplicate) }.keyboardShortcut("d").disabled(off)
            Button("미리보기") { run(.preview) }.keyboardShortcut("y").disabled(off)
            Button("정보 보기") { run(.info) }.keyboardShortcut("i").disabled(off)
            Button("Finder에서 보기") { run(.revealInFinder) }.disabled(off)
            Button("터미널에서 열기") { run(.openTerminal) }.keyboardShortcut("t", modifiers: [.command, .shift]).disabled(off)
            Button("경로 복사") { run(.copyPath) }.keyboardShortcut("c", modifiers: [.command, .option]).disabled(off)
            Divider()
            Button("반대편에 복사…") { run(.copy) }.keyboardShortcut("c", modifiers: [.command, .shift]).disabled(off)
            Button("반대편으로 이동…") { run(.move) }.keyboardShortcut("m", modifiers: [.command, .shift]).disabled(off)
            Button("반대편에 압축") { run(.compress) }.disabled(off)
            Button("반대편에 압축 풀기") { run(.extract) }.disabled(off)
            Button("일괄 이름 변경…") { run(.batchRename) }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(off)
            Divider()
            Button("휴지통으로 이동") { run(.trash) }.keyboardShortcut(.delete, modifiers: .command).disabled(off)
            Button("영구 삭제…") { run(.deletePermanently) }
                .keyboardShortcut(.delete, modifiers: [.command, .option]).disabled(off)
        }
        CommandGroup(after: .pasteboard) {
            Button("붙여넣으며 이동") { run(.pasteMove) }.keyboardShortcut("v", modifiers: [.command, .option]).disabled(off)
            Divider()
            Button("표시 전환") { run(.toggleMark) }.keyboardShortcut("t").disabled(off)
            Button("모든 표시 해제") { workspace.active.clearMarks() }.disabled(off)
            Divider()
            Button("목록 필터") { run(.filter) }.keyboardShortcut("f").disabled(off)
            Button("하위 폴더 검색…") { run(.recursiveSearch) }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(off)
        }
        CommandGroup(before: .toolbar) {
            Toggle("숨김 항목 보기", isOn: Binding(
                get: { workspace.active.state.showHidden },
                set: { _ in workspace.active.toggleHidden() }))
                .keyboardShortcut(".", modifiers: [.command, .shift])
            Picker("정렬 기준", selection: Binding(
                get: { workspace.active.state.sortKey },
                set: { workspace.active.setSort($0, ascending: workspace.active.state.ascending) })
            ) {
                Text("이름").tag(SortKey.name)
                Text("크기").tag(SortKey.size)
                Text("수정일").tag(SortKey.modified)
            }
            Toggle("내림차순", isOn: Binding(
                get: { !workspace.active.state.ascending },
                set: { workspace.active.setSort(workspace.active.state.sortKey, ascending: !$0) }))
            Toggle("사이드바 보기", isOn: Binding(get: { workspace.showsSidebar }, set: { workspace.showsSidebar = $0 }))
                .keyboardShortcut("s", modifiers: [.command, .control])
            Toggle("아이콘 보기", isOn: Binding(
                get: { workspace.active.viewMode == .icons },
                set: { workspace.active.viewMode = $0 ? .icons : .list }))
                .keyboardShortcut("i", modifiers: [.command, .control])
            Picker("패널 배치", selection: Binding(get: { workspace.layout }, set: { workspace.layout = $0 })) {
                Text("좌우로 놓기").tag(PanelLayout.sideBySide)
                Text("위아래로 놓기").tag(PanelLayout.stacked)
            }
            Divider()
            Button("글자 크게") { workspace.adjustFont(by: 1) }.keyboardShortcut("+")
            Button("글자 작게") { workspace.adjustFont(by: -1) }.keyboardShortcut("-")
            Button("기본 글자 크기") { workspace.fontSize = Workspace.defaultFontSize }.keyboardShortcut("0")
            Divider()
            Button("새로 고침") { run(.refresh) }.keyboardShortcut("r").disabled(off)
            Button("폴더 크기 계산") { run(.calculateSizes) }.keyboardShortcut("s", modifiers: [.command, .option]).disabled(off)
            Button("두 폴더 비교") { run(.compare) }.keyboardShortcut("k").disabled(off)
            Divider()
            Button("다음 탭") { run(.nextTab) }.keyboardShortcut(.tab, modifiers: .control).disabled(off)
            Button("이전 탭") { run(.previousTab) }.keyboardShortcut(.tab, modifiers: [.control, .shift]).disabled(off)
            Divider()
        }
        CommandMenu("이동") {
            Button("뒤로") { run(.back) }.keyboardShortcut("[").disabled(off)
            Button("앞으로") { run(.forward) }.keyboardShortcut("]").disabled(off)
            Button("상위 폴더") { run(.parent) }.keyboardShortcut(.upArrow, modifiers: .command).disabled(off)
            Button("패널 전환 (⇥)") { workspace.toggleActive() }.disabled(off)
            Button("반대편을 같은 폴더로") { run(.syncOtherPanel) }.keyboardShortcut("o", modifiers: [.command, .control]).disabled(off)
            Button("좌우 패널 바꾸기") { run(.swapPanels) }.keyboardShortcut("u", modifiers: [.command, .control]).disabled(off)
            Menu("최근 폴더") {
                ForEach(workspace.recentFolders, id: \.self) { folder in
                    Button(FileManager.default.displayName(atPath: folder.path)) { workspace.go(to: folder) }
                        .disabled(off)
                }
                if !workspace.recentFolders.isEmpty {
                    Divider()
                    Button("최근 폴더 지우기") { workspace.clearRecentFolders() }
                }
            }
            .disabled(workspace.recentFolders.isEmpty)
            Divider()
            Button("경로로 이동…") { run(.goToPath) }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(off)
            place("홈", FileManager.default.homeDirectoryForCurrentUser, "h")
            place("데스크탑", folder(.desktopDirectory), "d")
            place("문서", folder(.documentDirectory), "o")
            place("다운로드", folder(.downloadsDirectory), "l", [.command, .option])
            place("응용 프로그램", URL(filePath: "/Applications", directoryHint: .isDirectory), "a")
            Divider()
            Section("볼륨") {
                ForEach(workspace.volumes, id: \.self) { volume in
                    Button((try? volume.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName ?? volume.lastPathComponent) {
                        workspace.go(to: volume)
                    }
                    .disabled(off)
                }
                Button("현재 볼륨 꺼내기") { run(.eject) }.keyboardShortcut("e").disabled(off)
            }
            Divider()
            Section("즐겨찾기") {
                ForEach(Array(workspace.favorites.folders.enumerated()), id: \.element) { index, folder in
                    let button = Button(FavoritesStore.name(for: folder)) { workspace.openFavorite(folder) }
                        .disabled(off)
                    if index < 9 {
                        button.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    } else {
                        button
                    }
                }
            }
            Button(favoriteTitle) { run(.addFavorite) }
            .keyboardShortcut("t", modifiers: [.command, .control])
            .disabled(off)
        }
    }

    /// ⌃⌘T: 고른 폴더가 있으면 그 폴더, 없으면 현재 폴더.
    private var favoriteTitle: String {
        let (folders, selected) = workspace.favoriteCandidates(workspace.activeSide)
        let remove = folders.allSatisfy(workspace.favorites.contains)
        return "\(selected ? "선택한" : "현재") 폴더를 즐겨찾기\(remove ? "에서 빼기" : "에 추가")"
    }

    private func folder(_ directory: FileManager.SearchPathDirectory) -> URL? {
        FileManager.default.urls(for: directory, in: .userDomainMask).first
    }

    @ViewBuilder
    private func place(_ title: String, _ url: URL?, _ key: Character, _ modifiers: EventModifiers = [.command, .shift]) -> some View {
        if let url {
            Button(title) { workspace.go(to: url) }
                .keyboardShortcut(KeyEquivalent(key), modifiers: modifiers)
                .disabled(off)
        }
    }
}
