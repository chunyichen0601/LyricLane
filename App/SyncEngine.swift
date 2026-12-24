import ActivityKit
import Foundation
import WidgetKit
import UIKit

/// 核心同步引擎：
/// 1. 優先用 App Remote 直接向手機上的 Spotify App 取得播放位置（本機、事件推送、幾乎零延遲）
/// 2. 連不上時退回 Web API；因為伺服器回報的進度「只會落後、不會超前」，只接受往前的修正
/// 3. 在本機用「錨點 + 經過時間」推算目前位置，用精準計時器在每句的時間點換句
/// 4. 每首歌把整首時間表交給 CarPlay 小工具，讓它自己照表換句
///
/// 省電（手機過熱的對策，規則在 EnergyPolicy.swift）：
/// - 對準之後拉長輪詢間隔；恢復播放、暫停靠本機偵測聲音，不靠一直打網路
/// - App 在背景時不更新畫面，一句只醒一次；沒開即時動態就完全不用醒
/// - 一段時間沒播放就自動休眠；手機偏燙自動省電，過熱先停歌詞
@MainActor
final class SyncEngine: ObservableObject {
    @Published private(set) var track: PlaybackSnapshot?
    @Published private(set) var lines: [LyricLine] = []
    @Published private(set) var currentIndex = -1
    @Published private(set) var status = "尚未開始"
    @Published private(set) var lyricsStatus = ""
    @Published private(set) var isRunning = false
    @Published private(set) var activityRunning = false

    // 診斷資訊
    @Published private(set) var syncSource = "—"
    @Published private(set) var isDirect = false
    @Published private(set) var resyncPhase: ResyncPhase = .idle
    @Published private(set) var widgetReloads = 0

    enum ResyncPhase: Equatable {
        case idle
        case working
        case done(String)
        case failed(String)
    }

    var isResyncing: Bool { resyncPhase == .working }
    @Published private(set) var remoteDetail = ""
    @Published private(set) var lastDriftMs = 0
    @Published private(set) var latencyMs = 0

    private let auth: SpotifyAuth
    private let client: SpotifyClient
    private let remote = SpotifyRemote()
    private let provider = LyricsProvider()
    private let activity = LiveActivityManager()
    private var rawLines: [LyricLine] = []

    // 計時錨點：在 anchorDate 這個時間，歌曲播放到 anchorProgress 秒
    private var anchorProgress = 0.0
    private var anchorDate = Date()
    private var playing = false
    private var behindStreak = 0
    private var previousTrackID: String?
    private var trackChangedAt = Date.distantPast
    private var lastTrackChangeTrusted = false
    private var lineTimerDeadline = Date.distantFuture
    /// 即時動態上顯示的那一句（比畫面上的歌詞提早 activityLead 秒換）
    private var activityIndex = -1
    /// 使用者有開即時動態：被滑掉／超過 8 小時被系統結束後，下次回到前景自動重開
    private var wantsActivity = false
    /// Web API 連續回報「沒有播放」的次數（播放中第一次不算數）
    private var idleStreak = 0
    /// Web API 連續失敗的次數（用來拉長重試間隔）
    private var errorStreak = 0
    /// 從什麼時候開始沒在播放（暫停或沒有歌）；播放中是 nil
    private var idleSince: Date?
    /// 這次同步期間有沒有接過 CarPlay（在車上暫停久一點才休眠）
    private var inCar = false
    /// 在這個時間之前問密一點（剛發現暫停、對時不準）
    private var boostUntil = Date.distantPast
    private var lastBoostAt = Date.distantPast
    /// 上次檢查時有沒有別的 App 在出聲
    private var lastOtherAudio: Bool?
    /// 輪詢間隔中的小睡；要立刻再問一次時把它叫醒
    private var napTask: Task<Void, Never>?
    private var pollRequested = false
    private let energy = EnergyMonitor.shared
    private var prefetchTask: Task<Void, Never>?
    private var lastDiagSummaryAt = Date.distantPast
    /// 上次送給即時動態的歌曲起點（避免整秒來回跳造成多餘的更新）
    private var lastActivityTrackStart: Date?

    /// 即時動態提早送出的秒數。
    /// activity.update 回傳不代表已經顯示，系統還要傳遞、重畫；不提早的話畫面會慢一點。
    /// 以前照 DriveVerse 設 0.5 秒（它有 0.35 秒換句動畫 + 0.15 秒緩衝），
    /// 但我們已經把動畫拿掉（CarPlay 疊字問題），只需要補傳遞與重畫的時間；
    /// 再加上舊的「歌詞時間」預設 +150 ms，CarPlay 上歌詞會快半秒以上。
    /// 實際的「送出→CarPlay 畫出」時間記在每分鐘的診斷摘要裡，可以照它再調。
    static let activityLead = 0.2
    /// CarPlay 小工具額外提早（CarPlay 切換時間點本來就會晚一點，Lyrics Dash 也有同樣的設定）
    static let carWidgetLead = 0.5
    /// 預抓接下來幾首的歌詞（抓過的、確定找不到的都不會重抓）
    static let prefetchCount = 3

    private var pollTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var widgetTask: Task<Void, Never>?
    private var lineTimer: DispatchSourceTimer?

