import Foundation

#if MTP_TEST
struct BackendEntry: Equatable { let name: String; let directory: Bool; let size: Int64 }
struct BackendDevice {
    let hdc = URL(fileURLWithPath: "/missing/hdc")
    func check() throws { }
    func report(_ bytes: Int64) { }
    func completed(_ bytes: Int64) { }
}
#endif

private final class SyntheticPhone: MTPWire {
    let edge: Int64 = 1 << 32
    var pending: [Data] = []
    var extended = false
    var noCloseAck = false
    var foreignSession = false
    var ownExistingSession = false
    var wrongTransaction = false
    var moved = false
    var truncated = false
    var closeCount = 0
    var releaseCount = 0
    var lastOperation: UInt16 = 0
    var lastParameters: [UInt32] = []
    let name = "录像.mp4"

    func send(_ bytes: Data, timeout: Int32) throws {
        precondition(bytes.count >= 12 && value32(bytes, 0) == bytes.count && value16(bytes, 4) == 1)
        let operation = value16(bytes, 6), id = value32(bytes, 8)
        let parameters = stride(from: 12, to: bytes.count, by: 4).map { value32(bytes, $0) }
        lastOperation = operation
        lastParameters = parameters
        var data: Data?
        var response = Data()
        var code: UInt16 = 0x2001
        switch operation {
        case 0x1001:
            let operations: [UInt16] = [0x1002, 0x1003, 0x1004, 0x9805, 0x101b, extended ? 0x95c1 : 0x1008]
            var info = Data(repeating: 0, count: 11)
            info.append(le32(UInt32(operations.count)))
            for code in operations { info.append(le16(code)) }
            data = info
        case 0x1002:
            precondition(id == 0 && parameters == [MTPProtocol.session])
            if foreignSession { code = 0x201e; response = le32(999) }
            if ownExistingSession { code = 0x201e; response = le32(MTPProtocol.session) }
        case 0x1003:
            closeCount += 1
            precondition(timeout <= 150)
            if noCloseAck { return }
        case 0x1004: data = le32(1) + le32(123)
        case 0x9805:
            let parent = parameters[0], depth = parameters[4]
            var fields = Data()
            var propertyCount: UInt32 = 0
            if parent == UInt32.max || parent == 4 {
                fields += properties(4, 0, "Download", 0, true)
                propertyCount += 5
            }
            if parent != UInt32.max && (parent == 9 || depth == 1) {
                fields += properties(9, moved ? 12 : 4, name, edge + 321, false)
                propertyCount += 5
            }
            data = le32(propertyCount) + fields
        case 0x101b, 0x95c1:
            data = truncated ? Data([65, 0, 66]) : Data([65, 0, 66, 67])
        default: fatalError("unexpected MTP operation")
        }
        if let data {
            let raw = packet(2, operation, id, data)
            pending.append(Data(raw.prefix(13)))
            pending.append(Data(raw.dropFirst(13)))
        }
        pending.append(packet(3, code, wrongTransaction ? id + 1 : id, response))
    }

    func receive(_ limit: Int, timeout: Int32) throws -> Data {
        guard !pending.isEmpty else { throw NSError(domain: "synthetic", code: 1) }
        let part = pending.removeFirst()
        precondition(part.count <= limit && timeout > 0)
        return part
    }
    func close() { releaseCount += 1 }

    private func properties(_ handle: UInt32, _ parent: UInt32, _ name: String,
                            _ size: Int64, _ folder: Bool) -> Data {
        let id = le32(handle)
        var result = Data()
        result.append(id); result.append(le16(0xdc01)); result.append(le16(6)); result.append(le32(123))
        result.append(id); result.append(le16(0xdc02)); result.append(le16(4)); result.append(le16(folder ? 0x3001 : 0x3000))
        result.append(id); result.append(le16(0xdc04)); result.append(le16(8)); result.append(le64(UInt64(size)))
        result.append(id); result.append(le16(0xdc07)); result.append(le16(0xffff))
        result.append(UInt8(name.utf16.count + 1))
        for unit in name.utf16 { result.append(le16(unit)) }
        result.append(le16(0))
        result.append(id); result.append(le16(0xdc0b)); result.append(le16(6)); result.append(le32(parent))
        return result
    }
}

