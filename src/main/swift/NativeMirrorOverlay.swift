import AppKit
import Darwin

/// Short-lived controls drawn above the mirror. The containing view forwards Finder drags here.
@MainActor final class NativeMirrorOverlay: NSView {
    var onDrop: (([URL], Bool) -> Void)?
    var onConflictDecision: ((Int64, String, Bool) -> Void)?

    private var english: Bool
    private let hint = NSTextField(labelWithString: "")
    private let feedback = NSTextField(wrappingLabelWithString: "")
    private let feedbackCard = NSView()
    private let leftZone = NSTextField(labelWithString: "")
    private let rightZone = NSTextField(labelWithString: "")
    private let zoneBackground = NSVisualEffectView()
    private let shade = NSView()
    private let conflict = NSVisualEffectView()
    private let conflictScroll = NSScrollView()
    private let conflictContent = NSView()
    private let conflictName = NSTextField(labelWithString: "")
    private let conflictTitle = NSTextField(labelWithString: "")
    private let applyAll = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let renameField = NSTextField()
    private let renameError = NSTextField(labelWithString: "")
    private let renameRow = NSStackView()
    private let normalRows = NSStackView()
    private let shotCard = NSVisualEffectView()
    private let shotImage = NativeShotImageView()
    private let shotCopy = NSButton()
    private let shotSave = NSButton()
    private let shotClose = NSButton()
    private var shotURL: URL?
    private var expiry: Timer?
    private var feedbackExpiry: Timer?
    private var conflictToken: Int64?
    private var conflictOriginalName = ""
    private var dragging = false
    private var hoveredURLs: [URL] = []
    private var acceptedURLs: [URL] = []
    private var transferIsGallery = false
    private var isDisposed = false

    init(frame: CGRect, english: Bool) {
        self.english = english
        super.init(frame: frame)
        wantsLayer = true
        setup()
    }

    required init?(coder: NSCoder) { nil }

    private func label(_ zh: String, _ en: String) -> String { english ? en : zh }

    private func setup() {
        for view in [hint, feedback, leftZone, rightZone, conflictName, conflictTitle, renameError] {
            view.isEditable = false
            view.isSelectable = false
            view.lineBreakMode = .byTruncatingTail
            view.alignment = .center
        }
        hint.font = .systemFont(ofSize: 12, weight: .medium)
        feedback.font = .systemFont(ofSize: 12, weight: .medium)
        feedback.maximumNumberOfLines = 2
        feedback.lineBreakMode = .byWordWrapping
        feedback.textColor = .white
        feedbackCard.wantsLayer = true
        feedbackCard.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
        feedbackCard.layer?.cornerRadius = 12
        feedbackCard.addSubview(feedback)
        zoneBackground.material = .hudWindow
        zoneBackground.state = .active
        zoneBackground.wantsLayer = true
        zoneBackground.layer?.cornerRadius = 11
        zoneBackground.addSubview(leftZone)
        zoneBackground.addSubview(rightZone)
        for v in [hint, feedbackCard, zoneBackground] { addSubview(v) }
        hint.isHidden = true
        feedbackCard.isHidden = true
        zoneBackground.isHidden = true

        shade.wantsLayer = true
        shade.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.58).cgColor
        shade.isHidden = true
        addSubview(shade)
        conflict.material = .hudWindow
        conflict.state = .active
        conflict.wantsLayer = true
        conflict.layer?.cornerRadius = 14
        conflict.isHidden = true
        addSubview(conflict)
        conflictScroll.drawsBackground = false
        conflictScroll.hasVerticalScroller = true
        conflictScroll.hasHorizontalScroller = false
        conflictScroll.autohidesScrollers = true
        conflictScroll.documentView = conflictContent
        conflict.addSubview(conflictScroll)
        conflictTitle.font = .systemFont(ofSize: 16, weight: .semibold)
        conflictName.font = .systemFont(ofSize: 12)
        conflictName.toolTip = ""
        applyAll.title = label("应用于剩余冲突", "Apply to remaining conflicts")
        renameField.placeholderString = label("新文件名", "New file name")
        renameField.target = self
        renameField.action = #selector(saveRenamed)
        renameError.textColor = .systemRed
        renameError.font = .systemFont(ofSize: 11)
        renameRow.orientation = .vertical
        renameRow.spacing = 8
        normalRows.orientation = .vertical
        normalRows.spacing = 8
        for v in [conflictTitle, conflictName, applyAll, normalRows, renameRow] { conflictContent.addSubview(v) }
        configureConflictButtons()

