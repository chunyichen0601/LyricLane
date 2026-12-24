import Foundation
import notify

/// 系統內建的「小告示板」：每個名字可以放一個 64 位元的數字，別的程式也讀得到。
/// 不用檔案、不用網路，也不需要 App Group
enum DarwinState {
    private static let lock = NSLock()
    /// 註冊過就一直留著：沒有人註冊的名字，系統會把它的值丟掉
    nonisolated(unsafe) private static var tokens: [String: Int32] = [:]

    private static func token(_ name: String) -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        if let t = tokens[name] { return t }
        var t: Int32 = 0
        guard notify_register_check(name, &t) == 0 else { return nil } // 0 = NOTIFY_STATUS_OK
        tokens[name] = t
        return t
    }

    static func read(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        guard let t = token(name), notify_get_state(t, &value) == 0 else { return nil }
        return value
    }

    static func write(_ name: String, _ value: UInt64) {
        if let t = token(name) { notify_set_state(t, value) }
    }

    /// 螢幕是不是關著。系統內部的名字、不是公開 API（自用沒關係）。
    /// 哪天 iOS 不給讀了會變成一直是 false，所以只有 true 可以相信
    static var screenOff: Bool? { read("com.apple.springboard.hasBlankedScreen").map { $0 != 0 } }
}

/// 即時動態「畫出來了沒」：iOS 叫我們畫即時動態時記下是第幾次更新，App 寫診斷紀錄時讀出來比對。
///
/// 以前寫檔案，紀錄裡永遠是「CarPlay 畫出 #0（從未）」：Apple 的文件說每個即時動態都在自己的沙盒裡執行，
/// 檔案應該是寫不出去。改用不需要檔案權限的 DarwinState
enum DrawProbe {
    enum Place: String, CaseIterable { case carPlay, other }

    private static func name(_ place: Place) -> String { "com.example.dynlyrics.drawn.\(place.rawValue)" }

    /// 高 24 位元放序號，低 40 位元放時間（毫秒，從 2001 年起算，可以用到 2035 年）
    static func record(seq: Int, at place: Place) {
        guard seq > 0, read(place)?.seq != seq else { return } // 同一次更新只記第一次畫
        let ms = UInt64(max(0, Date().timeIntervalSinceReferenceDate * 1000))
        DarwinState.write(name(place), UInt64(seq & 0xFF_FFFF) << 40 | ms & 0xFF_FFFF_FFFF)
    }

    static func read(_ place: Place) -> (seq: Int, at: Date)? {
        guard let v = DarwinState.read(name(place)), v != 0 else { return nil }
        return (Int(v >> 40), Date(timeIntervalSinceReferenceDate: Double(v & 0xFF_FFFF_FFFF) / 1000))
    }

    /// App 啟動時呼叫：序號每次啟動從 1 開始，舊紀錄清掉才比得準；也讓系統替我們保留這兩個名字
    static func reset() {
        for place in Place.allCases { DarwinState.write(name(place), 0) }
    }
}
