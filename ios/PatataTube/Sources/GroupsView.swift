// ios/PatataTube/Sources/GroupsView.swift
import SwiftUI
import UniformTypeIdentifiers
import PatataTubeKit

/// Root of the app: one poster card per group (2:3, adaptive 160pt columns).
/// Tapping pushes that group's grid; a long press picks a card up to drop it on
/// another one's place.
///
/// Cards issue no requests: art is the emoji the group mirror holds, and a
/// group without one shows a placeholder tile.
/// Video previews were tried here and removed — `group.emoji` is empty for the
/// first render, so every card flashed the last video's frame before its emoji
/// arrived.
struct GroupsView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var groups: GroupStore

    @State private var saveError: String?
    @State private var editing: EditingGroup?
    @State private var renaming: EditingGroup?
    @State private var describing: EditingGroup?
    @State private var creating = false
    @State private var deleting: EditingGroup?
    @State private var generatingIcon: EditingGroup?
    /// The tile a dragged card is over right now.
    @State private var dropSlot: DropSlot?
    /// The latest order write, the number still unfinished, and the order the
    /// server is known to have. See `move`.
    @State private var orderWrite: Task<Void, Never>?
    @State private var pendingOrderWrites = 0
    @State private var savedOrder: [Int] = []

    private let columns = [GridItem(.adaptive(minimum: 160), spacing: 16)]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 16) {
            ForEach(groups.groups) { group in
                card(for: group).id(group.id)
            }
            createCard
        }
        .padding()
        .task {
            // Groups are server-owned; the mirror is what's on screen until
            // this lands (and all there is, offline).
            if let remote = try? await model.api.groups() {
                groups.apply(remote)
            }
        }
        .sheet(item: $editing) { item in
            CoverPickerView(group: item.group, current: item.group.emoji) { text in
                save(text, for: item.group)
                editing = nil
            }
        }
        .sheet(item: $generatingIcon) { item in
            PixelIconGeneratorView(group: item.group) { icon in
                setIcon(icon.icon, url: icon.iconUrl, for: item.group)
                generatingIcon = nil
            }
        }
        .sheet(item: $renaming) { item in
            RenameGroupView(group: item.group) { label in
                rename(label, for: item.group)
                renaming = nil
            }
        }
        .sheet(item: $describing) { item in
            DescriptionGroupView(group: item.group) { text in
                describe(text, for: item.group)
                describing = nil
            }
        }
        .sheet(isPresented: $creating) {
            CreateGroupView { label, emoji in
                create(label: label, emoji: emoji)
                creating = false
            }
        }
        .confirmationDialog(
            "Delete \(deleting?.group.label ?? "group")?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { item in
            Button("Delete Group", role: .destructive) { delete(item.group) }
        } message: { _ in
            Text("Its videos move to the inbox.")
        }
        .alert("Couldn't save", isPresented: .constant(saveError != nil)) {
            Button("OK") { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
    }

    /// Optimistic, like `VideoStore`'s group write: the card changes at once
    /// and the write follows. A failed write reverts rather than leaving this
    /// device showing a cover the others will never see.
    private func save(_ text: String?, for group: VideoGroup) {
        let emoji = Self.firstEmoji(in: text ?? "")
        let previous = groups.groups
        groups.apply(groups.groups.map {
            $0.id == group.id
                ? VideoGroup(id: $0.id, name: $0.name, label: $0.label, emoji: emoji,
                             position: $0.position, displayTitles: $0.displayTitles, rememberPosition: $0.rememberPosition,
                             description: $0.description, unreadCount: $0.unreadCount,
                             iconUrl: $0.iconUrl)
                : $0
        })
        Task {
            do {
                _ = try await model.api.updateGroup(id: group.id, label: nil, emoji: emoji)
            } catch {
                groups.apply(previous)
                saveError = error.localizedDescription
            }
        }
    }

    /// Optimistic like `save`: label changes on screen first, write follows,
    /// a failed write reverts.
    private func rename(_ label: String, for group: VideoGroup) {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != group.label else { return }
        let previous = groups.groups
        groups.apply(groups.groups.map {
            $0.id == group.id
                ? VideoGroup(id: $0.id, name: $0.name, label: trimmed, emoji: $0.emoji,
                             position: $0.position, displayTitles: $0.displayTitles, rememberPosition: $0.rememberPosition,
                             description: $0.description, unreadCount: $0.unreadCount,
                             iconUrl: $0.iconUrl)
                : $0
        })
        Task {
            do {
                // `emoji: nil` always serializes to a clearing `null` in the
                // request body (see APIClient.updateGroup) — pass the current
                // value back so renaming doesn't wipe the cover.
                _ = try await model.api.updateGroup(id: group.id, label: trimmed, emoji: group.emoji)
            } catch {
                groups.apply(previous)
                saveError = error.localizedDescription
            }
        }
    }

    /// Optimistic like `save` and `rename`. Goes through its own PATCH so the
    /// cover is untouched; blank clears the description.
    private func describe(_ text: String, for group: VideoGroup) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let new: String? = trimmed.isEmpty ? nil : trimmed
        guard new != group.description else { return }
        let previous = group.description
        groups.setDescription(id: group.id, new)
        Task {
            do {
                _ = try await model.api.setGroupDescription(id: group.id, new)
            } catch {
                groups.setDescription(id: group.id, previous)
                saveError = error.localizedDescription
            }
        }
    }

    /// Optimistic like `describe`: the card switches at once, a failed PUT
    /// puts the previous cover back. `icon` nil removes the generated icon,
    /// which brings the emoji back.
    private func setIcon(_ icon: String?, url: String?, for group: VideoGroup) {
        let previous = group.iconUrl
        groups.setIconUrl(id: group.id, url)
        Task {
            do {
                _ = try await model.api.setGroupIcon(id: group.id, icon: icon)
            } catch {
                groups.setIconUrl(id: group.id, previous)
                saveError = error.localizedDescription
            }
        }
    }

    /// Optimistic like `save`: the cards move at once, a failed write puts them
    /// back. `target` nil means the end of the list.
    ///
    /// Each write carries the whole order, so quick drags are sent one after
    /// another: in parallel, an older order could land last and win. Only when
    /// the last one is done does the screen settle on what the server has,
    /// so an earlier failure doesn't undo a later drag.
    private func move(_ id: Int, to target: Int?) -> Bool {
        let before = groups.groups.map(\.id)
        let moved = withAnimation { groups.move(id: id, to: target) }
        guard let ids = moved else { return false }
        if pendingOrderWrites == 0 { savedOrder = before }
        pendingOrderWrites += 1
        let earlier = orderWrite
        orderWrite = Task {
            await earlier?.value
            var failed = false
            do {
                savedOrder = try await model.api.setGroupOrder(ids).map(\.id)
            } catch {
                failed = true
                saveError = error.localizedDescription
            }
            pendingOrderWrites -= 1
            guard pendingOrderWrites == 0 else { return }
            withAnimation { groups.reorder(savedOrder) }
            // The server refuses an order naming a group deleted on another
            // device; without a fresh list every further drag would fail too.
            if failed, let remote = try? await model.api.groups(), pendingOrderWrites == 0 {
                groups.apply(remote)
            }
        }
        return true
    }

    /// A group is server-owned, so this one isn't optimistic: there is no id to
    /// mirror until the POST answers with the row. On success the whole list is
    /// re-fetched rather than appended locally, so `position` matches what the
    /// other devices will see.
    private func create(label: String, emoji: String?) {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Task {
            do {
                _ = try await model.api.createGroup(
                    name: Self.slug(for: trimmed), label: trimmed,
                    emoji: Self.firstEmoji(in: emoji ?? "")
                )
                if let remote = try? await model.api.groups() {
                    groups.apply(remote)
                }
            } catch {
                saveError = error.localizedDescription
            }
        }
    }

    /// Not optimistic, like `create`: the server moves the videos to the inbox,
    /// so the list is re-fetched afterwards to pick up the inbox's new badge
    /// count along with the missing card.
    private func delete(_ group: VideoGroup) {
        Task {
            do {
                try await model.api.deleteGroup(id: group.id)
                if let remote = try? await model.api.groups() {
                    groups.apply(remote)
                }
            } catch {
                saveError = error.localizedDescription
            }
        }
    }

    /// The `name` the server keys the group by, derived from what the user
    /// typed: lowercase, runs of anything non-alphanumeric collapsed to a
    /// single "-". A collision is the server's 400 to report, not something to
    /// paper over here with a suffix the user never asked for.
    static func slug(for label: String) -> String {
        let mapped = label.lowercased().map { ch -> Character in
            ch.isLetter || ch.isNumber ? ch : "-"
        }
        return String(mapped)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
    }

    /// One grapheme cluster, so flags, skin-tone modifiers and ZWJ families
    /// (👩‍👩‍👧) each count as a single emoji rather than their parts. Moved here
    /// from the deleted GroupCoverStore.
    static func firstEmoji(in text: String) -> String? {
        text.first(where: { char in
            char.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.properties.isEmoji && $0.value > 0x238C }
        }).map(String.init)
    }

    @ViewBuilder
    private func card(for group: VideoGroup) -> some View {
        // The menu is a sibling of the link, not a child: a Button nested
        // inside a NavigationLink's label is swallowed by the link's tap.
        VStack(alignment: .leading, spacing: 6) {
            NavigationLink(value: Route.group(id: group.id)) {
                Rectangle().fill(.clear)
                    .aspectRatio(2.0/3.0, contentMode: .fit)
                    .overlay { artwork(for: group) }
                    .background(.secondary.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .bottomTrailing) {
                        UnreadBadge(count: group.unreadCount).padding(8)
                    }
            }
            .buttonStyle(.plain)
            .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 8))
            // On the link, not the whole card, so a long press on the menu
            // stays the menu's.
            .draggable(GroupDragItem(groupID: group.id))
            .overlay { dropHighlight(.group(group.id)) }
            .overlay(alignment: .topTrailing) {
                // The corner belongs to the menu alone. Color.clear with a
                // content shape is hit-testable, so it swallows the taps that
                // land near the button but miss its circle — without it those
                // fall through to the link underneath and open the group,
                // which is exactly the misfire this guards against.
                Color.clear
                    .frame(width: 64, height: 64)
                    .contentShape(Rectangle())
                    .overlay(alignment: .topTrailing) { menu(for: group) }
            }
            Text(group.label)
                .font(.subheadline).lineLimit(1)
        }
        .dropDestination(for: GroupDragItem.self) { items, _ in
            guard let item = items.first else { return false }
            return move(item.groupID, to: group.id)
        } isTargeted: { setTargeted($0, .group(group.id)) }
    }

    /// Outlines the tile whose place the dragged card would take.
    @ViewBuilder
    private func dropHighlight(_ slot: DropSlot) -> some View {
        if dropSlot == slot {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.accentColor, lineWidth: 4)
                .allowsHitTesting(false)
        }
    }

    /// Entering one tile can be reported before leaving the previous one, so
    /// leaving only clears its own slot.
    private func setTargeted(_ targeted: Bool, _ slot: DropSlot) {
        if targeted {
            dropSlot = slot
        } else if dropSlot == slot {
            dropSlot = nil
        }
    }

    /// Last tile in the grid, shaped like the group cards so the row stays
    /// even. A toolbar button was the alternative; this sits where the user is
    /// already looking when they notice the group they want is missing.
    /// It can't be dragged; a card dropped on it goes to the end of the list.
    private var createCard: some View {
        Button { creating = true } label: {
            VStack(alignment: .leading, spacing: 6) {
                Rectangle().fill(.clear)
                    .aspectRatio(2.0/3.0, contentMode: .fit)
                    .overlay {
                        Image(systemName: "plus")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(
                                .secondary.opacity(0.5),
                                style: StrokeStyle(lineWidth: 2, dash: [6, 5])
                            )
                    }
                    .overlay { dropHighlight(.end) }
                Text("New Group")
                    .font(.subheadline).lineLimit(1)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .dropDestination(for: GroupDragItem.self) { items, _ in
            guard let item = items.first else { return false }
            return move(item.groupID, to: nil)
        } isTargeted: { setTargeted($0, .end) }
    }

    private func menu(for group: VideoGroup) -> some View {
        Menu {
            Button("Rename") { renaming = EditingGroup(group: group) }
            Button("Edit description") { describing = EditingGroup(group: group) }
            Button("Generate pixel icon…") { generatingIcon = EditingGroup(group: group) }
            Button("Choose emoji cover") { editing = EditingGroup(group: group) }
            if group.iconUrl != nil {
                Button("Remove pixel icon", role: .destructive) {
                    setIcon(nil, url: nil, for: group)
                }
            } else if group.emoji != nil {
                Button("Remove cover", role: .destructive) { save(nil, for: group) }
            }
            // The inbox is where a deleted group's videos go; the server
            // refuses to delete it, so don't offer to.
            if group.name != "inbox" {
                Divider()
                Button("Delete group", role: .destructive) {
                    deleting = EditingGroup(group: group)
                }
            }
        } label: {
            // 44pt circle: Apple's minimum touch target, and the whole circle
            // is the hit shape — the old version was a headline glyph with 6pt
            // of padding, roughly half that.
            Image(systemName: "ellipsis")
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.5), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .padding(6)
    }

    /// A generated pixel icon wins over the emoji; the emoji (or the empty
    /// placeholder) shows while the icon loads and if it can't be loaded.
    @ViewBuilder
    private func artwork(for group: VideoGroup) -> some View {
        if let iconUrl = group.iconUrl {
            GeometryReader { geo in
                // 80% of the tile's width: the 64px art lands at 2-3pt per
                // pixel on a 160-250pt card.
                PixelIconView(path: iconUrl) { emojiArtwork(group.emoji) }
                    .frame(width: geo.size.width * 0.8)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        } else {
            emojiArtwork(group.emoji)
        }
    }

    @ViewBuilder
    private func emojiArtwork(_ emoji: String?) -> some View {
        if let emoji {
            // Scales with the tile: the emoji is the art, not a badge on it.
            GeometryReader { geo in
                Text(emoji)
                    .font(.system(size: geo.size.width * 0.55))
                    .minimumScaleFactor(0.2)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        } else {
            // No spinner: nothing is loading, there is simply no cover set.
            Color.clear.overlay(
                Image(systemName: "rectangle.stack")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            )
        }
    }
}

/// The "choose cover" sheet: one free-text field the user is expected to type a
/// single emoji into. Anything else is handled by `GroupsView` (first emoji
/// wins, no emoji clears), so the field never rejects input outright.
private struct CoverPickerView: View {
    let group: VideoGroup
    let current: String?
    let onSave: (String?) -> Void

    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    // The current cover has to be in the field *before* it takes first
    // responder, or there is nothing for the select-all to highlight. An
    // `onAppear` assignment lands too late for that.
    init(group: VideoGroup, current: String?, onSave: @escaping (String?) -> Void) {
        self.group = group
        self.current = current
        self.onSave = onSave
        _text = State(initialValue: current ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // The field only ever wants an emoji, so it opens on the
                    // emoji keyboard instead of making the user find the globe.
                    EmojiTextField(
                        placeholder: "Emoji",
                        text: $text,
                        font: .systemFont(ofSize: 48),
                        alignment: .center,
                        onSubmit: { onSave(text) }
                    )
                    .frame(height: 60)
                } footer: {
                    Text("One emoji, shown enlarged as this group's cover.")
                }
                if let preview = GroupsView.firstEmoji(in: text) {
                    Section("Preview") {
                        Text(preview)
                            .font(.system(size: 96))
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle(group.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(text) }
                }
            }
        }
    }
}

/// The "new group" sheet: a name plus an optional cover emoji, both of which
/// the server takes in one POST. The `name` it is keyed by is derived from the
/// label (`GroupsView.slug`) rather than asked for — two fields for one concept
/// is a form nobody fills in twice the same way.
private struct CreateGroupView: View {
    let onCreate: (String, String?) -> Void

    @State private var label = ""
    @State private var emoji = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private var trimmed: String { label.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $label)
                        .focused($focused)
                        .onSubmit(create)
                } footer: {
                    if !trimmed.isEmpty {
                        Text(verbatim: GroupsView.slug(for: trimmed))
                            .font(.footnote.monospaced())
                    }
                }
                Section {
                    EmojiTextField(
                        placeholder: "Emoji",
                        text: $emoji,
                        font: .systemFont(ofSize: 48),
                        alignment: .center,
                        onSubmit: create
                    )
                    .frame(height: 60)
                } footer: {
                    Text("Optional. One emoji, shown enlarged as this group's cover.")
                }
            }
            .navigationTitle("New Group")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create", action: create)
                        .disabled(trimmed.isEmpty)
                }
            }
        }
        .onAppear { focused = true }
    }

    private func create() {
        guard !trimmed.isEmpty else { return }
        onCreate(trimmed, emoji.isEmpty ? nil : emoji)
    }
}

