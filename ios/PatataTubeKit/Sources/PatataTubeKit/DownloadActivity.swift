import Foundation
import MediaCache

public struct DownloadActivity: Equatable, Identifiable, Sendable {
    public let videoID: Int
    public let versionID: Int?
    public let progress: Double
    public let transferredByteCount: Int64
    public let totalByteCount: Int64?
    /// True for a paused download. It contributes nothing to the speed meter.
    public let isPaused: Bool

    public init(
        videoID: Int,
        versionID: Int?,
        progress: Double,
        transferredByteCount: Int64,
        totalByteCount: Int64?,
        isPaused: Bool = false
    ) {
        self.videoID = videoID
        self.versionID = versionID
        self.progress = progress
        self.transferredByteCount = transferredByteCount
        self.totalByteCount = totalByteCount
        self.isPaused = isPaused
    }

    public var id: String { versionID.map { "\(videoID):\($0)" } ?? "\(videoID)" }
}

public struct DownloadCompletion: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let videoID: Int
    public let versionID: Int?
    public let completedAt: Date

    public init(videoID: Int, versionID: Int?, completedAt: Date) {
        self.videoID = videoID
        self.versionID = versionID
        self.completedAt = completedAt
    }

    public var id: String { versionID.map { "\(videoID):\($0)" } ?? "\(videoID)" }
}

extension DownloadActivity {
    init(_ download: MediaDownload) {
        self.init(
            videoID: MediaKey.videoId(of: download.key),
            versionID: MediaKey.versionId(of: download.key),
            progress: download.progress,
            transferredByteCount: download.transferredByteCount,
            totalByteCount: download.totalByteCount,
            isPaused: download.isPaused
        )
    }
}

struct DownloadCompletionHistoryStore {
    private let url: URL
    private let fileManager: FileManager
    private(set) var entries: [DownloadCompletion]

    init(root: URL, fileManager: FileManager = .default) {
        self.url = root.appendingPathComponent("download-completions.json")
        self.fileManager = fileManager
        let loaded = ((try? Data(contentsOf: url)).flatMap {
            try? JSONDecoder().decode([DownloadCompletion].self, from: $0)
        } ?? []).sorted { $0.completedAt > $1.completedAt }
        self.entries = Array(loaded.prefix(3))
        if entries.count != loaded.count {
            persist()
        }
    }

    mutating func record(_ entry: DownloadCompletion) {
        entries.removeAll { $0.id == entry.id }
        entries = Array(([entry] + entries)
            .sorted { $0.completedAt > $1.completedAt }
            .prefix(3))
        persist()
    }

    mutating func prune(_ isPlayable: (DownloadCompletion) -> Bool) -> [DownloadCompletion] {
        let retained = entries.filter(isPlayable)
        if retained != entries {
            entries = retained
            persist()
        }
        return entries
    }

    mutating func clear() {
        entries = []
        try? fileManager.removeItem(at: url)
    }

    private func persist() {
        try? fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// The history behind a lock: downloads finish on background threads while
/// the UI reads the list.
final class DownloadCompletionHistory: @unchecked Sendable {
    private let lock = NSLock()
    private var store: DownloadCompletionHistoryStore

    init(root: URL, fileManager: FileManager = .default) {
        store = DownloadCompletionHistoryStore(root: root, fileManager: fileManager)
    }

    func record(_ entry: DownloadCompletion) { lock.withLock { store.record(entry) } }
    func prune(_ isPlayable: (DownloadCompletion) -> Bool) -> [DownloadCompletion] {
        lock.withLock { store.prune(isPlayable) }
    }
    func clear() { lock.withLock { store.clear() } }
}
