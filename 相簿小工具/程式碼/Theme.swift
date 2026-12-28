import AppKit

// 顏色和字型都集中在這裡，想換配色改這個檔案就好。

extension NSColor {
    convenience init(hex: Int, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                  blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
}

enum Look {
    /// 正常模式：純白、沒有裝飾，適合給老師或同事看。關掉就是可愛模式。
    static var plain = UserDefaults.standard.bool(forKey: "plainMode")
    private static func pick(_ cute: Int, _ plainColor: Int) -> NSColor { NSColor(hex: plain ? plainColor : cute) }

    static var cover: NSColor { pick(0xF6B3C3, 0xDADDE3) }   // 相簿封面、框線
    static var side: NSColor { pick(0xFBFBFC, 0xFFFFFF) }    // 分類欄底色
    static var ink: NSColor { pick(0x4A4550, 0x33363C) }     // 文字
    static var accent: NSColor { pick(0xDD5B7B, 0x4A5260) }  // 強調
    static var row: NSColor { pick(0xF3F3F6, 0xF7F7F9) }     // 分類欄的一列
    static var rowCurrent: NSColor { pick(0xFFF1F4, 0xECEEF2) }
    static var rowHover: NSColor { pick(0xFFE6EC, 0xDFE4EC) }
    static let paper = NSColor(hex: 0xFFFFFF)                // 紙頁
    static let tapes = [0xA9DCCB, 0xFBDD8F, 0xAFD3F2, 0xF7A8BB, 0xCDBDF0].map { NSColor(hex: $0) }
    static let tabs = [0xF7A8BB, 0xFAD884, 0x9AD6C2, 0xA3CBEF, 0xC6B5EC].map { NSColor(hex: $0) }

    /// 手札體；沒有這個字型的電腦改用系統圓體。
    static func hand(_ size: CGFloat) -> NSFont {
        if plain { return .systemFont(ofSize: size * 0.8) }
        if let font = NSFont(name: "HannotateTC-W5", size: size) { return font }
        let base = NSFont.systemFont(ofSize: size, weight: .medium)
        return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }

