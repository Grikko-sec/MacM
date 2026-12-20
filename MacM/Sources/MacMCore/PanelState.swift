import Foundation

/// 패널 하나의 상태. 입출력 없이 순수하게 동작하므로 테스트로 검증한다.
public struct PanelState: Sendable {
    public enum NavigationKind: Sendable { case open, parent, back, forward, reload }

    /// 탐색 요청마다 번호를 붙여, 늦게 도착한 이전 결과를 버린다.
    public struct Request: Equatable, Sendable {
        public let number: Int
        public let folder: URL
        public let kind: NavigationKind
        /// 다시 읽은 뒤 커서를 둘 항목(이름 변경·새 폴더 직후).
        public let select: FileItem.ID?
    }

    public private(set) var folder: URL
    /// 정렬된 전체 항목.
    public private(set) var items: [FileItem] = []
    /// 숨김·필터를 적용한 표시 목록.
    public private(set) var visible: [FileItem] = []
    public private(set) var cursor: FileItem.ID?
    public private(set) var marked: Set<FileItem.ID> = []
    public private(set) var filter = ""
    public private(set) var showHidden = false
    public private(set) var sortKey: SortKey = .name
    public private(set) var ascending = true
    public private(set) var backStack: [URL] = []
    public private(set) var forwardStack: [URL] = []
    public private(set) var pending: Request?
    /// 계산한 폴더 크기. 다른 폴더로 가면 지운다.
    public private(set) var folderSizes: [FileItem.ID: Int64] = [:]
    private var cursorMemory: [String: FileItem.ID] = [:]
    private var requestCounter = 0

    public init(folder: URL) {
        self.folder = folder
    }

    public var isLoading: Bool { pending != nil }

    public var cursorItem: FileItem? {
        guard let cursor else { return nil }
        return visible.first { $0.id == cursor }
    }

    public var parentFolder: URL? {
        folder.path == "/" ? nil : folder.deletingLastPathComponent()
    }

    /// 표시가 있으면 표시 항목만, 없으면 커서 한 건.
    public var targets: [FileItem] {
        if marked.isEmpty { return cursorItem.map { [$0] } ?? [] }
        return items.filter { marked.contains($0.id) }
    }

    /// 필터나 숨김 설정 때문에 보이지 않는 표시 항목 수.
    public var hiddenMarkedCount: Int {
        marked.subtracting(visible.map(\.id)).count
    }

    // MARK: 탐색

    public mutating func begin(_ kind: NavigationKind, to target: URL? = nil, select: FileItem.ID? = nil) -> Request? {
        let destination: URL
        switch kind {
        case .open:
            guard let target else { return nil }
            destination = target
        case .parent:
            guard let parent = parentFolder else { return nil }
            destination = parent
        case .back:
            guard let last = backStack.last else { return nil }
            destination = last
        case .forward:
            guard let next = forwardStack.last else { return nil }
            destination = next
        case .reload:
            destination = folder
        }
        requestCounter += 1
        let request = Request(number: requestCounter, folder: destination, kind: kind, select: select)
        pending = request
        return request
    }

    /// 최신 요청의 결과만 적용한다. 버려졌으면 false.
    @discardableResult
    public mutating func complete(_ request: Request, items newItems: [FileItem]) -> Bool {
        guard pending == request else { return false }
        pending = nil
        let sorted = newItems.sorted(by: FileItem.order(by: sortKey, ascending: ascending))

        if request.kind == .reload {
            // 같은 폴더 다시 읽기: 표시·필터·커서를 유지한다.
            let previousIndex = visible.firstIndex { $0.id == cursor }
            let wasOnParentRow = cursor == nil && !visible.isEmpty
            items = sorted
            marked.formIntersection(sorted.map(\.id))
            if let select = request.select { cursor = select }
            recomputeVisible(preferredIndex: previousIndex)
            // ‘..’ 행에 있었으면 자동 새로 고침 뒤에도 그대로 둔다.
            if wasOnParentRow, request.select == nil { cursor = nil }
            return true
        }

        let old = folder
        cursorMemory[old.path] = cursor
        switch request.kind {
        case .open, .parent:
            if old.path != request.folder.path {
                backStack.append(old)
                forwardStack.removeAll()
            }
        case .back:
            backStack.removeLast()
            forwardStack.append(old)
        case .forward:
            forwardStack.removeLast()
            backStack.append(old)
        case .reload:
            break
        }

        folder = request.folder
        items = sorted
        marked = []  // 폴더를 바꾸면 표시를 초기화한다.
        folderSizes = [:]
        filter = ""
        // 상위로 올라가면 방금 나온 폴더에, 그 밖에는 마지막으로 있던 항목에 커서를 둔다.
        cursor = request.select ?? (request.kind == .parent ? old.path : cursorMemory[request.folder.path])
        recomputeVisible(preferredIndex: 0)
        return true
    }

    /// 실패한 요청이 최신이면 대기 상태만 해제하고 현재 폴더에 남는다.
    @discardableResult
    public mutating func fail(_ request: Request) -> Bool {
        guard pending == request else { return false }
        pending = nil
        return true
    }

    // MARK: 커서·표시·필터

    public mutating func setCursor(_ id: FileItem.ID) {
        if visible.contains(where: { $0.id == id }) { cursor = id }
    }

    /// 목록 맨 위 ‘..’ 행(상위 폴더)에 있을 때: 커서가 어느 항목에도 없어서 복사·삭제 같은 작업 대상이 없다.
    public mutating func clearCursor() {
        cursor = nil
    }

    public mutating func toggleMarkAndAdvance() {
        guard let cursor, let index = visible.firstIndex(where: { $0.id == cursor }) else { return }
        if marked.contains(cursor) { marked.remove(cursor) } else { marked.insert(cursor) }
        if index + 1 < visible.count { self.cursor = visible[index + 1].id }
    }

    /// 보이는 항목을 모두 표시한다(⌘A).
    public mutating func markAllVisible() {
        marked.formUnion(visible.map(\.id))
    }

    public mutating func clearMarks() {
        marked = []
    }

    /// 표시를 통째로 바꾼다(두 폴더 비교). 목록에 없는 항목은 뺀다.
    public mutating func setMarks(_ ids: Set<FileItem.ID>) {
        marked = ids.intersection(items.map(\.id))
    }

    public mutating func setFolderSize(_ size: Int64, for id: FileItem.ID) {
        folderSizes[id] = size
    }

    /// 파일 크기, 또는 계산해 둔 폴더 크기.
    public func size(of item: FileItem) -> Int64? { item.size ?? folderSizes[item.id] }

    public mutating func setFilter(_ text: String) {
        filter = text
        recomputeVisible(preferredIndex: 0)
    }

    public mutating func setSort(_ key: SortKey, ascending: Bool) {
        sortKey = key
        self.ascending = ascending
        items.sort(by: FileItem.order(by: key, ascending: ascending))
        recomputeVisible(preferredIndex: 0)
    }

    public mutating func toggleHidden() {
        let index = visible.firstIndex { $0.id == cursor }
        showHidden.toggle()
        recomputeVisible(preferredIndex: index)
    }

    private mutating func recomputeVisible(preferredIndex: Int?) {
        visible = items.filter { (showHidden || !$0.isHidden) && SearchText.matches($0.name, query: filter) }
        if let cursor, visible.contains(where: { $0.id == cursor }) { return }
        guard !visible.isEmpty else {
            cursor = nil
            return
        }
        cursor = visible[min(max(preferredIndex ?? 0, 0), visible.count - 1)].id
    }
}
