import CoreImage
import Metal
import VideoToolbox
import Darwin

enum NativeMirrorError: Error {
    case invalidPacket
    case needsKeyframe
    case invalidConfiguration
    case decoderUnavailable(OSStatus)
    case decodeFailed(OSStatus)
}

// One bounded parse per packet. NAL ranges refer to the retained Data storage.
struct NativeMirrorAccessUnit {
    struct NAL { let start: Int; let length: Int; let type: UInt8 }
    let data: Data
    let nals: [NAL]
    let sps: Data?
    let pps: Data?
    let hasPicture: Bool
    let keyframe: Bool
    let sampleBytes: Int

    static func parse(_ data: Data) throws -> Self {
        guard !data.isEmpty, data.count <= 32 * 1024 * 1024 else { throw NativeMirrorError.invalidPacket }
        return try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            func prefix(_ index: Int) -> Int {
                guard index + 2 < bytes.count, bytes[index] == 0, bytes[index + 1] == 0 else { return 0 }
                if bytes[index + 2] == 1 { return 3 }
                if index + 3 < bytes.count, bytes[index + 2] == 0, bytes[index + 3] == 1 { return 4 }
                return 0
            }
            var cursor = 0
            while cursor < bytes.count && bytes[cursor] == 0 { cursor += 1 }
            guard cursor < bytes.count, cursor >= 2 else { throw NativeMirrorError.invalidPacket }
            var index = cursor - 2
            if index > 0 && bytes[index - 1] == 0 { index -= 1 }
            var nals: [NAL] = []
            var sps: Data?
            var pps: Data?
            var picture = false
            var idr = false
            var sampleBytes = 0
            while index < bytes.count {
                let marker = prefix(index)
                guard marker != 0, nals.count < 256 else { throw NativeMirrorError.invalidPacket }
                let start = index + marker
                var end = start
                while end < bytes.count && prefix(end) == 0 { end += 1 }
                while end > start && bytes[end - 1] == 0 { end -= 1 }
                guard end > start, bytes[start] & 0x80 == 0 else { throw NativeMirrorError.invalidPacket }
                let type = bytes[start] & 0x1f
                guard (1...23).contains(type) else { throw NativeMirrorError.invalidPacket }
                let length = end - start
                if type == 7 || type == 8 {
                    guard length <= 65535 else { throw NativeMirrorError.invalidPacket }
                    let parameter = Data(bytes[start..<end])
                    if type == 7 { sps = parameter } else { pps = parameter }
                } else {
                    guard length <= 32 * 1024 * 1024 - 4 - sampleBytes else { throw NativeMirrorError.invalidPacket }
                    sampleBytes += length + 4
                    if (1...5).contains(type) { picture = true }
                    if type == 5 { idr = true }
                }
                nals.append(NAL(start: start, length: length, type: type))
                index = end
                while index < bytes.count && bytes[index] == 0 { index += 1 }
                if index == bytes.count { break }
                index -= min(index, 2)
                if index > 0 && bytes[index - 1] == 0 { index -= 1 }
            }
            return Self(data: data, nals: nals, sps: sps, pps: pps,
                        hasPicture: picture, keyframe: idr, sampleBytes: sampleBytes)
        }
    }

    func writeAVCC(to destination: UnsafeMutableRawBufferPointer) {
        precondition(destination.count >= sampleBytes)
        data.withUnsafeBytes { source in
            guard let input = source.baseAddress, let output = destination.baseAddress else { return }
            var position = 0
            for nal in nals where nal.type != 7 && nal.type != 8 {
                let length = UInt32(nal.length)
                output.storeBytes(of: UInt8(truncatingIfNeeded: length >> 24), toByteOffset: position, as: UInt8.self)
                output.storeBytes(of: UInt8(truncatingIfNeeded: length >> 16), toByteOffset: position + 1, as: UInt8.self)
                output.storeBytes(of: UInt8(truncatingIfNeeded: length >> 8), toByteOffset: position + 2, as: UInt8.self)
                output.storeBytes(of: UInt8(truncatingIfNeeded: length), toByteOffset: position + 3, as: UInt8.self)
                memcpy(output.advanced(by: position + 4), input.advanced(by: nal.start), nal.length)
                position += nal.length + 4
            }
        }
    }
}

