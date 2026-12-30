// 純計算規則的測試：省電、小工具時間表、刷新時機、每趟統計、播放按鈕、歌詞斷行。不需要 Xcode 或手機（Linux 也能跑）：
//   Tests/run-rules.sh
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

// MARK: 小工具時間表
let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
/// 每 10 秒一句：A0、A1、A2…（第一句在第 10 秒）
func song(_ id: String, _ duration: Double = 200, lines: Int = 19) -> NowPlaying.Song {
    .init(id: id, title: "歌\(id)", artist: "歌手", duration: duration,
          lines: (0..<lines).map { .init(time: Double($0 + 1) * 10, text: "\(id)\($0)") })
}
func playing(_ s: NowPlaying.Song, start: Double = 0, next: [NowPlaying.Song] = [], isPlaying: Bool = true,
             paused: Double = 0, offset: Double = 0, lost: Bool? = nil) -> NowPlaying {
    NowPlaying(title: s.title, artist: s.artist, isPlaying: isPlaying, lines: s.lines, trackStart: at(start),
               pausedPosition: paused, duration: s.duration, offset: offset, carFontSize: 26, carShowNext: true,
               message: "", lead: 0.5, trackID: s.id, upcoming: next, activityLost: lost)
}
/// 小工具在某個時間畫面上是哪一句
func line(_ s: WidgetSchedule, _ t: Double) -> String { s.slots.last { $0.date <= at(t) }?.line ?? "（沒有）" }

let abc = playing(song("A"), next: [song("B"), song("C", lines: 0), song("D")])
let plan = WidgetSchedule(abc, now: at(25))
check(line(plan, 25) == "A1" && plan.slots[0].previous == "A0" && plan.slots[0].next == "A2", "從現在這句開始，前後句正確")
check(line(plan, 29.4) == "A1" && line(plan, 29.6) == "A2", "提早 0.5 秒換句")
check(line(plan, 199) == "A18" && line(plan, 201) == "♪ 歌B" && line(plan, 210) == "B0", "這首唱完自動接下一首：先顯示歌名，再逐句")
check(line(plan, 401) == "歌C" && line(plan, 601) == "♪ 歌D" && line(plan, 790) == "D18", "沒有歌詞的歌顯示歌名，後面照樣接下去")
check(line(plan, 802) == "♪ 等待下一首" && plan.slots.last?.isNote == true, "全部唱完：等待下一首")
check(plan.segments.map(\.trackID) == ["A", "B", "C", "D"] && plan.segments[1].from == at(200) && plan.segments[1].to == at(400), "記下每首歌的顯示時間")
check(zip(plan.slots, plan.slots.dropFirst()).allSatisfy { $0.date < $1.date }, "時間點由早到晚、沒有重複")
check(line(WidgetSchedule(abc, now: at(430)), 430) == "歌C", "App 存檔後過很久才重算：直接從該在的那首開始")
let over = WidgetSchedule(abc, now: at(900))
check(over.slots.count == 1 && over.slots[0].line == "♪ 等待下一首" && over.slots[0].date == at(900) && over.segments.isEmpty, "全部過期：只剩等待下一首，不會有過去的時間")

// 每 10 秒一句，比上限多 19 句：從頭排排不完，唱掉 30 句之後就排得下，還能接下一首
let most = WidgetSchedule.limit
let long = playing(song("L", Double(most + 20) * 10, lines: most + 19), next: [song("B")])
let cut = WidgetSchedule(long, now: at(0))
check(cut.slots.count == most + 1 && line(cut, Double(most + 10) * 10) == "♪ 歌L" && cut.segments.count == 1, "太長：排滿就停，最後顯示歌名而不是卡在一句")
let exact = WidgetSchedule(playing(song("E", 200, lines: 19), next: [song("B")]), now: at(0), limit: 20)
check(exact.slots.count == 21 && line(exact, 250) == "♪ 歌B", "剛好排滿：下一首至少換成歌名")
let paused = WidgetSchedule(playing(song("A"), isPlaying: false, paused: 35), now: at(500))
check(paused.slots.count == 1 && paused.slots[0].line == "A2" && paused.segments[0].to == nil, "暫停：停在那一句")
check(line(WidgetSchedule(playing(song("A", 0)), now: at(0)), 5_000) == "A18", "不知道歌多長：停在最後一句，不接下一首")
var closed = playing(song("A", lines: 0), isPlaying: false); closed.message = "LyricLane 已關閉"
check(WidgetSchedule(closed, now: at(0)).slots.map(\.line) == ["LyricLane 已關閉"], "關閉：顯示說明")

