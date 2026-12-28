import Foundation

public enum OperationKind: String, Sendable {
    case copy, move, trash, deletePermanently, compress, extract

    public var verb: String {
        switch self {
        case .copy: "복사"
        case .move: "이동"
        case .trash: "휴지통으로 이동"
        case .deletePermanently: "영구 삭제"
        case .compress: "압축"
        case .extract: "압축 풀기"
        }
    }
}

public enum ConflictResolution: String, Sendable, CaseIterable {
    case skip, keepBoth, replace
}

/// 요청 시점에 원본, 목적지, 작업 종류, 충돌 처리를 고정한다. 대기 중 패널을 바꿔도 바뀌지 않는다.
public struct OperationRequest: Identifiable, Sendable {
    public let id = UUID()
    public let kind: OperationKind
    public let sources: [URL]
    public let destination: URL?
    /// 원본 경로별 충돌 처리. 없으면 건너뛰기.
    public let resolutions: [String: ConflictResolution]

    public init(kind: OperationKind, sources: [URL], destination: URL? = nil, resolutions: [String: ConflictResolution] = [:]) {
        self.kind = kind
        self.sources = sources
        self.destination = destination
        self.resolutions = resolutions
    }
}

public enum OperationProblem: Error, Equatable, Sendable {
    case noTargets
    case noDestination
    case sameFolder
    case intoItself(String)
    case crossVolumeMove

    public var message: String {
        switch self {
        case .noTargets: "작업할 항목이 없습니다."
        case .noDestination: "목적지가 없습니다."
        case .sameFolder: "원본과 목적지가 같은 폴더입니다."
        case .intoItself(let name): "‘\(name)’ 폴더를 자기 자신이나 그 하위 폴더로 옮길 수 없습니다."
        case .crossVolumeMove: "다른 볼륨으로는 이동할 수 없습니다. 복사한 뒤 원본을 직접 지우세요."
        }
    }
}

public struct Conflict: Identifiable, Sendable, Equatable {
    public var id: String { source.path }
    public let source: URL
    public let existing: URL
    /// 원본이나 기존 항목이 폴더면 교체할 수 없다(폴더 병합·전체 교체는 1.0에서 제외).
    public let involvesFolder: Bool
}

public enum OperationCheck {
    /// 실행을 막아야 하는 문제. 문제가 없으면 nil.
    public static func problem(kind: OperationKind, sources: [URL], destination: URL?) -> OperationProblem? {
        guard !sources.isEmpty else { return .noTargets }
        if kind == .compress || kind == .extract { return destination == nil ? .noDestination : nil }
        guard kind == .copy || kind == .move else { return nil }
        guard let destination else { return .noDestination }
        let destinationPath = destination.resolvingSymlinksInPath().path
        for source in sources {
            let sourcePath = source.resolvingSymlinksInPath().path
            if source.deletingLastPathComponent().resolvingSymlinksInPath().path == destinationPath {
                return .sameFolder
            }
            if destinationPath == sourcePath || destinationPath.hasPrefix(sourcePath + "/") {
                return .intoItself(source.lastPathComponent)
            }
        }
        if kind == .move, let first = sources.first,
            !sameVolume(first.deletingLastPathComponent(), destination)
        {
            return .crossVolumeMove
        }
        return nil
    }

    public static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        func volume(_ url: URL) -> NSObject? {
            (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        }
        guard let va = volume(a), let vb = volume(b) else { return false }
        return va.isEqual(vb)
    }

    public static func conflicts(sources: [URL], destination: URL) -> [Conflict] {
        sources.compactMap { source in
            let target = destination.appending(path: source.lastPathComponent)
            guard FileSystem.exists(target) else { return nil }
            return Conflict(
                source: source, existing: target,
                involvesFolder: FileSystem.isDirectory(source) || FileSystem.isDirectory(target))
        }
    }
}

/// 링크를 따라가지 않는 존재·종류 확인.
public enum FileSystem {
    public static func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    public static func isDirectory(_ url: URL) -> Bool {
        let type = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
        return type == .typeDirectory
    }
}

