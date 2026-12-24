// 用真正的 SyncEngine、LiveActivityManager、LyricsProvider 接上假的 Spotify 與 iOS，實際跑一段時間，
// 檢查「歌詞準不準」和「該停的有沒有停」。沒有 Mac、不能天天開車測，先在 CI 擋掉明顯的錯。
// 執行方式見 Tests/run-simulation.sh（需要 macOS）。
import ActivityKit
import Foundation
import UIKit
import WidgetKit

@main
@MainActor
struct Simulation {
    typealias Lyrics = Activity<LyricsActivityAttributes>
    static var failures = 0

    static func check(_ ok: Bool, _ what: String) {
        if !ok { failures += 1 }
        print("  \(ok ? "✓" : "✗") \(what)")
    }

    static func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    /// 等到條件成立，回傳等了幾秒（超過上限回傳 nil）
    static func until(_ limit: Double, _ ok: () -> Bool) async -> Double? {
        let start = Date()
        while Date().timeIntervalSince(start) < limit {
            if ok() { return Date().timeIntervalSince(start) }
            await wait(0.05)
        }
        return nil
    }

    /// 先放進快取，測試就不用連 LRCLIB。每 0.5 秒一句：句 0、句 1、句 2…
    static func cacheLyrics(_ id: String) throws {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("lyrics")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let lines = (0..<1000).map { LyricLine(time: Double($0) * 0.5, text: "句 \($0)") }
        let name = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! + ".json"
        try JSONEncoder().encode(lines).write(to: dir.appendingPathComponent(name))
    }

    static let spotify = FakeSpotify.shared
    static let app = UIApplication.shared
    static var thermal = ProcessInfo.ThermalState.nominal

    /// 參數選一組情境；各組互不相關，run-simulation.sh 會同時跑
    static func main() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        try cacheLyrics("spotify:track:one")
        try cacheLyrics("spotify:track:two")
        if let dir = SharedStore.containerURL { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        EnergyMonitor.readThermalState = { thermal }
        AppSettings.shared.preferEnergySaving = false
        AppSettings.shared.offsetMs = 0
        AppSettings.shared.autoLiveActivity = false
        PollPolicy.sleepDelay = 3
        PollPolicy.sleepDelayInCar = 6
        let engine = SyncEngine(auth: SpotifyAuth())

        switch CommandLine.arguments.dropFirst().first {
        case "lyrics": await lyrics(engine)
        case "offline": await offline(engine)
        case "sleep": await sleep(engine)
        default: print("用法：simulation lyrics|offline|sleep"); exit(2)
        }
        if failures > 0 { print("\n--- 診斷紀錄（最後 60 行）---\n\(DiagLog.tail(60))\n") }
        print(failures == 0 ? "全部通過" : "\(failures) 項失敗")
        exit(failures == 0 ? 0 : 1)
    }

    /// 在背景播放、開著即時動態
    static func startInBackground(_ engine: SyncEngine) async -> Lyrics? {
        app.applicationState = .background
        spotify.play(from: 0)
        engine.start()
        engine.startActivity()
        await wait(2)
        return Lyrics.activities.first
    }

    // MARK: - 歌詞準不準、背景有沒有做多餘的事、過熱

