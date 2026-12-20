import Darwin
import Foundation

/// Finder 태그. 색은 이름이 아니라 번호로 저장되므로(1 회색 … 6 빨간색, 7 주황색) 언어와 관계없이 맞는다.
public struct FileTag: Hashable, Sendable {
    public let name: String
    /// 0이면 색 없음.
    public let color: Int

    public init(name: String, color: Int) {
        self.name = name
        self.color = color
    }
}

public enum FileTags {
    private static let attribute = "com.apple.metadata:_kMDItemUserTags"

    /// 확장 속성에서 읽는다. 각 항목은 ‘이름\n색번호’ 꼴이다.
    public static func read(_ url: URL) -> [FileTag] {
        url.withUnsafeFileSystemRepresentation { path -> [FileTag] in
            guard let path else { return [] }
            let size = getxattr(path, attribute, nil, 0, 0, XATTR_NOFOLLOW)
            guard size > 0 else { return [] }
            var data = Data(count: size)
            let read = data.withUnsafeMutableBytes { getxattr(path, attribute, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
            guard read == size,
                let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String]
            else { return [] }
            return list.map { entry in
                let parts = entry.split(separator: "\n", maxSplits: 1)
                return FileTag(name: String(parts.first ?? ""), color: parts.count > 1 ? Int(parts[1]) ?? 0 : 0)
            }
        }
    }

    public static func write(_ tags: [FileTag], to url: URL) throws {
        let list = tags.map { $0.color == 0 ? $0.name : "\($0.name)\n\($0.color)" }
        let data = try PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0)
        let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            if tags.isEmpty { return removexattr(path, attribute, XATTR_NOFOLLOW) == 0 || errno == ENOATTR ? 0 : -1 }
            return data.withUnsafeBytes { setxattr(path, attribute, $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) }
        }
        if result != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    /// 대상 모두에 이 색 태그가 있으면 빼고, 아니면 모두에 넣는다.
    public static func toggle(_ tag: FileTag, on items: [(url: URL, tags: [FileTag])]) throws {
        let remove = items.allSatisfy { $0.tags.contains { $0.color == tag.color } }
        for item in items {
            var tags = item.tags.filter { $0.color != tag.color }
            if !remove { tags.append(tag) }
            try write(tags, to: item.url)
        }
    }
}
