// 假的 Spotify、保活、登入：介面跟 App 裡的一樣，讓真正的 SyncEngine 直接接上來跑
import Foundation

/// 「手機上的 Spotify」：測試用它來播歌、暫停
@MainActor
final class FakeSpotify {
    static let shared = FakeSpotify()

    struct State {
        var trackID = "spotify:track:one"
        var isPlaying = false
        var anchorDate = Date()
        var anchorPosition = 0.0
        var position: Double { isPlaying ? anchorPosition + Date().timeIntervalSince(anchorDate) : anchorPosition }
    }

    private var state = State() { didSet { history.append((Date(), state)) } }
    private var history: [(from: Date, state: State)] = [(.distantPast, State())]
    var requests = 0
    var online = true
    /// 播放佇列：唱完自動播下一首
    var queue: [String] = []
    var duration = 600.0

    var trackID: String { state.trackID }
    var isPlaying: Bool { state.isPlaying }
    var position: Double { state.position }
    /// 目前這首真正開始的時間（播放中）
    var startedAt: Date { state.anchorDate.addingTimeInterval(-state.anchorPosition) }

    func play(_ id: String? = nil, from: Double? = nil) {
        state = State(trackID: id ?? trackID, isPlaying: true, anchorPosition: from ?? position)
    }

    /// 跳到佇列的下一首
    func skip() { play(queue.removeFirst(), from: 0) }

    /// 唱完了就自動接下一首
    func advance() {
        while isPlaying, position >= duration, !queue.isEmpty {
            state = State(trackID: queue.removeFirst(), isPlaying: true, anchorDate: startedAt.addingTimeInterval(duration))
        }
    }

    func pause() { state = State(trackID: trackID, anchorPosition: position) }

    // MARK: 網路

    /// 網路回報慢幾秒：問到的是這麼久以前的狀態（真的 Spotify 按完按鈕後就是這樣）
    var lag = 0.0
    /// 回報卡住了：一直是這個時候的狀態
    var stuckAt: Date?
    var reported: State { history.last { $0.from <= stuckAt ?? Date().addingTimeInterval(-lag) }!.state }
    /// 收到過的指令；refusal = 接下來一律回這個錯誤
    var commands: [PlaybackAction] = []
    var refusal: PlaybackProblem?
    /// 說好，但什麼都沒做（停太久，手機上的 Spotify 已經被 iOS 暫停）
    var isAsleep = false
    /// 收下 ▶ 之後多久才真的出聲
    static let soundDelay = 0.3

    func receive(_ action: PlaybackAction) -> PlaybackProblem? {
        commands.append(action)
        if let refusal { return refusal }
        if isAsleep { return nil }
        switch action {
        case .pause where isPlaying: pause()
        case .play where !isPlaying:
            Task {
                try? await Task.sleep(nanoseconds: UInt64(Self.soundDelay * 1e9))
                play()
            }
        case .next where !queue.isEmpty: skip()
        default: return .refused // 已經停了（在播了）、沒有下一首
        }
        return nil
    }

    func snapshot(_ s: State) -> PlaybackSnapshot { snapshot(s.trackID, at: s.position, playing: s.isPlaying) }
    func snapshot(_ id: String, at position: Double = 0, playing: Bool = false) -> PlaybackSnapshot {
        PlaybackSnapshot(trackID: id, title: String(id.split(separator: ":").last ?? ""), artist: "歌手", primaryArtist: "歌手", album: "",
                         durationMs: Int(duration * 1000), progressMs: Int(position * 1000), isPlaying: playing, sampledAt: Date())
    }
}

struct PlaybackSnapshot: Equatable {
    let trackID, title, artist, primaryArtist, album: String
    let durationMs, progressMs: Int
    var isPlaying: Bool
    let sampledAt: Date
    var latency = 0.0
}

enum SpotifyError: Error { case rateLimited(Int) }

@MainActor
final class SpotifyClient {
    init(auth: SpotifyAuth) {}

    func currentlyPlaying() async throws -> PlaybackSnapshot? {
        let s = FakeSpotify.shared
        s.requests += 1
        try await Task.sleep(nanoseconds: 30_000_000)
        guard s.online else { throw URLError(.notConnectedToInternet) }
        s.advance()
        return s.snapshot(s.reported)
    }

    func queue(limit: Int) async throws -> [PlaybackSnapshot] {
        let s = FakeSpotify.shared
        guard s.online else { throw URLError(.notConnectedToInternet) }
        s.advance()
        return s.queue.prefix(limit).map { s.snapshot($0) }
    }

    func send(_ action: PlaybackAction) async -> PlaybackProblem? {
        let s = FakeSpotify.shared
        s.requests += 1
        try? await Task.sleep(nanoseconds: 100_000_000)
        return s.online ? s.receive(action) : .offline
    }
}

@MainActor
final class SpotifyAuth: ObservableObject {
    var isLoggedIn = true
    var hasRemoteScope = false
    var hasControlScope = true
    var currentClientID = ""
    func validToken() async throws -> String { "" }
}

@MainActor
final class SpotifyRemote {
    enum Status: Equatable { case idle, connected, failed(String) }
    private(set) var status: Status = .idle { didSet { onStatusChange?(status) } }
    var onSnapshot: (@MainActor (PlaybackSnapshot) -> Void)?
    var onStatusChange: (@MainActor (Status) -> Void)?
    /// 預設連不上（實際在背景也幾乎都連不上）
    static var isAvailable = false
    private(set) var isConnected = false
    var isHealthy: Bool { isConnected }

    func connect(clientID: String, token: String) {
        guard Self.isAvailable, !isConnected else { return }
        isConnected = true
        status = .connected
        push()
    }

    func disconnect() {
        isConnected = false
        status = .idle
    }
    func resetBackoff() {}

    func send(_ action: PlaybackAction) async -> Bool {
        guard isConnected, FakeSpotify.shared.receive(action) == nil else { return false }
        push() // 新的狀態比「收下了」還早到
        try? await Task.sleep(nanoseconds: 20_000_000)
        return true
    }

    private func push() {
        let s = FakeSpotify.shared
        onSnapshot?(s.snapshot(s.trackID, at: s.position, playing: s.isPlaying))
    }
}

@MainActor
final class KeepAlive {
    static let shared = KeepAlive()
    /// 聽不出別的 App 有沒有在出聲
    static var isDeaf = false
    static var otherAudioPlaying: Bool { !isDeaf && FakeSpotify.shared.isPlaying }
    static var isCarPlayRoute = false
    private(set) var isRunning = false
    func start() { isRunning = true }
    func stop() { isRunning = false }
    func ensureRunning() {}
    func restart(reason: String = "") { isRunning = true }
}

@MainActor
final class LocationKeepAlive {
    static let shared = LocationKeepAlive()
    /// iOS 真的有給定位（預設沒有，跟從背景啟動、權限只有「使用 App 期間」一樣）
    static var isGranted = false
    private(set) var isUpdating = false
    var isConfirmed: Bool { isUpdating && Self.isGranted }
    func start() { isUpdating = true }
    func stop() { isUpdating = false }
    func ensureRunning() {}
}
