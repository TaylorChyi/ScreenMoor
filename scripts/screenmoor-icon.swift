import AppKit

@main
enum RenderIcon {
    static func main() throws {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--phone" {
            let image = ScreenMoorMark.image(pixels: 512, surface: .phoneApp)
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
            try data.write(to: URL(fileURLWithPath: CommandLine.arguments[2]), options: .atomic)
            return
        }
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let brand = URL(fileURLWithPath: CommandLine.arguments[2])
        try FileManager.default.createDirectory(at: brand, withIntermediateDirectories: true)
        for dark in [false, true] {
            let mark = ScreenMoorMark.image(pixels: 160, surface: dark ? .darkSidebar : .lightSidebar)
            let png = NSBitmapImageRep(cgImage: mark).representation(using: .png, properties: [:])!
            try png.write(to: brand.appendingPathComponent(dark ? "dark.png" : "light.png"))
        }
        for side in [16, 32, 128, 256, 512] {
            for factor in [1, 2] {
                let file = "icon_\(side)x\(side)\(factor == 2 ? "@2x" : "").png"
                let image = ScreenMoorMark.image(pixels: side * factor, surface: CommandLine.arguments.contains("--mirror") ? .mirrorApp : .app)
                let bitmap = NSBitmapImageRep(cgImage: image)
                let data = bitmap.representation(using: .png, properties: [:])!
                try data.write(to: output.appendingPathComponent(file))
            }
        }
    }
}
