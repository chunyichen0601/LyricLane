import Foundation

/// 省電規則：全部是純計算、沒有副作用，可以單獨編譯測試（Tests/Rules）。
/// 「現在多熱」由 EnergyMonitor 判斷，這裡只決定「那該多久做一次事」。

enum EnergyLevel: Int {
    /// 溫度正常
    case normal
    /// 手機偏燙（serious）、低耗電模式、或使用者開了「省電優先」：歌詞照常，其他能省就省
    case saving
    /// 手機過熱（critical）：Apple 的建議是幾乎停掉所有工作。歌詞先停，降溫後自動恢復
    case paused

    /// 過熱剛解除時先等一下再恢復，避免在臨界溫度來回切換
    static let criticalCooldown: Double = 60

    static func evaluate(isCritical: Bool, isSerious: Bool, lowPowerMode: Bool, userPrefersSaving: Bool,
                         secondsSinceCritical: Double) -> EnergyLevel {
        if isCritical { return .paused }
        if isSerious, secondsSinceCritical < criticalCooldown { return .paused }
        if isSerious || lowPowerMode || userPrefersSaving { return .saving }
        return .normal
    }
}

/// 多久問一次 Spotify。
///
/// 換句靠本機計時，問 Spotify 只是為了「對時」和「發現換歌／暫停」，所以對準之後不用一直問。
/// 行動網路的無線電每次被叫醒，送完資料還會維持高功率好幾秒；固定每 5 秒問一次，
/// 等於整趟車程無線電都沒有機會休息。
enum PollPolicy {
    /// 播放中
    /// - sinceChange: 換到這首歌（或開始同步）多久了
    /// - remaining: 這首歌還剩幾秒
    /// - boosted: 剛發現狀況（暫停、對時不準），短時間內問密一點
    static func playing(sinceChange: Double, remaining: Double, level: EnergyLevel,
                        foreground: Bool, boosted: Bool) -> Double {
        let base: Double
        switch level {
        case .paused:
            base = 45
        case .saving:
            base = boosted || sinceChange < 6 ? 3 : (sinceChange < 30 ? 10 : 30)
        case .normal:
            if boosted || sinceChange < 8 {
                base = 2 // 剛換歌：取樣密一點，快速對準
            } else if sinceChange < 40 || foreground {
                base = 5 // 人通常在前幾十秒決定要不要跳歌；App 開在眼前時也要跟得快
            } else {
                base = 15
            }
        }
        // 歌快結束時，在換歌後馬上再問一次，切歌才不會慢。
        // 下限 1 秒：Spotify 換歌的瞬間會有一小段時間還在回報上一首
        return max(1, min(base, remaining + 0.3))
    }

    /// 沒在播放（暫停、或 Spotify 沒有工作階段）。idleFor：已經停了多久
    /// 恢復播放主要靠本機偵測「別的 App 開始出聲」，不是靠這裡的輪詢
    static func idle(idleFor: Double, level: EnergyLevel) -> Double {
        if level == .paused { return 45 }
        if idleFor < 30 { return 4 }
        if idleFor < 120 { return level == .normal ? 8 : 15 }
        return level == .normal ? 20 : 30
    }

    /// 連線失敗：5、10、20、30 秒。訊號差時一直重試，無線電會用最大功率，是最燙的情況
    static func error(streak: Int) -> Double {
        min(30, 5 * pow(2, Double(max(0, min(streak, 10) - 1))))
    }

    /// 停多久沒播放就自動休眠（關掉定位、音訊、輪詢）。
    /// 在車上可能是在加油、講電話，等久一點
    static func sleepAfter(inCar: Bool) -> Double { inCar ? sleepDelayInCar : sleepDelay }
    /// var：模擬測試（Tests/Simulation）會縮短，不然跑一次要等十幾分鐘
    nonisolated(unsafe) static var sleepDelay: Double = 5 * 60
    nonisolated(unsafe) static var sleepDelayInCar: Double = 15 * 60
}
