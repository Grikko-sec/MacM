import Foundation

/// 폴더 한 단계만 읽는다. 하위 용량 계산이나 썸네일은 만들지 않는다.
public enum DirectoryReader {
    static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isHiddenKey, .isSymbolicLinkKey,
        .fileSizeKey, .contentModificationDateKey, .localizedNameKey,
    ]

    /// 동기화 상태 키. 클라우드 폴더에서만 읽는다.
    static let cloudKeys: [URLResourceKey] = [
        .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey,
        .ubiquitousItemIsUploadingKey,
    ]

    /// iCloud Drive(~/Library/Mobile Documents)나 File Provider 클라우드(~/Library/CloudStorage) 아래.
    public static func isCloud(_ url: URL) -> Bool {
        let path = url.path
        return path.contains("/Library/CloudStorage/") || path.contains("/Library/Mobile Documents/")
    }

    public static func read(_ folder: URL) throws -> [FileItem] {
        try FileManager.default
            .contentsOfDirectory(at: folder, includingPropertiesForKeys: keys + (isCloud(folder) ? cloudKeys : []), options: [])
            .map(item(for:))
    }

    public static func item(for url: URL) -> FileItem {
        let isCloud = isCloud(url)
        let values = try? url.resourceValues(forKeys: Set(keys + (isCloud ? cloudKeys : [])))
        let isLink = values?.isSymbolicLink ?? false
        var isDirectory = values?.isDirectory ?? false
        var isPackage = values?.isPackage ?? false
        if isLink {
            // 링크 자체를 항목으로 두되, 가리키는 대상이 폴더면 들어갈 수 있게 한다.
            let target = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            isDirectory = target?.isDirectory ?? false
            isPackage = target?.isPackage ?? false
        }
        let isFolder = isDirectory && !isPackage
        // 폴더는 ‘데스크탑’, ‘다운로드’처럼 Finder와 같은 이름을 쓴다. 파일은 확장자를 항상 보여 준다.
        let name = isFolder && !isLink ? (values?.localizedName ?? url.lastPathComponent) : url.lastPathComponent
        return FileItem(
            url: url, name: name, isFolder: isFolder, isPackage: isPackage,
            isHidden: values?.isHidden ?? url.lastPathComponent.hasPrefix("."),
            isSymlink: isLink,
            size: isDirectory ? nil : values?.fileSize.map(Int64.init),
            modified: values?.contentModificationDate,
            tags: FileTags.read(url),
            cloud: isCloud ? cloudStatus(values) : nil
        )
    }

    static func cloudStatus(_ values: URLResourceValues?) -> CloudStatus? {
        guard let values, values.isUbiquitousItem == true else { return nil }
        if values.ubiquitousItemIsUploading == true { return .uploading }
        if values.ubiquitousItemIsDownloading == true { return .downloading }
        return values.ubiquitousItemDownloadingStatus == .notDownloaded ? .cloudOnly : .downloaded
    }
}
