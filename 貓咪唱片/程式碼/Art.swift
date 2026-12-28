import AppKit

// 唱片機、唱片和弧形文字。貓咪在 Cat.swift。

extension NSColor {
    convenience init(hex: Int, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                  blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
}

enum Art {
    static let pink = NSColor(hex: 0xF0A9B6)
    static let vinyl = NSColor(hex: 0x26232B)

    static let discRadius: CGFloat = 62
    static let labelRadius: CGFloat = 26

    static func image(_ size: CGSize, scale: CGFloat = 2, _ draw: (CGContext) -> Void) -> CGImage {
        let c = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        draw(c)
        NSGraphicsContext.restoreGraphicsState()
        return c.makeImage()!
    }

    private static func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h), transform: nil)
    }

    private static func fill(_ c: CGContext, _ path: CGPath, _ color: NSColor) {
        c.setFillColor(color.cgColor)
        c.addPath(path)
        c.fillPath()
    }

    /// 在形狀裡面塗漸層
    private static func shade(_ c: CGContext, _ path: CGPath, _ colors: [Int], from: CGPoint, to: CGPoint) {
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors.map { NSColor(hex: $0).cgColor } as CFArray, locations: nil)!
        c.saveGState()
        c.addPath(path)
        c.clip()
        c.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }

    // MARK: 唱片

    /// 會轉的部分：唱片本體和溝紋
    static func disc() -> CGImage {
        let r = discRadius
        return image(CGSize(width: r * 2, height: r * 2)) { c in
            func ring(_ radius: CGFloat, _ width: CGFloat, _ color: NSColor, _ from: CGFloat = 0, _ to: CGFloat = .pi * 2) {
                c.setStrokeColor(color.cgColor)
                c.setLineWidth(width)
                c.addArc(center: CGPoint(x: r, y: r), radius: radius, startAngle: from, endAngle: to, clockwise: false)
                c.strokePath()
            }
            fill(c, oval(r, r, r * 2, r * 2), vinyl)
            ring(r - 1.2, 1.6, NSColor(white: 1, alpha: 0.22))
            for g in stride(from: labelRadius + 5, to: r - 4, by: 2.4) { ring(g, 0.7, NSColor(white: 1, alpha: 0.09)) }
            for (i, g) in [r - 7, r - 13, labelRadius + 9].enumerated() { // 幾段亮一點的溝紋，看得出在轉
                ring(g, 1, NSColor(white: 1, alpha: 0.3), CGFloat(i) * 2.1, CGFloat(i) * 2.1 + 0.9)
            }
        }
    }

    /// 不會轉的反光
    static func sheen() -> CGImage {
        let r = discRadius
        return image(CGSize(width: r * 2, height: r * 2)) { c in
            c.addEllipse(in: CGRect(x: 1, y: 1, width: r * 2 - 2, height: r * 2 - 2))
            c.addEllipse(in: CGRect(x: r - labelRadius, y: r - labelRadius, width: labelRadius * 2, height: labelRadius * 2))
            c.clip(using: .evenOdd)
            for middle in [0.27, 1.27] as [CGFloat] { // 左上、右下兩道，用很多細扇形疊出漸層
                for i in 0..<60 {
                    let t = CGFloat(i) / 59 - 0.5, from = (middle + t * 0.24) * .pi + .pi / 2
                    c.setFillColor(NSColor(white: 1, alpha: 0.2 * pow(cos(t * .pi), 2)).cgColor)
                    c.move(to: CGPoint(x: r, y: r))
                    c.addArc(center: CGPoint(x: r, y: r), radius: r, startAngle: from, endAngle: from + 0.24 * .pi / 59, clockwise: false)
                    c.fillPath()
                }
            }
        }
    }

    /// 唱片中間的圓標：專輯封面；沒有封面就放播放器的圖示
    static func label(cover: NSImage?, icon: NSImage?) -> CGImage {
        let r = labelRadius
        return image(CGSize(width: r * 2, height: r * 2)) { c in
            let full = CGRect(x: 0, y: 0, width: r * 2, height: r * 2)
            c.addEllipse(in: full)
            c.clip()
            pink.setFill()
            full.fill()
            if let cover {
                cover.draw(in: full)
            } else if let icon {
                icon.draw(in: full.insetBy(dx: 9, dy: 9))
            }
            c.setStrokeColor(NSColor(white: 1, alpha: 0.85).cgColor)
            c.setLineWidth(3)
            c.strokeEllipse(in: full)
            fill(c, oval(r, r, 9, 9), NSColor(white: 1, alpha: 0.9))
            fill(c, oval(r, r, 5.5, 5.5), vinyl)
        }
    }

    // MARK: 唱片機

    static let deckSize = CGSize(width: 180, height: 156)
    static let discCenter = CGPoint(x: 78, y: 78)       // 唱針在右邊多出來的空間不影響唱片置中
    static let armPivot = CGPoint(x: 152, y: 121)
    static let armSize = CGSize(width: 40, height: 126)
    static let armAnchor = CGPoint(x: 20, y: 98)
    static let armScale: CGFloat = 0.82

    /// 正面看的唱盤：唱片外面一圈金屬邊，和唱針的圓座
    static func platter() -> CGImage {
        image(deckSize) { c in
            func ring(_ o: CGPoint, _ d: CGFloat, _ colors: [Int]) {
                shade(c, oval(o.x, o.y, d, d), colors, from: CGPoint(x: o.x - d * 0.35, y: o.y + d * 0.35), to: CGPoint(x: o.x + d * 0.35, y: o.y - d * 0.35))
            }
            func shadow(_ o: CGPoint, _ d: CGFloat) {
                c.saveGState()
                c.setShadow(offset: CGSize(width: 0, height: -5), blur: 12, color: NSColor(white: 0, alpha: 0.45).cgColor)
                fill(c, oval(o.x, o.y, d, d), .black)
                c.restoreGState()
            }
            shadow(discCenter, discRadius * 2 + 8)
            ring(discCenter, discRadius * 2 + 8, [0xFDFDFE, 0xA9A6AF, 0xF1F0F4, 0x8C8991])
            fill(c, oval(discCenter.x, discCenter.y, discRadius * 2 + 2, discRadius * 2 + 2), NSColor(hex: 0x131215))
            shadow(armPivot, 24)
            ring(armPivot, 24, [0xFDFDFE, 0xA9A6AF, 0xDAD8DF])
            ring(armPivot, 17, [0x3A373F, 0x6B6871])
        }
    }

    /// 金屬唱臂，停在播放前的位置（往下指）；轉動由圖層負責
    static func arm() -> CGImage {
        image(armSize) { c in
            let o = armAnchor
            c.setShadow(offset: CGSize(width: -3, height: -5), blur: 5, color: NSColor(white: 0, alpha: 0.5).cgColor)
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            let rod = CGMutablePath()
            rod.move(to: CGPoint(x: o.x, y: o.y + 14))
            rod.addLine(to: CGPoint(x: o.x, y: 44))
            rod.addQuadCurve(to: CGPoint(x: o.x - 3.5, y: 30), control: CGPoint(x: o.x, y: 36))
            c.setLineCap(.butt)
            for (w, color) in [(3, 0x6B6871), (1.9, 0xC9C7CE), (0.7, 0xFFFFFF)] as [(CGFloat, Int)] {
                c.setStrokeColor(NSColor(hex: color).cgColor)
                c.setLineWidth(w)
                c.addPath(rod)
                c.strokePath()
            }
            func block(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ colors: [Int]) {
                shade(c, CGPath(roundedRect: CGRect(x: x - w / 2, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil), colors,
                      from: CGPoint(x: x - w / 2, y: 0), to: CGPoint(x: x + w / 2, y: 0))
            }
            block(o.x, o.y + 9, 10, 10, 2, [0x3A373F, 0xE3E1E8, 0x8C8991, 0x3A373F]) // 配重
            block(o.x, o.y - 5, 8, 10, 2.5, [0x55525A, 0xF7F6F9, 0x7D7A83])            // 軸承
            c.saveGState()                                                              // 唱頭
            c.translateBy(x: o.x - 3.5, y: 31)
            c.rotate(by: -0.3)
            block(0, -13, 6.5, 14, 1.4, [0x17161A, 0x4C4951, 0x1F1D22])
            block(4.2, -9, 2.6, 1.6, 0.6, [0x8C8991, 0xE3E1E8])
            c.restoreGState()
            c.endTransparencyLayer()
        }
    }

    /// 粉紅色的貓腳印，描白邊，深淺桌面都看得到
    static func paw() -> CGImage {
        image(CGSize(width: 22, height: 22), scale: 3) { c in
            let pads = CGMutablePath()
            pads.move(to: CGPoint(x: 11, y: 11.5)) // 大肉球
            pads.addCurve(to: CGPoint(x: 11, y: 4.6), control1: CGPoint(x: 18.5, y: 11.5), control2: CGPoint(x: 17, y: 2))
            pads.addCurve(to: CGPoint(x: 11, y: 11.5), control1: CGPoint(x: 5, y: 2), control2: CGPoint(x: 3.5, y: 11.5))
            pads.closeSubpath()
            for (x, y) in [(4.6, 12.2), (8.6, 16), (13.4, 16), (17.4, 12.2)] as [(CGFloat, CGFloat)] { pads.addPath(oval(x, y, 3.7, 4.9)) }
            c.setLineJoin(.round)
            c.setLineWidth(2.4)
            c.setStrokeColor(NSColor(white: 1, alpha: 0.95).cgColor)
            c.setShadow(offset: .zero, blur: 3, color: NSColor(white: 0, alpha: 0.35).cgColor)
            c.addPath(pads)
            c.strokePath()
            c.setShadow(offset: .zero, blur: 0, color: nil)
            fill(c, pads, NSColor(hex: 0xEE9AAA))
        }
    }

    /// 沿著唱片前緣彎曲的文字，回傳圖片和文字佔的角度
    static func arcText(_ text: String, size: CGFloat, weight: NSFont.Weight, radius: CGFloat) -> (CGImage, CGFloat) {
        let r = discRadius
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor.white]))
        let baseline = radius + size * 0.36
        let total = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) / radius
        let picture = image(CGSize(width: r * 2, height: r * 2)) { c in
            c.translateBy(x: r, y: r)
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                for i in 0..<CTRunGetGlyphCount(run) {
                    let one = CFRange(location: i, length: 1)
                    var pos = CGPoint.zero
                    CTRunGetPositions(run, one, &pos)
                    let half = CGFloat(CTRunGetTypographicBounds(run, one, nil, nil, nil)) / 2
                    let angle = (pos.x + half) / radius - total / 2
                    if abs(angle) > .pi * 0.95 { continue } // 繞超過一圈就不畫了
                    c.saveGState()
                    c.rotate(by: angle)
                    c.textMatrix = .identity
                    c.translateBy(x: -half - pos.x, y: -baseline)
                    CTRunDraw(run, c, one)
                    c.restoreGState()
                }
            }
        }
        return (picture, min(total, .pi * 1.9))
    }
}
