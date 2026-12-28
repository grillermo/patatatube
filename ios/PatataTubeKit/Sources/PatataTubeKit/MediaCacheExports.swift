import Foundation
import MediaCache

/// The parts of the shared cache package (github.com/grillermo/media-cache)
/// the app uses by name, so app files keep importing only PatataTubeKit.
public typealias CacheState = MediaCache.CacheState
public typealias DeviceStorage = MediaCache.DeviceStorage
public typealias DownloadPausedError = MediaCache.DownloadPausedError
public typealias DownloadSpeedMeter = MediaCache.DownloadSpeedMeter
public typealias MediaStore = MediaCache.MediaStore
public typealias StreamProxy = MediaCache.StreamProxy

public extension StreamProxy {
    convenience init(store: MediaStore, credentials: CredentialStore) {
        self.init(store: store, requests: VideoRequests(credentials: credentials).mediaRequests)
    }

    /// Version 0 has always meant "no version" in a proxied URL.
    func mp4URL(videoId: Int, versionId: Int?) -> URL? {
        url(for: MediaKey.key(videoId: videoId, versionId: versionId == 0 ? nil : versionId))
    }
}
