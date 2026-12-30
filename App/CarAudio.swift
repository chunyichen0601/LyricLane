import Foundation

/// 車上要不要在定位保活之外，也開著無聲音訊。純計算、沒有副作用，可以單獨編譯測試（Tests/Rules）。
///
/// 為什麼要開：Apple 文件說 App 有音訊工作階段時，刷新小工具不計額度（Keeping a widget up to date）。
/// 額度用完要等約 5 分鐘，換歌後小工具就停在舊歌；Lyrics Dash、lyricar 都是播放時一直開著。
/// 代價是多耗電、多一點熱，所以只在用得到的時候開，而且要自己證明有用（見 ReloadTrial）。
enum CarAudioPolicy {
    /// 不開的原因（也是診斷紀錄裡的文字）
    enum Off: String {
        case disabled = "設定裡關掉了"
        case noWidget = "沒有在用小工具"
        case notInCar = "沒接 CarPlay"
        case notPlaying = "沒在播放"
        case hot = "手機偏燙或省電模式"
        case useless = "試過沒有比較快"
    }

    /// 聲音切來切去（接電話、換訊源）時不要跟著開開關關
    static let carGrace: Double = 30
    /// 暫停後還要刷一次小工具讓它停住，而且大多很快就繼續播
    /// var：模擬測試（Tests/Simulation）會縮短
    nonisolated(unsafe) static var pauseGrace: Double = 60
    /// 燙過之後先涼一陣子再開，不要在臨界溫度來回
    static let cooldown: Double = 300

    /// nil = 要開。後三個是「距離上次…幾秒」，現在就是的話是 0
    static func whyOff(enabled: Bool, usesWidget: Bool, verdict: ReloadTrial.Verdict,
                       sinceCarPlay: Double, sincePlaying: Double, sinceHot: Double) -> Off? {
        if !enabled { return .disabled }
        if verdict == .useless { return .useless }
        if !usesWidget { return .noWidget }
        if sinceCarPlay > carGrace { return .notInCar }
        if sincePlaying > pauseGrace { return .notPlaying }
        if sinceHot < cooldown { return .hot }
        return nil
    }
}

/// 開著無聲音訊，iOS 是不是真的不算額度。純計算。
///
/// Apple 文件這樣寫，但論壇有人回報在背景沒有用，所以拿實際的反應來判斷：
/// - 照 1.0.28 量到的額度（最多存 3 次、約 5 分鐘補 1 次）算，這次應該已經沒額度了，iOS 卻馬上重算 → 有效的證據
/// - 要求後過了 30 秒還沒重算 → 沒效的證據
/// 還有額度時本來就會馬上重算，不能當證據。同一邊連續 3 次就下結論。
struct ReloadTrial: Codable, Equatable {
    enum Verdict: String { case testing, works, useless }

    static let capacity: Double = 3
    static let refill: Double = 315
    /// 幾秒內重算算「馬上」、多久沒動靜算「在排隊」
    static let quick: Double = 10
    /// var：模擬測試會縮短
    nonisolated(unsafe) static var stuck: Double = 30
    static let needed = 3

    private(set) var proofs = 0
    private(set) var stalls = 0
    /// 每種小工具各有自己的額度
    private var tokens: [String: Double] = [:]
    private var countedAt: [String: Date] = [:]

    var verdict: Verdict { proofs >= Self.needed ? .works : (stalls >= Self.needed ? .useless : .testing) }

    /// App 在背景要求的刷新，iOS 重算了
    /// - withAudio: 從要求到重算，無聲音訊都開著
    mutating func recomputed(_ kind: String, after delay: Double, at date: Date, withAudio: Bool) {
        let left = countedAt[kind].map { min(Self.capacity, (tokens[kind] ?? 0) + max(0, date.timeIntervalSince($0)) / Self.refill) } ?? Self.capacity
        countedAt[kind] = date
        tokens[kind] = max(0, left - 1)
        guard withAudio, delay <= Self.quick, left < 1 else { return }
        proofs = min(Self.needed, proofs + 1)
        stalls = 0
    }

    /// 無聲音訊開著，要求了卻一直沒重算（同一次要求只算一次）
    mutating func stalled() {
        stalls += 1
        // 之前有效、現在連續卡住：改判沒效
        if stalls >= Self.needed { proofs = 0 }
    }

    /// 新的一趟：額度當作是滿的；還沒有結論的話重新數，久久才卡一次的不要累積成「沒效」
    mutating func beginTrip() {
        tokens = [:]
        countedAt = [:]
        if verdict == .testing { proofs = 0 }
        if verdict != .useless { stalls = 0 }
    }
}
