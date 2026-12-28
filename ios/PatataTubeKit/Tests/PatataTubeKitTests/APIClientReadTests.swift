import Testing
import Foundation
@testable import PatataTubeKit

private func makeClient(token: String? = "tok") -> APIClient {
    let store = InMemoryCredentialStore(baseURL: URL(string: "https://srv.test")!, token: token)
    return APIClient(store: store, session: mockSession())
}

// All API client tests share MockURLProtocol.handler (a global static), so the entire
// parent suite is serialized to prevent cross-suite interference.
@Suite(.serialized)
struct APIClientTests {

    // MARK: - Read tests

    struct ReadTests {
        @Test func fetchesVideos() async throws {
            MockURLProtocol.handler = { req in
                #expect(req.url?.path == "/api/videos")
                let body = """
                [{"id":1,"url":"u","title":"t","platform":"youtube","source_key":"k",
                  "preview_url":"p","group_id":1,"position":1,
                  "status":"completed","error_msg":null,"stream_path":"/videos/1/stream"}]
                """.data(using: .utf8)!
                return (jsonResponse(req.url!), body)
            }
            let videos = try await makeClient().videos(feed: .all)
            #expect(videos.count == 1)
            #expect(videos[0].previewUrl == "p")
        }

        @Test func videosSendsTheGroupIDQuery() async throws {
            MockURLProtocol.handler = { req in
                #expect(req.url?.query == "group_id=3")
                return (jsonResponse(req.url!), "[]".data(using: .utf8)!)
            }
            let videos = try await makeClient().videos(feed: .group(id: 3))
            #expect(videos.isEmpty)
        }

        @Test func videosSendsNoQueryForAll() async throws {
            MockURLProtocol.handler = { req in
                #expect(req.url?.query == nil)
                return (jsonResponse(req.url!), "[]".data(using: .utf8)!)
            }
            _ = try await makeClient().videos(feed: .all)
        }

        @Test func groupsDecodesAndSortsByPosition() async throws {
            MockURLProtocol.handler = { req in
                let body = #"{"groups":[{"id":2,"name":"adults","label":"Adults","emoji":null,"position":1},{"id":1,"name":"children","label":"Children","emoji":"🧒","position":0}]}"#.data(using: .utf8)!
                return (jsonResponse(req.url!), body)
            }
            let groups = try await makeClient().groups()
            #expect(groups.map(\.name) == ["children", "adults"])
            #expect(groups[0].emoji == "🧒")
        }

        @Test func groupsDecodesDisplayTitles() async throws {
            MockURLProtocol.handler = { req in
                let body = #"{"groups":[{"id":1,"name":"children","label":"Children","emoji":null,"position":0,"display_titles":true}]}"#.data(using: .utf8)!
                return (jsonResponse(req.url!), body)
            }
            #expect(try await makeClient().groups()[0].displayTitles)
        }

        /// A server that predates the column — and the UserDefaults mirror
        /// written by an older build — both omit the key.
        @Test func groupsDefaultDisplayTitlesToOffWhenTheKeyIsMissing() async throws {
            MockURLProtocol.handler = { req in
                let body = #"{"groups":[{"id":1,"name":"children","label":"Children","emoji":null,"position":0}]}"#.data(using: .utf8)!
                return (jsonResponse(req.url!), body)
            }
            #expect(try await makeClient().groups()[0].displayTitles == false)
        }

