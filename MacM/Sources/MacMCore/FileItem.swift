import Foundation

public enum SortKey: String, Sendable, CaseIterable {
    case name, size, modified
}

/// 클라우드 폴더(iCloud Drive, ~/Library/CloudStorage의 OneDrive·Google Drive·SynologyDrive …) 항목의 동기화 상태.
public enum CloudStatus: Sendable, Hashable {
    /// 클라우드에만 있고 이 Mac에는 내려받지 않았다.
    case cloudOnly
    case downloading
    case uploading
    /// 이 Mac에 내려받아 있다.
    case downloaded
}

/// 목록 한 행. id는 끝 슬래시를 뺀 경로라 같은 폴더를 가리키는 URL끼리 항상 같다.
public struct FileItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let url: URL
    public let name: String
    /// 들어갈 수 있는 폴더. 앱 번들 같은 패키지는 false.
    public let isFolder: Bool
    public let isPackage: Bool
    public let isHidden: Bool
    public let isSymlink: Bool
    /// 폴더와 패키지는 계산하지 않으므로 nil.
    public let size: Int64?
    public let modified: Date?
    /// Finder 태그.
    public let tags: [FileTag]
    /// 클라우드 폴더 밖이면 nil.
    public let cloud: CloudStatus?

    public init(
        url: URL, name: String? = nil, isFolder: Bool, isPackage: Bool = false,
        isHidden: Bool = false, isSymlink: Bool = false, size: Int64? = nil, modified: Date? = nil,
        tags: [FileTag] = [], cloud: CloudStatus? = nil
    ) {
        self.id = url.path
        self.url = url
        self.name = name ?? url.lastPathComponent
        self.isFolder = isFolder
        self.isPackage = isPackage
        self.isHidden = isHidden
        self.isSymlink = isSymlink
        self.size = size
        self.modified = modified
        self.tags = tags
        self.cloud = cloud
    }

    /// 폴더는 항상 먼저. 같은 값이면 Finder와 같은 이름 순서로 정한다.
    public static func order(by key: SortKey, ascending: Bool) -> @Sendable (FileItem, FileItem) -> Bool {
        { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            let byName = a.name.localizedStandardCompare(b.name)
            let result: ComparisonResult
            switch key {
            case .name:
                result = byName
            case .size:
                let (sa, sb) = (a.size ?? -1, b.size ?? -1)
                result = sa == sb ? byName : (sa < sb ? .orderedAscending : .orderedDescending)
            case .modified:
                let (da, db) = (a.modified ?? .distantPast, b.modified ?? .distantPast)
                result = da == db ? byName : (da < db ? .orderedAscending : .orderedDescending)
            }
            if result == .orderedSame { return false }
            return (result == .orderedAscending) == ascending
        }
    }
}
