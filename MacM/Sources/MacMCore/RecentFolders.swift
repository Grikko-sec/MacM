import Foundation

/// 최근에 연 폴더. 새로 연 폴더가 맨 앞에 오고, 같은 폴더는 한 번만 남는다.
public enum RecentFolders {
    public static let limit = 15

    public static func adding(_ path: String, to list: [String], limit: Int = limit) -> [String] {
        Array(([path] + list.filter { $0 != path }).prefix(limit))
    }
}
