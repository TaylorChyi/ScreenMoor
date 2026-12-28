import CoreImage
import Metal
import VideoToolbox

// One instance belongs to one serial decode worker. No phone pixels are written to disk.
// Each synchronous call borrows its input and destination only until it returns.
private final class MirrorVideo {
    private let format: CMVideoFormatDescription
    private let session: VTDecompressionSession
    private let context: CIContext
    private var picture: CVPixelBuffer?

    init?(sps: UnsafePointer<UInt8>, spsSize: Int, pps: UnsafePointer<UInt8>, ppsSize: Int) {
        var description: CMVideoFormatDescription?
        guard let device = MTLCreateSystemDefaultDevice(),
              CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil,
                parameterSetCount: 2, parameterSetPointers: [sps, pps],
                parameterSetSizes: [spsSize, ppsSize], nalUnitHeaderLength: 4,
                formatDescriptionOut: &description) == noErr, let description else { return nil }
        let size = CMVideoFormatDescriptionGetDimensions(description)
        guard (1...8192).contains(size.width), (1...8192).contains(size.height),
              Int(size.width) * Int(size.height) <= 16_777_216 else { return nil }
        let specification = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true]
        let attributes: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true,
                                            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]]
        var decoder: VTDecompressionSession?
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: description,
                decoderSpecification: specification as CFDictionary,
                imageBufferAttributes: attributes as CFDictionary,
                outputCallback: nil, decompressionSessionOut: &decoder) == noErr,
              let decoder else { return nil }
        format = description
        session = decoder
        VTSessionSetProperty(decoder, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        // Retain the stream's transfer function and range, with no second display conversion.
        context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false,
                                                       .workingColorSpace: NSNull()])
    }

    deinit { VTDecompressionSessionInvalidate(session) }

    func decode(_ data: UnsafeMutableRawPointer, count: Int) -> Int64 {
        picture = nil
        var block: CMBlockBuffer?
        var sample: CMSampleBuffer?
        var size = count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: data,
                blockLength: count, blockAllocator: kCFAllocatorNull, customBlockSource: nil,
                offsetToData: 0, dataLength: count, flags: 0, blockBufferOut: &block) == noErr, let block,
              CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format,
                sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
              let sample else { return 0 }
        // Neither async nor temporal processing is enabled. The callback has finished
        // before return, even for a single IDR followed by a completely static screen.
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample,
                flags: [], infoFlagsOut: nil) { [self] result, _, buffer, _, _ in
            if result == noErr { picture = buffer }
        }
        guard status == noErr, let picture else { return 0 }
        return Int64(CVPixelBufferGetWidth(picture)) << 32 | Int64(CVPixelBufferGetHeight(picture))
    }

    func draw(_ destination: UnsafeMutableRawPointer, width: Int, height: Int) -> Bool {
        guard let picture else { return false }
        defer { self.picture = nil }
        let source = CIImage(cvPixelBuffer: picture)
        guard source.extent.width >= CGFloat(width), source.extent.height >= CGFloat(height) else { return false }
        let scale = CGAffineTransform(scaleX: CGFloat(width) / source.extent.width,
                                      y: CGFloat(height) / source.extent.height)
        let output = source.clampedToExtent().transformed(by: scale)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.86])
        // Little-endian BGRA is the mirror's premultiplied ARGB IntBuffer layout.
        context.render(output, toBitmap: destination, rowBytes: width * 4,
                       bounds: CGRect(x: 0, y: 0, width: width, height: height),
                       format: .BGRA8, colorSpace: nil)
        return true
    }
}

@_cdecl("sm_avc_available")
public func supportsVideo() -> Int32 {
    autoreleasepool {
        VTIsHardwareDecodeSupported(kCMVideoCodecType_H264) && MTLCreateSystemDefaultDevice() != nil ? 1 : 0
    }
}

@_cdecl("sm_avc_create")
public func openVideo(_ sps: UnsafePointer<UInt8>, _ spsSize: Int32,
                      _ pps: UnsafePointer<UInt8>, _ ppsSize: Int32) -> UnsafeMutableRawPointer? {
    autoreleasepool {
        guard (1...65535).contains(spsSize), (1...65535).contains(ppsSize),
              let decoder = MirrorVideo(sps: sps, spsSize: Int(spsSize), pps: pps, ppsSize: Int(ppsSize))
        else { return nil }
        return Unmanaged.passRetained(decoder).toOpaque()
    }
}

@_cdecl("sm_avc_decode")
public func decodeVideo(_ handle: UnsafeRawPointer, _ data: UnsafeMutableRawPointer, _ count: Int32) -> Int64 {
    guard count > 0 else { return 0 }
    return autoreleasepool {
        Unmanaged<MirrorVideo>.fromOpaque(handle).takeUnretainedValue().decode(data, count: Int(count))
    }
}

@_cdecl("sm_avc_draw")
public func drawVideo(_ handle: UnsafeRawPointer, _ bytes: UnsafeMutableRawPointer,
                      _ capacity: Int32, _ width: Int32, _ height: Int32) -> Int32 {
    guard (1...8192).contains(width), (1...8192).contains(height),
          Int(width) * Int(height) * 4 <= Int(capacity) else { return 0 }
    return autoreleasepool {
        let decoder = Unmanaged<MirrorVideo>.fromOpaque(handle).takeUnretainedValue()
        return decoder.draw(bytes, width: Int(width), height: Int(height)) ? 1 : 0
    }
}

@_cdecl("sm_avc_close")
public func closeVideo(_ handle: UnsafeRawPointer) {
    autoreleasepool { Unmanaged<MirrorVideo>.fromOpaque(handle).release() }
}
