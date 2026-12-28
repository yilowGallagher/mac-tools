import AppKit
import ScreenCaptureKit

// 截圖存放位置：與 App 同一層的「截圖收藏」資料夾
let folder = Bundle.main.bundleURL.deletingLastPathComponent()
    .appendingPathComponent("截圖收藏", isDirectory: true)

// 選取範圍用的半透明遮罩
final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class SelectionView: NSView {
    var onDone: ((NSRect?) -> Void)?   // 回傳視窗內座標；nil 表示取消
    private var start: NSPoint?
    private var selection = NSRect.zero

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.3).setFill()
        bounds.fill()
        guard !selection.isEmpty else { return }
        NSColor.white.withAlphaComponent(0.01).setFill()
        selection.fill(using: .copy)
        NSColor.controlAccentColor.setStroke()
        let path = NSBezierPath(rect: selection)
        path.lineWidth = 2
        path.stroke()
    }

    override func mouseDown(with e: NSEvent) {
        start = convert(e.locationInWindow, from: nil)
    }
    override func mouseDragged(with e: NSEvent) {
        guard let s = start else { return }
        let p = convert(e.locationInWindow, from: nil)
        selection = NSRect(x: min(s.x, p.x), y: min(s.y, p.y),
                           width: abs(p.x - s.x), height: abs(p.y - s.y)).intersection(bounds)
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        // 太小視為誤點，讓使用者重新拖曳
        if selection.width >= 10 && selection.height >= 10 {
            onDone?(selection)
        } else {
            selection = .zero
            needsDisplay = true
        }
    }
    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 { onDone?(nil) }  // Esc
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate,
                         SCStreamDelegate, SCRecordingOutputDelegate {
    enum RecordState { case idle, starting, recording, stopping }
    var recordState = RecordState.idle
    var stream: SCStream?
    var recordingOutput: SCRecordingOutput?
    var recordingFile: URL?
    var recordTimer: Timer?
    var quitAfterRecording = false
    var recordButton: NSButton!
    let regionOnly = NSButton(checkboxWithTitle: "錄影只錄選取範圍", target: nil, action: nil)
    var afterSelection: (() -> Void)?

    var panel: NSPanel!
    var overlays: [OverlayPanel] = []
    let regionKey = "savedRegion"
    let status = NSTextField(labelWithString: "準備好了")

    func applicationDidFinishLaunching(_ n: Notification) {
        func button(_ title: String, _ symbol: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            b.imagePosition = .imageLeading
            b.controlSize = .large
            return b
        }
        recordButton = button("錄影", "record.circle", #selector(toggleRecording))
        let row = NSStackView(views: [
            button("截圖", "camera.viewfinder", #selector(captureArea)),
            button("重選範圍", "crop", #selector(selectArea)),
            button("全螢幕", "camera", #selector(captureScreen)),
            recordButton,
            button("資料夾", "folder", #selector(openFolder)),
        ])
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 11)
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [row, regionOnly, status])
        stack.orientation = .vertical
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 10, right: 14)

        panel = NSPanel(contentRect: .zero,
                        styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        if savedRegion == nil { status.stringValue = "第一次按「截圖」時選範圍，之後會記住" }
        panel.title = "截圖小工具"
        panel.contentView = stack
        panel.setContentSize(NSSize(width: stack.fittingSize.width + 32, height: stack.fittingSize.height))
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        if let f = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: f.maxX - panel.frame.width - 20,
                                         y: f.maxY - panel.frame.height - 20))
        }
        panel.orderFrontRegardless()
    }

    func windowWillClose(_ n: Notification) { NSApp.terminate(nil) }

    func makeFolder() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    @objc func openFolder() {
        makeFolder()
        NSWorkspace.shared.open(folder)
    }

    // 記住的範圍（全域座標，左下角為原點）；關掉工具後仍保留
    var savedRegion: NSRect? {
        guard let t = UserDefaults.standard.string(forKey: regionKey) else { return nil }
        let r = NSRectFromString(t)
        return NSScreen.screens.contains { $0.frame.contains(r) } && !r.isEmpty ? r : nil
    }

    // 有記住的範圍就直接截，沒有就先選
    @objc func captureArea() {
        guard let r = savedRegion else {
            beginSelection { [weak self] in self?.captureArea() }
            return
        }
        // screencapture 以主螢幕左上角為原點
        let top = NSScreen.screens[0].frame.maxY
        capture(["-R\(Int(r.minX)),\(Int(top - r.maxY)),\(Int(r.width)),\(Int(r.height))"])
    }

    @objc func selectArea() {
        beginSelection { [weak self] in self?.captureArea() }
    }

    func beginSelection(then action: @escaping () -> Void) {
        guard overlays.isEmpty else { return }
        afterSelection = action
        panel.orderOut(nil)
        for screen in NSScreen.screens {
            let w = OverlayPanel(contentRect: screen.frame,
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            w.setFrame(screen.frame, display: false)
            w.isReleasedWhenClosed = false
            w.level = .screenSaver
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hidesOnDeactivate = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let v = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            v.onDone = { [weak self, weak w] rect in
                guard let self = self, let w = w else { return }
                let region = rect.map { w.convertToScreen($0).integral.intersection(w.frame) }
                DispatchQueue.main.async { self.finishSelection(region) }
            }
            w.contentView = v
            w.makeFirstResponder(v)
            w.orderFrontRegardless()
            overlays.append(w)
        }
        let mouse = NSEvent.mouseLocation
        (overlays.first { $0.frame.contains(mouse) } ?? overlays.first)?.makeKey()
    }

    func finishSelection(_ region: NSRect?) {
        overlays.forEach { $0.close() }
        overlays = []
        let action = afterSelection
        afterSelection = nil
        if let region = region {
            UserDefaults.standard.set(NSStringFromRect(region), forKey: regionKey)
            action?()
        } else {
            status.stringValue = "已取消選取"
            panel.orderFrontRegardless()
        }
    }

    @objc func captureScreen() { capture(["-m"]) }

    func hasPermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        CGRequestScreenCaptureAccess()
        panel.orderFrontRegardless()
        status.stringValue = "請先允許「螢幕錄製」，再重開工具"
        return false
    }

    func newFile(_ prefix: String, _ ext: String) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"
        return folder.appendingPathComponent("\(prefix)_\(f.string(from: Date())).\(ext)")
    }

    // MARK: 錄影（畫面＋電腦聲音，不含麥克風）

    @objc func toggleRecording() {
        switch recordState {
        case .idle:
            guard hasPermission() else { return }
            if regionOnly.state == .on && savedRegion == nil {
                beginSelection { [weak self] in
                    self?.panel.orderFrontRegardless()
                    self?.startRecording()
                }
            } else {
                startRecording()
            }
        case .recording: stopRecording()
        case .starting, .stopping: break
        }
    }

    func startRecording() {
        let region = regionOnly.state == .on ? savedRegion : nil
        let screen = NSScreen.screens.first { s in region.map { s.frame.contains($0) } ?? false }
            ?? NSScreen.screens[0]
        let scale = screen.backingScaleFactor
        let screenFrame = screen.frame
        let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        makeFolder()
        let file = newFile("錄影", "mp4")
        recordState = .starting
        recordButton.isEnabled = false
        status.stringValue = "準備錄影…"

        Task { @MainActor in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(
                    false, onScreenWindowsOnly: false)
                guard let display = content.displays.first(where: { $0.displayID == id })
                        ?? content.displays.first else {
                    throw CocoaError(.featureUnsupported)
                }
                // 不把小工具自己錄進去
                let me = content.applications.filter { $0.processID == getpid() }
                let filter = SCContentFilter(display: display, excludingApplications: me,
                                             exceptingWindows: [])
                let config = SCStreamConfiguration()
                var size = screenFrame.size
                if let r = region {
                    config.sourceRect = CGRect(x: r.minX - screenFrame.minX,
                                               y: screenFrame.maxY - r.maxY,
                                               width: r.width, height: r.height)
                    size = r.size
                }
                // 長邊最多 3840，並取偶數，確保影片格式相容
                let k = min(scale, 3840 / max(size.width, size.height))
                config.width = max(2, Int(size.width * k) / 2 * 2)
                config.height = max(2, Int(size.height * k) / 2 * 2)
                config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                config.showsCursor = true
                config.capturesAudio = true
                config.excludesCurrentProcessAudio = true

                let out = SCRecordingOutputConfiguration()
                out.outputURL = file
                out.outputFileType = .mp4
                out.videoCodecType = .h264
                let output = SCRecordingOutput(configuration: out, delegate: self)
                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                try stream.addRecordingOutput(output)
                self.stream = stream
                self.recordingOutput = output
                self.recordingFile = file
                try await stream.startCapture()
                guard self.recordState == .starting else { return }
                self.recordState = .recording
                self.recordButton.isEnabled = true
                self.recordButton.title = "停止"
                self.recordButton.image = NSImage(systemSymbolName: "stop.circle.fill",
                                                  accessibilityDescription: nil)
                self.recordButton.contentTintColor = .systemRed
                self.showElapsed(since: Date())
                if self.quitAfterRecording { self.stopRecording() }
            } catch {
                self.endRecording("無法錄影：\(error.localizedDescription)")
            }
        }
    }

    func showElapsed(since begin: Date) {
        let update = { [weak self] in
            let t = Int(Date().timeIntervalSince(begin))
            self?.status.stringValue = String(format: "● 錄影中 %02d:%02d", t / 60, t % 60)
        }
        update()
        recordTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in update() }
    }

    func stopRecording() {
        guard recordState == .recording, let stream = stream else { return }
        recordState = .stopping
        recordTimer?.invalidate()
        recordButton.isEnabled = false
        status.stringValue = "正在儲存影片…"
        Task { @MainActor in
            do { try await stream.stopCapture() } catch {
                self.endRecording("錄影中斷：\(error.localizedDescription)")
            }
        }
    }

    func endRecording(_ message: String) {
        guard recordState != .idle else { return }
        recordState = .idle
        recordTimer?.invalidate()
        recordTimer = nil
        stream = nil
        recordingOutput = nil
        recordButton.isEnabled = true
        recordButton.title = "錄影"
        recordButton.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)
        recordButton.contentTintColor = nil
        status.stringValue = message
        if quitAfterRecording { NSApp.reply(toApplicationShouldTerminate: true) }
    }

    func recordingOutputDidFinishRecording(_ output: SCRecordingOutput) {
        DispatchQueue.main.async {
            self.endRecording("已儲存 \(self.recordingFile?.lastPathComponent ?? "")")
        }
    }
    func recordingOutput(_ output: SCRecordingOutput, didFailWithError error: Error) {
        DispatchQueue.main.async { self.endRecording("錄影失敗：\(error.localizedDescription)") }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { self.endRecording("錄影中斷：\(error.localizedDescription)") }
    }

    // 錄影中關閉工具：先把影片存好再結束
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if recordState == .idle { return .terminateNow }
        quitAfterRecording = true
        stopRecording()
        return .terminateLater
    }

    func capture(_ options: [String]) {
        guard hasPermission() else { return }
        makeFolder()
        let file = newFile("截圖", "png")

        panel.orderOut(nil)  // 先藏起來，避免被拍進去
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = options + [file.path]
            p.terminationHandler = { _ in
                DispatchQueue.main.async {
                    let ok = FileManager.default.fileExists(atPath: file.path)
                    self.status.stringValue = ok ? "已儲存 \(file.lastPathComponent)" : "沒有截到圖，請再試一次"
                    self.panel.orderFrontRegardless()
                }
            }
            do { try p.run() } catch {
                self.status.stringValue = "截圖失敗"
                self.panel.orderFrontRegardless()
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
