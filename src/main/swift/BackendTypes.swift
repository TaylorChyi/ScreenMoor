import Foundation

/// Only explicitly sanitised failures cross the desktop and MCP boundaries.
/// Never propagate an arbitrary process message, URL, serial or filesystem error.
struct BackendError: LocalizedError, Equatable {
    let message: String
    let conflict: Bool
    var errorDescription: String? { message }

    init(_ message: String, conflict: Bool = false) {
        self.message = message
        self.conflict = conflict
    }

    static func reason(_ error: Error) -> String {
        (error as? BackendError)?.message ?? "操作未完成，请检查设备连接和文件权限"
    }
}

enum BackendPath {
    static let root = "/storage/media/100/local/files/Docs"

    @discardableResult
    static func component(_ value: String) throws -> String {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.utf8.first != 46,
              value.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil else {
            throw BackendError("请使用单个公开文件或相册名称")
        }
        return value
    }

    static func folder(_ value: String) throws -> String {
        if value.isEmpty { return root }
        for part in value.split(separator: "/", omittingEmptySubsequences: false) {
            try component(String(part))
        }
        return root + "/" + value
    }
}

struct BackendEntry: Codable, Equatable, Sendable {
    let name: String
    let directory: Bool
    let size: Int64
}

struct BackendAsset: Codable, Equatable, Sendable {
    let album: String
    let name: String
    let size: Int64
    let modified: Int64
    var video: Bool? = nil
    var receipt: String? = nil
}

struct BackendRequest: Decodable, Sendable {
    struct Range: Decodable, Sendable {
        let version: String
        let offset: Int64
        let count: Int
    }

    let id: Int64
    let op: String
    let session: Int64
    var folder: String?
    var paths: [String]?
    var items: [BackendAsset]?
    var destination: String?
    var range: Range?
    var targetName: String?

    var cancellable: Bool {
        ["export", "download", "upload", "upload-gallery"].contains(op)
    }

    var exclusive: Bool {
        cancellable || ["export-one", "file-create", "file-rename", "file-copy",
                        "file-move", "file-delete", "file-undo"].contains(op)
    }
}

extension BackendRequest {
    // Theme and language changes are also sent while a phone is being identified.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        op = try c.decode(String.self, forKey: .op)
        id = try c.decodeIfPresent(Int64.self, forKey: .id) ?? 0
        session = try c.decodeIfPresent(Int64.self, forKey: .session) ?? 0
        folder = try c.decodeIfPresent(String.self, forKey: .folder)
        paths = try c.decodeIfPresent([String].self, forKey: .paths)
        items = try c.decodeIfPresent([BackendAsset].self, forKey: .items)
        destination = try c.decodeIfPresent(String.self, forKey: .destination)
        range = try c.decodeIfPresent(Range.self, forKey: .range)
        targetName = try c.decodeIfPresent(String.self, forKey: .targetName)
    }

    private enum Field: CodingKey {
        case id, op, session, folder, paths, items, destination, range, targetName
    }
}