        shotCard.material = .hudWindow
        shotCard.state = .active
        shotCard.wantsLayer = true
        shotCard.layer?.cornerRadius = 12
        shotCard.isHidden = true
        addSubview(shotCard)
        shotImage.imageScaling = .scaleProportionallyUpOrDown
        shotImage.onDrag = { [weak self] event in self?.beginShotDrag(event) }
        for (button, title, action) in [
            (shotCopy, label("复制", "Copy"), #selector(copyShot)),
            (shotSave, label("存储", "Save"), #selector(saveShot)),
            (shotClose, "×", #selector(closeShot))
        ] {
            button.title = title
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
            button.font = .systemFont(ofSize: 12)
        }
        for v in [shotImage, shotCopy, shotSave, shotClose] { shotCard.addSubview(v) }
    }

    private func makeButton(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.font = .systemFont(ofSize: 12)
        return button
    }

    private func configureConflictButtons() {
        let actions = NSStackView(views: [
            makeButton(label("跳过", "Skip"), #selector(skipConflict)),
            makeButton(label("重命名", "Rename"), #selector(beginRename)),
            makeButton(label("保留已有", "Keep existing"), #selector(keepConflict))
        ])
        actions.orientation = .horizontal
        actions.spacing = 4
        actions.distribution = .fillEqually
        let footer = NSStackView(views: [
            makeButton(label("停止", "Stop"), #selector(stopConflict)),
            makeButton(label("稍后在工作台处理", "Later in workspace"), #selector(laterConflict))
        ])
        footer.orientation = .horizontal
        footer.spacing = 4
        footer.distribution = .fillEqually
        normalRows.addArrangedSubview(actions)
        normalRows.addArrangedSubview(footer)
        let editActions = NSStackView(views: [
            makeButton(label("取消", "Cancel"), #selector(cancelRename)),
            makeButton(label("存储", "Save"), #selector(saveRenamed))
        ])
        editActions.orientation = .horizontal
        editActions.spacing = 4
        editActions.distribution = .fillEqually
        renameRow.addArrangedSubview(renameField)
        renameRow.addArrangedSubview(renameError)
        renameRow.addArrangedSubview(editActions)
        renameRow.isHidden = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height
        shade.frame = bounds
        let panelWidth = min(max(0, width - 20), 342)
        let panelHeight = min(max(0, height - 20), 218)
        conflict.frame = CGRect(x: (width - panelWidth) / 2, y: (height - panelHeight) / 2,
                                width: panelWidth, height: panelHeight)
        conflictScroll.frame = conflict.bounds
        let documentWidth = max(200, panelWidth)
        let documentHeight: CGFloat = documentWidth < 248 ? 300 : 218
        conflictContent.frame = CGRect(x: 0, y: 0, width: documentWidth, height: documentHeight)
        if let actions = normalRows.arrangedSubviews.first as? NSStackView,
           let footer = normalRows.arrangedSubviews.last as? NSStackView {
            let narrow = documentWidth < 248
            actions.orientation = narrow ? .vertical : .horizontal
            footer.orientation = narrow ? .vertical : .horizontal
        }
        let inset: CGFloat = 12
        conflictTitle.frame = CGRect(x: inset, y: documentHeight - 39, width: documentWidth - 2 * inset, height: 23)
        conflictName.frame = CGRect(x: inset, y: documentHeight - 61, width: documentWidth - 2 * inset, height: 19)
        applyAll.frame = CGRect(x: inset, y: documentHeight - 91, width: documentWidth - 2 * inset, height: 22)
        normalRows.frame = CGRect(x: inset, y: 14, width: documentWidth - 2 * inset,
                                  height: max(55, documentHeight - 110))
        renameRow.frame = CGRect(x: inset, y: 14, width: documentWidth - 2 * inset,
                                 height: max(65, documentHeight - 85))
        let hintWidth = min(340, max(0, width - 24))
        hint.frame = CGRect(x: (width - hintWidth) / 2, y: 15, width: hintWidth, height: 40)
        let feedbackWidth = min(hintWidth, ceil(feedback.intrinsicContentSize.width) + 28)
        let labelWidth = max(0, feedbackWidth - 24)
        let labelHeight = min(34, ceil(feedback.cell?.cellSize(forBounds:
            CGRect(x: 0, y: 0, width: labelWidth, height: 100)).height ?? 32))
        feedbackCard.frame = CGRect(x: (width - feedbackWidth) / 2, y: max(12, height - 100 - labelHeight),
                                    width: feedbackWidth, height: labelHeight + 16)
        feedback.frame = CGRect(x: 12, y: 8, width: labelWidth, height: labelHeight)
        zoneBackground.frame = CGRect(x: (width - hintWidth) / 2, y: 15, width: hintWidth, height: 82)
        let half = hintWidth / 2
        leftZone.frame = CGRect(x: 4, y: 8, width: half - 6, height: 66)
        rightZone.frame = CGRect(x: half + 2, y: 8, width: half - 6, height: 66)
        let cardWidth = min(178, max(120, width - 24))
        shotCard.frame = CGRect(x: max(12, width - cardWidth - 12), y: 12,
                                width: cardWidth, height: min(168, max(110, height - 24)))
        let cw = shotCard.bounds.width
        let ch = shotCard.bounds.height
        shotImage.frame = CGRect(x: 6, y: 38, width: cw - 12, height: max(45, ch - 44))
        shotCopy.frame = CGRect(x: 6, y: 7, width: (cw - 18) / 2, height: 26)
        shotSave.frame = CGRect(x: (cw + 6) / 2, y: 7, width: (cw - 18) / 2, height: 26)
        shotClose.frame = CGRect(x: cw - 25, y: ch - 25, width: 20, height: 20)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, !isDisposed else { return nil }
        if !conflict.isHidden { return super.hitTest(point) ?? self }
        if !shotCard.isHidden {
            let local = convert(point, from: superview)
            if shotCard.frame.contains(local) { return super.hitTest(point) }
        }
        return nil
    }

    private static let imageExtensions: Set<String> = [
        "png", "jpeg", "jpg", "heic", "heif", "gif", "webp", "bmp", "tif", "tiff", "dng", "avif"
    ]

    static func accepted(_ paths: [URL]) -> [URL] {
        guard !paths.isEmpty else { return [] }
        var seen = Set<String>()
        var result: [URL] = []
        for original in paths {
            guard original.isFileURL else { return [] }
            let path = original.standardizedFileURL.path
            var info = stat()
            guard lstat(path, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFREG || (info.st_mode & S_IFMT) == S_IFDIR else { return [] }
            if seen.insert(path).inserted { result.append(URL(fileURLWithPath: path)) }
        }
        return result
    }

    static func onlyImages(_ paths: [URL]) -> Bool {
        !paths.isEmpty && paths.allSatisfy { url in
            var info = stat()
            return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
                && imageExtensions.contains(url.pathExtension.lowercased())
        }
    }

    static func albumAt(_ x: CGFloat, width: CGFloat) -> Bool {
        x.isFinite && width.isFinite && width > 0 && x >= width / 2
    }

    private func fileURLs(_ sender: NSDraggingInfo) -> [URL] {
        (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                               options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    func dragEntered(_ sender: NSDraggingInfo) -> NSDragOperation { dragUpdated(sender) }

    func dragUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !isDisposed, onDrop != nil, conflictToken == nil else { return [] }
        let urls = fileURLs(sender)
        if urls != hoveredURLs {
            hoveredURLs = urls
            acceptedURLs = Self.accepted(urls)
        }
        dragging = true
        let valid = !acceptedURLs.isEmpty
        let images = valid && Self.onlyImages(acceptedURLs)
        hint.isHidden = images
        zoneBackground.isHidden = !images
        let position = convert(sender.draggingLocation, from: nil)
        transferIsGallery = images && Self.albumAt(position.x, width: bounds.width)
        if images {
            leftZone.stringValue = label("下载", "Downloads")
            rightZone.stringValue = label("ScreenMoor 相簿", "ScreenMoor album")
            leftZone.textColor = transferIsGallery ? .secondaryLabelColor : .controlAccentColor
            rightZone.textColor = transferIsGallery ? .controlAccentColor : .secondaryLabelColor
        } else {
            hint.stringValue = valid ? label("发送到手机下载目录", "Send to phone Downloads")
                                     : label("请选择本机文件或文件夹", "Choose a local file or folder")
            hint.textColor = valid ? .labelColor : .systemRed
        }
        needsLayout = true
        return valid ? .copy : []
    }

    func dragExited(_ sender: NSDraggingInfo) { clearDrag() }

    func performDrop(_ sender: NSDraggingInfo) -> Bool {
        guard !isDisposed, let onDrop else { clearDrag(); return false }
        let paths = Self.accepted(fileURLs(sender))
        let location = convert(sender.draggingLocation, from: nil)
        let gallery = Self.onlyImages(paths) && Self.albumAt(location.x, width: bounds.width)
        clearDrag()
        guard !paths.isEmpty else { showFeedback(label("无法使用这些文件", "These files cannot be used")); return false }
        onDrop(paths, gallery)
        showFeedback(gallery ? label("已添加到发送队列", "Queued for album transfer")
                             : label("已添加到发送队列", "Queued for transfer"))
        return true
    }

    private func clearDrag() {
        dragging = false
        hoveredURLs = []
        acceptedURLs = []
        hint.isHidden = true
        zoneBackground.isHidden = true
    }

    func showCompatibility() {
        showFeedback(label("兼容模式 · 画面更新较慢，松手后执行拖动", "Compatibility mode · Slower updates\nDrags take effect on release"))
    }

    func showFeedback(_ text: String) {
        guard !isDisposed, !text.isEmpty else { return }
        feedbackExpiry?.invalidate()
        feedback.stringValue = text
        feedbackCard.isHidden = false
        needsLayout = true
        feedbackExpiry = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.feedbackCard.isHidden = true }
        }
    }

    func showConflict(token: Int64, name: String, multiple: Bool) {
        guard !isDisposed else { return }
        clearConflictInternal()
        conflictToken = token
        conflictOriginalName = name
        conflictName.stringValue = name
        conflictName.toolTip = name
        conflictTitle.stringValue = label("发现同名文件", "A file already exists")
        applyAll.state = .off
        applyAll.isHidden = !multiple
        normalRows.isHidden = false
        renameRow.isHidden = true
        shade.isHidden = false
        conflict.isHidden = false
        clearDrag()
        needsLayout = true
    }

    func clearConflict(token: Int64) {
        guard conflictToken == token else { return }
        clearConflictInternal()
    }

    private func clearConflictInternal() {
        conflictToken = nil
        shade.isHidden = true
        conflict.isHidden = true
        renameRow.isHidden = true
        normalRows.isHidden = false
        window?.makeFirstResponder(nil)
    }

    private func answer(_ decision: String, all: Bool) {
        guard let token = conflictToken else { return }
        clearConflictInternal()
        onConflictDecision?(token, decision, all)
    }

    @objc private func skipConflict() { answer("skip", all: applyAll.state == .on) }
    @objc private func keepConflict() { answer("keep", all: applyAll.state == .on) }
    @objc private func stopConflict() { answer("stop", all: false) }
    @objc private func laterConflict() {
        clearConflictInternal()
        showFeedback(label("请在工作台继续处理", "Continue in the workspace"))
    }
    @objc private func beginRename() {
        guard conflictToken != nil else { return }
        let name = conflictOriginalName
        let lastDot = name.lastIndex(of: ".")
        let suffix = lastDot.map { String(name[$0...]) } ?? ""
        let stem = lastDot.map { String(name[..<$0]) } ?? name
        renameField.stringValue = "\(stem) 2\(suffix)"
        renameError.stringValue = ""
        normalRows.isHidden = true
        renameRow.isHidden = false
        window?.makeFirstResponder(renameField)
        renameField.selectText(nil)
    }
    @objc private func cancelRename() {
        renameRow.isHidden = true
        normalRows.isHidden = false
        window?.makeFirstResponder(nil)
    }
    @objc private func saveRenamed() {
        let name = renameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != conflictOriginalName, Self.validName(name) else {
            renameError.stringValue = label("请输入有效的新文件名", "Enter a valid new file name")
            return
        }
        answer("name:" + name, all: false)
    }

    static func validName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !name.hasPrefix(".") && name.lengthOfBytes(using: .utf8) <= 255
            && !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            && !name.contains("/") && !name.contains("\\") && !name.contains(":")
    }

    func showScreenshot(_ url: URL) {
        guard !isDisposed, url.isFileURL, let image = NSImage(contentsOf: url) else { return }
        closeShot()
        shotURL = url
        shotImage.image = image
        shotCard.isHidden = false
        needsLayout = true
        scheduleShotExpiry()
    }

    func clearScreenshot() { closeShot() }

    private func scheduleShotExpiry() {
        expiry?.invalidate()
        expiry = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeShot() }
        }
    }

    @objc private func copyShot() {
        guard let url = shotURL,
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= 64 * 1024 * 1024,
              let bytes = try? Data(contentsOf: url) else {
            showFeedback(label("复制失败", "Copy failed")); return
        }
        expiry?.invalidate()
        let board = NSPasteboard.general
        board.clearContents()
        if board.setData(bytes, forType: .png) {
            showFeedback(label("已复制", "Copied"))
            closeShot()
        } else {
            showFeedback(label("复制失败", "Copy failed"))
            scheduleShotExpiry()
        }
    }

    @objc private func saveShot() {
        guard let url = shotURL, let window else { return }
        expiry?.invalidate()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        panel.allowedContentTypes = [.png]
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                if response == .OK, let destination = panel.url {
                    do {
                        if destination.standardizedFileURL != url.standardizedFileURL {
                            try FileManager.default.copyItem(at: url, to: destination)
                        }
                        self.showFeedback(self.label("已存储", "Saved"))
                        self.closeShot()
                    } catch {
                        self.showFeedback(self.label("存储失败", "Save failed"))
                        self.scheduleShotExpiry()
                    }
                } else if self.shotURL != nil { self.scheduleShotExpiry() }
            }
        }
    }

    @objc private func closeShot() {
        expiry?.invalidate()
        expiry = nil
        shotImage.image = nil
        shotCard.isHidden = true
        if let url = shotURL, Self.isOwnedShot(url) { try? FileManager.default.removeItem(at: url) }
        shotURL = nil
    }

    private static func isOwnedShot(_ url: URL) -> Bool {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScreenMoor-Mirror", isDirectory: true).standardizedFileURL
        return url.standardizedFileURL.deletingLastPathComponent() == directory
            && url.pathExtension.lowercased() == "png"
    }

    private func beginShotDrag(_ event: NSEvent) {
        guard let url = shotURL, FileManager.default.fileExists(atPath: url.path) else { return }
        expiry?.invalidate()
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(shotImage.bounds, contents: shotImage.image)
        let session = shotImage.beginDraggingSession(with: [item], event: event, source: shotImage)
        session.animatesToStartingPositionsOnCancelOrFail = true
        scheduleShotExpiry()
    }

    func dispose() {
        guard !isDisposed else { return }
        isDisposed = true
        expiry?.invalidate()
        feedbackExpiry?.invalidate()
        closeShot()
        clearConflictInternal()
        clearDrag()
        onDrop = nil
        onConflictDecision = nil
        removeFromSuperview()
    }
}

@MainActor private final class NativeShotImageView: NSImageView, NSDraggingSource {
    var onDrag: ((NSEvent) -> Void)?
    override func mouseDragged(with event: NSEvent) { onDrag?(event) }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
}
