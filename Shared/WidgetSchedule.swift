import Foundation

// App 交給小工具的資料，以及「什麼時間顯示什麼」的計算。
// 只用到 Foundation、沒有副作用，可以單獨編譯測試（Tests/Rules）。

/// 現在這首歌的整首時間表，加上接下來幾首（歌詞已經在手機裡的）。
/// 後來才加的欄位都是 optional：更新 App 後第一次讀到的可能還是舊版存的檔案
struct NowPlaying: Codable, Equatable {
    struct Line: Codable, Hashable {
        var time: Double
        var text: String
    }

    struct Song: Codable, Equatable {
        var id: String
        var title: String
        var artist: String
        /// 秒；0 = 不知道多長
        var duration: Double
        var lines: [Line]
    }

    /// 按了按鈕卻沒效果的原因，顯示到 until 為止
    struct Notice: Codable, Equatable {
        var text: String
        var until: Date
    }

    var title: String
    var artist: String
    var isPlaying: Bool
    var lines: [Line]
    /// 歌曲 0 秒對應的時間點（播放中才有意義）
    var trackStart: Date
    /// 暫停時的播放位置（秒）
    var pausedPosition: Double
    var duration: Double
    /// 歌詞提早量（秒）
    var offset: Double
    var carFontSize: Double
    var carShowNext: Bool
    /// 沒有歌詞時要顯示的文字（空的就顯示歌名）
    var message: String
    /// CarPlay 小工具額外提早的秒數（CarPlay 換時間點本來就會晚一點）
    var lead: Double?
    /// 上一句／下一句字級、是否顯示上一句
    var carPrevFontSize: Double?
    var carNextFontSize: Double?
    var carShowPrev: Bool?
    /// nil = 沒有歌
    var trackID: String?
    /// 接下來會播的歌：現在這首唱完，小工具自己接下去，不用再請 iOS 刷新
    var upcoming: [Song]?
    /// 即時動態不見了（被滑掉或系統收掉）：小工具顯示「點一下重開」
    var activityLost: Bool?
    var notice: Notice?

    var current: Song {
        Song(id: trackID ?? "", title: title, artist: artist, duration: duration, lines: lines)
    }

    /// 外觀與快慢設定的摘要：跟小工具上次重算時不同，就要重算一次
    var look: String {
        [offset, lead ?? 0, carFontSize, carPrevFontSize ?? 0, carNextFontSize ?? 0,
         carShowPrev ?? true ? 1 : 0, carShowNext ? 1 : 0].map { String(format: "%g", $0) }.joined(separator: "|")
    }

    /// 內容一樣嗎。起點差不到 0.25 秒不算：直連時每次對時都會差一點點，不用每次都寫檔
    func isSame(as other: NowPlaying) -> Bool {
        guard abs(trackStart.timeIntervalSince(other.trackStart)) < 0.25 else { return false }
        var copy = other
        copy.trackStart = trackStart
        return copy == self
    }
}

/// 小工具每次被 iOS 叫起來重算時留下的紀錄：接下來什麼時間會顯示哪首歌。
/// App 靠它推算「小工具現在畫面上是什麼」：還是對的，就不用浪費刷新額度
struct WidgetStatus: Codable, Equatable {
    struct Segment: Codable, Equatable {
        var trackID: String
        var title: String
        /// 這首歌 0 秒對應的時間
        var songStart: Date
        /// 從什麼時候顯示到什麼時候（nil = 一直到下次重算）
        var from: Date
        var to: Date?
        var hasLyrics: Bool
    }

    var lastTimelineAt: Date
    var isPlaying: Bool
    var segments: [Segment]
    var look: String
    /// 有沒有顯示「點一下重開即時動態」
    var asksToReopen: Bool

    init(_ np: NowPlaying, _ schedule: WidgetSchedule, at now: Date) {
        lastTimelineAt = now
        isPlaying = np.isPlaying
        segments = schedule.segments
        look = np.look
        asksToReopen = np.activityLost ?? false
    }

    func segment(at date: Date) -> Segment? {
        segments.last { $0.from <= date && date < ($0.to ?? .distantFuture) }
    }

    func next(after date: Date) -> Segment? {
        segments.first { $0.from > date }
    }
}

/// 把 NowPlaying 展開成一個個時間點。小工具沒辦法自己跑程式，只能事先排好「幾點幾分顯示哪一句」
struct WidgetSchedule: Equatable {
    struct Slot: Equatable {
        var date: Date
        var previous = ""
        var line = ""
        var next = ""
        var title = ""
        var artist = ""
        /// 「等待下一首」之類的說明，用小一點的字
        var isNote = false
        /// 按鈕沒效果的原因
        var notice: String?
    }

