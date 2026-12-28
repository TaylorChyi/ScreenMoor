import Foundation

struct BackendTransferReceipt: Encodable, Equatable {
    let succeeded: Int
    let total: Int
    let lastError: String
    let cancelled: Bool
    let conflict: Bool
}

struct BackendUndoMove: Encodable, Equatable {
    let sourceFolder: String
    let sourceName: String
    let destinationFolder: String
    let destinationName: String
    let version: String
}

struct BackendEditReceipt: Encodable, Equatable {
    let done: Bool
    let undo: [BackendUndoMove]
    let error: String?
}

/// The desktop supplies a request from its private pipe. Validation remains local to each operation.
enum BackendTransfers {
    static func perform(_ request: BackendRequest, files: BackendFiles,
                        gallery: BackendGallery) throws -> any Encodable {
        let folder = try BackendPath.folder(request.folder ?? "")
        let name = try request.targetName.map(BackendPath.component)
        switch request.op {
        case "files": return try files.list(folder)
        case "file-create", "file-rename", "file-copy", "file-move", "file-delete":
            return try edit(request, files: files, folder: folder)
        case "file-undo":
            guard let paths = request.paths, paths.count == 1,
                  let destination = request.destination, let targetName = request.targetName,
                  let version = request.range?.version else { throw BackendError("撤销参数无效") }
            let moved = folder + "/" + (try BackendPath.component(paths[0]))
            let original = (try BackendPath.folder(destination)) + "/" + (try BackendPath.component(targetName))
            try files.undoMove(moved, to: original, version: version)
            return true
        case "preview":
            guard let items = request.items, items.count == 1,
                  let destination = request.destination else { throw BackendError("导出参数无效") }
            guard items[0].size <= 64 * 1024 * 1024 else { throw BackendError("超过 64 MB 请保存原件") }
            try gallery.download(items[0], to: try local(destination))
            return true
        case "export":
            guard let items = request.items, let destination = request.destination else { throw BackendError("导出参数无效") }
            let parent = try local(destination)
            return each(items, device: files.device) { asset in
                let output = try BackendPath.component(name ?? asset.name)
                try gallery.download(asset, to: parent.appendingPathComponent(output))
            }
        case "export-one":
            guard let items = request.items, items.count == 1,
                  let destination = request.destination else { throw BackendError("导出参数无效") }
            try gallery.download(items[0], to: try local(destination))
            return true
        case "download":
            guard let paths = request.paths, let destination = request.destination else { throw BackendError("下载参数无效") }
            let parent = try local(destination)
            return each(paths, device: files.device) { item in
                let source = folder + "/" + (try BackendPath.component(item))
                let output = try BackendPath.component(name ?? item)
                try files.downloadTree(source, to: parent.appendingPathComponent(output))
            }
        case "download-one":
            guard let paths = request.paths, paths.count == 1,
                  let destination = request.destination else { throw BackendError("下载参数无效") }
            let source = folder + "/" + (try BackendPath.component(paths[0]))
            try files.downloadTree(source, to: try local(destination))
            return true
        case "file-version", "file-preview", "file-open", "file-range":
            guard let paths = request.paths, paths.count == 1 else { throw BackendError("文件参数无效") }
            let remote = folder + "/" + (try BackendPath.component(paths[0]))
            if request.op == "file-version" { return try files.fileVersion(remote) }
            guard let destination = request.destination else { throw BackendError("文件参数无效") }
            let output = try local(destination)
            if request.op == "file-range" {
                guard let range = request.range else { throw BackendError("文件读取范围无效") }
                try files.readRange(remote, version: range.version,
                                    offset: range.offset, count: range.count, to: output)
                return true
            }
            return try files.readFile(remote, to: output,
                                      limit: request.op == "file-preview" ? 64 * 1024 * 1024 : .max)
        case "upload":
            guard let paths = request.paths else { throw BackendError("上传参数无效") }
            return each(paths, device: files.device) { path in
                try files.uploadNewTree(try local(path), folder: folder, targetName: name)
            }
        case "upload-gallery":
            guard let paths = request.paths, let album = request.folder else { throw BackendError("上传参数无效") }
            return each(paths, device: files.device) { path in
                try gallery.upload(try local(path), album: album, targetName: name)
            }
        default: throw BackendError("未知操作")
        }
    }

