import AVFoundation

/// 播放無聲音訊（與 Spotify 混音，不會打斷它），讓 App 能在背景持續執行，
/// 才能在每一句歌詞的時間點即時更新即時動態。
///
/// 用 AVAudioPlayer 循環播一小段靜音，不用 AVAudioEngine：
/// 引擎的算圖執行緒跑在我們自己的程式裡，每一小格音訊（幾十毫秒）就要被叫醒一次去算「0」，
/// 整趟車程 CPU 都不能休息。AVAudioPlayer 一次交一大段給系統，App 幾乎不用醒來。
@MainActor
final class KeepAlive {
    static let shared = KeepAlive()

    private var player: AVAudioPlayer?
    private var observers: [NSObjectProtocol] = []
    private(set) var isRunning = false
    /// 上次重新啟動的時間：避免「音訊裝置變更 → 重啟 → 又觸發變更」的循環一直燒 CPU
    private var lastRestart = Date.distantPast
    private static let minRestartInterval: TimeInterval = 10

    private init() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                if type == .began {
                    DiagLog.log("背景音訊被打斷（Siri／導航語音／電話？）")
                } else {
                    self.restart(reason: "打斷結束")
                }
            }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                self.restart(reason: "系統音訊服務重設")
            }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.logRoute()
                // 切換 CarPlay、藍牙時播放可能會停；還在播就不用動它
                self.ensureRunning()
            }
        })
        logRoute()
    }

    // MARK: - 不用網路就能知道的事

    /// 手機上有沒有別的 App 正在出聲（通常就是 Spotify）。
    /// 只問系統一句話，不用網路，拿來判斷「可能暫停了／又開始播了」，才去問 Spotify
    static var otherAudioPlaying: Bool { AVAudioSession.sharedInstance().isOtherAudioPlaying }

    /// 聲音現在是不是從 CarPlay 出去
    static var isCarPlayRoute: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
    }

    private var lastRoute = ""

    /// 診斷：聲音從哪裡出去、系統回報的輸出延遲。
    /// 無線 CarPlay／藍牙的聲音會比 Spotify 回報的播放位置晚出來，歌詞就會顯得偏快；
    /// 這個值可以拿來判斷要不要往 🐢 調。（音訊沒在跑時系統回報的值可能不準，僅供參考）
    private func logRoute() {
        let s = AVAudioSession.sharedInstance()
        let outs = s.currentRoute.outputs.map { "\($0.portName)（\($0.portType.rawValue)）" }.joined(separator: "、")
        let desc = "音訊輸出：\(outs.isEmpty ? "無" : outs)，系統回報輸出延遲 \(Int((s.outputLatency * 1000).rounded())) ms"
        guard desc != lastRoute else { return }
        lastRoute = desc
        DiagLog.log(desc)
    }

    // MARK: - 開關

    func start() {
        guard !isRunning else { return }
        isRunning = true
        DiagLog.log("背景音訊：啟動")
        startPlayer()
    }

    func stop() {
        guard isRunning else { return }
        DiagLog.log("背景音訊：停止")
        isRunning = false
        teardown()
        try? AVAudioSession.sharedInstance().setActive(false)
    }

    /// 看門狗：背景音訊停了就重新啟動。
    /// 被 Siri、導航語音、電話打斷後，iOS 不保證一定會送「打斷結束」通知；
    /// 沒收到的話無聲音訊就一直停著，App 幾十秒後被暫停，動態島的歌詞就卡在那一句。
    func ensureRunning() {
        guard isRunning, player?.isPlaying != true else { return }
        restart(reason: "看門狗發現背景音訊停了")
    }

    /// 重新建立背景音訊（重新同步時也會用到）
    func restart(reason: String = "重新同步") {
        // 10 秒內最多重啟一次（CarPlay、藍牙切換時系統會連發好幾個通知）
        guard Date().timeIntervalSince(lastRestart) > Self.minRestartInterval else { return }
        lastRestart = Date()
        DiagLog.log("背景音訊：重新啟動（\(reason)）")
        isRunning = true
        teardown()
        startPlayer()
    }

    private func teardown() {
        player?.stop()
        player = nil
    }

    private func startPlayer() {
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            // 反正是靜音，延遲無所謂：請系統一次處理大塊一點，少醒幾次（只是建議值，系統不一定採用）
            try? s.setPreferredIOBufferDuration(0.1)
            try s.setActive(true)

            let p = try AVAudioPlayer(data: SilentAudio.wav, fileTypeHint: AVFileType.wav.rawValue)
            p.numberOfLoops = -1
            player = p
            if !p.play() { retryLater("系統不讓它播放") }
        } catch {
            retryLater(error.localizedDescription)
        }
    }

    private func retryLater(_ reason: String) {
        player = nil
        DiagLog.log("背景音訊啟動失敗：\(reason)，5 秒後重試")
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, self.isRunning, self.player == nil else { return }
            self.startPlayer()
        }
    }
}
