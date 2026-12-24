// 省電規則的測試。不需要 Xcode 或手機：
//   swiftc App/EnergyPolicy.swift App/SilentAudio.swift Tests/Rules/main.swift -o /tmp/energy-tests && /tmp/energy-tests
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1 }
    print("\(ok ? "✓" : "✗ 第 \(line) 行") \(what)")
}

// MARK: 省電等級
func level(critical: Bool = false, serious: Bool = false, low: Bool = false, user: Bool = false, since: Double = .infinity) -> EnergyLevel {
    .evaluate(isCritical: critical, isSerious: serious, lowPowerMode: low, userPrefersSaving: user, secondsSinceCritical: since)
}
check(level() == .normal, "溫度正常 → 一般模式")
check(level(serious: true) == .saving, "偏燙 → 省電")
check(level(low: true) == .saving && level(user: true) == .saving, "低耗電模式、省電優先 → 省電")
check(level(critical: true, user: true) == .paused, "過熱 → 暫停")
check(level(serious: true, since: 10) == .paused, "剛從過熱降到偏燙：先不恢復，避免來回切換")
check(level(serious: true, since: 61) == .saving, "偏燙超過 60 秒 → 恢復成省電")
check(level(since: 10) == .normal, "直接降到正常 → 立刻恢復")

// MARK: 輪詢間隔
func playing(_ since: Double, _ remaining: Double, _ l: EnergyLevel = .normal, fg: Bool = false, boost: Bool = false) -> Double {
    PollPolicy.playing(sinceChange: since, remaining: remaining, level: l, foreground: fg, boosted: boost)
}
check(playing(3, 200) == 2, "剛換歌：2 秒")
check(playing(20, 200) == 5, "前 40 秒：5 秒")
check(playing(60, 200) == 15, "對準之後在背景：15 秒")
check(playing(60, 200, fg: true) == 5, "App 開在眼前：5 秒")
check(playing(60, 200, .saving) == 30, "省電：30 秒")
check(playing(60, 200, boost: true) == 2, "剛發現狀況：2 秒")
check(abs(playing(230, 6) - 6.3) < 0.001, "快唱完：換歌後馬上問")
check(playing(240, -5) == 1, "Spotify 還在回報上一首：最快 1 秒，不會狂打")

check(PollPolicy.idle(idleFor: 5, level: .normal) == 4, "剛暫停：4 秒")
check(PollPolicy.idle(idleFor: 300, level: .normal) == 20, "停很久：20 秒")
check([1, 2, 3, 4, 50].map { PollPolicy.error(streak: $0) } == [5, 10, 20, 30, 30], "連線失敗：5、10、20、30、30 秒")
check(PollPolicy.sleepAfter(inCar: true) > PollPolicy.sleepAfter(inCar: false), "車上等比較久才休眠")

// 即時動態 2 分鐘沒更新會顯示「已停止」；沒換句時靠輪詢順便送心跳（超過 60 秒才送），間隔不能太長
for l in [EnergyLevel.normal, .saving, .paused] {
    let slowest = max(playing(999, 999, l), PollPolicy.idle(idleFor: 999, level: l), PollPolicy.error(streak: 99))
    check(60 + slowest < 120, "心跳來得及（\(l)：最慢 \(slowest) 秒問一次）")
}

// MARK: 一首 4 分鐘的歌要問幾次
func requests(song: Double, _ interval: (Double) -> Double) -> Int {
    var t = 0.0, n = 0
    while t < song { n += 1; t += interval(t) }
    return n
}
let before = requests(song: 240) { t in t < 12 ? 2 : max(0.5, min(5, 240 - t + 0.3)) }
let after = requests(song: 240) { t in playing(t, 240 - t) }
let saving = requests(song: 240) { t in playing(t, 240 - t, .saving) }
print("4 分鐘的歌：以前 \(before) 次、現在 \(after) 次、省電 \(saving) 次")
check(after * 2 <= before, "網路請求至少減半")
check(saving < after, "省電模式更少")

// MARK: 靜音 WAV
let wav = SilentAudio.wav
func u32(_ at: Int) -> Int { (0..<4).reduce(0) { $0 | Int(wav[at + $1]) << (8 * $1) } }
check(wav.count == 44 + 160_000 && u32(4) == wav.count - 8 && u32(40) == 160_000, "WAV 標頭長度正確")
check(String(decoding: wav[0..<4], as: UTF8.self) == "RIFF" && String(decoding: wav[8..<16], as: UTF8.self) == "WAVEfmt "
      && String(decoding: wav[36..<40], as: UTF8.self) == "data" && u32(24) == 8_000, "WAV 標頭內容正確")
check(wav[44...].allSatisfy { $0 == 0 }, "內容全是靜音")

print(failures == 0 ? "全部通過" : "\(failures) 項失敗")
exit(failures == 0 ? 0 : 1)
