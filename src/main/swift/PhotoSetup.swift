import AppKit
import Photos
import SwiftUI

// Same one-line availability check as PhotoSync.configuredLibrary. PhotoKit always
// chooses the System Photo Library, independently of this file.
struct LibraryLocation {
    let config: URL
    static let current = Self(config: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".puralink/photos-library.path"))

    private static func type(_ url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.type]) as? FileAttributeType
    }

    static func available(_ value: String) -> Bool {
        value.hasPrefix("/") && value.hasSuffix(".photoslibrary") && value.utf8.count < 4096
        && value.rangeOfCharacter(from: .controlCharacters) == nil
        && type(URL(fileURLWithPath: value)) == .typeDirectory
    }

    func read() -> String? {
        guard Self.type(config) == .typeRegular,
              let handle = try? FileHandle(forReadingFrom: config) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4097), data.count <= 4096,
              var value = String(data: data, encoding: .utf8) else { return nil }
        if value.last == "\n" || value.last == "\r\n" { value.removeLast() }
        return value.isEmpty ? nil : value
    }

    func save(_ path: String) throws {
        let folder = config.deletingLastPathComponent()
        let fm = FileManager.default
        guard Self.available(path), Self.type(folder).map({ $0 == .typeDirectory }) ?? true,
              Self.type(config).map({ $0 == .typeRegular }) ?? true else {
            throw DesktopError(ui("图库或配置路径无效", "Invalid library or configuration path"))
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent(".library-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: file) }
        guard fm.createFile(atPath: file.path, contents: Data((path + "\n").utf8), attributes: [.posixPermissions: 0o600]),
              rename(file.path, config.path) == 0 else {
            throw DesktopError(ui("无法保存图库配置", "Couldn’t save library settings"))
        }
    }
}

struct PhotoSetup: View {
    @ObservedObject var model: DesktopModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var confirmed = false
    @State private var permission: PHAuthorizationStatus = .notDetermined
    @State private var error: String?
    @State private var available = false
    let location: LibraryLocation
    init(model: DesktopModel, location: LibraryLocation = .current) {
        self.model = model
        self.location = location
    }

    private func inspect() {
        permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        available = LibraryLocation.available(draft)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = ui("选择图库", "Choose Library")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft = url.path
        confirmed = false
        error = nil
        inspect()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(ui("Apple 照片设置", "Apple Photos Settings")).font(.title2.bold())
            Text(ui("请在「照片」的设置中核对系统照片图库。此处只检查图库是否在线，无法更改或自动确认 PhotoKit 的写入目标。",
                    "Check the System Photo Library in Photos settings. This path only checks availability. It cannot change or verify where PhotoKit writes."))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                VStack(alignment: .leading) {
                    Text(draft.isEmpty ? ui("未选择图库", "No library selected") : draft)
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    if !draft.isEmpty {
                        Text(available ? ui("路径可用", "Path available") : ui("请检查外置硬盘或选择 .photoslibrary", "Check your drive or select a .photoslibrary"))
                            .font(.callout).foregroundStyle(available ? Color.green : Color.orange)
                    }
                }
                Spacer()
                Button(ui("选择图库…", "Choose Library…"), action: choose)
            }
            Toggle(ui("我已确认这是当前系统照片图库", "I’ve confirmed this is the System Photo Library"), isOn: $confirmed)
                .disabled(!available)
            Divider()
            HStack {
                Text(ui("照片权限", "Photos access")).fontWeight(.medium)
                Spacer()
                switch permission {
                case .authorized:
                    Label(ui("完全访问", "Full Access"), systemImage: "checkmark.circle")
                case .notDetermined:
                    Button(ui("请求完全访问", "Request Full Access")) {
                        Task { permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
                    }
                default:
                    Button(ui("在系统设置中允许完全访问", "Allow Full Access in Settings")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
            if model.status.syncing { Text(ui("请先暂停同步再更改路径", "Pause sync to change the path.")).foregroundStyle(.secondary) }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button(ui("重新检查", "Check Again"), action: inspect)
                Spacer()
                Button(ui("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(ui("保存", "Save")) {
                    do { try location.save(draft); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.disabled(!confirmed || !available || model.status.syncing).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 490)
        .onAppear { draft = location.read() ?? ""; inspect() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in inspect() }
    }
}