    private static func local(_ path: String) throws -> URL {
        guard path.hasPrefix("/"), !path.contains("\0"), !path.contains("\n"), !path.contains("\r") else {
            throw BackendError("本地路径无效")
        }
        let canonical = path == "/var" || path.hasPrefix("/var/") || path == "/tmp" || path.hasPrefix("/tmp/")
            ? "/private" + path : path
        return URL(fileURLWithPath: canonical).standardizedFileURL
    }

    static func each<T>(_ items: [T], device: BackendDevice,
                        copy: (T) throws -> Void) -> BackendTransferReceipt {
        var count = 0
        var lastError = ""
        var conflict = false
        for item in items {
            if device.cancelled { break }
            do {
                try device.check()
                try copy(item)
                count += 1
            } catch {
                lastError = BackendError.reason(error)
                conflict = (error as? BackendError)?.conflict ?? false
            }
        }
        let cancelled = device.cancelled && count < items.count
        if cancelled {
            lastError = "已停止当前传输。手机上可能留有未完成文件或文件夹，请检查后再重试"
        }
        return BackendTransferReceipt(succeeded: count, total: items.count,
                                      lastError: lastError, cancelled: cancelled, conflict: conflict)
    }

    private static func edit(_ request: BackendRequest, files: BackendFiles,
                             folder: String) throws -> any Encodable {
        guard let paths = request.paths, !paths.isEmpty else { throw BackendError("未选择文件") }
        var names: [String] = []
        var unique = Set<String>()
        for item in paths {
            let name = try BackendPath.component(item)
            guard unique.insert(name).inserted else { throw BackendError("文件名重复") }
            names.append(name)
        }
        var undo: [BackendUndoMove] = []
        switch request.op {
        case "file-create":
            guard names.count == 1 else { throw BackendError("请指定一个名称") }
            try files.createDirectory(folder, name: names[0])
            return true
        case "file-rename":
            guard names.count == 1, let destination = request.destination else { throw BackendError("请指定一个名称") }
            let name = try BackendPath.component(destination)
            let target = folder + "/" + name
            try files.move(folder + "/" + names[0], to: target)
            if let version = files.undoVersion(target) {
                undo.append(BackendUndoMove(sourceFolder: request.folder ?? "", sourceName: names[0],
                                            destinationFolder: request.folder ?? "", destinationName: name,
                                            version: version))
            }
            return BackendEditReceipt(done: true, undo: undo, error: nil)
        case "file-delete", "file-copy", "file-move":
            let deleting = request.op == "file-delete"
            if !deleting && request.destination == nil { throw BackendError("目标文件夹无效") }
            let target: String? = deleting ? nil : try BackendPath.folder(request.destination!)
            if let target {
                for name in names {
                    let source = folder + "/" + name
                    guard target != folder, target != source, !target.hasPrefix(source + "/") else {
                        throw BackendError("目标文件夹无效")
                    }
                }
            }
            for (index, name) in names.enumerated() {
                do {
                    try files.device.check()
                    let source = folder + "/" + name
                    if deleting { try files.deleteFile(source) }
                    else if request.op == "file-copy" { try files.copy(source, to: target! + "/" + name) }
                    else {
                        let destination = target! + "/" + name
                        try files.move(source, to: destination)
                        if let version = files.undoVersion(destination) {
                            undo.append(BackendUndoMove(sourceFolder: request.folder ?? "", sourceName: name,
                                                        destinationFolder: request.destination ?? "", destinationName: name,
                                                        version: version))
                        }
                    }
                } catch {
                    let description = "已完成 \(index) / \(names.count) 项 · " + BackendError.reason(error)
                    if request.op == "file-move" {
                        return BackendEditReceipt(done: false, undo: undo, error: description)
                    }
                    throw BackendError(description, conflict: (error as? BackendError)?.conflict ?? false)
                }
            }
            if request.op == "file-move" { return BackendEditReceipt(done: true, undo: undo, error: nil) }
            return true
        default: throw BackendError("未知操作")
        }
    }
}
