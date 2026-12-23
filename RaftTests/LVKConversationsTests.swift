import SwiftUI
import Testing
import UIKit
@testable import Raft

/// Build 9 (XIN 6061): every conversation on the ListViewKit list — DMs, tasks' conversations,
/// threads, the task page's discussion — and what a thread asks of it: opened at its top (the
/// parent) it stays there as rows come in and as the keyboard comes (b7 final4: tapping the
/// composer of a thread opened at its top moved it 215–257pt in one frame, ahead of the
/// keyboard); writing with its end in view, or nearly, keeps the end along the keyboard's resize.
@MainActor
@Suite struct LVKConversationsTests {
    // MARK: Which streams

    @Test func everyConversationUsesTheNewList() {
        let surfaces: [LVKSwitch.Surface] = [
            .conversation(.channel), .conversation(.directMessage), .conversation(.task), .conversation(.thread),
            .thread, .taskPage,
        ]
        #expect(LVKSwitch.defaultOn)
        for surface in surfaces {
            #expect(LVKSwitch.applies(surface, on: true), "\(surface)")
            // The Debug kill switch (`RAFT_LVK=0`): the SwiftUI stream everywhere.
            #expect(!LVKSwitch.applies(surface, on: false), "\(surface)")
        }
    }

    // MARK: Where a thread opens

    private func reply(_ id: String, _ seq: Int64) -> Message {
        makeMessage(messageJSON(id: id, seq: seq, channelId: "t1", senderId: "luke", senderType: "agent"))
    }

    private func opening(focus: String? = nil, count: Int, marker: Int64? = nil) -> ThreadView.LVKOpening {
        let messages = (1...count).map { reply("r\($0)", Int64($0)) }
        return ThreadView.lvkOpening(focusMessageId: focus, messages: messages, unreadMarkerSeq: marker) { "m:\($0)" }
    }

    @Test func aThreadOpensAtTheReplyItIsOpenedFor() {
        // Search, Activity: centred on it (and flashed), however many replies.
        #expect(opening(focus: "r2", count: 3) == .row(LVKLanding(id: "m:r2", placement: .middle)))
        #expect(opening(focus: "r7", count: 20, marker: 3) == .row(LVKLanding(id: "m:r7", placement: .middle)))
    }

    @Test func aThreadOpensAtItsFirstUnreadReply() {
        // Read up to r3: r4 at the visible top.
        #expect(opening(count: 9, marker: 3) == .row(LVKLanding(id: "m:r4", placement: .top)))
        #expect(opening(count: 3, marker: 1) == .row(LVKLanding(id: "m:r2", placement: .top)))
    }

    @Test func aThreadOpensAtItsTopOrOnItsNewestReplies() {
        // None read (the first reply is the first unread), all read, no marker: by the count.
        #expect(opening(count: 4) == .top)
        #expect(opening(count: 4, marker: 0) == .top)
        #expect(opening(count: 3, marker: 3) == .top)
        #expect(opening(count: 5) == .end)
        #expect(opening(count: 12, marker: 12) == .end)
        #expect(opening(count: 12, marker: 0) == .end)
        #expect(ThreadView.repliesOpeningAtTop == 4)
    }

    @Test func aRowAtTheVisibleTop() {
        let row = CGRect(x: 0, y: 500, width: 400, height: 80)
        #expect(LVKChatContainer.topOffset(row: row, top: 120, range: -120...2000) == 380)
        // Near either end: as near as the content allows (the first row under the bars).
        #expect(LVKChatContainer.topOffset(row: CGRect(x: 0, y: 0, width: 400, height: 80), top: 120, range: -120...2000) == -120)
        #expect(LVKChatContainer.topOffset(row: CGRect(x: 0, y: 10, width: 400, height: 80), top: 120, range: -100...2000) == -100)
        #expect(LVKChatContainer.topOffset(row: CGRect(x: 0, y: 2400, width: 400, height: 80), top: 120, range: -120...2000) == 2000)
    }

    // MARK: The list

    struct Box: View {
        let height: CGFloat
        var body: some View { Color.gray.frame(height: height).padding(.top, 16) }
    }

    /// The parent (216pt; edited, 316pt), the reply count (56pt), and the replies (100pt each).
    private static let heights: [String: CGFloat] = ["parent": 200, "parent|edited": 300, "count": 40]

    private static func height(_ item: LVKChatItem) -> CGFloat {
        if case .header(let key) = item.kind { return heights[key] ?? 84 }
        return heights[item.id] ?? 84
    }

