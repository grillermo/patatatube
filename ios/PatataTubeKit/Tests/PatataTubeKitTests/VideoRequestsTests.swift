import Foundation
import MediaCache
import Testing
@testable import PatataTubeKit

@Suite("Requests for the shared cache")
struct VideoRequestsTests {
    @Test func aDownloadFollowsTheCurrentBaseURLAndToken() {
        let credentials = InMemoryCredentialStore(baseURL: URL(string: "http://192.168.1.1:3050"), token: "live")
        let requests = VideoRequests(credentials: credentials, fallbackToken: "stale").mediaRequests
        let stored = URL(string: "https://remote.test/videos/7/stream?version_id=2")!
        let lan = requests.download("7:2", stored)
        #expect(lan.url?.absoluteString == "http://192.168.1.1:3050/videos/7/stream?version_id=2")
        #expect(lan.value(forHTTPHeaderField: "Authorization") == "Bearer live")
        credentials.baseURL = URL(string: "https://remote.test")
        credentials.token = nil
        let remote = requests.download("7:2", stored)
        #expect(remote.url == stored)
        #expect(remote.value(forHTTPHeaderField: "Authorization") == "Bearer stale")
    }

    @Test func playbackAsksForTheVideoAndVersionOfTheKey() {
        let credentials = InMemoryCredentialStore(baseURL: URL(string: "https://remote.test"), token: "live")
        let requests = VideoRequests(credentials: credentials)
        #expect(requests.playback(key: "7")?.url?.absoluteString == "https://remote.test/videos/7/stream")
        #expect(requests.playback(key: "7:2")?.url?.absoluteString
            == "https://remote.test/videos/7/stream?version_id=2")
        credentials.baseURL = nil
        #expect(requests.playback(key: "7") == nil)
    }

    @Test func aDownloadWithoutCredentialsGoesWhereItWasSent() {
        let url = URL(string: "https://srv.test/v")!
        #expect(VideoRequests(credentials: nil).download(url) == URLRequest(url: url))
    }

    @Test func fileNamesLeadBackToTheirKeys() {
        #expect(MediaKey.key(finishedFilename: "812.mp4") == "812")
        #expect(MediaKey.key(finishedFilename: "812.v3.mp4") == "812:3")
        for other in ["812.preview.jpg", "poster.ab.jpg", "clip.mp4", "812.vx.mp4"] {
            #expect(MediaKey.key(finishedFilename: other) == nil)
        }
    }

    @Test func logRecordsKeepTheVideoAndVersionFields() {
        #expect(DevLogMediaCacheLogger.kind(.proxy) == .proxy)
        #expect(DevLogMediaCacheLogger.meta(["key": "812:3", "err": "-"])
            == ["key": "812:3", "err": "-", "video_id": "812", "version_id": "3"])
        #expect(DevLogMediaCacheLogger.meta(["port": "1"]) == ["port": "1"])
    }

    @Test func theProxyServesAVideoThroughItsNumbers() async throws {
        let root = temporaryVideosRoot("proxy")
        let manager = CacheManager(root: root)
        try Data("0123456789".utf8).write(to: manager.localURL(for: 5, versionId: 2))
        let proxy = StreamProxy(store: manager.mediaStore, credentials: InMemoryCredentialStore())
        #expect(proxy.mp4URL(videoId: 5, versionId: 2) == nil, "not listening yet")
        await proxy.start()
        let url = try #require(proxy.mp4URL(videoId: 5, versionId: 2))
        #expect(url.path.hasSuffix("/mp4/5:2"))
        #expect(proxy.mp4URL(videoId: 5, versionId: 0)?.path.hasSuffix("/mp4/5") == true)
        let (data, _) = try await URLSession.shared.data(from: url)
        #expect(data == Data("0123456789".utf8))
        await proxy.stop()
    }
}
