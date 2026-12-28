import AppKit

enum Mode: Int { case record, lyrics, sleep }

/// 貓咪正在做的事
enum Act {
    case run, sleep, rise, lie, stand, walk, stretch
    case wave, lickPaw, roll, yawn, pounce, lickBack, lickChest, lickFoot, scratch
    /// 被叫醒後隨機挑一個
    static let tricks = CatArt.tricks.keys.filter { $0 != .scratch } // 抓牆只在牆邊做
    /// 每個動作做多久（秒）
    var seconds: Double { Film.of(self).total }
}

/// 一段動作的分鏡：每張圖停多久、花多久融進下一張
struct Film {
    private(set) var images: [CGImage] = [], times: [Double] = [], total = 0.0

    mutating func add(_ image: CGImage, _ seconds: Double, blend: Double = 0.04) {
        images += [image, image]
        times += [total, total + max(0.001, seconds - blend)]
        total += seconds
    }
    mutating func add(_ list: [CGImage], each seconds: Double) { list.forEach { add($0, seconds) } }

    private static var made: [Act: Film] = [:]
    static func of(_ act: Act) -> Film {
        if let film = made[act] { return film }
        let film = make(act)
        made[act] = film
        return film
    }

    private static func make(_ act: Act) -> Film {
        var f = Film()
        let frames = CatArt.tricks[act] ?? [CatArt.stand]
        func loop(_ step: Double, _ rounds: Int) { for _ in 0..<rounds { f.add(frames, each: step) } }
        switch act {
        case .rise: // 抬頭看一下，前腳撐起，後腳站直
            f.add(CatArt.sleep, 0.3, blend: 0.3)
            f.add(CatArt.lie, 0.6, blend: 0.12)
            f.add(CatArt.up.dropLast(), each: 0.13)
            f.add(CatArt.up.last!, 0.24, blend: 0.14) // 尾巴慢慢揚起
            f.add(CatArt.stand, 0.1)
        case .lie:
            f.add(CatArt.stand, 0.2, blend: 0.14)
            f.add(CatArt.up.reversed(), each: 0.13)
            f.add(CatArt.lie, 0.8, blend: 0.35)
            f.add(CatArt.sleep, 0.1)
        case .scratch: // 一步步站起身，抓一抓，再慢慢放下來
            f.add(CatArt.stand, 0.2)
            f.add(CatArt.rear, each: 0.085)
            loop(0.13, 10)
            f.add(CatArt.rear.reversed(), each: 0.095)
            f.add(CatArt.stand, 0.2)
        case .roll: // 從睡覺直接翻過去，玩完再趴回來睡
            f.add(CatArt.sleep, 0.3, blend: 0.3)
            f.add(CatArt.lie, 0.6, blend: 0.14)
            f.add(CatArt.over, each: 0.11)
            loop(0.3, 4)
            f.add(frames[0], 0.35, blend: 0.2)
            f.add(CatArt.lie, 0.7, blend: 0.35)
            f.add(CatArt.sleep, 0.1)
        case .wave, .lickPaw, .yawn, .lickChest, .lickFoot: // 先坐下
            f.add(CatArt.stand, 0.15)
            f.add(CatArt.sit.dropLast(), each: 0.09)
            f.add(CatArt.sit.last!, 0.2, blend: 0.14)
            if act == .yawn { // 嘴巴張開再合起來，不重複
                f.add(frames, each: 0.22)
                f.add(frames.last!, 0.8)
                f.add(frames.reversed(), each: 0.16)
            } else { loop(0.16, 6) }
            f.add(frames[0], 0.25, blend: 0.14)
            f.add(CatArt.sit.reversed(), each: 0.09)
            f.add(CatArt.stand, 0.15)
        default:
            f.add(CatArt.stand, 0.3, blend: 0.2)
            loop(0.17, 6)
            f.add(frames[0], 0.3, blend: 0.2)
            f.add(CatArt.stand, 0.1)
        }
        return f
    }
}

/// 整個小工具的畫面：唱片和貓、泡泡歌詞、睡覺的貓。
/// 動畫都交給系統的圖層處理，幾乎不吃 CPU。
final class WidgetView: NSView {
    static let size = CGSize(width: 300, height: 250)
    private static let deckOrigin = CGPoint(x: 72, y: 0) // 唱片中心剛好在視窗正中間

