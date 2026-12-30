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
    static func cacheLyrics(_ id: String, prefix: String = "句 ") throws {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("lyrics")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let lines = (0..<1000).map { LyricLine(time: Double($0) * 0.5, text: "\(prefix)\($0)") }
        let name = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! + ".json"
        try JSONEncoder().encode(lines).write(to: dir.appendingPathComponent(name))
    }

    static let spotify = FakeSpotify.shared
    static let auth = SpotifyAuth()
    static let app = UIApplication.shared
    static var thermal = ProcessInfo.ThermalState.nominal

    /// 參數選一組情境；各組互不相關，run-simulation.sh 會同時跑
    static func main() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        try cacheLyrics("spotify:track:one")
        try cacheLyrics("spotify:track:two")
        // App Group 的資料夾在 macOS 上可能是共用的，幾組同時跑會互相蓋掉小工具的資料
        let shared = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("group")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        SharedStore.containerURL = shared
        EnergyMonitor.readThermalState = { thermal }
        AppSettings.shared.preferEnergySaving = false
        AppSettings.shared.offsetMs = 0
        AppSettings.shared.autoLiveActivity = false
        PollPolicy.sleepDelay = 3
        PollPolicy.sleepDelayInCar = 6
        let engine = SyncEngine(auth: auth)

        switch CommandLine.arguments.dropFirst().first {
        case "lyrics": try await lyrics(engine)
        case "offline": await offline(engine)
        case "sleep": await sleep(engine)
        case "widget": try await widget(engine)
        case "buttons": try await buttons(engine)
        case "audio": try await audio(engine)
        case "noaudio": try await noAudio(engine)
        case "audiooff": try await audioOff(engine)
        default: print("用法：simulation lyrics|offline|sleep|widget|buttons|audio|noaudio|audiooff"); exit(2)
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

    static func lyrics(_ engine: SyncEngine) async throws {
        print("1. 只用小工具、App 在背景：不需要每句醒來")
        app.applicationState = .background
        spotify.play(from: 0)
        engine.start()
        await wait(3)
        check(engine.lines.count == 1000, "歌詞已載入")
        check(engine.currentIndex == -1, "背景中不更新 App 畫面")
        let table = SharedStore.load()
        check(table?.trackID == "spotify:track:one" && table?.lines.count == 1000, "時間表已經存好給小工具")
        check(WidgetCenter.shared.requests == 0, "才 3 秒：先不要求 iOS 刷新")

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

        print("5. 即時動態被標成過期（App 被暫停太久）：照樣更新，不會另開一個")
        live.becameStale()
        let stale = live.history.count
        await wait(2)
        engine.appBecameActive()
        check(live.history.count >= stale + 3 && Lyrics.activities.count == 1, "2 秒送出 \(live.history.count - stale) 次更新，一共 \(Lyrics.activities.count) 個")

        print("6. App 重開後接手之前的即時動態，之後它不見了：點小工具要能重開")
        AppSettings.shared.autoLiveActivity = false
        engine.endActivity()
        await wait(0.2)
        _ = try Lyrics.request(attributes: LyricsActivityAttributes(), content: .init(state: engine.makeState(), staleDate: nil), pushType: nil)
        engine.appBecameActive()
        app.applicationState = .background
        check(engine.activityRunning && Lyrics.activities.count == 1, "接手了")
        Lyrics.activities.first?.dismissedBySystem()
        await wait(0.3)
        await engine.refreshFromWidget()
        check(engine.activityRunning && Lyrics.activities.count == 1, "點一下就重開")
    }

    // MARK: - 斷網

    static func offline(_ engine: SyncEngine) async {
        guard let live = await startInBackground(engine) else { check(false, "沒有即時動態"); return }
        print("7. 斷網：歌詞照本機計時繼續，重試間隔拉長")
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
        print("8. 暫停：靠本機偵測很快發現；太久沒播放自動休眠")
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

        print("9. 再打開 App：自動恢復，包含即時動態")
        spotify.play("spotify:track:two", from: 10)
        app.applicationState = .active
        engine.appBecameActive()
        await wait(2)
        check(engine.isRunning && Lyrics.activities.count == 1, "同步與即時動態都回來了")
        check(Lyrics.activities.first?.content.state.line.hasPrefix("句") == true,
              "顯示「\(Lyrics.activities.first?.content.state.line ?? "—")」")

        print("10. 暫停一下又繼續播：不會休眠，歌詞接得上")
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

        print("11. 下車：全部關掉")
        engine.stopFromIntent()
        await wait(0.5)
        check(!engine.isRunning && Lyrics.activities.isEmpty && !KeepAlive.shared.isRunning, "都停了")
    }

    // MARK: - 小工具：省著用 iOS 的刷新次數

    /// 小工具現在畫面上的歌（照它上次重算時排的時間表）
    static func shownSong() -> String? {
        SharedStore.loadWidgetStatuses()["CarLyricsInfo"]?.segment(at: Date())?.title
    }

    /// 小工具畫面上的歌詞現在對不對：直接跟假 Spotify 真正的播放狀態比，不看引擎怎麼想
    static func widgetIsRight() -> Bool {
        spotify.advance()
        guard let song = SharedStore.loadWidgetStatuses()["CarLyricsInfo"]?.segment(at: Date()) else { return false }
        return song.trackID == spotify.trackID && abs(song.songStart.timeIntervalSince(spotify.startedAt)) < 1
    }

    static func widget(_ engine: SyncEngine) async throws {
        let ios = WidgetCenter.shared
        ios.onRecompute = { _ = SharedStore.makeTimeline(kind: $0, note: "模擬") }
        ios.capacity = 3
        let songs = (1...12).map { "spotify:track:s\($0)" }
        for id in songs { try cacheLyrics(id, prefix: "\(id.split(separator: ":").last!)-") }
        spotify.duration = 20 // 每首 20 秒，才不用等很久
        app.applicationState = .background

        print("12. 剛上車、還沒播歌：不浪費刷新次數")
        AppSettings.shared.autoLiveActivity = true
        _ = engine.startFromIntent()
        await wait(3)
        check(ios.requests == 0, "還不知道在播什麼，沒有要求刷新")

        print("13. 開始播：停 8 秒後刷一次，把後面 3 首也排進去")
        spotify.queue = Array(songs.dropFirst())
        spotify.play(songs[0], from: 0)
        var samples = 0, right = 0 // 每 0.25 秒看一次對不對，最後拿來檢查 App 自己的統計準不準
        let sampler = Task { @MainActor in
            while !Task.isCancelled {
                samples += 1
                if widgetIsRight() { right += 1 }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        let first = await until(16) { ios.recomputes == 1 }
        check(first.map { $0 > 7 } == true, "\(first.map { String(format: "%.1f", $0) } ?? "—") 秒後刷新")
        let plan = SharedStore.loadWidgetStatuses()["CarLyricsInfo"]?.segments.map(\.title) ?? []
        check(plan == ["s1", "s2", "s3", "s4"], "排好：\(plan.joined(separator: " → "))")

        print("14. 自然播到下一首：小工具自己接下去，不用刷新")
        _ = await until(20) { engine.track?.title == "s2" }
        await wait(0.5)
        check(engine.track?.title == "s2" && widgetIsRight(), "播 \(engine.track?.title ?? "—")，小工具顯示 \(shownSong() ?? "—")，時間也對")
        await wait(9)
        check(ios.requests == 1, "一共只要求過 \(ios.requests) 次")

        print("15. 連續跳 3 首：只在停下來之後刷一次")
        spotify.queue = Array(songs[6...])
        for _ in 0..<3 { spotify.skip(); await wait(1.5) }
        check(ios.requests == 1, "跳歌途中沒有要求")
        _ = await until(16) { ios.recomputes == 2 }
        await wait(0.2)
        check(ios.requests == 2 && widgetIsRight() && engine.track?.title == "s9",
              "停在 \(engine.track?.title ?? "—")，小工具顯示 \(shownSong() ?? "—")，要求 \(ios.requests) 次")

        print("16. 即時動態被收掉：小工具提醒，點一下就重開")
        Lyrics.activities.first?.dismissedBySystem()
        await wait(0.3)
        check(!engine.activityRunning && SharedStore.load()?.activityLost == true, "存好「即時動態不見了」")
        let asked = await until(8) { ios.recomputes == 3 }
        check(asked != nil && SharedStore.loadWidgetStatuses()["CarLyricsInfo"]?.asksToReopen == true, "小工具顯示「點一下重開」")
        let t0 = Date()
        await engine.refreshFromWidget()
        ios.buttonPressed("CarLyricsInfo")
        check(Lyrics.activities.count == 1 && engine.activityRunning, String(format: "重開了（%.1f 秒）", Date().timeIntervalSince(t0)))
        check(SharedStore.loadWidgetStatuses()["CarLyricsInfo"]?.asksToReopen == false && widgetIsRight(), "提醒消失，歌詞也是對的")

        print("17. 額度用完：要求會排隊，不會一直要求")
        let before = ios.requests
        spotify.skip() // s10
        _ = await until(16) { ios.requests > before }
        await wait(6)
        check(ios.requests == before + 1 && !widgetIsRight(), "要求 \(ios.requests - before) 次，iOS 還沒放行")
        await engine.refreshFromWidget()
        ios.buttonPressed("CarLyricsInfo")
        check(widgetIsRight(), "點一下歌詞：不用等額度，馬上顯示 \(shownSong() ?? "—")")
        await wait(6)

        print("18. 下車：寫下這趟的統計")
        sampler.cancel()
        engine.stopFromIntent()
        await wait(0.3)
        check(SharedStore.load()?.message == "LyricLane 已關閉" && SharedStore.load()?.lines.isEmpty == true, "小工具改顯示已關閉")
        let trip = engine.lastTrip
        print("  \(trip?.summary ?? "沒有統計")")
        let truth = 100 * right / max(1, samples)
        check(trip.map { abs($0.percent($0.widget) - truth) <= 8 && $0.percent($0.activity) >= 90 } == true, "小工具實際正確 \(truth)%，跟 App 自己算的差不多")
        check(DiagLog.tail(200).contains("📊 這趟"), "紀錄裡有這趟的統計")
    }

    // MARK: - 小工具上的 ⏸／▶／⏭

    static func buttons(_ engine: SyncEngine) async throws {
        let ios = WidgetCenter.shared
        ios.onRecompute = { _ = SharedStore.makeTimeline(kind: $0, note: "模擬") }
        ios.capacity = 0 // iOS 一次都不放行：小工具只能靠按按鈕更新
        let songs = (1...9).map { "spotify:track:s\($0)" }
        for id in songs { try cacheLyrics(id, prefix: "\(id.split(separator: ":").last!)-") }
        spotify.queue = Array(songs.dropFirst())
        spotify.lag = 1 // 按完按鈕後 1 秒內，網路上問到的還是舊狀態
        app.applicationState = .background

        /// 按下去，執行完 iOS 一定會重算小工具。回傳花了幾秒
        func tap(_ button: PlaybackAction) async -> Double {
            let t0 = Date()
            if button == .next { await engine.nextFromWidget() } else { await engine.playPauseFromWidget(play: button == .play) }
            ios.buttonPressed("CarLyricsInfo")
            return Date().timeIntervalSince(t0)
        }
        var shown: WidgetStatus? { SharedStore.loadWidgetStatuses()["CarLyricsInfo"] }
        /// 小工具上的說明（按鈕沒效果的原因）
        var notice: String? { SharedStore.load().flatMap { WidgetSchedule($0, now: Date()).slots.first?.notice } }
        /// 小工具上的歌詞差幾秒
        var error: Double { shown?.segment(at: Date()).map { abs($0.songStart.timeIntervalSince(spotify.startedAt)) } ?? 99 }
        /// 之後幾秒，App 有沒有被慢半拍的回報騙到（停了又走、走了又停）
        func stays(playing: Bool, for seconds: Double) async -> Bool {
            await until(seconds) { engine.track?.isPlaying != playing } == nil
        }
        /// App 被系統結束了，小工具照原本排好的繼續跑
        func appKilled() {
            engine.stop()
            SharedStore.save(NowPlaying(title: "s1", artist: "歌手", isPlaying: true, lines: (0..<1000).map { .init(time: Double($0) * 0.5, text: "s1-\($0)") },
                                        trackStart: spotify.startedAt, pausedPosition: 0, duration: 600, offset: 0,
                                        carFontSize: 26, carShowNext: true, message: "", lead: 0.5, trackID: songs[0]))
        }

        print("19. App 被系統結束過、又沒網路：按 ⏭ 會說沒網路，原本的歌詞還在")
        spotify.play(songs[0], from: 30)
        appKilled()
        spotify.online = false
        var took = await tap(.next)
        check(notice == "沒有網路，再按一次" && widgetIsRight(), String(format: "%.1f 秒後顯示「\(notice ?? "—")」", took))
        await wait(6)
        check(SharedStore.load()?.lines.count == 1000, "過幾秒歌詞也沒有被蓋掉")

        print("20. App 被系統結束過、小工具還顯示在播，其實已經停了：按一下就接著播")
        spotify.online = true
        spotify.pause()
        await wait(1.2)
        appKilled()
        spotify.commands = []
        took = await tap(.pause)
        check(spotify.commands == [.play] && spotify.isPlaying, String(format: "%.1f 秒：叫 Spotify 播放，不是照舊畫面叫它停", took))
        check(engine.track?.title == "s1" && engine.lines.count == 1000 && error < 0.15, String(format: "小工具接著走，差 %.2f 秒", error))
        AppSettings.shared.autoLiveActivity = true
        await engine.refreshFromWidget()
        let requests = ios.requests

        print("21. ⏸：馬上停，不會被慢半拍的回報騙到又走起來")
        await wait(2)
        took = await tap(.pause)
        check(took < 0.6 && !spotify.isPlaying && shown?.isPlaying == false, String(format: "%.1f 秒後小工具停住", took))
        let live = await until(1) { Lyrics.activities.first?.content.state.isPlaying == false }
        check(live != nil, "即時動態也停住")
        let steady = await stays(playing: false, for: 4)
        check(steady && abs(engine.position() - spotify.position) < 0.1, "之後 4 秒都停在同一句")

        print("22. ▶：手機出聲才接著走，位置準")
        took = await tap(.play)
        check(took < 1 && spotify.isPlaying && shown?.isPlaying == true && error < 0.15, String(format: "%.1f 秒後接著走，差 %.2f 秒", took, error))
        let steadyAgain = await stays(playing: true, for: 4)
        check(steadyAgain, "之後 4 秒都沒有又停下來")

        print("23. 車子震，⏸ 連按兩下：只算一次")
        spotify.commands = []
        let bounce = Task { @MainActor in await wait(0.2); _ = await tap(.pause) }
        _ = await tap(.pause)
        await bounce.value
        await wait(0.5)
        check(spotify.commands == [.pause] && !spotify.isPlaying && shown?.isPlaying == false, "停了，沒有又播起來")

        print("24. ▶ 但手機上的 Spotify 叫不醒：說明原因，歌詞不會自己跑；馬上再按一次有用")
        await wait(1.5)
        spotify.isAsleep = true
        took = await tap(.play)
        check(notice == "先到 Spotify 按播放" && shown?.isPlaying == false && engine.track?.isPlaying == false,
              String(format: "%.1f 秒後顯示「\(notice ?? "—")」", took))
        spotify.isAsleep = false
        KeepAlive.isDeaf = true // 順便測：聽不出有沒有聲音的話，等網路說在播
        took = await tap(.play)
        check(spotify.isPlaying && shown?.isPlaying == true && notice == nil && error < 0.15 && took < 3,
              String(format: "再按一次，%.1f 秒後接著走，差 %.2f 秒", took, error))
        KeepAlive.isDeaf = false

        print("25. ⏭：等到換好歌、歌詞也有了才更新小工具")
        await wait(2)
        took = await tap(.next)
        check(engine.track?.title == "s2" && widgetIsRight() && took < 3, String(format: "%.1f 秒後顯示 \(shownSong() ?? "—")，差 %.2f 秒", took, error))
        check(SharedStore.load()?.lines.first?.text == "s2-0", "歌詞也是新的")
        let back = await until(3) { engine.track?.title != "s2" }
        check(back == nil, "之後沒有跳回上一首")

        print("26. 剛在方向盤上按過暫停，App 和小工具都還以為在播：按一下是要播，不是再停一次")
        await engine.refreshFromWidget() // 剛問過，接下來兩秒不會自己發現
        spotify.pause()
        await wait(1.1)
        spotify.commands = []
        let unaware = engine.track?.isPlaying == true
        took = await tap(.pause)
        check(unaware && spotify.commands == [.play] && spotify.isPlaying && error < 0.15, String(format: "%.1f 秒後接著走", took))
        await wait(1)

        print("27. ⏭ 連按三下：停在最後那首")
        spotify.commands = []
        let taps = (0..<3).map { n in Task { @MainActor in await wait(Double(n) * 0.3); return await tap(.next) } }
        for t in taps { took = await t.value }
        check(spotify.commands.count == 3 && engine.track?.title == "s5" && widgetIsRight(),
              String(format: "小工具顯示 \(shownSong() ?? "—")，最後一下花了 %.1f 秒", took))

        print("28. Spotify 說不行：小工具說明原因，歌詞照常，十秒後說明消失")
        spotify.refusal = .refused
        _ = await tap(.next)
        check(notice == "現在不能跳歌" && widgetIsRight(), "顯示「\(notice ?? "—")」")
        let slots = SharedStore.load().map { WidgetSchedule($0, now: Date()).slots } ?? []
        check(slots.last { $0.date < Date().addingTimeInterval(11) }?.notice == nil && slots.count > 20, "時間表裡 10 秒後就沒有說明了")
        spotify.refusal = nil

        print("29. 登入時沒給控制播放的權限：請使用者重新登入，不亂送")
        auth.hasControlScope = false
        spotify.commands = []
        _ = await tap(.pause)
        check(spotify.commands.isEmpty && notice == "請打開 App 重新登入" && engine.track?.isPlaying == true, "顯示「\(notice ?? "—")」")
        check(ios.requests == requests, "到這裡都只靠按鈕更新小工具，沒有用到 iOS 的額度（要求了 \(ios.requests - requests) 次）")

        print("30. ⏭ Spotify 收下了，但一直沒說換成哪首：不假裝成功，原本的歌詞還在")
        auth.hasControlScope = true
        spotify.stuckAt = Date()
        took = await tap(.next)
        check(took < 6 && notice == "還不知道換成哪首" && shownSong() == "s5", String(format: "%.1f 秒後顯示「\(notice ?? "—")」", took))
        spotify.stuckAt = nil
        auth.hasControlScope = false

        print("31. 直連：不用那個權限，也幾乎不用等")
        SpotifyRemote.isAvailable = true
        auth.hasRemoteScope = true
        engine.appBecameActive()
        app.applicationState = .background
        _ = await until(3) { engine.isDirect }
        took = await tap(.next)
        check(engine.isDirect && took < 0.5 && engine.track?.title == "s7" && widgetIsRight(), String(format: "⏭ %.1f 秒後顯示 \(shownSong() ?? "—")", took))
        took = await tap(.pause)
        check(took < 0.5 && !spotify.isPlaying && shown?.isPlaying == false, String(format: "⏸ %.1f 秒", took))
        engine.stopFromIntent()
    }

    // MARK: - 車上的無聲音訊：換取小工具刷新不計額度

    /// 定位正常、放了小工具、在車上開始播歌
    static func startInCar(_ engine: SyncEngine) async throws {
        let ios = WidgetCenter.shared
        ios.onRecompute = { _ = SharedStore.makeTimeline(kind: $0, note: "模擬") }
        ios.capacity = 3
        let songs = (1...20).map { "spotify:track:s\($0)" }
        for id in songs { try cacheLyrics(id, prefix: "\(id.split(separator: ":").last!)-") }
        spotify.queue = Array(songs.dropFirst())
        app.applicationState = .background
        PollPolicy.sleepDelayInCar = 60
        LocationKeepAlive.isGranted = true
        // 以前就放了小工具，停在「已關閉」
        SharedStore.save(NowPlaying(title: "", artist: "", isPlaying: false, lines: [], trackStart: Date(), pausedPosition: 0, duration: 0, offset: 0,
                                    carFontSize: 26, carShowNext: true, message: "LyricLane 已關閉", lead: 0.5))
        _ = SharedStore.makeTimeline(kind: "CarLyricsInfo", note: "模擬")
        KeepAlive.isCarPlayRoute = true
        spotify.play(songs[0], from: 0)
        _ = engine.startFromIntent()
    }

    /// 跳到不在時間表裡的歌，等小工具跟上。回傳從換歌到小工具對了幾秒
    static func skipAndWait(_ limit: Double = 14) async -> Double? {
        spotify.queue.removeFirst(min(4, max(0, spotify.queue.count - 1)))
        if spotify.queue.count < 2 { spotify.queue = (1...20).map { "spotify:track:s\($0)" }.filter { $0 != spotify.trackID } }
        spotify.skip()
        return await until(limit) { widgetIsRight() }
    }

    static func audio(_ engine: SyncEngine) async throws {
        let audio = KeepAlive.shared
        WidgetCenter.shared.isFree = { audio.isRunning } // Apple 文件說的那樣

        print("32. 在車上播歌：定位已經在跑，也開著無聲音訊")
        try await startInCar(engine)
        let on = await until(8) { audio.isRunning && engine.track != nil }
        check(on != nil && LocationKeepAlive.shared.isConfirmed, "兩個都開著")
        check(!DiagLog.tail(50).contains("不開無聲音訊"), "一開始就開著，沒有關掉又打開")

        print("33. 一直跳歌：額度早該用完了，還是每次都跟上；確認有用之後等的時間縮短")
        _ = await until(12) { widgetIsRight() }
        var waits: [Double] = []
        for _ in 0..<5 { waits.append(await skipAndWait() ?? 99) }
        check(waits.allSatisfy { $0 < 14 }, "跳了 \(waits.count) 次，等了 " + waits.map { String(format: "%.0f", $0) }.joined(separator: "、") + " 秒")
        let proved = await until(7) { engine.carAudioVerdict == .works } // 本機檢查每 5 秒一次
        check(proved != nil, "結論：有用")
        let faster = await skipAndWait() ?? 99
        check(faster < 8, String(format: "之後 %.1f 秒就跟上", faster))

        engine.stopFromIntent()
        check(!audio.isRunning && !LocationKeepAlive.shared.isUpdating, "下車全部關掉")
    }

    static func audioOff(_ engine: SyncEngine) async throws {
        let audio = KeepAlive.shared
        try await startInCar(engine)
        _ = await until(12) { audio.isRunning && widgetIsRight() }

        print("34. 暫停：等小工具停住了才關掉無聲音訊；繼續播又打開")
        CarAudioPolicy.pauseGrace = 9
        spotify.pause()
        let still = await until(16) { SharedStore.loadWidgetStatuses()["CarLyricsInfo"]?.isPlaying == false }
        check(still != nil, "小工具停住了")
        let off = await until(12) { !audio.isRunning }
        check(off != nil && LocationKeepAlive.shared.isUpdating && engine.isRunning, "無聲音訊關了，定位還在")
        spotify.play()
        let back = await until(12) { audio.isRunning }
        check(back != nil, "繼續播就打開")

        print("35. 手機偏燙：馬上關；降溫後先涼一陣子，不會立刻又打開")
        thermal = .serious
        EnergyMonitor.shared.refresh()
        await wait(0.2)
        check(!audio.isRunning, "關了")
        thermal = .nominal
        EnergyMonitor.shared.refresh()
        await wait(7)
        check(!audio.isRunning && engine.isRunning, "還沒打開，歌詞照常")
        engine.stopFromIntent()
    }

    static func noAudio(_ engine: SyncEngine) async throws {
        let ios = WidgetCenter.shared, audio = KeepAlive.shared
        ReloadTrial.stuck = 2

        print("36. iOS 不理無聲音訊，照樣計額度：試幾次就放棄，之後不再多耗電")
        try await startInCar(engine)
        _ = await until(8) { audio.isRunning && engine.track != nil }
        ios.capacity = 0 // 用完了，每次都要排隊
        var tries = 0
        while engine.carAudioVerdict == .testing, tries < 5 {
            tries += 1
            let before = ios.requests
            if tries > 1 { _ = await skipAndWait(0.1) }
            _ = await until(14) { ios.requests > before }
            await wait(6) // 本機檢查每 5 秒一次
            ios.buttonPressed("CarLyricsInfo") // 排了好幾秒，終於輪到
        }
        check(engine.carAudioVerdict == .useless && tries == 3, "試了 \(tries) 次，結論：沒用")
        let off = await until(8) { !audio.isRunning }
        check(off != nil && LocationKeepAlive.shared.isUpdating && engine.isRunning, "無聲音訊關了，定位還在、歌詞照常")

        print("37. 下一趟：記得沒用，不再試；在設定裡按「再試一次」才重來")
        engine.stopFromIntent()
        spotify.play()
        _ = engine.startFromIntent()
        await wait(7)
        check(engine.isRunning && !audio.isRunning, "沒有打開")
        engine.carAudioSettingChanged()
        check(audio.isRunning && engine.carAudioVerdict == .testing, "再試一次")
        AppSettings.shared.carAudio = false
        engine.carAudioSettingChanged()
        check(!audio.isRunning, "在設定裡關掉就關")
        AppSettings.shared.carAudio = true

        print("38. 沒接 CarPlay、或定位沒生效：跟以前一樣")
        engine.stopFromIntent()
        KeepAlive.isCarPlayRoute = false
        engine.start()
        await wait(3)
        check(!audio.isRunning, "沒接 CarPlay：有定位就不開無聲音訊")
        LocationKeepAlive.isGranted = false
        let kept = await until(8) { audio.isRunning }
        check(kept != nil, "定位沒生效：一定用無聲音訊撐著")
        engine.stopFromIntent()
    }
}
