import Foundation

/// 一趟（開始同步到停止）裡，車上到底看不看得到對的歌詞。純計算，可以單獨編譯測試（Tests/Rules）。
///
/// 只算有歌在播的時間。改了小工具或即時動態之後，用這幾個數字判斷有沒有變好。
/// 1.0.28 的紀錄是：小工具 43%、即時動態 19%、至少一個 52%（那時只能比歌名，算得比較寬）。
struct TripStats: Codable, Equatable {
    struct State: Codable, Equatable {
        var playing = false
        /// 小工具的歌詞是對的（歌和時間都對）
        var widget = false
        /// 即時動態還在
        var activity = false
    }

    private(set) var startedAt: Date
    private(set) var playing = 0.0
    private(set) var widget = 0.0
    private(set) var activity = 0.0
    private(set) var either = 0.0
    var songs = 0
    /// 請 iOS 刷新小工具的次數、實際重算的次數
    var requests = 0
    var recomputes = 0

    private var state = State()
    private var countedTo: Date

    /// 兩次檢查隔這麼久 = App 被系統暫停過，那段時間不知道狀況，不算
    private static let maxGap = 60.0

    init(at date: Date) {
        startedAt = date
        countedTo = date
    }

    /// 到 date 為止都是上次記的狀態，從 date 開始變成 state
    mutating func change(to new: State, at date: Date) {
        let seconds = date.timeIntervalSince(countedTo)
        if seconds > 0 {
            if state.playing, seconds <= Self.maxGap {
                playing += seconds
                if state.widget { widget += seconds }
                if state.activity { activity += seconds }
                if state.widget || state.activity { either += seconds }
            }
            countedTo = date
        }
        state = new
    }

    /// 播不到半分鐘的不記
    var isWorthKeeping: Bool { playing >= 30 }

    func percent(_ seconds: Double) -> Int { playing > 0 ? Int((seconds / playing * 100).rounded()) : 0 }

    var summary: String {
        "播放 \(Int((playing / 60).rounded())) 分鐘、\(songs) 首；小工具歌詞正確 \(percent(widget))%、"
            + "即時動態還在 \(percent(activity))%、至少一個對 \(percent(either))%；"
            + "要求刷新小工具 \(requests) 次、iOS 重算 \(recomputes) 次"
    }
}
