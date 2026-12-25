import Foundation
import SpotifyiOS

/// Spotify App Remote：直接跟「手機上的 Spotify App」溝通，不經過網路。
/// 播放、暫停、拖進度、換歌都會即時推送事件，播放位置幾乎沒有延遲。
/// 連不上時（例如 Spotify 沒在執行），SyncEngine 會自動退回 Web API。
@MainActor
final class SpotifyRemote: NSObject {
    enum Status: Equatable {
        case idle
        case connecting
        case connected
        case failed(String)
    }

    private(set) var status: Status = .idle
    var onSnapshot: (@MainActor (PlaybackSnapshot) -> Void)?
    var onStatusChange: (@MainActor (Status) -> Void)?

    private var appRemote: SPTAppRemote?
    private var refreshTimer: Timer?
    private var lastAttempt = Date.distantPast
    /// 連續連線失敗次數：失敗越多，隔越久再試（實測背景中可能整趟都連不上，每 13 秒重試只是白白耗電）
    private var failStreak = 0
    private var retryInterval: TimeInterval {
        failStreak < 3 ? 10 : min(300, 30 * pow(2, Double(failStreak - 3)))
    }

    var isConnected: Bool { appRemote?.isConnected == true }

    /// 最後一次收到 Spotify 狀態的時間（用來判斷直連是否「連著但卡住」）
    private(set) var lastEventAt = Date.distantPast
    /// 最後一次收到 Spotify「主動推送」事件的時間
    private var lastPushAt = Date.distantPast

    /// 連著，而且最近 25 秒內有收到狀態（每 10 秒會主動問一次）
    var isHealthy: Bool {
        isConnected && Date().timeIntervalSince(lastEventAt) < 25
    }

    func connect(clientID: String, token: String) {
        guard !isConnected else { return }
        // 卡在「連線中」超過 15 秒：視為失敗，丟掉重來（避免永遠等下去）
        if status == .connecting {
            guard Date().timeIntervalSince(lastAttempt) > 15 else { return }
            appRemote?.playerAPI?.delegate = nil
            appRemote?.delegate = nil
            appRemote?.disconnect()
            setStatus(.failed("連線逾時"))
            DiagLog.log("直連：連線逾時（15 秒）")
        }
        // 失敗後隔一段時間再試：前 3 次 10 秒，之後 30、60、120… 最多 5 分鐘
        guard Date().timeIntervalSince(lastAttempt) > retryInterval else { return }
        lastAttempt = Date()

        let config = SPTConfiguration(clientID: clientID, redirectURL: URL(string: SpotifyAuth.redirectURI)!)
        let remote = SPTAppRemote(configuration: config, logLevel: .error)
        remote.connectionParameters.accessToken = token
        remote.delegate = self
        appRemote = remote
        setStatus(.connecting)
        if failStreak < 3 { DiagLog.log("直連：嘗試連線 Spotify") }
        remote.connect()
    }

    /// 重新同步時呼叫：取消「失敗後 10 秒內不重試」的限制
    func resetBackoff() {
        lastAttempt = .distantPast
        failStreak = 0
    }

