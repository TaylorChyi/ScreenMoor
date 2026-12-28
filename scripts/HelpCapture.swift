import AppKit
import SwiftUI

// Appended to HelpPlayer.swift for the offscreen build so the file-private
// HelpScene used by the real app can be rendered without exposing a test API.
@main
@MainActor
enum HelpCapture {
    static func main() throws {
        let language = CommandLine.arguments.dropFirst().first ?? "zh"
        precondition(language == "zh" || language == "en")
        UserDefaults.standard.register(defaults: ["interfaceLanguage": language])
        NSApplication.shared.setActivationPolicy(.prohibited)
        let article = HelpArticle.content(.gallery)
        let firstOnly = CommandLine.arguments.contains("--sample")
        for index in 0..<(firstOnly ? 1 : 60) {
            try autoreleasepool {
                let selection = min(index / 20, 2)
                let frame = min((index % 20) / 4, 4)
                let ink = Ink(dark: false)
                let content = HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(article.topics.indices, id: \.self) { item in
                            HStack(spacing: 8) {
                                Image(systemName: article.topics[item].symbol).frame(width: 18)
                                Text(article.topics[item].label).multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .font(.system(size: 14))
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .frame(minHeight: 46)
                            .foregroundStyle(item == selection ? ink.text : ink.muted)
                            .background(item == selection ? ink.side : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    .frame(width: 310)
                    VStack(spacing: 0) {
                        HelpScene(demo: article.topics[selection].demo, frame: frame,
                                  ink: ink, timing: .keyPose)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        HStack(spacing: 6) {
                            ForEach(0..<5, id: \.self) { dot in
                                Circle().fill(dot == frame ? ink.text : ink.muted.opacity(0.28))
                                    .frame(width: 6, height: 6)
                            }
                        }.frame(height: 20)
                    }
                    .frame(width: 552, height: 418)
                    .background(ink.side, in: RoundedRectangle(cornerRadius: 16))
                }
                .padding(13)
                .frame(width: 960, height: 442)
                .background(Color.white)
                .environment(\.locale, Locale(identifier: language == "en" ? "en_US" : "zh_CN"))
                let renderer = ImageRenderer(content: content)
                renderer.proposedSize = ProposedViewSize(width: 960, height: 442)
                renderer.scale = 1
                guard let image = renderer.cgImage else { throw CaptureFailure.render }
                guard let context = CGContext(data: nil, width: 960, height: 442,
                                              bitsPerComponent: 8, bytesPerRow: 960 * 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                      let bytes = context.data else { throw CaptureFailure.render }
                context.draw(image, in: CGRect(x: 0, y: 0, width: 960, height: 442))
                FileHandle.standardOutput.write(Data(bytes: bytes, count: 960 * 442 * 4))
            }
        }
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: { $0.isKeyWindow }),
                     "Capture activated a window")
    }

    private enum CaptureFailure: Error { case render }
}