        @Test func groupsDoesNotRequireOrSendAToken() async throws {
            MockURLProtocol.handler = { req in
                #expect(req.url?.path == "/api/groups")
                #expect(req.value(forHTTPHeaderField: "Authorization") == nil)
                return (jsonResponse(req.url!), #"{"groups":[]}"#.data(using: .utf8)!)
            }

            #expect(try await makeClient(token: nil).groups().isEmpty)
        }

        @Test func ignoresALegacyHlsPathField() async throws {
            MockURLProtocol.handler = { req in
                let body = """
                [{"id":1,"url":"u","title":"t","platform":null,"source_key":null,
                  "preview_url":null,"group_id":1,"position":1,
                  "status":"done","error_msg":null,"stream_path":"/videos/1/stream",
                  "hls_path":"/videos/1/hls/master.m3u8"}]
                """.data(using: .utf8)!
                return (jsonResponse(req.url!), body)
            }
            let videos = try await makeClient().videos(feed: .all)
            // A 2.8-era server still sends hls_path; decoding ignores it.
            #expect(videos.count == 1)
            #expect(videos[0].streamPath == "/videos/1/stream")
        }

        @Test func throwsOnBadStatus() async {
            MockURLProtocol.handler = { req in (jsonResponse(req.url!, status: 500), Data()) }
            await #expect(throws: APIError.badStatus(500)) {
                _ = try await makeClient().videos(feed: .all)
            }
        }

