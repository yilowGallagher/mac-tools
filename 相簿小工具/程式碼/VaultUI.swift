import AppKit

// 隱藏資料夾的畫面：設定密碼、輸入密碼、忘記密碼。

extension AppDelegate {
    /// 復原碼要寄到哪裡。信箱只存在這台 Mac 的設定裡，不寫在程式碼：
    /// defaults write local.albumtool recoveryMail "你的信箱"
    static var recoveryMail: String? {
        UserDefaults.standard.string(forKey: "recoveryMail").flatMap { $0.isEmpty ? nil : $0 }
    }
    static let mailSubject = "相簿小工具 隱藏資料夾復原碼"

    // MARK: 打開與上鎖

    func vaultPhotos() -> [Photo] {
        vault.blobs.compactMap { url in (try? vault.info(url)).map { Photo(url, name: $0.name) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @objc func openVault() {
        guard !inVault, window.attachedSheet == nil else { return }
        guard vault.isSetUp else { return choosePassword(first: true) { [weak self] in self?.enterVault() } }
        askPassword("輸入密碼打開隱藏資料夾。") { [weak self] in self?.enterVault() }
    }

    private func enterVault() {
        inVault = true
        folder = nil
        root = root ?? homeRoot.plain // 分類欄才有地方可以拖出去
        pager.show(vaultPhotos(), at: 0)
        show(screen == .viewer ? .viewer : .album)
    }

    /// 只要離開隱藏資料夾就上鎖，下次要重新輸入密碼。
    func leaveVault() {
        if inVault { gallery.thumbnails.clear() }
        inVault = false
        vault.lock()
    }

    @objc func lockVault() {
        guard inVault else { return }
        enterHome()
        say("已上鎖")
    }

    /// 螢幕鎖定或睡眠時自動上鎖
    func watchForLock() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(lockVault), name: NSWorkspace.screensDidSleepNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(lockVault), name: .init("com.apple.screenIsLocked"), object: nil)
    }

    // MARK: 對話框

    private func ask(_ title: String, _ text: String, fields: [NSTextField], buttons: [String], then: @escaping (Int) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        if !fields.isEmpty {
            let box = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: CGFloat(fields.count) * 32 - 8))
            for (i, field) in fields.enumerated() {
                field.frame = NSRect(x: 0, y: box.frame.height - 24 - CGFloat(i) * 32, width: 240, height: 24)
                field.nextKeyView = fields[(i + 1) % fields.count]
                box.addSubview(field)
            }
            alert.accessoryView = box
            alert.window.initialFirstResponder = fields[0]
        }
        buttons.forEach { alert.addButton(withTitle: $0) }
        for button in alert.buttons where button.title == "取消" { button.keyEquivalent = "\u{1b}" }
        alert.beginSheetModal(for: window) { answer in
            // 等這張收起來，才能接著開下一張
            DispatchQueue.main.async { then(answer.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue) }
        }
    }

    private func secret(_ hint: String) -> NSTextField {
        let field = NSSecureTextField()
        field.placeholderString = hint
        return field
    }

    func askPassword(_ reason: String, wrong: Bool = false, then: @escaping () -> Void) {
        let field = secret("密碼")
        ask(wrong ? "密碼不對，再試一次" : "隱藏資料夾", reason, fields: [field], buttons: ["打開", "取消", "忘記密碼…"]) { [weak self] in
            guard let self else { return }
            switch $0 {
            case 0:
                if self.vault.unlock(password: field.stringValue) { then() }
                else { self.askPassword(reason, wrong: true, then: then) }
            case 2: self.forgotPassword(then: then)
            default: break
            }
        }
    }

    func forgotPassword(wrong: Bool = false, then: @escaping () -> Void) {
        let field = NSTextField()
        field.placeholderString = "XXXXX-XXXXX-XXXXX-XXXXX-XXXXX"
        ask(wrong ? "復原碼不對，再檢查一次" : "忘記密碼",
            "請到 \(Self.recoveryMail ?? "你的信箱") 找主旨是「\(Self.mailSubject)」的信，把裡面的復原碼貼到這裡，就能設定新密碼。如果有好幾封，用最新的那封。",
            fields: [field], buttons: ["下一步", "取消"]) { [weak self] in
            guard let self, $0 == 0 else { return }
            if self.vault.unlock(recoveryCode: field.stringValue) {
                self.choosePassword(first: false, then: then)
            } else {
                self.forgotPassword(wrong: true, then: then)
            }
        }
    }

    @objc func changePassword() {
        askPassword("先輸入目前的密碼。") { [weak self] in
            self?.choosePassword(first: false) { if self?.inVault == false { self?.vault.lock() } }
        }
    }

    func choosePassword(first: Bool, problem: String? = nil, then: @escaping () -> Void) {
        let one = secret("密碼（4 個數字以上）"), two = secret("再輸入一次")
        ask(problem ?? (first ? "設定隱藏資料夾的密碼" : "設定新密碼"),
            "圖片會加密，沒有密碼就打不開。設定好之後會給你一組復原碼，忘記密碼時要用。",
            fields: [one, two], buttons: ["設定", "取消"]) { [weak self] in
            guard let self else { return }
            guard $0 == 0 else {
                if !self.inVault { self.vault.lock() }
                return
            }
            guard one.stringValue.count >= 4 else {
                return self.choosePassword(first: first, problem: "密碼至少要 4 個字", then: then)
            }
            guard one.stringValue == two.stringValue else {
                return self.choosePassword(first: first, problem: "兩次輸入的不一樣", then: then)
            }
            do { self.showRecovery(try self.vault.setPassword(one.stringValue), then: then) }
            catch { self.fail("密碼設定失敗", error) }
        }
    }

    private func showRecovery(_ code: String, note: String = "", then: @escaping () -> Void) {
        ask("把復原碼寄給自己",
            "\(code)\n\n\(note)忘記密碼時，只有這組復原碼能救回圖片，而且只會顯示這一次。按「用 Gmail 寄」會先拷貝復原碼，再打開\(Self.recoveryMail.map { "寄給 \($0) 的" } ?? "")新信件，在內文按 ⌘V 貼上後寄出。",
            fields: [], buttons: ["用 Gmail 寄", "我存好了", "只拷貝"]) { [weak self] in
            guard let self else { return }
            if $0 == 1 { return then() }
            let board = NSPasteboard.general
            board.clearContents()
            board.setString("相簿小工具的復原碼：\(code)", forType: .string)
            board.setString("", forType: .init("org.nspasteboard.ConcealedType")) // 請剪貼簿紀錄工具不要留存
            if $0 == 0, let url = Self.mailURL { NSWorkspace.shared.open(url) }
            self.showRecovery(code, note: "已拷貝復原碼。確定寄出或存好後，再按「我存好了」。\n\n", then: then)
        }
    }

    /// 網址裡只放收件人和主旨，不放復原碼，免得留在瀏覽紀錄。
    static var mailURL: URL? {
        var parts = URLComponents(string: "https://mail.google.com/mail/")
        parts?.queryItems = [.init(name: "view", value: "cm"), .init(name: "fs", value: "1"),
                             .init(name: "su", value: mailSubject)]
        if let recoveryMail { parts?.queryItems?.append(.init(name: "to", value: recoveryMail)) }
        return parts?.url
    }
}
