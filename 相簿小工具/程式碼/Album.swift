import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - 圖片清單

struct Photo: Hashable {
    let url: URL
    let modified: Date?
    let name: String // 隱藏資料夾裡的檔名是加密的，所以另外記

    init(_ url: URL, name: String? = nil) {
        // 重新建立 URL，避免讀到快取住的舊修改時間
        let fresh = url.plain
        self.url = fresh
        self.name = name ?? fresh.lastPathComponent
        modified = try? fresh.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}

extension URL {
    /// 統一寫法（結尾沒有斜線），才能直接比較兩個路徑。
    var plain: URL { URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL }
}

enum Library {
    private static let readable = Set((CGImageSourceCopyTypeIdentifiers() as? [String]) ?? [])

    static func isImage(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) && readable.contains(type.identifier)
    }

    static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    /// 資料夾第一層的所有圖片，順序和 Finder「依名稱」相同。
    static func photos(in folder: URL) throws -> [Photo] { try images(folder).map { Photo($0) } }

    static func fileNumber(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? Int
    }

    static func imageURLs(in folder: URL) -> [URL] { (try? images(folder)) ?? [] }

    private static func images(_ folder: URL) throws -> [URL] {
        try FileManager.default
            .contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter(isImage)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// 拖進視窗的東西裡，我們打得開的那些
    static func dropped(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { isFolder($0) || isImage($0) }
    }

    /// 資料夾底下的分類（子資料夾）。
    static func subfolders(of folder: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey]
        let all = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        return all.filter {
            let v = try? $0.resourceValues(forKeys: keys)
            return v?.isDirectory == true && v?.isPackage != true
        }
        .map { $0.plain }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// 同名檔案已存在時改成「名稱 2.jpg」，絕不覆蓋。
    static func freeURL(for name: String, in folder: URL) -> URL {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var url = folder.appendingPathComponent(name), n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return url.plain
    }

    /// 讀取隱藏資料夾裡的圖和建立時間：只解密到記憶體，不會在硬碟留下暫存檔。
    static var openHidden: ((URL) -> (Data, Date?)?)?

    struct Picture { let image: CGImage; let taken: String }

    static func decode(_ url: URL, maxPixel: Int) -> Picture? {
        let source: CGImageSource?, fileDate: Date?
        if url.pathExtension == Vault.ext {
            guard let (data, date) = openHidden?(url) else { return nil }
            source = CGImageSourceCreateWithData(data as CFData, nil)
            fileDate = date
        } else {
            source = CGImageSourceCreateWithURL(url as CFURL, nil)
            let v = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            fileDate = earliest(v?.creationDate, v?.contentModificationDate)
        }
        guard let source, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, // 套用手機照片的旋轉方向
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary) else { return nil }
        let date = shotDate(source) ?? fileDate
        return Picture(image: image, taken: date.map { format("yyyy.MM.dd  HH:mm").string(from: $0) } ?? "")
    }

    /// 檔案複製或下載後，建立時間可能比修改時間晚，取早的那個比較接近原本的時間。
    static func earliest(_ dates: Date?...) -> Date? { dates.compactMap { $0 }.min() }

    /// 相機或手機寫在照片裡的拍攝時間
    private static func shotDate(_ source: CGImageSource) -> Date? {
        let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let exif = all?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let text = (exif?[kCGImagePropertyExifDateTimeOriginal] ?? exif?[kCGImagePropertyExifDateTimeDigitized]) as? String
        return text.flatMap { format("yyyy:MM:dd HH:mm:ss").date(from: $0) }
    }

    static func format(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = pattern
        return f
    }
}

// MARK: - 翻頁畫面

final class PagerView: NSView {
    private(set) var photos: [Photo] = []
    private(set) var index = 0              // 目前（或正要滑到）的那一張
    private(set) var position: CGFloat = 0  // 畫面實際位置，以「頁」為單位
    private(set) var zoom: CGFloat = 1
    private var pan = CGPoint.zero

    var onChange: (() -> Void)?
    var onDrop: (([URL]) -> Void)?
    var onBack: (() -> Void)? // Esc 回到所有相片

    // 長按（或直接拖）圖片，把它拿起來
    enum Lift { case began(Photo, NSImage), moved, ended, cancelled }
    var onLift: ((Lift, CGPoint) -> Void)?
    private(set) var lifted: Photo?
    private var pressTimer: Timer?
    private var pressPoint: CGPoint?