    static func lyrics(_ engine: SyncEngine) async {
        print("1. 只用小工具、App 在背景：不需要每句醒來")
        app.applicationState = .background
        spotify.play(from: 0)
        engine.start()
        await wait(3)
        check(engine.lines.count == 1000, "歌詞已載入")
        check(engine.currentIndex == -1, "背景中不更新 App 畫面")
        check(WidgetCenter.shared.reloads > 0, "小工具有收到時間表")

        print("2. 打開 App：畫面立刻補上目前這句")
        app.applicationState = .active
        engine.appBecameActive()
        let expected = Int(spotify.position / 0.5)
        check(abs(engine.currentIndex - expected) <= 1, "畫面第 \(engine.currentIndex) 句，Spotify 唱到第 \(expected) 句")

        print("3. 開即時動態後切到背景：逐句更新、時間準")
        engine.startActivity()
        app.applicationState = .background
        await wait(1)
        let from = Date()
        let frozen = engine.currentIndex
        await wait(8)
        guard let live = Lyrics.activities.first else { print("  ✗ 沒有即時動態"); exit(1) }
        let shown = live.history.filter { $0.at > from }
        check((14...18).contains(shown.count), "8 秒 16 句，送出 \(shown.count) 次更新")
        // 每次更新的時間，應該剛好是那一句開始前 0.2 秒
        let songStart = Date().addingTimeInterval(-spotify.position)
        let errors = shown.compactMap { h -> Double? in
            guard let n = Int(h.state.line.dropFirst(2)) else { return nil }
            return h.at.timeIntervalSince(songStart) - (Double(n) * 0.5 - SyncEngine.activityLead)
        }
        let worst = errors.map(abs).max() ?? 9
        check(errors.count == shown.count && worst < 0.15, String(format: "換句誤差最大 %.0f 毫秒", worst * 1000))
        check(engine.currentIndex == frozen, "背景中 App 畫面沒有跟著重算")

        print("4. 過熱：停止換句；降溫：自動接回")
        thermal = .critical
        EnergyMonitor.shared.refresh()
        await wait(0.3)
        check(live.content.state.line.contains("過熱"), "即時動態顯示「\(live.content.state.line)」")
        let hot = live.history.count
        await wait(3)
        check(live.history.count == hot, "過熱期間沒有再更新")
        thermal = .nominal
        EnergyMonitor.shared.refresh()
        await wait(0.5)
        check(live.content.state.line.hasPrefix("句"), "降溫後恢復：「\(live.content.state.line)」")
    }

    // MARK: - 斷網

    static func offline(_ engine: SyncEngine) async {
        guard let live = await startInBackground(engine) else { check(false, "沒有即時動態"); return }
        print("5. 斷網：歌詞照本機計時繼續，重試間隔拉長")
        spotify.online = false
        let beforeOffline = (live.history.count, spotify.requests)
        await wait(12)
        check(live.history.count - beforeOffline.0 >= 20, "12 秒換了 \(live.history.count - beforeOffline.0) 句")
        check(spotify.requests - beforeOffline.1 <= 4, "只試了 \(spotify.requests - beforeOffline.1) 次")
        spotify.online = true
        _ = await until(25) { engine.status == "同步中" }
        check(engine.status == "同步中", "有網路後恢復：\(engine.status)")
    }

    // MARK: - 暫停、休眠、喚醒

    static func sleep(_ engine: SyncEngine) async {
        _ = await startInBackground(engine)
        print("6. 暫停：靠本機偵測很快發現；太久沒播放自動休眠")
        PollPolicy.sleepDelay = 8
        spotify.pause()
        let paused = await until(12) { engine.track?.isPlaying == false }
        check(paused != nil, "\(paused.map { String(format: "%.1f", $0) } ?? "—") 秒後發現暫停")
        let slept = await until(25) { !engine.isRunning }
        check(slept != nil, "自動休眠")
        check(!KeepAlive.shared.isRunning && !LocationKeepAlive.shared.isUpdating, "定位、音訊都關了")
        check(Lyrics.activities.isEmpty, "即時動態收掉了")
        let asleep = spotify.requests
        await wait(6)
        check(spotify.requests == asleep, "休眠後完全不連網路")

        print("7. 再打開 App：自動恢復，包含即時動態")
        spotify.play("spotify:track:two", from: 10)
        app.applicationState = .active
        engine.appBecameActive()
        await wait(2)
        check(engine.isRunning && Lyrics.activities.count == 1, "同步與即時動態都回來了")
        check(Lyrics.activities.first?.content.state.line.hasPrefix("句") == true,
              "顯示「\(Lyrics.activities.first?.content.state.line ?? "—")」")

        print("8. 暫停一下又繼續播：不會休眠，歌詞接得上")
        app.applicationState = .background
        PollPolicy.sleepDelay = 60
        spotify.pause()
        _ = await until(12) { engine.track?.isPlaying == false }
        await wait(6)
        spotify.play()
        let resumed = await until(12) { engine.track?.isPlaying == true }
        check(resumed != nil, "\(resumed.map { String(format: "%.1f", $0) } ?? "—") 秒後發現繼續播放")
        await wait(1)
        let line = Lyrics.activities.first?.content.state.line ?? ""
        let now = Int((spotify.position + SyncEngine.activityLead) / 0.5)
        check(abs((Int(line.dropFirst(2)) ?? -99) - now) <= 1, "即時動態「\(line)」，實際第 \(now) 句")

        print("9. 下車：全部關掉")
        engine.stopFromIntent()
        await wait(0.5)
        check(!engine.isRunning && Lyrics.activities.isEmpty && !KeepAlive.shared.isRunning, "都停了")
    }
}
