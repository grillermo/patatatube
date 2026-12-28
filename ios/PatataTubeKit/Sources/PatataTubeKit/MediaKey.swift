import Foundation
import MediaCache

/// The cache key of a video or one of its versions (`812`, `812:3`), and the
/// names derived from it. These are the text keys `MediaCache` stores by, and
/// they are on people's phones: changing one orphans a downloaded video.
enum MediaKey {
    static func key(videoId: Int, versionId: Int?) -> String {
        versionId.map { "\(videoId):\($0)" } ?? "\(videoId)"
    }

    static func videoId(of key: String) -> Int {
        Int(key.split(separator: ":").first ?? "") ?? 0
    }

    static func versionId(of key: String) -> Int? {
        let parts = key.split(separator: ":")
        guard parts.count == 2 else { return nil }
        return Int(parts[1])
    }

    /// `812.mp4` or `812.v3.mp4`, the name `CacheManager.localURL` has always used.
    static func finishedFilename(_ key: String) -> String {
        if let versionId = versionId(of: key) {
            return "\(videoId(of: key)).v\(versionId).mp4"
        }
        return "\(videoId(of: key)).mp4"
    }

    /// The key of a finished file, or nil for any other name.
    static func key(finishedFilename name: String) -> String? {
        guard name.hasSuffix(".mp4") else { return nil }
        let parts = name.dropLast(".mp4".count).components(separatedBy: ".v")
        guard let videoId = Int(parts[0]) else { return nil }
        if parts.count == 1 { return key(videoId: videoId, versionId: nil) }
        guard parts.count == 2, let versionId = Int(parts[1]) else { return nil }
        return key(videoId: videoId, versionId: versionId)
    }

    static let layout = MediaLayout(
        filename: { finishedFilename($0) },
        key: { key(finishedFilename: $0) }
    )
}
