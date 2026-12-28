import Foundation
import NaturalLanguage
import Translation

/// 用 macOS 內建的翻譯把外語歌詞翻成繁體中文，全程在這台電腦上，不會上傳。
/// 需要 macOS 26，而且「系統設定 › 一般 › 語言與地區 › 翻譯語言」已經下載該語言；沒有就只顯示原文。
enum Translate {
    /// 從 position 秒的那一句開始翻，翻好一些就用 update 交出去，不用等整首翻完
    @MainActor static func lyrics(_ lyrics: Lyrics, from position: Double, update: (Lyrics) -> Void) async {
        guard #available(macOS 26.0, *) else { return }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(lyrics.lines.map(\.text).joined(separator: "\n"))
        guard let main = recognizer.dominantLanguage?.rawValue, !main.hasPrefix("zh") else { return } // 中文歌不用翻
        // 同一首歌可能混著幾種語言，分開翻；重複的句子只翻一次
        let start = lyrics.synced ? lyrics.lines.lastIndex { $0.time <= position } ?? 0 : 0
        var places: [String: [Int]] = [:], groups: [(language: String, texts: [String])] = []
        for i in Array(lyrics.lines.indices[start...]) + Array(lyrics.lines.indices[..<start]) {
            let text = lyrics.lines[i].text
            guard let language = language(of: text, main: main) else { continue }
            places[text, default: []].append(i)
            if places[text]!.count > 1 { continue }
            if let g = groups.firstIndex(where: { $0.language == language }) { groups[g].texts.append(text) } else { groups.append((language, [text])) }
        }
        var out = lyrics, fresh = false, shownAt = Date.distantPast
        let target = Locale.Language(identifier: "zh-Hant")
        for (language, texts) in groups {
            let source = Locale.Language(identifier: language)
            guard await LanguageAvailability().status(from: source, to: target) == .installed else { continue }
            let session = TranslationSession(installedSource: source, target: target)
            for text in texts {
                guard !Task.isCancelled else { return } // 換歌了
                guard let answer = try? await session.translate(text).targetText.trimmingCharacters(in: .whitespacesAndNewlines),
                      !answer.isEmpty, answer.lowercased() != text.lowercased() else { continue }
                for i in places[text]! { out.lines[i].translation = answer }
                fresh = true
                if Date().timeIntervalSince(shownAt) > 1.5, !Task.isCancelled { update(out); shownAt = Date(); fresh = false }
            }
        }
        if fresh, !Task.isCancelled { update(out) }
    }

    private static func language(of text: String, main: String) -> String? {
        func has(_ range: ClosedRange<UInt32>) -> Bool { text.unicodeScalars.contains { range.contains($0.value) } }
        if has(0xAC00...0xD7A3) { return "ko" }
        if has(0x3040...0x30FF) { return "ja" }
        if has(0x4E00...0x9FFF) { return main == "ja" ? "ja" : nil }
        guard text.contains(where: \.isLetter) else { return nil } // 只有音符或標點
        return ["ko", "ja"].contains(main) ? "en" : main           // 日韓歌裡的英文
    }
}
