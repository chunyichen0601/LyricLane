// 假的 Spotify、保活、登入：介面跟 App 裡的一樣，讓真正的 SyncEngine 直接接上來跑
import Foundation

/// 「手機上的 Spotify」：測試用它來播歌、暫停
@MainActor
final class FakeSpotify {
    static let shared = FakeSpotify()
    var trackID = "spotify:track:one"
    var isPlaying = false
    var requests = 0
    var online = true
    /// 播放佇列：唱完自動播下一首
    var queue: [String] = []
    var duration = 600.0
    /// 目前這首真正開始的時間（播放中）
    var startedAt: Date { anchorDate.addingTimeInterval(-anchorPosition) }
    private var anchorDate = Date()
    private var anchorPosition = 0.0

    var position: Double { isPlaying ? anchorPosition + Date().timeIntervalSince(anchorDate) : anchorPosition }

    func play(_ id: String? = nil, from: Double? = nil) {
        let at = from ?? position
        if let id { trackID = id }
        anchorPosition = at
        anchorDate = Date()
        isPlaying = true
    }

    /// 跳到佇列的下一首
    func skip() { play(queue.removeFirst(), from: 0) }

    /// 唱完了就自動接下一首
    func advance() {
        while isPlaying, position >= duration, !queue.isEmpty {
            let next = startedAt.addingTimeInterval(duration)
            trackID = queue.removeFirst()
            anchorPosition = 0
            anchorDate = next
        }
    }

    func pause() {
        anchorPosition = position
        isPlaying = false
    }
}

struct PlaybackSnapshot: Equatable {
    let trackID, title, artist, primaryArtist, album: String
    let durationMs, progressMs: Int
    let isPlaying: Bool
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
        return snapshot(s.trackID, at: s.position, playing: s.isPlaying)
    }

    func queue(limit: Int) async throws -> [PlaybackSnapshot] {
        let s = FakeSpotify.shared
        guard s.online else { throw URLError(.notConnectedToInternet) }
        s.advance()
        return s.queue.prefix(limit).map { snapshot($0, at: 0, playing: false) }
    }

    private func snapshot(_ id: String, at position: Double, playing: Bool) -> PlaybackSnapshot {
        PlaybackSnapshot(trackID: id, title: String(id.split(separator: ":").last ?? ""), artist: "歌手", primaryArtist: "歌手", album: "",
                         durationMs: Int(FakeSpotify.shared.duration * 1000), progressMs: Int(position * 1000),
                         isPlaying: playing, sampledAt: Date())
    }
}

@MainActor
final class SpotifyAuth: ObservableObject {
    var isLoggedIn = true
    var hasRemoteScope = false
    var currentClientID = ""
    func validToken() async throws -> String { "" }
}

@MainActor
final class SpotifyRemote {
    enum Status: Equatable { case idle, failed(String) }
    var status: Status = .idle
    var onSnapshot: (@MainActor (PlaybackSnapshot) -> Void)?
    var onStatusChange: (@MainActor (Status) -> Void)?
    let isConnected = false
    let isHealthy = false
    func connect(clientID: String, token: String) {}
    func disconnect() {}
    func resetBackoff() {}
}

@MainActor
final class KeepAlive {
    static let shared = KeepAlive()
    static var otherAudioPlaying: Bool { FakeSpotify.shared.isPlaying }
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
    private(set) var isUpdating = false
    let isConfirmed = false
    func start() { isUpdating = true }
    func stop() { isUpdating = false }
    func ensureRunning() {}
}
