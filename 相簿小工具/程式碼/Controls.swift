import AppKit

/// 左右撥的小開關：左邊粉色是相簿模式，右邊白色是正常模式。
final class ModeSwitch: NSView {
    var onMode: ((Bool) -> Void)?
    private let label = NSTextField(labelWithString: "mode")

    init() {
        super.init(frame: .zero)
        toolTip = "切換粉色／白色模式"
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel("白色模式")
        label.font = .systemFont(ofSize: 10)
        label.frame = NSRect(x: 0, y: 3, width: 32, height: 13)
        addSubview(label)
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: 70, height: 20) }

    func restyle() {
        label.textColor = Look.ink.withAlphaComponent(0.55)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let track = NSRect(x: 35, y: 2, width: 32, height: 16)
        let shape = NSBezierPath(roundedRect: track, xRadius: 8, yRadius: 8)
        let pink = NSColor(hex: 0xF6B3C3)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        pink.setFill()
        NSRect(x: track.minX, y: track.minY, width: 16, height: 16).fill()
        NSColor.white.setFill()
        NSRect(x: track.midX, y: track.minY, width: 16, height: 16).fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor(hex: 0xC9CCD4).setStroke()
        shape.stroke()
        // 圓鈕停在目前的那一邊
        let knob = NSBezierPath(ovalIn: NSRect(x: Look.plain ? track.midX : track.minX, y: track.minY, width: 16, height: 16))
        (Look.plain ? NSColor.white : pink).setFill()
        knob.fill()
        knob.lineWidth = 1.5
        Look.accent.withAlphaComponent(0.8).setStroke()
        knob.stroke()
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onMode?(!Look.plain) }
    }
    override func accessibilityPerformPress() -> Bool { onMode?(!Look.plain); return true }
    override func accessibilityValue() -> Any? { Look.plain ? 1 : 0 }
}

/// 分類欄邊上的三個點點：按一下收起來，再按一下拉出來。
final class EdgeDots: NSView {
    var onClick: (() -> Void)?
    private var isHovered = false { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        toolTip = "收起／拉出分類欄"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(toolTip)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 7, yRadius: 7)
        NSColor(white: 1, alpha: isHovered ? 1 : 0.85).setFill()
        pill.fill()
        Look.cover.setStroke()
        pill.stroke()
        (isHovered ? Look.accent : Look.ink.withAlphaComponent(0.5)).setFill()
        for i in -1...1 {
            NSBezierPath(ovalIn: NSRect(x: bounds.midX - 1.75, y: bounds.midY - 1.75 + CGFloat(i) * 8, width: 3.5, height: 3.5)).fill()
        }
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}
