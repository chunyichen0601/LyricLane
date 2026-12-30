import Foundation

/// 什麼時候值得請 iOS 刷新小工具。純計算、沒有副作用，可以單獨編譯測試（Tests/Rules）。
///
/// iOS 不是每次都照辦。1.0.28 的紀錄（451 次要求、約 115 次放行）看起來像一個額度桶：
/// 最多存 2～3 次，用完後約 5 分鐘才補 1 次；沒額度時的要求會排隊，輪到了才執行，讀的是「當下最新」的資料。所以：
/// - 小工具照自己的時間表還是對的 → 不要求，額度留給跳歌
/// - 剛換歌先等 8 秒：可能還在跳歌；接下來幾首的歌詞也準備好了，一次排進去
/// - 已經在排隊 → 不重複要求
///
/// 用同一份紀錄的聽歌順序重播整個引擎：以前 50～54% 的時間是對的，這樣做 84～85%；
/// Spotify 給的佇列順序完全不準的話剩 58～59%（實測請看紀錄裡的「📊 這趟」）
enum WidgetPolicy {
    enum Reason: String {
        case never = "小工具還沒有畫面"
        case song = "顯示的不是這首"
        case playback = "播放／暫停不一樣"
        case position = "時間對不上"
        case lyrics = "歌詞剛抓到"
        case settings = "字級或快慢改了"
        case activity = "即時動態不見了或回來了"
        case next = "接下來的歌不一樣了"
        case extend = "後面可以多排幾首"
    }

    /// 換歌、暫停後先停這麼久才要求刷新。重播的結果：3 秒 72%（跳歌時把額度用光）、8 秒 84%、15 秒 82%、30 秒 81%
    static let settle: Double = 8
    /// 已經證實不計額度（ReloadTrial）時換歌後等這麼久：不怕用光，只要避開連續跳歌
    static let settleWhenFree: Double = 4
    /// 歌詞與接下來幾首還沒準備好（網路慢）的話，從發現換歌起最多等這麼久
    static let prepareMax: Double = 12
    /// 要求之後這麼久都沒有重算，當作 iOS 漏掉了，再要求一次
    static let queueTimeout: Double = 360

    /// 小工具現在（照它自己的時間表）顯示的，跟應該顯示的差在哪；nil = 沒問題，不用刷新
    static func reason(shown: WidgetStatus?, wanted np: NowPlaying, now: Date, tolerance: Double) -> Reason? {
        // 沒在播：小工具還在自己跑歌詞才需要叫它停。它也停著、或排好的都播完了，就不用特地刷，額度留到開始播
        guard np.isPlaying else { return shown?.isPlaying == true && shown?.segment(at: now) != nil ? .playback : nil }
        guard let shown else { return .never }
        guard shown.isPlaying else { return .playback }

        // 跟「現在重算的話會排成什麼樣子」比，差在重要的地方才要求
        let fresh = WidgetSchedule(np, now: now).segments
        guard let want = fresh.first else { return nil } // App 的資料也過期了，刷了也沒用
        guard let have = shown.segment(at: now), have.trackID == want.trackID else { return .song }
        if abs(have.songStart.timeIntervalSince(want.songStart)) > tolerance { return .position }
        if want.hasLyrics, !have.hasLyrics { return .lyrics }
        if shown.look != np.look { return .settings }
        if shown.asksToReopen != (np.activityLost ?? false) { return .activity }
        guard fresh.count > 1 else { return nil }
        guard let planned = shown.next(after: now) else { return .extend }
        return planned.trackID != fresh[1].trackID || (fresh[1].hasLyrics && !planned.hasLyrics) ? .next : nil
    }

    /// 等夠久了嗎
    /// - changedAt: 真正換到這首歌（或開始同步、拖進度）的時間
    /// - pausedAt: 從什麼時候開始沒在播放；播放中是 nil
    /// - preparingSince: 從什麼時候開始準備歌詞與接下來幾首；準備好了是 nil
    /// - free: 現在刷新不計額度
    static func isSettled(now: Date, changedAt: Date, pausedAt: Date?, preparingSince: Date?, free: Bool = false) -> Bool {
        guard now.timeIntervalSince(changedAt) >= (free ? settleWhenFree : settle) else { return false }
        if let pausedAt { return now.timeIntervalSince(pausedAt) >= settle }
        guard let preparingSince else { return true }
        return now.timeIntervalSince(preparingSince) >= prepareMax
    }

    /// 上次的要求還在 iOS 那邊排隊。App 在前景時刷新不計額度，等 10 秒沒動靜就再要求
    static func isQueued(requestedAt: Date?, recomputedAt: Date?, now: Date, foreground: Bool) -> Bool {
        guard let requestedAt, requestedAt > (recomputedAt ?? .distantPast) else { return false }
        return now.timeIntervalSince(requestedAt) < (foreground ? 10 : queueTimeout)
    }
}
