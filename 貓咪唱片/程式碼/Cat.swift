import AppKit

/// 貓咪的圖片放在「貓咪」資料夾，由「處理貓咪圖片.py」產生：全部朝右、腳底同高、臉的位置一致。
enum CatArt {
    static let size = CGSize(width: 160, height: 122)   // 每一格的大小，要和處理腳本一致
    static let ground: CGFloat = 6                      // 腳底離下緣
    static let middle: CGFloat = 77                     // 整隻貓（含尾巴）中心的水平位置
    static let body: CGFloat = 87                       // 站著和走路時，不含尾巴的身體中心
    static let scale: CGFloat = 1                       // 想要貓大一點或小一點改這裡

    static let stand = image("stand"), lie = image("lie"), sleep = image("sleep")
    static let peek = image("peek")                     // 只有頭，沒歌詞時探出來
    static let headSize = CGSize(width: 54, height: 42)
    static let paws: CGFloat = 138                      // 抓牆壁時腳掌的水平位置
    /// 醒來後的動作
    private static let names: [Act: String] = [.stretch: "stretch", .wave: "wave", .lickPaw: "lickPaw", .roll: "roll", .yawn: "yawn",
        .pounce: "pounce", .lickBack: "lickBack", .lickChest: "lickChest", .lickFoot: "lickFoot", .scratch: "scratch"]
    /// 一張圖硬晃會很僵硬，所以只用補齊四格的；放進新的「連續-動作名.png」就會自動加入
    static let tricks: [Act: [CGImage]] = names.filter { exists("\($0.value)4") }.mapValues { name in (1...4).map { image("\(name)\($0)") } }
    // 姿勢之間的過渡
    static let rear = (1...8).map { image("rear\($0)") }   // 站起身抓牆
    static let up = (1...5).map { image("up\($0)") }       // 從趴著站起來
    static let sit = (1...3).map { image("sit\($0)") }     // 坐下
    static let over = (1...4).map { image("over\($0)") }   // 翻過去
    static let run = (1...6).map { image("run\($0)") }
    static let walk = (1...6).map { image("walk\($0)") }

    static let onRecord = walk                          // 在唱片上用走的；想改成跑步就換成 run

    private static func exists(_ name: String) -> Bool {
        Bundle.main.resourceURL.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("貓咪/\(name).png").path) } ?? false
    }

    private static func image(_ name: String) -> CGImage {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("貓咪/\(name).png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { fatalError("找不到貓咪圖片：\(name).png") }
        return image
    }
}
