import Foundation
import Darwin
import CryptoKit

private enum MTPFailure: Error { case invalid, unavailable, busy, transport }

protocol MTPWire: AnyObject {
    func send(_ bytes: Data, timeout: Int32) throws
    func receive(_ limit: Int, timeout: Int32) throws -> Data
    func close()
}

/// Read-only MTP transactions. A caller owns and serialises one complete operation.
final class MTPProtocol {
    static let session: UInt32 = 0x01234015
    static let block = 2 * 1024 * 1024
    private let wire: MTPWire
    private var transaction: UInt32 = 0
    private var storage: UInt32 = 0
    private var extended = false
    private var owned = false
    private var closed = false

    init(_ wire: MTPWire) throws {
        self.wire = wire
        do {
            var info = Cursor(try exchange(0x1001))
            try info.skip(8)
            let vendorLength = Int(try info.byte())
            try info.skip(vendorLength * 2 + 2)
            let count = Int(try info.u32())
            guard count > 0, count <= info.remaining / 2 else { throw MTPFailure.invalid }
            var operations = Set<UInt16>()
            for _ in 0..<count { operations.insert(try info.u16()) }
            guard [0x1002, 0x1003, 0x1004, 0x9805, 0x101b].allSatisfy(operations.contains) else {
                throw MTPFailure.unavailable
            }
            extended = operations.contains(0x95c1)
            transaction = 0
            _ = try exchange(0x1002, [Self.session])
            owned = true
            var ids = Cursor(try exchange(0x1004))
            guard try ids.u32() == 1 else { throw MTPFailure.invalid }
            storage = try ids.u32()
            guard ids.remaining == 0 else { throw MTPFailure.invalid }
        } catch {
            close()
            throw error
        }
    }

    deinit { close() }

    func close() {
        guard !closed else { return }
        closed = true
        if owned { _ = try? exchange(0x1003) }
        wire.close()
    }

    private struct Packet { let type: UInt16; let code: UInt16; let data: Data }

    private func receive(id: UInt32, deadline: UInt64) throws -> Packet {
        var accumulated = Data()
        var expected = -1
        var type: UInt16 = 0, code: UInt16 = 0
        for _ in 0..<256 {
            let now = DispatchTime.now().uptimeNanoseconds
            guard deadline > now else { throw MTPFailure.transport }
            let timeout = Int32(max(1, min(1500, Int((deadline - now) / 1_000_000))))
            let fragment = try wire.receive(256 * 1024, timeout: timeout)
            if fragment.isEmpty { continue }
            guard fragment.count <= 256 * 1024 else { throw MTPFailure.invalid }
            if expected < 0 {
                var header = Cursor(fragment)
                let length = Int(try header.u32())
                type = try header.u16()
                code = try header.u16()
                guard try header.u32() == id, length >= 12,
                      (type == 2 && length <= 4 * 1024 * 1024 + 12 || type == 3 && length <= 32) else {
                    throw MTPFailure.invalid
                }
                expected = length - 12
                accumulated.append(fragment.dropFirst(12))
            } else { accumulated.append(fragment) }
            guard accumulated.count <= expected else { throw MTPFailure.invalid }
            if accumulated.count == expected { return Packet(type: type, code: code, data: accumulated) }
        }
        throw MTPFailure.transport
    }

