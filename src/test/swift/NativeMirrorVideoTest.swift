import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

#if !SESSION_TEST
@main
#endif
struct NativeMirrorVideoTest {
    // Original synthetic libx264 baseline pictures: 160×96 and 96×160, red over blue.
    // These bytes encode no phone capture, user file, or upstream test asset.
    static let landscape = nal("6742c00bda0a36c044000003000400000300f23c50aa80")
    static let portrait = nal("6742c00bda1856c044000003000400000300f23c50aa80")
    static let pps = nal("68ce0fc8")
    static let wide = nal("6588843a118a000218f1c00040f63800087949c9c9c9c9c9c9c9c9d75d75d75d75d75d75d75d75d75d75cd8a00021471c000453a3800088fdadadadadadadadadad75d75d75d75d75d75d75d75d75d75e0")
    static let tall = nal("6588843a118a000218f1c00040f63800087949c9c9c9c9d75d75d75d75d75d75d75d75d75d75d75d75cd8a00021471c000453a3800088fdadadadadad75d75d75d75d75d75d75d75d75d75d75d75e0")
    static let delta = nal("419a202e81ec")

    static func nal(_ hex: String) -> Data { Data([0, 0, 0, 1]) + Data(hex: hex) }

    @MainActor static func main() throws {
        if ProcessInfo.processInfo.environment["FRAME_BENCH"] == "1" {
            benchmarkPush()
            return
        }
        let decoder = NativeMirrorDecoder()
        func expectKeyframe(_ data: Data) {
            do { _ = try decoder.decode(data); fatalError("expected IDR gate") }
            catch NativeMirrorError.needsKeyframe { }
            catch { fatalError("wrong error: \(error)") }
        }
        expectKeyframe(delta)
        let firstConfig = try decoder.decode(landscape)
        let secondConfig = try decoder.decode(pps)
        precondition(firstConfig == nil && secondConfig == nil)
        let image = try decoder.decode(wide)
        precondition(image?.width == 160 && image?.height == 96)
        let next = try decoder.decode(delta)
        precondition(next?.width == 160 && next?.height == 96)
        decoder.reset()
        expectKeyframe(delta)
        let skipped = try decoder.decode(NativeMirrorAccessUnit.parse(wide), render: false)
        precondition(skipped == nil)
        let afterSkip = try decoder.decode(delta)
        precondition(afterSkip?.width == 160 && afterSkip?.height == 96)
        decoder.reset()
        let recovered = try decoder.decode(wide)
        precondition(recovered?.width == 160)
        let newConfig = try decoder.decode(portrait + pps)
        precondition(newConfig == nil)
        let rotated = try decoder.decode(tall)
        precondition(rotated?.width == 96 && rotated?.height == 160)
        for invalid in [Data(), Data([1, 2, 3]), Data([0, 0, 1]), Data([0, 0, 1, 0x80])] {
            do { _ = try decoder.decode(invalid); fatalError("accepted malformed Annex B") }
            catch NativeMirrorError.invalidPacket { }
            catch { fatalError("wrong error: \(error)") }
        }
        try testAccessUnit()
        testPlayout()
        testImagePlayout()
        print("NativeMirrorVideoTest PASS: VT decode, reset, rotation, bounded H.264/JPEG/PNG playout")
    }

    static func testAccessUnit() throws {
        let mixed = Data([0, 0, 1, 0x09, 0x10]) + landscape + pps
            + Data([0, 0, 1, 0x06, 0x05, 0x01]) + wide + Data([0, 0, 0])
        let unit = try NativeMirrorAccessUnit.parse(mixed)
        precondition(unit.hasPicture && unit.keyframe)
        precondition(unit.sps != nil && unit.pps != nil)
        var sample = Data(count: unit.sampleBytes)
        sample.withUnsafeMutableBytes { unit.writeAVCC(to: $0) }
        precondition(sample.starts(with: [0, 0, 0, 2, 0x09, 0x10]))
        precondition(sample.contains(0x65))
        let deltaUnit = try NativeMirrorAccessUnit.parse(delta)
        precondition(deltaUnit.sps == nil && deltaUnit.hasPicture && !deltaUnit.keyframe)
    }

    @MainActor static func benchmarkPush() {
        let packet = Data([0, 0, 0, 1, 0x41]) + Data(repeating: 0x55, count: 512 * 1024)
        let pump = NativeMirrorPlayout(onFrame: { _, _, _, _ in }, onKeyframe: {})
        let start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<300 { pump.push(packet) }
        let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
        pump.close()
        print(String(format: "push 300 × 512 KiB: %.1f ms", elapsed))
    }

