import Foundation

public enum APIError: Error, Equatable {
    case badStatus(Int)
    case notConfigured
    case serverChanged
    case decoding(String)
}

/// A PixelLab preview: generated and stored by the server, attached to no
/// group until `setGroupIcon` picks it.
public struct GeneratedIcon: Decodable, Equatable, Sendable {
    public let icon: String
    public let iconUrl: String

    public init(icon: String, iconUrl: String) {
        self.icon = icon
        self.iconUrl = iconUrl
    }
}

public protocol VideoAPI: Sendable {
    func videos(feed: Feed) async throws -> [Video]
    func groups() async throws -> [VideoGroup]
    func createGroup(name: String, label: String, emoji: String?) async throws -> VideoGroup
    func updateGroup(id: Int, label: String?, emoji: String?) async throws -> VideoGroup
    func setGroup(id: Int, groupID: Int) async throws -> Bool
    func savePosition(id: Int, secs: Double) async throws
    func savePosition(
        id: Int, secs: Double, destinationServerIdentity: String
    ) async throws
    func upload(url: String, groupID: Int?) async throws -> Int
    func delete(id: Int) async throws -> Bool
    func video(id: Int) async throws -> Video
    func imageData(path: String) async throws -> Data
    func sendToYoto(id: Int) async throws
}

public extension VideoAPI {
    // Defaulted so the many test doubles conforming to this protocol don't all
    // have to implement a feature they don't exercise. The real client
    // overrides them.
    func groups() async throws -> [VideoGroup] { [] }
    func createGroup(name: String, label: String, emoji: String?) async throws -> VideoGroup {
        throw APIError.notConfigured
    }
    func updateGroup(id: Int, label: String?, emoji: String?) async throws -> VideoGroup {
        throw APIError.notConfigured
    }
    func setGroup(id: Int, groupID: Int) async throws -> Bool { false }
    func sendToYoto(id: Int) async throws { throw APIError.notConfigured }

    func savePosition(
        id: Int, secs: Double, destinationServerIdentity: String
    ) async throws {
        try await savePosition(id: id, secs: secs)
    }
}

public final class APIClient: VideoAPI, @unchecked Sendable {
    private let store: CredentialStore
    private let session: URLSession

    public init(store: CredentialStore, session: URLSession = .shared) {
        self.store = store
        self.session = session
    }

    private func base() throws -> URL {
        guard let b = store.baseURL else { throw APIError.notConfigured }
        return b
    }

