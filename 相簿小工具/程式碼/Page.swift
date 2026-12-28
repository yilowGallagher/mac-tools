import AppKit

/// 相簿裡的一頁：一頁紙，用紙膠帶貼著一張寫了時間的拍立得，下面是檔名和貼紙。
final class PageLayer: CALayer {
    private let print = CALayer()   // 拍立得
    private let photo = CALayer()
    private let tape = CALayer()
    private let sticker = CALayer()
    private let time = CATextLayer() // 寫在拍立得下方的時間
    private let caption = CATextLayer()
    private let number = CATextLayer()
    private let shade = CALayer()   // 翻頁時的陰影
    private let tilt: CGFloat

    static var border: CGFloat { Look.plain ? 0 : 14 }
    static var bottom: CGFloat { Look.plain ? 0 : 46 } // 拍立得下方的寬白邊
    static let captionHeight: CGFloat = 46
    init(title: String, page: Int, scale: CGFloat) {
        let seed = Look.seed(title)
        tilt = Look.plain ? 0 : (CGFloat(seed % 7) - 3) * 0.28 * .pi / 180 // 最多歪不到 1 度
        super.init()
        anchorPoint = CGPoint(x: 0, y: 0.5) // 以左邊的裝訂處為軸翻頁
        backgroundColor = Look.paper.cgColor
        cornerRadius = Look.plain ? 0 : 14
        maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        shadowColor = Look.ink.cgColor
        shadowOpacity = Look.plain ? 0 : 0.18
        shadowRadius = 5
        shadowOffset = CGSize(width: 2, height: -2)

        print.backgroundColor = NSColor.white.cgColor
        print.shadowColor = Look.ink.cgColor
        print.shadowOpacity = Look.plain ? 0.16 : 0.28 // 正常模式也留一點，白底的圖才看得出邊界
        print.shadowRadius = 6
        print.shadowOffset = CGSize(width: 0, height: -3)
        photo.contentsGravity = .resize
        photo.minificationFilter = .trilinear
        tape.contents = Look.tapeImages[seed / 7 % Look.tapeImages.count]
        sticker.contents = Look.stickers[seed / 31 % Look.stickers.count]

        for (text, string, size) in [(caption, title, 16.0), (number, "\(page)", 13.0), (time, "", 19.0)] {
            text.string = string
            text.font = Look.hand(size)
            text.fontSize = size
            text.foregroundColor = Look.ink.cgColor
            text.alignmentMode = .center
            text.truncationMode = .middle
            text.contentsScale = scale
        }
        shade.backgroundColor = NSColor(hex: 0x4A4550).cgColor
        shade.opacity = 0
        for decoration in [sticker, time, tape] where Look.plain { decoration.opacity = 0 }
        shade.cornerRadius = 14
        shade.maskedCorners = maskedCorners

        addSublayer(caption)
        addSublayer(number)
        addSublayer(sticker)
        addSublayer(print)
        print.addSublayer(photo)
        print.addSublayer(time)
        print.addSublayer(tape)
        addSublayer(shade)
    }
    override init(layer: Any) { tilt = 0; super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    /// 照片可以用的範圍（頁面座標）
    static func photoArea(in size: CGSize) -> CGRect {
        if Look.plain {
            return CGRect(x: 24, y: captionHeight, width: max(40, size.width - 48), height: max(40, size.height - captionHeight - 20))
        }
        return CGRect(x: 44, y: captionHeight + bottom,
               width: max(40, size.width - 44 - 26), height: max(40, size.height - captionHeight - bottom - border - 20))
    }

    func layout(page rect: CGRect, image: CGImage?, fitted: CGSize, zoom: CGFloat, pan: CGPoint, faded: Bool, taken: String) {
        bounds = CGRect(origin: .zero, size: rect.size)
        position = CGPoint(x: rect.minX, y: rect.midY)
        shadowPath = CGPath(rect: bounds, transform: nil)
        shade.frame = bounds

        caption.frame = CGRect(x: 100, y: 10, width: max(0, bounds.width - 200), height: 26)
        number.frame = CGRect(x: bounds.width - 70, y: 11, width: 44, height: 22)

        sticker.frame = CGRect(x: 48, y: 6, width: 36, height: 36)

        guard let image else { print.isHidden = true; return }
        print.isHidden = false
        print.opacity = faded ? 0.25 : 1
        photo.contents = image
        let area = PageLayer.photoArea(in: rect.size), b = PageLayer.border, low = PageLayer.bottom
        let size = CGSize(width: fitted.width * zoom, height: fitted.height * zoom)
        print.bounds = CGRect(x: 0, y: 0, width: max(size.width, Look.plain ? 0 : 170) + b * 2, height: size.height + b + low) // 圖很小時也要寫得下時間
        print.shadowPath = CGPath(rect: print.bounds, transform: nil)
        print.position = CGPoint(x: area.midX + pan.x, y: area.midY + pan.y + (b - low) / 2)
        // 放大看細節時擺正
        print.setAffineTransform(zoom > 1 ? .identity : CGAffineTransform(rotationAngle: tilt))
        photo.frame = CGRect(x: (print.bounds.width - size.width) / 2, y: low, width: size.width, height: size.height)
        time.string = taken
        time.frame = CGRect(x: b, y: (low - 28) / 2, width: print.bounds.width - b * 2, height: 28)
        let w = min(110, max(50, print.bounds.width * 0.5))
        tape.isHidden = zoom > 1
        tape.bounds = CGRect(x: 0, y: 0, width: w, height: 26)
        tape.position = CGPoint(x: print.bounds.midX, y: print.bounds.maxY)
        tape.setAffineTransform(CGAffineTransform(rotationAngle: tilt * 3 - 0.03))
    }

    /// 正常模式的翻頁：整頁左右滑動。offset 以頁為單位。
    func slide(_ offset: CGFloat) {
        transform = CATransform3DMakeTranslation(offset * bounds.width, 0, 0)
    }

    /// turn 為 0 時平放，1 時完全翻過去；頁緣會跟著手指走。
    func turn(_ turn: CGFloat, shadow: CGFloat) {
        shade.opacity = Float(shadow)
        guard turn > 0 else { transform = CATransform3DIdentity; return }
        var t = CATransform3DIdentity
        t.m34 = -1 / max(1, bounds.width * 3.5)
        transform = CATransform3DRotate(t, -acos(1 - min(turn, 1)), 0, 1, 0)
    }
}

/// 相簿的封面、內頁厚度和左邊的線圈。
final class BookLayer: CALayer {
    let pages = CALayer()
    private let stitch = CAShapeLayer()
    private let sheets = [CALayer(), CALayer()]
    private let rings = CALayer()

