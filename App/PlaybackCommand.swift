import Foundation

// 小工具上的 ⏸／▶／⏭：失敗時跟使用者說什麼、送出之後 Spotify 回報的狀態能不能信。
// 純計算、沒有副作用，可以單獨編譯測試（Tests/Rules）。

enum PlaybackAction: String {
    case pause = "⏸"
    case play = "▶"
    case next = "⏭"
}

/// 按了沒效果的原因
enum PlaybackProblem: Equatable {
    /// 登入時沒有「控制播放」的權限（1.0.51 以前的登入都沒有），或登入已經失效
    case needsLogin
    case needsPremium
    /// Spotify 沒在執行，或停太久被 iOS 收起來了
    case noDevice
    /// Spotify 說好，但等了幾秒還看不到變化（叫不醒，或回報的網路斷了）
    case noEffect
    /// Spotify 說現在不行：本來就停著（在播）了，或現在不能跳歌
    case refused
    case busy
    case offline
    case other(Int)

    /// 看 Web API 的回應；nil = 收下了
    static func from(status: Int, body: Data) -> PlaybackProblem? {
        struct Reply: Decodable {
            struct Detail: Decodable {
                var message: String?
                var reason: String?
            }
            var error: Detail
        }
        let error = (try? JSONDecoder().decode(Reply.self, from: body))?.error
        let text = "\(error?.reason ?? "") \(error?.message ?? "")".lowercased()
        switch status {
        case 200..<300: return nil
        case 401: return .needsLogin
        case 403 where text.contains("premium"): return .needsPremium
        case 403 where text.contains("scope") || text.contains("permission"): return .needsLogin
        case 403: return .refused
        case 404: return .noDevice
        case 429: return .busy
        default: return .other(status)
        }
    }

    /// 顯示在小工具上的話，要短。nil = 不用說，重新問一次狀態就好
    func message(for action: PlaybackAction) -> String? {
        switch self {
        case .needsLogin: return "請打開 App 重新登入"
        case .needsPremium: return "要有 Spotify Premium"
        case .noDevice: return action == .pause ? "Spotify 沒有在播" : "先到 Spotify 按播放"
        case .noEffect: return action == .next ? "還不知道換成哪首" : "先到 Spotify 按播放"
        case .refused: return action == .next ? "現在不能跳歌" : nil
        case .busy: return "按太快了，等一下再按"
        case .offline: return "沒有網路，再按一次"
        case .other: return "Spotify 沒反應，再按一次"
        }
    }
}

/// Spotify 看得到的裝置（手機、電腦、喇叭…）
struct SpotifyDevice: Decodable {
    var id: String?
    var type: String
    var is_active: Bool
    var is_restricted: Bool

    /// 要叫哪一台播：正在用的，不然就是手機
    static func target(in devices: [SpotifyDevice]) -> String? {
        let usable = devices.filter { $0.id != nil && !$0.is_restricted }
        return (usable.first { $0.is_active } ?? usable.first { $0.type.lowercased() == "smartphone" })?.id
    }
}

/// Spotify 剛收下的指令。
/// 網路回報的播放狀態會慢個一兩秒，這段時間收到的舊狀態不能用，不然歌詞會停了又走，或跳回上一首
struct PlaybackCommand: Equatable {
    enum Verdict {
        /// 還是按按鈕之前的狀態
        case stale
        /// 換歌了，但可能只是中間那首（連按好幾次下一首）：先顯示，還要再問
        case partly
        case settled
    }

    let action: PlaybackAction
    /// 按的時候在播哪首、唱到幾秒。nil = 不知道（App 剛被這個按鈕叫起來）
    let trackID: String?
    let position: Double
    let acceptedAt: Date
    /// 連續按了幾次
    var presses = 1
    /// 收到過新的狀態了。不馬上丟掉這個指令：接下來幾秒偶爾還會再收到一次舊的
    var confirmed = false

    /// 過了這麼久 Spotify 還是說舊的，就以它為準
    static let patience = 6.0
    /// 連按下一首時，最後一次按完這麼久之後的回報才算數
    static let settle = 1.5

    func isOver(at now: Date) -> Bool { now.timeIntervalSince(acceptedAt) > Self.patience }

    /// 還沒跟上的話，多久再問一次
    var recheck: Double { action == .next ? 0.5 : 1.5 }

    /// Spotify 回報的狀態是不是已經反映這個指令了。id 是 nil = 它說沒有在播任何東西
    func judge(_ id: String?, isPlaying: Bool, position reported: Double, at now: Date) -> Verdict {
        switch action {
        case .pause:
            return isPlaying ? .stale : .settled
        case .play:
            return isPlaying ? .settled : .stale
        case .next:
            // 只有一首、或單曲重複時，下一首還是同一首，但會從頭播
            guard let id, id != trackID || reported < position - 2 else { return .stale }
            let unsure = presses > 1 || trackID == nil
            return unsure && now.timeIntervalSince(acceptedAt) < Self.settle ? .partly : .settled
        }
    }
}