    private static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }

    /// Every API response funnels through here, so this is the one place that
    /// sees all of them. Paths and statuses only — never tokens, never bodies.
    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        DevLog.event(.net, "\(http.statusCode) \(http.url?.path ?? "-")", [
            "status": "\(http.statusCode)",
            "path": http.url?.path ?? "-",
        ])
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.badStatus(http.statusCode)
        }
    }

    public func videos(feed: Feed = .all) async throws -> [Video] {
        let endpoint = try base().appendingPathComponent("api/videos")
        var comps = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        let items = feed.queryItems
        comps.queryItems = items.isEmpty ? nil : items
        let (data, response) = try await send(URLRequest(url: comps.url!))
        try Self.check(response)
        do {
            return try Self.makeDecoder().decode([Video].self, from: data)
        } catch {
            throw APIError.decoding(String(describing: error))
        }
    }

    public func groups() async throws -> [VideoGroup] {
        let (data, response) = try await send(
            URLRequest(url: try base().appendingPathComponent("api/groups"))
        )
        try Self.check(response)
        struct Envelope: Decodable { let groups: [VideoGroup] }
        do {
            return try Self.makeDecoder().decode(Envelope.self, from: data)
                .groups.sorted { $0.position < $1.position }
        } catch {
            throw APIError.decoding(String(describing: error))
        }
    }

    public func createGroup(name: String, label: String, emoji: String?) async throws -> VideoGroup {
        let data = try await authedPost(
            "api/groups", body: ["name": name, "label": label, "emoji": emoji ?? NSNull()]
        )
        do { return try Self.makeDecoder().decode(VideoGroup.self, from: data) }
        catch { throw APIError.decoding(String(describing: error)) }
    }

    public func updateGroup(id: Int, label: String?, emoji: String?) async throws -> VideoGroup {
        var body: [String: Any] = ["emoji": emoji ?? NSNull()]
        if let label { body["label"] = label }
        let data = try await authedRequest("api/groups/\(id)", method: "PATCH", body: body)
        do { return try Self.makeDecoder().decode(VideoGroup.self, from: data) }
        catch { throw APIError.decoding(String(describing: error)) }
    }

    /// Separate from `updateGroup`, which always sends `emoji` — patching this
    /// toggle through it would clear the group's cover.
    public func setGroupDisplayTitles(id: Int, _ on: Bool) async throws -> VideoGroup {
        let data = try await authedRequest(
            "api/groups/\(id)", method: "PATCH", body: ["display_titles": on]
        )
        do { return try Self.makeDecoder().decode(VideoGroup.self, from: data) }
        catch { throw APIError.decoding(String(describing: error)) }
    }

    /// Same reason as `setGroupDisplayTitles`: sends this one field alone.
    public func setGroupRememberPosition(id: Int, _ on: Bool) async throws -> VideoGroup {
        let data = try await authedRequest(
            "api/groups/\(id)", method: "PATCH", body: ["remember_position": on]
        )
        do { return try Self.makeDecoder().decode(VideoGroup.self, from: data) }
        catch { throw APIError.decoding(String(describing: error)) }
    }

    /// Also its own call: `updateGroup` always sends `emoji`, so routing this
    /// through it would clear the cover. Nil or blank clears the description
    /// server-side.
    public func setGroupDescription(id: Int, _ text: String?) async throws -> VideoGroup {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let data = try await authedRequest(
            "api/groups/\(id)", method: "PATCH",
            body: ["description": (trimmed?.isEmpty == false ? trimmed : nil) ?? NSNull()]
        )
        do { return try Self.makeDecoder().decode(VideoGroup.self, from: data) }
        catch { throw APIError.decoding(String(describing: error)) }
    }

    /// PixelLab takes ~30-40s to answer and the server waits for it, so this
    /// request gets a much longer timeout than URLRequest's 60s default.
    public static let iconGenerationTimeout: TimeInterval = 180

    /// Generates a 64x64 pixel-art preview for `prompt`. Not attached to any
    /// group; call `setGroupIcon` with the result to use it.
    public func generateIcon(prompt: String) async throws -> GeneratedIcon {
        let data = try await authedRequest(
            "api/icons/generate", method: "POST", body: ["prompt": prompt],
            timeout: Self.iconGenerationTimeout
        )
        do { return try Self.makeDecoder().decode(GeneratedIcon.self, from: data) }
        catch { throw APIError.decoding(String(describing: error)) }
    }

    /// Uses a generated icon as the group's cover; nil goes back to the emoji.
    /// Its own endpoint, so the emoji and every other field are untouched.
    public func setGroupIcon(id: Int, icon: String?) async throws -> VideoGroup {
        let data = try await authedRequest(
            "api/groups/\(id)/icon", method: "PUT", body: ["icon": icon ?? NSNull()]
        )
        do { return try Self.makeDecoder().decode(VideoGroup.self, from: data) }
        catch { throw APIError.decoding(String(describing: error)) }
    }

    /// Saves the whole display order in one write. Answers with every group as
    /// the server now orders them, including any missing from `ids`.
    public func setGroupOrder(_ ids: [Int]) async throws -> [VideoGroup] {
        let data = try await authedRequest("api/groups/order", method: "PUT", body: ["ids": ids])
        struct Envelope: Decodable { let groups: [VideoGroup] }
        do {
            return try Self.makeDecoder().decode(Envelope.self, from: data)
                .groups.sorted { $0.position < $1.position }
        } catch { throw APIError.decoding(String(describing: error)) }
    }

    /// The server moves the group's videos into the inbox before deleting it,
    /// and refuses (409) to delete the inbox itself.
    public func deleteGroup(id: Int) async throws {
        _ = try await authedRequest("api/groups/\(id)", method: "DELETE")
    }

    public func setGroup(id: Int, groupID: Int) async throws -> Bool {
        try await postOK("api/videos/\(id)/group", body: ["group_id": groupID])
    }

    /// Reports where playback got to. The server answers 204 with no body, so
    /// there is nothing to decode — a throw is the only failure signal.
    public func savePosition(id: Int, secs: Double) async throws {
        _ = try base()
        let destination = ResumePositionStore.normalizedServerIdentity(store.identityURL)
        try await savePosition(
            id: id, secs: secs, destinationServerIdentity: destination
        )
    }

    public func savePosition(
        id: Int, secs: Double, destinationServerIdentity: String
    ) async throws {
        _ = try await authedPost(
            "api/videos/\(id)/position",
            body: ["secs": secs],
            destinationServerIdentity: destinationServerIdentity
        )
    }

    /// Counts one play of a video (the server bumps `play_count` on every
    /// call). Answers whether this was the play that emptied the badge; only
    /// then do the group badges need refetching.
    public func markPlayed(id: Int) async throws -> Bool {
        let data = try await authedPost("api/videos/\(id)/played", body: [:])
        struct Result: Decodable { let changed: Bool }
        do { return try Self.makeDecoder().decode(Result.self, from: data).changed }
        catch { throw APIError.decoding(String(describing: error)) }
    }

    /// Hands the video to yosubee (same host as the server), which converts it
    /// to MP3 for the Yoto card. Fire and forget: success only means queued.
    public func sendToYoto(id: Int) async throws {
        _ = try await authedPost("api/videos/\(id)/yoto", body: [:])
    }

    public func delete(id: Int) async throws -> Bool {
        try await postOK("api/video/\(id)/delete", body: [:])
    }

    public func upload(url: String, groupID: Int?) async throws -> Int {
        var body: [String: Any] = ["url": url]
        if let groupID { body["group_id"] = groupID }
        let data = try await authedPost("upload", body: body)
        struct Result: Decodable { let id: Int }
        do { return try JSONDecoder().decode(Result.self, from: data).id }
        catch { throw APIError.decoding(String(describing: error)) }
    }

    public func video(id: Int) async throws -> Video {
        let data = try await authedGet("api/videos/\(id)")
        do { return try Self.makeDecoder().decode(Video.self, from: data) }
        catch { throw APIError.decoding(String(describing: error)) }
    }

    /// Fetches image bytes. Relative paths hit the configured server with Bearer auth;
    /// absolute URLs (e.g. YouTube thumbnails) are fetched as-is.
    public func imageData(path: String) async throws -> Data {
        if let absolute = URL(string: path), absolute.scheme?.hasPrefix("http") == true {
            let (data, response) = try await session.data(from: absolute)
            try Self.check(response)
            return data
        }
        return try await authedGet(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    }

    /// Verifies the configured base URL + token against the server's `/check-auth`.
    /// Returns `true` on 2xx, throws `APIError` on missing config or bad status.
    public func checkAuth() async throws -> Bool {
        guard let token = store.token, !token.isEmpty else { throw APIError.notConfigured }
        var request = URLRequest(url: try base().appendingPathComponent("check-auth"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await send(request)
        try Self.check(response)
        return true
    }

    private func postOK(_ path: String, body: [String: Any]) async throws -> Bool {
        let data = try await authedPost(path, body: body)
        struct Result: Decodable { let ok: Bool }
        do { return try JSONDecoder().decode(Result.self, from: data).ok }
        catch { throw APIError.decoding(String(describing: error)) }
    }

    private func authedGet(_ path: String) async throws -> Data {
        try await authedRequest(path, method: "GET")
    }

    private func authedPost(
        _ path: String,
        body: [String: Any],
        destinationServerIdentity: String? = nil
    ) async throws -> Data {
        try await authedRequest(
            path, method: "POST", body: body,
            destinationServerIdentity: destinationServerIdentity
        )
    }

    private func authedRequest(
        _ path: String,
        method: String,
        body: [String: Any]? = nil,
        destinationServerIdentity: String? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> Data {
        guard let token = store.token, !token.isEmpty else { throw APIError.notConfigured }
        let baseURL = try base()
        if let destinationServerIdentity,
           ResumePositionStore.normalizedServerIdentity(store.identityURL) != destinationServerIdentity {
            throw APIError.serverChanged
        }
        guard let url = URL(string: path, relativeTo: baseURL.appendingPathComponent("/")) else {
            throw APIError.notConfigured
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let timeout { request.timeoutInterval = timeout }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await send(request)
        try Self.check(response)
        return data
    }

    /// Sends a request built on the server's base URL. When the LAN route was
    /// in use and the request failed while connecting (or, for a GET, timed
    /// out), the route falls back to remote and the request is sent once more
    /// through the remote URL — a POST that may already have reached the
    /// server is not resent.
    private func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let routed = store as? RoutedCredentialStore
        let lan = routed?.activeLANURL
        do {
            return try await session.data(for: request)
        } catch {
            let idempotent = (request.httpMethod ?? "GET") == "GET"
            guard let routed, let lan, let url = request.url,
                  ServerRouting.isRetryableConnectFailure(error, idempotent: idempotent),
                  let remote = routed.identityURL,
                  let retryURL = ServerRouting.rebase(url, from: lan, to: remote)
            else { throw error }
            DevLog.event(.net, "lan failed, retrying remote", [
                "code": "\((error as? URLError)?.code.rawValue ?? 0)",
                "path": url.path,
            ])
            routed.lanFailed(from: lan)
            var retry = request
            retry.url = retryURL
            return try await session.data(for: retry)
        }
    }
}
