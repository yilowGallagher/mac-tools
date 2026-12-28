import AppKit

// 主頁（一本本相本）和相本裡的所有相片縮圖，共用同一個畫面。

struct AlbumSummary {
    let cover: Photo?
    let photos: Int, albums: Int

    init(_ folder: URL) {
        let list = Library.imageURLs(in: folder)
        let subs = Library.subfolders(of: folder)
        photos = list.count
        albums = subs.count
        // 本身沒有相片時，借子資料夾的第一張當封面
        cover = (list.first ?? subs.lazy.compactMap { Library.imageURLs(in: $0).first }.first).map { Photo($0) }
    }

    var text: String {
        [photos > 0 || albums == 0 ? "\(photos) 張" : nil, albums > 0 ? "\(albums) 本" : nil].compactMap { $0 }.joined(separator: "・")
    }
}

enum Tile: Equatable {
    case album(URL)
    case vault
    case new
    case photo(Photo)
}

/// 縮圖只放在記憶體。
final class Thumbnails {
    private final class Box { let picture: Library.Picture; init(_ p: Library.Picture) { picture = p } }
    private let cache = NSCache<NSString, Box>()
    private let queue = OperationQueue()
    private var generation = 0

    init() {
        cache.countLimit = 600
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
    }

    /// 離開隱藏資料夾時呼叫，不留下解密過的縮圖
    func clear() {
        generation += 1
        queue.cancelAllOperations()
        cache.removeAllObjects()
    }

    func load(_ photo: Photo, done: @escaping (Library.Picture?) -> Void) -> Operation? {
        let key = "\(photo.url.path)|\(photo.modified?.timeIntervalSince1970 ?? 0)" as NSString
        if let hit = cache.object(forKey: key) {
            done(hit.picture)
            return nil
        }
        let born = generation
        let op = BlockOperation()
        op.addExecutionBlock { [weak self, weak op] in
            guard op?.isCancelled == false else { return }
            let picture = Library.decode(photo.url, maxPixel: 420)
            DispatchQueue.main.async {
                guard let self, born == self.generation else { return }
                if let picture { self.cache.setObject(Box(picture), forKey: key) }
                if op?.isCancelled == false { done(picture) }
            }
        }
        queue.addOperation(op)
        return op
    }
}

// MARK: - 一格

final class TileView: NSView {
    static let albumSize = NSSize(width: 200, height: 236)
    static let photoSize = NSSize(width: 172, height: 212)

