import Foundation
import MediaCache

/// 2.8 → 2.9: the stream cache, segmented part files and `.resume` files
/// are gone; paused downloads become paused, pinned store entries that
/// start from zero bytes once. Idempotent and cheap, so it runs on every
/// launch from `CacheManager.init`, before `MediaStore` touches the disk.
enum LegacyCacheMigration {
    /// Returns the keys turned into paused entries.
    @discardableResult
    static func run(videosRoot: URL, legacyStreamRoot: URL?, now: Date) -> [String] {
        let fm = FileManager.default
        if let legacyStreamRoot, fm.fileExists(atPath: legacyStreamRoot.path) {
            try? fm.removeItem(at: legacyStreamRoot)
            DevLog.event(.cache, "legacy stream cache removed", [:])
        }
        try? fm.removeItem(at: videosRoot.appendingPathComponent(".downloads", isDirectory: true))
        let contents = (try? fm.contentsOfDirectory(atPath: videosRoot.path)) ?? []
        for name in contents where name.hasSuffix(".resume") {
            try? fm.removeItem(at: videosRoot.appendingPathComponent(name))
        }

        // Loading the store drops 2.8 HLS entries and records their ids for
        // CacheManager.removeLegacyHLSPackages, exactly as before.
        var legacy = PausedDownloadStore(root: videosRoot)
        guard !legacy.entries.isEmpty else { return [] }
        var converted: [String] = []
        for paused in legacy.entries {
            let key = paused.id
            // A failed write keeps its legacy entry, so the next launch retries.
            guard let added = try? MediaStore.addPausedDownload(
                key: key,
                job: DownloadJobParameters(
                    remoteURL: paused.remoteURL,
                    streamCount: paused.streamCount,
                    context: DownloadExtras(
                        preview: paused.previewURL,
                        showPosterKey: paused.showPosterKey,
                        showPoster: paused.showPosterURL
                    ).context
                ),
                videosRoot: videosRoot, layout: MediaKey.layout, now: now
            ) else { continue }
            legacy.remove(key)
            if added { converted.append(key) }
        }
        DevLog.event(.download, "legacy paused downloads carried over", [
            "keys": converted.joined(separator: ","),
        ])
        return converted
    }
}