// 按鈕沒效果的說明：顯示到 until（第 32 秒）為止
func notices(_ np: NowPlaying, _ now: Double) -> [String] {
    var np = np
    np.notice = .init(text: "！", until: at(32))
    let s = WidgetSchedule(np, now: at(now)).slots
    return [now, 31, 33].map { t in (s.last { $0.date <= at(t) }.map { $0.line + ($0.notice ?? "") }) ?? "（沒有）" }
}
check(notices(abc, 25) == ["A1！", "A2！", "A2"], "播放中：換句後說明還在，時間到就消失")
check(notices(playing(song("A"), isPlaying: false, paused: 35), 25) == ["A2！", "A2！", "A2"], "暫停：時間到也會消失")
check(notices(abc, 40)[0] == "A3" && WidgetSchedule(abc, now: at(25)).slots.allSatisfy { $0.notice == nil }, "過期的、沒有說明的：不顯示")

// 舊版存的檔案沒有新欄位，也要讀得到
var old = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(abc)) as! [String: Any]
for key in ["trackID", "upcoming", "activityLost", "notice"] { old[key] = nil }
check((try? JSONDecoder().decode(NowPlaying.self, from: JSONSerialization.data(withJSONObject: old)))?.lines.count == 19, "讀得到舊版存的資料")
check(abc.isSame(as: { var x = abc; x.trackStart = at(0.1); return x }()) && !abc.isSame(as: { var x = abc; x.trackStart = at(0.4); return x }())
      && !abc.isSame(as: { var x = abc; x.upcoming = []; return x }()), "對時只差一點點：不用重寫檔案")

// MARK: 要不要請 iOS 刷新
func status(_ np: NowPlaying, at t: Double) -> WidgetStatus { .init(np, WidgetSchedule(np, now: at(t)), at: at(t)) }
func reason(_ shown: WidgetStatus?, _ np: NowPlaying, _ t: Double) -> WidgetPolicy.Reason? {
    WidgetPolicy.reason(shown: shown, wanted: np, now: at(t), tolerance: 1.5)
}
let shown = status(abc, at: 10)
check(reason(nil, abc, 10) == .never, "小工具還沒有畫面 → 要")
check(reason(shown, abc, 100) == nil, "一樣 → 不用")
let onB = playing(song("B"), start: 200.8, next: [song("C", lines: 0), song("D")])
check(reason(shown, onB, 230) == nil, "自然換到排好的下一首（差 0.8 秒）→ 不用")
check(reason(shown, playing(song("B"), start: 100, next: [song("C", lines: 0)]), 110) == .song, "提早跳到下一首 → 要")
check(reason(shown, playing(song("X"), start: 200, next: []), 210) == .song, "播了沒排到的歌 → 要")
check(reason(shown, playing(song("A"), start: 3, next: [song("B")]), 100) == .position, "同一首但差 3 秒（暫停過或拖了進度）→ 要")
check(reason(shown, playing(song("A"), isPlaying: false, paused: 50), 60) == .playback, "暫停了，小工具還在跑歌詞 → 要")
check(reason(shown, playing(song("D"), isPlaying: false, paused: 200), 900) == nil, "暫停，小工具也播完了 → 不用")
let shownPaused = status(playing(song("A"), isPlaying: false, paused: 50), at: 60)
check(reason(shownPaused, playing(song("A"), start: 10), 70) == .playback, "恢復播放 → 要")
check(reason(shownPaused, playing(song("B"), isPlaying: false, paused: 3), 70) == nil, "都沒在播，只是換了一首 → 不用，等開始播再說")
check(reason(shown, playing(song("C"), start: 400), 410) == .lyrics, "排的時候沒有歌詞，現在有了 → 要")
check(reason(shown, playing(song("A"), next: [song("B")], offset: 0.1), 100) == .settings, "改了快慢 → 要")
check(reason(shown, playing(song("A"), next: [song("B")], lost: true), 100) == .activity, "即時動態不見了 → 要")
check(reason(shown, playing(song("A"), next: [song("X")]), 100) == .next, "使用者改了播放佇列 → 要")
check(reason(shown, playing(song("D"), start: 600, next: [song("E")]), 610) == .extend, "唱到排好的最後一首，又有新的 → 要")
check(reason(shown, playing(song("D"), start: 600), 610) == nil, "最後一首但不知道後面是什麼 → 不用")
check(reason(status(long, at: 0), long, 100) == nil && reason(status(long, at: 0), long, 300) == .extend
      && reason(status(long, at: 300), long, 310) == nil, "歌太長：後面排不下時不要求，排得下了才要求一次")