        @Test func throwsWhenBaseURLMissing() async {
            let store = InMemoryCredentialStore(baseURL: nil, token: "t")
            let client = APIClient(store: store, session: mockSession())
            await #expect(throws: APIError.notConfigured) {
                _ = try await client.videos(feed: .all)
            }
        }
    }

    // MARK: - Write tests

    struct WriteTests {
        @Test func updateGroupSendsAnExplicitNullToClearTheEmoji() async throws {
            MockURLProtocol.handler = { req in
                let json = try JSONSerialization.jsonObject(with: req.httpBodyData()) as! [String: Any]
                #expect(json.keys.contains("emoji"))
                #expect(json["emoji"] is NSNull)
                return (jsonResponse(req.url!), #"{"id":1,"name":"children","label":"Children","emoji":null,"position":0}"#.data(using: .utf8)!)
            }
            _ = try await makeClient().updateGroup(id: 1, label: nil, emoji: nil)
        }

        /// Must not go through `updateGroup`, which always sends `emoji` and
        /// would clear a group's cover as a side effect of this toggle.
        @Test func setDisplayTitlesSendsThatFieldAlone() async throws {
            MockURLProtocol.handler = { req in
                #expect(req.url?.path == "/api/groups/1")
                #expect(req.httpMethod == "PATCH")
                let json = try JSONSerialization.jsonObject(with: req.httpBodyData()) as! [String: Any]
                #expect(Array(json.keys) == ["display_titles"])
                #expect(json["display_titles"] as? Bool == true)
                return (jsonResponse(req.url!), #"{"id":1,"name":"children","label":"Children","emoji":"🧒","position":0,"display_titles":true}"#.data(using: .utf8)!)
            }
            let group = try await makeClient().setGroupDisplayTitles(id: 1, true)
            #expect(group.displayTitles)
            #expect(group.emoji == "🧒")
        }

        /// Same constraint as the display-titles toggle: it must not ride on
        /// `updateGroup`, which always sends `emoji`.
        @Test func setGroupDescriptionSendsThatFieldAlone() async throws {
            MockURLProtocol.handler = { req in
                #expect(req.url?.path == "/api/groups/1")
                #expect(req.httpMethod == "PATCH")
                let json = try JSONSerialization.jsonObject(with: req.httpBodyData()) as! [String: Any]
                #expect(Array(json.keys) == ["description"])
                #expect(json["description"] as? String == "Kids songs")
                return (jsonResponse(req.url!), #"{"id":1,"name":"children","label":"Children","emoji":"🧒","position":0,"display_titles":false,"description":"Kids songs"}"#.data(using: .utf8)!)
            }
            let group = try await makeClient().setGroupDescription(id: 1, "  Kids songs  ")
            #expect(group.description == "Kids songs")
            #expect(group.emoji == "🧒")
        }

        @Test func setGroupDescriptionSendsNullToClearIt() async throws {
            MockURLProtocol.handler = { req in
                let json = try JSONSerialization.jsonObject(with: req.httpBodyData()) as! [String: Any]
                #expect(json["description"] is NSNull)
                return (jsonResponse(req.url!), #"{"id":1,"name":"children","label":"Children","emoji":null,"position":0,"display_titles":false,"description":null}"#.data(using: .utf8)!)
            }
            let group = try await makeClient().setGroupDescription(id: 1, "   ")
            #expect(group.description == nil)
        }

        @Test func groupsDecodesTheIconUrl() async throws {
            MockURLProtocol.handler = { req in
                let body = #"{"groups":[{"id":1,"name":"children","label":"Children","emoji":"🧒","position":0,"icon_url":"/group-icons/abc.png"}]}"#.data(using: .utf8)!
                return (jsonResponse(req.url!), body)
            }
            #expect(try await makeClient().groups()[0].iconUrl == "/group-icons/abc.png")
        }

        @Test func generateIconSendsThePromptWithALongTimeout() async throws {
            MockURLProtocol.handler = { req in
                #expect(req.url?.path == "/api/icons/generate")
                #expect(req.httpMethod == "POST")
                #expect(req.timeoutInterval == APIClient.iconGenerationTimeout)
                let json = try JSONSerialization.jsonObject(with: req.httpBodyData()) as! [String: Any]
                #expect(json["prompt"] as? String == "sleepy cat")
                return (jsonResponse(req.url!), #"{"icon":"abc","icon_url":"/group-icons/abc.png"}"#.data(using: .utf8)!)
            }
            let icon = try await makeClient().generateIcon(prompt: "sleepy cat")
            #expect(icon == GeneratedIcon(icon: "abc", iconUrl: "/group-icons/abc.png"))
        }

        @Test func setGroupIconSendsNullToGoBackToTheEmoji() async throws {
            MockURLProtocol.handler = { req in
                #expect(req.url?.path == "/api/groups/1/icon")
                #expect(req.httpMethod == "PUT")
                let json = try JSONSerialization.jsonObject(with: req.httpBodyData()) as! [String: Any]
                #expect(json["icon"] is NSNull)
                return (jsonResponse(req.url!), #"{"id":1,"name":"children","label":"Children","emoji":"🧒","position":0,"icon_url":null}"#.data(using: .utf8)!)
            }
            let group = try await makeClient().setGroupIcon(id: 1, icon: nil)
            #expect(group.iconUrl == nil)
            #expect(group.emoji == "🧒")
        }

        @Test func setGroupOrderPutsTheIdsAndReturnsTheSavedOrder() async throws {
            MockURLProtocol.handler = { req in
                #expect(req.url?.path == "/api/groups/order")
                #expect(req.httpMethod == "PUT")
                #expect(req.value(forHTTPHeaderField: "Authorization") != nil)
                let json = try JSONSerialization.jsonObject(with: req.httpBodyData()) as! [String: Any]
                #expect(json["ids"] as? [Int] == [2, 1])
                return (jsonResponse(req.url!), #"{"groups":[{"id":2,"name":"b","label":"B","emoji":null,"position":0},{"id":1,"name":"a","label":"A","emoji":null,"position":1}]}"#.data(using: .utf8)!)
            }
            #expect(try await makeClient().setGroupOrder([2, 1]).map(\.id) == [2, 1])
        }

        @Test func uploadReturnsNewId() async throws {
            MockURLProtocol.handler = { req in
                #expect(req.url?.path == "/upload")
                let json = try JSONSerialization.jsonObject(with: req.httpBodyData()) as! [String: Any]
                #expect(json["url"] as? String == "https://youtu.be/xyz")
                #expect(json["group_id"] as? Int == 3)
                return (jsonResponse(req.url!, status: 202), #"{"id":42,"status":"queued"}"#.data(using: .utf8)!)
            }
            let id = try await makeClient().upload(url: "https://youtu.be/xyz", groupID: 3)
            #expect(id == 42)
        }

        @Test func writeThrowsWithoutToken() async {
            await #expect(throws: APIError.notConfigured) {
                _ = try await makeClient(token: nil).setGroup(id: 1, groupID: 1)
            }
        }
    }
}