    var onClick: (() -> Void)?
    var onMoved: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onDragStart: (() -> Void)?
    private var waiting: DispatchWorkItem?   // 點了一下，等等看有沒有第二下
    private(set) var mode = Mode.record
    private(set) var isPlaying = false
    private(set) var isDragging = false

    private let deck = CALayer(), arm = CALayer()
    private let stage = CALayer()        // 唱片整組（壓扁時一起變形）
    private let spinner = CALayer()      // 會轉的部分
    private let label = CALayer()
    private let words = CALayer(), wordsSpinner = CALayer() // 歌名和歌手：跟著唱片轉，但只有下方那一段看得到
    private let catHolder = CALayer(), catFlip = CALayer(), cat = CALayer() // 由外到內：位置和大小、朝向、動作
    private(set) var act = Act.sleep
    private let viewport = CALayer(), column = CALayer()
    private let zzz = CALayer()
    private let quiet = CALayer(), note = CATextLayer(), peekWindow = CALayer(), head = CALayer() // 沒歌詞時：貓咪探頭、♪ 和往上飄的腳印
    private var paws: [CALayer] = []
    private var quietRows: Set<Int> = []

    private var lyrics: Lyrics?
    private var rows: [(layer: CALayer, middle: CGFloat, width: CGFloat)] = []
    private var currentRow = -1
    private var pressed: (mouse: NSPoint, origin: NSPoint)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: 建立圖層