// One instance is owned by one serial decode worker. No decoded phone pixels are persisted.
final class NativeMirrorDecoder {
    private final class PictureBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: CVPixelBuffer?
        func set(_ image: CVPixelBuffer) { lock.lock(); value = image; lock.unlock() }
        func take() -> CVPixelBuffer? {
            lock.lock(); defer { lock.unlock() }
            return value
        }
    }
    private var sps: Data?
    private var pps: Data?
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private var waitingForIDR = true
    private let context: CIContext
    private(set) var backend = "pending"

    init() {
        if let device = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false,
                                                             .workingColorSpace: NSNull()])
        } else {
            context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
        }
    }

    deinit { invalidate() }

    func reset() {
        invalidate()
        waitingForIDR = true
        backend = "pending"
    }

    private func invalidate() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
    }

    func decode(_ data: Data) throws -> CGImage? {
        try decode(NativeMirrorAccessUnit.parse(data))
    }

    func decode(_ unit: NativeMirrorAccessUnit, cachedSPS: Data? = nil, cachedPPS: Data? = nil,
                render: Bool = true) throws -> CGImage? {
        let nextSPS = unit.sps ?? cachedSPS
        let nextPPS = unit.pps ?? cachedPPS
        if let nextSPS, nextSPS != sps {
            sps = nextSPS
            // An old PPS must not be combined with a new sequence configuration.
            pps = nil
            invalidate()
            waitingForIDR = true
        }
        if let nextPPS, nextPPS != pps {
            pps = nextPPS
            invalidate()
            waitingForIDR = true
        }
        guard unit.hasPicture else { return nil }
        guard !waitingForIDR || unit.keyframe else { throw NativeMirrorError.needsKeyframe }
        guard let sps, let pps else { throw NativeMirrorError.invalidConfiguration }
        if session == nil { try makeSession(sps: sps, pps: pps) }
        guard let session, let format else { throw NativeMirrorError.invalidConfiguration }

        let sampleSize = unit.sampleBytes
        var sample = Data(count: sampleSize)
        sample.withUnsafeMutableBytes { unit.writeAVCC(to: $0) }
        let pictureBox = PictureBox()
        let status: OSStatus = sample.withUnsafeMutableBytes { raw in
            var block: CMBlockBuffer?
            var buffer: CMSampleBuffer?
            var size = sampleSize
            guard let base = raw.baseAddress,
                  CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: base,
                    blockLength: sampleSize, blockAllocator: kCFAllocatorNull, customBlockSource: nil,
                    offsetToData: 0, dataLength: sampleSize, flags: 0, blockBufferOut: &block) == noErr,
                  let block,
                  CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format,
                    sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                    sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &buffer) == noErr,
                  let buffer else { return -1 }
            return VTDecompressionSessionDecodeFrame(session, sampleBuffer: buffer,
                    flags: [], infoFlagsOut: nil) { result, _, image, _, _ in
                if result == noErr, let image { pictureBox.set(image) }
            }
        }
        guard status == noErr else {
            invalidate()
            waitingForIDR = true
            throw NativeMirrorError.decodeFailed(status)
        }
        waitingForIDR = false
        // Reference pictures still reach VideoToolbox while catching up. Avoid a
        // full-size colour pass and CGImage allocation for superseded frames.
        guard render, let picture = pictureBox.take() else { return nil }
        let source = CIImage(cvPixelBuffer: picture)
        let output = source.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.86])
        return context.createCGImage(output, from: source.extent)
    }

    private func makeSession(sps: Data, pps: Data) throws {
        var description: CMVideoFormatDescription?
        let formatStatus = sps.withUnsafeBytes { s in
            pps.withUnsafeBytes { p in
                CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil,
                    parameterSetCount: 2,
                    parameterSetPointers: [s.bindMemory(to: UInt8.self).baseAddress!,
                                           p.bindMemory(to: UInt8.self).baseAddress!],
                    parameterSetSizes: [s.count, p.count], nalUnitHeaderLength: 4,
                    formatDescriptionOut: &description)
            }
        }
        guard formatStatus == noErr, let description else { throw NativeMirrorError.invalidConfiguration }
        let dimensions = CMVideoFormatDescriptionGetDimensions(description)
        guard (1...8192).contains(dimensions.width), (1...8192).contains(dimensions.height),
              Int(dimensions.width) * Int(dimensions.height) <= 16_777_216 else {
            throw NativeMirrorError.invalidConfiguration
        }
        let attributes: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true,
                                           kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]]
        let hardware: [CFString: Any] = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true]
        var decoder: VTDecompressionSession?
        let hardwareStatus = VTDecompressionSessionCreate(allocator: nil, formatDescription: description,
            decoderSpecification: hardware as CFDictionary, imageBufferAttributes: attributes as CFDictionary,
            outputCallback: nil, decompressionSessionOut: &decoder)
        if hardwareStatus == noErr, decoder != nil {
            backend = "videotoolbox-hardware"
        } else {
            decoder = nil
            let software: [CFString: Any] = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: false]
            let softwareAttributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]]
            let softwareStatus = VTDecompressionSessionCreate(allocator: nil, formatDescription: description,
                decoderSpecification: software as CFDictionary,
                imageBufferAttributes: softwareAttributes as CFDictionary,
                outputCallback: nil, decompressionSessionOut: &decoder)
            guard softwareStatus == noErr, decoder != nil else {
                throw NativeMirrorError.decoderUnavailable(softwareStatus)
            }
            backend = "videotoolbox-software"
        }
        guard let decoder else { throw NativeMirrorError.decoderUnavailable(hardwareStatus) }
        VTSessionSetProperty(decoder, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        format = description
        session = decoder
    }

}