    @MainActor static func testImagePlayout() {
        let requests = Counter()
        var frames: [(Int, Int, String, Int)] = []
        let pump = NativeMirrorPlayout(onFrame: { image, backend, _, dropped in
            frames.append((image.width, image.height, backend, dropped))
        }, onKeyframe: { requests.increment() })
        let jpeg = image(width: 32, height: 24, type: .jpeg)
        let png = image(width: 24, height: 32, type: .png)
        let starting = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        var during: [String] = []
        let duringSetup = NativeMirrorPlayout(onFrame: { _, backend, _, _ in
            during.append(backend)
        }, onKeyframe: { preconditionFailure() }, makeVideo: {
            starting.signal()
            precondition(resume.wait(timeout: .now() + 8) == .success)
            return NativeMirrorDecoder()
        })
        precondition(starting.wait(timeout: .now() + 3) == .success)
        duringSetup.push(landscape + pps)
        precondition(!duringSetup.hasVideoWork)
        duringSetup.push(wide)
        precondition(duringSetup.hasVideoWork)
        for n in 1...2 {
            duringSetup.pushStartupImage(jpeg)
            awaitUntil { during.count == n }
        }
        precondition(during == ["ImageIO-JPEG", "ImageIO-JPEG"])
        resume.signal()
        awaitUntil { during.count == 3 }
        precondition(during.last?.hasPrefix("videotoolbox") == true)
        duringSetup.close()
        precondition(!duringSetup.hasVideoWork)
        var previews = 0
        pump.preview(png) { _ in preconditionFailure("invalid preview") }
        pump.preview(jpeg) { image in
            precondition(image.width == 32 && image.height == 24 && frames.isEmpty)
            previews += 1
        }
        awaitUntil { previews == 1 }
        pump.push(jpeg)
        pump.preview(jpeg) { _ in preconditionFailure("late preview") }
        awaitUntil { frames.contains { $0.0 == 32 && $0.1 == 24 && $0.2 == "ImageIO-JPEG" } }
        for _ in 0..<500 { pump.push(jpeg) }
        pump.push(png)
        awaitUntil { frames.contains { $0.0 == 24 && $0.1 == 32 && $0.2 == "ImageIO-PNG" } }
        precondition(frames.last!.3 > 0)
        precondition(requests.value == 0, "independent images must not request IDR")
        let before = frames.count
        pump.close()
        pump.preview(jpeg) { _ in preconditionFailure("closed preview") }
        pump.push(jpeg)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        precondition(frames.count == before)
        let fresh = NativeMirrorPlayout(onFrame: { image, backend, _, _ in
            frames.append((image.width, image.height, backend, 0))
        }, onKeyframe: { requests.increment() })
        fresh.push(jpeg)
        awaitUntil { frames.count > before }
        fresh.close()
        precondition(requests.value == 0)
    }

    static func image(width: Int, height: Int, type: UTType) -> Data {
        let colour = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: nil, width: width, height: height,
                                bitsPerComponent: 8, bytesPerRow: 0, space: colour,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        return output as Data
    }

    @MainActor static func testPlayout() {
        var frames: [(Int, Int, Int, Int)] = []
        let requests = Counter()
        weak var released: NativeMirrorPlayout?
        do {
        let pump = NativeMirrorPlayout(onFrame: { image, _, decoded, dropped in
            precondition(Thread.isMainThread)
            frames.append((image.width, image.height, decoded, dropped))
        }, onKeyframe: {
            requests.increment()
        })
        pump.push(delta)
        awaitUntil { requests.value > 0 }
        let startup = image(width: 32, height: 24, type: .jpeg)
        pump.push(landscape)
        pump.push(pps)
        // An incomplete encoder handshake leaves the early live feed usable.
        for _ in 0..<50 { pump.pushStartupImage(startup) }
        awaitUntil { frames.last?.0 == 32 }
        pump.push(wide)
        awaitUntil { frames.contains { $0.0 == 160 && $0.1 == 96 } }
        pump.pushStartupImage(startup)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        precondition(frames.last?.0 == 160, "a late startup image cannot replace AVC")
        pump.push(portrait)
        pump.push(pps)
        for _ in 0..<500 { pump.push(delta) }
        pump.push(tall)
        awaitUntil { frames.contains { $0.0 == 96 && $0.1 == 160 } }
        precondition(frames.last!.3 > 0)
        precondition(requests.value > 0)
        pump.close()
        let before = frames.count
        pump.push(wide)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        precondition(frames.count == before)
        released = pump
        }
        awaitUntil { released == nil }
    }

    @MainActor static func awaitUntil(_ condition: () -> Bool) {
        let limit = Date().addingTimeInterval(5)
        while !condition() && Date() < limit {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        precondition(condition(), "timed out waiting for VT output")
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

private extension Data {
    init(hex: String) {
        precondition(hex.count.isMultiple(of: 2))
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        self = Data(bytes)
    }
}
