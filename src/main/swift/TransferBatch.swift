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

struct TransferCheckpoint: Equatable {
    let resolved: Int
    let fraction: Double
    var skipped = 0
    static let zero = Self(resolved: 0, fraction: 0)
}

struct PendingTransfer: Identifiable {
    let id = UUID()
    let request: Request
    let photos: StagedPhotos?
    var checkpoint: TransferCheckpoint = .zero
}

extension Request {
    func transferSizes() async -> [Int64]? {
        if let sizes { return sizes }
        if let items { return items.map(\.size) }
        guard let paths, op == "upload" || op == "upload-gallery" else { return nil }
        return await Task.detached(priority: .utility) {
            // Match PhoneFiles' dot-file rule. Don't delay the transfer for a very large tree.
            let deadline = ContinuousClock.now + .milliseconds(700)
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
            return paths.map { path -> Int64 in
                guard ContinuousClock.now < deadline else { return -1 }
                let url = URL(fileURLWithPath: path)
                guard let value = try? url.resourceValues(forKeys: keys), value.isSymbolicLink != true else { return -1 }
                if value.isRegularFile == true { return Int64(value.fileSize ?? -1) }
                var failed = false
                guard value.isDirectory == true, let tree = FileManager.default.enumerator(
                    at: url, includingPropertiesForKeys: Array(keys),
                    errorHandler: { _, _ in failed = true; return false }) else { return -1 }
                var sum: Int64 = 0
                for case let child as URL in tree {
                    guard ContinuousClock.now < deadline else { return -1 }
                    if child.lastPathComponent.hasPrefix(".") { tree.skipDescendants(); continue }
                    guard let info = try? child.resourceValues(forKeys: keys), info.isSymbolicLink != true else { return -1 }
                    if info.isDirectory == true { continue }
                    guard info.isRegularFile == true, let size = info.fileSize, size >= 0, size <= Int64.max - sum else { return -1 }
                    sum += Int64(size)
                }
                return failed ? -1 : sum
            }
        }.value
    }
}

@MainActor @Observable
final class TransferBatch {
    struct Failure: Identifiable {
        let id: Int
        let name: String
        let reason: String
    }

    enum Decision: Equatable { case skip, keepBoth, named(String), stop }
    struct Conflict: Identifiable {
        let id = UUID()
        let name: String
    }
    let id = UUID()
    private(set) var currentName = ""
    var lastSaved: TransferLocation?
    var lastName = ""
    private(set) var interrupting = false
    private(set) var conflict: Conflict?
    private(set) var skipped = 0
    private var rule: Decision?
    @ObservationIgnored private var answer: CheckedContinuation<Decision, Never>?
    var unfinished: [Int] { failures.map(\.id) + Array(processed..<total) }

    func choose(_ choice: Decision, applyAll: Bool = false) {
        guard let answer else { return }
        self.answer = nil
        conflict = nil
        if applyAll && (choice == .skip || choice == .keepBoth) { rule = choice }
        answer.resume(returning: choice)
    }

    func abandon() { choose(.stop) }

    static func numbered(_ name: String, number: Int) -> String {
        let ext = (name as NSString).pathExtension
        if ext.isEmpty { return "\(name) \(number)" }
        return "\((name as NSString).deletingPathExtension) \(number).\(ext)"
    }