    private func exchange(_ operation: UInt16, _ parameters: [UInt32] = []) throws -> Data {
        let id = transaction
        transaction &+= 1
        var command = Data()
        command.put32(UInt32(12 + parameters.count * 4))
        command.put16(1)
        command.put16(operation)
        command.put32(id)
        for parameter in parameters { command.put32(parameter) }
        let timeout: Int32 = operation == 0x1003 ? 100 : 1500
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeout) * 1_000_000
        try wire.send(command, timeout: timeout)
        var reply = try receive(id: id, deadline: deadline)
        var payload: Data?
        if reply.type == 2 {
            guard reply.code == operation else { throw MTPFailure.invalid }
            payload = reply.data
            reply = try receive(id: id, deadline: deadline)
        }
        guard reply.type == 3 else { throw MTPFailure.invalid }
        if operation == 0x1002 && reply.code == 0x201e {
            var response = Cursor(reply.data)
            guard try response.u32() == Self.session, response.remaining == 0 else { throw MTPFailure.busy }
        } else {
            guard reply.code == 0x2001 else { throw MTPFailure.busy }
        }
        if operation != 0x1002 && operation != 0x1003 && payload == nil { throw MTPFailure.invalid }
        return payload ?? Data()
    }

    private struct Item: Equatable {
        let handle: UInt32
        let parent: UInt32
        let name: String
        let folder: Bool
        let size: Int64
    }
    private struct Properties {
        var storage: UInt32?, format: UInt16?, parent: UInt32?, name: String?, size: Int64?
        mutating func add(_ key: UInt16, _ type: UInt16, _ cursor: inout Cursor) throws {
            switch key {
            case 0xdc01:
                guard type == 6, storage == nil else { throw MTPFailure.invalid }
                storage = try cursor.u32()
            case 0xdc02:
                guard type == 4, format == nil else { throw MTPFailure.invalid }
                format = try cursor.u16()
            case 0xdc04:
                guard type == 8, size == nil else { throw MTPFailure.invalid }
                let raw = try cursor.u64()
                guard raw <= Int64.max else { throw MTPFailure.invalid }
                size = Int64(raw)
            case 0xdc07:
                guard type == 0xffff, name == nil else { throw MTPFailure.invalid }
                name = try cursor.mtpString()
            case 0xdc0b:
                guard type == 6, parent == nil else { throw MTPFailure.invalid }
                parent = try cursor.u32()
            default:
                if type == 0xffff { _ = try cursor.mtpString() }
                else {
                    guard (1...10).contains(type) else { throw MTPFailure.invalid }
                    try cursor.skip(1 << ((Int(type) - 1) / 2))
                }
            }
        }
    }

    private func properties(_ handle: UInt32, depth: UInt32) throws -> [UInt32: Item] {
        var cursor = Cursor(try exchange(0x9805, [handle, 0, UInt32.max, 0, depth]))
        let count = Int(try cursor.u32())
        guard count <= cursor.remaining / 9 else { throw MTPFailure.invalid }
        var rows: [UInt32: Properties] = [:]
        for _ in 0..<count {
            let object = try cursor.u32()
            guard object != 0 && object != UInt32.max else { throw MTPFailure.invalid }
            let key = try cursor.u16(), type = try cursor.u16()
            guard rows.count < 8192 || rows[object] != nil else { throw MTPFailure.invalid }
            var row = rows[object] ?? Properties()
            try row.add(key, type, &cursor)
            rows[object] = row
        }
        guard cursor.remaining == 0 else { throw MTPFailure.invalid }
        var result: [UInt32: Item] = [:]
        for (handle, row) in rows {
            guard row.storage == storage, let parent = row.parent, let name = row.name,
                  !name.isEmpty, !name.contains("/"), !name.contains("\0"),
                  !name.contains("\n"), !name.contains("\r"),
                  let format = row.format, let size = row.size else { throw MTPFailure.invalid }
            result[handle] = Item(handle: handle, parent: parent, name: name,
                                  folder: format == 0x3001, size: format == 0x3001 ? 0 : size)
        }
        return result
    }

    private func children(_ parent: UInt32) throws -> [String: Item] {
        var result: [String: Item] = [:]
        for item in try properties(parent, depth: 1).values {
            if item.handle == parent || item.name.hasPrefix(".") { continue }
            guard item.parent == parent || parent == UInt32.max && item.parent == 0,
                  result[item.name] == nil else { throw MTPFailure.invalid }
            result[item.name] = item
        }
        return result
    }

    private func resolve(_ relative: String, folder: Bool) throws -> Item {
        let components = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard (1...32).contains(components.count) else { throw MTPFailure.invalid }
        var parent = UInt32.max
        var item: Item?
        for (index, name) in components.enumerated() {
            guard !name.isEmpty, !name.hasPrefix(".") else { throw MTPFailure.invalid }
            item = try children(parent)[name]
            guard let item, item.folder == (folder || index < components.count - 1) else { throw MTPFailure.invalid }
            parent = item.handle
        }
        guard let item else { throw MTPFailure.invalid }
        return item
    }

    func list(_ relative: String) throws -> [BackendEntry] {
        let parent = try resolve(relative, folder: true).handle
        return try children(parent).values.map { BackendEntry(name: $0.name, directory: $0.folder, size: $0.size) }
    }

    func file(_ relative: String, size: Int64) throws -> UInt32 {
        let item = try resolve(relative, folder: false)
        guard item.size == size else { throw MTPFailure.invalid }
        return item.handle
    }

    func supports(offset: Int64, count: Int) -> Bool {
        guard offset >= 0, count > 0, count <= Self.block,
              Int64(count) <= Int64.max - offset else { return false }
        return extended || UInt64(offset) + UInt64(count) <= 0x1_0000_0000
    }

    func read(_ handle: UInt32, offset: Int64, count: Int) throws -> Data {
        guard supports(offset: offset, count: count) else { throw MTPFailure.unavailable }
        let operation: UInt16 = UInt64(offset) + UInt64(count) <= 0x1_0000_0000 ? 0x101b : 0x95c1
        let parameters = operation == 0x101b
            ? [handle, UInt32(truncatingIfNeeded: offset), UInt32(count)]
            : [handle, UInt32(truncatingIfNeeded: offset), UInt32(truncatingIfNeeded: offset >> 32), UInt32(count)]
        let result = try exchange(operation, parameters)
        guard result.count == count else { throw MTPFailure.invalid }
        return result
    }
}