    init(auth: SpotifyAuth) {
        self.auth = auth
        self.client = SpotifyClient(auth: auth)
        remote.onSnapshot = { [weak self] snap in
            self?.ingest(snap, trusted: true)
            self?.publish(\.status, snap.isPlaying ? "同步中" : "已暫停")
        }
        remote.onStatusChange = { [weak self] _ in self?.updateSourceLabel() }
        activity.onEnded = { [weak self] in
            self?.activityRunning = false
            let bg = UIApplication.shared.applicationState != .active
            DiagLog.log("即時動態已結束（被滑掉或系統收掉\(bg ? "，App 在背景" : "")）：在 CarPlay 小工具按 ↻ 或打開 App 會重開")
        }
        energy.onLevelChange = { [weak self] _ in
            guard let self, self.isRunning else { return }
            // 過熱 → 立刻停掉換句；降溫 → 立刻接回目前這句
            self.reschedule()
            self.pollNow()
        }
    }

    /// 只有真的變了才發佈：@Published 就算設成一樣的值，也會讓整個畫面重算一次
    private func publish<T: Equatable>(_ key: ReferenceWritableKeyPath<SyncEngine, T>, _ value: T) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    /// 使用者現在看得到 App 畫面嗎
    private var inForeground: Bool { UIApplication.shared.applicationState != .background }

    func position(at date: Date = Date()) -> Double {
        playing ? anchorProgress + date.timeIntervalSince(anchorDate) : anchorProgress
    }

    // MARK: - 生命週期

    func appBecameActive() {
        guard auth.isLoggedIn else { return }
        remote.resetBackoff() // 回到前景：直連立刻再試一次
        idleSince = nil       // 使用者回來了，閒置時間重新算
        if pollTask == nil {
            start() // 背景同步一律開著（CarPlay 小工具靠它更新）；自動休眠後也從這裡醒來
        } else {
            reschedule() // 在背景時沒有更新畫面，先把目前這句補上
            pollNow()
        }
        // 之前被 CarPlay 自動化從背景叫起來、定位沒生效的話，趁在前景重開
        LocationKeepAlive.shared.ensureRunning()
        updateKeepAlive()
        if activity.isActive {
            activityRunning = true
        } else if AppSettings.shared.autoLiveActivity || wantsActivity {
            // 「自動開啟」，或之前有開但被滑掉／到了 8 小時上限：App 在前景時才能開新的
            startActivity()
        }
    }

