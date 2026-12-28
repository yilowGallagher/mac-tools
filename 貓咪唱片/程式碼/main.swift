import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store = UserDefaults.standard
    private let playing = NowPlaying()
    private let view = WidgetView(frame: CGRect(origin: .zero, size: WidgetView.size))
    private var panel: NSPanel!
    private var statusItem: NSStatusItem!
    private var timer: Timer?
    private var shown: Track?
    private var lookup: Task<Void, Never>?
    private var translating: Task<Void, Never>?
    private var original: Lyrics?, translated: Lyrics?   // 這首歌的歌詞，和加上翻譯的版本
    private var wantsTranslation: Bool { store.object(forKey: "translate") as? Bool ?? true }
    private var ticks = 0
    private var nap: Task<Void, Never>?
    private var wakeAt = Date(), hourAt = Date.distantPast // 下次小散步、下次整點
    private var lastTrick: Act?
    private var hovering = false, lastMouse = NSPoint.zero

    func applicationDidFinishLaunching(_ n: Notification) {
        panel = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = view

        let menu = NSMenu()
        menu.delegate = self
        view.menu = menu
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "cat.fill", accessibilityDescription: "貓咪唱片")
        statusItem.menu = menu

        view.set(mode: Mode(rawValue: store.integer(forKey: "mode")) ?? .record, animated: false)
        view.onClick = { [weak self] in
            guard let self else { return }
            let next = Mode(rawValue: (view.mode.rawValue + 1) % 3)!
            nap?.cancel()
            store.set(next.rawValue, forKey: "mode")
            view.set(mode: next)
            view.update(position: playing.position, duration: shown?.duration ?? 0)
            place(animated: true)
            hourAt = nextHour()
            startNap()
        }
        view.onDoubleClick = { [weak self] in self?.openPlayer() }
        view.onDragStart = { [weak self] in
            guard let self else { return }
            panel.level = .statusBar // 拖移時可以蓋過 Dock
            guard view.mode == .sleep else { return }
            nap?.cancel()
            view.play(.sleep)
        }
        view.onMoved = { [weak self] in
            guard let self else { return }
            // 睡覺的位置和唱片的位置分開記
            store.set(NSStringFromPoint(panel.frame.origin), forKey: view.mode == .sleep ? "sleepOrigin" : "origin")
            place(animated: true)
            startNap(restart: false)
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.place(animated: false)
        }
        place(animated: false)
        playing.onChange = { [weak self] in self?.refresh() }
        playing.start()
    }

    func applicationWillTerminate(_ n: Notification) { playing.stop() }

    // MARK: 換歌、播放、暫停

    private func refresh() {
        guard let track = playing.track else {
            shown = nil
            lookup?.cancel()
            return setVisible(false)
        }
        if track.title != shown?.title || track.artist != shown?.artist || track.app != shown?.app { load(track) }
        else if track.duration != shown?.duration { shown?.duration = track.duration; findDetails(track) } // 長度有時晚一點才知道
        if playing.isPlaying != view.isPlaying, view.mode == .record { nap?.cancel() } // 開始播放就去走路，不用做完伸懶腰
        view.set(playing: playing.isPlaying)
        setVisible(true) // 暫停時也留著，播放器關掉才收起來
    }

    private func load(_ track: Track) {
        shown = track
        translating?.cancel()
        original = nil
        translated = nil
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: track.app).map { NSWorkspace.shared.icon(forFile: $0.path) }
        view.show(track: track)
        view.show(cover: nil, icon: icon)
        view.show(lyrics: nil, message: "正在找歌詞…", searching: true)
        findDetails(track)
    }

    private func findDetails(_ track: Track) {
        lookup?.cancel()
        lookup = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(0.8)) // 連續切歌時不要每首都查
            if Task.isCancelled { return }
            async let cover = Songs.cover(for: track)
            async let lyrics = Songs.lyrics(for: track)
            if let image = await cover, !Task.isCancelled { self?.view.show(cover: image, icon: nil) }
            let found = await lyrics
            guard let self, !Task.isCancelled else { return }
            original = found
            translated = nil
            showLyrics()
            translate()
        }
    }

    private func translate() {
        translating?.cancel()
        guard wantsTranslation, let original else { return }
        translating = Task { @MainActor [weak self] in
            await Translate.lyrics(original, from: self?.playing.position ?? 0) { result in
                self?.translated = result
                self?.showLyrics(refresh: true)
            }
        }
    }

    /// refresh：同一首歌只是多了翻譯，直接換上，不要閃一下
    private func showLyrics(refresh: Bool = false) {
        CATransaction.begin()
        defer { CATransaction.commit() }
        if refresh { CATransaction.setDisableActions(true) }
        view.show(lyrics: wantsTranslation ? translated ?? original : original, message: "找不到這首歌的歌詞", refresh: refresh)
        view.update(position: playing.position, duration: shown?.duration ?? 0)
    }

    private func setVisible(_ on: Bool) {
        guard on != (timer != nil) else { return }
        if on {
            place(animated: false)
            panel.orderFrontRegardless()
            let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
            t.tolerance = 0.02
            RunLoop.main.add(t, forMode: .common)
            timer = t
            hourAt = nextHour()
            startNap()
        } else {
            timer?.invalidate()
            timer = nil
            nap?.cancel()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.35
            panel.animator().alphaValue = on ? 1 : 0
        } completionHandler: { [weak self] in
            if self?.timer == nil { self?.panel.orderOut(nil) }
        }
    }

    private func tick() {
        if !view.isDragging && NSEvent.pressedMouseButtons == 0 {
            let mouse = NSEvent.mouseLocation, spot = panel.convertPoint(fromScreen: mouse)
            let through = !view.hits(spot)
            let touching = view.touchesCat(spot)
            if touching, !hovering, mouse != lastMouse { poke() } // 滑鼠自己移過來才算，貓走過停著的滑鼠不算
            hovering = touching
            lastMouse = mouse
            if panel.ignoresMouseEvents != through { panel.ignoresMouseEvents = through }
        }
        ticks += 1
        if ticks % 4 == 0, view.mode == .lyrics { view.update(position: playing.position, duration: shown?.duration ?? 0) }
    }

    /// 快點兩下：回到正在放音樂的軟體，縮到 Dock 的視窗也會叫出來
    @objc private func openPlayer() {
        guard let id = shown?.app, !id.isEmpty,
              let url = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.bundleURL
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: options)
    }

    // MARK: 位置

    /// 唱片預設在右下角，睡覺預設在螢幕最底邊；拖過就記住位置，而且不會跑出螢幕
    private func place(animated: Bool) {
        let shape = view.shownRect, asleep = view.mode == .sleep
        let saved = store.string(forKey: "origin").map(NSPointFromString)
        let savedSleep = store.string(forKey: "sleepOrigin").map(NSPointFromString)
        var origin = (asleep ? savedSleep : nil) ?? saved ?? NSPoint(x: 100_000, y: -100_000)
        let middle = NSPoint(x: origin.x + shape.midX, y: origin.y + shape.midY)
        let home = NSScreen.screens.first { $0.frame.contains(middle) } ?? NSScreen.screens.first
        guard let home else { return }
        // 還沒拖過：放在 Dock 上方的右下角。拖過：可以一路放到螢幕最邊邊，只避開上面的選單列
        var area = home.visibleFrame.insetBy(dx: 8, dy: 8)
        if saved != nil || asleep { area = CGRect(x: home.frame.minX, y: home.frame.minY, width: home.frame.width, height: home.visibleFrame.maxY - home.frame.minY) }
        origin.x = min(max(origin.x, area.minX - shape.minX), area.maxX - shape.maxX)
        origin.y = min(max(origin.y, area.minY - shape.minY), area.maxY - shape.maxY)
        // 沒擺過就睡在最底邊；放開時離底邊很近也貼齊
        if asleep, savedSleep == nil || origin.y < home.frame.minY + 12 { origin.y = home.frame.minY }
        // 放在 Dock 的高度時，要顯示在 Dock 前面
        let low = origin.y + shape.minY < home.visibleFrame.minY || (asleep && origin.y == home.frame.minY)
        panel.level = low ? .statusBar : .floating
        if animated {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.3; panel.animator().setFrame(NSRect(origin: origin, size: panel.frame.size), display: true) }
        } else {
            panel.setFrameOrigin(origin)
        }
    }

    // MARK: 睡覺時偶爾起來

    /// 每十分鐘起來小走一段；整點慢慢走到對面抓牆壁。
    /// restart 是 false 時沿用原本的時間，搬動牠不會重新算十分鐘
    private func startNap(restart: Bool = true) {
        nap?.cancel()
        guard view.mode == .sleep, timer != nil else { return }
        let wait = store.object(forKey: "wakeSeconds") as? Double ?? 600
        if restart { wakeAt = Date().addingTimeInterval(wait) }
        nap = Task { @MainActor [weak self] in
            do {
                while true {
                    guard let next = self.map({ min($0.wakeAt, $0.hourAt) }) else { return }
                    try await Task.sleep(for: .seconds(max(2, next.timeIntervalSinceNow)))
                    guard let self else { return }
                    let late = Date().timeIntervalSince(hourAt)
                    if late >= 0 { hourAt = nextHour() }
                    if (0..<180).contains(late) { // 剛好整點；電腦睡過頭的就算了
                        try await wakeUp { try await self.visitWall() }
                    } else if Date() >= wakeAt {
                        try await wakeUp { try await self.stroll() }
                    } else { continue }
                    wakeAt = Date().addingTimeInterval(wait) // 走完再睡滿十分鐘
                }
            } catch {} // 被點擊或拖走，就不用做完
        }
    }

    private func nextHour() -> Date {
        Calendar.current.nextDate(after: Date(), matching: DateComponents(minute: 0, second: 0), matchingPolicy: .nextTime) ?? Date().addingTimeInterval(3600)
    }

    /// 滑鼠碰到睡著的貓：起來隨機做一個動作，或小走、大走，再回去睡。在唱片上只做動作
    private func poke() {
        guard view.act == .sleep, view.mode != .lyrics else { return }
        nap?.cancel()
        guard let trick = Act.tricks.filter({ $0 != lastTrick }).randomElement() ?? Act.tricks.first else { return } // 盡量不連續做一樣的
        let dice = view.mode == .sleep ? Double.random(in: 0..<1) : 1
        if dice >= 0.4 { lastTrick = trick }
        nap = Task { @MainActor [weak self] in
            do {
                if dice >= 0.4, trick == .roll { // 翻肚不用先站起來
                    try await self?.perform(.roll)
                    self?.view.play(.sleep)
                } else { try await self?.wakeUp {
                    if dice < 0.15 { try await self?.visitWall() }
                    else if dice < 0.4 { try await self?.stroll() }
                    else { try await self?.perform(trick) }
                } }
                self?.startNap()
            } catch {} // 被點擊或拖走
        }
    }

    /// 起身 → 做事 → 趴回去睡
    @MainActor private func wakeUp(_ activity: () async throws -> Void) async throws {
        try await perform(.rise)
        try await activity()
        try await perform(.lie)
        view.play(.sleep)
    }

    @MainActor private func perform(_ act: Act, facingRight: Bool = false) async throws {
        view.play(act, facingRight: facingRight)
        try await Task.sleep(for: .seconds(act.seconds))
    }

    /// 小走一段再走回來
    @MainActor private func stroll() async throws {
        let home = panel.frame.origin, shape = view.shownRect
        guard let area = (panel.screen ?? NSScreen.main)?.frame.insetBy(dx: 12, dy: 0) else { return }
        let left = home.x + shape.minX - area.minX, right = area.maxX - home.x - shape.maxX
        var distance = CGFloat.random(in: 180...420)
        let goLeft = left >= distance && right >= distance ? Bool.random() : left > right
        distance = min(distance, max(0, goLeft ? left : right))
        try await walk(to: home.x + (goLeft ? -distance : distance), y: home.y)
        view.play(.stand, facingRight: !goLeft)
        try await Task.sleep(for: .seconds(1.5))
        try await walk(to: home.x, y: home.y)
    }

    /// 走到比較遠的那面牆（螢幕邊緣），抓一抓再走回來
    @MainActor private func visitWall() async throws {
        let home = panel.frame.origin
        guard let screen = (panel.screen ?? NSScreen.main)?.frame else { return }
        let middle = home.x + WidgetView.size.width / 2, goRight = middle < screen.midX
        let reach = (CatArt.paws - CatArt.middle) * CatArt.scale // 身體中心到腳掌
        let wall = (goRight ? screen.maxX - reach : screen.minX + reach) - WidgetView.size.width / 2
        try await walk(to: wall, y: home.y)
        try await perform(.scratch, facingRight: goRight)
        view.play(.stand, facingRight: goRight)
        try await Task.sleep(for: .seconds(1))
        try await walk(to: home.x, y: home.y)
    }

    @MainActor private func walk(to x: CGFloat, y: CGFloat) async throws {
        let from = panel.frame.minX, start = Date(), speed = 26.0 // 跟腳步配合，腳才不會打滑
        view.play(.walk, facingRight: x > from)
        while true {
            let t = min(1, Date().timeIntervalSince(start) * speed / max(1, abs(x - from)))
            panel.setFrameOrigin(NSPoint(x: from + (x - from) * t, y: y))
            if t >= 1 { return }
            try await Task.sleep(for: .seconds(1.0 / 60))
        }
    }

    // MARK: 選單

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func item(_ title: String, _ action: Selector?) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            menu.addItem(i)
            return i
        }
        _ = item(shown.map { "♪ \($0.title)" } ?? "現在沒有播放音樂", nil)
        menu.addItem(.separator())
        _ = item("回到右下角", #selector(goHome))
        item("歌詞翻譯成中文", #selector(toggleTranslation)).state = wantsTranslation ? .on : .off
        item("登入時自動開啟", #selector(toggleLogin)).state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        _ = item("結束貓咪唱片", #selector(quit))
    }

    @objc private func goHome() {
        store.removeObject(forKey: "origin")
        store.removeObject(forKey: "sleepOrigin")
        if view.mode == .sleep { view.play(.sleep) }
        place(animated: true)
        startNap()
    }
    @objc private func toggleTranslation() {
        store.set(!wantsTranslation, forKey: "translate")
        guard original != nil else { return }
        if wantsTranslation { translate() } else { translating?.cancel() }
        showLyrics(refresh: true)
    }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            NSAlert(error: error).runModal()
        }
    }
    @objc private func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