private struct Cursor {
    let data: Data
    var index = 0
    init(_ data: Data) { self.data = data }
    var remaining: Int { data.count - index }
    mutating func skip(_ n: Int) throws {
        guard n >= 0 && n <= remaining else { throw MTPFailure.invalid }
        index += n
    }
    mutating func byte() throws -> UInt8 { guard remaining >= 1 else { throw MTPFailure.invalid }; defer { index += 1 }; return data[index] }
    mutating func u16() throws -> UInt16 { let a = try byte(), b = try byte(); return UInt16(a) | UInt16(b) << 8 }
    mutating func u32() throws -> UInt32 { let a = try u16(), b = try u16(); return UInt32(a) | UInt32(b) << 16 }
    mutating func u64() throws -> UInt64 { let a = try u32(), b = try u32(); return UInt64(a) | UInt64(b) << 32 }
    mutating func mtpString() throws -> String {
        let n = Int(try byte())
        if n == 0 { return "" }
        guard n * 2 <= remaining else { throw MTPFailure.invalid }
        var units: [UInt16] = []
        for _ in 0..<n { units.append(try u16()) }
        guard units.last == 0 else { throw MTPFailure.invalid }
        let text = Array(units.dropLast())
        var position = 0
        while position < text.count {
            let value = text[position]
            if (0xd800...0xdbff).contains(value) {
                guard position + 1 < text.count, (0xdc00...0xdfff).contains(text[position + 1]) else {
                    throw MTPFailure.invalid
                }
                position += 2
            } else {
                guard !(0xdc00...0xdfff).contains(value) else { throw MTPFailure.invalid }
                position += 1
            }
        }
        return String(decoding: text, as: UTF16.self)
    }
}

private extension Data {
    mutating func put16(_ value: UInt16) { append(UInt8(truncatingIfNeeded: value)); append(UInt8(truncatingIfNeeded: value >> 8)) }
    mutating func put32(_ value: UInt32) { put16(UInt16(truncatingIfNeeded: value)); put16(UInt16(truncatingIfNeeded: value >> 16)) }
}

/// The signed app records the digest of the supplied library when it is built.
/// A damaged or mismatched component must select HDC before calling dlopen.
enum MTPComponent {
    static func matches(_ url: URL) -> Bool {
        var info = stat()
        guard url.isFileURL, url.lastPathComponent == "libusb_shared.dylib",
              lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (1...8_388_608).contains(info.st_size) else { return false }
        let contents = (0..<4).reduce(url) { current, _ in current.deletingLastPathComponent() }
        guard url.standardizedFileURL.path == contents.appendingPathComponent("Resources/hdc/mac-arm64/libusb_shared.dylib").path,
              let plist = try? Data(contentsOf: contents.appendingPathComponent("Info.plist")),
              let properties = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              let digest = properties["ScreenMoorUSBHash"] as? String,
              let bytes = try? Data(contentsOf: url), bytes.count == info.st_size else { return false }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == digest
    }
}