    private func build() {
        let r = Art.discRadius, disc = CGRect(x: 0, y: 0, width: r * 2, height: r * 2)
        func add(_ child: CALayer, to parent: CALayer, frame: CGRect, image: CGImage? = nil) {
            child.frame = frame
            child.contents = image
            child.contentsScale = 2
            parent.addSublayer(child)
        }
        add(deck, to: layer!, frame: CGRect(origin: Self.deckOrigin, size: Art.deckSize), image: Art.platter())
        stage.bounds = disc
        layer!.addSublayer(stage)
        add(spinner, to: stage, frame: disc, image: Art.disc())
        add(label, to: spinner, frame: CGRect(x: r - Art.labelRadius, y: r - Art.labelRadius, width: Art.labelRadius * 2, height: Art.labelRadius * 2),
            image: Art.label(cover: nil, icon: nil))
        add(words, to: stage, frame: disc)
        add(wordsSpinner, to: words, frame: disc)
        let window = CAGradientLayer() // 不會轉的扇形遮罩：正下方最清楚，往兩側淡掉
        window.type = .conic
        window.frame = disc
        window.startPoint = CGPoint(x: 0.5, y: 0.5)
        window.endPoint = CGPoint(x: 0.5, y: 1)
        window.colors = [0, 0, 1, 1, 0, 0].map { NSColor(white: 0, alpha: $0).cgColor }
        window.locations = [0, 0.3, 0.39, 0.61, 0.7, 1]
        words.mask = window
        add(CALayer(), to: stage, frame: disc, image: Art.sheen())

        // 歌詞：一句一個半透明的訊息泡泡，只顯示正在唱的那一句
        viewport.masksToBounds = true
        add(viewport, to: layer!, frame: CGRect(x: (Self.size.width - Self.bubbleWidth) / 2 - 6, y: 8, width: Self.bubbleWidth + 12, height: 176))
        let fade = CAGradientLayer()
        fade.frame = viewport.bounds
        fade.colors = [0, 1, 1, 0].map { NSColor(white: 0, alpha: $0).cgColor }
        fade.locations = [0, 0.16, 0.84, 1]
        viewport.mask = fade
        column.anchorPoint = .zero
        viewport.addSublayer(column)

        cat.bounds = CGRect(x: 0, y: 0, width: CatArt.size.width * CatArt.scale, height: CatArt.size.height * CatArt.scale)
        cat.anchorPoint = CGPoint(x: CatArt.middle / CatArt.size.width, y: CatArt.ground / CatArt.size.height)
        cat.contentsGravity = .resize
        cat.minificationFilter = .trilinear
        catFlip.addSublayer(cat)
        catHolder.addSublayer(catFlip)
        layer!.addSublayer(catHolder)

        arm.bounds = CGRect(origin: .zero, size: Art.armSize)
        arm.anchorPoint = CGPoint(x: Art.armAnchor.x / Art.armSize.width, y: Art.armAnchor.y / Art.armSize.height)
        arm.position = CGPoint(x: Self.deckOrigin.x + Art.armPivot.x, y: Self.deckOrigin.y + Art.armPivot.y)
        arm.contents = Art.arm()
        arm.contentsScale = 2
        layer!.addSublayer(arm)

        // 沒歌詞時的貓咪、音符和腳印
        add(quiet, to: layer!, frame: bounds)
        quiet.isHidden = true
        let soft = CAGradientLayer() // 從一條看不見的邊後面探出來，下緣柔柔地淡掉
        soft.startPoint = CGPoint(x: 0.5, y: 0)
        soft.endPoint = CGPoint(x: 0.5, y: 1)
        soft.colors = [0, 1, 1].map { NSColor(white: 0, alpha: $0).cgColor }
        soft.locations = [0, 0.24, 1]
        head.bounds = CGRect(x: 0, y: 0, width: CatArt.headSize.width * 1.3, height: CatArt.headSize.height * 1.3)
        head.anchorPoint = CGPoint(x: 0.5, y: 0)
        head.contents = CatArt.peek
        head.contentsScale = 2
        head.transform = CATransform3DMakeScale(-1, 1, 1)
        head.position = CGPoint(x: 40, y: 0)
        peekWindow.frame = CGRect(x: viewport.frame.midX - 40, y: viewport.frame.midY - 24, width: 80, height: head.bounds.height + 4)
        soft.frame = peekWindow.bounds
        peekWindow.mask = soft
        peekWindow.addSublayer(head)
        quiet.addSublayer(peekWindow)
        note.string = NSAttributedString(string: "♪", attributes: [.font: NSFont.systemFont(ofSize: 24, weight: .bold), .foregroundColor: NSColor.white])
        note.alignmentMode = .center
        note.contentsScale = 2
        note.bounds = CGRect(x: 0, y: 0, width: 40, height: 40)
        note.position = CGPoint(x: viewport.frame.midX + 6, y: viewport.frame.midY + 54) // 貓咪頭上
        note.shadowColor = NSColor(hex: 0x1E1A24).cgColor // 淺色桌面上也看得到
        note.shadowOpacity = 0.75
        note.shadowRadius = 2.5
        note.shadowOffset = .zero
        quiet.addSublayer(note)
        let print = Art.paw()
        for _ in 0..<6 {
            let paw = CALayer()
            paw.bounds = CGRect(x: 0, y: 0, width: 19, height: 19)
            paw.contents = print
            paw.contentsScale = 3
            paw.opacity = 0
            quiet.addSublayer(paw)
            paws.append(paw)
        }

        // 睡覺時飄出來的 z
        layer!.addSublayer(zzz)
        for i in 0..<3 {
            let z = CATextLayer()
            z.string = NSAttributedString(string: "z", attributes: [
                .font: NSFont.systemFont(ofSize: 13 + CGFloat(i) * 2, weight: .heavy), .foregroundColor: NSColor.white,
                .strokeColor: NSColor(hex: 0x4A4550), .strokeWidth: -9])
            z.contentsScale = 2
            z.frame = CGRect(x: 0, y: 0, width: 20, height: 24)
            z.opacity = 0
            let rise = CABasicAnimation(keyPath: "position")
            rise.fromValue = CGPoint(x: 0, y: 0)
            rise.toValue = CGPoint(x: -20, y: 40)
            let glow = CAKeyframeAnimation(keyPath: "opacity")
            glow.values = [0, 1, 0]
            let group = CAAnimationGroup()
            group.animations = [rise, glow]
            group.duration = 3.6
            group.beginTime = CACurrentMediaTime() + Double(i) * 1.2
            group.repeatCount = .infinity
            group.isRemovedOnCompletion = false
            z.add(group, forKey: "float")
            zzz.addSublayer(z)
        }

        let spin = CABasicAnimation(keyPath: "transform.rotation.z") // 順時針
        spin.fromValue = 0
        spin.toValue = -2 * Double.pi
        spin.duration = 9 // 轉慢一點，配合貓咪散步的速度
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        for layer in [spinner, wordsSpinner] { layer.add(spin, forKey: "spin") }
        setSpinning(false)
        apply(animated: false)
    }