private func le16(_ n: UInt16) -> Data { Data([UInt8(truncatingIfNeeded: n), UInt8(truncatingIfNeeded: n >> 8)]) }
private func le32(_ n: UInt32) -> Data { le16(UInt16(truncatingIfNeeded: n)) + le16(UInt16(truncatingIfNeeded: n >> 16)) }
private func le64(_ n: UInt64) -> Data { le32(UInt32(truncatingIfNeeded: n)) + le32(UInt32(truncatingIfNeeded: n >> 32)) }
private func value16(_ data: Data, _ i: Int) -> UInt16 { UInt16(data[i]) | UInt16(data[i + 1]) << 8 }
private func value32(_ data: Data, _ i: Int) -> UInt32 { UInt32(value16(data, i)) | UInt32(value16(data, i + 2)) << 16 }
private func packet(_ kind: UInt16, _ code: UInt16, _ id: UInt32, _ payload: Data) -> Data {
    le32(UInt32(payload.count + 12)) + le16(kind) + le16(code) + le32(id) + payload
}

#if !BACKEND_SUITE
@main
#endif
struct BackendMTPTest {
    static func main() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = root.appendingPathComponent("Resources/hdc/mac-arm64/libusb_shared.dylib")
        try files.createDirectory(at: library.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try Data("abc".utf8).write(to: library)
        precondition(!MTPComponent.matches(library))
        let value = ["ScreenMoorUSBHash": "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"]
        try PropertyListEncoder().encode(value).write(to: root.appendingPathComponent("Info.plist"))
        precondition(MTPComponent.matches(library))
        try Data("abcd".utf8).write(to: library)
        precondition(!MTPComponent.matches(library))
        let phone = SyntheticPhone()
        let mtp = try MTPProtocol(phone)
        let listed = try mtp.list("Download")
        precondition(listed == [BackendEntry(name: phone.name, directory: false, size: phone.edge + 321)])
        let handle = try mtp.file("Download/" + phone.name, size: phone.edge + 321)
        let block = try mtp.read(handle, offset: phone.edge - 4, count: 4)
        precondition(block == Data([65, 0, 66, 67]))
        precondition(phone.lastOperation == 0x101b && phone.lastParameters == [9, UInt32.max - 3, 4])
        for offset in [-1, phone.edge - 3, phone.edge, Int64.max] {
            precondition(!mtp.supports(offset: offset, count: 4))
        }
        do { _ = try mtp.file("Download/" + phone.name, size: 42); fatalError("stale size") }
        catch { }
        phone.moved = true
        do { _ = try mtp.file("Download/" + phone.name, size: phone.edge + 321); fatalError("moved item") }
        catch { }
        mtp.close(); mtp.close()
        precondition(phone.closeCount == 1 && phone.releaseCount == 1)

        let widePhone = SyntheticPhone(); widePhone.extended = true
        let wide = try MTPProtocol(widePhone)
        let wideBlock = try wide.read(9, offset: widePhone.edge + 103, count: 4)
        precondition(wideBlock == Data([65, 0, 66, 67]))
        precondition(widePhone.lastOperation == 0x95c1 && widePhone.lastParameters == [9, 103, 1, 4])
        widePhone.truncated = true
        do { _ = try wide.read(9, offset: 0, count: 4); fatalError("short block") }
        catch { }
        wide.close()

        let foreign = SyntheticPhone(); foreign.foreignSession = true
        do { _ = try MTPProtocol(foreign); fatalError("foreign session") }
        catch { precondition(foreign.closeCount == 0 && foreign.releaseCount == 1) }
        let corrupt = SyntheticPhone(); corrupt.wrongTransaction = true
        do { _ = try MTPProtocol(corrupt); fatalError("wrong transaction") }
        catch { precondition(corrupt.closeCount == 0 && corrupt.releaseCount == 1) }
        let recovered = SyntheticPhone(); recovered.ownExistingSession = true; recovered.noCloseAck = true
        let recoveredSession = try MTPProtocol(recovered)
        recoveredSession.close()
        precondition(recovered.closeCount == 1 && recovered.releaseCount == 1)
        print("BackendMTPTest PASS: fragmented protocol, foreign session, stale path, 4 GiB boundary")
    }
}
