import Foundation

/// Ownership of the job map and cached index belongs to the workspace queue.
/// Any blocking device work, including photo comparisons, runs elsewhere.
final class BackendJobs: @unchecked Sendable {
    private struct Job {
        let generation: UUID
        let device: BackendDevice
        let bytes: Int
        let cancellable: Bool
    }
    private struct GalleryReply: Encodable {
        let items: [BackendAsset]
        let recheck: Bool
    }
    private struct Index {
        let items: [BackendAsset]
        let time = DispatchTime.now()
    }

    private let state: DispatchQueue
    private let writer: BackendWriter
    private let hdc: URL
    private let receipts: URL
    private let group: DispatchGroup
    private var pending: [Int64: Job] = [:]
    private var pendingBytes = 0
    private var exclusive: Int64?
    private var index: Index?
    private var awaitingIndex = false
    private let metrics = BackendMetricsService()
    private let operations = workers("operations", 1)
    private let diagnostics = workers("metrics", 1)
    private let listings = workers("list", 2)
    private let previews = workers("preview", 3)
    private let documents = workers("read", 2)

    init(state: DispatchQueue, writer: BackendWriter, hdc: URL, receipts: URL, group: DispatchGroup) {
        self.state = state
        self.writer = writer
        self.hdc = hdc
        self.receipts = receipts
        self.group = group
    }

    private static func workers(_ name: String, _ limit: Int) -> OperationQueue {
        let queue = OperationQueue()
        queue.name = "screenmoor." + name
        queue.maxConcurrentOperationCount = limit
        queue.qualityOfService = .userInitiated
        return queue
    }

    private func queue(for op: String) -> OperationQueue {
        switch op {
        case "preview": previews
        case "file-version", "file-preview", "file-open", "file-range": documents
        case "metrics", "developer-metrics": diagnostics
        case "gallery", "files": listings
        default: operations
        }
    }

    var transferring: Bool { exclusive != nil }

    func invalidate() {
        for job in pending.values { job.device.cancel() }
        pending.removeAll()
        pendingBytes = 0
        exclusive = nil
        discard()
    }

    func cancel(_ id: Int64) {
        guard let job = pending[id], job.cancellable else { return }
        job.device.cancel()
    }

    func discard() {
        index = nil
        awaitingIndex = false
    }

    func expectIndex() { discard(); awaitingIndex = true }

    func offer(_ assets: [BackendAsset]) {
        guard awaitingIndex else { return }
        let scan = Index(items: assets)
        index = scan
        awaitingIndex = false
        state.asyncAfter(deadline: scan.time + 60) { [weak self, timestamp = scan.time] in
            if self?.index?.time == timestamp { self?.index = nil }
        }
    }

    private func takeIndex() -> Index? {
        defer { discard() }
        guard let index, .now() < index.time + 60 else { return nil }
        return index
    }

    func fail(_ id: Int64, _ message: String) {
        writer.event(["id": id, "error": message])
    }

    func submit(_ q: BackendRequest, bytes: Int, serial: String) {
        guard pending[q.id] == nil else { fail(q.id, "传输编号重复"); return }
        guard pending.count < 64, bytes <= 32 * 1024 * 1024 - pendingBytes else {
            fail(q.id, "请求过多，请稍后重试")
            return
        }
        if q.exclusive && transferring { fail(q.id, "请等待传输完成"); return }
        if q.exclusive { exclusive = q.id }
        if q.op == "upload-gallery" { discard() }
        let recent = q.op == "gallery" ? takeIndex() : nil
        // MTP reports progress while holding its connection lock. Never wait
        // for state here, as detachment on state must acquire the same lock.
        let generation = UUID()
        let progress: @Sendable (Int64) -> Void = { [weak self, id = q.id] bytes in
            guard let self else { return }
            self.state.async { [self] in
                guard let job = self.pending[id], job.generation == generation, !job.device.cancelled else { return }
                self.writer.event(["progressID": id, "byteCount": bytes], progress: true)
            }
        }
        let device = BackendDevice(hdc: hdc, progress: q.cancellable ? progress : nil)
        pending[q.id] = Job(generation: generation, device: device, bytes: bytes, cancellable: q.cancellable)
        pendingBytes += bytes
        group.enter()
        queue(for: q.op).addOperation { [self] in
            defer { group.leave() }
            let response: Result<Data, Error> = Result {
                if !q.cancellable { try device.check() }
                let value = try process(q, serial: serial, device: device, recent: recent)
                return try BackendChannel.reply(q.id, value)
            }
            state.sync {
                guard pending[q.id]?.device === device else { return }
                pending[q.id] = nil
                pendingBytes -= bytes
                if exclusive == q.id { exclusive = nil }
                switch response {
                case .success(let data): writer.deliver(data)
                case .failure(let error): fail(q.id, BackendError.reason(error))
                }
            }
        }
    }

    private func process(_ q: BackendRequest, serial: String, device: BackendDevice, recent: Index?) throws -> any Encodable {
        if q.op == "metrics" || q.op == "developer-metrics" {
            return try metrics.read(session: q.session, serial: serial, developer: q.op == "developer-metrics") {
                try device.shell(serial: $0, command: $1, timeout: $2)
            }
        }
        let gallery = BackendGallery(device: device, serial: serial)
        if q.op == "gallery" {
            let items = try recent?.items ?? gallery.displayList()
            try device.check()
            return GalleryReply(items: BackendPhotos.media(items, serial: serial, receipts: receipts),
                                recheck: recent.map { .now() >= $0.time + 8 } ?? false)
        }
        return try BackendTransfers.perform(q, files: BackendFiles(device: device, serial: serial), gallery: gallery)
    }
}

extension BackendWriter {
    func event(_ message: [String: Any], progress: Bool = false) {
        guard let payload = try? BackendChannel.packet(message) else { return }
        deliver(payload, progress: progress)
    }

    func deliver(_ line: Data, progress: Bool = false) {
        send(Data([83, 77, 32]) + line, progress: progress)
    }
}
