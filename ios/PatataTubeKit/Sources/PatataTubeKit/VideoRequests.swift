import Foundation
import MediaCache

/// Builds the cache's requests from the credentials as they are **now**, so a
/// retry follows a LAN↔remote route switch and a refreshed token.
///
/// `@unchecked Sendable`: `CredentialStore` is a non-Sendable class protocol
/// that the proxy also reads from background threads; reads only.
struct VideoRequests: @unchecked Sendable {
    /// When set, a download's stored link moves onto this store's current
    /// base URL, and its current token is used.
    let credentials: CredentialStore?
    let fallbackToken: String?

    init(credentials: CredentialStore?, fallbackToken: String? = nil) {
        self.credentials = credentials
        self.fallbackToken = fallbackToken
    }

    var mediaRequests: MediaRequests {
        MediaRequests(playback: { playback(key: $0) }, download: { _, remote in download(remote) })
    }

    func playback(key: String) -> URLRequest? {
        guard let base = credentials?.baseURL,
              var components = URLComponents(
                  url: base.appendingPathComponent("videos/\(MediaKey.videoId(of: key))/stream"),
                  resolvingAgainstBaseURL: false
              )
        else { return nil }
        if let versionId = MediaKey.versionId(of: key) {
            components.queryItems = [URLQueryItem(name: "version_id", value: "\(versionId)")]
        }
        return components.url.map(authorized)
    }

    func download(_ remote: URL) -> URLRequest {
        authorized(credentials?.baseURL.map { Self.rebase(remote, onto: $0) } ?? remote)
    }

    private func authorized(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        if let token = credentials?.token ?? fallbackToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// Swaps scheme, host and port. Assumes both bases share their path
    /// prefix, which holds for the LAN and remote URLs (both are bare hosts).
    static func rebase(_ url: URL, onto base: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let target = URLComponents(url: base, resolvingAgainstBaseURL: false)
        else { return url }
        components.scheme = target.scheme
        components.host = target.host
        components.port = target.port
        return components.url ?? url
    }
}