    func disconnect() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        // 先拔掉 delegate：舊連線之後才回來的「已中斷」通知不能影響新連線
        appRemote?.playerAPI?.delegate = nil
        appRemote?.delegate = nil
        appRemote?.disconnect()
        appRemote = nil
        setStatus(.idle)
    }

    private func setStatus(_ s: Status) {
        status = s
        onStatusChange?(s)
    }

    /// 直接叫手機上的 Spotify 做，馬上生效，新的狀態會自己推送過來。回傳 false = 沒送成，改走網路
    func send(_ action: PlaybackAction) async -> Bool {
        guard isHealthy, let player = appRemote?.playerAPI else { return false }
        return await withCheckedContinuation { continuation in
            var waiting = true
            let finish: @MainActor (Bool) -> Void = { ok in
                guard waiting else { return }
                waiting = false
                continuation.resume(returning: ok)
            }
            let callback: SPTAppRemoteCallback = { _, error in
                let ok = error == nil
                Task { @MainActor in finish(ok) }
            }
            switch action {
            case .pause: player.pause(callback)
            case .play: player.resume(callback)
            case .next: player.skip(toNext: callback)
            }
            // 一直沒回應就當作送到了：再走一次網路的話，下一首可能會跳兩首
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                finish(true)
            }
        }
    }

    /// 主動問一次目前狀態（本機 IPC，來回只要幾毫秒）
    private func requestState() {
        let t0 = Date()
        appRemote?.playerAPI?.getPlayerState { [weak self] result, _ in
            let t1 = Date()
            guard let state = result as? SPTAppRemotePlayerState else { return }
            let mid = t0.addingTimeInterval(t1.timeIntervalSince(t0) / 2)
            Task { @MainActor in
                // 送出詢問後又收到了新的事件（例如剛好跳歌）→ 這個回應已經過期，丟掉
                guard let self, self.lastPushAt < t0 else { return }
                self.emit(state, at: mid, latency: t1.timeIntervalSince(t0))
            }
        }
    }

    private func emit(_ s: SPTAppRemotePlayerState, at date: Date, latency: Double) {
        lastEventAt = Date()
        let track = s.track
        let snap = PlaybackSnapshot(
            trackID: track.uri,
            title: track.name,
            artist: track.artist.name,
            primaryArtist: track.artist.name,
            album: track.album.name,
            durationMs: Int(track.duration),
            progressMs: s.playbackPosition,
            isPlaying: !s.isPaused,
            sampledAt: date,
            latency: latency
        )
        onSnapshot?(snap)
    }

    fileprivate func didConnect(_ remote: SPTAppRemote) {
        guard remote === appRemote else { return } // 過期的連線
        DiagLog.log("直連：已連上")
        failStreak = 0
        lastEventAt = Date() // 給第一次狀態回來的緩衝時間
        setStatus(.connected)
        remote.playerAPI?.delegate = self
        remote.playerAPI?.subscribe(toPlayerState: { _, _ in })
        requestState()
        // 換歌、暫停、拖進度都會推送，另外每 10 秒對時一次就夠（每問一次也會叫醒 Spotify）
        refreshTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.requestState() }
        }
        timer.tolerance = 1
        refreshTimer = timer
    }

    fileprivate func didDrop(_ remote: SPTAppRemote, _ message: String) {
        // 以前沒有檢查是哪一條連線：舊連線晚到的「已中斷」會把新連線的
        // 5 秒對時計時器關掉，直連就會每 15 秒左右斷一次、反覆重連，歌詞一直被重新對時。
        guard remote === appRemote else {
            DiagLog.log("直連：忽略舊連線的通知（\(message)）")
            return
        }
        if status == .connecting {
            failStreak += 1
            if failStreak <= 3 {
                DiagLog.log("直連：中斷（\(message)）")
            }
            if failStreak == 3 {
                DiagLog.log("直連：連續失敗 3 次，改用網路同步，之後重試間隔逐步拉長到最多 5 分鐘（回到 App 或按 ↻ 會立刻再試）")
            }
        } else {
            DiagLog.log("直連：中斷（\(message)）")
        }
        refreshTimer?.invalidate()
        refreshTimer = nil
        setStatus(.failed(message))
    }
}

extension SpotifyRemote: SPTAppRemoteDelegate, SPTAppRemotePlayerStateDelegate {
    nonisolated func appRemoteDidEstablishConnection(_ appRemote: SPTAppRemote) {
        Task { @MainActor in self.didConnect(appRemote) }
    }

    /// SDK 的訊息只有「Connection attempt failed.」看不出原因，真正的原因藏在 underlying error
    nonisolated private static func detail(_ error: Error?) -> String? {
        guard let error else { return nil }
        var parts = [error.localizedDescription]
        var next = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
        while let e = next, parts.count < 4 {
            parts.append("\(e.domain) \(e.code)：\(e.localizedDescription)")
            next = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return parts.joined(separator: " ← ")
    }

    nonisolated func appRemote(_ appRemote: SPTAppRemote, didFailConnectionAttemptWithError error: Error?) {
        let msg = Self.detail(error) ?? "連線失敗"
        Task { @MainActor in self.didDrop(appRemote, msg) }
    }

    nonisolated func appRemote(_ appRemote: SPTAppRemote, didDisconnectWithError error: Error?) {
        let msg = Self.detail(error) ?? "已中斷"
        Task { @MainActor in self.didDrop(appRemote, msg) }
    }

    nonisolated func playerStateDidChange(_ playerState: SPTAppRemotePlayerState) {
        let now = Date() // 事件到達的瞬間就記時間，避免排隊造成誤差
        Task { @MainActor in
            self.lastPushAt = now
            self.emit(playerState, at: now, latency: 0)
        }
    }
}