    /// 在唱片上小一點，才不會比唱片還寬
    private var catScale: CGFloat { mode == .sleep ? 1 : 0.82 }
    private static let bubbleWidth: CGFloat = 196      // 泡泡最寬多少，想更窄改這裡


    // MARK: 狀態

    func set(mode: Mode, animated: Bool = true) {
        self.mode = mode
        apply(animated: animated)
        if mode == .sleep { play(.sleep) }
    }

    func set(playing: Bool) {
        guard playing != isPlaying else { return }
        isPlaying = playing
        apply(animated: true)
    }

    private func apply(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.45)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.3, 1.25, 0.5, 1))
        let running = isPlaying && mode != .sleep
        let x = Self.deckOrigin.x + Art.discCenter.x, y = Self.deckOrigin.y + Art.discCenter.y
        if mode == .sleep { // 唱片機整台壓扁消失，只剩貓咪貼著視窗最底邊
            stage.position = CGPoint(x: Self.size.width / 2, y: 4)
            stage.transform = CATransform3DMakeScale(0.7, 0.03, 1)
            catHolder.position = CGPoint(x: Self.size.width / 2, y: 1)
        } else {
            stage.position = CGPoint(x: x, y: y)
            stage.transform = CATransform3DIdentity
            // 腳踩在黑邊的正中間（封面和唱片外緣的中點）
            catHolder.position = CGPoint(x: x, y: y + (Art.labelRadius + Art.discRadius) / 2)
        }
        catHolder.transform = CATransform3DMakeScale(catScale, catScale, 1)
        deck.opacity = mode == .record ? 1 : 0
        deck.transform = mode == .sleep ? CATransform3DConcat(CATransform3DMakeScale(0.8, 0.05, 1), CATransform3DMakeTranslation(0, -80, 0)) : CATransform3DIdentity
        arm.opacity = mode == .record ? 1 : 0
        arm.transform = CATransform3DScale(CATransform3DMakeRotation(running ? -0.42 : 0.14, 0, 0, 1), Art.armScale, Art.armScale, 1) // 播放時唱針放上唱片
        stage.opacity = mode == .record ? 1 : 0
        catHolder.opacity = mode == .lyrics ? 0 : 1
        viewport.opacity = mode == .lyrics ? 1 : 0
        zzz.position = CGPoint(x: catHolder.position.x - 40 * catScale, y: catHolder.position.y + 36 * catScale)
        CATransaction.commit()
        updateQuiet()
        setSpinning(running)
        if mode != .sleep { play(running ? .run : .sleep) }
    }

    private func setSpinning(_ on: Bool) {
        for layer in [spinner, wordsSpinner] {
            if on, layer.speed == 0 {
                let paused = layer.timeOffset
                layer.speed = 1
                layer.timeOffset = 0
                layer.beginTime = 0
                layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - paused
            } else if !on, layer.speed != 0 {
                layer.timeOffset = layer.convertTime(CACurrentMediaTime(), from: nil)
                layer.speed = 0
            }
        }
    }

    /// 換動作。facingRight 只有散步時會用到，平常都朝左。
    func play(_ next: Act, facingRight: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        catFlip.transform = CATransform3DMakeScale(facingRight ? 1 : -1, 1, 1)
        // 在唱片上走路時，用身體（不含尾巴）對齊唱片中心
        cat.position = CGPoint(x: mode != .sleep && next == .run ? (CatArt.middle - CatArt.body) * CatArt.scale : 0, y: 0)
        zzz.opacity = next == .sleep && mode != .lyrics ? 1 : 0
        CATransaction.commit()
        if act == next, cat.animation(forKey: "act") != nil { return }
        act = next
        // 每個姿勢和它出現的時間點；fade 表示姿勢之間淡入銜接，否則一格一格換
        let poses: [CGImage], times: [Double], duration: Double, fade: Bool
        switch next {
        case .run: (poses, times, duration, fade) = (CatArt.onRecord, [], 1.05, false)
        case .walk: (poses, times, duration, fade) = (CatArt.walk, [], 1.05, false)
        case .sleep: (poses, times, duration, fade) = ([CatArt.sleep], [], 1.8, false)
        case .stand: (poses, times, duration, fade) = ([CatArt.stand], [], 1.6, false)
        default: // 做一次的動作，照分鏡播
            let film = Film.of(next)
            (poses, duration, fade) = (film.images, film.total, true)
            times = film.times.map { $0 / film.total }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cat.contents = poses.last
        CATransaction.commit()
        if poses.count > 1 {
            let move = CAKeyframeAnimation(keyPath: "contents")
            move.values = poses
            move.calculationMode = fade ? .linear : .discrete
            if fade { move.keyTimes = times.map { NSNumber(value: $0) } }
            move.duration = duration
            move.repeatCount = fade ? 1 : .infinity
            move.isRemovedOnCompletion = false
            cat.add(move, forKey: "act")
        } else { // 呼吸
            let breathe = CABasicAnimation(keyPath: "transform.scale.y")
            breathe.fromValue = 1
            breathe.toValue = next == .sleep ? 1.03 : 1.01
            breathe.duration = duration
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.isRemovedOnCompletion = false
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            cat.add(breathe, forKey: "act")
        }
    }

    // MARK: 內容

    func show(track: Track) {
        let title = fit(track.title, size: 11.5, weight: .bold, radius: 51)
        let artist = fit(track.artist, size: 8, weight: .medium, radius: 35.5)
        // 短的歌名繞著唱片重複印，下方隨時都有字；長的印一次就好
        let copies = max(1, min(3, Int(2 * .pi / (max(title.angle, artist.angle) + 0.5))))
        let side = Art.discRadius * 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wordsSpinner.contents = Art.image(CGSize(width: side, height: side)) { c in
            for _ in 0..<copies {
                for image in [title.image, artist.image] { c.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side)) }
                c.translateBy(x: side / 2, y: side / 2)
                c.rotate(by: 2 * .pi / CGFloat(copies))
                c.translateBy(x: -side / 2, y: -side / 2)
            }
        }
        CATransaction.commit()
    }

    func show(cover: NSImage?, icon: NSImage?) {
        label.contents = Art.label(cover: cover, icon: icon)
    }

    /// 太長的文字快繞滿一圈時，用「…」收尾
    private func fit(_ text: String, size: CGFloat, weight: NSFont.Weight, radius: CGFloat) -> (image: CGImage, angle: CGFloat) {
        var shown = text, result = Art.arcText(text, size: size, weight: weight, radius: radius)
        while result.1 > .pi * 1.7, shown.count > 4 {
            shown = String(shown.dropLast(2))
            result = Art.arcText(shown.trimmingCharacters(in: .whitespaces) + "…", size: size, weight: weight, radius: radius)
        }
        return (result.0, result.1)
    }

    /// message 是沒有歌詞時顯示的話
    func show(lyrics: Lyrics?, message: String, searching: Bool = false, refresh: Bool = false) {
        var lyrics = lyrics
        if let l = lyrics, l.synced { lyrics = Lyrics(lines: Songs.withBreaks(l.lines), synced: true) }
        self.lyrics = lyrics
        rows.forEach { $0.layer.removeFromSuperlayer() }
        rows = []
        currentRow = -1
        let lines = lyrics?.lines.map(\.text) ?? [message], translations = lyrics?.lines.map(\.translation) ?? [nil]
        quietRows = lyrics == nil ? (searching ? [] : [0]) : // 前奏、間奏，或整首找不到歌詞
            lyrics!.synced ? Set(lines.indices.filter { lines[$0] == "♪" }) : []
        var y: CGFloat = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for text in lines {
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            let string = NSMutableAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.white, .paragraphStyle: style])
            if let translation = translations[rows.count] {
                string.append(NSAttributedString(string: "\n" + translation, attributes: [
                    .font: NSFont.systemFont(ofSize: 11.5, weight: .medium), .foregroundColor: NSColor(white: 1, alpha: 0.82), .paragraphStyle: style]))
            }
            let box = string.boundingRect(with: CGSize(width: Self.bubbleWidth - 26, height: 400), options: [.usesLineFragmentOrigin, .usesFontLeading])
            let width = max(40, ceil(box.width) + 26), height = ceil(box.height) + 13
            let row = CALayer(), bubble = CAShapeLayer(), words = CATextLayer()
            row.frame = CGRect(x: (viewport.bounds.width - width) / 2, y: y - height, width: width, height: height)
            row.opacity = lyrics?.synced == true ? 0 : 1 // 有時間軸就只顯示正在唱的那一句
            bubble.path = Self.bubble(width, height)
            bubble.fillColor = NSColor(hex: 0x2B2730, alpha: 0.5).cgColor
            bubble.strokeColor = NSColor(white: 1, alpha: 0.45).cgColor
            bubble.lineWidth = 1
            bubble.contentsScale = 2
            if !quietRows.contains(rows.count) { row.addSublayer(bubble) } // 沒歌詞時不要泡泡，只有貓咪、音符和腳印
            words.string = string
            words.isWrapped = true
            words.alignmentMode = .center
            words.contentsScale = 2
            words.frame = CGRect(x: 11, y: 5.5, width: width - 22, height: height - 12)
            words.shadowColor = NSColor(hex: 0x1E1A24).cgColor // 淡淡的陰影，淺色桌面上也讀得到
            words.shadowOpacity = 0.7
            words.shadowRadius = 1.5
            words.shadowOffset = .zero
            if !quietRows.contains(rows.count) { row.addSublayer(words) }
            column.addSublayer(row)
            rows.append((row, y - height / 2, width))
            y -= height + 8
        }
        column.position = CGPoint(x: 0, y: viewport.bounds.midY - (rows.first?.middle ?? 0))
        CATransaction.commit()
        if !refresh { updateQuiet() }
    }

    /// 貓咪探頭、音符輕輕晃、腳印往上飄；不需要時整組停掉
    private func updateQuiet() {
        let on = mode == .lyrics && quietRows.contains(max(currentRow, 0))
        guard on == quiet.isHidden, !rows.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        quiet.isHidden = !on
        guard on else {
            for layer in [note, head] + paws { layer.removeAllAnimations() }
            return
        }
        let x = viewport.frame.midX, rim = viewport.frame.midY - 6, tall = head.bounds.height
        let peek = CAKeyframeAnimation(keyPath: "position.y") // 先露出眼睛偷看，再整顆頭探出來，然後躲回去
        peek.values = [-tall - 4, -tall * 0.28, -tall * 0.28, 0, -1.5, 0, -tall - 4, -tall - 4]
        peek.keyTimes = [0, 0.06, 0.24, 0.3, 0.55, 0.82, 0.88, 1]
        peek.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 7)
        peek.duration = 7
        peek.repeatCount = .infinity
        peek.isRemovedOnCompletion = false
        head.add(peek, forKey: "peek")
        let sway = CABasicAnimation(keyPath: "transform.rotation.z")
        sway.fromValue = -0.14
        sway.toValue = 0.14
        let bob = CABasicAnimation(keyPath: "position.y")
        bob.fromValue = note.position.y - 2
        bob.toValue = note.position.y + 2
        for (key, move, seconds) in [("sway", sway, 1.4), ("bob", bob, 0.9)] {
            move.duration = seconds
            move.autoreverses = true
            move.repeatCount = .infinity
            move.isRemovedOnCompletion = false
            move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            note.add(move, forKey: key)
        }
        for (i, paw) in paws.enumerated() { // 左右兩排，每排的左右腳輪流
            let side: CGFloat = i % 2 == 0 ? 1 : -1, foot: CGFloat = (i / 2) % 2 == 0 ? 1 : -1
            let px = x + side * 58 + foot * 8
            paw.position = CGPoint(x: px, y: rim + 8)
            let drift = CAKeyframeAnimation(keyPath: "position")
            drift.values = [CGPoint(x: px, y: rim + 8), CGPoint(x: px + side * 5, y: rim + 58), CGPoint(x: px, y: rim + 108)]
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 0.95, 0.8, 0]
            fade.keyTimes = [0, 0.15, 0.6, 1]
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = -foot * 0.28
            turn.toValue = -foot * 0.1
            let group = CAAnimationGroup()
            group.animations = [drift, fade, turn]
            group.duration = 4.8
            group.beginTime = CACurrentMediaTime() + Double(i) * 0.8
            group.repeatCount = .infinity
            group.isRemovedOnCompletion = false
            paw.add(group, forKey: "float")
        }
    }

    /// 圓角訊息泡泡，左下角有一個小尾巴
    private static func bubble(_ w: CGFloat, _ h: CGFloat) -> CGPath {
        let r = min(15, h / 2)
        let body = CGPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
        let tail = CGMutablePath()
        tail.move(to: CGPoint(x: 3, y: 13))
        tail.addQuadCurve(to: CGPoint(x: -4, y: -1.5), control: CGPoint(x: 3, y: 2))
        tail.addQuadCurve(to: CGPoint(x: 13, y: 2), control: CGPoint(x: 6, y: -2))
        tail.closeSubpath()
        return body.union(tail)
    }

    /// 跟著播放進度捲動歌詞
    func update(position: Double, duration: Double) {
        guard let lyrics, !rows.isEmpty else { return }
        if lyrics.synced {
            let now = lyrics.lines.lastIndex { $0.time <= position + 0.25 } ?? 0
            guard now != currentRow else { return }
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.4)
            if rows.indices.contains(currentRow) { rows[currentRow].layer.opacity = 0 }
            rows[now].layer.opacity = 1
            column.position.y = viewport.bounds.midY - rows[now].middle
            CATransaction.commit()
            currentRow = now
            updateQuiet()
        } else if duration > 0 { // 沒有時間軸，照歌曲進度慢慢往下
            let first = rows[0].middle, last = rows[rows.count - 1].middle
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.5)
            column.position.y = viewport.bounds.midY - (first + (last - first) * position / duration)
            CATransaction.commit()
        }
    }

    // MARK: 滑鼠

    /// 看得到的範圍，用來避免拖到螢幕外
    var shownRect: CGRect {
        switch mode {
        case .record: return CGRect(x: 82, y: 8, width: 156, height: 178)
        case .lyrics: return lyrics?.synced == true ? CGRect(x: 48, y: 62, width: 204, height: 68) : CGRect(x: 48, y: 12, width: 204, height: 168)
        case .sleep: return CGRect(x: 88, y: 0, width: 124, height: 50)
        }
    }

    /// 滑鼠是不是碰到貓
    func touchesCat(_ p: CGPoint) -> Bool {
        CGRect(x: catHolder.position.x - 62 * catScale, y: catHolder.position.y - 4, width: (mode == .sleep ? 124 : 134) * catScale, height: (act == .sleep ? 50 : 84) * catScale).contains(p)
    }

    /// 只有看得到的東西可以點，旁邊透明的地方要讓滑鼠穿過去
    func hits(_ p: CGPoint) -> Bool {
        let onCat = touchesCat(p)
        switch mode {
        case .record:
            let c = stage.position, base = arm.position
            return onCat || hypot(p.x - c.x, p.y - c.y) <= Art.discRadius + 4 || hypot(p.x - base.x, p.y - base.y) <= 14
                || (abs(p.x - base.x) < 12 && p.y < base.y && p.y > base.y - 68)
        case .sleep: return onCat
        case .lyrics:
            if !quiet.isHidden { return peekWindow.frame.union(note.frame).contains(p) }
            guard viewport.frame.insetBy(dx: 0, dy: 18).contains(p) else { return false }
            let shift = viewport.frame.minY + column.position.y
            return rows.contains { $0.layer.opacity > 0 && abs(p.y - shift - $0.middle) <= $0.layer.bounds.height / 2 + 6 && abs(p.x - viewport.frame.midX) <= $0.width / 2 + 5 }
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        pressed = (NSEvent.mouseLocation, window!.frame.origin)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let pressed else { return }
        let m = NSEvent.mouseLocation, dx = m.x - pressed.mouse.x, dy = m.y - pressed.mouse.y
        if !isDragging && hypot(dx, dy) < 4 { return } // 手抖一下不算拖移
        if !isDragging {
            waiting?.cancel()
            waiting = nil
            onDragStart?()
        }
        isDragging = true
        window!.setFrameOrigin(NSPoint(x: pressed.origin.x + dx, y: pressed.origin.y + dy))
    }
    override func mouseUp(with event: NSEvent) {
        guard pressed != nil else { return }
        pressed = nil
        if isDragging {
            isDragging = false
            onMoved?()
        } else if let waiting { // 第二下來了
            waiting.cancel()
            self.waiting = nil
            onDoubleClick?()
        } else {
            let click = DispatchWorkItem { [weak self] in
                self?.waiting = nil
                self?.onClick?()
            }
            waiting = click
            DispatchQueue.main.asyncAfter(deadline: .now() + min(NSEvent.doubleClickInterval, 0.3), execute: click)
        }
    }
    override func rightMouseDown(with event: NSEvent) {
        if let menu { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }
}
