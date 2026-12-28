import XCTest
@testable import PatataTubeKit

final class GroupStoreTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "GroupStoreTests-\(UUID().uuidString)")!
    }

    private let sample = [
        VideoGroup(id: 1, name: "children", label: "Children", emoji: "🧒", position: 0),
        VideoGroup(id: 2, name: "adults", label: "Adults", emoji: nil, position: 1),
    ]

    func testStartsEmptyWithNoMirror() {
        XCTAssertEqual(GroupStore(defaults: makeDefaults()).groups, [])
    }

    func testApplyPersistsAndRepublishes() {
        let defaults = makeDefaults()
        let store = GroupStore(defaults: defaults)
        store.apply(sample)
        XCTAssertEqual(store.groups.map(\.name), ["children", "adults"])
        XCTAssertEqual(GroupStore(defaults: defaults).groups, sample)
    }

    func testApplySortsByPosition() {
        let store = GroupStore(defaults: makeDefaults())
        store.apply([sample[1], sample[0]])
        XCTAssertEqual(store.groups.map(\.id), [1, 2])
    }

    private func orderedStore(_ defaults: UserDefaults) -> GroupStore {
        let store = GroupStore(defaults: defaults)
        store.apply((1...4).map {
            VideoGroup(id: $0, name: "g\($0)", label: "G\($0)", emoji: "🧒", position: $0 * 10,
                       displayTitles: true, rememberPosition: true, description: "d",
                       unreadCount: 3, iconUrl: "/i.png")
        })
        return store
    }

    func testMoveTakesTheTargetsPlaceInBothDirections() {
        let store = orderedStore(makeDefaults())
        XCTAssertEqual(store.move(id: 1, to: 3), [2, 3, 1, 4])
        XCTAssertEqual(store.move(id: 4, to: 2), [4, 2, 3, 1])
        XCTAssertEqual(store.groups.map(\.id), [4, 2, 3, 1])
        XCTAssertEqual(store.groups.map(\.position), [0, 1, 2, 3])
    }

    func testMoveWithoutATargetGoesToTheEnd() {
        let store = orderedStore(makeDefaults())
        XCTAssertEqual(store.move(id: 2, to: nil), [1, 3, 4, 2])
        XCTAssertNil(store.move(id: 2, to: nil))
    }

    func testMoveIgnoresItselfAndUnknownIDs() {
        let store = orderedStore(makeDefaults())
        XCTAssertNil(store.move(id: 1, to: 1))
        XCTAssertNil(store.move(id: 99, to: 1))
        XCTAssertNil(store.move(id: 1, to: 99))
        XCTAssertEqual(store.groups.map(\.id), [1, 2, 3, 4])
    }

    func testReorderSurvivesTheMirrorAndKeepsTheOtherFields() {
        let defaults = makeDefaults()
        let store = orderedStore(defaults)
        let before = store.group(id: 4)
        store.reorder([4, 3, 2, 1])
        XCTAssertEqual(GroupStore(defaults: defaults).groups.map(\.id), [4, 3, 2, 1])
        XCTAssertEqual(store.group(id: 4), before?.withPosition(0))
    }

    func testReorderKeepsMissingGroupsLastAndIgnoresUnknownIDs() {
        let store = orderedStore(makeDefaults())
        store.reorder([4, 99, 3])
        XCTAssertEqual(store.groups.map(\.id), [4, 3, 1, 2])
    }

    func testApplyDropsGroupsTheServerNoLongerHas() {
        let defaults = makeDefaults()
        let store = GroupStore(defaults: defaults)
        store.apply(sample)
        store.apply([sample[0]])
        XCTAssertEqual(store.groups.map(\.id), [1])
    }

    func testIconUrlSurvivesTheMirrorAndOtherLocalEdits() {
        let defaults = makeDefaults()
        let store = GroupStore(defaults: defaults)
        store.apply(sample)
        store.setIconUrl(id: 1, "/group-icons/abc.png")
        store.setDescription(id: 1, "Kids")
        store.setDisplayTitles(id: 1, true)
        XCTAssertEqual(GroupStore(defaults: defaults).group(id: 1)?.iconUrl, "/group-icons/abc.png")
        store.setIconUrl(id: 1, nil)
        XCTAssertNil(GroupStore(defaults: defaults).group(id: 1)?.iconUrl)
        XCTAssertEqual(store.group(id: 1)?.emoji, "🧒")
    }

    func testMirrorWrittenBeforeIconsDecodesWithoutOne() throws {
        let defaults = makeDefaults()
        let legacy = #"[{"id":1,"name":"children","label":"Children","emoji":"🧒","position":0}]"#
        defaults.set(legacy.data(using: .utf8)!, forKey: GroupStore.defaultsKey)
        let store = GroupStore(defaults: defaults)
        XCTAssertEqual(store.groups.count, 1)
        XCTAssertNil(store.groups[0].iconUrl)
    }

    func testLookupByIDAndName() {
        let store = GroupStore(defaults: makeDefaults())
        store.apply(sample)
        XCTAssertEqual(store.group(id: 2)?.name, "adults")
        XCTAssertEqual(store.group(named: "children")?.id, 1)
        XCTAssertNil(store.group(id: 99))
    }

    func testSetDisplayTitlesUpdatesAndPersistsOneGroup() {
        let defaults = makeDefaults()
        let store = GroupStore(defaults: defaults)
        store.apply(sample)

        store.setDisplayTitles(id: 2, true)

        XCTAssertEqual(store.group(id: 2)?.displayTitles, true)
        XCTAssertEqual(store.group(id: 1)?.displayTitles, false)
        XCTAssertEqual(GroupStore(defaults: defaults).group(id: 2)?.displayTitles, true)
    }

    func testSetDisplayTitlesIgnoresAnUnknownID() {
        let store = GroupStore(defaults: makeDefaults())
        store.apply(sample)
        store.setDisplayTitles(id: 99, true)
        XCTAssertEqual(store.groups, sample)
    }

    /// A mirror written before the field existed decodes with it off.
    func testSetRememberPositionUpdatesAndPersistsOneGroup() {
        let defaults = makeDefaults()
        let store = GroupStore(defaults: defaults)
        store.apply(sample)

        store.setRememberPosition(id: 2, true)

        XCTAssertEqual(store.group(id: 2)?.rememberPosition, true)
        XCTAssertEqual(store.group(id: 1)?.rememberPosition, false)
        XCTAssertEqual(GroupStore(defaults: defaults).group(id: 2)?.rememberPosition, true)
    }

    func testRemembersPositionFollowsTheVideosGroup() {
        let store = GroupStore(defaults: makeDefaults())
        store.apply(sample)
        store.setRememberPosition(id: 2, true)
        func video(groupID: Int?) -> Video {
            Video(id: 1, url: "", title: nil, platform: nil, sourceKey: nil, previewUrl: nil,
                  groupID: groupID, position: nil, status: "done",
                  errorMsg: nil, streamPath: "")
        }

        XCTAssertTrue(store.remembersPosition(video(groupID: 2)))
        XCTAssertFalse(store.remembersPosition(video(groupID: 1)))
        XCTAssertFalse(store.remembersPosition(video(groupID: 99)))
        XCTAssertFalse(store.remembersPosition(video(groupID: nil)))
    }

    func testTheOtherCopyHelpersCarryRememberPositionThrough() {
        let on = sample[0].withRememberPosition(true)
        XCTAssertTrue(on.withDisplayTitles(true).rememberPosition)
        XCTAssertTrue(on.withDescription("x").rememberPosition)
    }

    func testDecodesALegacyMirrorWithoutDisplayTitles() throws {
        let defaults = makeDefaults()
        let legacy = #"[{"id":1,"name":"children","label":"Children","position":0}]"#
        defaults.set(Data(legacy.utf8), forKey: GroupStore.defaultsKey)

        let store = GroupStore(defaults: defaults)

        XCTAssertEqual(store.group(id: 1)?.displayTitles, false)
    }

    func testSetDescriptionUpdatesAndPersists() {
        let defaults = makeDefaults()
        let store = GroupStore(defaults: defaults)
        store.apply(sample)

        store.setDescription(id: 2, "Sleep songs")

        XCTAssertEqual(store.group(id: 2)?.description, "Sleep songs")
        XCTAssertNil(store.group(id: 1)?.description)
        XCTAssertEqual(GroupStore(defaults: defaults).group(id: 2)?.description, "Sleep songs")
        store.setDescription(id: 2, nil)
        XCTAssertNil(store.group(id: 2)?.description)
    }

    func testSetDescriptionKeepsTheOtherFields() {
        let store = GroupStore(defaults: makeDefaults())
        store.apply(sample)
        store.setDisplayTitles(id: 2, true)

        store.setDescription(id: 2, "x")

        XCTAssertEqual(store.group(id: 2)?.displayTitles, true)
        XCTAssertEqual(store.group(id: 2)?.emoji, sample[1].emoji)
    }

    func testDecodesAMirrorWrittenBeforeDescriptionExisted() throws {
        let json = #"{"id":1,"name":"children","label":"Children","position":0}"#
        let group = try JSONDecoder().decode(VideoGroup.self, from: Data(json.utf8))
        XCTAssertNil(group.description)
    }

    func testSurvivesACorruptMirror() {
        let defaults = makeDefaults()
        defaults.set(Data("not json".utf8), forKey: GroupStore.defaultsKey)
        XCTAssertEqual(GroupStore(defaults: defaults).groups, [])
    }

    func testDecodesUnreadCountFromServerPayload() throws {
        let json = #"[{"id":1,"name":"children","label":"Children","emoji":null,"position":0,"display_titles":false,"unread_count":3}]"#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        XCTAssertEqual(try decoder.decode([VideoGroup].self, from: Data(json.utf8)).first?.unreadCount, 3)
    }

    func testMirrorWrittenBeforeUnreadCountExistedDecodesAsZero() throws {
        // A UserDefaults blob from a build that predates the field.
        let json = #"[{"id":1,"name":"children","label":"Children","position":0}]"#
        XCTAssertEqual(try JSONDecoder().decode([VideoGroup].self, from: Data(json.utf8)).first?.unreadCount, 0)
    }

    func testCopyHelpersKeepTheUnreadCount() {
        let g = VideoGroup(id: 1, name: "a", label: "A", emoji: nil, position: 0, unreadCount: 4)
        XCTAssertEqual(g.withDisplayTitles(true).unreadCount, 4)
        XCTAssertEqual(g.withDescription("x").unreadCount, 4)
    }

    func testUnreadCountSurvivesTheUserDefaultsMirror() {
        let defaults = makeDefaults()
        GroupStore(defaults: defaults).apply([VideoGroup(id: 1, name: "a", label: "A", emoji: nil, position: 0, unreadCount: 2)])
        XCTAssertEqual(GroupStore(defaults: defaults).groups.first?.unreadCount, 2)
    }
}
