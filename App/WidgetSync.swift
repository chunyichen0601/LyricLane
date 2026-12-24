import Foundation
import WidgetKit

/// App 這一側的小工具管理：資料一有變化就存檔；只有小工具顯示的真的不對時，才請 iOS 刷新（規則在 WidgetPolicy）。
@MainActor
final class WidgetSync {
    struct Context {
        // 前三個的意思見 WidgetPolicy.isSettled
        var changedAt: Date
        var pausedAt: Date?
        var preparingSince: Date?
        var foreground: Bool
        /// 過熱：每次刷新 iOS 都要把一百多個畫面重新算圖，先不要
        var overheated: Bool
        /// 無聲音訊有沒有在跑。Apple 說 App 有音訊工作階段時刷新不計額度，記下來看是不是真的
        var audio: Bool
        /// 歌的起點差多少秒以內算對
        var tolerance: Double
    }

    /// 要求了一次刷新／發現小工具重算了一次
    var onRequest: (() -> Void)?
    var onRecompute: (() -> Void)?

    /// 每一種小工具上次重算時留下的紀錄
    private var shown: [String: WidgetStatus] = [:]
    private var saved: NowPlaying?
    private var requestedAt: [String: Date] = [:]
    private var holdUntil = Date.distantPast
    private var requests = 0

    /// 內容有變才寫檔。iOS 隨時可能輪到之前排隊的刷新，所以一有變化就要存，不能等
    func save(_ np: NowPlaying) {
        if let saved, saved.isSame(as: np) { return }
        saved = np
        SharedStore.save(np)
    }

    /// 小工具現在顯示的跟應該顯示的不一樣，而且已經等夠久、沒在排隊，就請 iOS 刷新
    func check(_ np: NowPlaying, _ c: Context) {
        let now = Date()
        readStatus(audio: c.audio)
        guard !c.overheated, now >= holdUntil,
              WidgetPolicy.isSettled(now: now, changedAt: c.changedAt, pausedAt: c.pausedAt, preparingSince: c.preparingSince)
        else { return }
        for kind in kindsInUse {
            guard let why = WidgetPolicy.reason(shown: shown[kind], wanted: np, now: now, tolerance: c.tolerance),
                  !WidgetPolicy.isQueued(requestedAt: requestedAt[kind], recomputedAt: shown[kind]?.lastTimelineAt,
                                         now: now, foreground: c.foreground) else { continue }
            request(kind, why.rawValue, np, audio: c.audio)
        }
    }

    /// 在 App 裡改了字級、快慢：App 在前景，刷新不計額度，直接刷
    func reloadNow(_ np: NowPlaying, audio: Bool) {
        save(np)
        for kind in kindsInUse { request(kind, WidgetPolicy.Reason.settings.rawValue, np, audio: audio) }
    }

    /// 使用者放了哪幾種小工具：看最近一週有重算過的。都沒有（剛更新 App）就全部問一次
    private var kindsInUse: [String] {
        let used = shown.filter { Date().timeIntervalSince($0.value.lastTimelineAt) < 7 * 86_400 }.keys.sorted()
        return used.isEmpty ? [Self.allKinds] : used
    }
    private static let allKinds = "全部"

    /// 使用者按了小工具上的按鈕：執行完 iOS 保證會重算（不計額度），這段時間不用另外要求
    func hold() { holdUntil = Date().addingTimeInterval(5) }

    /// 停止、休眠：小工具改顯示說明，不要繼續跑歌詞
    func close(message: String) {
        SharedStore.markClosed(message: message)
        saved = nil
        shown = [:]
        requestedAt = [:]
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// 小工具畫面上的歌詞現在對不對：歌一樣，而且時間差 3 秒內（跳到下一首後，只比歌名會把「時間差很多」也算成對的）。
    /// 照它自己的時間表推算（iOS 沒照時間表換的話這裡不會知道）；有好幾個小工具的話看最近重算的那個
    func isRight(trackID: String?, startedAt: Date) -> Bool {
        guard let s = shown.values.max(by: { $0.lastTimelineAt < $1.lastTimelineAt }), s.isPlaying,
              let song = s.segment(at: Date()) else { return false }
        return song.trackID == trackID && abs(song.songStart.timeIntervalSince(startedAt)) < 3
    }

    private func request(_ kind: String, _ why: String, _ np: NowPlaying, audio: Bool) {
        requestedAt[kind] = Date()
        requests += 1
        // 先寫紀錄再要求：iOS 有額度時幾乎是馬上重算，順序才不會反過來
        DiagLog.log("通知小工具刷新：\(np.title)（\(why)；\(np.lines.count) 句＋後面 \(np.upcoming?.count ?? 0) 首，"
                    + "背景音訊\(audio ? "開" : "關")，\(kind)，第 \(requests) 次）")
        if kind == Self.allKinds { WidgetCenter.shared.reloadAllTimelines() } else { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
        onRequest?()
    }

    private func readStatus(audio: Bool) {
        let latest = SharedStore.loadWidgetStatuses()
        for (kind, s) in latest {
            // 第一次讀到的是 App 啟動之前的，不算
            guard let before = shown[kind]?.lastTimelineAt, s.lastTimelineAt > before else { continue }
            onRecompute?()
            if let asked = requestedAt[kind], asked > before, s.lastTimelineAt >= asked {
                DiagLog.log("小工具在要求後 \(Int(s.lastTimelineAt.timeIntervalSince(asked).rounded())) 秒才重算（背景音訊\(audio ? "開" : "關")）")
            }
        }
        shown = latest
    }
}