var none = playing(song("A")); none.trackID = nil; none.isPlaying = false
check(reason(shown, none, 50) == .playback && reason(status(closed, at: 0), none, 50) == nil && reason(nil, none, 50) == nil,
      "沒有歌：小工具還在跑歌詞才需要改")

func settled(_ t: Double, changed: Double = 0, paused: Double? = nil, preparing: Double? = nil) -> Bool {
    WidgetPolicy.isSettled(now: at(t), changedAt: at(changed), pausedAt: paused.map(at), preparingSince: preparing.map(at))
}
check(!settled(7.9) && settled(8), "剛換歌先等 8 秒")
check(!settled(8, preparing: 0) && settled(12, preparing: 0), "歌詞和接下來的歌還沒準備好：最多等 12 秒")
check(!settled(21, preparing: 20) && settled(21), "換歌 20 秒後才發現：等歌詞準備好就刷，不用再等 8 秒")
check(!settled(105, paused: 100) && settled(108, paused: 100, preparing: 107), "暫停 8 秒以上才算數（紀錄裡 42 次暫停有 38 次在 8 秒內恢復）")
func queued(_ requested: Double?, _ recomputed: Double?, _ t: Double, fg: Bool = false) -> Bool {
    WidgetPolicy.isQueued(requestedAt: requested.map(at), recomputedAt: recomputed.map(at), now: at(t), foreground: fg)
}
check(!queued(nil, nil, 0) && queued(10, 5, 100) && !queued(10, 12, 100), "要求過、還沒重算 → 在排隊")
check(!queued(10, 5, 371) && !queued(10, nil, 21, fg: true), "太久沒動靜（前景 10 秒、背景 6 分鐘）→ 再要求一次")

check(WidgetPolicy.isSettled(now: at(4), changedAt: at(0), pausedAt: nil, preparingSince: nil, free: true)
      && !WidgetPolicy.isSettled(now: at(3), changedAt: at(0), pausedAt: nil, preparingSince: nil, free: true), "確定不計額度：換歌 4 秒後就刷")
check(!WidgetPolicy.isSettled(now: at(105), changedAt: at(0), pausedAt: at(100), preparingSince: nil, free: true), "不計額度時，暫停還是等 8 秒（大多很快又繼續播）")