/// Loads only the library beside this app's HDC. Claims class-6 MTP, never HDC, MTP reset or detach.
private final class MTPUSB: MTPWire {
    private typealias Init = @convention(c) (UnsafeMutablePointer<OpaquePointer?>?) -> Int32
    private typealias Exit = @convention(c) (OpaquePointer?) -> Void
    private typealias GetList = @convention(c) (OpaquePointer?, UnsafeMutablePointer<UnsafeMutablePointer<OpaquePointer?>?>?) -> Int
    private typealias FreeList = @convention(c) (UnsafeMutablePointer<OpaquePointer?>?, Int32) -> Void
    private typealias GetDescriptor = @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?) -> Int32
    private typealias GetConfig = @convention(c) (OpaquePointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> Int32
    private typealias FreeConfig = @convention(c) (UnsafeMutableRawPointer?) -> Void
    private typealias Open = @convention(c) (OpaquePointer?, UnsafeMutablePointer<OpaquePointer?>?) -> Int32
    private typealias Close = @convention(c) (OpaquePointer?) -> Void
    private typealias Serial = @convention(c) (OpaquePointer?, UInt8, UnsafeMutablePointer<UInt8>?, Int32) -> Int32
    private typealias Interface = @convention(c) (OpaquePointer?, Int32) -> Int32
    private typealias Bulk = @convention(c) (OpaquePointer?, UInt8, UnsafeMutablePointer<UInt8>?, Int32, UnsafeMutablePointer<Int32>?, UInt32) -> Int32

    private let library: UnsafeMutableRawPointer
    private var exit: Exit?, release: Interface?, closeHandle: Close?, bulk: Bulk?
    private var context: OpaquePointer?
    private var handle: OpaquePointer?
    private var interface = -1
    private var input: UInt8 = 0, output: UInt8 = 0
    private var closed = false

    private func symbol<T>(_ name: String, as: T.Type) throws -> T {
        guard let pointer = dlsym(library, name) else { throw MTPFailure.unavailable }
        return unsafeBitCast(pointer, to: T.self)
    }

    init(library url: URL, serial target: String) throws {
        guard (8...128).contains(target.utf8.count),
              target.range(of: "^[A-Za-z0-9.:_-]+$", options: .regularExpression) != nil,
              MTPComponent.matches(url),
              let binary = dlopen(url.path, RTLD_NOW | RTLD_LOCAL) else { throw MTPFailure.unavailable }
        library = binary
        do {
            exit = try symbol("libusb_exit", as: Exit.self)
            release = try symbol("libusb_release_interface", as: Interface.self)
            closeHandle = try symbol("libusb_close", as: Close.self)
            bulk = try symbol("libusb_bulk_transfer", as: Bulk.self)
            let initialize = try symbol("libusb_init", as: Init.self)
            let getList = try symbol("libusb_get_device_list", as: GetList.self)
            let freeList = try symbol("libusb_free_device_list", as: FreeList.self)
            let getDescriptor = try symbol("libusb_get_device_descriptor", as: GetDescriptor.self)
            let getConfig = try symbol("libusb_get_active_config_descriptor", as: GetConfig.self)
            let freeConfig = try symbol("libusb_free_config_descriptor", as: FreeConfig.self)
            let open = try symbol("libusb_open", as: Open.self)
            let serial = try symbol("libusb_get_string_descriptor_ascii", as: Serial.self)
            let claim = try symbol("libusb_claim_interface", as: Interface.self)
            guard initialize(&context) == 0, context != nil else { throw MTPFailure.transport }
            var devices: UnsafeMutablePointer<OpaquePointer?>?
            let count = getList(context, &devices)
            guard count >= 0, count <= 4096, let devices else { throw MTPFailure.transport }
            defer { freeList(devices, 1) }
            var found: (OpaquePointer, Int32, UInt8, UInt8)?
            for index in 0..<count {
                guard let device = devices[index] else { continue }
                var descriptor = [UInt8](repeating: 0, count: 18)
                guard getDescriptor(device, &descriptor) == 0,
                      UInt16(descriptor[8]) | UInt16(descriptor[9]) << 8 == 0x12d1,
                      descriptor[16] != 0 else { continue }
                var config: UnsafeMutableRawPointer?
                guard getConfig(device, &config) == 0, let config else { continue }
                let endpoints = Self.mtpEndpoints(config)
                freeConfig(config)
                guard let endpoints else { continue }
                var temporary: OpaquePointer?
                guard open(device, &temporary) == 0, let temporary else { continue }
                var serialBytes = [UInt8](repeating: 0, count: 256)
                let length = serial(temporary, descriptor[16], &serialBytes, Int32(serialBytes.count))
                closeHandle?(temporary)
                guard length > 0, length <= 256,
                      String(bytes: serialBytes.prefix(Int(length)), encoding: .ascii) == target else { continue }
                guard found == nil else { throw MTPFailure.invalid }
                found = (device, endpoints.0, endpoints.1, endpoints.2)
            }
            guard let found else { throw MTPFailure.unavailable }
            guard open(found.0, &handle) == 0, handle != nil else { throw MTPFailure.transport }
            guard claim(handle, found.1) == 0 else { throw MTPFailure.busy }
            interface = Int(found.1)
            input = found.2
            output = found.3
        } catch {
            if let handle { closeHandle?(handle) }
            if let context { exit?(context) }
            dlclose(library)
            closed = true
            throw error
        }
    }

    private static func mtpEndpoints(_ config: UnsafeMutableRawPointer) -> (Int32, UInt8, UInt8)? {
        func byte(_ p: UnsafeRawPointer, _ offset: Int) -> UInt8 { p.load(fromByteOffset: offset, as: UInt8.self) }
        func pointer(_ p: UnsafeRawPointer, _ offset: Int) -> UnsafeRawPointer? {
            p.load(fromByteOffset: offset, as: UnsafeRawPointer?.self)
        }
        let interfaces = Int(byte(config, 4))
        guard (1...32).contains(interfaces), let base = pointer(config, 16) else { return nil }
        var hdc = false
        var mtp: (Int32, UInt8, UInt8)?
        for index in 0..<interfaces {
            let entry = base.advanced(by: index * 16)
            let alternatives = Int(entry.load(fromByteOffset: 8, as: Int32.self))
            guard (1...16).contains(alternatives), let settings = pointer(entry, 0) else { return nil }
            for alternative in 0..<alternatives {
                let setting = settings.advanced(by: alternative * 40)
                let kind = byte(setting, 5), subclass = byte(setting, 6), proto = byte(setting, 7)
                if kind == 255 && subclass == 80 && proto == 1 { hdc = true }
                guard kind == 6 && subclass == 1 && proto == 1 && alternative == 0 else { continue }
                let count = Int(byte(setting, 4))
                guard (1...32).contains(count), let endpoints = pointer(setting, 16) else { continue }
                var inbound: UInt8?, outbound: UInt8?
                for e in 0..<count {
                    let endpoint = endpoints.advanced(by: e * 32)
                    guard byte(endpoint, 3) & 3 == 2 else { continue }
                    let address = byte(endpoint, 2)
                    if address & 0x80 != 0 { inbound = address } else { outbound = address }
                }
                if let inbound, let outbound { mtp = (Int32(byte(setting, 2)), inbound, outbound) }
            }
        }
        return hdc ? mtp : nil
    }

    func send(_ bytes: Data, timeout: Int32) throws {
        guard !closed, let handle, bytes.count <= Int32.max, timeout > 0 else { throw MTPFailure.transport }
        var copy = [UInt8](bytes), completed: Int32 = 0
        guard let bulk else { throw MTPFailure.transport }
        let result = copy.withUnsafeMutableBufferPointer { bulk(handle, output, $0.baseAddress, Int32(bytes.count), &completed, UInt32(timeout)) }
        guard result == 0, completed == bytes.count else { throw MTPFailure.transport }
    }

    func receive(_ limit: Int, timeout: Int32) throws -> Data {
        guard !closed, let handle, (1...256 * 1024).contains(limit), timeout > 0 else { throw MTPFailure.transport }
        var bytes = [UInt8](repeating: 0, count: limit), completed: Int32 = 0
        guard let bulk else { throw MTPFailure.transport }
        let result = bytes.withUnsafeMutableBufferPointer { bulk(handle, input, $0.baseAddress, Int32(limit), &completed, UInt32(timeout)) }
        guard result == 0, completed >= 0, completed <= limit else { throw MTPFailure.transport }
        return Data(bytes.prefix(Int(completed)))
    }

    func close() {
        guard !closed else { return }
        closed = true
        if let handle {
            if interface >= 0 { _ = release?(handle, Int32(interface)) }
            closeHandle?(handle)
        }
        if let context { exit?(context) }
        dlclose(library)
        handle = nil
        context = nil
    }
    deinit { close() }
}

