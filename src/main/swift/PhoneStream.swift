import AVFoundation
import UniformTypeIdentifiers

typealias StreamRead = @Sendable (_ offset: Int64, _ count: Int) async throws -> Data

@MainActor
final class PhoneStream {
    let asset: AVURLAsset
    private let loader: RangeLoader
    private let buffer = PlaybackBuffer()

    static func supports(_ name: String) -> Bool {
        ["mp4", "mov", "m4v", "mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "flac"]
            .contains((name as NSString).pathExtension.lowercased())
    }

    init(name: String, size: Int64, pages: StreamPages = StreamPages(), read: @escaping StreamRead) throws {
        guard Self.supports(name), size > 0 else { throw CocoaError(.fileReadUnsupportedScheme) }
        let ext = (name as NSString).pathExtension.lowercased()
        loader = RangeLoader(size: size, type: UTType(filenameExtension: ext) ?? .data,
                             pages: pages, buffer: buffer, read: read)
        // AVFoundation gets a private URL, never a local network listener or phone path.
        let url = URL(string: "screenmoor-stream://\(UUID().uuidString)/media.\(ext)")!
        asset = AVURLAsset(url: url)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
    }

    func makePlayer() -> AVPlayer {
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 3
        let player = AVPlayer(playerItem: item)
        buffer.player = player
        return player
    }

    func stop() { loader.stop() }
    deinit { loader.stop() }
}

// A single AVFoundation request can span the entire movie. Pause that request
// when playback already has enough data. New seeks always get their first page.
@MainActor
private final class PlaybackBuffer {
    weak var player: AVPlayer?

    func shouldWait() -> Bool {
        guard let player, let item = player.currentItem, item.status == .readyToPlay,
              player.timeControlStatus != .waitingToPlayAtSpecifiedRate else { return false }
        let now = item.currentTime()
        return item.loadedTimeRanges.contains {
            let range = $0.timeRangeValue
            return range.containsTime(now) && (range.end - now).seconds >= 8
        }
    }
}

// AVFoundation invokes the delegate on queue. Keep request bookkeeping there,
// including cancellation during a seek. Only the transport runs asynchronously.
private final class RangeLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "ScreenMoor.RangeLoader")
    private let size: Int64
    private let type: UTType
    private let read: StreamRead
    private let pages: StreamPages
    private let buffer: PlaybackBuffer
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var stopped = false

    init(size: Int64, type: UTType, pages: StreamPages, buffer: PlaybackBuffer, read: @escaping StreamRead) {
        self.size = size
        self.type = type
        self.pages = pages
        self.buffer = buffer
        self.read = read
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard !stopped, requests.count < 16 else { return false }
        if let info = request.contentInformationRequest {
            info.contentType = type.identifier
            info.contentLength = size
            info.isByteRangeAccessSupported = true
        }
        guard let data = request.dataRequest else { request.finishLoading(); return true }
        let start = data.requestedOffset
        guard start >= 0, start <= size, data.requestedLength >= 0 else { return false }
        let end = data.requestsAllDataToEndOfResource ? size : start + min(size - start, Int64(data.requestedLength))
        let id = ObjectIdentifier(request)
        requests[id] = Task { [self] in
            defer { queue.async { self.requests[id] = nil } }
            do {
                var position = max(start, data.currentOffset)
                while position < end {
                    try Task.checkCancellation()
                    let offset = position / StreamPages.length * StreamPages.length
                    let bytes = try await pages.load(offset: offset, size: size, read: read)
                    try Task.checkCancellation()
                    guard !request.isCancelled else { return }
                    let lower = Int(position - offset)
                    let count = min(bytes.count - lower, Int(end - position))
                    data.respond(with: bytes.subdata(in: lower ..< lower + count))
                    position += Int64(count)
                    // AVFoundation probes often request everything to EOF and then
                    // cancel after parsing one atom. Let that cancellation arrive
                    // before starting another physical USB transfer.
                    if position < end {
                        try await Task.sleep(for: .milliseconds(12))
                        while await buffer.shouldWait() {
                            try await Task.sleep(for: .milliseconds(500))
                        }
                    }
                }
                if !request.isCancelled { request.finishLoading() }
            } catch {
                if !request.isCancelled { request.finishLoading(with: error) }
            }
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        requests.removeValue(forKey: ObjectIdentifier(request))?.cancel()
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            for task in requests.values { task.cancel() }
            requests.removeAll()
        }
    }
}

// Reuse only for the same connection, path and verified file version. Keep up
// to 16 MiB, plus at most two in-flight reads even during rapid scrubbing.
actor StreamPages {
    static let length: Int64 = 2 * 1024 * 1024
    private var pages: [(Int64, Data)] = []
    private var pending: [Int64: Task<Data, Error>] = [:]

    func load(offset: Int64, size: Int64, read: @escaping StreamRead) async throws -> Data {
        guard offset >= 0, offset < size, offset % Self.length == 0 else { throw CocoaError(.fileReadCorruptFile) }
        while true {
            try Task.checkCancellation()
            if let i = pages.firstIndex(where: { $0.0 == offset }) {
                let hit = pages.remove(at: i)
                pages.append(hit)
                return hit.1
            }
            if let task = pending[offset] { return try await task.value }
            guard pending.count >= 2, let active = pending.values.first else { break }
            _ = await active.result
        }
        let count = Int(min(Self.length, size - offset))
        let task = Task {
            defer { pending[offset] = nil }
            let bytes = try await read(offset, count)
            guard bytes.count == count else { throw CocoaError(.fileReadCorruptFile) }
            pages.append((offset, bytes))
            // Retain the header and trailing index for a fast reopen after seeking.
            if pages.count > 8, let oldest = pages.firstIndex(where: { $0.0 != 0 && $0.0 < size - Self.length }) {
                pages.remove(at: oldest)
            }
            return bytes
        }
        pending[offset] = task
        return try await task.value
    }
}
