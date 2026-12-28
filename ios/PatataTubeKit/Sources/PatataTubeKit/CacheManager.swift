import CryptoKit
import Foundation
import MediaCache

/// What a download brings along besides the video. Stored with it as the
/// package's `context`, under the names `entry.json` has used since 2.9.
struct DownloadExtras: Equatable, Sendable {
    var preview: URL?
    var showPosterKey: String?
    var showPoster: URL?

    init(preview: URL?, showPosterKey: String?, showPoster: URL?) {
        self.preview = preview
        self.showPosterKey = showPosterKey
        self.showPoster = showPoster
    }

    init(context: [String: String]) {
        preview = context["previewURL"].flatMap(URL.init(string:))
        showPosterKey = context["showPosterKey"]
        showPoster = context["showPosterURL"].flatMap(URL.init(string:))
    }

    var context: [String: String] {
        var context: [String: String] = [:]
        context["previewURL"] = preview?.absoluteString
        context["showPosterKey"] = showPosterKey
        context["showPosterURL"] = showPoster?.absoluteString
        return context
    }
}

/// PatataTube's view of the shared cache: video and version numbers instead
/// of text keys, previews and show posters, the recent-downloads list, and
/// the leftovers of older releases. Downloads themselves (the store, pause,
/// resume, the slots) are `DownloadManager`'s, in the MediaCache package.
public final class CacheManager: @unchecked Sendable {
    private let root: URL
    private let fileManager: FileManager
    private let session: URLSession
    private let credentials: CredentialStore?
    private let downloads: DownloadManager
    private let history: DownloadCompletionHistory

    /// Session config for downloads. `waitsForConnectivity` parks a retry
    /// during an outage instead of failing at once. (Playback uses
    /// `StreamProxy.defaultSession`, which never waits.)
    public static func defaultConfiguration() -> URLSessionConfiguration {
        DownloadManager.defaultConfiguration()
    }

    public convenience init(
        root: URL? = nil,
        configuration: URLSessionConfiguration = CacheManager.defaultConfiguration(),
        credentials: CredentialStore? = nil
    ) {
        self.init(
            root: root,
            configuration: configuration,
            fileManager: .default,
            credentials: credentials,
            // Only the real app root owns the real 2.8 stream cache.
            legacyStreamRoot: root == nil
                ? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("stream", isDirectory: true)
                : nil
        )
    }

    init(
        root: URL?,
        configuration: URLSessionConfiguration,
        fileManager: FileManager,
        now: @escaping @Sendable () -> Date = Date.init,
        credentials: CredentialStore? = nil,
        legacyStreamRoot: URL? = nil
    ) {
        DevLogMediaCacheLogger.installIfEnabled()
        // Visible in the Files app (Documents). DownloadManager keeps it out
        // of backups.
        let resolvedRoot = root ?? fileManager
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("videos")
        try? fileManager.createDirectory(at: resolvedRoot, withIntermediateDirectories: true)
        // Before DownloadManager, which reads the store once, at its start.
        LegacyCacheMigration.run(videosRoot: resolvedRoot, legacyStreamRoot: legacyStreamRoot, now: now())

        let history = DownloadCompletionHistory(root: resolvedRoot, fileManager: fileManager)
        self.root = resolvedRoot
        self.fileManager = fileManager
        self.credentials = credentials
        self.history = history
        self.session = URLSession(configuration: configuration)
        self.downloads = DownloadManager(
            root: resolvedRoot,
            layout: MediaKey.layout,
            options: DownloadOptions(requests: VideoRequests(credentials: credentials).mediaRequests),
            configuration: configuration,
            onFinish: { key in
                history.record(DownloadCompletion(
                    videoID: MediaKey.videoId(of: key),
                    versionID: MediaKey.versionId(of: key),
                    completedAt: now()
                ))
            }
        )
    }

    /// The store `StreamProxy` reads and writes — the same one downloads fill.
    public var mediaStore: MediaStore { downloads.store }

    /// Sets the global cap on how many videos download at once.
    public func setMaxConcurrentDownloads(_ n: Int) {
        downloads.setMaxConcurrentDownloads(n)
    }

    public var maxConcurrentDownloads: Int {
        downloads.maxConcurrentDownloads
    }

    /// Directory holding the cached videos, for free-space checks.
    public var cacheRootURL: URL { root }

    public func localURL(for id: Int, versionId: Int? = nil) -> URL {
        downloads.fileURL(for: MediaKey.key(videoId: id, versionId: versionId))
    }

    public var videosRoot: URL { root }

    // MARK: - Previews and posters

