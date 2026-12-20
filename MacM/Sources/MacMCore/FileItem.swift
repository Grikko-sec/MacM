import Foundation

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

    public init(
        url: URL, name: String? = nil, isFolder: Bool, isPackage: Bool = false,
        isHidden: Bool = false, isSymlink: Bool = false, size: Int64? = nil, modified: Date? = nil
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
    }

    /// 폴더 먼저, 그다음 Finder와 같은 이름 순서.
    public static func displayOrder(_ a: FileItem, _ b: FileItem) -> Bool {
        if a.isFolder != b.isFolder { return a.isFolder }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
}