    func start() {
        guard pollTask == nil else { return }
        DiagLog.log("開始背景同步")
        idleSince = nil
        idleStreak = 0
        errorStreak = 0
        lastOtherAudio = nil
        pollRequested = false
        LocationKeepAlive.shared.start()
        updateKeepAlive()
        isRunning = true
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                // 回傳 nil = 自動休眠了，不用再問
                guard let delay = await self?.pollOnce(), !Task.isCancelled else { return }
                await self?.waitForNextPoll(delay)
            }
        }
    }

    // MARK: - 輪詢的間隔

    /// 本機檢查（保活還在不在、有沒有開始／停止出聲）的間隔。不用網路，成本很低
    private static let localCheckInterval = 5.0

    /// 等到下次該問 Spotify 的時間。中間每 5 秒做一次本機檢查；
    /// 發現「開始出聲」或「突然沒聲音」就提早去問，所以網路間隔拉長也不會慢很多
    private func waitForNextPoll(_ delay: Double) async {
        let deadline = Date().addingTimeInterval(delay)
        while !Task.isCancelled, !pollRequested {
            let left = deadline.timeIntervalSinceNow
            guard left > 0.02 else { break }
            await nap(min(left, Self.localCheckInterval))
            guard !Task.isCancelled else { return }
            updateKeepAlive()
            if playbackSeemsChanged() {
                boost()
                break
            }
        }
        pollRequested = false
    }

    private func nap(_ seconds: Double) async {
        // 給系統一點彈性，讓它把好幾個 App 的喚醒併在一起做
        let task = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(seconds), tolerance: .seconds(min(0.5, seconds * 0.1)))
        }
        napTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// 不等了，立刻問一次 Spotify
    private func pollNow() {
        pollRequested = true
        napTask?.cancel()
    }

    /// 接下來 8 秒問密一點（Spotify 的伺服器常常慢一兩秒才知道暫停了）
    private func boost() {
        lastBoostAt = Date()
        boostUntil = Date().addingTimeInterval(8)
    }

    /// 手機的出聲狀態剛改變，而且跟我們以為的不一樣（例如以為在播，但聲音剛停）
    private func playbackSeemsChanged() -> Bool {
        let now = KeepAlive.otherAudioPlaying
        defer { lastOtherAudio = now }
        guard let last = lastOtherAudio, last != now else { return false }
        return now != playing
    }

    // MARK: - 保活與休眠

    /// 背景保活二選一，不要兩個一起開（省電、降溫）：
    /// - 定位保活「確定在跑」（收到過位置）→ 關掉無聲音訊。即時動態在背景能更新靠的是定位，音訊只是白白讓 CPU 一直算靜音
    /// - 其他情況（沒權限、關掉開關、從背景啟動但權限只有「使用 App 期間」）→ 用無聲音訊撐著，並由看門狗確認它還在
    ///
    /// 1.0.28 用的是「有呼叫開始定位」就關音訊：從 CarPlay 自動化（背景）啟動時，
    /// iOS 其實沒給定位，音訊又被關掉，App 幾十秒後就被暫停，歌詞卡住。
    private func updateKeepAlive() {
        if LocationKeepAlive.shared.isConfirmed {
            if KeepAlive.shared.isRunning {
                DiagLog.log("定位保活已在跑，關掉無聲音訊（省電）")
                KeepAlive.shared.stop()
            }
        } else if KeepAlive.shared.isRunning {
            KeepAlive.shared.ensureRunning()
        } else {
            KeepAlive.shared.start()
        }
    }

    /// 一直沒在播放：關掉定位、音訊、輪詢，讓手機真的休息。
    ///
    /// 以前只要打開過一次 App，就算沒在聽歌，定位＋無聲音訊＋每 5 秒的網路請求也會一直跑，
    /// 直到手動關掉（紀錄裡有打開 App 但沒播放、背景同步照樣啟動的情況）。
    /// 休眠後要恢復：打開 App、再連一次 CarPlay（自動化），或按小工具的 ↻
    ///
    /// 回傳 false = 準備休眠的瞬間使用者剛好回來了，取消
    private func goToSleep(idleFor: Double) async -> Bool {
        DiagLog.log("💤 已經 \(Int(idleFor / 60)) 分鐘沒在播放，自動休眠（關掉定位、音訊、輪詢）")
        let reopen = wantsActivity || activityRunning
        // 先等即時動態真的關掉再停保活，不然 App 可能先被暫停，畫面上會留著過期的歌詞
        await activity.endAndWait()
        guard !Task.isCancelled else { return true }
        activityRunning = false
        wantsActivity = reopen // 醒來時自動重開
        if inForeground || idleSince == nil {
            DiagLog.log("剛好有人打開 App 或上車，取消休眠")
            if reopen { startActivity() }
            return false
        }
        SharedStore.markClosed(message: "已休眠，打開 LyricLane 繼續")
        WidgetCenter.shared.reloadAllTimelines()
        lastWidgetSignature = nil
        stop()
        status = "太久沒播放，已自動休眠"
        return true
    }

    func stop() {
        DiagLog.log("停止背景同步")
        pollTask?.cancel()
        pollTask = nil
        inCar = false
        lineTimer?.cancel()
        lineTimer = nil
        remote.disconnect()
        KeepAlive.shared.stop()
        LocationKeepAlive.shared.stop()
        isRunning = false
        status = "已停止"
        updateSourceLabel()
    }

    func startActivity() {
        do {
            try activity.start(state: makeState())
            activityRunning = true
            wantsActivity = true
            reschedule() // 只用小工具時沒有換句計時器，從現在開始要有
            if !ActivityAuthorizationInfo().frequentPushesEnabled {
                DiagLog.log("⚠️ 「更頻繁更新」沒開：設定 › LyricLane › 即時動態 › 更頻繁更新")
            }
        } catch {
            activityRunning = false
            status = "無法啟動即時動態：\(error.localizedDescription)"
        }
    }

    func endActivity() {
        wantsActivity = false
        activity.end()
        activityRunning = false
    }

    /// 給 Siri／捷徑／CarPlay 自動化呼叫（可在背景執行）
    func startFromIntent() -> Bool {
        guard auth.isLoggedIn else { return false }
        idleSince = nil // 剛上車：閒置時間重新算
        inCar = true
        if pollTask == nil { start() } else { pollNow() }
        if AppSettings.shared.autoLiveActivity || wantsActivity { startActivity() }
        publishWidget(force: true)
        return true
    }

    func stopFromIntent() {
        endActivity()
        stop()
        SharedStore.markClosed()
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// 重新同步：歌詞卡住、不同步、抓錯歌詞時用。整套流程重來，不只是刷新畫面。
    func resync() {
        guard auth.isLoggedIn, !isResyncing else { return }
        DiagLog.log("手動重新同步")
        resyncPhase = .working
        status = "重新同步中…"
        // 用 wantsActivity：即時動態被系統收掉後 activityRunning 已經是 false，
        // 以前在 CarPlay 按 ↻ 不會重開；↻ 是 LiveActivityIntent，背景也能開新的
        let keepActivity = wantsActivity || activityRunning || activity.isActive

        // 1. 停掉所有進行中的工作
        lyricsTask?.cancel()
        widgetTask?.cancel()
        lineTimer?.cancel()
        lineTimer = nil
        pollTask?.cancel()
        pollTask = nil

        // 2. 斷開直連，並允許立刻重連
        remote.disconnect()
        remote.resetBackoff()

        // 3. 丟掉這首歌的歌詞快取與所有計時狀態
        if let id = track?.trackID { provider.forget(id) }
        track = nil
        rawLines = []
        lines = []
        currentIndex = -1
        activityIndex = -1
        lyricsStatus = ""
        behindStreak = 0
        lastDriftMs = 0
        setAnchor(0, Date(), false)

        // 4. 重建背景執行，立刻重新抓目前播放的歌（第一輪馬上執行，不用等）
        if KeepAlive.shared.isRunning { KeepAlive.shared.restart() }
        isRunning = false
        start()

        // 5. 即時動態：不要關掉再重開！App 在背景時 iOS 常常不讓你開新的，
        //    以前在車上按 ↻ 可能讓歌詞直接消失。現在只強制送一次最新內容。
        if activity.isActive {
            activity.forceRefresh(makeState(), staleDate: staleDateForCurrentLine())
            activityRunning = true
        } else if keepActivity {
            startActivity() // 原本有、但已經不見了：試著重開（前景一定成功，背景看系統）
        }

        // 正常情況：抓到歌詞（或確認沒在播放）就會結束；最多等 8 秒
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard let self, self.isResyncing else { return }
            if self.track == nil {
                self.endResync(.failed("連不上 Spotify"))
            } else {
                self.finishResyncIfNeeded()
            }
        }
    }

    /// 重新同步完成：告訴使用者結果（連線方式＋歌詞狀態）
    private func finishResyncIfNeeded() {
        guard isResyncing else { return }
        let via = isDirect ? "直連" : "網路"
        if track == nil {
            endResync(.done("已連線 · 目前沒有播放"))
        } else if lines.isEmpty {
            endResync(.failed("\(via) · 這首找不到歌詞"))
        } else {
            endResync(.done("\(via) · 歌詞已更新"))
        }
    }

    private func endResync(_ phase: ResyncPhase) {
        resyncPhase = phase
        switch phase {
        case let .done(message), let .failed(message):
            status = message
        case .idle, .working:
            break
        }
        // 結果顯示 3 秒後收起來
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, self.resyncPhase == phase else { return }
            self.resyncPhase = .idle
        }
    }

    func settingsChanged() {
        reschedule()
        publishWidget(force: true)
    }

    // MARK: - 取得播放位置

    /// 回傳下次輪詢前要等幾秒；nil = 已經自動休眠，不用再問
    private func pollOnce() async -> Double? {
        energy.refresh()
        pollRequested = false // 現在就在問了
        if playing { idleSince = nil }
        LocationKeepAlive.shared.ensureRunning()
        updateKeepAlive() // 該用哪一種保活、有沒有在跑
        if !inCar { inCar = KeepAlive.isCarPlayRoute }
        logSummaryIfNeeded()
        guard auth.isLoggedIn else {
            publish(\.status, "請先登入 Spotify")
            return await idleDelay()
        }

        // App Remote 連著時，它會主動推送，不需要輪詢網路
        if remote.isConnected {
            if remote.isHealthy {
                updateSourceLabel()
                return playing ? 10 : await idleDelay()
            }
            // 連著但一直沒收到任何狀態（例如連續跳歌後 Spotify 那邊卡住）：
            // 自動斷開，這一輪先改用網路模式，下一輪再重新直連——不用使用者手動重開 App
            DiagLog.log("直連：太久沒收到狀態，斷開改用網路")
            remote.disconnect()
        }
        await tryConnectRemote()

        do {
            energy.networkRequests += 1
            let result = try await client.currentlyPlaying()
            errorStreak = 0
            guard let snap = result else { return await handleIdle() }
            idleStreak = 0
            if remote.isConnected { return 5 } // 剛好連上了，以 App Remote 為準
            ingest(snap, trusted: false)
            publish(\.status, snap.isPlaying ? "同步中" : "已暫停")
            updateSourceLabel()
            guard snap.isPlaying else { return await idleDelay() }
            idleSince = nil
            return PollPolicy.playing(
                sinceChange: Date().timeIntervalSince(trackChangedAt),
                remaining: Double(snap.durationMs - snap.progressMs) / 1000,
                level: energy.level,
                foreground: inForeground,
                boosted: Date() < boostUntil
            )
        } catch SpotifyError.rateLimited(let seconds) {
            publish(\.status, "Spotify 限流，\(seconds) 秒後重試")
            DiagLog.log(status)
            return Double(max(seconds, 1))
        } catch {
            guard !Task.isCancelled else { return nil }
            errorStreak += 1
            publish(\.status, "連線錯誤：\(error.localizedDescription)")
            if errorStreak <= 3 { DiagLog.log(status) }
            if errorStreak == 3 { DiagLog.log("連續連線失敗，重試間隔拉長到最多 30 秒（歌詞照本機計時繼續走）") }
            reschedule() // 讓即時動態的心跳繼續，不要因為沒網路就顯示「已停止」
            if !playing { return max(PollPolicy.error(streak: errorStreak), await idleDelay() ?? 0) }
            return PollPolicy.error(streak: errorStreak)
        }
    }

    /// 沒在播放時多久再問一次；閒置太久就休眠（回傳 nil）
    private func idleDelay() async -> Double? {
        let since = idleSince ?? Date()
        idleSince = since
        let idleFor = Date().timeIntervalSince(since)
        // App 正開在眼前時不休眠，等螢幕關掉或切走再說
        if idleFor > PollPolicy.sleepAfter(inCar: inCar), !inForeground, !isResyncing,
           await goToSleep(idleFor: idleFor) {
            return nil
        }
        if Date() < boostUntil { return 2 }
        return PollPolicy.idle(idleFor: idleFor, level: energy.level)
    }

    /// 每分鐘一筆：即時動態有沒有真的顯示、LyricLane 自己用了多少資源
    private func logSummaryIfNeeded() {
        guard Date().timeIntervalSince(lastDiagSummaryAt) > 60 else { return }
        lastDiagSummaryAt = Date()
        if activityRunning { DiagLog.log(activity.diagSummary()) }
        energy.activityUpdates = activity.takeSentCount()
        DiagLog.log(energy.summary())
    }

    private func tryConnectRemote() async {
        // 省電模式又在背景時不試：實測背景幾乎都連不上，每次嘗試都要建一條新連線
        guard energy.level == .normal || inForeground,
              AppSettings.shared.useAppRemote, auth.hasRemoteScope,
              let token = try? await auth.validToken() else { return }
        remote.connect(clientID: auth.currentClientID, token: token)
    }

    private func updateSourceLabel() {
        publish(\.isDirect, remote.isConnected)
        if remote.isConnected {
            publish(\.syncSource, "Spotify App 直連（即時）")
            publish(\.remoteDetail, "")
        } else {
            publish(\.syncSource, isRunning ? "Web API（網路，可能落後）" : "—")
            if !AppSettings.shared.useAppRemote {
                publish(\.remoteDetail, "已關閉直連")
            } else if !auth.hasRemoteScope {
                publish(\.remoteDetail, "需要重新登入 Spotify 才能直連")
            } else if case let .failed(msg) = remote.status {
                publish(\.remoteDetail, "直連失敗：\(msg)")
            } else {
                publish(\.remoteDetail, "")
            }
        }
    }

    private func handleIdle() async -> Double? {
        // Web API 偶爾會在播放中回一次「沒有播放」（換訊號、Spotify Connect 交接）。
        // 以前一收到就把歌詞停住，5 秒後再整段往前跳（紀錄裡「沒有播放」→「誤差 +5000 ms」），
        // 看起來就是卡住再跳句。現在播放中要連續兩次才算真的停了，第一次只是 2 秒後再問。
        if playing, idleStreak == 0 {
            idleStreak = 1
            return 2
        }
        idleStreak += 1
        if status != "目前沒有播放" { DiagLog.log("Spotify 目前沒有播放") }
        publish(\.status, "目前沒有播放")
        if playing {
            anchorProgress = position()
            anchorDate = Date()
            playing = false
        }
        reschedule()
        publishWidget()
        finishResyncIfNeeded()
        return await idleDelay()
    }

    /// trusted = true：來自 App Remote（本機，準確）
    /// trusted = false：來自 Web API（伺服器資料可能是舊的，只會讓進度看起來「落後」）
    private func ingest(_ snap: PlaybackSnapshot, trusted: Bool) {
        let progress = Double(snap.progressMs) / 1000
        if inForeground { publish(\.latencyMs, Int((snap.latency * 1000).rounded())) }

        if snap.trackID != track?.trackID {
            // 網路資料常常落後好幾秒：直連剛告訴我們換歌了，Web API 卻還在回報上一首。
            // 以前會把它當成「又換回上一首」，歌詞被清掉重抓，連續跳歌時就一路跟不上。
            if !trusted, lastTrackChangeTrusted, snap.trackID == previousTrackID,
               Date().timeIntervalSince(trackChangedAt) < 10 {
                DiagLog.log("忽略網路回報的舊資料（還是上一首：\(snap.title)）")
                return
            }
            previousTrackID = track?.trackID
            trackChangedAt = Date()
            lastTrackChangeTrusted = trusted
            DiagLog.log("換歌：\(snap.title) - \(snap.artist)（\(trusted ? "直連" : "網路")，位置 \(String(format: "%.1f", progress)) 秒\(snap.isPlaying ? "" : "，暫停中")）")
            track = snap
            setAnchor(progress, snap.sampledAt, snap.isPlaying)
            behindStreak = 0
            lastDriftMs = 0
            rawLines = []
            lines = []
            currentIndex = -1
            activityIndex = -1
            loadLyrics(for: snap)
            reschedule()
            publishWidget(after: 4) // 一首歌只刷一次：等歌詞抓到；抓不到最多等 4 秒
            return
        }

        // 只有歌曲資訊或播放狀態變了才發佈；每次對時都發佈的話，整個畫面會跟著重算
        if track?.isPlaying != snap.isPlaying || track?.durationMs != snap.durationMs || track?.title != snap.title {
            track = snap
        }
        let playingBefore = playing
        let drift = progress - position(at: snap.sampledAt)
        let driftMs = Int((drift * 1000).rounded())
        if inForeground { publish(\.lastDriftMs, driftMs) }
        var reanchored = false

        if snap.isPlaying != playing {
            setAnchor(progress, snap.sampledAt, snap.isPlaying) // 播放／暫停切換
            reanchored = true
            if !trusted, snap.isPlaying { boost() } // 剛恢復播放：第一筆常常是舊的，多問幾次對準
        } else if !playing {
            if abs(drift) > 0.05 { setAnchor(progress, snap.sampledAt, false); reanchored = true }
        } else if trusted {
            // App Remote 的位置是本機即時的，直接採用
            if abs(drift) > 0.04 { setAnchor(progress, snap.sampledAt, true); reanchored = true }
        } else if drift > 0.25 || drift < -2.0 {
            // Web API：比我們快很多 → 我們之前用到的是舊資料，往前修正
            //          慢超過 2 秒 → 使用者往回拖了進度條
            setAnchor(progress, snap.sampledAt, true)
            behindStreak = 0
            reanchored = true
            if abs(drift) > 1 { boost() } // 拖了進度條：多問幾次對準
        } else if drift > 0.1 {
            // 小幅超前：可能只是網路抖動。以前整段採用，又只接受往前的修正，
            // 等於一直挑「最快」的那筆，歌詞會越跑越快。現在只往前修一半。
            setAnchor(position(at: snap.sampledAt) + drift / 2, snap.sampledAt, true)
            behindStreak = 0
            reanchored = true
        } else if drift < -0.6 {
            // 連續 3 次明顯落後才相信（可能是網路卡頓造成真的停頓）
            behindStreak += 1
            // 平常隔很久才問一次，湊滿 3 次要等太久：先問密一點，一分鐘最多一次
            if Date().timeIntervalSince(lastBoostAt) > 60 { boost() }
            if behindStreak >= 3 {
                setAnchor(progress, snap.sampledAt, true)
                behindStreak = 0
                reanchored = true
            }
        } else {
            behindStreak = 0 // 小幅落後：視為伺服器的舊資料，忽略
        }

        if reanchored, abs(drift) > 0.3 || snap.isPlaying != playingBefore {
            DiagLog.log("重新對時：誤差 \(driftMs) ms（\(trusted ? "直連" : "網路")\(snap.isPlaying ? "" : "，暫停")）")
        }
        reschedule()
        if reanchored { publishWidget() }
    }

    private func setAnchor(_ progress: Double, _ date: Date, _ isPlaying: Bool) {
        anchorProgress = progress
        anchorDate = date
        playing = isPlaying
    }

    // MARK: - 歌詞

    private func loadLyrics(for snap: PlaybackSnapshot) {
        lyricsTask?.cancel()
        prefetchTask?.cancel()
        // Podcast 不會有同步歌詞，不要浪費十幾次請求去找
        if snap.trackID.hasPrefix("spotify:episode") {
            lyricsStatus = "Podcast 沒有歌詞"
            finishResyncIfNeeded()
            return
        }
        lyricsStatus = "載入歌詞中…"
        lyricsTask = Task { [weak self] in
            // 防抖：停在同一首 0.35 秒才開始抓歌詞；連續跳歌時中間的歌都不會送出請求
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self, !Task.isCancelled else { return }
            let t0 = Date()
            var found = await self.provider.lyrics(for: snap)
            // 沒訊號：隔 20、40、60 秒再試，不要一直重試（訊號差時無線電最耗電）
            for retry in 1...3 where found.networkFailed {
                guard !Task.isCancelled, self.track?.trackID == snap.trackID else { return }
                self.lyricsStatus = "訊號不好，稍後再找歌詞"
                self.reschedule()
                self.finishResyncIfNeeded()
                try? await Task.sleep(for: .seconds(20 * retry), tolerance: .seconds(3))
                guard !Task.isCancelled, self.track?.trackID == snap.trackID else { return }
                found = await self.provider.lyrics(for: snap)
            }
            guard !Task.isCancelled, self.track?.trackID == snap.trackID else { return }
            let result = found.lines
            DiagLog.log(result.isEmpty ? "找不到歌詞：\(snap.title)\(found.networkFailed ? "（網路失敗）" : "")"
                        : "歌詞載入：\(result.count) 句（\(Int(Date().timeIntervalSince(t0) * 1000)) ms）")
            self.rawLines = result
            self.lyricsStatus = result.isEmpty ? "找不到同步歌詞" : ""
            self.rebuildLines()
            self.reschedule()
            self.publishWidget(after: 0.2) // 歌詞到了就刷（會取消上面那個 4 秒的）
            self.finishResyncIfNeeded()
            self.prefetchUpcoming(after: snap.trackID)
        }
    }

    private func rebuildLines() {
        // 歌詞一律顯示繁體：不管 LRCLIB 收的是簡體還是繁體（搜尋時繁簡互查找到的也一樣）
        lines = rawLines.map { LyricLine(time: $0.time, text: LyricsMatcher.toTraditional($0.text)) }
    }

    /// 預抓 Spotify 播放佇列裡接下來幾首的歌詞（存進快取）。
    /// 換歌時歌詞馬上就有，開到沒訊號的地方也不會斷。
    /// 等 5 秒再開始：連續跳歌時不要每首都去問。
    private func prefetchUpcoming(after trackID: String) {
        prefetchTask?.cancel()
        prefetchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, !Task.isCancelled, self.track?.trackID == trackID else { return }
            // 手機燙的時候不預抓，換歌時再抓就好
            guard self.energy.level == .normal else { return }
            self.energy.networkRequests += 1
            guard let upcoming = try? await self.client.queue(limit: Self.prefetchCount + 1) else { return }
            var cached = 0, fetched = 0, missing = 0
            for song in upcoming where song.trackID != trackID {
                if Task.isCancelled { return }
                let had = self.provider.hasCached(song.trackID)
                let result = await self.provider.lyrics(for: song)
                if result.networkFailed { return } // 沒訊號，不要硬抓
                if had { cached += 1 } else if result.lines.isEmpty { missing += 1 } else { fetched += 1 }
            }
            if !Task.isCancelled, cached + fetched + missing > 0 {
                DiagLog.log("預抓歌詞：接下來 \(cached + fetched + missing) 首，已有 \(cached)、新抓 \(fetched)、找不到 \(missing)")
            }
        }
    }

    // MARK: - 精準計時

    private func index(for pos: Double) -> Int {
        var lo = 0, hi = lines.count - 1, ans = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].time <= pos { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }

    private func reschedule() {
        lineTimer?.cancel()
        lineTimer = nil

        // 過熱：停掉換句，即時動態改顯示說明；降溫後 onLevelChange 會再叫一次
        if energy.level == .paused {
            activity.update(makeState())
            return
        }

        let pos = position() + AppSettings.shared.offsetMs / 1000
        let foreground = inForeground
        let idx = index(for: pos)
        // 畫面上的歌詞只在看得到時更新；在背景更新只是讓 SwiftUI 白算（回到前景時 appBecameActive 會補上）
        if foreground, idx != currentIndex { currentIndex = idx }

        let activityPos = pos + Self.activityLead
        let newActivityIndex = index(for: activityPos)
        if newActivityIndex != activityIndex {
            activityIndex = newActivityIndex
            // 拿來跟畫面對照：這裡有記但動態島沒動 = iOS 沒顯示更新；這裡也停了 = App 被暫停
            if activityIndex >= 0 { DiagLog.quiet("第 \(activityIndex + 1)/\(lines.count) 句") }
        }
        activity.update(makeState(), staleDate: staleDateForCurrentLine())

        // 下一次要叫醒的時間：看得到畫面就等畫面的下一句，有即時動態就等它的下一句（稍微提早），取比較早的。
        // 兩個都沒有（只用 CarPlay 小工具）就完全不用醒：小工具照時間表自己換句
        guard playing else { return }
        var waits: [Double] = []
        if foreground, idx + 1 < lines.count { waits.append(lines[idx + 1].time - pos) }
        if activityRunning, activityIndex + 1 < lines.count { waits.append(lines[activityIndex + 1].time - activityPos) }
        guard let soonest = waits.min() else { return }
        let wait = max(0.005, soonest)
        // 背景給 30 ms 彈性（看不出來），系統可以跟別的喚醒併在一起
        let timer = DispatchSource.makeTimerSource(flags: foreground ? .strict : [], queue: .main)
        timer.schedule(deadline: .now() + wait, leeway: .milliseconds(foreground ? 2 : 30))
        lineTimerDeadline = Date().addingTimeInterval(wait)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let late = Date().timeIntervalSince(self.lineTimerDeadline)
                if late > 1.5 {
                    DiagLog.log(String(format: "⚠️ 換句計時器晚了 %.1f 秒（App 被系統暫停過）", late))
                }
                self.reschedule()
            }
        }
        timer.resume()
        lineTimer = timer
    }

    // MARK: - 即時動態 / 小工具

    /// 即時動態的「過期時間」：下一句該出現的時間再加 10 秒。
    /// App 如果真的被系統結束，動態島很快就會改顯示「已停止」，不會一直停在舊歌詞上。
    /// 暫停或沒有歌詞時回傳 nil（用預設的 2 分鐘，靠心跳延長）。
    private func staleDateForCurrentLine() -> Date? {
        guard playing, !lines.isEmpty else { return nil }
        let pos = position() + AppSettings.shared.offsetMs / 1000 + Self.activityLead
        let idx = index(for: pos)
        guard idx + 1 < lines.count else { return nil }
        return Date().addingTimeInterval(max(0, lines[idx + 1].time - pos) + 10)
    }

    /// 把整首歌的時間表交給 CarPlay 小工具。
    ///
    /// iOS 會限制 App 要求小工具刷新的次數，用完了系統就不理會，小工具就會卡在舊歌。
    /// 所以這裡盡量省：
    /// - 每首歌只刷一次（等歌詞抓到才刷）
    /// - 連續跳歌時只刷最後停下的那首（防抖）
    /// - 播放位置只差一點點（< 0.5 秒）的對時，不刷
    private func publishWidget(after delay: Double = 0.4, force: Bool = false) {
        var delay = delay
        // 同一首歌的對時修正：至少隔 widgetMinInterval 秒才刷一次。
        // 直連斷斷續續時會一直來回對時，以前每次都 reloadAllTimelines，
        // 系統覺得刷太兇就開始忽略，小工具就停在某一句。換歌、手動調整（force）不受限。
        if !force, track?.trackID == lastWidgetSignature?.trackID, let last = lastWidgetReloadAt {
            let interval = energy.level == .normal ? Self.widgetMinInterval : 60
            delay = max(delay, interval - Date().timeIntervalSince(last))
        }
        widgetTask?.cancel()
        widgetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.writeWidgetNow(force: force)
        }
    }

    /// 上次真的送給小工具的內容摘要，用來判斷這次有沒有必要刷新
    private struct WidgetSignature: Equatable {
        var trackID: String?
        var isPlaying: Bool
        var lineCount: Int
        var message: String
    }
    private var lastWidgetSignature: WidgetSignature?
    private var lastWidgetTrackStart: Date?
    private var lastWidgetReloadAt: Date?
    private static let widgetMinInterval: TimeInterval = 10

    private func writeWidgetNow(force: Bool) {
        let duration = Double(track?.durationMs ?? 0) / 1000
        let message: String
        if track == nil {
            message = "打開 Spotify 播放音樂"
        } else if lines.isEmpty {
            message = lyricsStatus.isEmpty ? (track?.title ?? "") : lyricsStatus
        } else {
            message = ""
        }
        let trackStart = anchorDate.addingTimeInterval(-anchorProgress)
        let signature = WidgetSignature(trackID: track?.trackID, isPlaying: playing,
                                        lineCount: lines.count, message: message)
        // 每次刷新，系統都要把整首歌的每一句重新算圖一遍；手機燙的時候只有差很多才刷
        let tolerance = energy.level == .normal ? 0.5 : 2
        if !force, signature == lastWidgetSignature,
           let last = lastWidgetTrackStart, abs(last.timeIntervalSince(trackStart)) < tolerance {
            return // 內容沒有實質變化，不浪費刷新次數
        }
        lastWidgetSignature = signature
        lastWidgetTrackStart = trackStart
        lastWidgetReloadAt = Date()
        widgetReloads += 1
        energy.widgetReloads += 1
        DiagLog.log("通知小工具刷新：\(track?.title ?? "沒有播放")（\(lines.count) 句，第 \(widgetReloads) 次）")

        SharedStore.save(.init(
            title: track?.title ?? "",
            artist: track?.artist ?? "",
            isPlaying: playing,
            lines: lines.map { .init(time: $0.time, text: $0.text) },
            trackStart: trackStart,
            pausedPosition: position(),
            duration: duration,
            offset: AppSettings.shared.offsetMs / 1000,
            carFontSize: AppSettings.shared.carFontSize,
            carShowNext: AppSettings.shared.carShowNext,
            message: message,
            lead: Self.carWidgetLead,
            carPrevFontSize: AppSettings.shared.carPrevFontSize,
            carNextFontSize: AppSettings.shared.carNextFontSize,
            carShowPrev: AppSettings.shared.carShowPrev
        ))
        WidgetCenter.shared.reloadAllTimelines()
    }

    func makeState() -> LyricsActivityAttributes.ContentState {
        let title = track?.title ?? "未在播放"
        let artist = track?.artist ?? ""
        let s = AppSettings.shared
        var line: String
        var prev = ""
        var next = ""

        // 空白行是間奏，上一句／下一句用 ♪ 表示
        func text(_ i: Int) -> String {
            guard i >= 0, i < lines.count else { return "" }
            return lines[i].text.isEmpty ? "♪" : lines[i].text
        }

        if lines.isEmpty {
            line = track == nil ? "打開 Spotify 播放音樂" : (lyricsStatus.isEmpty ? title : lyricsStatus)
        } else if activityIndex < 0 || activityIndex >= lines.count {
            line = "♪ " + title
            next = text(0)
        } else {
            line = lines[activityIndex].text
            prev = text(activityIndex - 1)
            next = text(activityIndex + 1)
        }
        if line.isEmpty { line = "♪" }
        if energy.level == .paused {
            prev = ""
            line = "手機過熱，歌詞先暫停"
            next = "降溫後自動恢復"
        }

        let duration = Double(track?.durationMs ?? 0) / 1000
        // 取整秒，避免微小校正造成不必要的即時動態更新。
        // 只取整還不夠：剛好落在 x.5 秒附近時，直連每 5 秒的對時會讓它在兩個整秒間跳來跳去，
        // 每跳一次就多一次即時動態更新（鎖定畫面、動態島、CarPlay 全部重畫）。差不到 1.5 秒就沿用上次的。
        var start = Date(timeIntervalSince1970: (anchorDate.timeIntervalSince1970 - anchorProgress).rounded())
        if let last = lastActivityTrackStart, abs(last.timeIntervalSince(start)) < 1.5 { start = last }
        lastActivityTrackStart = start
        let paused = (!playing && duration > 0) ? min(1, max(0, position() / duration)) : 0

        return .init(
            line: line,
            nextLine: next,
            title: title,
            artist: artist,
            isPlaying: playing,
            trackStart: start,
            trackEnd: start.addingTimeInterval(max(duration, 1)),
            pausedProgress: paused,
            carFontSize: s.carFontSize,
            carShowNext: s.carShowNext,
            prevLine: prev,
            carPrevFontSize: s.carPrevFontSize,
            carNextFontSize: s.carNextFontSize,
            carShowPrev: s.carShowPrev,
            showProgress: energy.level == .normal
        )
    }
}
