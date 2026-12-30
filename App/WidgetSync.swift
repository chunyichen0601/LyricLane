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
        /// 無聲音訊有沒有在跑。Apple 說 App 有音訊工作階段時刷新不計額度，是不是真的由 trial 判斷
        var audio: Bool
        /// 歌的起點差多少秒以內算對
        var tolerance: Double
    }

    /// 要求了一次刷新／發現小工具重算了一次
    var onRequest: (() -> Void)?
    var onRecompute: (() -> Void)?
    /// 「無聲音訊有沒有用」有新的結論
    var onVerdict: (() -> Void)?

    private struct Request {
        var at: Date
        /// 可以拿來判斷無聲音訊有沒有用：App 在背景要求的、中途沒有因為別的原因重算
        var counts: Bool
        /// 從要求到現在，無聲音訊都開著
        var audio: Bool
        var stalled = false
    }

    /// 每一種小工具上次重算時留下的紀錄
    private var shown: [String: WidgetStatus] = [:]
    private var saved: NowPlaying?
    private var requested: [String: Request] = [:]
    /// 無聲音訊開著時刷新是不是真的不計額度。記住結論，不用每趟重試；iOS 更新後重新試
    private var trial = WidgetSync.loadTrial()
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
        readStatus(c, now: now)
        guard !c.overheated, now >= holdUntil,
              WidgetPolicy.isSettled(now: now, changedAt: c.changedAt, pausedAt: c.pausedAt, preparingSince: c.preparingSince,
                                     free: c.audio && trial.verdict == .works)
        else { return }
        for kind in kindsInUse {
            guard let why = WidgetPolicy.reason(shown: shown[kind], wanted: np, now: now, tolerance: c.tolerance),
                  !WidgetPolicy.isQueued(requestedAt: requested[kind]?.at, recomputedAt: shown[kind]?.lastTimelineAt,
                                         now: now, foreground: c.foreground) else { continue }
            request(kind, why.rawValue, np, audio: c.audio, foreground: c.foreground)
        }
    }

    /// 在 App 裡改了字級、快慢：App 在前景，刷新不計額度，直接刷
    func reloadNow(_ np: NowPlaying, audio: Bool) {
        save(np)
        for kind in kindsInUse { request(kind, WidgetPolicy.Reason.settings.rawValue, np, audio: audio, foreground: true) }
    }

    /// 使用者放了哪幾種小工具：看最近一週有重算過的。都沒有（剛更新 App）就全部問一次
    private var kindsInUse: [String] {
        let used = knownKinds.sorted()
        return used.isEmpty ? [Self.allKinds] : used
    }
    private var knownKinds: [String] {
        shown.filter { Date().timeIntervalSince($0.value.lastTimelineAt) < 7 * 86_400 }.map(\.key)
    }
    private static let allKinds = "全部"

    /// 使用者有放小工具，而且最近真的顯示過
    var isUsed: Bool { !knownKinds.isEmpty }

    /// 使用者按了小工具上的按鈕：執行完 iOS 保證會重算（不計額度），這段時間不用另外要求
    func hold() {
        holdUntil = Date().addingTimeInterval(5)
        for kind in requested.keys { requested[kind]?.counts = false } // 之後的重算是按鈕換來的，不是證據
    }

    // MARK: - 無聲音訊有沒有用

    var verdict: ReloadTrial.Verdict { trial.verdict }

    /// 開始新的一趟。先看有沒有在用小工具，車上要不要開無聲音訊一開始就知道
    func beginTrip() {
        trial.beginTrip()
        if shown.isEmpty { shown = SharedStore.loadWidgetStatuses() }
    }

    /// 使用者想再試一次
    func retryTrial() {
        trial = ReloadTrial()
        Self.saveTrial(trial)
        onVerdict?()
    }

    private func updateTrial(_ change: (inout ReloadTrial) -> Void) {
        let before = trial.verdict
        change(&trial)
        guard trial.verdict != before else { return }
        Self.saveTrial(trial)
        switch trial.verdict {
        case .works:
            DiagLog.log("✅ 無聲音訊有用：照理說額度用完了，iOS 還是馬上重算。換歌後改成等 \(Int(WidgetPolicy.settleWhenFree)) 秒就刷新")
        case .useless:
            DiagLog.log("無聲音訊沒用：開著，要求刷新還是等超過 \(Int(ReloadTrial.stuck)) 秒（連續 \(ReloadTrial.needed) 次）。先不開了，省電")
        case .testing:
            break
        }
        onVerdict?()
    }

    private static let trialKey = "reloadTrial " + ProcessInfo.processInfo.operatingSystemVersionString
    private static func loadTrial() -> ReloadTrial {
        UserDefaults.standard.data(forKey: trialKey).flatMap { try? JSONDecoder().decode(ReloadTrial.self, from: $0) } ?? ReloadTrial()
    }
    private static func saveTrial(_ trial: ReloadTrial) {
        UserDefaults.standard.set(try? JSONEncoder().encode(trial), forKey: trialKey)
    }

    // MARK: -

    /// 停止、休眠：小工具改顯示說明，不要繼續跑歌詞
    func close(message: String) {
        SharedStore.markClosed(message: message)
        saved = nil
        shown = [:]
        requested = [:]
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// 小工具畫面上的歌詞現在對不對：歌一樣，而且時間差 3 秒內（跳到下一首後，只比歌名會把「時間差很多」也算成對的）。
    /// 照它自己的時間表推算（iOS 沒照時間表換的話這裡不會知道）；有好幾個小工具的話看最近重算的那個
    func isRight(trackID: String?, startedAt: Date) -> Bool {
        guard let s = shown.values.max(by: { $0.lastTimelineAt < $1.lastTimelineAt }), s.isPlaying,
              let song = s.segment(at: Date()) else { return false }
        return song.trackID == trackID && abs(song.songStart.timeIntervalSince(startedAt)) < 3
    }

    private func request(_ kind: String, _ why: String, _ np: NowPlaying, audio: Bool, foreground: Bool) {
        // 不知道放了哪幾種小工具時（「全部」），對不上是哪一個重算的，不能當證據
        requested[kind] = Request(at: Date(), counts: !foreground && kind != Self.allKinds, audio: audio)
        requests += 1
        // 先寫紀錄再要求：iOS 有額度時幾乎是馬上重算，順序才不會反過來
        DiagLog.log("通知小工具刷新：\(np.title)（\(why)；\(np.lines.count) 句＋後面 \(np.upcoming?.count ?? 0) 首，"
                    + "背景音訊\(audio ? "開" : "關")，\(kind)，第 \(requests) 次）")
        if kind == Self.allKinds { WidgetCenter.shared.reloadAllTimelines() } else { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
        onRequest?()
    }

    private func readStatus(_ c: Context, now: Date) {
        for kind in requested.keys {
            if c.foreground { requested[kind]?.counts = false } // 在前景本來就不計額度
            if !c.audio { requested[kind]?.audio = false }
        }
        let latest = SharedStore.loadWidgetStatuses()
        for (kind, s) in latest {
            // 第一次讀到的是 App 啟動之前的，不算
            guard let before = shown[kind]?.lastTimelineAt, s.lastTimelineAt > before else { continue }
            onRecompute?()
            guard let asked = requested[kind], asked.at > before, s.lastTimelineAt >= asked.at else { continue }
            let delay = s.lastTimelineAt.timeIntervalSince(asked.at)
            DiagLog.log("小工具在要求後 \(Int(delay.rounded())) 秒才重算（背景音訊\(c.audio ? "開" : "關")）")
            if asked.counts { updateTrial { $0.recomputed(kind, after: delay, at: s.lastTimelineAt, withAudio: asked.audio) } }
        }
        shown = latest
        for (kind, asked) in requested where asked.counts && asked.audio && !asked.stalled
            && asked.at > (shown[kind]?.lastTimelineAt ?? .distantPast) && now.timeIntervalSince(asked.at) > ReloadTrial.stuck {
            requested[kind]?.stalled = true
            updateTrial { $0.stalled() }
        }
    }
}
