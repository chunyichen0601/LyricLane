// 模擬測試用的假 WidgetKit
import Foundation

@MainActor
public final class WidgetCenter {
    public static let shared = WidgetCenter()
    /// App 要求了幾次、iOS 真的重算了幾次
    public private(set) var requests = 0
    public private(set) var recomputes = 0
    /// 小工具被叫起來重算時做的事（測試接上 SharedStore.makeTimeline）
    public var onRecompute: ((String) -> Void)?

    /// iOS 的刷新額度：最多存 capacity 次，每 refill 秒補 1 次；用完了就排隊，補到了才執行。
    /// 數字是從 1.0.28 的紀錄擬合的（約 3 次、315 秒）；預設不限制
    public var capacity = Double.infinity { didSet { tokens = capacity } }
    public var refill = 315.0
    /// 現在要求的話不計額度（Apple 說 App 有音訊工作階段時就是這樣）；預設一律要計
    public var isFree: () -> Bool = { false }
    private var tokens = Double.infinity
    private var updatedAt = Date()
    private var queued = Set<String>()

    public func reloadTimelines(ofKind kind: String) {
        requests += 1
        run(kind)
    }

    public func reloadAllTimelines() {
        requests += 1
        run("CarLyricsInfo")
    }

    /// 使用者按了小工具上的按鈕：保證重算，不計額度
    public func buttonPressed(_ kind: String) {
        recomputes += 1
        onRecompute?(kind)
    }

    private func run(_ kind: String) {
        guard onRecompute != nil, kind == "CarLyricsInfo" else { return } // 假設使用者只放了這一個
        let now = Date()
        if capacity.isFinite, !isFree() {
            tokens = min(capacity, tokens + now.timeIntervalSince(updatedAt) / refill)
            updatedAt = now
            guard tokens >= 1 else {
                guard queued.insert(kind).inserted else { return }
                let wait = (1 - tokens) * refill
                Task {
                    try? await Task.sleep(nanoseconds: UInt64((wait + 0.05) * 1e9))
                    self.queued.remove(kind)
                    self.run(kind)
                }
                return
            }
            tokens -= 1
        }
        recomputes += 1
        onRecompute?(kind)
    }
}