    /// 每次開都一樣的「隨機」：同一張照片永遠有同樣的膠帶和傾斜。
    static func seed(_ text: String) -> Int {
        var h = text.utf8.reduce(UInt64(5381)) { ($0 &* 33) ^ UInt64($1) } // 再攪拌一次，讓「圖 1」「圖 2」差很多
        h = (h ^ (h >> 30)) &* 0xBF58_476D_1CE4_E5B9
        h = (h ^ (h >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((h ^ (h >> 31)) % 100_000)
    }

    static func image(_ size: CGSize, scale: CGFloat = 2, _ draw: @escaping (CGRect) -> Void) -> CGImage? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(CGRect(origin: .zero, size: size))
        return rep.cgImage
    }

    static func heart(in r: CGRect) -> NSBezierPath {
        let p = NSBezierPath()
        func at(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
        p.move(to: at(0.5, 0.05))
        p.curve(to: at(0.02, 0.66), controlPoint1: at(0.3, 0.22), controlPoint2: at(0.02, 0.4))
        p.curve(to: at(0.5, 0.76), controlPoint1: at(0.02, 1.02), controlPoint2: at(0.42, 1.04))
        p.curve(to: at(0.98, 0.66), controlPoint1: at(0.58, 1.04), controlPoint2: at(0.98, 1.02))
        p.curve(to: at(0.5, 0.05), controlPoint1: at(0.98, 0.4), controlPoint2: at(0.7, 0.22))
        p.close()
        return p
    }

    static func star(in r: CGRect) -> NSBezierPath {
        let p = NSBezierPath()
        for i in 0..<10 {
            let a = CGFloat(i) * .pi / 5 + .pi / 2, d: CGFloat = i % 2 == 0 ? 0.48 : 0.25
            let q = NSPoint(x: r.midX + cos(a) * d * r.width, y: r.midY + sin(a) * d * r.height)
            i == 0 ? p.move(to: q) : p.line(to: q)
        }
        p.close()
        p.lineJoinStyle = .round
        return p
    }

    /// 貼紙：愛心、星星、小花、兔兔，外面一圈白邊。
    static let stickers: [CGImage] = (0..<4).compactMap { kind in
        image(CGSize(width: 40, height: 40)) { full in
            let r = full.insetBy(dx: 6, dy: 6)
            func sticker(_ path: NSBezierPath, _ color: NSColor) {
                path.lineJoinStyle = .round
                path.lineWidth = 6
                NSColor.white.set()
                path.stroke()
                color.setFill()
                path.fill()
            }
            func eyes(_ y: CGFloat, _ gap: CGFloat = 5) {
                ink.setFill()
                for s in [-1.0, 1.0] { NSBezierPath(ovalIn: NSRect(x: r.midX + s * gap - 1.3, y: y, width: 2.6, height: 3)).fill() }
            }
            switch kind {
            case 0: sticker(heart(in: r), NSColor(hex: 0xF27F9B)); eyes(r.midY + 2)
            case 1: sticker(star(in: r.insetBy(dx: -1, dy: -1)), NSColor(hex: 0xFBC27F)); eyes(r.midY, 4)
            case 2:
                let petals = NSBezierPath()
                for i in 0..<5 {
                    let a = CGFloat(i) * 2 * .pi / 5 + .pi / 2
                    petals.appendOval(in: NSRect(x: r.midX + cos(a) * 8 - 6.5, y: r.midY + sin(a) * 8 - 6.5, width: 13, height: 13))
                }
                sticker(petals, NSColor(hex: 0xE5B4E2))
                NSColor(hex: 0xFFE3A8).setFill()
                NSBezierPath(ovalIn: NSRect(x: r.midX - 5, y: r.midY - 5, width: 10, height: 10)).fill()
            default:
                let bunny = NSBezierPath()
                bunny.appendRoundedRect(NSRect(x: r.midX - 9, y: r.midY - 2, width: 7, height: 17), xRadius: 3.5, yRadius: 3.5)
                bunny.appendRoundedRect(NSRect(x: r.midX + 2, y: r.midY - 2, width: 7, height: 17), xRadius: 3.5, yRadius: 3.5)
                bunny.appendOval(in: NSRect(x: r.midX - 12, y: r.minY, width: 24, height: 19))
                sticker(bunny, NSColor(hex: 0xFFD3DD))
                eyes(r.minY + 9)
                accent.setFill()
                NSBezierPath(ovalIn: NSRect(x: r.midX - 1.4, y: r.minY + 6, width: 2.8, height: 2.2)).fill()
            }
        }
    }

    /// 紙膠帶：半透明、斜紋、兩端鋸齒。
    static let tapeImages: [CGImage] = tapes.compactMap { color in
        image(CGSize(width: 110, height: 26)) { r in
            let edge = NSBezierPath()
            edge.move(to: NSPoint(x: 4, y: 0))
            edge.line(to: NSPoint(x: r.maxX - 4, y: 0))
            for i in 0...6 { edge.line(to: NSPoint(x: r.maxX - (i % 2 == 0 ? 4 : 0), y: CGFloat(i) * r.height / 6)) }
            for i in (0...6).reversed() { edge.line(to: NSPoint(x: i % 2 == 0 ? 4 : 0, y: CGFloat(i) * r.height / 6)) }
            edge.close()
            edge.addClip()
            color.withAlphaComponent(0.85).setFill()
            r.fill()
            NSColor(white: 1, alpha: 0.4).setStroke()
            for x in stride(from: CGFloat(-20), to: r.width, by: 13) {
                let line = NSBezierPath()
                line.lineWidth = 4
                line.move(to: NSPoint(x: x, y: -2))
                line.line(to: NSPoint(x: x + 20, y: r.height + 2))
                line.stroke()
            }
        }
    }
}

// MARK: - 有表情的小圖示

final class SidebarIcon: NSView {
    enum Kind: Equatable { case album, folder, pin, lock, bin }
    let kind: Kind
    let color: NSColor
    var isOpen = false { didSet { needsDisplay = true } } // 圖片拖到上面時打開、張嘴
    var isUnlocked = false { didSet { needsDisplay = true } }

    init(_ kind: Kind, color: NSColor) {
        self.kind = kind
        self.color = color
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        // 以 40×36 的格子畫，再縮放到實際大小
        let t = NSAffineTransform()
        t.scaleX(by: bounds.width / 40, yBy: bounds.height / 36)
        t.concat()
        let color = Look.plain ? NSColor(hex: 0xB4BBC7) : self.color
        let deep = color.blended(withFraction: 0.28, of: Look.ink) ?? color
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ c: NSColor) {
            c.setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r).fill()
        }
        var faceY: CGFloat = 12
        switch kind {
        case .folder, .pin:
            box(4, 14, 16, 18, 4, deep)
            box(4, 5, 32, 22, 5, deep)
            box(3, 3, 34, isOpen ? 16 : 21, 5, color)
            if kind == .pin { box(27, 22, 9, 9, 4.5, Look.accent) }
        case .album:
            box(5, 3, 30, 30, 5, deep)
            box(9, 3, 26, 30, 4, color)
            if Look.plain {
                box(14, 12, 16, 13, 2, NSColor(white: 1, alpha: 0.8))
            } else {
                NSColor.white.withAlphaComponent(0.8).setFill()
                Look.heart(in: NSRect(x: 17.5, y: 22, width: 9, height: 8)).fill()
            }
            faceY = 13
        case .lock:
            let shackle = NSBezierPath()
            shackle.lineWidth = 4
            shackle.lineCapStyle = .round
            shackle.move(to: NSPoint(x: 12, y: 20))
            shackle.line(to: NSPoint(x: 12, y: 24))
            shackle.appendArc(withCenter: NSPoint(x: 20, y: 24), radius: 8, startAngle: 180, endAngle: 0, clockwise: true)
            if !isUnlocked { shackle.line(to: NSPoint(x: 28, y: 20)) }
            deep.setStroke()
            shackle.stroke()
            box(6, 2, 28, 21, 6, color)
        case .bin:
            let body = NSBezierPath()
            body.move(to: NSPoint(x: 8, y: 25))
            body.line(to: NSPoint(x: 11, y: 5))
            body.appendArc(from: NSPoint(x: 11.3, y: 2), to: NSPoint(x: 20, y: 2), radius: 3)
            body.appendArc(from: NSPoint(x: 28.7, y: 2), to: NSPoint(x: 29, y: 5), radius: 3)
            body.line(to: NSPoint(x: 32, y: 25))
            body.close()
            color.setFill()
            body.fill()
            NSGraphicsContext.saveGraphicsState()
            if isOpen { // 蓋子打開
                let lid = NSAffineTransform()
                lid.translateX(by: 6, yBy: 28)
                lid.rotate(byDegrees: 22)
                lid.translateX(by: -6, yBy: -27)
                lid.concat()
            }
            box(5, 26, 30, 4, 2, deep)
            box(16, 29, 8, 4, 2, deep)
            NSGraphicsContext.restoreGraphicsState()
            faceY = 14
        }
        if Look.plain { return }
        // 表情：眼睛、腮紅、嘴巴
        Look.ink.setFill()
        for x in [14.5, 25.5] { NSBezierPath(ovalIn: NSRect(x: x - 1.4, y: faceY, width: 2.8, height: 3.2)).fill() }
        NSColor(hex: 0xF0708F, alpha: 0.45).setFill()
        for x in [10.8, 29.2] { NSBezierPath(ovalIn: NSRect(x: x - 2, y: faceY - 3.2, width: 4, height: 2.6)).fill() }
        Look.ink.set()
        if isOpen {
            NSBezierPath(ovalIn: NSRect(x: 17.6, y: faceY - 5.4, width: 4.8, height: 5)).fill()
        } else {
            let smile = NSBezierPath()
            smile.lineWidth = 1.3
            smile.lineCapStyle = .round
            smile.appendArc(withCenter: NSPoint(x: 20, y: faceY - 0.6), radius: 2.4, startAngle: 200, endAngle: 340)
            smile.stroke()
        }
    }
}

/// 圓角按鈕
final class PillButton: NSButton {
    private var filled = false
    convenience init(_ title: String, filled: Bool = false) {
        self.init(title: title, target: nil, action: nil)
        self.filled = filled
        isBordered = false
        wantsLayer = true
        refusesFirstResponder = true
        restyle()
    }
    func setText(_ text: String) {
        title = text
        restyle()
        invalidateIntrinsicContentSize()
    }
    func restyle() {
        let color = filled ? NSColor.white : Look.ink
        attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: color])
        layer?.backgroundColor = (filled ? Look.accent : NSColor.white).cgColor
        layer?.borderColor = Look.cover.cgColor
        layer?.borderWidth = filled ? 0 : 1
    }
    override var intrinsicContentSize: NSSize {
        let s = super.intrinsicContentSize
        return NSSize(width: s.width + 32, height: 32)
    }
    override func layout() {
        super.layout()
        layer?.cornerRadius = 8
    }
    override var isHighlighted: Bool { didSet { alphaValue = isHighlighted ? 0.6 : 1 } }
}