// MARK: 車上要不要開無聲音訊
func whyOff(_ verdict: ReloadTrial.Verdict = .testing, enabled: Bool = true, widget: Bool = true,
            car: Double = 0, playing: Double = 0, hot: Double = .infinity) -> CarAudioPolicy.Off? {
    CarAudioPolicy.whyOff(enabled: enabled, usesWidget: widget, verdict: verdict, sinceCarPlay: car, sincePlaying: playing, sinceHot: hot)
}
check(whyOff() == nil && whyOff(.works) == nil, "在車上、在播、不燙 → 開")
check(whyOff(enabled: false) == .disabled && whyOff(widget: false) == .noWidget && whyOff(.useless) == .useless, "設定關掉、沒放小工具、試過沒用 → 不開")
check(whyOff(car: 20) == nil && whyOff(car: 31) == .notInCar, "離開 CarPlay 超過 30 秒 → 關")
check(whyOff(playing: 59) == nil && whyOff(playing: 61) == .notPlaying, "暫停超過 1 分鐘 → 關")
check(whyOff(hot: 0) == .hot && whyOff(hot: 299) == .hot && whyOff(hot: 301) == nil, "偏燙 → 馬上關，降溫 5 分鐘後才再開")

// MARK: 無聲音訊有沒有用
/// 每隔 gap 秒要求一次，iOS 都在 1 秒內重算
func trial(_ times: Int, every gap: Double, audio: Bool = true) -> ReloadTrial {
    var t = ReloadTrial()
    for n in 0..<times { t.recomputed("a", after: 1, at: at(Double(n) * gap), withAudio: audio) }
    return t
}
check(trial(5, every: 20).verdict == .testing && trial(6, every: 20).verdict == .works, "前 3 次本來就有額度，不算；再 3 次還是馬上重算 → 有用")
check(trial(50, every: 320).verdict == .testing, "慢慢聽、額度一直夠用：看不出來，不下結論")
check(trial(50, every: 20, audio: false).verdict == .testing, "無聲音訊沒開的不算")
var twoKinds = ReloadTrial()
for n in 0..<3 { for kind in ["a", "b"] { twoKinds.recomputed(kind, after: 1, at: at(Double(n) * 20), withAudio: true) } }
check(twoKinds.proofs == 0, "兩種小工具各有各的額度")
var slow = trial(3, every: 20)
slow.recomputed("a", after: 290, at: at(400), withAudio: true)
check(slow.proofs == 0, "排隊很久才重算，不是證據")
slow.stalled(); slow.stalled()
check(slow.verdict == .testing, "卡住兩次：再看看")
var nextTrip = slow; nextTrip.beginTrip(); nextTrip.stalled()
check(nextTrip.verdict == .testing, "換一趟重新數，偶爾卡一次不會累積成沒用")
slow.stalled()
check(slow.verdict == .useless, "連續卡住三次 → 沒用")
slow.beginTrip()
check(slow.verdict == .useless, "沒用的結論下一趟還記得")
var worked = trial(6, every: 20)
worked.stalled(); worked.stalled(); worked.beginTrip()
check(worked.verdict == .works && worked.stalls == 0, "有用的結論下一趟也記得")
for _ in 0..<3 { worked.stalled() }
check(worked.verdict == .useless, "本來有用、後來連續卡住 → 改判沒用")
check((try? JSONDecoder().decode(ReloadTrial.self, from: JSONEncoder().encode(trial(6, every: 20))))?.verdict == .works, "結論存得起來")

// MARK: 每趟統計
var trip = TripStats(at: at(0))
trip.change(to: .init(playing: true, widget: false, activity: true), at: at(10)) // 0～10：還沒有歌
trip.change(to: .init(playing: true, widget: true, activity: true), at: at(20))
trip.change(to: .init(playing: true, widget: true, activity: false), at: at(40))
trip.change(to: .init(playing: true, widget: false, activity: false), at: at(50))
trip.change(to: .init(playing: false), at: at(60))
trip.change(to: .init(playing: true, widget: true), at: at(100)) // 暫停的 40 秒不算
trip.change(to: .init(), at: at(400))                           // 隔 300 秒：App 被暫停過，不算
check(trip.playing == 50 && trip.percent(trip.widget) == 60 && trip.percent(trip.activity) == 60 && trip.percent(trip.either) == 80,
      "小工具 60%、即時動態 60%、至少一個 80%")
