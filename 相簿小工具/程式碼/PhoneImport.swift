import AppKit
import ImageCaptureCore
import UniformTypeIdentifiers

// 用線從 iPhone 把照片複製進來。只會複製，不會更動或刪除手機裡的照片。

struct PhoneItem {
    let id: Int
    let name: String
    let size: Int64
    let date: Date?
}

/// 照片來源。平常是 iPhone，測試時可以換成假的。
protocol PhoneSource: AnyObject {
    var onChange: (() -> Void)? { get set }
    var status: String { get }     // 還沒有照片時要告訴使用者的話
    var items: [PhoneItem] { get }
    func start()
    func stop()
    func thumbnail(_ item: PhoneItem, done: @escaping (NSImage?) -> Void)
    func copy(_ item: PhoneItem, to url: URL, done: @escaping (Error?) -> Void)
}

final class CablePhone: NSObject, PhoneSource, ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    var onChange: (() -> Void)?
    private(set) var status = "用傳輸線把 iPhone 接上 Mac，\n解鎖手機，並在手機上按「信任」。" { didSet { onChange?() } }
    private(set) var items: [PhoneItem] = []
    private var files: [ICCameraFile] = []
    private let browser = ICDeviceBrowser()
    private var camera: ICCameraDevice?

    func start() {
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
        browser.start()
    }

    func stop() {
        onChange = nil
        browser.stop()
        camera?.requestCloseSession()
        camera = nil
    }

    private func reload() {
        let all = (camera?.mediaFiles ?? []).compactMap { $0 as? ICCameraFile }
        files = all.filter { file in
            // 只要這個 App 看得了的圖片，影片先略過
            file.name.map { Library.isImage(URL(fileURLWithPath: "/" + $0)) } ?? false
        }
        items = files.enumerated().map { i, f in
            PhoneItem(id: i, name: f.name ?? "照片", size: Int64(f.fileSize), date: f.exifCreationDate ?? f.creationDate)
        }
        onChange?()
    }

    func thumbnail(_ item: PhoneItem, done: @escaping (NSImage?) -> Void) {
        guard files.indices.contains(item.id) else { return done(nil) }
        files[item.id].requestThumbnailData(options: [.imageSourceThumbnailMaxPixelSize: 260]) { data, _ in
            DispatchQueue.main.async { done(data.flatMap { NSImage(data: $0) }) }
        }
    }

    func copy(_ item: PhoneItem, to url: URL, done: @escaping (Error?) -> Void) {
        guard files.indices.contains(item.id) else { return done(VaultError("手機已經拔掉。")) }
        _ = files[item.id].requestDownload(options: [
            .downloadsDirectoryURL: url.deletingLastPathComponent(), .saveAsFilename: url.lastPathComponent,
        ]) { _, error in DispatchQueue.main.async { done(error) } }
    }

    // MARK: 裝置

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard camera == nil, let found = device as? ICCameraDevice else { return }
        camera = found
        found.delegate = self
        status = "找到「\(found.name ?? "iPhone")」，正在讀取照片…\n如果等很久，請解鎖手機並按「信任」。"
        found.requestOpenSession()
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) { gone(device) }
    func didRemove(_ device: ICDevice) { gone(device) }
    private func gone(_ device: ICDevice) {
        guard device === camera else { return }
        camera = nil
        files = []
        items = []
        status = "手機已經拔掉了，重新接上就能繼續。"
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        if error != nil { status = "還讀不到手機。請解鎖並按「信任」，再重新插一次線。" }
    }
    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {}
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        reload()
        if items.isEmpty { status = "這支手機裡沒有讀到照片。\n如果開了 iCloud「最佳化儲存空間」，沒有下載在手機裡的原圖不會出現。" }
    }
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) { status = "手機已解鎖，正在讀取照片…" }
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) { if items.isEmpty { status = "手機鎖著，請先解鎖。" } }
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
}

// MARK: - 選照片的視窗

private final class PhoneCell: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("phone")
    var token = -1
    private let picture = NSImageView()
    private let mark = NSImageView()

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 8
        view.layer?.backgroundColor = NSColor(hex: 0xECEDF1).cgColor
        view.layer?.borderColor = Look.accent.cgColor
        picture.imageScaling = .scaleProportionallyUpOrDown
        mark.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "已選取")
        mark.symbolConfiguration = NSImage.SymbolConfiguration(paletteColors: [.white, Look.accent]).applying(.init(pointSize: 20, weight: .semibold))
        for v in [picture, mark] { view.addSubview(v) }
        picture.frame = NSRect(x: 5, y: 5, width: 110, height: 110)
        mark.frame = NSRect(x: 90, y: 4, width: 26, height: 26)
        mark.isHidden = true
    }
    override var isSelected: Bool {
        didSet {
            mark.isHidden = !isSelected
            view.layer?.borderWidth = isSelected ? 3 : 0
        }
    }
    func show(_ image: NSImage?) { picture.image = image }
}