    static func validName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !name.hasPrefix(".")
        && name.utf8.count <= 255 && name.rangeOfCharacter(from: .controlCharacters.union(CharacterSet(charactersIn: "/\\:"))) == nil
    }

    func resolve(_ original: String, onConflict: (String) -> Void = { _ in },
                 send: (String?) async throws -> TransferReceipt) async throws -> TransferReceipt {
        var target: String?
        var suffix = 2
        var automatic = false
        while true {
            let receipt = try await send(target)
            guard receipt.conflict == true, !receipt.cancelled, !stopping, !interrupting else { return receipt }
            let decision: Decision
            if automatic || rule == .keepBoth { decision = .keepBoth }
            else if let rule { decision = rule }
            else {
                onConflict(target ?? original)
                decision = await withCheckedContinuation {
                    answer = $0
                    conflict = Conflict(name: target ?? original)
                }
            }
            switch decision {
            case .stop: stopping = true; throw CancellationError()
            case .skip:
                skipped += 1
                return receipt
            case .keepBoth:
                guard suffix <= 101 else { return receipt }
                target = Self.numbered(original, number: suffix)
                automatic = true
                suffix += 1
            case .named(let name):
                guard Self.validName(name) else { return receipt }
                target = name
            }
        }
    }

    var wireID: Int?
    func interrupt() -> Int? {
        guard !finished, !interrupting, conflict == nil, let wireID else { return nil }
        interrupting = true
        return wireID
    }
    @ObservationIgnored private var sizes: [Int64] = []
    @ObservationIgnored private var lastTime = ContinuousClock.now
    @ObservationIgnored private var lastBytes: Int64 = 0
    private(set) var totalBytes: Int64?
    private(set) var doneBytes: Int64 = 0
    private(set) var currentBytes: Int64 = 0
    private(set) var speed: Double?
    private var bytes: Int64 { doneBytes + currentBytes }
    let checkpoint: TransferCheckpoint
    private func progress(_ part: Double) -> Double {
        checkpoint.fraction + (1 - checkpoint.fraction) * min(1, max(0, part))
    }
    var fraction: Double {
        if let totalBytes, totalBytes > 0 { return progress(Double(bytes) / Double(totalBytes)) }
        return progress(Double(processed) / Double(max(1, total)))
    }
    // An interrupted file starts from byte zero. Failed items are retried too,
    // so use the original sizes, before exclusions made for the live speed gauge.
    var recoveryPoint: TransferCheckpoint {
        let resolved = processed - failures.count
        guard resolved > 0 else { return checkpoint }
        var part = Double(resolved) / Double(total)
        if totalBytes != nil {
            let original = sizes.reduce(0, +)
            let pending = unfinished.reduce(Int64.zero) { $0 + sizes[$1] }
            if original > 0 && pending > 0 { part = Double(original - pending) / Double(original) }
        }
        return TransferCheckpoint(resolved: checkpoint.resolved + resolved, fraction: progress(part),
                                  skipped: checkpoint.skipped + skipped)
    }
    var metrics: String {
        func size(_ value: Int64) -> String {
            value == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
        }
        var fields: [String] = []
        if let totalBytes {
            let scope = checkpoint.resolved > 0 ? ui("本次 ", "This run ") : ""
            fields.append("\(scope)\(size(bytes)) / \(size(totalBytes))")
        }
        if let speed, speed > 0, speed < Double(Int64.max) {
            fields.append("\(size(Int64(speed)))/s")
            if let totalBytes, bytes < totalBytes, Double(totalBytes - bytes) / speed < Double(Int.max) {
                let seconds = Int(ceil(Double(totalBytes - bytes) / speed))
                fields.append(ui("剩余约 ", "About ") + (seconds < 60 ? "\(seconds) s" : "\(Int(ceil(Double(seconds) / 60))) min"))
            }
        }
        return fields.joined(separator: "  ·  ")
    }

    func prepare(_ values: [Int64]?) {
        guard let values, values.count == total else { return }
        sizes = values
        var sum: Int64 = 0
        for value in values {
            guard value >= 0, value <= Int64.max - sum else { return }
            sum += value
        }
        totalBytes = sum
        lastTime = .now
    }

    func sample(_ count: Int64, now: ContinuousClock.Instant = .now) {
        guard !finished, processed < sizes.count, count >= 0, count <= sizes[processed] else { return }
        currentBytes = count
        let delta = lastTime.duration(to: now).components
        let elapsed = Double(delta.seconds) + Double(delta.attoseconds) * 1e-18
        guard elapsed >= 0.35 else { return }
        speed = bytes > lastBytes ? Double(bytes - lastBytes) / elapsed : nil
        lastTime = now
        lastBytes = bytes
    }

    let total: Int
    let destination: URL?
    private(set) var processed = 0
    private(set) var failures: [Failure] = []
    private(set) var stopping = false
    private(set) var finished = false
    var remaining: Int { total - processed }
    var originalCount: Int { checkpoint.resolved + total }
    var completedCount: Int { checkpoint.resolved - checkpoint.skipped + succeeded }
    var succeeded: Int { processed - failures.count - skipped }
    var complete: Bool { finished && total > 0 && succeeded == total }
    var canCancel: Bool { !finished && !stopping && remaining > 1 }

    init(total: Int, destination: URL? = nil, checkpoint: TransferCheckpoint = .zero) {
        self.checkpoint = checkpoint
        self.total = total
        self.destination = destination
    }

    func cancel() {
        if canCancel { stopping = true }
    }

    // Cancel remaining waits for the active item. Stopping a single item instead
    // waits for the bridge's receipt before starting the next one.
    func perform(isCurrent: () -> Bool, name: (Int) -> String,
                 send: (Int) async throws -> TransferReceipt) async {
        guard !finished, processed == 0 else { return }
        defer { finished = true }
        for index in 0..<total {
            guard !stopping, isCurrent(), !Task.isCancelled else { break }
            currentName = name(index)
            let before = skipped
            do {
                let receipt = try await send(index)
                guard isCurrent() else { return }
                if before == skipped && receipt.outcome(expected: 1) != .complete {
                    let reason = receipt.lastError.isEmpty ? ui("传输未完成", "Transfer incomplete") : receipt.lastError
                    failures.append(Failure(id: index, name: name(index), reason: reason))
                }
                if receipt.cancelled && !interrupting { stopping = true }
            } catch {
                guard isCurrent() else { return }
                failures.append(Failure(id: index, name: name(index), reason: error.localizedDescription))
            }
            wireID = nil
            interrupting = false
            currentBytes = 0
            if totalBytes != nil {
                if skipped == before, failures.last?.id != index {
                    sample(sizes[index])
                    doneBytes += currentBytes
                    currentBytes = 0
                } else { totalBytes = totalBytes.map { $0 - sizes[index] } }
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
            if !model.sidebar && (!model.transfers.waiting.isEmpty || model.transfers.failureCount > 0) {
                TransferListButton(model: model, ink: ink)
            }
            if let conflict = batch.conflict {
                ConflictChoice(batch: batch, conflict: conflict).id(conflict.id)
                    .transition(.offset(y: 9).combined(with: .scale(scale: 0.96, anchor: .bottom)).combined(with: .opacity))
            } else if batch.finished {
                let failed = batch.failures.count
                let total = batch.originalCount
                let succeeded = batch.completedCount
                let skipped = batch.checkpoint.skipped + batch.skipped
                let ok = batch.complete
                Image(systemName: ok ? "checkmark.circle.fill" : succeeded > 0 ? "exclamationmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(ok ? ink.green : .orange)
                    .transition(.scale(scale: 0.65).combined(with: .opacity))
                Text(ui("已传输 \(succeeded)/\(total) 项", "Transferred \(succeeded) of \(total)"))
                    .lineLimit(1).minimumScaleFactor(0.8)
                if skipped > 0 {
                    Text(ui("已跳过 \(skipped) 项", "\(skipped) skipped")).foregroundStyle(ink.muted)
                }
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
                if let location = batch.lastSaved {
                    Button { model.reveal(location) } label: {
                        Label(batch.lastName, systemImage: "arrow.up.forward.square")
                            .lineLimit(1).truncationMode(.middle)
                    }.buttonStyle(.plain).foregroundStyle(ink.blue).help(location.help)
                } else if let destination = batch.destination, batch.succeeded > 0 {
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
                let current = batch.checkpoint.resolved + min(batch.processed + 1, batch.total)
                let total = batch.originalCount
                ResourceGaugeFill(fraction: batch.fraction,
                                  tint: ink.blue, track: ink.line)
                    .frame(minWidth: 56, maxWidth: 155).frame(height: 5)
                    .accessibilityHidden(true)
                    .transition(.scale(scale: 0.1, anchor: .leading).combined(with: .opacity))
                VStack(alignment: .leading, spacing: 3) {
                    Text(ui("正在传输 \(current)/\(total) 项", "Transferring \(current) of \(total)"))
                    .contentTransition(animate ? .numericText(countsDown: false) : .identity)
                    .animation(animate ? .easeOut(duration: 0.18) : nil, value: current)
                    .accessibilityValue(ui("已处理 \(current - 1) 项", "\(current - 1) processed"))
                    if !batch.metrics.isEmpty { Text(batch.metrics).font(.caption).foregroundStyle(ink.muted) }
                }
                Spacer(minLength: 0)
                if batch.interrupting {
                    Text(ui("正在停止…", "Stopping…"))
                } else if batch.wireID != nil && !batch.stopping {
                    Button(ui("停止当前项", "Stop current")) { model.stopCurrent(batch) }
                        .help(batch.currentName)
                }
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
        .animation(animate ? .smooth(duration: 0.22) : nil, value: batch.conflict?.id)
        .font(.callout).monospacedDigit().controlSize(.small)
        .padding(.horizontal, 24).padding(.vertical, 10).background(ink.side)
    }
}

private struct ConflictChoice: View {
    let batch: TransferBatch
    let conflict: TransferBatch.Conflict
    private var name: String { conflict.name }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceMotionActive) private var motionActive
    @State private var all = false
    @State private var editing = false
    @State private var draft = ""

    // A disappearing row must not answer the following file's prompt.
    private func choose(_ choice: TransferBatch.Decision) {
        guard batch.conflict?.id == conflict.id else { return }
        batch.choose(choice, applyAll: all)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(ui("目标已有「\(name)」，原件将保留", "“\(name)” already exists. The original will be kept."))
                .lineLimit(1).truncationMode(.middle)
            HStack {
                if editing {
                    TextField(ui("新名称", "New name"), text: $draft)
                    Button(ui("取消", "Cancel")) { editing = false }
                    Button(ui("另存为", "Save As")) { choose(.named(draft)) }
                        .disabled(!TransferBatch.validName(draft) || draft == name)
                } else {
                    if batch.remaining > 1 {
                        Toggle(ui("应用到其余同名项", "Apply to all conflicts"), isOn: $all)
                    }
                    Spacer()
                    Button(ui("跳过", "Skip")) { choose(.skip) }
                    Button(ui("保留两者", "Keep Both")) { choose(.keepBoth) }
                    Button(ui("另存为…", "Save As…")) {
                        draft = TransferBatch.numbered(name, number: 2)
                        editing = true
                    }.disabled(all)
                }
            }
            .animation(motionActive && !reduceMotion ? .easeInOut(duration: 0.16) : nil, value: editing)
        }
    }
}

struct ResumeShelf: View {
    @ObservedObject var model: DesktopModel
    let plan: PendingTransfer
    let ink: Ink
    var body: some View {
        HStack(spacing: 12) {
            let n = model.resumeCount
            ResourceGaugeFill(fraction: plan.checkpoint.fraction, tint: ink.muted, track: ink.line)
                .frame(minWidth: 56, maxWidth: 155).frame(height: 5)
                .accessibilityHidden(true)
            Label(ui("上次断开时有 \(n) 项未传完", "\(n) unfinished after disconnection"), systemImage: "arrow.clockwise")
            Spacer()
            Button(ui("放弃", "Discard")) { model.discard(plan) }
            Button(ui("继续传输", "Resume")) { Task { await model.resume(plan) } }
        }.font(.callout).padding(.horizontal, 24).padding(.vertical, 10).background(ink.side)
    }
}
