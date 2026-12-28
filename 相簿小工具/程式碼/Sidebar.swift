import AppKit

enum DropTarget: Equatable {
    case folder(URL)
    case vault
    case trash
}

private final class FlippedStack: NSStackView {
    override var isFlipped: Bool { true }
}

/// 分類欄裡的一列：一個資料夾、隱藏資料夾，或垃圾桶。
final class SidebarRow: NSView {
    let target: DropTarget
    let icon: SidebarIcon
    private let label = NSTextField(labelWithString: "")
    var isCurrent = false { didSet { paint() } }
    var isHovered = false { didSet { icon.isOpen = isHovered; paint() } }
    var onClick: (() -> Void)?

    init(target: DropTarget, title: String, icon kind: SidebarIcon.Kind, color: NSColor, tooltip: String) {
        self.target = target
        icon = SidebarIcon(kind, color: color)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        toolTip = tooltip
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)

        label.stringValue = title
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [icon, label] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 52),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.widthAnchor.constraint(equalToConstant: 40),
            icon.heightAnchor.constraint(equalToConstant: 36),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        paint()
    }
    required init?(coder: NSCoder) { fatalError() }

    func paint() {
        label.textColor = Look.ink
        icon.needsDisplay = true
        layer?.backgroundColor = isHovered ? Look.rowHover.cgColor
            : isCurrent ? Look.rowCurrent.cgColor : Look.row.cgColor
        layer?.borderColor = (isHovered ? Look.accent : Look.cover).cgColor
        layer?.borderWidth = isHovered ? 2 : isCurrent ? 1 : 0
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}

final class SidebarView: NSView {
    var onMode: ((Bool) -> Void)?
    let modes = ModeSwitch()
    var onOpen: ((URL) -> Void)?
    var onOpenTrash: (() -> Void)?
    var onOpenVault: (() -> Void)?
    var onUnpin: ((URL) -> Void)?
    let newButton = PillButton("＋ 新增分類", filled: true)
    let pinButton = PillButton("加入其他資料夾…")

    private let edge = NSView() // 正常模式沒有封面，用一條細線隔開
    private(set) var rows: [SidebarRow] = []
    private let stack = FlippedStack()
    private let scroll = NSScrollView()
    let vault = SidebarRow(target: .vault, title: "隱藏資料夾", icon: .lock, color: NSColor(hex: 0xC6B5EC),
                           tooltip: "把圖片拖到這裡加密藏起來，要密碼才打得開")
    let trash = SidebarRow(target: .trash, title: "垃圾桶", icon: .bin, color: NSColor(hex: 0xB9C0CC),
                           tooltip: "把圖片拖到這裡丟掉，可從垃圾桶救回")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        modes.onMode = { [weak self] in self?.onMode?($0) }
        modes.translatesAutoresizingMaskIntoConstraints = false
        addSubview(modes)
        edge.translatesAutoresizingMaskIntoConstraints = false
        edge.wantsLayer = true
        addSubview(edge)
        restyle()

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = stack
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        trash.onClick = { [weak self] in self?.onOpenTrash?() }

        vault.onClick = { [weak self] in self?.onOpenVault?() }
        for v in [scroll, newButton, pinButton, vault, trash] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                v.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            ])
        }
        NSLayoutConstraint.activate([
            edge.leadingAnchor.constraint(equalTo: leadingAnchor),
            edge.topAnchor.constraint(equalTo: topAnchor),
            edge.bottomAnchor.constraint(equalTo: bottomAnchor),
            edge.widthAnchor.constraint(equalToConstant: 1),
            modes.centerXAnchor.constraint(equalTo: centerXAnchor),
            modes.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            scroll.bottomAnchor.constraint(equalTo: newButton.topAnchor, constant: -10),
            newButton.bottomAnchor.constraint(equalTo: pinButton.topAnchor, constant: -8),
            pinButton.bottomAnchor.constraint(equalTo: vault.topAnchor, constant: -14),
            vault.bottomAnchor.constraint(equalTo: trash.topAnchor, constant: -8),
            trash.bottomAnchor.constraint(equalTo: modes.topAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func restyle() {
        layer?.backgroundColor = Look.side.cgColor
        edge.isHidden = !Look.plain
        edge.layer?.backgroundColor = Look.cover.cgColor
        modes.restyle()
        (rows + [vault, trash]).forEach { $0.paint() }
        [newButton, pinButton].forEach { $0.restyle() }
    }

    /// root 是原本打開的資料夾，subfolders 是它底下的分類，pinned 是使用者另外加入的。
    func show(root: URL?, subfolders: [URL], pinned: [URL], current: URL?, vaultOpen: Bool) {
        let entries: [(URL, SidebarIcon.Kind)] = [root].compactMap { $0 }.map { ($0, .album) }
            + subfolders.map { ($0, .folder) } + pinned.map { ($0, .pin) }
        if rows.map(\.target) != entries.map({ .folder($0.0) }) {
            rows.forEach { $0.removeFromSuperview() }
            rows = entries.enumerated().map { i, entry in
                let (url, kind) = entry
                let row = SidebarRow(target: .folder(url), title: FileManager.default.displayName(atPath: url.path),
                                     icon: kind, color: Look.tabs[i % Look.tabs.count], tooltip: url.path)
                row.onClick = { [weak self] in self?.onOpen?(url) }
                if kind == .pin {
                    let menu = NSMenu()
                    let item = NSMenuItem(title: "從分類欄移除（不會刪除資料夾）", action: #selector(unpin(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = url
                    menu.addItem(item)
                    row.menu = menu
                }
                stack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                return row
            }
        }
        rows.forEach { $0.isCurrent = $0.target == current.map { .folder($0) } }
        vault.isCurrent = vaultOpen
        vault.icon.isUnlocked = vaultOpen
    }

    @objc private func unpin(_ item: NSMenuItem) {
        if let url = item.representedObject as? URL { onUnpin?(url) }
    }

    /// 拖曳時標示游標底下的目標；傳 nil 代表拖曳結束。
    @discardableResult
    func hover(at windowPoint: CGPoint?) -> DropTarget? {
        var hit: SidebarRow?
        if let p = windowPoint, bounds.contains(convert(p, from: nil)) {
            if let fixed = [vault, trash].first(where: { $0.bounds.contains($0.convert(p, from: nil)) }) {
                hit = fixed
            } else if scroll.bounds.contains(scroll.convert(p, from: nil)) {
                hit = rows.first { $0.bounds.contains($0.convert(p, from: nil)) }
                nudge(at: p)
            }
        }
        (rows + [vault, trash]).forEach { $0.isHovered = $0 === hit }
        return hit?.target
    }

    /// 分類很多時，拖到清單上下緣會自動捲動。
    private func nudge(at windowPoint: CGPoint) {
        let clip = scroll.contentView
        let y = clip.convert(windowPoint, from: nil).y - clip.bounds.minY
        let limit = max(0, stack.frame.height - clip.bounds.height)
        let step: CGFloat = y < 24 ? -8 : y > clip.bounds.height - 24 ? 8 : 0
        guard step != 0 else { return }
        clip.scroll(to: CGPoint(x: 0, y: max(0, min(limit, clip.bounds.minY + step))))
        scroll.reflectScrolledClipView(clip)
    }
}
