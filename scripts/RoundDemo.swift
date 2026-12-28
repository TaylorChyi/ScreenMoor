import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Round the transparent corners of the exported GIFs without changing their
// frame count, timing or loop. Source frames are full-sized FFmpeg outputs.
@main
enum RoundDemo {
    static func main() throws {
        for argument in CommandLine.arguments.dropFirst() {
            try autoreleasepool { try round(URL(fileURLWithPath: argument)) }
        }
    }

    static func round(_ source: URL) throws {
        guard let reader = CGImageSourceCreateWithURL(source as CFURL, nil) else { throw Failure.unreadable }
        let frameCount = CGImageSourceGetCount(reader)
        guard frameCount > 0,
              let first = CGImageSourceCreateImageAtIndex(reader, 0, nil),
              first.width > 0, first.height > 0 else { throw Failure.unreadable }
        let width = first.width, height = first.height
        let radius = CGFloat(width) / 32
        let temporary = source.deletingLastPathComponent()
            .appendingPathComponent(".rounded-\(UUID().uuidString).gif")
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let writer = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.gif.identifier as CFString,
                                                           frameCount, nil) else { throw Failure.unwritable }
        if let properties = CGImageSourceCopyProperties(reader, nil) {
            CGImageDestinationSetProperties(writer, properties)
        }
        var previous = [UInt32](repeating: 0, count: width * height)
        for index in 0..<frameCount {
            try autoreleasepool {
                guard let image = CGImageSourceCreateImageAtIndex(reader, index, nil),
                      image.width == width, image.height == height else { throw Failure.frame }
                let colorSpace = CGColorSpaceCreateDeviceRGB()
                guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: colorSpace,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                    throw Failure.frame
                }
                let bounds = CGRect(x: 0, y: 0, width: width, height: height)
                context.setShouldAntialias(false)
                context.addPath(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius,
                                       transform: nil))
                context.clip()
                context.draw(image, in: bounds)
                // GIF supports one transparent index. Reuse the previous canvas
                // for unchanged pixels instead of repeating each entire screenshot.
                guard let data = context.data else { throw Failure.frame }
                let pixels = data.assumingMemoryBound(to: UInt32.self)
                for i in previous.indices {
                    if previous[i] == pixels[i] { pixels[i] = 0 }
                    else { previous[i] = pixels[i] }
                }
                guard let clipped = context.makeImage() else { throw Failure.frame }
                let frameProperties = CGImageSourceCopyPropertiesAtIndex(reader, index, nil)
                CGImageDestinationAddImage(writer, clipped, frameProperties)
            }
        }
        guard CGImageDestinationFinalize(writer) else { throw Failure.unwritable }
        try keepCanvas(temporary, frameCount: frameCount)
        if let mode = attributes[.posixPermissions] as? NSNumber {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: temporary.path)
        }
        _ = try FileManager.default.replaceItemAt(source, withItemAt: temporary)
    }

    // ImageIO uses restore-to-background for transparent frames and exposes no
    // GIF disposal option. Walk the blocks and set only the disposal field to
    // "do not dispose". Never scan for a byte pattern inside compressed pixels.
    private static func keepCanvas(_ file: URL, frameCount: Int) throws {
        var gif = try Data(contentsOf: file)
        guard gif.count >= 14, gif.starts(with: "GIF89a".utf8) || gif.starts(with: "GIF87a".utf8)
        else { throw Failure.frame }
        gif[4] = 0x39 // Graphic control extensions require GIF89a.
        func paletteSize(_ flags: UInt8) -> Int {
            flags & 0x80 == 0 ? 0 : 6 << Int(flags & 7)
        }
        var offset = 13 + paletteSize(gif[10]), controls = 0
        while offset < gif.count {
            switch gif[offset] {
            case 0x3b:
                guard controls == frameCount else { throw Failure.frame }
                try gif.write(to: file)
                return
            case 0x21:
                guard offset + 2 < gif.count else { throw Failure.frame }
                if gif[offset + 1] == 0xf9 {
                    guard offset + 7 < gif.count, gif[offset + 2] == 4 else { throw Failure.frame }
                    gif[offset + 3] = (gif[offset + 3] & 0xe3) | 0x04
                    controls += 1
                }
                offset += 2
            case 0x2c:
                guard offset + 9 < gif.count else { throw Failure.frame }
                offset += 11 + paletteSize(gif[offset + 9])
            default: throw Failure.frame
            }
            while offset < gif.count {
                let size = Int(gif[offset])
                offset += 1 + size
                if size == 0 { break }
            }
        }
        throw Failure.frame
    }

    private enum Failure: Error { case unreadable, unwritable, frame }
}
