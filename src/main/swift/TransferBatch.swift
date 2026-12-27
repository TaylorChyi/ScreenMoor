import AppKit
import SwiftUI

// A single batch owns its retry inputs. PhotosPicker produces temporary originals,
// unlike URLs from Finder. Only its private directory may be removed on dismissal.
final class StagedPhotos {
    let directory = Scratch.location()
    func keepOnly(_ failed: Set<String>) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        // FileManager can enumerate /var as /private/var. Every staged image has
        // a unique name and lives directly in this batch's private directory.
        let names = Set(failed.map { ($0 as NSString).lastPathComponent })
        for file in files where !names.contains(file.lastPathComponent) { try? fm.removeItem(at: file) }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

@MainActor @Observable
final class TransferBatch {
    struct Failure: Identifiable {
        let id: Int
        let name: String
        let reason: String
    }

    let total: Int
    let destination: URL?
    private(set) var processed = 0
    private(set) var failures: [Failure] = []
    private(set) var stopping = false
    private(set) var finished = false
    var remaining: Int { total - processed }
    var succeeded: Int { processed - failures.count }
    var complete: Bool { finished && total > 0 && succeeded == total }
    var canCancel: Bool { !finished && !stopping && remaining > 1 }

    init(total: Int, destination: URL? = nil) {
        self.total = total
        self.destination = destination
    }

    func cancel() {
        if canCancel { stopping = true }
    }

    // Keep the current item atomic. Never interrupt a phone write or remove an
    // already committed original. A session change invalidates the entire plan.
    func perform(isCurrent: () -> Bool, name: (Int) -> String,
                 send: (Int) async throws -> TransferReceipt) async {
        guard !finished, processed == 0 else { return }
        defer { finished = true }
        for index in 0..<total {
            guard !stopping, isCurrent(), !Task.isCancelled else { break }
            do {
                let receipt = try await send(index)
                guard isCurrent() else { return }
                if receipt.outcome(expected: 1) != .complete {
                    let reason = receipt.lastError.isEmpty ? ui("传输未完成", "Transfer incomplete") : receipt.lastError
                    failures.append(Failure(id: index, name: name(index), reason: reason))
                }
                if receipt.cancelled { stopping = true }
            } catch {
                guard isCurrent() else { return }
                failures.append(Failure(id: index, name: name(index), reason: error.localizedDescription))
            }
            processed += 1
        }
    }
}

struct TransferShelf: View {
    @ObservedObject var model: DesktopModel
    let batch: TransferBatch
    let ink: Ink
    @State private var details = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceMotionActive) private var motionActive
    private var animate: Bool { motionActive && !reduceMotion }

    var body: some View {
        HStack(spacing: 12) {
            if batch.finished {
                let failed = batch.failures.count
                let ok = batch.complete
                Image(systemName: ok ? "checkmark.circle.fill" : batch.succeeded > 0 ? "exclamationmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(ok ? ink.green : .orange)
                    .transition(.scale(scale: 0.65).combined(with: .opacity))
                Text(ui("已传输 \(batch.succeeded)/\(batch.total) 项", "Transferred \(batch.succeeded) of \(batch.total)"))
                    .lineLimit(1).minimumScaleFactor(0.8)
                if batch.remaining > 0 {
                    Text(ui("已取消 \(batch.remaining) 项", "\(batch.remaining) cancelled")).foregroundStyle(ink.muted)
                }
                Spacer(minLength: 0)
                if failed > 0 {
                    Button(ui("查看失败的 \(failed) 项", "View \(failed) failed")) { details = true }
                        .popover(isPresented: $details, arrowEdge: .top) {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 10) {
                                    ForEach(batch.failures) { failure in
                                        Text(failure.name).fontWeight(.medium).textSelection(.enabled)
                                        Text(failure.reason).foregroundStyle(.secondary)
                                        Divider()
                                    }
                                }.padding()
                            }
                            .frame(width: 360, height: min(300, CGFloat(failed) * 90 + 32))
                        }
                    Button(ui("仅重试失败项", "Retry failed")) {
                        Task { await model.retryFailures(batch) }
                    }.disabled(model.transferring)
                }
                if let destination = batch.destination, batch.succeeded > 0 {
                    Button {
                        NSWorkspace.shared.open(destination)
                    } label: {
                        Label(ui("在访达中显示", "Show in Finder"), systemImage: "folder").labelStyle(.iconOnly)
                    }.help(ui("在访达中显示", "Show in Finder"))
                }
                Button { model.dismissBatch() } label: {
                    Label(ui("关闭", "Dismiss"), systemImage: "xmark").labelStyle(.iconOnly)
                }.buttonStyle(.plain)
            } else {
                let current = min(batch.processed + 1, batch.total)
                ResourceGaugeFill(fraction: Double(batch.processed) / Double(max(1, batch.total)),
                                  tint: ink.blue, track: ink.line)
                    .frame(minWidth: 56, maxWidth: 155).frame(height: 5)
                    .accessibilityHidden(true)
                    .transition(.scale(scale: 0.1, anchor: .leading).combined(with: .opacity))
                Text(ui("正在传输 \(current)/\(batch.total) 项", "Transferring \(current) of \(batch.total)"))
                    .contentTransition(animate ? .numericText(countsDown: false) : .identity)
                    .animation(animate ? .easeOut(duration: 0.18) : nil, value: current)
                    .accessibilityValue(ui("已处理 \(batch.processed) 项", "\(batch.processed) processed"))
                Spacer(minLength: 0)
                if batch.stopping {
                    Text(ui("当前项完成后停止", "Stopping after this item"))
                } else if batch.canCancel {
                    Button { batch.cancel() } label: {
                        Text(ui("取消剩余 \(batch.remaining - 1) 项", "Cancel remaining \(batch.remaining - 1)"))
                            .contentTransition(animate ? .numericText(countsDown: true) : .identity)
                            .animation(animate ? .easeOut(duration: 0.18) : nil, value: batch.remaining)
                    }
                }
            }
        }
        .animation(animate ? .easeOut(duration: 0.22) : nil, value: batch.finished)
        .font(.callout).monospacedDigit().controlSize(.small)
        .padding(.horizontal, 24).padding(.vertical, 10).background(ink.side)
    }
}