    var tile = Tile.new { didSet { toolTip = nil; needsDisplay = true } }
    var title = "" { didSet { needsDisplay = true } }
    var detail = "" { didSet { needsDisplay = true } }
    var image: CGImage? { didSet { needsDisplay = true } }
    var colorIndex = 0
    var isSelected = false { didSet { needsDisplay = true } }
    var onOpen: (() -> Void)?
    private var isHovered = false { didSet { needsDisplay = true } }
    private let lock = SidebarIcon(.lock, color: NSColor(hex: 0xFFFFFF))

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        lock.isHidden = true
        addSubview(lock)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen?() }
    }
    override func accessibilityPerformPress() -> Bool { onOpen?(); return true }
    override func accessibilityLabel() -> String? { detail.isEmpty ? title : "\(title)，\(detail)" }

    override func layout() {
        super.layout()
        lock.isHidden = tile != .vault
        lock.frame = NSRect(x: bounds.midX - 36, y: 46 + (bounds.height - 56) / 2 - 32, width: 80, height: 72)
        lock.needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let art = NSRect(x: 10, y: 48, width: bounds.width - 20, height: bounds.height - 58)
        if isSelected {
            Look.accent.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 14, yRadius: 14).fill()
        }
        switch tile {
        case .photo: drawPhoto(art)
        case .new: drawNew(art)
        case .album, .vault: drawBook(art)
        }
        if case .photo = tile {
            write(title, NSRect(x: 8, y: 10, width: bounds.width - 16, height: 18), .systemFont(ofSize: 12), Look.ink)
        } else {
            write(title, NSRect(x: 6, y: 22, width: bounds.width - 12, height: 20), .systemFont(ofSize: 14, weight: .medium), Look.ink)
            write(detail, NSRect(x: 6, y: 5, width: bounds.width - 12, height: 16), .systemFont(ofSize: 11), Look.ink.withAlphaComponent(0.65))
        }
    }

    private func write(_ text: String, _ rect: NSRect, _ font: NSFont, _ color: NSColor) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingMiddle
        (text as NSString).draw(in: rect, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }

    private func shadowed(_ strength: CGFloat = 0.25, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        let s = NSShadow()
        s.shadowBlurRadius = isHovered ? 10 : 5
        s.shadowOffset = NSSize(width: 0, height: isHovered ? -4 : -2)
        s.shadowColor = NSColor(hex: 0x4A4550, alpha: strength)
        s.set()
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// 把圖畫進框裡：fill 會裁切填滿，否則完整放進去。
    private func paint(_ image: CGImage?, in frame: NSRect, fill: Bool) {
        guard let image, let context = NSGraphicsContext.current?.cgContext else {
            NSColor(hex: 0xECEDF1).setFill()
            frame.fill()
            return
        }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let scale = fill ? max(frame.width / w, frame.height / h) : min(frame.width / w, frame.height / h, 1)
        let size = CGSize(width: w * scale, height: h * scale)
        context.saveGState()
        context.clip(to: frame)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height))
        context.restoreGState()
    }

    private func rotated(_ rect: NSRect, _ degrees: CGFloat, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        let t = NSAffineTransform()
        t.translateX(by: rect.midX, yBy: rect.midY)
        t.rotate(byDegrees: degrees)
        t.translateX(by: -rect.midX, yBy: -rect.midY)
        t.concat()
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawPhoto(_ art: NSRect) {
        if Look.plain {
            // 完整顯示、擺正，只留很淡的陰影
            guard let image else { return paint(nil, in: art.insetBy(dx: 10, dy: 10), fill: true) }
            let scale = min(art.width / CGFloat(image.width), art.height / CGFloat(image.height), 1)
            let size = NSSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            let frame = NSRect(x: art.midX - size.width / 2, y: art.midY - size.height / 2, width: size.width, height: size.height)
            shadowed(0.2) { NSColor.white.setFill(); frame.fill() }
            paint(image, in: frame, fill: false)
            return
        }
        let card = NSRect(x: art.midX - 66, y: art.minY - 10, width: 132, height: 156)
        rotated(card, CGFloat(Look.seed(title) % 7 - 3) * 0.8) {
            shadowed { NSColor.white.setFill(); card.fill() }
            paint(image, in: NSRect(x: card.minX + 8, y: card.minY + 32, width: 116, height: 116), fill: true)
            write(detail, NSRect(x: card.minX, y: card.minY + 6, width: card.width, height: 20), Look.hand(13), Look.ink)
        }
    }

    private func drawBook(_ art: NSRect) {
        if Look.plain {
            let path = NSBezierPath(roundedRect: art, xRadius: 8, yRadius: 8)
            shadowed(0.18) { NSColor(hex: 0xF3F4F7).setFill(); path.fill() }
            if tile != .vault {
                NSGraphicsContext.saveGraphicsState()
                path.addClip()
                paint(image, in: art, fill: true)
                NSGraphicsContext.restoreGraphicsState()
            }
            return
        }
        let color = tile == .vault ? NSColor(hex: 0xC6B5EC) : Look.tabs[colorIndex % Look.tabs.count]
        // 內頁、封面、書背
        let pages = NSBezierPath(roundedRect: art.offsetBy(dx: 4, dy: -4), xRadius: 10, yRadius: 10)
        shadowed { NSColor.white.setFill(); pages.fill() }
        let cover = NSBezierPath(roundedRect: art, xRadius: 10, yRadius: 10)
        color.setFill()
        cover.fill()
        NSGraphicsContext.saveGraphicsState()
        cover.addClip()
        (color.blended(withFraction: 0.18, of: Look.ink) ?? color).setFill()
        NSRect(x: art.minX, y: art.minY, width: 16, height: art.height).fill()
        NSGraphicsContext.restoreGraphicsState()
        let stitch = NSBezierPath(roundedRect: NSRect(x: art.minX + 22, y: art.minY + 6, width: art.width - 28, height: art.height - 12), xRadius: 7, yRadius: 7)
        stitch.setLineDash([5, 4], count: 2, phase: 0)
        stitch.lineWidth = 1.2
        NSColor(white: 1, alpha: 0.8).setStroke()
        stitch.stroke()
        guard tile != .vault else { return }

        let card = NSRect(x: art.midX - 50, y: art.midY - 62, width: 116, height: 128)
        rotated(card, CGFloat(Look.seed(title) % 5 - 2) * 1.2) {
            shadowed(0.3) { NSColor.white.setFill(); card.fill() }
            paint(image, in: NSRect(x: card.minX + 7, y: card.minY + 19, width: 102, height: 102), fill: true)
            Look.cover.setFill()
            Look.heart(in: NSRect(x: card.midX - 5, y: card.minY + 5, width: 10, height: 9)).fill()
        }
    }

    private func drawNew(_ art: NSRect) {
        let box = NSBezierPath(roundedRect: art.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
        (isHovered ? Look.rowHover : Look.row).setFill()
        box.fill()
        box.setLineDash([6, 5], count: 2, phase: 0)
        box.lineWidth = 1.5
        Look.accent.withAlphaComponent(0.6).setStroke()
        box.stroke()
        let plus = NSBezierPath()
        plus.lineWidth = 4
        plus.lineCapStyle = .round
        plus.move(to: NSPoint(x: art.midX - 14, y: art.midY)); plus.line(to: NSPoint(x: art.midX + 14, y: art.midY))
        plus.move(to: NSPoint(x: art.midX, y: art.midY - 14)); plus.line(to: NSPoint(x: art.midX, y: art.midY + 14))
        Look.accent.setStroke()
        plus.stroke()
    }
}

final class TileItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("tile")
    var loading: Operation?
    var tileView: TileView { view as! TileView }
    override func loadView() { view = TileView(frame: .zero) }
    override var isSelected: Bool { didSet { tileView.isSelected = isSelected } }
    override func prepareForReuse() {
        super.prepareForReuse()
        loading?.cancel()
        loading = nil
        tileView.image = nil
        tileView.detail = ""
        tileView.menu = nil
    }
}

