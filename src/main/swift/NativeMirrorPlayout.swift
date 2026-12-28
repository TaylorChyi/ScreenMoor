import CoreGraphics
import Foundation
import ImageIO

// A bounded queue per connection. Independent images and H.264 have different drop policies.
final class NativeMirrorPlayout: @unchecked Sendable {
    private enum Format { case h264, jpeg, png }
    private struct Packet { let data: Data; let configuration: Data; let keyframe: Bool; let format: Format }
    private struct Presentation {
        let image: CGImage
        let backend: String
        let decoded: Int
        let dropped: Int
    }
    private let lock = NSLock()
    private let worker = DispatchQueue(label: "screenmoor.native-mirror.decode", qos: .userInteractive)
    private let decoder = NativeMirrorDecoder()
    private let onFrame: @MainActor (CGImage, String, Int, Int) -> Void
    private let onKeyframe: () -> Void
    private var packets: [Packet] = []
    private var queuedBytes = 0
    private var sps: Data?
    private var pps: Data?
    private var format: Format?
    private var running = false
    private var closed = false
    private var resetNeeded = false
    private var generation: UInt64 = 0
    private var awaitingIDR = true
    private var requestNeeded = false
    private var lastRequest: UInt64 = 0 // Worker queue only.
    private var decodedCount = 0
    private var droppedCount = 0
    private var latest: Presentation?
    private var presentationScheduled = false

    init(onFrame: @escaping @MainActor (CGImage, String, Int, Int) -> Void,
         onKeyframe: @escaping () -> Void) {
        self.onFrame = onFrame
        self.onKeyframe = onKeyframe
    }

    func push(_ data: Data) {
        if let imageFormat = Self.imageFormat(data) {
            pushImage(data, format: imageFormat)
            return
        }
        guard data.count <= 8 * 1024 * 1024, let contents = Self.inspect(data) else {
            lock.lock()
            if !closed {
                droppedCount += 1 + packets.count
                packets.removeAll(keepingCapacity: true)
                queuedBytes = 0
                resetNeeded = true
                generation &+= 1
                awaitingIDR = true
                requestNeeded = true
                scheduleLocked()
            }
            lock.unlock()
            return
        }
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        if format != .h264 {
            discardQueuedLocked()
            format = .h264
            awaitingIDR = true
            resetNeeded = true
        }
        if let next = contents.sps, next != sps {
            sps = next
            pps = nil
            awaitingIDR = true
            generation &+= 1
        }
        if let next = contents.pps, next != pps {
            pps = next
            awaitingIDR = true
            generation &+= 1
        }
        guard contents.picture else { return }
        let configuration = Self.annexB(sps) + Self.annexB(pps)
        if awaitingIDR && !contents.keyframe {
            droppedCount += 1
            requestNeeded = true
            scheduleLocked()
            return
        }
        if packets.count >= 3 || queuedBytes > 8 * 1024 * 1024 - data.count {
            droppedCount += packets.count
            packets.removeAll(keepingCapacity: true)
            queuedBytes = 0
            if latest != nil { droppedCount += 1; latest = nil }
            resetNeeded = true
            awaitingIDR = true
            generation &+= 1
        }
        if awaitingIDR && !contents.keyframe {
            droppedCount += 1
            requestNeeded = true
            scheduleLocked()
            return
        }
        if contents.keyframe { awaitingIDR = false }
        packets.append(Packet(data: data, configuration: configuration, keyframe: contents.keyframe, format: .h264))
        queuedBytes += data.count
        scheduleLocked()
    }