/// A single connection reused for short read-only requests, then released after four idle seconds.
final class BackendMTP: @unchecked Sendable {
    static let shared = BackendMTP()
    private let lock = NSLock()
    private var protocolDevice: MTPProtocol?
    private var serial: String?
    private var library: URL?
    private var nextAttempt: UInt64 = 0
    private var expiry: DispatchSourceTimer?
    private var generation: UInt64 = 0
    private let timerQueue = DispatchQueue(label: "screenmoor.mtp.expiry")
    private init() { }

    func detach() { lock.lock(); release(); serial = nil; library = nil; lock.unlock() }
    private func release() {
        generation &+= 1
        expiry?.cancel(); expiry = nil
        protocolDevice?.close(); protocolDevice = nil
        nextAttempt = 0
    }
    private func scheduleRelease() {
        expiry?.cancel()
        let token = generation
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + 4)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            if self.generation == token { self.release() }
            self.lock.unlock()
        }
        expiry = timer
        timer.resume()
    }

    private func attempt<T>(device: BackendDevice, serial target: String,
                            _ body: (MTPProtocol) throws -> T) throws -> T? {
        try device.check()
        lock.lock()
        defer { lock.unlock() }
        try device.check()
        let path = device.hdc.deletingLastPathComponent().appendingPathComponent("libusb_shared.dylib")
        if serial != target || library != path {
            release(); serial = target; library = path
        }
        if protocolDevice == nil && nextAttempt != 0 && DispatchTime.now().uptimeNanoseconds < nextAttempt { return nil }
        generation &+= 1
        expiry?.cancel(); expiry = nil
        do {
            if protocolDevice == nil { protocolDevice = try MTPProtocol(MTPUSB(library: path, serial: target)) }
            let value = try body(protocolDevice!)
            if protocolDevice != nil { scheduleRelease() }
            return value
        } catch let error as MTPFailure {
            release()
            nextAttempt = DispatchTime.now().uptimeNanoseconds + 3_000_000_000
            _ = error
            return nil
        } catch {
            if protocolDevice != nil { scheduleRelease() }
            throw error
        }
    }

    func list(device: BackendDevice, serial: String, relative: String) throws -> [BackendEntry]? {
        try attempt(device: device, serial: serial) { mtp in
            let result = try mtp.list(relative)
            try device.check()
            return result
        }
    }

    func read(device: BackendDevice, serial: String, relative: String, size: Int64,
              offset: Int64, count: Int) throws -> Data? {
        guard size >= 0, offset >= 0, count > 0, count <= MTPProtocol.block,
              Int64(count) <= size - min(offset, size), offset <= size else { return nil }
        return try attempt(device: device, serial: serial) { mtp in
            guard mtp.supports(offset: offset, count: count) else { throw MTPFailure.unavailable }
            let handle = try mtp.file(relative, size: size)
            try device.check()
            let data = try mtp.read(handle, offset: offset, count: count)
            try device.check()
            return data
        }
    }

    func download(device: BackendDevice, serial: String, relative: String, size: Int64, to url: URL) throws -> Bool {
        guard size > 0, url.isFileURL else { return false }
        let temp = url.deletingLastPathComponent().appendingPathComponent(".screenmoor-\(UUID().uuidString).part")
        defer { try? FileManager.default.removeItem(at: temp) }
        let result: Bool? = try attempt(device: device, serial: serial) { mtp in
            guard mtp.supports(offset: 0, count: Int(min(size, Int64(MTPProtocol.block)))),
                  mtp.supports(offset: size - 1, count: 1),
                  !FileManager.default.fileExists(atPath: url.path) else { throw MTPFailure.unavailable }
            let handle = try mtp.file(relative, size: size)
            let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw MTPFailure.unavailable }
            defer { Darwin.close(fd) }
            var offset: Int64 = 0
            while offset < size {
                try device.check()
                let count = Int(min(Int64(MTPProtocol.block), size - offset))
                let data = try mtp.read(handle, offset: offset, count: count)
                try data.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { throw MTPFailure.transport }
                    var written = 0
                    while written < data.count {
                        let n = Darwin.write(fd, base.advanced(by: written), data.count - written)
                        if n < 0 && errno == EINTR { continue }
                        guard n > 0 else { throw MTPFailure.transport }
                        written += n
                    }
                }
                offset += Int64(count)
                device.report(offset)
            }
            try device.check()
            guard Darwin.fsync(fd) == 0, !FileManager.default.fileExists(atPath: url.path),
                  Darwin.link(temp.path, url.path) == 0 else { throw MTPFailure.unavailable }
            device.completed(size)
            return true
        }
        return result ?? false
    }
}