    private let book = BookLayer()
    private var layers: [Int: PageLayer] = [:]
    private var images: [Photo: CGImage] = [:]
    private var times: [Photo: String] = [:]
    private var failed: Set<Photo> = []
    private var loading: [Photo: Operation] = [:]
    private var fullImage: (photo: Photo, image: CGImage)?
    private var fullLoading: Photo?
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .userInitiated
        return q
    }()

    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0

    private enum Axis { case undecided, horizontal, vertical }
    private var swiping = false
    private var axis = Axis.undecided
    private var swipe = CGPoint.zero
    private var velocity: CGFloat = 0
    private var lastSwipeTime: TimeInterval = 0
    private var lastWheelTime: TimeInterval = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.insertSublayer(book, at: 0)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    var current: Photo? { photos.indices.contains(index) ? photos[index] : nil }
    func time(at i: Int) -> String? { photos.indices.contains(i) ? times[photos[i]] : nil }
    func hasImage(at i: Int) -> Bool { photos.indices.contains(i) && images[photos[i]] != nil }

    func show(_ list: [Photo], at start: Int) {
        photos = list
        index = max(0, min(start, list.count - 1))
        position = CGFloat(index)
        failed = []
        layers.values.forEach { $0.removeFromSuperlayer() }
        layers = [:]
        stopAnimating()
        resetZoom()
        refresh()
    }

    /// 切換可愛／正常模式後重畫，停在同一張
    func restyle() {
        layers.values.forEach { $0.removeFromSuperlayer() }
        layers = [:]
        resetZoom()
        book.restyle()
        book.frame = .zero // 讓線圈和縫線重新排一次
        place()
    }

    // MARK: 翻頁

    func go(to target: Int) {
        guard !photos.isEmpty, lifted == nil else { return }
        let clamped = max(0, min(target, photos.count - 1))
        resetZoom()
        if clamped == index, target != clamped {
            // 已經到頭或到尾，輕輕彈一下
            position = CGFloat(index) + (target > clamped ? 0.04 : -0.04)
        }
        index = clamped
        // 跳很遠或一直按住方向鍵時，不要把中間每一張都滑過
        let distance = CGFloat(index) - position
        if abs(distance) > 1.5 { position = CGFloat(index) - (distance > 0 ? 1.5 : -1.5) }
        startAnimating()
        refresh()
    }

    private func startAnimating() {
        guard link == nil else { return }
        lastTick = 0
        link = displayLink(target: self, selector: #selector(tick(_:)))
        link?.add(to: .main, forMode: .common)
    }

    private func stopAnimating() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let dt = lastTick == 0 ? 1.0 / 60 : min(link.timestamp - lastTick, 0.05)
        lastTick = link.timestamp
        let target = CGFloat(index)
        position += (target - position) * CGFloat(1 - exp(-dt * 15))
        if abs(target - position) < 0.0008 {
            position = target
            stopAnimating()
        }
        place()
    }

    // MARK: 載入圖片

    private var screenPixels: Int {
        let screen = window?.screen ?? NSScreen.main
        let size = screen?.frame.size ?? CGSize(width: 1920, height: 1080)
        return Int(max(size.width, size.height) * (screen?.backingScaleFactor ?? 2))
    }

    private func refresh() {
        loadNearby()
        place()
        onChange?()
    }

    private func loadNearby() {
        guard !photos.isEmpty else { images = [:]; times = [:]; fullImage = nil; return }
        let range = max(0, index - 3)...min(photos.count - 1, index + 3)
        let wanted = Set(photos[range])
        images = images.filter { wanted.contains($0.key) }
        times = times.filter { wanted.contains($0.key) }
        for (photo, op) in loading where !wanted.contains(photo) {
            op.cancel()
            loading[photo] = nil
        }
        if fullImage?.photo != current { fullImage = nil }

        // 先載入目前這張，再載入旁邊的
        for i in range.sorted(by: { abs($0 - index) < abs($1 - index) }) {
            let photo = photos[i]
            guard images[photo] == nil, loading[photo] == nil, !failed.contains(photo) else { continue }
            let maxPixel = screenPixels
            let op = BlockOperation()
            op.addExecutionBlock { [weak self, weak op] in
                guard op?.isCancelled == false else { return }
                let picture = Library.decode(photo.url, maxPixel: maxPixel)
                DispatchQueue.main.async {
                    guard let self, let op, self.loading[photo] === op else { return }
                    self.loading[photo] = nil
                    if let picture {
                        self.images[photo] = picture.image
                        self.times[photo] = picture.taken
                    } else { self.failed.insert(photo) }
                    self.place()
                    if photo == self.current { self.onChange?() }
                }
            }
            op.queuePriority = i == index ? .veryHigh : .normal
            loading[photo] = op
            queue.addOperation(op)
        }
    }

    /// 放大時改用原始解析度，看細節才不會糊。
    private func loadFullSize() {
        guard let photo = current, fullImage?.photo != photo, fullLoading != photo else { return }
        fullLoading = photo
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = Library.decode(photo.url, maxPixel: 12000)?.image
            DispatchQueue.main.async {
                guard let self else { return }
                if self.fullLoading == photo { self.fullLoading = nil }
                guard let image, self.current == photo, self.zoom > 1 else { return }
                self.fullImage = (photo, image)
                self.place()
            }
        }
    }

    var currentFailed: Bool { current.map(failed.contains) ?? false }

    // MARK: 排版

    private var pageRect: CGRect { BookLayer.pageRect(in: bounds) }

    /// 照片中心在畫面上的位置
    private var photoCenter: CGPoint {
        let page = pageRect, area = PageLayer.photoArea(in: page.size)
        return CGPoint(x: page.minX + area.midX, y: page.minY + area.midY)
    }

    private func fittedSize(_ image: CGImage) -> CGSize {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let area = PageLayer.photoArea(in: pageRect.size)
        let scale = min(area.width / w, area.height / h, 1) // 小圖不硬撐大
        return CGSize(width: w * scale, height: h * scale)
    }

    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        book.arrange(in: bounds)
        book.fadeRings(zoom > 1)

        let last = CGFloat(max(0, photos.count - 1))
        // 第一頁再往前翻：整本輕輕被拉一下
        book.pages.sublayerTransform = CATransform3DMakeTranslation(max(0, -position) * 160, 0, 0)
        let lower = Int(max(0, min(position, last)).rounded(.down))
        let visible = photos.isEmpty ? [] : [lower, lower + 1].filter(photos.indices.contains)
        for (i, old) in layers where !visible.contains(i) {
            old.removeFromSuperlayer()
            layers[i] = nil
        }
        let turn = max(0, min(1, position - CGFloat(lower))) // 上面那頁翻起來的程度
        for i in visible.reversed() { // 頁碼小的疊在上面
            let photo = photos[i]
            let page = layers[i] ?? {
                let l = PageLayer(title: (photo.name as NSString).deletingPathExtension, page: i + 1,
                                  scale: window?.backingScaleFactor ?? 2)
                layers[i] = l
                return l
            }()
            let order = UInt32(visible.count - 1 - (i - lower))
            if page.superlayer == nil || book.pages.sublayers?.firstIndex(of: page) != Int(order) {
                book.pages.insertSublayer(page, at: order)
            }
            let isCurrent = i == index
            let preview = images[photo]
            page.layout(page: pageRect,
                        image: isCurrent && fullImage?.photo == photo ? fullImage!.image : preview,
                        fitted: preview.map(fittedSize) ?? .zero,
                        zoom: isCurrent ? zoom : 1, pan: isCurrent ? pan : .zero,
                        faded: photo == lifted, taken: times[photo] ?? "")
            if Look.plain {
                page.slide(CGFloat(i) - max(0, position))
                continue
            }
            page.turn(i == lower ? turn : 0, shadow: i == lower ? turn * 0.22 : (1 - turn) * 0.2)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        clampPan()
        place()
    }

    // MARK: 縮放

    private func resetZoom() {
        zoom = 1
        pan = .zero
    }

    private func setZoom(_ value: CGFloat, around point: CGPoint) {
        guard let photo = current, images[photo] != nil else { return }
        let new = max(1, min(value, 10))
        let center = photoCenter
        let c = CGPoint(x: point.x - center.x, y: point.y - center.y)
        pan.x = c.x - (c.x - pan.x) * new / zoom
        pan.y = c.y - (c.y - pan.y) * new / zoom
        zoom = new
        clampPan()
        if zoom > 1 { loadFullSize() }
        place()
    }

    private func clampPan() {
        guard zoom > 1, let photo = current, let image = images[photo] else { pan = .zero; return }
        let size = fittedSize(image)
        let center = photoCenter
        func limit(_ value: CGFloat, _ fitted: CGFloat, _ middle: CGFloat, _ full: CGFloat) -> CGFloat {
            let length = fitted * zoom
            if length >= full { return max(full - length / 2 - middle, min(length / 2 - middle, value)) }
            return (full / 2 - middle) * min(1, (zoom - 1) / (full / fitted - 1)) // 還沒塞滿畫面時，慢慢移到正中央
        }
        pan.x = limit(pan.x, size.width, center.x, bounds.width)
        pan.y = limit(pan.y, size.height, center.y, bounds.height)
    }

    /// 選單的放大／縮小；傳 0 代表回到符合視窗。
    func zoomStep(_ factor: CGFloat) {
        guard lifted == nil else { return }
        setZoom(factor == 0 ? 1 : zoom * factor, around: photoCenter)
    }

    override func magnify(with event: NSEvent) {
        guard lifted == nil else { return }
        setZoom(zoom * (1 + event.magnification), around: convert(event.locationInWindow, from: nil))
        if event.phase.contains(.ended), zoom < 1.05 { resetZoom(); place() }
    }

    // MARK: 滑鼠：雙擊縮放、長按拿起圖片

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = event.locationInWindow
        if event.clickCount == 2 {
            if zoom > 1 { resetZoom(); place() } else { setZoom(2.5, around: convert(point, from: nil)) }
            return
        }
        pressPoint = point
        let timer = Timer(timeInterval: 0.35, repeats: false) { [weak self] _ in self?.lift(at: point) }
        RunLoop.main.add(timer, forMode: .common)
        pressTimer = timer
    }

    override func mouseDragged(with event: NSEvent) {
        let point = event.locationInWindow
        if lifted != nil {
            onLift?(.moved, point)
            return
        }
        guard let start = pressPoint, hypot(point.x - start.x, point.y - start.y) > 5 || pressTimer == nil else { return }
        pressTimer?.invalidate()
        pressTimer = nil
        if zoom > 1 { // 放大時直接拖是移動畫面，長按才是拿起圖片
            pan.x += event.deltaX
            pan.y -= event.deltaY
            clampPan()
            place()
        } else {
            lift(at: point)
        }
    }

    override func mouseUp(with event: NSEvent) { endLift(.ended, at: event.locationInWindow) }

    private func lift(at point: CGPoint) {
        pressTimer?.invalidate()
        pressTimer = nil
        guard lifted == nil, !swiping, let photo = current else { return }
        lifted = photo
        let icon = images[photo].map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            ?? NSWorkspace.shared.icon(forFile: photo.url.path)
        place()
        onLift?(.began(photo, icon), point)
    }

    private func endLift(_ how: Lift, at point: CGPoint) {
        pressTimer?.invalidate()
        pressTimer = nil
        pressPoint = nil
        guard lifted != nil else { return }
        lifted = nil
        place()
        onLift?(how, point)
    }

    // MARK: 觸控板 / 滑鼠滾輪

    override func scrollWheel(with event: NSEvent) {
        guard !photos.isEmpty, lifted == nil else { return }

        if zoom > 1 {
            pan.x += event.scrollingDeltaX
            pan.y -= event.scrollingDeltaY
            clampPan()
            place()
            return
        }

        // 一般滑鼠滾輪：滾一格翻一張
        if event.phase.isEmpty && event.momentumPhase.isEmpty {
            let d = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
            guard d != 0, event.timestamp - lastWheelTime > 0.18 else { return }
            lastWheelTime = event.timestamp
            go(to: index + (d < 0 ? 1 : -1))
            return
        }

        if event.phase.contains(.began) {
            swiping = true
            axis = .undecided
            swipe = .zero
            velocity = 0
            lastSwipeTime = event.timestamp
        }
        guard swiping else { return } // 手指離開後的慣性事件不處理，一次滑動只翻一張

        if event.phase.contains(.began) || event.phase.contains(.changed) {
            swipe.x += event.scrollingDeltaX
            swipe.y += event.scrollingDeltaY
            if axis == .undecided, hypot(swipe.x, swipe.y) > 4 {
                axis = abs(swipe.x) >= abs(swipe.y) ? .horizontal : .vertical
                if axis == .horizontal { stopAnimating() }
            }
            let dt = event.timestamp - lastSwipeTime
            if dt > 0 {
                velocity = velocity * 0.4 + event.scrollingDeltaX / CGFloat(dt) * 0.6
                lastSwipeTime = event.timestamp
            }
            if axis == .horizontal {
                var move = -event.scrollingDeltaX / pageRect.width
                let last = CGFloat(photos.count - 1)
                if (position <= 0 && move < 0) || (position >= last && move > 0) { move *= 0.25 } // 頭尾的阻力
                position = max(CGFloat(index) - 1, min(CGFloat(index) + 1, position + move))
                place()
            }
        }

        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            swiping = false
            guard axis == .horizontal else { return }
            if event.timestamp - lastSwipeTime > 0.1 { velocity = 0 } // 停住才放開，不算快速滑動
            let far = abs(swipe.x) > bounds.width * 0.25
            let flick = abs(velocity) > 250 && velocity * swipe.x > 0
            var target = index
            if event.phase.contains(.ended), far || flick { target += swipe.x < 0 ? 1 : -1 }
            index = max(0, min(target, photos.count - 1))
            startAnimating()
            refresh()
        }
    }

    // MARK: 鍵盤

    override func keyDown(with event: NSEvent) {
        if !event.modifierFlags.isDisjoint(with: [.command, .control, .option]) {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 124, 125, 121: go(to: index + 1)              // → ↓ PageDown
        case 123, 126, 116: go(to: index - 1)              // ← ↑ PageUp
        case 49: go(to: index + (event.modifierFlags.contains(.shift) ? -1 : 1)) // 空白鍵
        case 115: go(to: 0)                                // Home
        case 119: go(to: photos.count - 1)                 // End
        case 3: window?.toggleFullScreen(nil)              // F
        case 53:                                           // Esc
            if lifted != nil { endLift(.cancelled, at: .zero) }
            else if zoom > 1 { resetZoom(); place() }
            else if window?.styleMask.contains(.fullScreen) == true { window?.toggleFullScreen(nil) }
            else { onBack?() }
        default: super.keyDown(with: event)
        }
    }

    // MARK: 拖放

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Library.dropped(sender).isEmpty ? [] : .generic
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = Library.dropped(sender)
        guard !urls.isEmpty else { return false }
        DispatchQueue.main.async { self.onDrop?(urls) }
        return true
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private(set) var window: NSWindow!
    let pager = PagerView(frame: NSRect(x: 0, y: 0, width: 1100, height: 760))
    private let message = NSTextField(wrappingLabelWithString: "")
    private let openButton = PillButton("選擇資料夾…", filled: true)
    var folder: URL? // 正在看的資料夾；若是選了好幾張一起打開，則為 nil
    var root: URL?   // 使用者打開的資料夾，分類欄列的是它底下的子資料夾

    let sidebar = SidebarView()
    private let sidebarWidth: CGFloat = 220
    private var sidebarOn = UserDefaults.standard.object(forKey: "sidebarOn") as? Bool ?? true
    private var sidebarConstraint: NSLayoutConstraint!
    private let ghost = NSImageView()
    private let toast = NSTextField(labelWithString: "")
    private var toastTimer: Timer?
    private struct Move {
        enum Kind { case moved, hidden, revealed }
        let kind: Kind, from: URL, to: URL, index: Int, name: String
        let file: Int? // 檔案編號，復原前用來確認拿到的是同一個檔案
    }
    private var history: [Move] = []
    private var opened = false
    var vault = Vault(Vault.defaultDirectory)
    var inVault = false

    // 主頁與相本縮圖（見 Navigation.swift）
    var homeRoot = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
    var screen = Screen.home
    var cameFromViewer = false
    let gallery = GalleryView()
    let dots = EdgeDots()
    let homeButton = NSButton()
    let gridButton = NSButton()

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)
        Library.openHidden = { [weak self] in (try? self?.vault.open($0)).map { ($1, Library.earliest($0.created, $0.modified)) } }
        buildMenu()
        buildWindow()
        watchForLock()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !opened { goHome() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // 從 Finder 打開圖片時一律用同一個視窗
    func application(_ application: NSApplication, open urls: [URL]) {
        open(urls)
        window.makeKeyAndOrderFront(nil)
    }

    // 切回來時，資料夾若有新增或刪除圖片就更新
    func applicationDidBecomeActive(_ notification: Notification) {
        guard pager.lifted == nil else { return }
        updateSidebar()
        defer { reloadGallery() }
        guard let folder, let list = try? Library.photos(in: folder), list != pager.photos else { return }
        let now = pager.current?.url
        pager.show(list, at: list.firstIndex { $0.url == now } ?? pager.index)
    }

    func open(_ urls: [URL]) {
        guard let first = urls.first else { return }
        opened = true
        leaveVault()
        if urls.count > 1 {
            let picked = urls.filter { !Library.isFolder($0) && Library.isImage($0) }
                .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            if !picked.isEmpty {
                folder = nil
                root = picked[0].deletingLastPathComponent().plain
                pager.show(picked.map { Photo($0) }, at: 0)
                show(.viewer)
                return
            }
        }
        let isFolder = Library.isFolder(first)
        let target = (isFolder ? first : first.deletingLastPathComponent()).plain
        do {
            var list = try Library.photos(in: target)
            let wanted = first.plain
            if !isFolder, !list.contains(where: { $0.url.path == wanted.path }) { list.insert(Photo(wanted), at: 0) }
            folder = target
            remember(target)
            root = sidebarRoot(for: target)
            pager.show(list, at: isFolder ? 0 : list.firstIndex { $0.url.path == wanted.path } ?? 0)
            show(isFolder ? .album : .viewer)
        } catch {
            folder = nil
            root = nil
            pager.show(isFolder ? [] : [Photo(first)], at: 0)
            show(.viewer)
            let alert = NSAlert()
            alert.messageText = "讀不到「\(target.lastPathComponent)」資料夾"
            alert.informativeText = "請到「系統設定 → 隱私權與安全性 → 檔案與檔案夾」，允許「相簿小工具」取用這個位置，才能翻到其他張。"
            alert.beginSheetModal(for: window)
        }
    }

    // MARK: 分類欄

    var pinned: [URL] {
        get { (UserDefaults.standard.stringArray(forKey: "pinnedFolders") ?? []).map { URL(fileURLWithPath: $0).plain } }
        set { UserDefaults.standard.set(newValue.map(\.path), forKey: "pinnedFolders") }
    }

    private func updateSidebar() {
        let visible = sidebarOn && screen == .viewer
        sidebarConstraint.constant = visible ? -sidebarWidth : 0
        sidebar.isHidden = !visible
        sidebar.newButton.isEnabled = root != nil
        sidebar.newButton.alphaValue = root == nil ? 0.4 : 1
        let subs = root.map(Library.subfolders) ?? []
        let extra = pinned.filter { $0 != root && !subs.contains($0) && Library.isFolder($0) }
        sidebar.show(root: root, subfolders: subs, pinned: extra, current: folder, vaultOpen: inVault)
    }

    /// 點分類欄的資料夾：換成看那個資料夾，分類欄本身不變。
    func browse(_ url: URL) {
        do {
            let list = try Library.photos(in: url)
            leaveVault()
            folder = url
            pager.show(list, at: 0)
        } catch { fail("打不開「\(url.lastPathComponent)」", error) }
    }

    private func handleLift(_ lift: PagerView.Lift, _ point: CGPoint) {
        switch lift {
        case .began(let photo, let image):
            // 拿在手上的樣子：一張小小的拍立得
            let scale = min(150 / max(image.size.width, 1), 150 / max(image.size.height, 1), 1)
            let size = NSSize(width: max(24, image.size.width * scale), height: max(24, image.size.height * scale))
            let card = NSSize(width: size.width + 16, height: size.height + (Look.plain ? 16 : 34))
            ghost.image = NSImage(size: card, flipped: false) { r in
                NSColor.white.setFill()
                NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
                image.draw(in: NSRect(origin: NSPoint(x: 8, y: Look.plain ? 8 : 26), size: size))
                if Look.plain { return true }
                Look.cover.setFill()
                Look.heart(in: NSRect(x: r.midX - 7, y: 6, width: 14, height: 13)).fill()
                return true
            }
            ghost.setFrameSize(card)
            ghost.isHidden = false
            liftedPhoto = photo
            NSCursor.closedHand.push()
            moveGhost(to: point)
            sidebar.hover(at: point)
        case .moved:
            moveGhost(to: point)
            sidebar.hover(at: point)
        case .ended, .cancelled:
            NSCursor.pop()
            ghost.isHidden = true
            ghost.image = nil
            var target: DropTarget?
            if case .ended = lift { target = sidebar.isHidden ? nil : sidebar.hover(at: point) }
            sidebar.hover(at: nil)
            if let photo = liftedPhoto, let target { move(photo, to: target) }
            liftedPhoto = nil
        }
    }
    private var liftedPhoto: Photo?

    private func moveGhost(to point: CGPoint) {
        // 縮圖放在游標左上方，才不會擋住要放的資料夾
        ghost.setFrameOrigin(NSPoint(x: point.x - ghost.frame.width - 6, y: point.y + 6))
    }

    func move(_ photo: Photo, to target: DropTarget) {
        guard let at = pager.photos.firstIndex(of: photo) else { return }
        let hidden = photo.url.pathExtension == Vault.ext
        do {
            let now: URL
            let before = Library.fileNumber(photo.url)
            var kind = Move.Kind.moved
            switch target {
            case .folder(let dir):
                if dir == photo.url.deletingLastPathComponent().plain {
                    say("這張本來就在「\(dir.lastPathComponent)」")
                    return
                }
                now = Library.freeURL(for: photo.name, in: dir)
                if hidden {
                    try vault.reveal(photo.url, to: now)
                    kind = .revealed
                } else {
                    try FileManager.default.moveItem(at: photo.url, to: now)
                }
                say("已移到「\(dir.lastPathComponent)」　⌘Z 復原")
            case .vault:
                if hidden {
                    say("這張已經在隱藏資料夾裡")
                    return
                }
                guard vault.isSetUp else {
                    choosePassword(first: true) { [weak self] in self?.move(photo, to: .vault) }
                    return
                }
                now = try vault.hide(photo.url)
                kind = .hidden
                say("已加密藏好　⌘Z 復原")
            case .trash: // 隱藏資料夾裡的圖丟掉時仍是加密的
                var result: NSURL?
                try FileManager.default.trashItem(at: photo.url, resultingItemURL: &result)
                guard let trashed = result as URL? else { throw CocoaError(.fileNoSuchFile) }
                now = trashed
                say("已丟到垃圾桶　⌘Z 復原")
            }
            history.append(Move(kind: kind, from: photo.url, to: now, index: at, name: photo.name,
                                file: target == .trash ? before : Library.fileNumber(now)))
            pager.show(pager.photos.filter { $0 != photo }, at: at) // 自動接到下一張
        } catch { fail("「\(photo.name)」搬移失敗", error) }
    }

    @objc func undoMove() {
        guard let last = history.last else { return }
        if last.kind == .hidden, !vault.isUnlocked { // 要解密才能放回原處
            askPassword("輸入密碼，才能把「\(last.name)」放回原處。") { [weak self] in
                self?.undoMove()
                if self?.inVault == false { self?.vault.lock() }
            }
            return
        }
        do {
            // 別的程式同時丟同名檔案時，系統可能回報錯的垃圾桶位置，寧可不復原也不要拿錯
            if let file = last.file, Library.fileNumber(last.to) != file {
                history.removeLast()
                throw VaultError("檔案已經不在原本的位置。如果是丟到垃圾桶的，請打開垃圾桶找「\(last.name)」。")
            }
            var back = Library.freeURL(for: last.from.lastPathComponent, in: last.from.deletingLastPathComponent().plain)
            switch last.kind {
            case .moved: try FileManager.default.moveItem(at: last.to, to: back)
            case .hidden: try vault.reveal(last.to, to: back)
            case .revealed: back = try vault.hide(last.to, name: last.name)
            }
            history.removeLast()
            say("已復原「\(last.name)」")
            defer { reloadGallery() }
            if screen == .home { return }
            var list = pager.photos
            if inVault {
                list = vaultPhotos()
            } else if let folder {
                list = try Library.photos(in: folder)
            } else if back.pathExtension != Vault.ext {
                list.insert(Photo(back), at: min(last.index, list.count))
            }
            let now = pager.current?.url
            pager.show(list, at: list.firstIndex { $0.url == back } ?? list.firstIndex { $0.url == now } ?? pager.index)
        } catch { fail("無法復原「\(last.name)」", error) }
    }

    @objc private func newCategory() {
        if let root { askForFolder(in: root, title: "新增分類") }
    }

    func askForFolder(in parent: URL, title: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "會在「\(FileManager.default.displayName(atPath: parent.path))」裡建立一個資料夾。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 24))
        field.placeholderString = "名稱"
        alert.accessoryView = field
        alert.addButton(withTitle: "新增")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] in
            if $0 == .alertFirstButtonReturn { self?.createFolder(field.stringValue, in: parent) }
        }
    }

    func createFolder(_ text: String, in parent: URL) {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        guard !name.isEmpty, !name.hasPrefix(".") else { return }
        do {
            try FileManager.default.createDirectory(at: parent.appendingPathComponent(name), withIntermediateDirectories: false)
            updateSidebar()
            reloadGallery()
        } catch {
            DispatchQueue.main.async { self.fail("無法新增「\(name)」", error) }
        }
    }

    @objc func pinFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = "選擇要加入主頁和分類欄的資料夾"
        panel.prompt = "加入"
        panel.beginSheetModal(for: window) { [weak self] in
            guard let self, $0 == .OK else { return }
            for url in panel.urls.map(\.plain) where !self.pinned.contains(url) { self.pinned.append(url) }
            self.updateSidebar()
            self.reloadGallery()
        }
    }

    @objc func toggleSidebar() {
        sidebarOn.toggle()
        UserDefaults.standard.set(sidebarOn, forKey: "sidebarOn")
        updateSidebar()
    }

    func say(_ text: String) {
        toast.stringValue = "  \(text)  "
        toast.isHidden = false
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in self?.toast.isHidden = true }
    }

    func fail(_ title: String, _ error: Error) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.beginSheetModal(for: window)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if window.attachedSheet != nil { return false }
        switch item.action {
        case #selector(undoMove): return !history.isEmpty && pager.lifted == nil
        case #selector(lockVault): return inVault
        case #selector(importFromPhone): return pager.lifted == nil
        case #selector(goHome): return screen != .home
        case #selector(goGrid), #selector(toggleSidebar): return screen == .viewer
        case #selector(changePassword): return vault.isSetUp
        case #selector(revealInFinder): return pager.current != nil && !inVault && screen == .viewer
        case #selector(zoomIn), #selector(zoomOut), #selector(zoomFit): return pager.current != nil && screen == .viewer
        default: return true
        }
    }

    @objc private func zoomIn() { pager.zoomStep(1.4) }
    @objc private func zoomOut() { pager.zoomStep(1 / 1.4) }
    @objc private func zoomFit() { pager.zoomStep(0) }

    // MARK: 視窗

    func update() {
        updateSidebar()
        openButton.isHidden = true
        message.isHidden = true
        window.representedURL = nil
        window.subtitle = ""
        switch screen {
        case .home: window.title = "相簿小工具"
        case .album: window.title = inVault ? "隱藏資料夾" : folder?.lastPathComponent ?? "選取的相片"
        case .viewer:
            let photo = pager.current
            window.title = photo?.name ?? (inVault ? "隱藏資料夾" : "相簿小工具")
            window.subtitle = photo == nil ? "" : "\(pager.index + 1) / \(pager.photos.count)"
            window.representedURL = inVault ? nil : photo?.url
            openButton.isHidden = photo != nil || inVault
            message.isHidden = photo != nil && !pager.currentFailed
            message.stringValue = photo != nil ? "這張圖片無法顯示"
                : inVault ? "這裡還是空的\n把想藏起來的圖片拖到右邊的小鎖頭"
                : folder != nil ? "這個資料夾裡沒有圖片" : "把資料夾或圖片拖進來\n開始翻相簿吧"
        }
    }

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = .fullScreenPrimary
        window.minSize = NSSize(width: 640, height: 480)

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 760))
        content.wantsLayer = true
        for v in [pager, sidebar] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
            v.topAnchor.constraint(equalTo: content.topAnchor).isActive = true
            v.bottomAnchor.constraint(equalTo: content.bottomAnchor).isActive = true
        }
        sidebar.clipsToBounds = true
        // 收起分類欄時，圖片區會延伸到視窗右緣，分類欄則移到視窗外
        sidebarConstraint = pager.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        NSLayoutConstraint.activate([
            pager.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sidebar.leadingAnchor.constraint(equalTo: pager.trailingAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: sidebarWidth),
            sidebarConstraint,
        ])
        ghost.imageScaling = .scaleProportionallyUpOrDown
        ghost.wantsLayer = true
        ghost.shadow = {
            let s = NSShadow()
            s.shadowBlurRadius = 12
            s.shadowOffset = NSSize(width: 0, height: -4)
            s.shadowColor = Look.ink.withAlphaComponent(0.45)
            return s
        }()
        ghost.isHidden = true
        window.contentView = content

        sidebar.newButton.target = self
        sidebar.newButton.action = #selector(newCategory)
        sidebar.pinButton.target = self
        sidebar.pinButton.action = #selector(pinFolder)
        sidebar.onOpen = { [weak self] in self?.browse($0) }
        sidebar.onOpenTrash = { [weak self] in self?.openTrash() }
        sidebar.onOpenVault = { [weak self] in self?.openVault() }
        sidebar.onUnpin = { [weak self] url in
            self?.pinned.removeAll { $0 == url }
            self?.updateSidebar()
        }
        pager.onLift = { [weak self] in self?.handleLift($0, $1) }
        window.center()
        window.setFrameAutosaveName("AlbumWindow")
        window.makeFirstResponder(pager)

        message.font = .systemFont(ofSize: 17)
        message.alignment = .center
        openButton.target = self
        openButton.action = #selector(chooseFolder)
        let stack = NSStackView(views: [message, openButton])
        stack.orientation = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        toast.font = .systemFont(ofSize: 13, weight: .medium)
        toast.textColor = .white
        toast.wantsLayer = true
        toast.layer?.cornerRadius = 6
        toast.isHidden = true
        toast.translatesAutoresizingMaskIntoConstraints = false
        pager.addSubview(stack)
        buildNavigation(in: content)
        content.addSubview(toast)
        content.addSubview(ghost) // 拿在手上的圖要在最上面
        NSLayoutConstraint.activate([
            toast.centerXAnchor.constraint(equalTo: pager.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: pager.bottomAnchor, constant: -20),
            stack.centerXAnchor.constraint(equalTo: pager.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: pager.centerYAnchor),
        ])
        sidebar.onMode = { [weak self] in self?.setPlain($0) }
        restyle()

        pager.onChange = { [weak self] in self?.update() }
        pager.onDrop = { [weak self] in self?.open($0) }
        show(.home)
    }

    @objc private func toggleMode() { setPlain(!Look.plain) }

    func setPlain(_ plain: Bool) {
        guard pager.lifted == nil else { return }
        Look.plain = plain
        UserDefaults.standard.set(plain, forKey: "plainMode")
        restyle()
    }

    private func restyle() {
        window.backgroundColor = Look.side
        message.textColor = Look.ink
        toast.layer?.backgroundColor = Look.accent.cgColor
        openButton.restyle()
        sidebar.restyle()
        pager.restyle()
        gallery.restyle()
        dots.needsDisplay = true
    }

    private func openTrash() {
        if let url = try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .folder]
        panel.message = "選擇一個資料夾，或直接選圖片"
        panel.beginSheetModal(for: window) { [weak self] in
            if $0 == .OK { self?.open(panel.urls) }
        }
    }

    @objc private func revealInFinder() {
        if let url = pager.current?.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    @objc private func makeDefault() {
        let types: [UTType] = [.jpeg, .png, .heic, .gif, .webP, .tiff, .bmp]
        Task { @MainActor in
            var problems: [String] = []
            for type in types {
                do { try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: type) }
                catch { problems.append(type.preferredFilenameExtension ?? type.identifier) }
            }
            let alert = NSAlert()
            alert.messageText = problems.isEmpty ? "設定完成" : "有些格式沒有設定成功"
            alert.informativeText = problems.isEmpty
                ? "之後雙擊圖片就會用相簿小工具打開。"
                : "未設定：\(problems.joined(separator: "、"))"
            alert.beginSheetModal(for: self.window) { _ in }
        }
    }

    private func buildMenu() {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem()
            holder.submenu = NSMenu(title: title)
            items.forEach { holder.submenu!.addItem($0) }
            bar.addItem(holder)
        }
        func item(_ title: String, _ action: Selector, _ key: String, mine: Bool = false) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            if mine { i.target = self }
            return i
        }
        let full = item("進入／離開全螢幕", #selector(NSWindow.toggleFullScreen(_:)), "f")
        full.keyEquivalentModifierMask = [.command, .control]
        menu("相簿小工具", [
            item("設為圖片的預設開啟程式…", #selector(makeDefault), "", mine: true),
            .separator(),
            item("隱藏相簿小工具", #selector(NSApplication.hide(_:)), "h"),
            item("結束相簿小工具", #selector(NSApplication.terminate(_:)), "q"),
        ])
        menu("檔案", [
            item("打開…", #selector(chooseFolder), "o", mine: true),
            item("從 iPhone 傳照片…", #selector(importFromPhone), "i", mine: true),
            item("在 Finder 中顯示", #selector(revealInFinder), "r", mine: true),
            .separator(),
            item("關閉視窗", #selector(NSWindow.performClose(_:)), "w"),
        ])
        // 剪下／拷貝／貼上是給輸入分類名稱時用的
        menu("編輯", [
            item("復原搬移", #selector(undoMove), "z", mine: true),
            .separator(),
            item("剪下", #selector(NSText.cut(_:)), "x"),
            item("拷貝", #selector(NSText.copy(_:)), "c"),
            item("貼上", #selector(NSText.paste(_:)), "v"),
            item("全選", #selector(NSText.selectAll(_:)), "a"),
        ])
        menu("顯示方式", [
            item("主頁", #selector(goHome), "1", mine: true),
            item("這本的所有相片", #selector(goGrid), "2", mine: true),
            .separator(),
            item("放大", #selector(zoomIn), "=", mine: true),
            item("縮小", #selector(zoomOut), "-", mine: true),
            item("符合視窗", #selector(zoomFit), "0", mine: true),
            .separator(),
            item("切換粉色／白色模式", #selector(toggleMode), "d", mine: true),
            item("顯示／隱藏分類欄", #selector(toggleSidebar), "b", mine: true),
            full,
        ])
        menu("隱藏資料夾", [
            item("打開隱藏資料夾…", #selector(openVault), "l", mine: true),
            item("立刻上鎖", #selector(lockVault), "", mine: true),
            .separator(),
            item("更改密碼與復原碼…", #selector(changePassword), "", mine: true),
        ])
        NSApp.mainMenu = bar
    }
}