    private func pushImage(_ data: Data, format imageFormat: Format) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        guard data.count <= 8 * 1024 * 1024 else {
            droppedCount += 1
            return
        }
        if format != imageFormat {
            discardQueuedLocked()
            format = imageFormat
            resetNeeded = true
        }
        // Keep the newest waiting image. An in-flight decode must still finish
        // when the device produces frames faster than ImageIO can decode them.
        droppedCount += packets.count
        packets.removeAll(keepingCapacity: true)
        packets.append(Packet(data: data, configuration: Data(), keyframe: true, format: imageFormat))
        queuedBytes = data.count
        requestNeeded = false
        scheduleLocked()
    }

    private func discardQueuedLocked() {
        droppedCount += packets.count
        packets.removeAll(keepingCapacity: true)
        queuedBytes = 0
        if latest != nil { droppedCount += 1; latest = nil }
        generation &+= 1
    }

    func close() {
        lock.lock()
        closed = true
        packets.removeAll(keepingCapacity: false)
        queuedBytes = 0
        latest = nil
        requestNeeded = false
        lock.unlock()
        // A decode already in progress finishes on the worker, then releases its session.
        worker.async { [weak self] in self?.decoder.reset() }
    }

    private func scheduleLocked() {
        if !running {
            running = true
            worker.async { [weak self] in self?.drain() }
        }
    }

    private func drain() {
        while true {
            lock.lock()
            if closed { running = false; lock.unlock(); return }
            let needsRequest = requestNeeded
            requestNeeded = false
            if packets.isEmpty {
                running = false
                lock.unlock()
                if needsRequest { requestKeyframe() }
                return
            }
            let packet = packets.removeFirst()
            queuedBytes -= packet.data.count
            let reset = resetNeeded
            resetNeeded = false
            let packetGeneration = generation
            lock.unlock()
            if needsRequest { requestKeyframe() }
            if reset { decoder.reset() }
            do {
                let image: CGImage
                let backend: String
                if packet.format == .h264 {
                    if !packet.configuration.isEmpty { _ = try decoder.decode(packet.configuration) }
                    guard let decoded = try decoder.decode(packet.data) else { continue }
                    image = decoded
                    backend = decoder.backend
                } else {
                    guard let decoded = Self.decodeImage(packet.data) else { throw ImageError.invalid }
                    image = decoded
                    backend = packet.format == .jpeg ? "ImageIO-JPEG" : "ImageIO-PNG"
                }
                lock.lock()
                if !closed && packetGeneration == generation {
                    decodedCount += 1
                    if latest != nil { droppedCount += 1 }
                    latest = Presentation(image: image, backend: backend,
                                          decoded: decodedCount, dropped: droppedCount)
                    if !presentationScheduled {
                        presentationScheduled = true
                        DispatchQueue.main.async { [weak self] in self?.presentLatest() }
                    }
                } else if !closed {
                    droppedCount += 1
                }
                lock.unlock()
            } catch {
                lock.lock()
                if !closed && packetGeneration == generation {
                    droppedCount += 1
                    if packet.format == .h264 {
                        let recovery = packets.last(where: { $0.keyframe })
                        droppedCount += packets.count - (recovery == nil ? 0 : 1)
                        packets = recovery.map { [$0] } ?? []
                        queuedBytes = recovery?.data.count ?? 0
                        resetNeeded = true
                        awaitingIDR = recovery == nil
                        requestNeeded = recovery == nil
                    }
                }
                lock.unlock()
            }
        }
    }

    private enum ImageError: Error { case invalid }

    private static func imageFormat(_ data: Data) -> Format? {
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return .jpeg }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
        return nil
    }

    private static func decodeImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 8192, height <= 8192,
              Int64(width) * Int64(height) <= 16_777_216 else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    @MainActor private func presentLatest() {
        lock.lock()
        let frame = closed ? nil : latest
        latest = nil
        presentationScheduled = false
        lock.unlock()
        if let frame { onFrame(frame.image, frame.backend, frame.decoded, frame.dropped) }
    }

    private func requestKeyframe() {
        lock.lock()
        let shouldRequest = !closed && format == .h264 && awaitingIDR
        lock.unlock()
        guard shouldRequest else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        guard lastRequest == 0 || now - lastRequest >= 500_000_000 else { return }
        lastRequest = now
        onKeyframe()
    }

    private static func annexB(_ nal: Data?) -> Data {
        guard let nal else { return Data() }
        return Data([0, 0, 0, 1]) + nal
    }

    private struct Contents {
        let sps: Data?
        let pps: Data?
        let picture: Bool
        let keyframe: Bool
    }

    private static func inspect(_ data: Data) -> Contents? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 else { return nil }
        func marker(_ i: Int) -> Int {
            guard i + 2 < bytes.count, bytes[i] == 0, bytes[i + 1] == 0 else { return 0 }
            if bytes[i + 2] == 1 { return 3 }
            if i + 3 < bytes.count, bytes[i + 2] == 0, bytes[i + 3] == 1 { return 4 }
            return 0
        }
        var index = 0
        while index < bytes.count && bytes[index] == 0 { index += 1 }
        guard index >= 2, index < bytes.count else { return nil }
        index -= 2
        if index > 0 && bytes[index - 1] == 0 { index -= 1 }
        var sps: Data?
        var pps: Data?
        var picture = false
        var keyframe = false
        var count = 0
        while index < bytes.count {
            let prefix = marker(index)
            guard prefix > 0, count < 256 else { return nil }
            count += 1
            let start = index + prefix
            var end = start
            while end < bytes.count && marker(end) == 0 { end += 1 }
            while end > start && bytes[end - 1] == 0 { end -= 1 }
            guard end > start, bytes[start] & 0x80 == 0 else { return nil }
            let type = bytes[start] & 31
            guard (1...23).contains(type) else { return nil }
            if type == 7 || type == 8 {
                guard end - start <= 65535 else { return nil }
                if type == 7 { sps = Data(bytes[start..<end]) }
                else { pps = Data(bytes[start..<end]) }
            }
            if (1...5).contains(type) { picture = true }
            if type == 5 { keyframe = true }
            index = end
            while index < bytes.count && bytes[index] == 0 { index += 1 }
            if index == bytes.count { break }
            index -= min(index, 2)
            if index > 0 && bytes[index - 1] == 0 { index -= 1 }
        }
        return Contents(sps: sps, pps: pps, picture: picture, keyframe: keyframe)
    }
}
