import Foundation
import Testing
@testable import Raft

struct ArtifactsCoreTests {
    private let appHosts: Set<String> = ["app.raft.build", "raft.acme.dev"]

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try RaftJSON.decode(T.self, from: Data(json.utf8))
    }

    // MARK: - Base58 Short ID Decoding

    @Test func base58ShortIdDecodingValidAndInvalid() {
        #expect(ArtifactLinks.decodeShortId("1111111111111111111111") == "pt_00000000-0000-0000-0000-000000000000")
        #expect(ArtifactLinks.decodeShortId("1111111111111111111112") == "pt_00000000-0000-0000-0000-000000000001")
        #expect(ArtifactLinks.decodeShortId("1111111111111111111121") == "pt_00000000-0000-0000-0000-00000000003a")
        #expect(ArtifactLinks.decodeShortId("111111111111111111112z") == "pt_00000000-0000-0000-0000-000000000073")

        // Overflow > 2^128 - 1 rejected
        #expect(ArtifactLinks.decodeShortId("zzzzzzzzzzzzzzzzzzzzzz") == nil)

        // Wrong lengths
        #expect(ArtifactLinks.decodeShortId("111111111111111111111") == nil)
        #expect(ArtifactLinks.decodeShortId("11111111111111111111111") == nil)

        // Non-Base58 characters (0, O, I, l)
        #expect(ArtifactLinks.decodeShortId("1111111111111111111110") == nil)
        #expect(ArtifactLinks.decodeShortId("111111111111111111111O") == nil)
        #expect(ArtifactLinks.decodeShortId("111111111111111111111I") == nil)
        #expect(ArtifactLinks.decodeShortId("111111111111111111111l") == nil)
    }

    // MARK: - URL Parsing

    @Test func parseTargetSupportsContentOriginPublicAndAppHosts() {
        // Content origin
        let content = ArtifactLinks.parseTarget(
            "https://a-pt-12345678-9abc-def0-1234-56789abcdef0.raftusercontent.com/index.html",
            appHosts: appHosts
        )
        #expect(content == ArtifactLinkTarget(
            id: "pt_12345678-9abc-def0-1234-56789abcdef0",
            canonicalId: "pt_12345678-9abc-def0-1234-56789abcdef0",
            version: nil
        ))

        // Other raftusercontent.com hosts rejected
        #expect(ArtifactLinks.parseTarget("https://raftusercontent.com/artifacts/pt_abc", appHosts: appHosts) == nil)
        #expect(ArtifactLinks.parseTarget("https://evil.raftusercontent.com/artifacts/pt_abc", appHosts: appHosts) == nil)
        #expect(ArtifactLinks.parseTarget("https://a-pt-not-a-uuid.raftusercontent.com/", appHosts: appHosts) == nil)

        // Public host artifacts.raft.build
        let pub = ArtifactLinks.parseTarget("https://artifacts.raft.build/pt_abc-123/v/3", appHosts: appHosts)
        #expect(pub == ArtifactLinkTarget(id: "pt_abc-123", canonicalId: "pt_abc-123", version: 3))
        #expect(pub?.ref == ArtifactSummaryRef(id: "pt_abc-123", version: 3))
        #expect(pub?.ref.cacheKey == "pt_abc-123;version=3")

        // Short Base58 ID on public host
        let pubShort = ArtifactLinks.parseTarget("https://artifacts.raft.build/1111111111111111111112", appHosts: appHosts)
        #expect(pubShort == ArtifactLinkTarget(
            id: "1111111111111111111112",
            canonicalId: "pt_00000000-0000-0000-0000-000000000001",
            version: nil
        ))
        #expect(pubShort?.ref.cacheKey == "pt_00000000-0000-0000-0000-000000000001")

        // App host /artifacts/<id>[/v/<n>]
        let appDirect = ArtifactLinks.parseTarget("https://app.raft.build/artifacts/pt_abc123/v/4", appHosts: appHosts)
        #expect(appDirect == ArtifactLinkTarget(id: "pt_abc123", canonicalId: "pt_abc123", version: 4))

        // App host /s/<server>/artifacts/<id>[/v/<n>]
        let appScoped = ArtifactLinks.parseTarget("https://raft.acme.dev/s/srv_1/artifacts/pt_xyz/v/12", appHosts: appHosts)
        #expect(appScoped == ArtifactLinkTarget(id: "pt_xyz", canonicalId: "pt_xyz", version: 12))

        // Invalid versions rejected
        #expect(ArtifactLinks.parseTarget("https://app.raft.build/artifacts/pt_abc123/v/abc", appHosts: appHosts) == nil)
        #expect(ArtifactLinks.parseTarget("https://app.raft.build/artifacts/pt_abc123/v/0", appHosts: appHosts) == nil)
        #expect(ArtifactLinks.parseTarget("https://app.raft.build/artifacts/pt_abc123/v/", appHosts: appHosts) == nil)
        #expect(ArtifactLinks.parseTarget("https://app.raft.build/artifacts/pt_abc123/v/1234567890", appHosts: appHosts) == nil)

        // Whitespace, backslash, bracket, non-http rejected
        #expect(ArtifactLinks.parseTarget("https://app.raft.build/artifacts/pt_abc 123", appHosts: appHosts) == nil)
        #expect(ArtifactLinks.parseTarget("https://app.raft.build/artifacts/pt_abc\\123", appHosts: appHosts) == nil)
        #expect(ArtifactLinks.parseTarget("https://app.raft.build/artifacts/pt_abc[1]", appHosts: appHosts) == nil)
        #expect(ArtifactLinks.parseTarget("ftp://app.raft.build/artifacts/pt_abc123", appHosts: appHosts) == nil)
        #expect(ArtifactLinks.parseTarget("https://unknown.example.com/artifacts/pt_abc123", appHosts: appHosts) == nil)
    }

    @Test func parseOpenAddressAndExtractTargets() {
        let opened = ArtifactLinks.parseOpenAddress(
            "https://app.raft.build/s/srv_1/artifacts?artifact=pt_abc123&version=2",
            appHosts: appHosts
        )
        #expect(opened == ArtifactLinkTarget(id: "pt_abc123", canonicalId: "pt_abc123", version: 2))

        // Rejects public host, content domain, and invalid version
        #expect(ArtifactLinks.parseOpenAddress("https://artifacts.raft.build/s/srv_1/artifacts?artifact=pt_abc123", appHosts: appHosts) == nil)
        #expect(ArtifactLinks.parseOpenAddress("https://a-pt-12345678-9abc-def0-1234-56789abcdef0.raftusercontent.com/s/srv_1/artifacts?artifact=pt_abc123", appHosts: appHosts) == nil)
        #expect(ArtifactLinks.parseOpenAddress("https://app.raft.build/s/srv_1/artifacts?artifact=pt_abc123&version=bad", appHosts: appHosts) == nil)

        // Extract & deduplicate preserving order
        let text = """
        Check [report](https://app.raft.build/artifacts/pt_one/v/2) and also
        https://artifacts.raft.build/pt_one/v/2, then https://app.raft.build/s/srv/artifacts?artifact=pt_two.
        """
        let extracted = ArtifactLinks.extractTargets(from: text, appHosts: appHosts, limit: 10)
        #expect(extracted.map(\.ref) == [
            ArtifactSummaryRef(id: "pt_one", version: 2),
            ArtifactSummaryRef(id: "pt_two", version: nil),
        ])
    }

    // MARK: - Viewer URLs & Host Hash Protocol

    @Test func canonicalAndEmbeddedViewerURLs() throws {
        let base = try #require(URL(string: "https://app.raft.build"))
        let canonical = ArtifactLinks.canonicalWebURL(webBaseURL: base, id: "pt_abc", version: 3)
        #expect(canonical.absoluteString == "https://app.raft.build/artifacts/pt_abc/v/3")

        let target = ArtifactLinkTarget(id: "pt_abc", canonicalId: "pt_abc", version: 3)
        let embedded = ArtifactLinks.embeddedViewerURL(
            webBaseURL: base,
            target: target,
            hostConversationId: "ch_1",
            lang: "en-US",
            panel: .comments,
            commentId: "cm_9",
            hostDesktop: true
        )
        let items = try #require(URLComponents(url: embedded, resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(query["embed"] == "raft-settings-v1")
        #expect(query["shell"] == "host")
        #expect(query["back"] == "host")
        #expect(query["hostMenu"] == "desktop-mode,copy-link,share-link")
        #expect(query["hostOpen"] == "message")
        #expect(query["hostConversation"] == "ch_1")
        #expect(query["lang"] == "en-US")
        #expect(query["panel"] == "comments")
        #expect(query["comment"] == "cm_9")
        #expect(query["hostDesktop"] == "on")

        let warm = ArtifactLinks.warmViewerURL(webBaseURL: base, lang: "en")
        #expect(warm.path == "/artifacts/raft-app-warm")
        #expect(warm.absoluteString.contains("embed=raft-settings-v1"))
        #expect(warm.absoluteString.contains("lang=en"))
    }

    @Test func hostHashProtocolAndPageSignals() throws {
        #expect(ArtifactLinks.parseHostHash("#host=close") == .close)
        #expect(ArtifactLinks.parseHostHash("host=desktop-mode") == .desktopMode)
        #expect(ArtifactLinks.parseHostHash("#host=copy-link") == .copyLink)
        #expect(ArtifactLinks.parseHostHash("#host=share-link") == .shareLink)
        #expect(
            ArtifactLinks.parseHostHash("#host=open&to=%2Fs%2Fsrv_1%2Fchannels%2Fch_1%3Fmsg%3Dm_1")
                == .openMessage(pathAndQuery: "/s/srv_1/channels/ch_1?msg=m_1")
        )

        // Malicious / invalid `open` payloads rejected
        #expect(ArtifactLinks.parseHostHash("#host=open&to=/s/srv_1") == nil) // raw slash
        #expect(ArtifactLinks.parseHostHash("#host=open&to=%2Fs%2Fsrv_1?a=1") == nil) // raw question mark
        #expect(ArtifactLinks.parseHostHash("#host=open&to=%2Fs%2Fsrv+1") == nil) // raw plus
        #expect(ArtifactLinks.parseHostHash("#host=open&to=%2Fevil%2Fpath") == nil) // does not start with /s/
        #expect(ArtifactLinks.parseHostHash("#host=open&to=%2Fs%2Fsrv_1%40evil") == nil) // decoded @
        #expect(ArtifactLinks.parseHostHash("#host=open&to=%2Fs%2Fsrv_1%5Cevil") == nil) // decoded \
        #expect(ArtifactLinks.parseHostHash("#host=open&to=%2Fs%2Fsrv_1%23frag") == nil) // decoded #
        #expect(ArtifactLinks.parseHostHash("#host=open&to=%2Fs%2Fsrv_1%20space") == nil) // decoded space
        #expect(ArtifactLinks.parseHostHash("#host=unknown") == nil)

        let signalURL = try #require(URL(string: "https://app.raft.build/artifacts/pt_1?hostToolbar=1&hostLoaded=1&shown=5"))
        let signals = ArtifactLinks.parsePageSignals(from: signalURL)
        #expect(signals == ArtifactViewerPageSignals(drawsHostBar: true, saysLoaded: true, shownVersion: 5))
    }

    // MARK: - ArtifactCard & Settled Key Detection

    @Test func artifactCardSettledKeyDetectionAndExcerptFallback() throws {
        let baseJSON = """
        {
          "id": "pt_1",
          "url": "https://app.raft.build/artifacts/pt_1",
          "title": "Quarterly Report.MD",
          "kind": "spreadsheet_future",
          "version": 2,
          "pinned": true,
          "author": { "type": "user", "id": "u1", "name": "sam", "displayName": "Sam" },
          "createdAt": "2026-11-01T00:00:00Z",
          "updatedAt": "2026-11-02T00:00:00Z",
          "commentCount": 3,
          "home": { "kind": "server" }
        """

        // 1. "settled" absent
        let absent = try decode(ArtifactCard.self, baseJSON + "}")
        #expect(absent.settledKeyPresent == false)
        #expect(absent.settled == nil)
        #expect(absent.isSettled == false)
        #expect(absent.kind == .other)
        #expect(absent.displayTitleForHome == "Quarterly Report")

        // 2. "settled": null
        let explicitNull = try decode(ArtifactCard.self, baseJSON + #", "settled": null}"#)
        #expect(explicitNull.settledKeyPresent == true)
        #expect(explicitNull.settled == nil)
        #expect(explicitNull.isSettled == false)

        // 3. "settled": {...}
        let settledJSON = baseJSON + #", "settled": {"by": {"type": "user", "name": "sam", "displayName": "Sam"}, "at": "2026-11-03T00:00:00Z", "version": 2}}"#
        let settledCard = try decode(ArtifactCard.self, settledJSON)
        #expect(settledCard.settledKeyPresent == true)
        #expect(settledCard.settled?.version == 2)
        #expect(settledCard.isSettled == true)

        // Settlement response requires "settled" key
        #expect(throws: Error.self) {
            _ = try decode(ArtifactSettlementResponse.self, #"{"changed": true}"#)
        }
        let unsettledResp = try decode(ArtifactSettlementResponse.self, #"{"settled": null, "changed": true}"#)
        #expect(unsettledResp.settled == nil)
        #expect(unsettledResp.changed == true)

        // Excerpt blocks: unknown skipped, invalid known block drops blocks
        let skippedUnknown = try decode(ArtifactPreview.self, #"""
        {"kind":"excerpt","text":"Hello","blocks":[{"type":"future_widget","x":1},{"type":"paragraph","text":"Hello"}]}
        """#)
        #expect(skippedUnknown == .excerpt(text: "Hello", blocks: [.paragraph(text: "Hello")]))

        let invalidKnown = try decode(ArtifactPreview.self, #"""
        {"kind":"excerpt","text":"Fallback text","blocks":[{"type":"heading","level":"not_an_int","text":"Bad"}]}
        """#)
        #expect(invalidKnown == .excerpt(text: "Fallback text", blocks: nil))
    }

    // MARK: - Excerpt H1 / Title Stripping

    @Test func withoutLeadingTitleStripsH1BlockAndMatchingPlainText() {
        // Blocks with H1 + paragraph -> drops H1 and first line of text
        let withH1 = ArtifactPreview.excerpt(
            text: "My Title\nBody line",
            blocks: [.heading(level: 1, text: "My Title"), .paragraph(text: "Body line")]
        )
        #expect(
            ArtifactLinks.withoutLeadingTitle(excerpt: withH1, title: "Different Title")
                == .excerpt(text: "Body line", blocks: [.paragraph(text: "Body line")])
        )

        // Blocks with only H1 -> returns nil
        let onlyH1 = ArtifactPreview.excerpt(text: "My Title", blocks: [.heading(level: 1, text: "My Title")])
        #expect(ArtifactLinks.withoutLeadingTitle(excerpt: onlyH1, title: "My Title") == nil)

        // Blocks starting with H2 -> untouched
        let withH2 = ArtifactPreview.excerpt(text: "Sub\nBody", blocks: [.heading(level: 2, text: "Sub")])
        #expect(ArtifactLinks.withoutLeadingTitle(excerpt: withH2, title: "Sub") == withH2)

        // Plain text matching normalized title -> drops first line
        let plainMatch = ArtifactPreview.excerpt(text: "  Quarterly   Report \nFirst paragraph", blocks: nil)
        #expect(
            ArtifactLinks.withoutLeadingTitle(excerpt: plainMatch, title: "quarterly report")
                == .excerpt(text: "First paragraph", blocks: nil)
        )

        // Plain text with only matching title -> returns nil
        let plainOnlyTitle = ArtifactPreview.excerpt(text: "Quarterly Report\n   ", blocks: nil)
        #expect(ArtifactLinks.withoutLeadingTitle(excerpt: plainOnlyTitle, title: "quarterly report") == nil)

        // Plain text with non-matching first line -> untouched
        let plainDiff = ArtifactPreview.excerpt(text: "Intro line\nSecond line", blocks: nil)
        #expect(ArtifactLinks.withoutLeadingTitle(excerpt: plainDiff, title: "Quarterly Report") == plainDiff)
    }

    // MARK: - InboxItem Artifact Object & Event Verbs

    @Test func inboxItemDecodesArtifactObjectAndAll12EventVerbs() throws {
        let page = try decode(InboxPage.self, #"""
        {
          "items": [
            {
              "kind": "object",
              "objectKind": "artifact",
              "id": "pt_art_1",
              "unreadCount": 2,
              "hasMention": true,
              "isFollowing": true,
              "doneFrontierSeq": 42,
              "summary": {
                "id": "pt_art_1",
                "url": "https://app.raft.build/artifacts/pt_art_1",
                "title": "Design Spec.md",
                "kind": "markdown",
                "version": 3,
                "pinned": false,
                "author": { "type": "user", "name": "alex", "displayName": "Alex" },
                "createdAt": "2026-11-01T00:00:00Z",
                "updatedAt": "2026-11-02T00:00:00Z",
                "commentCount": 5,
                "home": { "kind": "conversation", "conversation": { "id": "ch_1", "name": "design", "type": "channel" } },
                "settled": null
              },
              "home": { "kind": "conversation", "conversationId": "ch_1", "conversationName": "design", "conversationType": "channel" },
              "latestEvent": { "kind": "comment_resolved", "seq": 45, "actorName": "alex", "actorDisplayName": "Alex", "commentId": "cm_7" },
              "preview": { "text": "Resolved thread", "kind": "comment" },
              "target": { "id": "pt_art_1", "version": 3, "panel": "comments", "commentId": "cm_7" }
            }
          ],
          "hasMore": false,
          "objectUnreadCount": 2,
          "objectMentionUnreadCount": 1,
          "objectCount": 4
        }
        """#)

        #expect(page.objectUnreadCount == 2)
        #expect(page.objectMentionUnreadCount == 1)
        #expect(page.objectCount == 4)

        let item = try #require(page.items.first)
        #expect(item.isArtifactObject == true)
        #expect(item.id == "object:pt_art_1")
        #expect(item.artifactSummary?.title == "Design Spec.md")
        #expect(item.artifactSummary?.settledKeyPresent == true)
        #expect(item.objectHome?.conversationName == "design")
        #expect(item.latestEvent?.verb == .commentResolved)
        #expect(item.objectPreview?.text == "Resolved thread")
        #expect(item.objectTarget?.panel == "comments")
        #expect(item.isFollowing == true)
        #expect(item.doneFrontierSeq == "42")

        // All 12 upstream event verbs + unknown fallback
        let expected: [(String, InboxObjectEventVerb)] = [
            ("version", .version),
            ("comment", .comment),
            ("comment_edited", .commentEdited),
            ("comment_deleted", .commentDeleted),
            ("renamed", .renamed),
            ("moved", .moved),
            ("deleted", .deleted),
            ("review", .review),
            ("comment_resolved", .commentResolved),
            ("comment_reopened", .commentReopened),
            ("settled", .settled),
            ("unsettled", .unsettled),
            ("some_future_event", .updated),
        ]
        for (wire, verb) in expected {
            #expect(InboxObjectEventVerb(wireKind: wire) == verb)
        }
    }

    @Test func realtimeActivityChangedDecodesFullAndFailOpen() {
        let full = RealtimeEvent.decode(
            name: SocketEventName.activityChanged,
            args: [[
                "serverId": "srv_1",
                "source": "object",
                "cause": "comment",
                "objectKind": "artifact",
                "objectId": "pt_1",
                "requestId": "req_9",
            ]]
        )
        #expect(full == .activityChanged(
            serverId: "srv_1",
            source: "object",
            cause: "comment",
            objectKind: "artifact",
            objectId: "pt_1",
            requestId: "req_9"
        ))

        let minimal = RealtimeEvent.decode(name: SocketEventName.activityChanged, args: [[:]])
        #expect(minimal == .activityChanged(
            serverId: "",
            source: "",
            cause: nil,
            objectKind: nil,
            objectId: nil,
            requestId: nil
        ))
    }
}
