import Foundation

/// 검색용 문자열만 NFC로 정규화한다. 실제 파일 작업은 원래 URL을 쓴다.
public enum SearchText {
    public static func normalize(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased()
    }

    public static func matches(_ name: String, query: String) -> Bool {
        let q = normalize(query.trimmingCharacters(in: .whitespaces))
        return q.isEmpty || normalize(name).contains(q)
    }
}
