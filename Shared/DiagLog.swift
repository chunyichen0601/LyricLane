import Foundation

/// 診斷紀錄：寫進 App Group 裡的檔案，App 和小工具共用同一份。
/// 開車時沒辦法接 Xcode 看 log，所以把關鍵事件記下來，事後從「進階與診斷」匯出。
///
/// 看紀錄的重點：
/// - 「第 i/N 句」一直有在記，但動態島沒動 → App 活著，是 iOS 沒把更新顯示出來（節流）
/// - 紀錄中間出現一大段空白，或「計時器晚了 X 秒」→ App 被系統暫停過
/// - 「App 啟動」出現在開車途中 → App 被系統結束後又被叫起來
enum DiagLog {
    /// .utility：寫紀錄不急，讓系統用省電核心慢慢寫
    private static let queue = DispatchQueue(label: "lyriclane.diaglog", qos: .utility)
    /// 還沒寫進檔案的行（只在 queue 裡存取）
    private static var pending: [String] = []
    private static let maxPending = 20
    private static let maxBytes = 768 * 1024

    #if WIDGET_EXTENSION
    private static let tag = "小工具"
    #else
    private static let tag = "App"
    #endif

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        return f
    }()

    static var fileURL: URL? { SharedStore.containerURL?.appendingPathComponent("LyricLane-diag.txt") }

    /// 重要事件：馬上寫進檔案（連同之前累積的）
    static func log(_ message: String) {
        let now = Date()
        queue.async {
            append(message, at: now)
            writePending()
        }
    }

    /// 很頻繁、不急的事件（每一句歌詞）：先記在記憶體，下一筆重要事件或累積 20 筆時一起寫。
    /// 以前每一句都開檔、寫入、關檔一次。App 突然被系統結束時最多少掉最後幾句
    static func quiet(_ message: String) {
        let now = Date()
        queue.async {
            append(message, at: now)
            if pending.count >= maxPending { writePending() }
        }
    }

    /// 立刻把累積的寫完（匯出前、App 被關閉前）
    static func flush() {
        queue.sync { writePending() }
    }

    private static func append(_ message: String, at date: Date) {
        pending.append("\(formatter.string(from: date)) [\(tag)] \(message)\n")
    }

    private static func writePending() {
        guard !pending.isEmpty, let url = fileURL, let data = pending.joined().data(using: .utf8) else { return }
        pending.removeAll()
        trimIfNeeded(url)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 最後 n 行（給 App 裡的「查看最近紀錄」用）
    static func tail(_ n: Int) -> String {
        queue.sync {
            writePending()
            guard let url = fileURL, let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
            return text.split(separator: "\n", omittingEmptySubsequences: true).suffix(n).joined(separator: "\n")
        }
    }

    static func clear() {
        queue.async {
            pending.removeAll()
            guard let url = fileURL else { return }
            try? FileManager.default.removeItem(at: url)
        }
        log("紀錄已清除")
    }

    /// 超過上限就只留後半段，避免檔案一直長大
    private static func trimIfNeeded(_ url: URL) {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int,
              size > maxBytes,
              let data = try? Data(contentsOf: url) else { return }
        var tail = data.suffix(maxBytes / 2)
        // 從下一個換行開始，不要留半行
        if let nl = tail.firstIndex(of: UInt8(ascii: "\n")) { tail = tail[(nl + 1)...] }
        try? Data(tail).write(to: url, options: .atomic)
    }
}