/// Rename sheet, mirrors `CoverPickerView`'s shape.
private struct RenameGroupView: View {
    let group: VideoGroup
    let onSave: (String) -> Void

    @State private var text: String = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $text)
                    .focused($focused)
                    .onSubmit(save)
            }
            .navigationTitle("Rename Group")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .onAppear {
            text = group.label
            focused = true
        }
    }

    private func save() {
        onSave(text)
    }
}

/// Description sheet, mirrors `RenameGroupView`. Multi-line: it is a sentence or
/// two telling the server's classifier what belongs in the group.
private struct DescriptionGroupView: View {
    let group: VideoGroup
    let onSave: (String) -> Void

    @State private var text: String = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Description", text: $text, axis: .vertical)
                        .lineLimit(4...10)
                        .focused($focused)
                } footer: {
                    Text("Tells the server what belongs in this group when it files a new upload. Leave empty to use the name.")
                }
            }
            .navigationTitle("Group Description")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(text) }
                }
            }
        }
        .onAppear {
            text = group.description ?? ""
            focused = true
        }
    }
}

/// What a card carries while it is dragged. Its own type rather than a bare
/// string, so text dragged in from another app is never taken for a group.
private struct GroupDragItem: Codable, Transferable {
    let groupID: Int

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

/// Where a dragged card can land: on a group's place, or at the end.
private enum DropSlot: Equatable {
    case group(Int)
    case end
}

/// `sheet(item:)` needs an Identifiable, and conforming `String` itself would
/// leak that conformance app-wide.
private struct EditingGroup: Identifiable {
    let group: VideoGroup

    var id: Int { group.id }
}