    /// Local file URL of a cached preview image, or nil if none is cached.
    /// Version-aware: the filename embeds a hash of the preview URL.
    public func cachedPreviewURL(for id: Int, path: String?) -> URL? {
        let contents = (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []
        let prefix = path.map { "\(id).preview.\(posterHash($0))." } ?? "\(id).preview."
        guard let name = contents.first(where: { $0.hasPrefix(prefix) }) else { return nil }
        return root.appendingPathComponent(name)
    }

    public func storePreview(_ data: Data, for id: Int, path: String) {
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let prefix = "\(id).preview."
        for name in (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? [] where name.hasPrefix(prefix) {
            try? fileManager.removeItem(at: root.appendingPathComponent(name))
        }
        let destination = root.appendingPathComponent("\(id).preview.\(posterHash(path)).\(safeExt(from: path))")
        try? data.write(to: destination)
    }

    public func cachedShowPosterURL(for key: String) -> URL? {
        let prefix = "poster.\(posterHash(key))."
        let contents = (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []
        guard let name = contents.first(where: { $0.hasPrefix(prefix) }) else { return nil }
        return root.appendingPathComponent(name)
    }

    public func storeShowPoster(_ data: Data, for key: String) {
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let destination = root.appendingPathComponent("poster.\(posterHash(key)).\(safeExt(from: key))")
        try? fileManager.removeItem(at: destination)
        try? data.write(to: destination)
    }

    // MARK: - State

    /// `.cached` once the finished mp4 exists, however it got there.
    /// `.downloading` for a running or paused download. A partly watched
    /// video, or a pinned download whose last attempt failed, is
    /// `.notCached`: the download button shows, and tapping it continues
    /// from the committed bytes.
    public func state(for id: Int, versionId: Int? = nil) -> CacheState {
        downloads.state(for: MediaKey.key(videoId: id, versionId: versionId))
    }

    /// Live transfers plus paused downloads, sorted by key.
    public func activeDownloads() -> [DownloadActivity] {
        downloads.activeDownloads().map(DownloadActivity.init)
    }

    /// Total bytes committed by downloads since launch. Monotonic by
    /// construction; feed it to `DownloadSpeedMeter`.
    public func downloadedByteCount() -> Int64 {
        downloads.downloadedByteCount()
    }

    public func recentDownloads() -> [DownloadCompletion] {
        history.prune { completion in
            fileManager.fileExists(atPath: localURL(
                for: completion.videoID, versionId: completion.versionID
            ).path)
        }
    }

    // MARK: - Downloading

    public func download(id: Int, versionId: Int? = nil, from remote: URL, preview: URL? = nil,
                         showPosterKey: String? = nil, showPoster: URL? = nil,
                         bearerToken: String? = nil, streamCount: Int = 1) async throws {
        let extras = DownloadExtras(preview: preview, showPosterKey: showPosterKey, showPoster: showPoster)
        try await Self.withAPIErrors {
            try await downloads.download(
                key: MediaKey.key(videoId: id, versionId: versionId), from: remote,
                context: extras.context, streamCount: streamCount, options: options(bearerToken: bearerToken)
            )
        }
    }

    /// Suspends a download, keeping its committed bytes **and** its gate
    /// permit. The parameters are stored because a resume may come in a
    /// later process.
    public func pause(
        id: Int,
        versionId: Int? = nil,
        remote: URL,
        streamCount: Int,
        preview: URL? = nil,
        showPosterKey: String? = nil,
        showPoster: URL? = nil
    ) {
        let extras = DownloadExtras(preview: preview, showPosterKey: showPosterKey, showPoster: showPoster)
        downloads.pause(
            key: MediaKey.key(videoId: id, versionId: versionId),
            remote: remote, streamCount: streamCount, context: extras.context
        )
    }

    /// Restarts a paused download on the permit it has been holding. Only
    /// the Resume menu item calls this.
    public func resume(id: Int, versionId: Int? = nil, bearerToken: String? = nil) async throws {
        try await Self.withAPIErrors {
            try await downloads.resume(
                key: MediaKey.key(videoId: id, versionId: versionId), options: options(bearerToken: bearerToken)
            )
        }
    }

    /// Restarts pinned, unpaused downloads that are not running: those the
    /// app was suspended or killed during, and those whose last attempt
    /// failed. Call on launch and on every activation. Returns the video ids
    /// restarted.
    @discardableResult
    public func resumeInterrupted(bearerToken: String? = nil) -> [Int] {
        let keys = downloads.resumeInterrupted(options: options(bearerToken: bearerToken))
        return Array(Set(keys.map(MediaKey.videoId(of:)))).sorted()
    }

    /// One call's requests and pictures, both with the token it was given.
    private func options(bearerToken: String?) -> DownloadOptions {
        DownloadOptions(
            requests: VideoRequests(credentials: credentials, fallbackToken: bearerToken).mediaRequests
        ) { [weak self] key, job in
            await self?.cacheExtras(key: key, extras: DownloadExtras(context: job.context), bearerToken: bearerToken)
        }
    }

    /// Best-effort: a missing preview must not fail the cached video.
    private func cacheExtras(key: String, extras: DownloadExtras, bearerToken: String?) async {
        if let preview = extras.preview {
            try? await cachePreview(id: MediaKey.videoId(of: key), from: preview, bearerToken: bearerToken)
        }
        if let posterKey = extras.showPosterKey, let poster = extras.showPoster,
           cachedShowPosterURL(for: posterKey) == nil {
            try? await cacheShowPoster(key: posterKey, from: poster, bearerToken: bearerToken)
        }
    }

    /// The app catches `APIError`, whoever made the request.
    private static func withAPIErrors(_ work: () async throws -> Void) async throws {
        do { try await work() } catch MediaCacheError.badStatus(let status) {
            throw APIError.badStatus(status)
        }
    }

    // MARK: - Cancel and delete

    /// Stops a download and unpins it. Its bytes go once no player response
    /// reads them. The awaiting `download` throws `CancellationError`.
    public func cancel(id: Int, versionId: Int? = nil) {
        downloads.cancel(key: MediaKey.key(videoId: id, versionId: versionId))
    }

    /// Deletes a downloaded video (and any store entry for it).
    public func removeCached(id: Int, versionId: Int? = nil) {
        downloads.remove(key: MediaKey.key(videoId: id, versionId: versionId))
    }

    /// True when any cached MP4 exists for this video.
    public func hasAnyCached(id: Int) -> Bool {
        let contents = (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []
        return contents.contains { MediaKey.key(finishedFilename: $0).map(MediaKey.videoId(of:)) == id }
    }

    /// Deletes every cached MP4 and store entry for this video. Previews and
    /// posters are kept — small, still useful offline.
    public func removeAllCached(id: Int) {
        DevLog.event(.cache, "removeAllCached", ["video_id": "\(id)"])
        downloads.removeAll { MediaKey.videoId(of: $0) == id }
    }

    /// One-time cleanup of the HLS era (<= 2.8): deletes every offline HLS
    /// package and the `.hls-tmp` staging dir, and returns the ids to
    /// download again as mp4. Idempotent.
    public func removeLegacyHLSPackages() -> [Int] {
        let contents = (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []
        var ids = Set(PausedDownloadStore.droppedHLSVideoIDs(root: root))
        for name in contents where name.hasPrefix("hls-") {
            let digits = name.dropFirst("hls-".count).prefix { $0.isNumber }
            if let id = Int(digits) { ids.insert(id) }
            try? fileManager.removeItem(at: root.appendingPathComponent(name))
        }
        let staging = root.appendingPathComponent(".hls-tmp", isDirectory: true)
        if let staged = try? fileManager.contentsOfDirectory(atPath: staging.path) {
            for key in staged { ids.insert(MediaKey.videoId(of: key)) }
        }
        try? fileManager.removeItem(at: staging)
        PausedDownloadStore.clearDroppedHLS(root: root)
        let pending = ids.filter { !hasAnyCached(id: $0) }.sorted()
        if !pending.isEmpty {
            DevLog.event(.cache, "legacy HLS removed", [
                "ids": pending.map(String.init).joined(separator: ","),
            ])
        }
        return pending
    }

    /// Cancels every download and deletes every MP4, store entry and the
    /// completion history. Previews and posters stay (see `clearAllCovers`).
    public func clearAllVideos() {
        DevLog.event(.cache, "clearAllVideos", ["downloads": "\(downloads.activeDownloads().count)"])
        downloads.removeAll()
        let contents = (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []
        for name in contents where name.hasSuffix(".mp4") || name.hasPrefix("hls-") {
            try? fileManager.removeItem(at: root.appendingPathComponent(name))
        }
        history.clear()
    }

    public func clearAllCovers() {
        let contents = (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []
        for name in contents where name.contains(".preview.") || name.hasPrefix("poster.") {
            try? fileManager.removeItem(at: root.appendingPathComponent(name))
        }
    }

    /// Waits for every store write queued so far.
    public func settleStoreWork() async {
        await downloads.settleStoreWork()
    }

    // MARK: - Helpers

    func cachePreview(id: Int, from remote: URL, bearerToken: String? = nil) async throws {
        var request = URLRequest(url: remote)
        if let bearerToken {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError.badStatus(http.statusCode)
        }
        storePreview(data, for: id, path: remote.absoluteString)
    }

    func cacheShowPoster(key: String, from remote: URL, bearerToken: String? = nil) async throws {
        var request = URLRequest(url: remote)
        if let bearerToken {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError.badStatus(http.statusCode)
        }
        storeShowPoster(data, for: key)
    }

    private func posterHash(_ key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    private func safeExt(from urlString: String) -> String {
        let ext = (URL(string: urlString)?.pathExtension ?? "").lowercased()
        return (1...4).contains(ext.count) && ext.allSatisfy(\.isLetter) ? ext : "jpg"
    }
}

extension CacheManager: MediaCaching {}
