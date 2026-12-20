import Foundation

public enum StatusText {
    /// 예: ‘표시 3개 · 128 MB → 12월’, 폴더가 섞이면 ‘표시 4개 · 파일 128 MB + 폴더 1개 → 12월’.
    public static func summary(for state: PanelState, destination: String) -> String {
        let marked = state.items.filter { state.marked.contains($0.id) }
        guard !marked.isEmpty else {
            let total = state.items.filter { state.showHidden || !$0.isHidden }.count
            return state.filter.isEmpty ? "항목 \(total)개" : "항목 \(state.visible.count)/\(total)개"
        }
        // 크기를 계산해 둔 폴더는 파일처럼 용량에 더한다.
        let files = marked.filter { state.size(of: $0) != nil }
        let folders = marked.count - files.count
        let bytes = ByteCountFormatter.string(
            fromByteCount: files.reduce(0) { $0 + (state.size(of: $1) ?? 0) }, countStyle: .file)
        let amount =
            if folders == 0 { bytes }
            else if files.isEmpty { "폴더 \(folders)개" }
            else { "파일 \(bytes) + 폴더 \(folders)개" }
        var text = "표시 \(marked.count)개 · \(amount) → \(destination)"
        if state.hiddenMarkedCount > 0 { text += " · 가려진 표시 \(state.hiddenMarkedCount)개" }
        return text
    }
}
