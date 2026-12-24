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
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        for _ in 0..<100 {
            cache.update(key, [1,3])
            cache.save(keeping: [key])
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        precondition(attrs[.modificationDate] as? Date == date)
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

        let matches = root.appendingPathComponent("matches")
        let hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        let token = PreviewProofs.token(id, date, hash)
        var proofs = PreviewProofs(file: matches)
        precondition(PreviewProofs.matches(Data("abc".utf8), hash))
        precondition(!PreviewProofs.matches(Data("abd".utf8), hash))
        precondition(!proofs.contains(token))
        proofs.remember(token)
        proofs.remember(token)
        let saved = try Data(contentsOf: matches)
        precondition(saved == token && saved.count == 32)
        proofs = PreviewProofs(file: matches)
        precondition(proofs.contains(token))
        precondition(!proofs.contains(PreviewProofs.token(id, date.addingTimeInterval(1), hash)))
        precondition(!proofs.contains(PreviewProofs.token(id, date, "other")))
        precondition(!proofs.contains(PreviewProofs.token("other", date, hash)))
        try saved.dropLast().write(to: matches)
        precondition(!PreviewProofs(file: matches).contains(token))
        print("Photo preview content check, privacy, invalidation and truncated cache PASS")
    }
}
