import Foundation

/// 두 패널 비교: 한쪽에만 있거나 더 최근에 바뀐 항목을 고른다. 같은 이름의 폴더는 내용까지 비교하지 않는다.
public enum FolderCompare {
    /// 파일 시스템마다 시각 정밀도가 달라(FAT은 2초) 이 차이까지는 같은 시각으로 본다.
    public static let tolerance: TimeInterval = 2

    public static func differences(_ left: [FileItem], _ right: [FileItem]) -> (left: Set<FileItem.ID>, right: Set<FileItem.ID>) {
        func key(_ item: FileItem) -> String { item.url.lastPathComponent.precomposedStringWithCanonicalMapping }
        let rightByName = Dictionary(right.map { (key($0), $0) }, uniquingKeysWith: { a, _ in a })
        let leftNames = Set(left.map(key))
        var marks: (left: Set<FileItem.ID>, right: Set<FileItem.ID>) = ([], [])

        for item in left {
            guard let other = rightByName[key(item)] else {
                marks.left.insert(item.id)
                continue
            }
            if item.isFolder != other.isFolder {
                marks.left.insert(item.id)
                marks.right.insert(other.id)
                continue
            }
            if item.isFolder { continue }
            let (a, b) = (item.modified ?? .distantPast, other.modified ?? .distantPast)
            if abs(a.timeIntervalSince(b)) > tolerance {
                if a > b { marks.left.insert(item.id) } else { marks.right.insert(other.id) }
            } else if item.size != other.size {
                marks.left.insert(item.id)
                marks.right.insert(other.id)
            }
        }
        for item in right where !leftNames.contains(key(item)) {
            marks.right.insert(item.id)
        }
        return marks
    }
}

/// 폴더 안 파일 크기의 합. 링크는 따라가지 않는다.
public enum FolderSize {
    /// 취소되면 nil.
    public static func measure(_ folder: URL, cancel: CancellationFlag) -> Int64? {
        var total: Int64 = 0
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true })
        while let url = enumerator?.nextObject() as? URL {
            if cancel.isCancelled { return nil }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
    }
}

/// 여러 항목의 이름을 한 번에 바꾸는 규칙. 확장자는 건드리지 않는다.
public struct BatchRenameRule: Equatable, Sendable {
    public var find = ""
    public var replacement = ""
    /// 켜면 이름을 ‘기본 이름 + 번호’로 바꾼다. 기본 이름이 비어 있으면 원래 이름 뒤에 번호를 붙인다.
    public var numbering = false
    public var baseName = ""
    public var start = 1
    public var digits = 2

    public init() {}

    public func newName(for name: String, isFolder: Bool, index: Int) -> String {
        let ext = isFolder ? "" : (name as NSString).pathExtension
        var stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        if !find.isEmpty { stem = stem.replacingOccurrences(of: find, with: replacement) }
        if numbering {
            let number = String(start + index)
            let padded = String(repeating: "0", count: max(0, digits - number.count)) + number
            stem = (baseName.isEmpty ? stem + " " : baseName) + padded
        }
        return ext.isEmpty ? stem : "\(stem).\(ext)"
    }

    public struct Entry: Equatable, Sendable {
        public let item: FileItem
        public let newName: String
        public let problem: String?
        public var changes: Bool { newName != item.url.lastPathComponent }
    }

    /// 바뀔 이름과 문제(빈 이름, 겹치는 이름, 이미 있는 이름). 원래 목록 순서로 번호를 매긴다.
    public func plan(_ items: [FileItem], existing: Set<String>) -> [Entry] {
        let names = items.enumerated().map { newName(for: $1.url.lastPathComponent, isFolder: $1.isFolder, index: $0) }
        let renamed = Set(items.map { $0.url.lastPathComponent.lowercased() })
        var counts: [String: Int] = [:]
        for name in names { counts[name.lowercased(), default: 0] += 1 }
        let others = Set(existing.map { $0.lowercased() }).subtracting(renamed)
        return zip(items, names).map { item, name in
            let problem: String? =
                if let invalid = FileNaming.problem(with: name) { invalid }
                else if counts[name.lowercased(), default: 0] > 1 { "다른 항목과 이름이 겹칩니다." }
                else if others.contains(name.lowercased()) { "이 이름의 항목이 이미 있습니다." }
                else { nil }
            return Entry(item: item, newName: name, problem: problem)
        }
    }

    /// 계획을 실행할 변경. 바뀌는 항목만 담는다.
    public static func change(for plan: [Entry]) -> ReversibleChange {
        ReversibleChange(
            name: "일괄 이름 변경",
            moves: plan.filter(\.changes).map {
                .init(from: $0.item.url, to: $0.item.url.deletingLastPathComponent().appending(path: $0.newName))
            })
    }
}
