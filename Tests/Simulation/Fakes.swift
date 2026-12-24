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
        return PlaybackSnapshot(trackID: s.trackID, title: s.trackID, artist: "歌手", primaryArtist: "歌手", album: "",
                                durationMs: 600_000, progressMs: Int(s.position * 1000), isPlaying: s.isPlaying,
                                sampledAt: Date())
    }

    func queue(limit: Int) async throws -> [PlaybackSnapshot] { [] }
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