/// 點一下就選取，再點一下取消，不用按住 ⌘。
private final class TapToSelect: NSCollectionView {
    override func mouseDown(with event: NSEvent) {
        guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return super.mouseDown(with: event) }
        if selectionIndexPaths.contains(path) { deselectItems(at: [path]) } else { selectItems(at: [path], scrollPosition: []) }
        delegate?.collectionView?(self, didSelectItemsAt: [path])
    }
}

final class PhoneImportWindow: NSWindow, NSCollectionViewDataSource, NSCollectionViewDelegate {
    /// 結束時回報放進哪個資料夾；沒有匯入任何東西則是 nil
    var onDone: ((URL?) -> Void)?

    private let source: PhoneSource
    private let home: URL
    private let albums: [URL]
    private var shown: [PhoneItem] = []
    private var chosen = Set<Int>()
    private var images: [Int: NSImage] = [:]
    private var stopped = false
    private(set) var isCopying = false

    let note = NSTextField(wrappingLabelWithString: "")
    let month = NSPopUpButton()
    let album = NSPopUpButton()
    let all = NSButton(title: "全選", target: nil, action: nil)
    let go = NSButton(title: "傳進來", target: nil, action: nil)
    let cancel = NSButton(title: "取消", target: nil, action: nil)
    let summary = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private let scroll = NSScrollView()
    private let grid = TapToSelect()