    @MainActor final class Harness {
        let container = LVKChatContainer()
        let controller = LVKChatController()
        let window: UIWindow

        init(window: UIWindow) {
            self.window = window
        }

        var list: LVKList { container.list }
        var offset: CGFloat { list.contentOffset.y }
        var top: CGFloat { list.minimumContentOffset.y }
        var end: CGFloat { list.maximumContentOffset.y }

        /// Where the row is drawn below the list's top edge.
        func shown(_ id: String) -> CGFloat { list.rectForRow(with: id).minY - offset }

        func show(_ items: [LVKChatItem]) {
            container.update(items: items, environment: EnvironmentValues(), styleKey: "test")
            container.layoutIfNeeded()
            list.layoutIfNeeded()
        }

        /// The keyboard (or its leaving): the list's height changes under it.
        func resize(to height: CGFloat) {
            container.frame.size.height = height
            container.setNeedsLayout()
            container.layoutIfNeeded()
            list.layoutIfNeeded()
        }
    }

    /// A 400×`height` list in a window, its rows starting at its top (no bars).
    private func harness(height: CGFloat = 800, opensAtTop: Bool) -> Harness? {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return nil }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 900)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        let harness = Harness(window: window)
        let container = harness.container
        container.controller = harness.controller
        harness.controller.container = container
        container.safeTop = 0
        container.opensAtTop = opensAtTop
        container.render = { item in AnyView(Box(height: Self.height(item))) }
        container.frame = CGRect(x: 0, y: 0, width: 400, height: height)
        root.view.addSubview(container)
        // Laid out before its rows come, as on the page (SwiftUI sizes it first).
        container.layoutIfNeeded()
        return harness
    }

    private func header(_ id: String) -> LVKChatItem { LVKChatItem(id: id, kind: .header(id)) }
    private func row(_ id: String) -> LVKChatItem { LVKChatItem(id: id, kind: .loadingOlder) }

    /// The parent and the count, then replies `range`.
    private func thread(_ range: ClosedRange<Int>) -> [LVKChatItem] {
        [header("parent"), header("count")] + range.map { row("r\($0)") }
    }

    @Test func aThreadOpenedAtItsTopStaysThereAsRepliesComeIn() throws {
        let h = try #require(harness(opensAtTop: true))
        defer { h.window.isHidden = true }
        h.show(thread(1...2))
        #expect(abs(h.offset - h.top) < 0.5)
        for n in 3...12 { h.show(thread(1...n)) }
        // Taller than the screen now; still at its top, the parent in view.
        #expect(h.end > h.top + 400)
        #expect(abs(h.offset - h.top) < 0.5)
        #expect(abs(h.shown("parent")) < 0.5)
    }

    @Test func theKeyboardDoesNotMoveAThreadOpenedAtItsTop() throws {
        // 216 + 56 + 3 × 100 + 12: fits 800, not 420 (164pt over).
        let h = try #require(harness(opensAtTop: true))
        defer { h.window.isHidden = true }
        h.show(thread(1...3))
        let before = h.offset
        #expect(abs(before - h.top) < 0.5)
        // Not writing (the keyboard of another field, a page under it): the top stays.
        h.resize(to: 420)
        print("LVKConversations keyboard at the top: offset \(before) → \(h.offset), end \(h.end)")
        #expect(abs(h.end - h.top - 164) < 0.5)
        #expect(abs(h.offset - before) < 0.5)
        h.resize(to: 800)
        #expect(abs(h.offset - before) < 0.5)
    }

    @Test func aListOpenedOnItsEndKeepsItAcrossTheKeyboard() throws {
        // The channel's (and a thread opened on its newest replies): ListViewKit keeps the end.
        let h = try #require(harness(opensAtTop: false))
        defer { h.window.isHidden = true }
        h.show(thread(1...3))
        h.resize(to: 420)
        #expect(abs(h.offset - h.end) < 0.5)
        #expect(h.end > h.top + 100)
    }

    @Test func aRowBroughtToTheTopIsNotReportedShownBeforeItIsThere() async throws {
        let h = try #require(harness(opensAtTop: false))
        defer { h.window.isHidden = true }
        var reports: [Bool] = []
        h.container.watchedRow = "r2"
        h.container.onShown = { _, watched in reports.append(watched) }
        h.show(thread(1...30))
        #expect(abs(h.offset - h.end) < 0.5)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!reports.contains(true))
        #expect(h.container.bringToTop("r2", animated: true))
        try await Task.sleep(for: .milliseconds(1_500))
        // On screen once the scroll brought it there, and not gone again since.
        let first = try #require(reports.firstIndex(of: true))
        #expect(!reports[first...].contains(false))
    }

    @Test func writingWithTheEndInViewKeepsItAlongTheKeyboard() throws {
        let h = try #require(harness(opensAtTop: true))
        defer { h.window.isHidden = true }
        h.show(thread(1...3))
        // The composer takes the focus before the keyboard's resize: nothing moves yet.
        h.controller.holdEndForWriting(reach: ThreadView.writingReach)
        #expect(abs(h.offset - h.top) < 0.5)
        // The resize carries the last reply up with the composer (inside its animation).
        h.resize(to: 420)
        print("LVKConversations writing at the top: offset \(h.offset), end \(h.end)")
        #expect(abs(h.offset - h.end) < 0.5)
        #expect(h.end > h.top + 100)
    }

    @Test func writingALittleShortOfTheEndTakesTheListThereAlongTheResize() throws {
        // 216 + 56 + 6 × 100 + 12 = 884 in 800: 84pt short of the end, within reach (120).
        let h = try #require(harness(opensAtTop: true))
        defer { h.window.isHidden = true }
        h.show(thread(1...6))
        #expect(abs(h.end - h.offset - 84) < 0.5)
        h.controller.holdEndForWriting(reach: ThreadView.writingReach)
        #expect(abs(h.offset - h.top) < 0.5)
        h.resize(to: 420)
        #expect(abs(h.offset - h.end) < 0.5)
    }

    @Test func writingFarFromTheEndLeavesTheList() throws {
        // 216 + 56 + 10 × 100 + 12 = 1284 in 800: 484pt from the end.
        let h = try #require(harness(opensAtTop: true))
        defer { h.window.isHidden = true }
        h.show(thread(1...10))
        h.controller.holdEndForWriting(reach: ThreadView.writingReach)
        h.resize(to: 420)
        #expect(abs(h.offset - h.top) < 0.5)
        // Not holding the end: a reply coming in does not move it either.
        h.show(thread(1...11))
        #expect(abs(h.offset - h.top) < 0.5)
    }

    @Test func olderRepliesComeInUnderTheParentWithTheRepliesOnScreenKept() throws {
        // Opened at the top with the parent in view, the older page joins under the count: the
        // replies on screen stay where they are (not the parent, a header).
        let h = try #require(harness(opensAtTop: true))
        defer { h.window.isHidden = true }
        h.show(thread(5...12))
        let shown = h.shown("r5")
        #expect(abs(shown - 272) < 0.5)
        h.show(thread(3...12))
        print("LVKConversations older page: r5 \(shown) → \(h.shown("r5"))")
        #expect(abs(h.shown("r5") - shown) < 0.5)
    }

    @Test func theParentChangingAtTheTopKeepsTheTop() throws {
        // A reaction on the parent, an edit: its row grows; at the top, the parent stays there
        // and the replies move down under it (not the parent pushed up past the title).
        let h = try #require(harness(opensAtTop: true))
        defer { h.window.isHidden = true }
        h.show(thread(1...10))
        #expect(abs(h.shown("r1") - 272) < 0.5)
        var items = thread(1...10)
        items[0] = LVKChatItem(id: "parent", kind: .header("parent|edited"))
        h.show(items)
        #expect(abs(h.list.rectForRow(with: "parent").height - 316) < 0.5)
        #expect(abs(h.offset - h.top) < 0.5)
        #expect(abs(h.shown("parent")) < 0.5)
        #expect(abs(h.shown("r1") - 372) < 0.5)
    }

    @Test func theRepliesJoinTheEarlyParentOnTheirEnd() throws {
        // The parent shown while the replies load; they come in many: on their end at once.
        let h = try #require(harness(opensAtTop: true))
        defer { h.window.isHidden = true }
        h.show([header("parent"), header("count"), header("loading")])
        #expect(abs(h.offset - h.top) < 0.5)
        h.container.opensAtTop = false
        h.controller.nextUpdate = .end(animated: false)
        h.show(thread(1...12))
        #expect(h.controller.nextUpdate == nil)
        #expect(abs(h.offset - h.end) < 0.5)
        #expect(h.end > h.top + 400)
    }

    @Test func theRepliesJoinTheEarlyParentAtTheFirstUnread() throws {
        let h = try #require(harness(opensAtTop: true))
        defer { h.window.isHidden = true }
        h.show([header("parent"), header("count"), header("loading")])
        h.controller.nextUpdate = .row(LVKLanding(id: "r4", placement: .top))
        h.show(thread(1...12))
        #expect(h.controller.nextUpdate == nil)
        #expect(abs(h.shown("r4")) < 0.5)
    }

    @Test func aThreadLandsOnItsFirstUnreadAtTheTop() async throws {
        let h = try #require(harness(opensAtTop: true))
        defer { h.window.isHidden = true }
        let landed = Landed()
        h.container.onLanded = { landed.id = $0 }
        h.container.landing = LVKLanding(id: "r4", placement: .top)
        h.show(thread(1...12))
        #expect(abs(h.shown("r4")) < 0.5)
        for _ in 0..<20 where landed.id == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(landed.id == "r4")
    }

    @Test func aLandingMadeBeforeTheBarsSettleIsPlacedAgainUnderThem() throws {
        // A push from Search: the page's safe top passes through made-up values (the Duo logged
        // -253, 106, 527, 94) as the list lands. The row ends up centred under the real top.
        let h = try #require(harness(opensAtTop: false))
        defer { h.window.isHidden = true }
        h.container.safeTop = 600
        h.container.landing = LVKLanding(id: "r6", placement: .middle)
        h.show(thread(1...12))
        h.container.safeTop = 60
        h.container.layoutIfNeeded()
        h.list.layoutIfNeeded()
        // The row's middle in the middle of the visible area (60…800, `landingOffset`).
        print("LVKConversations landing under the settled top: r6 at \(h.shown("r6")), offset \(h.offset)")
        #expect(abs(h.shown("r6") + h.list.rectForRow(with: "r6").height / 2 - 430) < 0.5)
    }

    @Test func aLandingMadeInAShortListIsPlacedAgainInItsHeight() throws {
        // Pushed from Search on the Duo, the DM's list landed while 0–1pt tall: the message
        // ended up at the top, under the composer's half. Placed again as the height comes in.
        let h = try #require(harness(opensAtTop: false))
        defer { h.window.isHidden = true }
        h.resize(to: 1)
        h.container.landing = LVKLanding(id: "r6", placement: .middle)
        h.show(thread(1...12))
        h.resize(to: 800)
        print("LVKConversations landing in the real height: r6 at \(h.shown("r6")), offset \(h.offset)")
        #expect(abs(h.shown("r6") + h.list.rectForRow(with: "r6").height / 2 - 400) < 0.5)
    }

    @Test func aSearchLandingIsShownOnceItsRowStaysPut() async throws {
        // Build 9 review d: pushed from Search, the landing was placed again 3–5 times as the
        // page settled. The list is drawn only once the row stays put, then flashed.
        let h = try #require(harness(opensAtTop: false))
        defer { h.window.isHidden = true }
        let landed = Landed()
        h.container.onLanded = { landed.id = $0 }
        h.container.landing = LVKLanding(id: "r6", placement: .middle)
        h.show(thread(1...12))
        #expect(h.list.alpha == 0)
        #expect(landed.id == nil)
        for _ in 0..<150 where landed.id == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(landed.id == "r6")
        #expect(h.list.alpha == 1)
        #expect(abs(h.shown("r6") + h.list.rectForRow(with: "r6").height / 2 - 400) < 0.5)
    }

    @Test func aDragDuringTheLandingShowsItAtOnce() async throws {
        let h = try #require(harness(opensAtTop: false))
        defer { h.window.isHidden = true }
        let landed = Landed()
        h.container.onLanded = { landed.id = $0 }
        h.container.landing = LVKLanding(id: "r6", placement: .middle)
        h.show(thread(1...12))
        #expect(h.list.alpha == 0)
        h.container.scrollViewWillBeginDragging(h.list)
        #expect(h.list.alpha == 1)
        for _ in 0..<20 where landed.id == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(landed.id == "r6")
    }

    @MainActor final class Landed {
        var id: String?
    }

    @Test func theNewestPageReplacingAWindowIsShownOnItsEnd() async throws {
        // Jump to latest (or a send) from a reply's window: the newest page replaces it, the list
        // on its end at once.
        let h = try #require(harness(opensAtTop: true))
        defer { h.window.isHidden = true }
        h.container.landing = LVKLanding(id: "r3", placement: .middle)
        h.show(thread(1...12))
        #expect(h.offset < h.end - 100)
        h.controller.nextUpdate = .end(animated: false)
        h.show(thread(20...40))
        #expect(abs(h.offset - h.end) < 0.5)
        // Held there: a reply coming in keeps it on the end (`followsEnd`), sprung there.
        h.show(thread(20...41))
        for _ in 0..<100 where abs(h.offset - h.end) >= 0.5 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(abs(h.offset - h.end) < 0.5)
    }
}
