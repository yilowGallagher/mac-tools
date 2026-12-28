import AppKit

struct Track: Equatable {
    var title = ""
    var artist = ""
    var app = ""              // 播放器的 bundle id
    var duration = 0.0
}

/// 從 macOS 的「播放中」資訊得知現在在播什麼，Spotify、Apple Music、瀏覽器影片都適用。
/// 新版 macOS 只讓系統內建程式讀這份資訊，所以請內建的 osascript 每秒讀一次、印出來給我們。
final class NowPlaying {
    var onChange: (() -> Void)?
    private(set) var track: Track?
    private(set) var isPlaying = false
    private var elapsed = 0.0, stamp = Date(), rate = 0.0
    private var process: Process?
    private var pending = Data()

    /// 目前播到第幾秒
    var position: Double {
        let now = isPlaying ? elapsed + Date().timeIntervalSince(stamp) * rate : elapsed
        guard let d = track?.duration, d > 0 else { return max(0, now) }
        return min(max(0, now), d)
    }

    private static let script = """
    ObjC.import('Foundation');
    function run() {
      $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load;
      const R = $.NSClassFromString('MRNowPlayingRequest');
      const out = $.NSFileHandle.fileHandleWithStandardOutput;
      const P = 'kMRMediaRemoteNowPlayingInfo';
      while (true) {
        let o = {};
        try {
          const info = R.localNowPlayingItem.nowPlayingInfo;
          const get = k => { const v = info.objectForKey(P + k); return v.isNil() ? null : ObjC.unwrap(v); };
          o = { title: get('Title'), artist: get('Artist'), duration: get('Duration'), elapsed: get('ElapsedTime'), rate: get('PlaybackRate') };
          const t = info.objectForKey(P + 'Timestamp');
          o.stamp = t.isNil() ? null : t.timeIntervalSince1970;
          o.playing = !!ObjC.unwrap(R.localIsPlaying);
          const client = R.localNowPlayingPlayerPath.client;
          o.app = ObjC.unwrap(client.bundleIdentifier);
          const parent = ObjC.unwrap(client.parentApplicationBundleIdentifier);
          if (parent) o.app = parent;
        } catch (e) {}
        out.writeData($(JSON.stringify(o) + '\\n').dataUsingEncoding(4));
        delay(1);
      }
    }
    """

    func start() {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-l", "JavaScript", "-e", Self.script]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        pending = Data()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.receive(data) }
        }
        p.terminationHandler = { [weak self] _ in // 意外停掉就過幾秒再開
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if self?.process != nil { self?.start() } }
        }
        process = p
        try? p.run()
    }

    func stop() {
        let p = process
        process = nil
        if p?.isRunning == true { p?.terminate() }
    }

    private func receive(_ data: Data) {
        pending.append(data)
        var latest: Data?
        while let end = pending.firstIndex(of: 10) {
            latest = pending[pending.startIndex..<end]
            pending = Data(pending[(end + 1)...])
        }
        guard let latest, let o = try? JSONSerialization.jsonObject(with: latest) as? [String: Any] else { return }
        let oldTrack = track, wasPlaying = isPlaying
        if let title = o["title"] as? String, !title.isEmpty {
            track = Track(title: title, artist: o["artist"] as? String ?? "", app: o["app"] as? String ?? "",
                          duration: (o["duration"] as? Double).flatMap { $0.isFinite ? $0.rounded() : nil } ?? 0)
            isPlaying = o["playing"] as? Bool ?? false
            elapsed = o["elapsed"] as? Double ?? 0
            stamp = (o["stamp"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date()
            let r = o["rate"] as? Double ?? 1
            rate = r > 0 ? r : 1
        } else {
            track = nil
            isPlaying = false
        }
        if track != oldTrack || isPlaying != wasPlaying { onChange?() }
    }
}
