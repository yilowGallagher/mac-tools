import AppKit

struct Lyrics {
    struct Line { let time: Double; let text: String; var translation: String? = nil }
    var lines: [Line] = []
    var synced = false   // 有時間軸才能逐句跟唱
}

/// 上網找歌詞（lrclib.net）和專輯封面（Apple 的公開搜尋）。只會送出歌名和歌手，不需要帳號。
enum Songs {
    static func lyrics(for track: Track) async -> Lyrics? {
        for (title, artist) in guesses(track) {
            var items = [URLQueryItem(name: "track_name", value: title)]
            if !artist.isEmpty { items.append(URLQueryItem(name: "artist_name", value: artist)) }
            if let found = pick(await search(items), title, track, artistKnown: !artist.isEmpty) { return found }
            // 歌手名稱可能是另一種語言，改成只用歌名找，靠歌曲長度確認是同一首
            if !artist.isEmpty, track.duration > 0,
               let found = pick(await search([URLQueryItem(name: "track_name", value: title)]), title, track, artistKnown: false) { return found }
        }
        return nil
    }

    static func cover(for track: Track) async -> NSImage? {
        for (title, artist) in guesses(track) {
            var url = URLComponents(string: "https://itunes.apple.com/search")!
            url.queryItems = [URLQueryItem(name: "term", value: "\(artist) \(title)"), URLQueryItem(name: "entity", value: "song"),
                              URLQueryItem(name: "limit", value: "15"), URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "TW")]
            guard let root = await json(url.url!) as? [String: Any], let songs = root["results"] as? [[String: Any]] else { continue }
            let match = songs.first { s in
                guard similar(s["trackName"] as? String ?? "", title) else { return false }
                if !artist.isEmpty, similar(s["artistName"] as? String ?? "", artist) { return true }
                return track.duration > 0 && abs((s["trackTimeMillis"] as? Double ?? 0) / 1000 - track.duration) <= 2
            }
            if let small = match?["artworkUrl100"] as? String,
               let big = URL(string: small.replacingOccurrences(of: "100x100", with: "300x300")),
               let data = await fetch(big), let image = NSImage(data: data) { return image }
        }
        return nil
    }

    // MARK: 比對

    /// 影片標題常常夾雜「Official MV」「歌手 - 歌名」「【歌名】」，整理出幾種可能的歌名和歌手
    static func guesses(_ track: Track) -> [(String, String)] {
        let artist = track.artist.replacingOccurrences(of: #"( - Topic|VEVO)$"#, with: "", options: .regularExpression)
        let title = track.title
        var list: [(String, String)] = [(title, artist)]
        func add(_ t: String, _ a: String) {
            let t = t.trimmingCharacters(in: .whitespaces), a = a.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, !list.contains(where: { $0 == (t, a) }) { list.append((t, a)) }
        }
        var clean = title.replacingOccurrences(of: #"\s*[\(\[（【][^\)\]）】]*(official|video|audio|lyric|\bmv\b|m/v|feat|ft\.|remaster|with |歌詞|動態|官方|完整|高清|4k|hd)[^\)\]）】]*[\)\]）】]"#,
                                               with: "", options: [.regularExpression, .caseInsensitive])
        clean = clean.replacingOccurrences(of: #"\s*[-–|｜]?\s*(\d{4} )?(official\s*(music\s*)?(video|mv|audio)|remaster(ed)?( \d{4})?|lyrics?\s*video|官方.*)\s*$"#,
                                           with: "", options: [.regularExpression, .caseInsensitive])
        add(clean, artist)
        if let r = title.range(of: #"[【「《『][^】」》』]+[】」》』]"#, options: .regularExpression) {
            let inner = String(title[r].dropFirst().dropLast())
            let before = String(title[..<r.lowerBound])
            add(inner, before.trimmingCharacters(in: .whitespaces).isEmpty ? artist : before)
        }
        let halves = clean.components(separatedBy: " - ")
        if halves.count == 2 { add(halves[1], halves[0]) }
        // 「晴天 Sunny Day」這種中英並列的，再試只有中文的部分
        func chinese(_ s: String) -> String {
            s.range(of: #"\p{Han}[\p{Han}\s，、]*"#, options: .regularExpression).map { s[$0].trimmingCharacters(in: .whitespaces) } ?? s
        }
        if let (t, a) = list.last { add(chinese(t), chinese(a)) }
        return Array(list.prefix(5))
    }

    /// 忽略大小寫、標點、繁簡差異
    private static func plain(_ s: String) -> String {
        let t = NSMutableString(string: s.lowercased())
        CFStringTransform(t, nil, "Traditional-Simplified" as CFString, false)
        CFStringTransform(t, nil, kCFStringTransformStripDiacritics, false)
        return String((t as String).unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    private static let wantsTraditional = Locale.preferredLanguages.first { $0.hasPrefix("zh") }?.hasPrefix("zh-Hant") ?? false

    private static func traditional(_ s: String) -> String {
        let kana = s.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) } // 日文歌詞不要動
        guard wantsTraditional, !kana else { return s }
        let t = NSMutableString(string: s)
        CFStringTransform(t, nil, "Simplified-Traditional" as CFString, false)
        return t as String
    }

    static func similar(_ a: String, _ b: String) -> Bool {
        let a = plain(a), b = plain(b)
        return !a.isEmpty && !b.isEmpty && (a.contains(b) || b.contains(a))
    }

    private static func pick(_ results: [[String: Any]], _ title: String, _ track: Track, artistKnown: Bool) -> Lyrics? {
        func gap(_ r: [String: Any]) -> Double { track.duration > 0 ? abs((r["duration"] as? Double ?? 0) - track.duration) : 0 }
        let good = results.filter { similar($0["trackName"] as? String ?? "", title) && (artistKnown || (track.duration > 0 && gap($0) <= 2)) }
            .sorted { gap($0) < gap($1) }
        let timed = good.filter { gap($0) <= 4 && !($0["syncedLyrics"] as? String ?? "").isEmpty }
        // 使用繁體中文的電腦優先選繁體版本；只有簡體的話就轉成繁體
        if let r = timed.first(where: { let t = $0["syncedLyrics"] as! String; return traditional(t) == t }) ?? timed.first {
            let lines = parse(traditional(r["syncedLyrics"] as! String))
            if !lines.isEmpty { return Lyrics(lines: lines, synced: true) }
        }
        // 長度對不上的版本，時間軸會跑掉，只當成一般歌詞顯示
        for r in good {
            if let text = r["plainLyrics"] as? String, !text.isEmpty {
                let lines = traditional(text).components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                return Lyrics(lines: lines.map { .init(time: 0, text: $0) }, synced: false)
            }
        }
        return nil
    }

    /// 解析「[01:23.45]歌詞」，同一句可能有好幾個時間
    static func parse(_ lrc: String) -> [Lyrics.Line] {
        var lines: [Lyrics.Line] = []
        for row in lrc.components(separatedBy: .newlines) {
            var rest = Substring(row), times: [Double] = []
            while let m = rest.firstMatch(of: #/^\s*\[(\d+):(\d+(?:\.\d+)?)\]/#) {
                times.append((Double(m.1) ?? 0) * 60 + (Double(m.2) ?? 0))
                rest = rest[m.range.upperBound...]
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            lines += times.map { .init(time: $0, text: text.isEmpty ? "♪" : text) }
        }
        return lines.sorted { $0.time < $1.time }
    }

    /// 把前奏、間奏、尾奏變成一行「♪」，畫面上會換成貓咪探頭
    static func withBreaks(_ lines: [Lyrics.Line]) -> [Lyrics.Line] {
        var out: [Lyrics.Line] = []
        if let first = lines.first, first.time > 1, first.text != "♪" { out.append(.init(time: 0, text: "♪")) }
        for (i, line) in lines.enumerated() {
            let gap = i + 1 < lines.count ? lines[i + 1].time - line.time : .infinity
            if line.text == "♪" {
                if gap >= 3, out.last?.text != "♪" { out.append(line) } // 太短的空檔就讓上一句留著
            } else {
                out.append(line)
                if gap >= 10, gap < .infinity { out.append(.init(time: line.time + 6, text: "♪")) } // 沒標記，但隔很久才唱下一句
            }
        }
        return out
    }

    // MARK: 連線

    private static func search(_ items: [URLQueryItem]) async -> [[String: Any]] {
        var url = URLComponents(string: "https://lrclib.net/api/search")!
        url.queryItems = items
        return await json(url.url!) as? [[String: Any]] ?? []
    }

    private static func json(_ url: URL) async -> Any? {
        guard let data = await fetch(url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private static func fetch(_ url: URL) async -> Data? {
        // 歌名裡的「+」要另外編碼，不然會被當成空白
        let fixed = URL(string: url.absoluteString.replacingOccurrences(of: "+", with: "%2B")) ?? url
        var request = URLRequest(url: fixed, timeoutInterval: 15)
        request.setValue("CatVinyl/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