public struct FileActionError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum FileNaming {
    /// Finder처럼 ‘이름 2.확장자’, ‘이름 3.확장자’ 순으로 빈 이름을 찾는다.
    public static func uniqueName(for name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var number = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
            if !isTaken(candidate) { return candidate }
            number += 1
        }
    }

    public static func uniqueName(for name: String, in folder: URL) -> String {
        uniqueName(for: name) { FileSystem.exists(folder.appending(path: $0)) }
    }

    /// 쓸 수 없는 이름이면 이유를 돌려준다.
    public static func problem(with name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "이름을 입력하세요." }
        if trimmed == "." || trimmed == ".." { return "‘\(trimmed)’은 이름으로 쓸 수 없습니다." }
        if name.contains("/") || name.contains(":") { return "이름에 ‘/’나 ‘:’를 쓸 수 없습니다." }
        return nil
    }
}

public enum FileActions {
    /// 같은 폴더 안에서 이름을 바꾼다. 대소문자만 바꾸는 경우도 처리한다.
    @discardableResult
    public static func rename(_ url: URL, to newName: String) throws -> URL {
        if let problem = FileNaming.problem(with: newName) { throw FileActionError(problem) }
        let folder = url.deletingLastPathComponent()
        let target = folder.appending(path: newName)
        if newName == url.lastPathComponent { return url }
        let fm = FileManager.default
        if newName.lowercased() == url.lastPathComponent.lowercased() {
            // 대소문자를 구분하지 않는 볼륨에서는 같은 항목으로 보이므로 임시 이름을 거친다.
            let temp = folder.appending(path: ".\(UUID().uuidString).macm-rename")
            try fm.moveItem(at: url, to: temp)
            do {
                try fm.moveItem(at: temp, to: target)
            } catch {
                try? fm.moveItem(at: temp, to: url)
                throw error
            }
            return target
        }
        if FileSystem.exists(target) { throw FileActionError("‘\(newName)’ 이름이 이미 있습니다.") }
        try fm.moveItem(at: url, to: target)
        return target
    }

    /// 옮긴다. 같은 폴더 안이면 이름 변경 규칙(대소문자만 변경 포함)을 따른다.
    public static func move(_ url: URL, to target: URL) throws {
        if url.deletingLastPathComponent().path == target.deletingLastPathComponent().path {
            try rename(url, to: target.lastPathComponent)
        } else {
            try FileManager.default.moveItem(at: url, to: target)
        }
    }

    /// 빈 파일을 만든다. 이름이 있으면 ‘이름 2.txt’처럼 번호를 붙인다.
    @discardableResult
    public static func createFile(in folder: URL, name: String = "새로운 텍스트 파일.txt") throws -> URL {
        let target = folder.appending(path: FileNaming.uniqueName(for: name, in: folder))
        guard FileManager.default.createFile(atPath: target.path, contents: Data()) else {
            throw FileActionError("‘\(target.lastPathComponent)’ 파일을 만들 수 없습니다.")
        }
        return target
    }

    /// Finder처럼 같은 폴더에 ‘이름 복사본.확장자’(있으면 ‘이름 복사본 2.확장자’)로 복제한다.
    @discardableResult
    public static func duplicate(_ url: URL) throws -> URL {
        let folder = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        let ext = url.pathExtension
        // 확장자가 없거나 ‘.env’처럼 점으로 시작하는 이름은 끝에 붙인다.
        let copyName = ext.isEmpty || name == "." + ext
            ? name + " 복사본"
            : String(name.dropLast(ext.count + 1)) + " 복사본." + ext
        let target = folder.appending(path: FileNaming.uniqueName(for: copyName, in: folder))
        try FileManager.default.copyItem(at: url, to: target)
        return target
    }

    @discardableResult
    public static func createFolder(in folder: URL, name: String = "새로운 폴더") throws -> URL {
        let target = folder.appending(path: FileNaming.uniqueName(for: name, in: folder), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        return target
    }
}
