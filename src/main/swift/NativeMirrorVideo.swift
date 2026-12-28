import CoreImage
import Metal
import VideoToolbox

enum NativeMirrorError: Error {
    case invalidPacket
    case needsKeyframe
    case invalidConfiguration
    case decoderUnavailable(OSStatus)
    case decodeFailed(OSStatus)
}

// One instance is owned by one serial decode worker. No decoded phone pixels are persisted.
final class NativeMirrorDecoder {
    private struct NAL { let start: Int; let length: Int; let type: UInt8 }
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
        let bytes = [UInt8](data)
        let nals = try Self.scan(bytes)
        var nextSPS: Data?
        var nextPPS: Data?
        var sampleSize = 0
        var hasPicture = false
        var idr = false
        for nal in nals {
            switch nal.type {
            case 7:
                guard nal.length <= 65535 else { throw NativeMirrorError.invalidPacket }
                nextSPS = Data(bytes[nal.start ..< nal.start + nal.length])
            case 8:
                guard nal.length <= 65535 else { throw NativeMirrorError.invalidPacket }
                nextPPS = Data(bytes[nal.start ..< nal.start + nal.length])
            default:
                sampleSize = try Self.addSize(sampleSize, nal.length + 4)
                if (1...5).contains(nal.type) { hasPicture = true }
                if nal.type == 5 { idr = true }
            }
        }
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
        guard hasPicture else { return nil }
        guard !waitingForIDR || idr else { throw NativeMirrorError.needsKeyframe }
        guard let sps, let pps else { throw NativeMirrorError.invalidConfiguration }
        if session == nil { try makeSession(sps: sps, pps: pps) }
        guard let session, let format else { throw NativeMirrorError.invalidConfiguration }

        var sample = Data(count: sampleSize)
        sample.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) in
            var position = 0
            for nal in nals where nal.type != 7 && nal.type != 8 {
                let length = UInt32(nal.length)
                destination[position] = UInt8(truncatingIfNeeded: length >> 24)
                destination[position + 1] = UInt8(truncatingIfNeeded: length >> 16)
                destination[position + 2] = UInt8(truncatingIfNeeded: length >> 8)
                destination[position + 3] = UInt8(truncatingIfNeeded: length)
                for offset in 0..<nal.length { destination[position + 4 + offset] = bytes[nal.start + offset] }
                position += nal.length + 4
            }
        }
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
        guard let picture = pictureBox.take() else { return nil }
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

    private static func addSize(_ current: Int, _ addition: Int) throws -> Int {
        guard addition > 0, current <= 32 * 1024 * 1024 - addition else {
            throw NativeMirrorError.invalidPacket
        }
        return current + addition
    }

    private static func scan(_ bytes: [UInt8]) throws -> [NAL] {
        guard !bytes.isEmpty, bytes.count <= 32 * 1024 * 1024 else { throw NativeMirrorError.invalidPacket }
        func prefix(at index: Int) -> Int {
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
        while index < bytes.count {
            let marker = prefix(at: index)
            guard marker != 0, nals.count < 256 else { throw NativeMirrorError.invalidPacket }
            let start = index + marker
            var end = start
            while end < bytes.count && prefix(at: end) == 0 { end += 1 }
            while end > start && bytes[end - 1] == 0 { end -= 1 }
            guard end > start, bytes[start] & 0x80 == 0 else { throw NativeMirrorError.invalidPacket }
            let type = bytes[start] & 0x1f
            guard (1...23).contains(type) else { throw NativeMirrorError.invalidPacket }
            nals.append(NAL(start: start, length: end - start, type: type))
            index = end
            while index < bytes.count && bytes[index] == 0 { index += 1 }
            if index == bytes.count { break }
            index -= min(index, 2)
            if index > 0 && bytes[index - 1] == 0 { index -= 1 }
        }
        return nals
    }
}
