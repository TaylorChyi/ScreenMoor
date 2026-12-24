import Foundation
import CryptoKit

// Only sizes and versioned hashes of local identifiers. Re-check modified assets.
// A missing or unreadable cache always falls back to PhotoKit. The cache alone cannot mark a duplicate.
struct SizeIndex {
    let file: URL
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
        sizes[key] = !valid.isEmpty && valid.count == values.count ? valid : nil
    }
    mutating func save(keeping: Set<String>? = nil) {
        if let keep = keeping { sizes = sizes.filter { keep.contains($0.key) } }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try? encoder.encode(sizes).write(to: file,options: .atomic)
    }
}