    private static let monthName: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_TW")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy年M月"
        return f
    }()

    init(source: PhoneSource, home: URL, albums: [URL]) {
        self.source = source
        self.home = home
        self.albums = albums
        super.init(contentRect: NSRect(x: 0, y: 0, width: 780, height: 580), styleMask: [.titled], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        build()
        source.onChange = { [weak self] in self?.refresh() }
        refresh()
        source.start()
    }

    private func build() {
        let content = contentView!
        let title = NSTextField(labelWithString: "從 iPhone 傳照片")
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        note.alignment = .center
        note.font = .systemFont(ofSize: 15)
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 120, height: 120)
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 8
        grid.collectionViewLayout = layout
        grid.dataSource = self
        grid.delegate = self
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.backgroundColors = [.clear]
        grid.register(PhoneCell.self, forItemWithIdentifier: PhoneCell.id)
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        bar.isIndeterminate = false
        bar.isHidden = true

        month.target = self; month.action = #selector(changeMonth)
        all.target = self; all.action = #selector(toggleAll)
        go.target = self; go.action = #selector(copyChosen)
        go.keyEquivalent = "\r"
        cancel.target = self; cancel.action = #selector(close(_:))
        cancel.keyEquivalent = "\u{1b}"

        let day = Library.format("yyyy.MM.dd").string(from: Date())
        album.addItem(withTitle: "新相本「iPhone \(day)」")
        album.lastItem?.representedObject = home.appendingPathComponent("iPhone \(day)")
        for url in albums {
            // 用 NSMenuItem，同名的相本才不會被合併
            let item = NSMenuItem(title: FileManager.default.displayName(atPath: url.path), action: nil, keyEquivalent: "")
            item.representedObject = url
            album.menu?.addItem(item)
        }
        album.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true

        let top = NSStackView(views: [title, NSView(), month, all])
        let bottom = NSStackView(views: [summary, NSView(), NSTextField(labelWithString: "放進"), album, cancel, go])
        for v in [top, scroll, note, bar, bottom] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
            v.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20).isActive = true
            v.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20).isActive = true
        }
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: 780),
            content.heightAnchor.constraint(equalToConstant: 580),
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 12),
            scroll.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -8),
            note.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            bar.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -8),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
        ])
    }

    private func monthOf(_ item: PhoneItem) -> String { item.date.map(Self.monthName.string) ?? "沒有日期" }
    private var sorted: [PhoneItem] { source.items.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) } }

    private func refresh() {
        guard !isCopying else { return }
        images = [:]
        chosen = []
        var counts: [(String, Int)] = []
        for item in sorted {
            let name = monthOf(item)
            if counts.last?.0 == name { counts[counts.count - 1].1 += 1 } else { counts.append((name, 1)) }
        }
        month.removeAllItems()
        month.addItem(withTitle: "全部照片（\(source.items.count)）")
        for (name, n) in counts {
            month.addItem(withTitle: "\(name)（\(n)）")
            month.lastItem?.representedObject = name
        }
        changeMonth()
    }

    @objc func changeMonth() {
        let wanted = month.selectedItem?.representedObject as? String
        shown = sorted.filter { wanted == nil || monthOf($0) == wanted }
        grid.reloadData()
        grid.selectionIndexPaths = Set(shown.indices.filter { chosen.contains(shown[$0].id) }.map { IndexPath(item: $0, section: 0) })
        note.stringValue = source.status
        note.isHidden = !source.items.isEmpty
        count()
    }

    @objc func toggleAll() {
        let ids = Set(shown.map(\.id))
        if ids.isSubset(of: chosen) { chosen.subtract(ids) } else { chosen.formUnion(ids) }
        changeMonth()
    }

    private func count() {
        summary.stringValue = source.items.isEmpty ? "" : "選了 \(chosen.count) 張"
        go.isEnabled = !chosen.isEmpty && !isCopying
        all.isEnabled = !shown.isEmpty && !isCopying
        month.isEnabled = !source.items.isEmpty && !isCopying
        album.isEnabled = !isCopying
        all.title = !shown.isEmpty && Set(shown.map(\.id)).isSubset(of: chosen) ? "全部不選" : "全選"
    }

    // MARK: 複製

    @objc func copyChosen() {
        guard !isCopying, let folder = album.selectedItem?.representedObject as? URL else { return }
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            summary.stringValue = "無法建立相本：\(error.localizedDescription)"
            return
        }
        isCopying = true
        bar.isHidden = false
        bar.maxValue = Double(chosen.count)
        bar.doubleValue = 0
        count()
        next(sorted.filter { chosen.contains($0.id) }, folder, done: 0, skipped: 0, failed: 0)
    }

    private func next(_ rest: [PhoneItem], _ folder: URL, done: Int, skipped: Int, failed: Int) {
        guard let item = rest.first, !stopped else {
            return finish(folder, done: done, skipped: skipped, failed: failed, left: rest.count)
        }
        summary.stringValue = "正在傳 \(done + skipped + failed + 1) / \(Int(bar.maxValue))"
        let remaining = Array(rest.dropFirst())
        if alreadyThere(item, folder) { // 之前傳過的就不重複
            bar.increment(by: 1)
            return DispatchQueue.main.async { self.next(remaining, folder, done: done, skipped: skipped + 1, failed: failed) }
        }
        let target = Library.freeURL(for: item.name, in: folder)
        source.copy(item, to: target) { [weak self] error in
            guard let self else { return }
            let ok = error == nil && FileManager.default.fileExists(atPath: target.path)
            if !ok { try? FileManager.default.removeItem(at: target) } // 只傳到一半的檔案，不留
            self.bar.increment(by: 1)
            self.next(remaining, folder, done: done + (ok ? 1 : 0), skipped: skipped, failed: failed + (ok ? 0 : 1))
        }
    }

    /// 同名（或因撞名被加上編號）而且大小一樣，就是傳過的同一張
    private func alreadyThere(_ item: PhoneItem, _ folder: URL) -> Bool {
        let name = item.name as NSString
        let base = name.deletingPathExtension, ext = name.pathExtension
        var n = 1
        while true {
            let url = folder.appendingPathComponent(n == 1 ? item.name : "\(base) \(n).\(ext)")
            guard let info = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
            if (info[.size] as? Int64) == item.size { return true }
            n += 1
        }
    }

    private func finish(_ folder: URL, done: Int, skipped: Int, failed: Int, left: Int) {
        var text = "傳好 \(done) 張"
        if skipped > 0 { text += "，\(skipped) 張之前傳過了" }
        if failed > 0 { text += "，\(failed) 張失敗" }
        if left > 0 { text += "，還有 \(left) 張沒傳" }
        isCopying = false
        end(done + skipped > 0 ? folder : nil, message: text)
    }

    @objc private func close(_ sender: Any?) {
        if isCopying { // 等手上這張傳完再停，不留下半張圖
            stopped = true
            cancel.isEnabled = false
        } else { end(nil, message: nil) }
    }

    private(set) var message: String?
    private func end(_ folder: URL?, message: String?) {
        self.message = message
        source.stop()
        sheetParent?.endSheet(self)
        onDone?(folder)
    }

    // MARK: 清單

    func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { shown.count }
    func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let cell = view.makeItem(withIdentifier: PhoneCell.id, for: path) as! PhoneCell
        let item = shown[path.item]
        cell.token = item.id
        cell.view.toolTip = item.name
        cell.show(images[item.id])
        if images[item.id] == nil {
            source.thumbnail(item) { [weak self, weak cell] image in
                self?.images[item.id] = image
                if cell?.token == item.id { cell?.show(image) }
            }
        }
        return cell
    }
    func collectionView(_ view: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) {
        guard !isCopying else { return }
        let visible = Set(shown.map(\.id))
        chosen = chosen.subtracting(visible).union(view.selectionIndexPaths.map { shown[$0.item].id })
        count()
    }
}

extension AppDelegate {
    @objc func importFromPhone() { importPhotos(from: CablePhone()) }

    func importPhotos(from source: PhoneSource) {
        guard window.attachedSheet == nil else { return }
        let sheet = PhoneImportWindow(source: source, home: homeRoot.plain, albums: shelf)
        sheet.onDone = { [weak self, weak sheet] folder in
            guard let self else { return }
            if let folder { self.openAlbum(folder.plain) }
            if let text = sheet?.message { self.say(text) }
        }
        window.beginSheet(sheet)
    }
}
