import AVFoundation
import Foundation

enum PhoneStreamTest {
    private actor Counter {
        var offsets: [Int64] = []
        var active = 0
        var peak = 0
        func read(_ offset: Int64, _ count: Int) async throws -> Data {
            active += 1
            peak = max(peak, active)
            defer { active -= 1 }
            offsets.append(offset)
            try await Task.sleep(for: .milliseconds(3))
            return Data(repeating: 1, count: count)
        }
    }

    @MainActor static func run() async throws {
        precondition(PhoneStream.supports("movie.MP4") && !PhoneStream.supports("archive.zip"))
        let pages = StreamPages(), counter = Counter()
        let last = Int64(5) * 1024 * 1024 * 1024, size = last + 13
        let read: StreamRead = { try await counter.read($0, $1) }
        async let first = pages.load(offset: 0, size: size, read: read)
        async let second = pages.load(offset: 0, size: size, read: read)
        let (one, two) = try await (first, second)
        precondition(one == two && one.count == StreamPages.length)
        let tail = try await pages.load(offset: last, size: size, read: read)
        precondition(tail.count == 13)
        let initial = await counter.offsets
        precondition(initial == [0, last])
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 1...12 {
                group.addTask {
                    _ = try await pages.load(offset: Int64(i) * StreamPages.length, size: size, read: read)
                }
            }
            try await group.waitForAll()
        }
        let peak = await counter.peak
        precondition(peak <= 2)
        _ = try await pages.load(offset: 0, size: size, read: read)
        _ = try await pages.load(offset: last, size: size, read: read)
        let warmed = await counter.offsets
        precondition(warmed.count == 14)
        for i in 1...12 {
            _ = try await pages.load(offset: Int64(i) * StreamPages.length, size: size, read: read)
        }
        let rereads = await counter.offsets
        precondition(rereads.count >= 20)
        do {
            _ = try await pages.load(offset: last - StreamPages.length, size: size) { _, _ in Data() }
            preconditionFailure("accepted a short read")
        } catch is CocoaError {}
        print("Phone streaming 64-bit offsets, coalescing, eviction and concurrent read limit PASS")

        // The optional video fixture is also used by DesktopTest for the gallery poster.
        guard let path = ProcessInfo.processInfo.environment["SCREENMOOR_TEST_VIDEO"] else { return }
        let url = URL(fileURLWithPath: path)
        let bytes = try Data(contentsOf: url, options: .alwaysMapped)
        let stream = try PhoneStream(name: url.lastPathComponent, size: Int64(bytes.count)) { offset, count in
            bytes.subdata(in: Int(offset)..<(Int(offset) + count))
        }
        defer { stream.stop() }
        let duration = try await stream.asset.load(.duration)
        let time = CMTimeMultiplyByFloat64(duration, multiplier: 0.9)
        let generator = AVAssetImageGenerator(asset: stream.asset)
        let frame = try await generator.image(at: time)
        precondition(frame.image.width > 0 && frame.image.height > 0)
        print("Phone streaming AVFoundation frame near EOF PASS")
    }
}