trip.change(to: .init(playing: true), at: at(390))
check(trip.playing == 50, "時間往回（新歌的起點比上次檢查早）不會重複計算")
print(trip.summary)

// MARK: 小工具上的 ⏸／▶／⏭
func reply(_ status: Int, _ message: String = "", _ reason: String = "") -> PlaybackProblem? {
    .from(status: status, body: Data(#"{"error":{"status":\#(status),"message":"\#(message)","reason":"\#(reason)"}}"#.utf8))
}
check(reply(204) == nil && PlaybackProblem.from(status: 200, body: Data()) == nil, "Spotify 收下了")
check(reply(403, "Player command failed: Premium required", "PREMIUM_REQUIRED") == .needsPremium, "要 Premium")
check(reply(403, "Insufficient client scope") == .needsLogin && reply(401, "Permissions missing") == .needsLogin, "沒有權限 → 重新登入")
check(reply(403, "Player command failed: Restriction violated", "UNKNOWN") == .refused, "已經停了還叫它停")
check(reply(404, "Player command failed: No active device found", "NO_ACTIVE_DEVICE") == .noDevice, "Spotify 沒在執行")
check(reply(429) == .busy && PlaybackProblem.from(status: 502, body: Data("<html>".utf8)) == .other(502), "限流、伺服器錯誤")
let problems: [PlaybackProblem] = [.needsLogin, .needsPremium, .noDevice, .noEffect, .refused, .busy, .offline, .other(500)]
check([PlaybackAction.pause, .play, .next].allSatisfy { a in problems.allSatisfy { ($0.message(for: a) ?? "").count <= 20 } }, "說明都夠短，小工具放得下")

func device(_ id: String?, _ type: String, active: Bool = false, restricted: Bool = false) -> SpotifyDevice {
    .init(id: id, type: type, is_active: active, is_restricted: restricted)
}
check(SpotifyDevice.target(in: [device("pc", "Computer"), device("phone", "Smartphone")]) == "phone"
      && SpotifyDevice.target(in: [device("phone", "Smartphone"), device("tv", "TV", active: true)]) == "tv", "叫不到使用中的裝置：指名叫手機；有一台正在用就用那台")
check(SpotifyDevice.target(in: [device("pc", "Computer"), device(nil, "Smartphone"), device("x", "Smartphone", restricted: true)]) == nil, "沒有手機可以叫，也不會跑去叫電腦播")

/// 在第 100 秒按下去（那時在播 A，唱到第 50 秒），t 秒後 Spotify 回報這個狀態
func judge(_ action: PlaybackAction, _ id: String?, playing: Bool = true, position: Double, after t: Double, presses: Int = 1,
           from old: String? = "A") -> PlaybackCommand.Verdict {
    PlaybackCommand(action: action, trackID: old, position: 50, acceptedAt: at(100), presses: presses)
        .judge(id, isPlaying: playing, position: position, at: at(100 + t))
}
check(judge(.pause, "A", position: 51, after: 1) == .stale && judge(.pause, "A", playing: false, position: 50, after: 1) == .settled, "⏸：還在播 = 舊的")
check(judge(.play, "A", playing: false, position: 50, after: 1) == .stale && judge(.play, nil, playing: false, position: 0, after: 1) == .stale
      && judge(.play, "A", position: 50, after: 1) == .settled, "▶：還停著、或說沒在播 = 舊的")
check(judge(.next, "A", position: 51, after: 1) == .stale && judge(.next, nil, playing: false, position: 0, after: 1) == .stale
      && judge(.next, "B", position: 1, after: 1) == .settled, "⏭：還是同一首 = 舊的")
check(judge(.next, "A", position: 0.5, after: 1) == .settled, "⏭：單曲重複，同一首從頭播也算")
check(judge(.next, "B", position: 1, after: 1, presses: 3) == .partly && judge(.next, "D", position: 1, after: 2, presses: 3) == .settled, "⏭ 連按：剛按完看到的可能是中間那首")
check(judge(.next, "B", position: 1, after: 1, from: nil) == .partly, "⏭：不知道原本是哪首，也要多等一下")

// MARK: 歌詞斷行
var known: [String] = [] // 不用系統的斷詞，macOS 和 Linux 的結果才會一樣
func wrap(_ line: String, _ size: Double = 26) -> LyricsWrap {
    LyricsWrap(line, size: size) { text in known.flatMap { text.ranges(of: $0) } }
}
/// 切成系統不會從中間換行的一塊一塊
func pieces(_ line: String, _ size: Double = 26) -> [String] {
    var out: [String] = [], joined = false
    for c in wrap(line, size).text {
        if c == "\u{2060}" { joined = true; continue }
        if joined || (c.isASCII && c != " " && out.last?.last?.isASCII == true && out.last?.last != " ") { out[out.count - 1].append(c) } else { out.append(String(c)) }
        joined = false
    }
    return out.filter { $0 != " " }
}
let six = "我們慢慢回家", eleven = "車燈照亮了我們回家的路", two = "車燈照亮前方 我們慢慢走"
let longest = "這是一句故意寫得很長很長的歌詞，用來看看放不下的時候會不會破圖或是被切掉"

check(wrap(six).lines == 1 && wrap(eleven).lines == 2, "六個字、十一個字：縮一點就少一行，不會剩一個字")
check(wrap(six, 40).lines == 2 && pieces(six, 40) == ["我們慢", "慢回家"], "字級很大時分兩行：三個字、三個字")
check(wrap(two).lines == 2 && pieces(two) == ["車燈照亮前方", "我們慢慢走"], "有空格的短句：一段一行")
check(wrap("慢慢走　慢慢走　慢慢走").lines == 3 && !wrap("慢慢走　慢慢走").text.contains("　"), "全形空格也一樣")
check(wrap(two).size < 26 && wrap(two).size > 20, "一整段放不進一行時，字先縮小")
check(pieces(eleven).first == "車燈照" && pieces(eleven).last == "家的路", "長句的頭三個字、尾三個字不拆開")
check(wrap(longest).lines == 4 && wrap("這條路再長也會到家 收音機還在輕輕地唱").lines == 3, "特別長的才用到四行")
check(wrap("Unforgettable", 40).size < 27 && wrap("Unforgettable").size > 25, "英文單字太長：字先縮小，不會從中間斷開")
check(wrap("The road is long").text == "The road is long" && wrap("The road is long").size == 26, "一般英文不受影響")
check([six, eleven, two, longest, "嘿", "♪ 回家的路", "我愛你 baby", "사랑해 너를"].allSatisfy { wrap($0).text.replacingOccurrences(of: "\u{2060}", with: "") == $0 }, "只加記號，不改歌詞內容")
check(wrap("").lines == 1 && wrap("").text.isEmpty && LyricsWrap.glue("").isEmpty, "空白歌詞不會出錯")
known = ["車燈", "照亮", "我們", "回家", "昨天", "晚上", "下", "很大", "雨"]
check(pieces(eleven) == ["車燈照亮了", "我們", "回家的路"], "照詞換行，「的、了」跟著前一個字")
check(pieces("昨天晚上下了一場很大的雨") == ["昨天晚上", "下了", "一", "場", "很大的雨"], "詞不會從中間拆開，單獨一個字的詞不影響")

print(failures == 0 ? "全部通過" : "\(failures) 項失敗")
exit(failures == 0 ? 0 : 1)