    private(set) var slots: [Slot] = []
    private(set) var segments: [WidgetStatus.Segment] = []

    /// 最多排幾個時間點，先給現在這首，剩下的給後面的歌。
    /// 每一個 iOS 都要先算好圖存起來，整份超過 10 MiB 就全部拒收：小工具變成空白，App 這邊完全不會知道。
    /// Apple 沒寫，是別人在模擬器量到的（github.com/samdu/topo/pull/1018、github.com/grigorhello/traintimes/pull/227：
    /// 中型小工具 304 個共 12.3 MB，一個約 40 KB；手機上可能更大）。我們的字少很多，130 個應該還有一半以上的空間。
    /// 用真實的聽歌順序重播，130 個跟 180 個的效果一樣（82～84%），100 個就掉到 76%
    static let limit = 130

    init(_ np: NowPlaying, now: Date, limit: Int = Self.limit) {
        defer { show(np.notice, now: now) }
        // 歌詞提早量 + CarPlay 額外提早
        let shift = np.offset + (np.lead ?? 0)

        // 暫停、已關閉、沒有歌：只有一個畫面，停在那裡
        guard np.isPlaying else {
            slots = [Self.slot(np.current, at: now, position: np.pausedPosition + shift, message: np.message)]
            segments = [Self.segment(np.current, start: np.trackStart, from: now, to: nil)]
            return
        }

        var start = np.trackStart
        for (n, song) in ([np.current] + (np.upcoming ?? [])).enumerated() {
            let end = song.duration > 0 ? start.addingTimeInterval(song.duration) : .distantFuture
            defer { start = end }
            if now >= end { continue } // 已經唱完了（App 存檔之後過了一陣子小工具才重算）

            let from = max(now, start)
            guard slots.count < limit else {
                // 這首完全排不下：至少換成歌名，不要停在上一首的最後一句
                slots.append(Slot(date: from, line: "♪ " + song.title, title: song.title, artist: song.artist))
                return
            }
            let position = from.timeIntervalSince(start) + shift
            slots.append(Self.slot(song, at: from, position: position, message: n == 0 ? np.message : ""))
            for line in song.lines where line.time > position {
                let date = start.addingTimeInterval(line.time - shift)
                if date >= end { break }
                guard slots.count < limit else {
                    // 排不下了：不要一直停在同一句，改顯示歌名，等下次重算
                    slots.append(Slot(date: date, line: "♪ " + song.title, title: song.title, artist: song.artist))
                    segments.append(Self.segment(song, start: start, from: from, to: date))
                    return
                }
                slots.append(Self.slot(song, at: date, position: line.time, message: ""))
            }
            segments.append(Self.segment(song, start: start, from: from, to: end == .distantFuture ? nil : end))
            if end == .distantFuture { return }
        }
        // 排好的都唱完了：不要一直停在最後一句
        slots.append(Slot(date: max(now, start.addingTimeInterval(1)), line: "♪ 等待下一首", isNote: true))
    }

    /// 說明從現在顯示到 until。那時剛好沒有要換句的話，多排一個時間點把它拿掉
    private mutating func show(_ notice: NowPlaying.Notice?, now: Date) {
        guard let notice, notice.until > now, let last = slots.lastIndex(where: { $0.date < notice.until }) else { return }
        if last + 1 == slots.count || slots[last + 1].date > notice.until {
            var after = slots[last]
            after.date = notice.until
            slots.insert(after, at: last + 1)
        }
        for i in 0...last { slots[i].notice = notice.text }
    }

    private static func slot(_ song: NowPlaying.Song, at date: Date, position: Double, message: String) -> Slot {
        var s = Slot(date: date, title: song.title, artist: song.artist)
        guard !song.lines.isEmpty else {
            s.line = message.isEmpty ? song.title : message
            return s
        }
        /// 空白行是間奏
        func text(_ i: Int) -> String {
            guard song.lines.indices.contains(i) else { return "" }
            return song.lines[i].text.isEmpty ? "♪" : song.lines[i].text
        }
        if let i = song.lines.lastIndex(where: { $0.time <= position }) {
            s.previous = text(i - 1)
            s.line = text(i)
            s.next = text(i + 1)
        } else {
            s.line = "♪ " + song.title // 前奏
            s.next = text(0)
        }
        return s
    }

    private static func segment(_ song: NowPlaying.Song, start: Date, from: Date, to: Date?) -> WidgetStatus.Segment {
        .init(trackID: song.id, title: song.title, songStart: start, from: from, to: to, hasLyrics: !song.lines.isEmpty)
    }
}
