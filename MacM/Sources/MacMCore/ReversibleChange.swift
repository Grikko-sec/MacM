import Foundation

/// 되돌릴 수 있는 파일 변경: 옮기기(이름 변경 포함)와 휴지통으로 보내기.
/// 실행하면 그 변경을 되돌리는 변경을 돌려주므로, 실행 취소와 실행 복귀가 같은 방식으로 동작한다.
public struct ReversibleChange: Sendable, Equatable {
    public struct Move: Sendable, Equatable {
        public let from: URL
        public let to: URL
        public init(from: URL, to: URL) {
            self.from = from
            self.to = to
        }
    }

    /// 메뉴에 보일 이름. 예: ‘이동’ → ‘이동 실행 취소’.
    public var name: String
    public var moves: [Move]
    public var trash: [URL]

    public init(name: String, moves: [Move] = [], trash: [URL] = []) {
        self.name = name
        self.moves = moves
        self.trash = trash
    }

    public var isEmpty: Bool { moves.isEmpty && trash.isEmpty }

    /// 끝난 작업을 되돌리는 변경. 영구 삭제는 되돌릴 수 없어 nil.
    public static func undoing(_ kind: OperationKind, report: OperationReport) -> ReversibleChange? {
        var change = ReversibleChange(name: kind.verb)
        for result in report.results {
            guard case .done(let target?) = result.outcome else { continue }
            switch kind {
            case .move, .trash: change.moves.append(Move(from: target, to: result.source))
            case .copy, .compress, .extract: change.trash.append(target)
            case .deletePermanently: return nil
            }
        }
        return change.isEmpty ? nil : change
    }

    /// 실행하고, 되돌리는 변경과 실패한 항목의 설명을 돌려준다.
    /// 옮길 자리가 다른 항목에 막혀 있으면 그 항목이 먼저 옮겨진 뒤 다시 시도한다(이름 바꾸기 연쇄).
    public func apply() -> (inverse: ReversibleChange, failures: [String]) {
        let fm = FileManager.default
        var inverse = ReversibleChange(name: name)
        var failures: [String] = []
        var pending = moves
        while !pending.isEmpty {
            var blocked: [Move] = []
            for move in pending {
                if !FileSystem.exists(move.from) {
                    failures.append("‘\(move.from.lastPathComponent)’이(가) 없습니다.")
                } else if FileSystem.exists(move.to) && !sameItemDifferentCase(move) {
                    blocked.append(move)
                } else {
                    do {
                        try FileActions.move(move.from, to: move.to)
                        inverse.moves.append(Move(from: move.to, to: move.from))
                    } catch {
                        failures.append("‘\(move.from.lastPathComponent)’: \(error.localizedDescription)")
                    }
                }
            }
            if blocked.count == pending.count {
                failures += blocked.map { "‘\($0.to.lastPathComponent)’ 자리에 다른 항목이 있습니다." }
                break
            }
            pending = blocked
        }
        for url in trash {
            var trashed: NSURL?
            do {
                try fm.trashItem(at: url, resultingItemURL: &trashed)
                if let trashed { inverse.moves.append(Move(from: trashed as URL, to: url)) }
            } catch {
                failures.append("‘\(url.lastPathComponent)’: \(error.localizedDescription)")
            }
        }
        inverse.moves.reverse()
        return (inverse, failures)
    }

    /// 대소문자만 다른 이름 바꾸기는 대소문자 구분 없는 볼륨에서 자기 자신을 가리킨다.
    private func sameItemDifferentCase(_ move: Move) -> Bool {
        move.from.deletingLastPathComponent().path == move.to.deletingLastPathComponent().path
            && move.from.lastPathComponent.lowercased() == move.to.lastPathComponent.lowercased()
    }
}
