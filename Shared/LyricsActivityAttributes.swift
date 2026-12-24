import ActivityKit
import Foundation

/// App 與 Widget 共用的即時動態資料。
struct LyricsActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var line: String
        var nextLine: String
        var title: String
        var artist: String
        var isPlaying: Bool
        /// 對應歌曲 0 秒的時間點（給進度條自動前進用，不需要每秒更新）
        var trackStart: Date
        var trackEnd: Date
        /// 暫停時顯示的進度 0...1
        var pausedProgress: Double
        /// CarPlay 歌詞字級（pt）。空間不夠時會自動縮小，不會被截斷
        var carFontSize: Double
        /// CarPlay 是否顯示下一句（關閉可讓目前這句更大）
        var carShowNext: Bool
        /// 上一句（CarPlay 版面用）
        var prevLine: String = ""
        /// CarPlay 上一句／下一句字級（pt），在 App 的 ⚙️ 調整
        var carPrevFontSize: Double = 14
        var carNextFontSize: Double = 16
        var carShowPrev: Bool = true
        /// 鎖定畫面的進度條會自己一直前進、螢幕亮著就要一直重畫；省電模式時不顯示
        var showProgress: Bool = true
        /// 每次送出就 +1，用來確認 iOS 有沒有真的套用／畫出來（診斷用，由 LiveActivityManager 填）
        var seq: Int = 0
    }
}