private final class TileCollection: NSCollectionView {
    var onOpen: ((IndexPath) -> Void)?
    var onBack: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76, 49: // Return、空白鍵：打開選到的那格
            if let path = selectionIndexPaths.first { onOpen?(path) }
        case 53: onBack?()
        case 123...126 where selectionIndexPaths.isEmpty:
            if let section = (0..<numberOfSections).first(where: { numberOfItems(inSection: $0) > 0 }) {
                selectionIndexPaths = [IndexPath(item: 0, section: section)]
            }
        default: super.keyDown(with: event)
        }
    }
}

// MARK: - 整個畫面

final class GalleryView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
    var onOpen: ((Tile) -> Void)?
    var onBack: (() -> Void)?
    var onDrop: (([URL]) -> Void)?
    var onRemove: ((URL) -> Void)?
    var canRemove: ((URL) -> Bool)?

    let thumbnails = Thumbnails()
    let modes = ModeSwitch()
    let back = PillButton("‹ 主頁")
    let add = PillButton("加入資料夾…")
    let phone = PillButton("從 iPhone 傳照片…", filled: true)
    private(set) var sections: [[Tile]] = [[], []] // 第一段是相本，第二段是相片
    private var summaries: [URL: AlbumSummary] = [:]
    private let scanner = OperationQueue()

    private let heading = NSTextField(labelWithString: "")
    private let subheading = NSTextField(labelWithString: "")
    private let emptyNote = NSTextField(wrappingLabelWithString: "")
    private let scroll = NSScrollView()
    private let grid = TileCollection()

    var firstResponder: NSView { grid }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        scanner.maxConcurrentOperationCount = 2
        scanner.qualityOfService = .userInitiated

        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 14
        layout.minimumLineSpacing = 16
        grid.collectionViewLayout = layout
        grid.dataSource = self
        grid.delegate = self
        grid.isSelectable = true
        grid.backgroundColors = [.clear]
        grid.register(TileItem.self, forItemWithIdentifier: TileItem.id)
        grid.onOpen = { [weak self] path in
            if let self { self.onOpen?(self.sections[path.section][path.item]) }
        }
        grid.onBack = { [weak self] in self?.onBack?() }
        scroll.documentView = grid
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay

        back.target = self
        back.action = #selector(goBack)
        heading.lineBreakMode = .byTruncatingMiddle
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        emptyNote.font = .systemFont(ofSize: 17)
        emptyNote.alignment = .center

        let left = NSStackView(views: [back, heading, subheading])
        left.spacing = 12
        let right = NSStackView(views: [phone, add])
        for v in [left, right, scroll, emptyNote, modes] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            left.centerYAnchor.constraint(equalTo: topAnchor, constant: 36),
            left.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -16),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            right.centerYAnchor.constraint(equalTo: left.centerYAnchor),
            modes.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            modes.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 72),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: modes.topAnchor, constant: -6),
            emptyNote.centerXAnchor.constraint(equalTo: centerXAnchor),
            emptyNote.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        registerForDraggedTypes([.fileURL])
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func goBack() { onBack?() }

    func restyle() {
        layer?.backgroundColor = Look.side.cgColor
        heading.font = Look.plain ? .systemFont(ofSize: 22, weight: .semibold) : Look.hand(26)
        heading.textColor = Look.ink
        subheading.font = .systemFont(ofSize: 13)
        subheading.textColor = Look.ink.withAlphaComponent(0.65)
        emptyNote.textColor = Look.ink
        modes.restyle()
        back.restyle()
        add.restyle()
        phone.restyle()
        grid.reloadData()
    }

    /// backTitle 為 nil 代表這是主頁。selected 是要捲到並標示的相片。
    func show(title: String, detail: String, backTitle: String?, albums: [Tile], photos: [Photo],
              empty: String = "", selected: Int? = nil) {
        heading.stringValue = title
        subheading.stringValue = detail
        back.isHidden = backTitle == nil
        back.setText("‹ \(backTitle ?? "")")
        add.isHidden = backTitle != nil
        phone.isHidden = backTitle != nil
        emptyNote.stringValue = empty
        emptyNote.isHidden = !(albums.isEmpty && photos.isEmpty)
        let fresh = [albums, photos.map(Tile.photo)]
        let samePlace = fresh == sections
        sections = fresh
        grid.reloadData()
        grid.selectionIndexPaths = []
        rescan()
        layoutSubtreeIfNeeded()
        if let selected, photos.indices.contains(selected) {
            let path = IndexPath(item: selected, section: 1)
            grid.selectionIndexPaths = [path]
            grid.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
        } else if !samePlace {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    /// 在背景數張數、找封面，找到後更新那一格
    private func rescan() {
        scanner.cancelAllOperations()
        for (i, tile) in sections[0].enumerated() {
            guard case .album(let url) = tile else { continue }
            scanner.addOperation { [weak self] in
                let summary = AlbumSummary(url)
                DispatchQueue.main.async {
                    guard let self, self.sections[0].indices.contains(i), self.sections[0][i] == tile else { return }
                    self.summaries[url] = summary
                    if let item = self.grid.item(at: IndexPath(item: i, section: 0)) as? TileItem { self.fill(item, tile) }
                }
            }
        }
    }

    func summary(of url: URL) -> AlbumSummary? { summaries[url] }
    func tileView(_ item: Int, section: Int) -> TileView? {
        (grid.item(at: IndexPath(item: item, section: section)) as? TileItem)?.tileView
    }

    private func fill(_ item: TileItem, _ tile: Tile) {
        let view = item.tileView
        view.tile = tile
        view.needsLayout = true
        view.onOpen = { [weak self] in self?.onOpen?(tile) }
        var picture: Photo?
        switch tile {
        case .vault: (view.title, view.detail) = ("隱藏資料夾", "要密碼才能打開")
        case .new: (view.title, view.detail) = ("新增相本", "")
        case .photo(let photo):
            view.title = (photo.name as NSString).deletingPathExtension
            picture = photo
        case .album(let url):
            view.colorIndex = sections[0].firstIndex(of: tile) ?? 0 // 相鄰的相本不撞色
            view.title = FileManager.default.displayName(atPath: url.path)
            view.detail = summaries[url]?.text ?? ""
            picture = summaries[url]?.cover
            view.menu = albumMenu(url)
        }
        item.loading?.cancel()
        guard let picture else { return }
        item.loading = thumbnails.load(picture) { [weak view] loaded in
            guard let view, view.tile == tile else { return }
            view.image = loaded?.image
            if case .photo = tile { view.detail = String(loaded?.taken.prefix(10) ?? "") }
        }
    }

    private func albumMenu(_ url: URL) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = url
            menu.addItem(item)
        }
        add("在 Finder 中顯示", #selector(reveal(_:)))
        if canRemove?(url) == true { add("從主頁移除（不會刪除資料夾）", #selector(remove(_:))) }
        return menu
    }
    @objc private func reveal(_ item: NSMenuItem) {
        if let url = item.representedObject as? URL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
    @objc private func remove(_ item: NSMenuItem) {
        if let url = item.representedObject as? URL { onRemove?(url) }
    }

    // MARK: 清單

    func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].count }
    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: TileItem.id, for: indexPath) as! TileItem
        fill(item, sections[indexPath.section][indexPath.item])
        return item
    }
    func collectionView(_ collectionView: NSCollectionView, layout: NSCollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> NSSize {
        indexPath.section == 0 ? TileView.albumSize : TileView.photoSize
    }
    func collectionView(_ collectionView: NSCollectionView, layout: NSCollectionViewLayout, insetForSectionAt section: Int) -> NSEdgeInsets {
        sections[section].isEmpty ? NSEdgeInsets() : NSEdgeInsets(top: 8, left: 24, bottom: 20, right: 24)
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
