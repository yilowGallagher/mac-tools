import AppKit

// 三層畫面：主頁 → 相本（所有相片縮圖）→ 翻頁。

enum Screen { case home, album, viewer }

extension AppDelegate {
    // MARK: 主頁有哪些相本

    /// 用這個 App 打開過、但不在「圖片」裡的資料夾
    var visited: [URL] {
        get { (UserDefaults.standard.stringArray(forKey: "visitedAlbums") ?? []).map { URL(fileURLWithPath: $0).plain } }
        set { UserDefaults.standard.set(newValue.map(\.path), forKey: "visitedAlbums") }
    }

    var shelf: [URL] {
        var seen = Set<URL>()
        return ([homeRoot.plain] + Library.subfolders(of: homeRoot) + pinned + visited)
            .filter { Library.isFolder($0) && seen.insert($0).inserted }
    }

    func remember(_ folder: URL) {
        if !shelf.contains(folder) { visited.append(folder) }
    }

    /// 分類欄要列哪一層：自己有子資料夾就列自己的，否則列同一層的其他相本，方便互相搬。
    func sidebarRoot(for folder: URL) -> URL {
        if folder == homeRoot.plain || !Library.subfolders(of: folder).isEmpty { return folder }
        let parent = folder.deletingLastPathComponent().plain
        return ([homeRoot.plain] + pinned + visited).contains(parent) ? parent : folder
    }

    // MARK: 換畫面

    func show(_ next: Screen) {
        screen = next
        pager.isHidden = next != .viewer
        dots.isHidden = next != .viewer
        gallery.isHidden = next == .viewer
        homeButton.isEnabled = next != .home
        gridButton.isEnabled = next == .viewer
        reloadGallery()
        update()
        window.makeFirstResponder(next == .viewer ? pager : gallery.firstResponder)
    }

    func reloadGallery(keepSelection: Bool = true) {
        switch screen {
        case .viewer: break
        case .home:
            gallery.show(title: "我的相本", detail: "", backTitle: nil,
                         albums: shelf.map(Tile.album) + [.vault, .new], photos: [])
        case .album:
            let subs = folder.map(Library.subfolders) ?? []
            let title = inVault ? "隱藏資料夾" : folder.map { FileManager.default.displayName(atPath: $0.path) } ?? "選取的相片"
            gallery.show(title: title, detail: "\(pager.photos.count) 張", backTitle: parentAlbum?.lastPathComponent ?? "主頁",
                         albums: subs.map(Tile.album), photos: pager.photos,
                         empty: inVault ? "這裡還是空的\n打開一張相片，長按拖到小鎖頭就能藏進來" : "這本還沒有相片",
                         selected: cameFromViewer ? pager.index : nil)
        }
    }

    /// 在相本裡再點進子相本時，回上一層要回到哪一本
    private var parentAlbum: URL? {
        guard let folder, !inVault, !shelf.contains(folder) else { return nil }
        let parent = folder.deletingLastPathComponent().plain
        return shelf.contains { parent == $0 || parent.path.hasPrefix($0.path + "/") } ? parent : nil
    }

    @objc func goHome() {
        guard window.attachedSheet == nil, pager.lifted == nil else { return }
        enterHome()
    }

    func enterHome() {
        leaveVault()
        folder = nil
        cameFromViewer = false
        pager.show([], at: 0)
        show(.home)
    }

    @objc func goGrid() {
        guard screen == .viewer, pager.lifted == nil else { return }
        cameFromViewer = true
        show(.album)
        cameFromViewer = false
    }

    func goBack() {
        switch screen {
        case .viewer: goGrid()
        case .album: if let parentAlbum { openAlbum(parentAlbum) } else { goHome() }
        case .home: break
        }
    }

    func openAlbum(_ url: URL) {
        do {
            let list = try Library.photos(in: url)
            leaveVault()
            folder = url
            root = sidebarRoot(for: url)
            pager.show(list, at: 0)
            show(.album)
        } catch { fail("打不開「\(url.lastPathComponent)」", error) }
    }

    func openTile(_ tile: Tile) {
        guard window.attachedSheet == nil else { return }
        switch tile {
        case .album(let url): openAlbum(url)
        case .vault: openVault()
        case .new: askForFolder(in: homeRoot, title: "新增相本")
        case .photo(let photo):
            guard let i = pager.photos.firstIndex(of: photo) else { return }
            pager.show(pager.photos, at: i)
            show(.viewer)
        }
    }

    func buildNavigation(in content: NSView) {
        gallery.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(gallery)
        NSLayoutConstraint.activate([
            gallery.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            gallery.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            gallery.topAnchor.constraint(equalTo: content.topAnchor),
            gallery.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        gallery.onOpen = { [weak self] in self?.openTile($0) }
        gallery.onBack = { [weak self] in self?.goBack() }
        gallery.onDrop = { [weak self] in self?.open($0) }
        gallery.modes.onMode = { [weak self] in self?.setPlain($0) }
        gallery.add.target = self
        gallery.add.action = #selector(pinFolder)
        gallery.phone.target = self
        gallery.phone.action = #selector(importFromPhone)
        gallery.canRemove = { [weak self] url in self.map { $0.pinned.contains(url) || $0.visited.contains(url) } ?? false }
        gallery.onRemove = { [weak self] url in
            self?.pinned.removeAll { $0 == url }
            self?.visited.removeAll { $0 == url }
            self?.reloadGallery()
        }
        dots.onClick = { [weak self] in self?.toggleSidebar() }
        dots.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(dots)
        NSLayoutConstraint.activate([
            dots.trailingAnchor.constraint(equalTo: pager.trailingAnchor, constant: -3),
            dots.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            dots.widthAnchor.constraint(equalToConstant: 20),
            dots.heightAnchor.constraint(equalToConstant: 48),
        ])
        pager.onBack = { [weak self] in self?.goBack() }

        let bar = NSStackView()
        for (button, symbol, tip, action) in [
            (gridButton, "square.grid.2x2", "這本的所有相片", #selector(goGrid)), (homeButton, "house", "主頁", #selector(goHome))] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
            button.toolTip = tip
            button.isBordered = false
            button.refusesFirstResponder = true
            button.target = self
            button.action = action
            button.widthAnchor.constraint(equalToConstant: 30).isActive = true
            bar.addArrangedSubview(button)
        }
        bar.spacing = 6
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 12)
        bar.frame = NSRect(x: 0, y: 0, width: 78, height: 28)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = bar
        accessory.layoutAttribute = .right
        window.addTitlebarAccessoryViewController(accessory)
    }
}