    override init() {
        super.init()
        restyle()
        stitch.fillColor = nil
        stitch.strokeColor = NSColor(white: 1, alpha: 0.7).cgColor
        stitch.lineWidth = 1.5
        stitch.lineDashPattern = [8, 7]
        stitch.lineCap = .round
        addSublayer(stitch)
        for (i, sheet) in sheets.enumerated() {
            sheet.backgroundColor = NSColor(hex: i == 0 ? 0xE9E9EE : 0xF6F6F9).cgColor
            sheet.cornerRadius = 14
            sheet.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
            addSublayer(sheet)
        }
        addSublayer(pages)
        rings.zPosition = 3000 // 線圈永遠壓在翻起來的頁面上
        addSublayer(rings)
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    func restyle() {
        backgroundColor = (Look.plain ? Look.paper : Look.cover).cgColor
        for part in [stitch, rings] + sheets { part.isHidden = Look.plain }
    }

    static func pageRect(in bounds: CGRect) -> CGRect {
        if Look.plain { return bounds }
        return CGRect(x: 34, y: 24, width: max(100, bounds.width - 34 - 28), height: max(100, bounds.height - 24 - 18))
    }

    func arrange(in rect: CGRect) {
        guard rect != frame else { return }
        frame = rect
        pages.frame = bounds
        stitch.frame = bounds
        stitch.path = CGPath(roundedRect: bounds.insetBy(dx: 9, dy: 9), cornerWidth: 16, cornerHeight: 16, transform: nil)
        let page = BookLayer.pageRect(in: bounds)
        sheets[0].frame = page.offsetBy(dx: 7, dy: -7)
        sheets[1].frame = page.offsetBy(dx: 3.5, dy: -3.5)

        rings.frame = bounds
        rings.sublayers?.forEach { $0.removeFromSuperlayer() }
        let count = max(3, Int(page.height / 46)), gap = page.height / CGFloat(count)
        for i in 0..<count {
            let y = page.minY + (CGFloat(i) + 0.5) * gap
            let hole = CALayer()
            hole.backgroundColor = NSColor(hex: 0xD5D5DC).cgColor
            hole.frame = CGRect(x: page.minX + 11, y: y - 5, width: 10, height: 10)
            hole.cornerRadius = 5
            let ring = CAGradientLayer()
            ring.colors = [NSColor.white.cgColor, NSColor(hex: 0xB4B4BF).cgColor]
            ring.frame = CGRect(x: page.minX - 14, y: y - 3.5, width: 32, height: 7)
            ring.cornerRadius = 3.5
            ring.shadowColor = Look.ink.cgColor
            ring.shadowOpacity = 0.25
            ring.shadowRadius = 1.5
            ring.shadowOffset = CGSize(width: 0, height: -1.5)
            rings.addSublayer(hole)
            rings.addSublayer(ring)
        }
    }

    func fadeRings(_ hidden: Bool) { rings.isHidden = hidden || Look.plain }
}
