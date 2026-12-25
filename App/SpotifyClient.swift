import Foundation

struct PlaybackSnapshot: Equatable {
    let trackID: String
    let title: String
    let artist: String        // 顯示用，多位歌手以逗號分隔
    let primaryArtist: String // 搜尋歌詞用
    let album: String
    let durationMs: Int
    let progressMs: Int
    var isPlaying: Bool
    /// 本機時間：progressMs 在這個時間點成立（已扣掉一半網路來回時間）
    let sampledAt: Date
    /// 這次取樣的來回時間（秒），診斷用
    var latency: Double = 0
}

enum SpotifyError: LocalizedError {
    case unauthorized
    case rateLimited(Int)
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .unauthorized: return "Spotify 授權失效"
        case let .rateLimited(s): return "Spotify 限流 \(s) 秒"
        case let .http(c): return "Spotify HTTP \(c)"
        }
    }
}

@MainActor
final class SpotifyClient {
    private let auth: SpotifyAuth
    // 共用同一個 session，讓 HTTP 連線保持 keep-alive，降低每次輪詢的延遲
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 6
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    init(auth: SpotifyAuth) { self.auth = auth }

    /// 回傳 nil 代表目前沒有在播放任何東西
    func currentlyPlaying() async throws -> PlaybackSnapshot? {
        let token = try await auth.validToken()
        var req = URLRequest(url: URL(string: "https://api.spotify.com/v1/me/player/currently-playing?additional_types=track,episode")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let t0 = Date()
        let (data, resp) = try await session.data(for: req)
        let t1 = Date()

        let http = resp as? HTTPURLResponse
        switch http?.statusCode ?? 0 {
        case 200: break
        case 204: return nil
        case 401:
            auth.invalidate()
            throw SpotifyError.unauthorized
        case 429:
            let wait = Int(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 5
            throw SpotifyError.rateLimited(wait)
        case let code:
            throw SpotifyError.http(code)
        }

        let r = try JSONDecoder().decode(CurrentlyPlaying.self, from: data)
        guard let item = r.item, let progress = r.progress_ms else { return nil }

        // Spotify 回傳的 timestamp 欄位不可靠，改用本機量到的來回時間中點
        let sampledAt = t0.addingTimeInterval(t1.timeIntervalSince(t0) / 2)
        let artists = item.artists?.map(\.name) ?? []
        let artist = artists.isEmpty ? (item.show?.name ?? "") : artists.joined(separator: ", ")

        return PlaybackSnapshot(
            trackID: item.uri ?? item.id ?? item.name, // 用 uri，跟 App Remote 一致
            title: item.name,
            artist: artist,
            primaryArtist: artists.first ?? artist,
            album: item.album?.name ?? "",
            durationMs: item.duration_ms,
            progressMs: progress,
            isPlaying: r.is_playing,
            sampledAt: sampledAt,
            latency: t1.timeIntervalSince(t0)
        )
    }

    /// 接下來要播的歌（Spotify 播放佇列），給「預抓歌詞」用。只回傳歌曲，不含 Podcast。
    func queue(limit: Int) async throws -> [PlaybackSnapshot] {
        let token = try await auth.validToken()
        var req = URLRequest(url: URL(string: "https://api.spotify.com/v1/me/player/queue")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        let http = resp as? HTTPURLResponse
        switch http?.statusCode ?? 0 {
        case 200: break
        case 204: return []
        case 401:
            auth.invalidate()
            throw SpotifyError.unauthorized
        case 429:
            throw SpotifyError.rateLimited(Int(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 5)
        case let code:
            throw SpotifyError.http(code)
        }
        let r = try JSONDecoder().decode(Queue.self, from: data)
        var seen = Set<String>()
        return r.queue.compactMap { item -> PlaybackSnapshot? in
            guard let artists = item.artists, !artists.isEmpty else { return nil } // Podcast 沒有歌手
            let id = item.uri ?? item.id ?? item.name
            guard seen.insert(id).inserted else { return nil } // 佇列裡同一首重複出現只抓一次
            return PlaybackSnapshot(
                trackID: id, title: item.name,
                artist: artists.map(\.name).joined(separator: ", "),
                primaryArtist: artists[0].name,
                album: item.album?.name ?? "",
                durationMs: item.duration_ms, progressMs: 0, isPlaying: false, sampledAt: Date()
            )
        }
        .prefix(limit)
        .map { $0 }
    }

    /// 叫 Spotify 暫停、播放或跳下一首（要 Premium 和 user-modify-playback-state 權限）。回傳 nil = 收下了，
    /// 但 currentlyPlaying() 要過一兩秒才會反映出來（見 PlaybackCommand）
    func send(_ action: PlaybackAction) async -> PlaybackProblem? {
        let problem = await request(action)
        // 暫停沒幾秒，Spotify 就不把手機當成「使用中的裝置」（1.0.28 的紀錄是 3～9 秒），要指名才叫得動
        guard problem == .noDevice, action != .pause, let device = await findDevice() else { return problem }
        return await request(action, device: device)
    }

    private func request(_ action: PlaybackAction, device: String? = nil) async -> PlaybackProblem? {
        let (method, path) = switch action {
        case .pause: ("PUT", "pause")
        case .play: ("PUT", "play")
        case .next: ("POST", "next")
        }
        var url = URL(string: "https://api.spotify.com/v1/me/player/\(path)")!
        if let device { url.append(queryItems: [.init(name: "device_id", value: device)]) }
        for attempt in 1...2 {
            do {
                let token = try await auth.validToken()
                var req = URLRequest(url: url)
                req.httpMethod = method
                req.httpBody = Data() // 沒有內容；明確給空的，才一定會帶 Content-Length: 0
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                let (data, resp) = try await session.data(for: req)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if status == 401 {
                    auth.invalidate()
                    if attempt == 1 { continue } // 通常只是 token 過期，換一個再送
                }
                let problem = PlaybackProblem.from(status: status, body: data)
                if problem != nil {
                    DiagLog.log("Spotify 沒收下 \(action.rawValue)：HTTP \(status) \(String(decoding: data.prefix(200), as: UTF8.self))")
                }
                return problem
            } catch {
                return auth.isLoggedIn ? .offline : .needsLogin
            }
        }
        return .needsLogin
    }

    /// 沒有使用中的裝置時，要叫哪一台播
    private func findDevice() async -> String? {
        struct Devices: Decodable { let devices: [SpotifyDevice] }
        guard let token = try? await auth.validToken() else { return nil }
        var req = URLRequest(url: URL(string: "https://api.spotify.com/v1/me/player/devices")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, _) = try? await session.data(for: req),
              let devices = try? JSONDecoder().decode(Devices.self, from: data).devices else { return nil }
        let target = SpotifyDevice.target(in: devices)
        // 不記名稱：裡面常常有使用者的名字
        DiagLog.log("沒有使用中的裝置。Spotify 看得到：\(devices.isEmpty ? "一台都沒有" : devices.map(\.type).joined(separator: "、"))"
                    + (target == nil ? "" : "，指名叫它播"))
        return target
    }

    private struct Queue: Decodable {
        let queue: [CurrentlyPlaying.Item]
    }

    private struct CurrentlyPlaying: Decodable {
        let is_playing: Bool
        let progress_ms: Int?
        let item: Item?

        struct Item: Decodable {
            let id: String?
            let uri: String?
            let name: String
            let duration_ms: Int
            let artists: [Named]?
            let album: Named?
            let show: Named?
        }
        struct Named: Decodable { let name: String }
    }
}
