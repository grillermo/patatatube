import Foundation
import MediaCache

/// Sends the cache package's log to `DevLog`. Installed only in builds with
/// `DEVLOG`, so a normal release still formats and records nothing.
struct DevLogMediaCacheLogger: MediaCacheLogger {
    static func installIfEnabled() {
        guard DevLog.enabled else { return }
        MediaCacheLog.install(DevLogMediaCacheLogger())
    }

    func log(
        _ kind: MediaCacheLog.Kind,
        _ message: String,
        _ meta: [String: String],
        file: String,
        line: Int,
        function: String
    ) {
        DevLog.event(Self.kind(kind), message, Self.meta(meta), file: file, line: line, function: function)
    }

    static func kind(_ kind: MediaCacheLog.Kind) -> DevLog.Kind {
        switch kind {
        case .cache: return .cache
        case .download: return .download
        case .proxy: return .proxy
        }
    }

    /// The package knows only text keys. `video_id` and `version_id` are what
    /// the recipes in CLAUDE.md filter on, so derive them from the key.
    static func meta(_ meta: [String: String]) -> [String: String] {
        guard let key = meta["key"], key.first?.isNumber == true else { return meta }
        var meta = meta
        meta["video_id"] = "\(MediaKey.videoId(of: key))"
        meta["version_id"] = MediaKey.versionId(of: key).map(String.init) ?? "-"
        return meta
    }
}
