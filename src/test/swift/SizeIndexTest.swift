import Foundation

@main
struct SizeIndexTest {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("cache.plist")
        let id = "test-asset-identifier"
        let date = Date(timeIntervalSince1970: 1234)
        let key = SizeIndex.key(id, date)
        let updated = SizeIndex.key(id, date.addingTimeInterval(1))
        var cache = SizeIndex(file: file)
        precondition(!cache.canSkip(key, [1]))
        cache.update(key,[1,3])
        cache.save()
        let data = try Data(contentsOf: file)
        precondition(data.range(of: Data(id.utf8)) == nil)
        cache = SizeIndex(file: file)
        precondition(cache.canSkip(key,[2,4]))
        precondition(!cache.canSkip(key,[3,5]))
        precondition(!cache.canSkip(updated,[2,4]))
        cache.update(key,[1,nil])
        precondition(!cache.canSkip(key,[2]))
        cache.update(key,[0])
        precondition(!cache.canSkip(key,[2]))
        cache.update(key,[4])
        cache.save(keeping: [updated])
        precondition(!SizeIndex(file: file).canSkip(key,[2]))
        try Data("truncated".utf8).write(to:file)
        precondition(!SizeIndex(file: file).canSkip(key,[2]))
        print("SizeIndex persistence, invalidation, missing metadata, privacy, and recovery PASS")
    }
}
