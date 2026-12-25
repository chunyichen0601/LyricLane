import Foundation

/// App 與 CarPlay 小工具之間共用的資料（透過 App Group）。
/// App 把「這首＋接下來幾首的時間表」寫進檔案，小工具自己照表換句、換歌，
/// 不需要 App 每句都去更新（iOS 會限制刷新次數，見 WidgetPolicy）。
enum SharedStore {
    static let widgetKind = "CarLyrics"
    static let widgetKindInfo = "CarLyricsInfo"
    static let widgetKindAdjust = "CarLyricsAdjust"
    static let widgetKinds = [widgetKind, widgetKindInfo, widgetKindAdjust]
    private static let defaultGroup = "group.com.example.dynlyrics"

    /// SideStore／AltStore 用免費帳號簽名時會改掉 App Group 名稱，
    /// 並把真正的名稱寫進 Info.plist 的 ALTAppGroups；先找它，找不到才用預設值。
    static let groupID: String = {
        func groups(at bundleURL: URL) -> [String]? {
            let dict = NSDictionary(contentsOf: bundleURL.appendingPathComponent("Info.plist")) as? [String: Any]
            return dict?["ALTAppGroups"] as? [String]
        }
        let me = Bundle.main.bundleURL
        // 小工具在 App.app/PlugIns/X.appex 裡，往上兩層就是主 App
        let host = me.deletingLastPathComponent().deletingLastPathComponent()
        for url in [me, host] {
            if let g = groups(at: url), let first = g.first(where: { $0.contains("dynlyrics") }) ?? g.first {
                return first
            }
        }
        return defaultGroup
    }()

    static var isAvailable: Bool { containerURL != nil }

    /// 只有模擬測試會改（幾組同時跑，各用各的資料夾）
    nonisolated(unsafe) static var containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)

    // 用「檔案」而不是 UserDefaults 交換資料：
    // UserDefaults 跨程式（App ↔ 小工具）可能讀到快取的舊值，檔案每次讀都是最新的。
    private static var nowPlayingURL: URL? { containerURL?.appendingPathComponent("nowPlaying.json") }
    private static func widgetStatusURL(_ kind: String) -> URL? {
        containerURL?.appendingPathComponent("widgetStatus-\(kind).json")
    }

    static func save(_ value: NowPlaying) {
        guard let url = nowPlayingURL, let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - 小工具重算

    /// 小工具被 iOS 叫起來重算時呼叫：讀最新的資料、排出時間表，並留下紀錄，App 才知道小工具現在顯示什麼。
    /// 回傳 nil = 還沒有資料（剛安裝，或讀不到共用空間）
    static func makeTimeline(kind: String, note: String) -> (data: NowPlaying, schedule: WidgetSchedule)? {
        let now = Date()
        guard let np = load() else {
            DiagLog.log("小工具重算：（沒有資料），\(kind)")
            return nil
        }
        let schedule = WidgetSchedule(np, now: now)
        if let url = widgetStatusURL(kind), let data = try? JSONEncoder().encode(WidgetStatus(np, schedule, at: now)) {
            try? data.write(to: url, options: .atomic)
        }
        let what = np.isPlaying ? schedule.segments.map(\.title).joined(separator: " → ")
            : "沒在播放（\(np.message.isEmpty ? np.title : np.message)）"
        let span = schedule.slots.last.map { Int($0.date.timeIntervalSince(now)) } ?? 0
        DiagLog.log("小工具重算：\(what)，\(schedule.slots.count) 個時間點，涵蓋 \(span) 秒，\(note)")
        return (np, schedule)
    }

    /// 每一種小工具上次重算時留下的紀錄（沒加過的就沒有）
    static func loadWidgetStatuses() -> [String: WidgetStatus] {
        var out: [String: WidgetStatus] = [:]
        for kind in widgetKinds {
            guard let url = widgetStatusURL(kind), let data = try? Data(contentsOf: url) else { continue }
            out[kind] = try? JSONDecoder().decode(WidgetStatus.self, from: data)
        }
        return out
    }

    /// App 被關閉或自動休眠：小工具改顯示說明，不要停在舊歌詞
    static func markClosed(message: String = "LyricLane 已關閉") {
        guard var np = load() else { return }
        np.isPlaying = false
        np.lines = []
        np.upcoming = nil
        np.activityLost = nil
        np.notice = nil
        np.message = message
        save(np)
    }

    static func load() -> NowPlaying? {
        guard let url = nowPlayingURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(NowPlaying.self, from: data)
    }
}
