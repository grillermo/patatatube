import Foundation
import Testing
@testable import PatataTubeKit

/// Serves "0123456789" and records what was asked for, apart from the statics
/// `CacheManagerTests` uses.
private final class UpgradeProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var requests: [URLRequest] = []

    static func recorded(path: String) -> [URLRequest] {
        lock.withLock { requests.filter { $0.url?.path == path } }
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UpgradeProtocol.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.lock.withLock { Self.requests.append(request) }
        let payload = Data("0123456789".utf8)
        var body = Data("jpg".utf8)
        var status = 200
        var headers: [String: String] = [:]
        if request.httpMethod == "HEAD" {
            // As Caddy answers for a video that is on disk.
            body = Data()
            headers = ["Accept-Ranges": "bytes", "ETag": "\"test-video\"", "Content-Length": "\(payload.count)"]
        } else if let range = request.value(forHTTPHeaderField: "Range") {
            let bounds = range.dropFirst("bytes=".count).split(separator: "-").compactMap { Int($0) }
            body = payload.subdata(in: bounds[0]..<(bounds[1] + 1))
            status = 206
            headers = [
                "Accept-Ranges": "bytes", "ETag": "\"test-video\"",
                "Content-Range": "bytes \(bounds[0])-\(bounds[1])/\(payload.count)",
            ]
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// What people already have on their phones must survive the update that
/// moves PatataTube onto the shared cache package.
@Suite("Upgrading from 2.9.9")
struct StoredDownloadsUpgradeTests {
    @Test func finishedDownloadsAreStillDownloaded() throws {
        let root = temporaryVideosRoot("upgrade")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in ["812.mp4", "812.v3.mp4"] {
            try Data("x".utf8).write(to: root.appendingPathComponent(name))
        }
        try Data(#"[{"videoID":812,"versionID":3,"completedAt":788000000}]"#.utf8)
            .write(to: root.appendingPathComponent("download-completions.json"))
        let manager = CacheManager(root: root, configuration: UpgradeProtocol.configuration())
        #expect(manager.state(for: 812) == .cached)
        #expect(manager.state(for: 812, versionId: 3) == .cached)
        #expect(manager.localURL(for: 812, versionId: 3).lastPathComponent == "812.v3.mp4")
        #expect(manager.recentDownloads().map(\.id) == ["812:3"])
    }

    @Test func aPausedDownloadStaysPausedAndFetchesOnlyTheRest() async throws {
        let root = temporaryVideosRoot("upgrade")
        let path = "/videos/901/stream"
        try writeStoredEntry(
            key: "901:2", root: root, paused: true, remote: "https://srv.test\(path)?version_id=2",
            extras: #","previewURL":"https://srv.test/p/901.jpg""#
        )
        let manager = CacheManager(root: root, configuration: UpgradeProtocol.configuration())
        #expect(manager.activeDownloads() == [DownloadActivity(
            videoID: 901, versionID: 2, progress: 0.4, transferredByteCount: 4, totalByteCount: 10, isPaused: true
        )])
        #expect(manager.resumeInterrupted() == [])

        try await manager.resume(id: 901, versionId: 2, bearerToken: "tok")

        #expect(try Data(contentsOf: manager.localURL(for: 901, versionId: 2)) == Data("0123456789".utf8))
        let requests = UpgradeProtocol.recorded(path: path)
        #expect(requests.map { $0.value(forHTTPHeaderField: "Range") } == [nil, "bytes=4-9"])
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer tok" })
        #expect(manager.cachedPreviewURL(for: 901, path: "https://srv.test/p/901.jpg") != nil)
    }

    @Test func anInterruptedDownloadContinuesByItself() async throws {
        let root = temporaryVideosRoot("upgrade")
        let path = "/videos/902/stream"
        try writeStoredEntry(key: "902", root: root, paused: false, remote: "https://srv.test\(path)")
        let manager = CacheManager(root: root, configuration: UpgradeProtocol.configuration())
        #expect(manager.resumeInterrupted() == [902])
        let deadline = Date().addingTimeInterval(5)
        while manager.state(for: 902) != .cached, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try Data(contentsOf: manager.localURL(for: 902)) == Data("0123456789".utf8))
        #expect(UpgradeProtocol.recorded(path: path).map { $0.value(forHTTPHeaderField: "Range") }
            == [nil, "bytes=4-9"])
    }

    @Test func aPartlyWatchedVideoKeepsItsBytes() async throws {
        let root = temporaryVideosRoot("upgrade")
        let path = "/videos/903/stream"
        try writeStoredEntry(key: "903", root: root)
        let manager = CacheManager(root: root, configuration: UpgradeProtocol.configuration())
        #expect(manager.state(for: 903) == .notCached)
        #expect(manager.activeDownloads().isEmpty)
        try await manager.download(id: 903, from: URL(string: "https://srv.test\(path)")!)
        #expect(UpgradeProtocol.recorded(path: path).map { $0.value(forHTTPHeaderField: "Range") }
            == [nil, "bytes=4-9"])
    }

    @Test func keysAndFileNamesHaveNotChanged() {
        #expect(MediaKey.key(videoId: 812, versionId: nil) == "812")
        #expect(MediaKey.key(videoId: 812, versionId: 3) == "812:3")
        #expect(MediaKey.finishedFilename("812") == "812.mp4")
        #expect(MediaKey.finishedFilename("812:3") == "812.v3.mp4")
        #expect(MediaKey.videoId(of: "812:3") == 812)
        #expect(MediaKey.versionId(of: "812:3") == 3)
        #expect(MediaKey.versionId(of: "812") == nil)
    }
}
