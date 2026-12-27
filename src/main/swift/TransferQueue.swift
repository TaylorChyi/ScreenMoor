import AppKit
import SwiftUI

// A receipt only needs the successful destination and the inputs still eligible for retry.
// Successful transfers never retain the original asset list or any Photos picker staging.
enum TransferLocation: Equatable {
    case mac(URL)
    case folder(String)
    case album(String)

    init?(request: Request, name: String) {
        switch request.op {
        case "export", "download":
            guard let folder = request.destination else { return nil }
            self = .mac(URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name))
        case "upload": self = .folder(request.folder ?? "")
        case "upload-gallery": self = .album(request.folder ?? "")
        default: return nil
        }
    }

    var help: String {
        switch self {
        case .mac: ui("在访达中选中", "Reveal in Finder")
        case .folder(let folder): ui("打开手机文件夹 \(folder)", "Open phone folder \(folder)")
        case .album(let album): ui("打开手机相册 \(album)", "Open phone album \(album)")
        }
    }
}

struct TransferRecord: Identifiable {
    let id: UUID
    let name: String
    let total, succeeded: Int
    let location: TransferLocation?
    let retry: PendingTransfer?
    let error: String?
    var failed: Int { retry?.request.count ?? 0 }
}

@MainActor @Observable
final class TransferQueue {
    static let limit = 32
    static let historyLimit = 12
    private(set) var waiting: [PendingTransfer] = []
    private(set) var history: [TransferRecord] = []
    var failureCount: Int { history.filter { $0.retry != nil }.count }

    @discardableResult func append(_ plan: PendingTransfer) -> Bool {
        guard waiting.count < Self.limit, plan.request.count > 0 else { return false }
        waiting.append(plan)
        return true
    }

    func next() -> PendingTransfer? { waiting.isEmpty ? nil : waiting.removeFirst() }
    func remove(_ id: UUID) { waiting.removeAll { $0.id == id } }
    func dismiss(_ id: UUID) { history.removeAll { $0.id == id } }
    func move(_ id: UUID, by offset: Int) {
        guard offset == 1 || offset == -1, let i = waiting.firstIndex(where: { $0.id == id }),
              waiting.indices.contains(i + offset) else { return }
        waiting.swapAt(i, i + offset)
    }

    func record(_ item: TransferRecord) {
        if history.count >= Self.historyLimit {
            // Prefer retaining failures over routine successes.
            if let i = history.lastIndex(where: { $0.retry == nil }) { history.remove(at: i) }
            else if item.retry != nil { history.removeLast() }
            else { return }
        }
        history.insert(item, at: 0)
    }

    func reset(restoring history: [TransferRecord] = []) {
        waiting.removeAll()
        self.history = history
    }
}

struct TransferListButton: View {
    @ObservedObject var model: DesktopModel
    let ink: Ink
    @State private var open = false
    var body: some View {
        let queue = model.transfers
        let pending = queue.waiting.count
        let failed = queue.failureCount
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: "list.bullet.rectangle")
                if pending > 0 { Text("\(pending)").monospacedDigit() }
                if failed > 0 { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange) }
            }.padding(.horizontal, 5).frame(height: 24)
        }
        .buttonStyle(HoverRow())
        .help(ui("传输队列与最近记录", "Queue and recent transfers"))
        .accessibilityLabel(ui("传输队列，\(pending) 批等待，\(failed) 批有失败项",
                               "Transfer queue, \(pending) waiting, \(failed) with failures"))
        .popover(isPresented: $open) {
            TransferList(model: model, ink: ink) { open = false }
        }
        .onChange(of: model.cacheID) { open = false }
    }
}

private struct TransferList: View {
    @ObservedObject var model: DesktopModel
    let ink: Ink
    let close: () -> Void

    var body: some View {
        let queue = model.transfers
        let waiting = queue.waiting
        VStack(alignment: .leading, spacing: 10) {
            Text(ui("传输队列", "Transfer Queue")).font(.headline)
            if let active = model.batch, !active.finished, !active.currentName.isEmpty {
                Label(active.currentName, systemImage: "arrow.left.arrow.right")
                    .lineLimit(1).truncationMode(.middle)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !waiting.isEmpty {
                        Text(ui("等待中 · \(waiting.count)", "Waiting · \(waiting.count)")).foregroundStyle(.secondary)
                        ForEach(waiting) { plan in
                            HStack(spacing: 6) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(plan.request.label(0)).lineLimit(1).truncationMode(.middle)
                                    Text(plan.request.transferSummary).font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                                Spacer(minLength: 4)
                                Button { queue.move(plan.id, by: -1) } label: {
                                    Label(ui("提前", "Move up"), systemImage: "chevron.up")
                                }.disabled(waiting.first?.id == plan.id).help(ui("提前", "Move up"))
                                Button { queue.move(plan.id, by: 1) } label: {
                                    Label(ui("延后", "Move down"), systemImage: "chevron.down")
                                }.disabled(waiting.last?.id == plan.id).help(ui("延后", "Move down"))
                                Button { queue.remove(plan.id) } label: {
                                    Label(ui("取消排队", "Remove from queue"), systemImage: "xmark")
                                }.help(ui("取消排队", "Remove from queue"))
                            }.labelStyle(.iconOnly)
                        }
                        Divider()
                    }
                    Text(ui("最近传输", "Recent transfers")).foregroundStyle(.secondary)
                    if queue.history.isEmpty { Text(ui("暂无记录", "No recent transfers")).foregroundStyle(.secondary) }
                    ForEach(queue.history) { record in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                if let location = record.location {
                                    Button(record.name) { close(); model.reveal(location) }
                                        .buttonStyle(.plain).foregroundStyle(ink.blue).help(location.help)
                                } else { Text(record.name) }
                                HStack {
                                    Text(ui("已完成 \(record.succeeded)/\(record.total)", "\(record.succeeded)/\(record.total) completed"))
                                    if record.failed > 0 {
                                        Text(ui("失败 \(record.failed)", "\(record.failed) failed")).foregroundStyle(.orange)
                                    }
                                }.font(.caption).foregroundStyle(.secondary)
                                if let error = record.error { Text(error).font(.caption).help(error) }
                            }.lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 4)
                            if record.retry != nil {
                                Button(ui("重试", "Retry")) {
                                    close()
                                    Task { await model.retryTransfer(record.id) }
                                }.disabled(!model.canEnqueueTransfer)
                            }
                            Button { model.dismissRecord(record.id) } label: {
                                Label(ui("移除记录", "Dismiss record"), systemImage: "xmark").labelStyle(.iconOnly)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: min(335, CGFloat(waiting.count + queue.history.count) * 56 + 78))
        }.font(.callout).controlSize(.small).padding(16).frame(width: 372)
    }
}

extension Request {
    var transferSummary: String {
        let to = destination.map { ($0 as NSString).lastPathComponent } ?? folder ?? ""
        let device = destination == nil ? ui("手机", "Phone") : "Mac"
        return ui("\(count) 项 → \(device) \(to)", "\(count) items → \(device) \(to)")
    }
}
