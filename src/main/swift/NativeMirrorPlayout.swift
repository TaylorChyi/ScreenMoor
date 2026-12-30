import CoreGraphics
import Foundation
import ImageIO

// A bounded queue per connection. Independent images and H.264 have different drop policies.
final class NativeMirrorPlayout: @unchecked Sendable {
    private enum Format { case h264, jpeg, png }
    private struct Packet {
        let data: Data
        let unit: NativeMirrorAccessUnit?
        let sps: Data?
        let pps: Data?
        let keyframe: Bool
        let format: Format
    }
    private struct Presentation {
        let image: CGImage
        let backend: String
        let decoded: Int
        let dropped: Int
    }
    private let lock = NSLock()
    private let worker = DispatchQueue(label: "screenmoor.native-mirror.decode", qos: .userInteractive)
    // A single writer publishes through this group. All subsequent access
    // is on the decode worker, including reset and final release.
    private let videoReady = DispatchGroup()
    private var preparedVideo: NativeMirrorDecoder?
    private let onFrame: @MainActor (CGImage, String, Int, Int) -> Void
    private let onKeyframe: () -> Void
    private var packets: [Packet] = []
    private var startupImage: Packet?
    private var decodedVideo = false
    private var decodingIDR = false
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
    private var lastRender: UInt64 = 0 // Worker queue only.
    private var decodedCount = 0
    private var droppedCount = 0
    private var latest: Presentation?
    private var presentationScheduled = false

    init(onFrame: @escaping @MainActor (CGImage, String, Int, Int) -> Void,
         onKeyframe: @escaping () -> Void,
         makeVideo: @escaping @Sendable () -> NativeMirrorDecoder = { NativeMirrorDecoder() }) {
        self.onFrame = onFrame
        self.onKeyframe = onKeyframe
        // Building the Metal context can take longer than the first JPEG.
        // Do not occupy the JPEG decoder's serial queue with that work.
        DispatchQueue.global(qos: .userInitiated).async(group: videoReady) { [weak self] in
            self?.preparedVideo = makeVideo()
        }
        // An IDR can arrive before Metal is ready. Wake the bounded video
        // queue once, without blocking independent JPEGs on this worker.
        videoReady.notify(queue: worker) { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                if !self.closed && !self.packets.isEmpty { self.scheduleLocked() }
            }
        }
    }

    // Decode startup JPEGs separately. The first live packet supersedes
    // pending previews, including a decode already in flight on this queue.
    func preview(_ data: Data, show: @escaping @MainActor @Sendable (CGImage) -> Void) {
        guard data.count <= 2 * 1024 * 1024, Self.imageFormat(data) == .jpeg else { return }
        worker.async { [weak self] in
            guard let self, self.awaitingStream, let image = Self.decodeImage(data) else { return }
            DispatchQueue.main.async { [weak self] in
                guard self?.awaitingStream == true else { return }
                show(image)
            }
        }
    }

    private var awaitingStream: Bool {
        lock.withLock { !closed && format == nil }
    }

    // A busy renderer is not evidence that the phone stopped sending.
    // A malformed packet, a parameter set alone or a delta frame cannot
    // justify extending the first-picture deadline.
    var hasVideoWork: Bool {
        lock.withLock {
            !closed && (decodedVideo || decodingIDR || packets.contains {
                $0.format == .h264 && $0.keyframe && $0.sps != nil && $0.pps != nil
            })
        }
    }

    // Keep one independently decodable image until an AVC picture really
    // decodes. A parameter set or a broken IDR must not freeze the live view.
    func pushStartupImage(_ data: Data) {
        guard data.count <= 2 * 1024 * 1024, Self.imageFormat(data) == .jpeg else { return }
        lock.withLock {
            guard !closed, !decodedVideo else { return }
            if startupImage != nil { droppedCount += 1 }
            startupImage = Packet(data: data, unit: nil, sps: nil, pps: nil, keyframe: true, format: .jpeg)
            scheduleLocked()
        }
    }

    func push(_ data: Data) {
        if let imageFormat = Self.imageFormat(data) {
            pushImage(data, format: imageFormat)
            return
        }
        guard data.count <= 8 * 1024 * 1024,
              let contents = try? NativeMirrorAccessUnit.parse(data) else {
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
        guard contents.hasPicture else { return }
        if awaitingIDR && !contents.keyframe {
            droppedCount += 1
            requestNeeded = true
            scheduleLocked()
            return
        }
        // A short USB burst should not break the prediction chain and stall
        // until the next IDR. Keep the same byte ceiling and skip stale renders.
        if packets.count >= 8 || queuedBytes > 8 * 1024 * 1024 - data.count {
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
        packets.append(Packet(data: data, unit: contents,
                              sps: contents.keyframe ? sps : nil,
                              pps: contents.keyframe ? pps : nil,
                              keyframe: contents.keyframe, format: .h264))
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
        packets.append(Packet(data: data, unit: nil, sps: nil, pps: nil,
                              keyframe: true, format: imageFormat))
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
        startupImage = nil
        packets.removeAll(keepingCapacity: false)
        queuedBytes = 0
        latest = nil
        requestNeeded = false
        lock.unlock()
        // A decode already in progress finishes on the worker, then releases its session.
        videoReady.notify(queue: worker) { [weak self] in self?.preparedVideo = nil }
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
            let packet: Packet
            let reset: Bool
            if let first = packets.first,
               first.format != .h264 || videoReady.wait(timeout: .now()) == .success {
                packet = packets.removeFirst()
                queuedBytes -= packet.data.count
                reset = resetNeeded
                resetNeeded = false
            } else if let image = startupImage {
                packet = image
                startupImage = nil
                reset = false
            } else {
                running = false
                lock.unlock()
                if needsRequest { requestKeyframe() }
                return
            }
            let packetGeneration = generation
            let newerPending = !packets.isEmpty
            decodingIDR = !decodedVideo && packet.format == .h264 && packet.keyframe &&
                packet.sps != nil && packet.pps != nil
            lock.unlock()
            if needsRequest { requestKeyframe() }
            if reset && videoReady.wait(timeout: .now()) == .success { preparedVideo?.reset() }
            do {
                let image: CGImage
                let backend: String
                if packet.format == .h264 {
                    guard let decoder = preparedVideo, let unit = packet.unit else { throw NativeMirrorError.invalidPacket }
                    // Always present the tail and maintain progress during a sustained backlog.
                    let render = !newerPending || reset || packet.keyframe ||
                        DispatchTime.now().uptimeNanoseconds - lastRender >= 33_000_000
                    guard let decoded = try decoder.decode(unit, cachedSPS: packet.sps,
                                                           cachedPPS: packet.pps, render: render) else {
                        lock.withLock {
                            decodingIDR = false
                            if !render { droppedCount += 1 }
                        }
                        continue
                    }
                    lastRender = DispatchTime.now().uptimeNanoseconds
                    image = decoded
                    backend = decoder.backend
                } else {
                    guard let decoded = Self.decodeImage(packet.data) else { throw ImageError.invalid }
                    image = decoded
                    backend = packet.format == .jpeg ? "ImageIO-JPEG" : "ImageIO-PNG"
                }
                lock.lock()
                decodingIDR = false
                if !closed && packetGeneration == generation {
                    if packet.format == .h264 {
                        decodedVideo = true
                        startupImage = nil
                    }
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
                decodingIDR = false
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

}
