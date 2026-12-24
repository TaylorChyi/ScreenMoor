import Foundation
import CryptoKit

// Only sizes and versioned hashes of local identifiers. Re-check modified assets.
// A missing or unreadable cache always falls back to PhotoKit. The cache alone cannot mark a duplicate.
struct SizeIndex {
    let file: URL
    private var dirty = false
    private var sizes: [String:[Int]]
    init(file: URL) {
        self.file = file
        if let data = try? Data(contentsOf: file),
           let previous = try? PropertyListDecoder().decode([String:[Int]].self, from: data) {
            sizes = previous
        } else {
            sizes = [:]
        }
    }
    static func key(_ id: String, _ date: Date) -> String {
        let version = String(date.timeIntervalSinceReferenceDate.bitPattern)
        return Data(SHA256.hash(data: Data((id + "/" + version).utf8))).base64EncodedString()
    }
    func canSkip(_ key: String, _ wanted: Set<Int>) -> Bool {
        guard let known = sizes[key], !known.isEmpty else { return false }
        return wanted.isDisjoint(with: known)
    }
    mutating func update(_ key: String, _ values: [Int?]) {
        let valid = values.compactMap { $0 }.filter { $0 > 0 }
        let next = !valid.isEmpty && valid.count == values.count ? valid : nil
        guard sizes[key] != next else { return }
        sizes[key] = next
        dirty = true
    }
    mutating func save(keeping: Set<String>? = nil) {
        if let keep = keeping, sizes.keys.contains(where: { !keep.contains($0) }) {
            sizes = sizes.filter { keep.contains($0.key) }
            dirty = true
        }
        guard dirty else { return }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        do {
            try encoder.encode(sizes).write(to: file, options: .atomic)
            dirty = false
        } catch { /* Optional cache. Retry at the next checkpoint. */ }
    }
}

// A proof binds a specific version of a local Photos asset to a confirmed
// import. Nothing here contains an asset identifier, filename or image data.
// Losing this optional cache just means verifying a local original once more.
struct PreviewProofs {
    static var location: URL {
        URL.cachesDirectory.appendingPathComponent("com.taylorchyi.puralink/preview-matches-v1")
    }

    static func token(_ id: String, _ date: Date, _ digest: String) -> Data {
        Data(SHA256.hash(data: Data((SizeIndex.key(id, date) + "/" + digest).utf8)))
    }

    static func matches(_ bytes: Data, _ digest: String) -> Bool {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == digest
    }

    private let file: URL
    private var verified: Set<Data> = []

    init(file: URL = location) {
        self.file = file
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= 16 * 1024 * 1024, let data = try? handle.readToEnd() else { return }
        for start in stride(from: 0, to: data.count - 31, by: 32) {
            verified.insert(data.subdata(in: start..<start+32))
        }
    }

    func contains(_ token: Data) -> Bool { verified.contains(token) }

    mutating func remember(_ token: Data) {
        guard token.count == 32, verified.insert(token).inserted else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        // A single append also lets the importer add matches while browsing.
        let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_size < 16 * 1024 * 1024 else { return }
        _ = token.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }
}
