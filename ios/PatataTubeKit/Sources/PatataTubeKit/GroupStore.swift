import Combine
import Foundation

/// The Videos tab's group list, mirrored into UserDefaults.
///
/// **The server owns these** (`GET /api/groups`) so a group added on one device
/// shows up on the others. UserDefaults is only a mirror, kept because the
/// group screen is offline-first by design: it renders from this before (or
/// entirely without) a fetch. Replaces `GroupCoverStore` — the emoji is a field
/// on the group now, not a parallel table keyed by name.
public final class GroupStore: ObservableObject, @unchecked Sendable {
    public static let defaultsKey = "videoGroups"

    @Published public private(set) var groups: [VideoGroup] = []

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([VideoGroup].self, from: data) {
            groups = decoded.sorted { $0.position < $1.position }
        }
    }

    /// Replaces the mirror with what the server has. A group the server no
    /// longer lists disappears here too — that is how a deletion made
    /// elsewhere propagates.
    public func apply(_ remote: [VideoGroup]) {
        for group in remote {
            if let local = self.group(id: group.id), local.rememberPosition != group.rememberPosition {
                DevLog.event(.state, "group remember position replaced by server",
                             ["group_id": "\(group.id)", "local": "\(local.rememberPosition)",
                              "server": "\(group.rememberPosition)"])
            }
        }
        groups = remote.sorted { $0.position < $1.position }
        persist()
    }

    /// Optimistic local flip of one group's "display titles". The server is
    /// still the owner — the caller PATCHes and calls this again to revert if
    /// that fails — but the grid redraws without waiting for the round trip.
    public func setDisplayTitles(id: Int, _ on: Bool) {
        guard let index = groups.firstIndex(where: { $0.id == id }),
              groups[index].displayTitles != on else { return }
        groups[index] = groups[index].withDisplayTitles(on)
        persist()
    }

    /// Optimistic local flip of one group's "remember position", same contract
    /// as `setDisplayTitles`.
    public func setRememberPosition(id: Int, _ on: Bool) {
        guard let index = groups.firstIndex(where: { $0.id == id }),
              groups[index].rememberPosition != on else { return }
        groups[index] = groups[index].withRememberPosition(on)
        persist()
    }

    /// Optimistic local edit of one group's description, same contract as
    /// `setDisplayTitles`: the caller PATCHes and restores the old value if that
    /// fails.
    public func setDescription(id: Int, _ text: String?) {
        guard let index = groups.firstIndex(where: { $0.id == id }),
              groups[index].description != text else { return }
        groups[index] = groups[index].withDescription(text)
        persist()
    }

    /// Local edit of one group's generated icon, same contract as
    /// `setDisplayTitles`.
    public func setIconUrl(id: Int, _ url: String?) {
        guard let index = groups.firstIndex(where: { $0.id == id }),
              groups[index].iconUrl != url else { return }
        groups[index] = groups[index].withIconUrl(url)
        persist()
    }

    /// Optimistic local reorder, same contract as `setDisplayTitles`. Rewrites
    /// `position` along with the array, since the mirror is sorted by it on the
    /// next launch. Follows the server's rule (`db.set_group_order`): a group
    /// missing from `ids` goes after the listed ones. Unknown ids are ignored.
    public func reorder(_ ids: [Int]) {
        let listed = ids.compactMap { group(id: $0) }
        let rest = groups.filter { !ids.contains($0.id) }
        let reordered = (listed + rest).enumerated().map { $1.withPosition($0) }
        guard reordered != groups else { return }
        groups = reordered
        persist()
    }

    /// Moves a group to the place `target` holds now, shifting the ones in
    /// between, or to the end when `target` is nil. Returns the new order to
    /// send to the server, or nil when nothing moved.
    public func move(id: Int, to target: Int?) -> [Int]? {
        var ids = groups.map(\.id)
        guard let last = ids.last,
              let from = ids.firstIndex(of: id),
              let to = ids.firstIndex(of: target ?? last),
              from != to else { return nil }
        ids.remove(at: from)
        ids.insert(id, at: to)
        reorder(ids)
        return ids
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(groups) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    public func group(id: Int) -> VideoGroup? { groups.first { $0.id == id } }

    public func group(named name: String) -> VideoGroup? { groups.first { $0.name == name } }

    /// Whether a video's stored position is offered as a resume point and
    /// survives an idle reset: when its group has "Remember position" on.
    public func remembersPosition(_ video: Video) -> Bool {
        guard let id = video.groupID else { return false }
        return group(id: id)?.rememberPosition ?? false
    }
}
