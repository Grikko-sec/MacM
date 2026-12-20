import Foundation

/// 하위 폴더 이름 검색. 링크를 따라가지 않고 앱 번들 같은 패키지 내부는 보지 않는다.
public enum RecursiveSearch {
    /// 찾은 항목을 묶음으로 넘긴다. 한도에 닿으면 true.
    @discardableResult
    public static func run(
        in root: URL, query: String, includeHidden: Bool, limit: Int,
        cancel: CancellationFlag, found: ([FileItem]) -> Void
    ) -> Bool {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !includeHidden { options.insert(.skipsHiddenFiles) }
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: DirectoryReader.keys, options: options,
            errorHandler: { _, _ in true })  // 읽을 수 없는 폴더는 건너뛰고 계속한다.
        else { return false }

        var batch: [FileItem] = []
        var count = 0
        var lastFlush = Date()
        while let url = enumerator.nextObject() as? URL {
            if cancel.isCancelled { break }
            guard SearchText.matches(url.lastPathComponent, query: query) else { continue }
            batch.append(DirectoryReader.item(for: url))
            count += 1
            if count >= limit {
                found(batch)
                return true
            }
            if batch.count >= 50 || Date().timeIntervalSince(lastFlush) > 0.2 {
                found(batch)
                batch = []
                lastFlush = Date()
            }
        }
        if !batch.isEmpty { found(batch) }
        return false
    }
}

/// ‘경로로 이동’ 입력 해석: ~ 확장, 상대 경로는 현재 폴더 기준.
public enum PathInput {
    public static func resolve(_ text: String, relativeTo folder: URL) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = expanded.hasPrefix("/")
            ? URL(filePath: expanded)
            : folder.appending(path: expanded)
        return url.standardizedFileURL
    }
}
