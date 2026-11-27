import SwiftUI

// MARK: Send flow, build 6 (Colo 5870 §2, §3, §6)

extension Animation {
    /// The send flow's one motion ("S"): whatever enters the stream pushes in on it, and the
    /// stream follows on it.
    static let streamPush = Animation.spring(duration: streamPushDuration, bounce: 0)
    static let streamPushDuration: TimeInterval = 0.3
}

/// "Pinned to the bottom" (§2): the last message's bottom is at most 44pt from the composer's
/// top. Resting there, the stream is held on its end (12pt above the composer) through the
/// keyboard, the composer's height and new arrivals; resting further up, arrivals do not move it.
enum BottomPin {
    /// How far the last message's bottom may stand from the composer's top.
    static let reach: CGFloat = 44
    /// The last message's bottom above the composer's top, held.
    static let gap: CGFloat = 12
    /// The stream's last view: `gap` tall, after the end marker. Asked for by id with the bottom
    /// anchor, it lands the end `gap` above the composer, on `endTop`, in the jump's own frame;
    /// the last row by id landed `gap` short (the padding below it ignored) and the hold then
    /// moved the stream 12pt in the next frame.
    static let tailID = "stream-tail"

    /// The visible top that holds the end `gap` above the composer (where the tail's bottom
    /// meets the visible bottom); short content stays at the top.
    static func endTop(endContent: CGFloat, visible: CGFloat) -> CGFloat {
        max(endContent + gap - visible, 0)
    }

    /// Where the tail lands by id with the bottom anchor: its bottom (the content's end) on the
    /// visible bottom.
    static func tailLandingTop(endContent: CGFloat, visible: CGFloat) -> CGFloat {
        max((endContent + gap) - visible, 0)
    }

    /// `top`: the visible-top content y; `endTop`: the one that puts the last message's bottom
    /// `gap` above the composer. Scrolled up by `endTop - top`, the last message's bottom is
    /// `endTop - top - gap` under the composer's top: pinned up to `reach` of that. Content that
    /// does not fill the visible area is always pinned.
    static func isPinned(top: CGFloat, endTop: CGFloat, overflows: Bool) -> Bool {
        guard overflows else { return true }
        return endTop - top <= reach + gap
    }
}

/// The jump-to-latest button (5595) over the channel's stream.
enum JumpToLatest {
    /// Shown a screen or more from the end (`farFromEnd`), while the stream shows an older page
    /// (`detached`), or while others' messages that arrived unpinned are unseen, until the stream
    /// is on its end (`atEnd`): a jump to latest hides it on the frame it lands there, not once it
    /// is held again a few frames later (send-flow b6 #14). Never while landing on a message or
    /// before the messages are loaded.
    ///
    /// While its own jump runs (`jumping`), it stays until the stream has landed (`landed`):
    /// within a screen of the end its scroll was still running (the task page's, about 0.25s)
    /// and the button had gone before the content stopped (send-flow b7 r2).
    static func isShown(farFromEnd: Bool, detached: Bool, unseen: Int, atEnd: Bool, landing: Bool, loaded: Bool, jumping: Bool = false, landed: Bool = false) -> Bool {
        guard loaded, !landing else { return false }
        if jumping { return !landed }
        return farFromEnd || detached || (unseen > 0 && !atEnd)
    }

    /// A jump has landed once the stream is this close to its end: its eased last frames move
    /// a few points at most.
    static let landedSlack: CGFloat = 4

    static func hasLanded(distanceToEnd: CGFloat) -> Bool { distanceToEnd <= landedSlack }

    /// In on a spring; out on a short ease-out that starts on the landing frame (b6 #14).
    static let showAnimation = Animation.spring(response: 0.3, dampingFraction: 0.85)
    static let hideAnimation = Animation.easeOut(duration: 0.15)

    static func animation(shown: Bool) -> Animation { shown ? showAnimation : hideAnimation }
}

/// What a send does to the stream (ChatView, ThreadView), §3.
enum SendScroll: Equatable {
    /// Pinned: held on the end, the new row pushes in and the stream follows it.
    case hold
    /// Within 1.5 screens of the end: scrolled there on S.
    case smooth
    /// Further: put on the end without animation (no older rows pass by), then held.
    case jump
    /// Short content (it does not scroll): nothing to move.
    case none

    /// How many visible heights from the end a send still scrolls smoothly.
    static let smoothReach: CGFloat = 1.5

    /// `distance`: how far the visible top is above the end's (`endTop - top`).
    static func action(pinned: Bool, distance: CGFloat, visible: CGFloat, overflows: Bool) -> SendScroll {
        guard overflows else { return .none }
        if pinned { return .hold }
        return distance <= visible * smoothReach ? .smooth : .jump
    }
}

/// Messages that arrived since the stream was last pinned (§2): the jump-to-latest count.
enum NewArrivals {
    /// Messages after `seq` from someone else, counted from the end.
    static func count(_ messages: [Message], after seq: Int64?, currentUserId: String) -> Int {
        guard let seq else { return 0 }
        var count = 0
        for message in messages.reversed() {
            guard let value = message.seq, value > seq else { break }
            if !(message.senderType == "user" && message.senderId == currentUserId), !message.isDeleted { count += 1 }
        }
        return count
    }
}

/// The "is typing" rows and the replies that take their place (§6). Each typing agent has a
/// row of its own, with an id of its own; the agent's reply, arriving as its typing ends (or
/// within `TypingLinger` of it), takes that id, so the stream sees the same row change in place
/// (avatar and name stay, the dots fade out, the text fades in) instead of a row leaving and
/// another arriving under it. Not observed: fed from the page's body with the store's state.
@MainActor
final class TypingHandoff {
    struct Slot: Equatable {
        let agentId: String
        let id: String
    }

    private(set) var slots: [Slot] = []
    /// A reply's entry id → the id of the typing row it replaced.
    private var adopted: [String: String] = [:]
    private var input: (typing: [String], messages: [String])?
    private var counter = 0

    static let prefix = "typing:"

    /// `messages`: the newest messages as entry ids ("m:…") with their sender when it is an agent.
    func update(typing: [String], messages: [(entryId: String, agentId: String?)]) {
        let ids = messages.map(\.entryId)
        if let input, input.typing == typing, input.messages == ids { return }
        let known = Set(input?.messages ?? ids)
        let arrived = messages.filter { !known.contains($0.entryId) }
        var kept: [Slot] = []
        for slot in slots {
            if typing.contains(slot.agentId) {
                kept.append(slot)
            } else if let reply = arrived.first(where: { $0.agentId == slot.agentId && adopted[$0.entryId] == nil }) {
                adopted[reply.entryId] = slot.id
            }
        }
        for agent in typing where !kept.contains(where: { $0.agentId == agent }) {
            counter += 1
            kept.append(Slot(agentId: agent, id: "\(Self.prefix)\(agent):\(counter)"))
        }
        slots = typing.compactMap { agent in kept.first { $0.agentId == agent } }
        input = (typing, ids)
    }

    /// The stream id of an entry: the typing row's it replaced, else its own.
    func id(for entryId: String) -> String { adopted[entryId] ?? entryId }

    static func isTypingId(_ id: String) -> Bool { id.hasPrefix(prefix) }
}

/// One stream item: an entry (under its stream id) or a typing row.
struct StreamItem: Identifiable {
    let id: String
    let entry: ChatEntry?
    let slot: TypingHandoff.Slot?

    @MainActor
    static func items(_ entries: [ChatEntry], handoff: TypingHandoff) -> [StreamItem] {
        entries.map { StreamItem(id: handoff.id(for: $0.id), entry: $0, slot: nil) }
            + handoff.slots.map { StreamItem(id: $0.id, entry: nil, slot: $0) }
    }
}

/// What makes the stream move on S (`Animation.streamPush`): typing rows coming and going,
/// someone else's message arriving, and the newest message's text growing (a streamed reply).
/// One's own sends are not in it (their row's motion is the send's).
struct StreamMotionKey: Equatable {
    var slots: [String] = []
    var lastOther: String?
    var lastLength = 0

    init(slots: [TypingHandoff.Slot], messages: [Message], currentUserId: String) {
        self.slots = slots.map(\.id)
        if let last = messages.last(where: { !($0.senderType == "user" && $0.senderId == currentUserId) }) {
            lastOther = last.id
            lastLength = last.content.count
        }
    }
}

/// A typing agent's row (§3-10, §6): drawn as the start of its reply, the avatar and name where
/// the reply's will be and three dots on its first line, so the reply replaces it in place.
struct TypingSlotRow: View {
    let persona: Persona
    /// The reply will continue the agent's last message (no avatar or name).
    let continuation: Bool
    var horizontalPadding: CGFloat = 16

    @ScaledMetric(relativeTo: .body) private var avatarScale: CGFloat = 1
    @Environment(\.typingDotsShown) private var dotsShown

    private var label: String {
        L10n.t("thread_agent_typing_one", "{first} is typing…").replacingOccurrences(of: "{first}", with: persona.name)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if continuation {
                Color.clear.frame(width: AvatarSize.md.scaledSide(avatarScale), height: 1)
            } else {
                AvatarView(persona: persona, size: .md, showsPresence: true, ringColor: .raftCanvas)
                    .padding(.top, 2)
            }
            VStack(alignment: .leading, spacing: 0) {
                if !continuation {
                    Text(verbatim: persona.name)
                        .raftFont(.author)
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(1)
                }
                // One message line high: a one-line reply takes the row's height as it is.
                Text(verbatim: " ")
                    .messageFont()
                    .hidden()
                    .overlay(alignment: .leading) {
                        TypingDots().opacity(dotsShown ? 1 : 0)
                    }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, continuation ? 6 : 16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
    }
}

extension EnvironmentValues {
    @Entry var typingDotsShown = true
}

extension AnyTransition {
    /// A new row entering the stream (§5, §6): from 12pt down, fading in.
    static var streamPush: AnyTransition {
        .opacity.combined(with: .offset(y: 12))
    }
}

/// A typing row's place in the stream, and its reply once it has arrived (`TypingHandoff`).
///
/// The reply fades in over the typing row, which stays under it (its dots fading out) until the
/// reply is in: the avatar and name never leave their place. (Left to the typing row's removal
/// transition, the row went at once and the reply's avatar faded in from nothing: one blank frame
/// where the avatar was, live and in the preview.)
struct TypingSlotItem<Reply: View>: View {
    let slot: TypingHandoff.Slot?
    /// The agent: the typing one's, or the reply's sender.
    let persona: Persona?
    let continuation: Bool
    @ViewBuilder let reply: () -> Reply
    let hasReply: Bool

    /// The reply is in: the typing row under it is gone.
    @State private var handedOff = false
    @State private var dotsGone = false

    var body: some View {
        ZStack(alignment: .top) {
            if let persona, !hasReply || !handedOff {
                TypingSlotRow(persona: persona, continuation: continuation)
                    .environment(\.typingDotsShown, !(hasReply || dotsGone))
                    .opacity(hasReply && dotsGone ? 0 : 1)
            }
            if hasReply {
                reply().transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .transition(.streamPush)
        .onChange(of: hasReply) { _, replied in
            guard replied else { return }
            // The reply fades in on S; then the row under it goes.
            withAnimation(.streamPush.delay(Animation.streamPushDuration)) { dotsGone = true } completion: {
                handedOff = true
            }
        }
    }
}

/// The stream following what pushed in at its end, on S (build 6 §2, §6). Pinned, the bottom
/// size-change anchor keeps the end on the composer as the content grows: laid out at once, the
/// whole stream moved in one frame. The rows are drawn where they were (moved down by the growth)
/// in that frame, then go up on S; the layout and the scroll geometry are not touched (the
/// stream's corrections read them).
enum StreamFollow {
    /// The growth at the end to follow: a stream motion (`StreamMotionKey` changed) that grew
    /// the content by less than a screen while pinned; nil otherwise (a load, a jump, estimates).
    static func growth(old: CGFloat, new: CGFloat, visible: CGFloat, motion: Bool, pinned: Bool) -> CGFloat? {
        let grew = new - old
        guard motion, pinned, grew >= 0.5, grew < visible else { return nil }
        return grew
    }
}

/// A pinned send (build 6 §1, §5): the composer collapses and the stream goes up on S together;
/// rows already there move only by that lift. The stream does not scroll while it runs (it is
/// anchored at its top: neither the composer's live height nor the lazy rows' estimate for the
/// new row move it); the lift is drawn, then committed by offset in one frame. It puts the new
/// end 12pt above the composer's final top: the row's height less what the composer gives back
/// (negative when the composer gives back more).
enum SendLift {
    /// The lift is drawn this long before it is committed: its S spring has settled, also when
    /// its first frame came a few frames late (a busy main thread after the send).
    static let commitDelay: TimeInterval = 0.45

    /// The fastest the stream rises (pt/s): about 9pt a frame at 30fps, 5 at 60, and under 20
    /// across a dropped frame (~70ms: the simulator drops one or two as the send's collapse is
    /// drawn, and the next frame catches up). On S (0.3s, peaking at ~7 lifts a second) a tall
    /// row (an image and its caption, ~150pt) rose 56pt in one frame, and more after a held one
    /// (send-flow b7 r2: −87pt); at 400 it still rose 27pt across a dropped frame. Its spring
    /// (~1.25s for 150pt) has done 80% of the lift by half its length.
    static let topSpeed: CGFloat = 280

    /// The lift's animation: S, or for a lift S would move faster than `topSpeed`, the same
    /// critically damped spring made longer (its top speed is `lift · 2π / (e · duration)`).
    static func animation(lift: CGFloat) -> Animation {
        let duration = duration(lift: lift)
        return duration <= 0.3 ? .raftSend : .spring(duration: duration, bounce: 0)
    }

    static func duration(lift: CGFloat) -> TimeInterval {
        max(0.3, TimeInterval(abs(lift) * 2 * .pi / (exp(1) * topSpeed)))
    }

    /// How long the drawn lift waits before it is committed: `commitDelay`, or its own
    /// spring's length and as much again as S's margin.
    static func commitDelay(lift: CGFloat) -> TimeInterval {
        max(commitDelay, duration(lift: lift) + 0.15)
    }

    /// The composer's clear waits this long (ms), at most `rowWaits` times, for the sent row's
    /// layout (it joins a transaction before the clear, send-flow b6 #13).
    static let rowWait = 17
    static let rowWaits = 3

    /// The stream and the composer as the send was tapped.
    struct Start: Equatable {
        /// The visible top in the content (`StreamGeometry.top`).
        var top: CGFloat
        /// The visible height (`StreamGeometry.visible`).
        var visible: CGFloat
        /// The composer's top on screen.
        var barTop: CGFloat
    }

    /// `endContent`: the last row's laid-out end in the content; `barTop`: the composer's final
    /// top. The visible height grows by what the composer gives back; the end lands 12pt above
    /// it (content shorter than that stays at the top).
    static func lift(endContent: CGFloat, barTop: CGFloat, from start: Start, padding: CGFloat = 12) -> CGFloat {
        let visible = start.visible + (barTop - start.barTop)
        return max(endContent + padding - visible, 0) - start.top
    }

    /// The commit waits for the stream's visible height to reach the composer's final top
    /// (an image preview going takes the bar longer than the lift): committed earlier, the
    /// hold settled on a height still moving and corrected again a frame later.
    static let settleWait: TimeInterval = 0.05
    static let settleWaits = 12

    static func barSettled(visible: CGFloat, barTop: CGFloat, from start: Start) -> Bool {
        abs(visible - (start.visible + (barTop - start.barTop))) < 0.5
    }
}

/// Limits how often a message's streamed text is applied (§6: at most 10 height updates a second).
struct UpdateThrottle {
    static let interval: TimeInterval = 0.1
    private var applied: [String: Date] = [:]

    /// Nil: apply now (and it is recorded); else how long to wait before applying.
    mutating func admit(_ id: String, at now: Date) -> TimeInterval? {
        if let last = applied[id] {
            let elapsed = now.timeIntervalSince(last)
            if elapsed < Self.interval { return Self.interval - elapsed }
        }
        applied[id] = now
        if applied.count > 64 { applied = applied.filter { now.timeIntervalSince($0.value) < Self.interval } }
        return nil
    }
}

/// The one place the held stream's end is corrected from its geometry (build 6 §2, the Duo
/// composer freeze). The target is always the laid-out end's offset (`endTop`); the last row is
/// asked for by id only while the end is not laid out (no target yet), never as a second opinion
/// on a known end: the offset hold and a by-id re-anchor 12pt apart undid each other forever.
///
/// The end is asked for at most once from each place: when the stream comes back to a place it
/// already asked from (the scroll view resolved the request somewhere else, past the end), it
/// stays there instead of asking for the same thing in every layout pass. Reaching the target, or
/// a new target, starts afresh. Several requests can be in flight (a reading can be where an
/// earlier one landed), so it is the place asked from that counts, not the next reading.
struct EndHold {
    enum Correction: Equatable {
        case offset(CGFloat)
        case lastRow
    }

    /// The target asked for and the places it was asked from.
    private var asked: (target: CGFloat, from: [CGFloat])?
    private var askedLastRow = false

    /// `target`: the visible-top content y that puts the end on the composer; nil while the end
    /// is not laid out.
    mutating func correction(top: CGFloat, target: CGFloat?) -> Correction? {
        guard let target else {
            asked = nil
            guard !askedLastRow else { return nil }
            askedLastRow = true
            return .lastRow
        }
        askedLastRow = false
        return mayRequest(top: top, target: target) ? .offset(target) : nil
    }

    /// Whether to ask for `target` from `top` (also for requests made outside `correction`: the
    /// settle on the bar, measured on screen); remembered when it may.
    mutating func mayRequest(top: CGFloat, target: CGFloat) -> Bool {
        guard abs(top - target) >= 0.5 else {
            asked = nil
            return false
        }
        if let asked, abs(asked.target - target) < 0.5 {
            guard !asked.from.contains(where: { abs($0 - top) < 0.5 }) else { return false }
            self.asked?.from.append(top)
        } else {
            asked = (target, [top])
        }
        return true
    }

    /// The user took the stream (or it was put somewhere on purpose): start afresh.
    mutating func reset() { self = EndHold() }
}

/// `EndHold` kept by reference: written from the scroll handlers without evaluating the page.
@MainActor
final class EndHoldBox {
    var hold = EndHold()
}

/// The stream's scroll view as UIKit has it: what is on screen, whatever SwiftUI last read.
struct StreamViewport: Equatable {
    /// `contentOffset.y`.
    var offset: CGFloat
    /// `adjustedContentInset` top and bottom (the header, the composer, the keyboard).
    var insetTop: CGFloat
    var insetBottom: CGFloat
    /// `bounds.height`.
    var height: CGFloat
    /// `contentSize.height`: the lazy rows' estimate until they are laid out.
    var contentHeight: CGFloat
    /// The scroll view's top on screen.
    var screenY: CGFloat = 0

    /// The visible height between the insets.
    var visible: CGFloat { height - insetTop - insetBottom }
    /// The offset that puts the content's end (as `contentHeight` says) on the bottom inset.
    var maxOffset: CGFloat { max(contentHeight - height + insetBottom, -insetTop) }
}

/// The last check of a held stream (XIN 5902 A, a real iPhone): its end must be laid out and on
/// the composer, measured on the scroll view itself.
///
/// The device opened #all with the list blank for 2s, until it was dragged: the scroll view stood
/// where no row was laid out while every SwiftUI reading said it was on the end. Such a state
/// gives the stream's own corrections nothing to act on: the end marker reports only while laid
/// out (its last report is stale, or there is none), the hold's fallback target is the estimate's
/// end where it already stands, and a request refused by `ScrollCorrectionGate` was never asked
/// again. Here the end marker's report is checked against the scroll view's real offset: a
/// report that does not match it is not from this offset (the end is not laid out there).
enum ViewportGuard {
    enum Verdict: Equatable {
        /// The end is laid out and on the composer (or the content is short).
        case fine
        /// The end is laid out but not on the composer: this offset puts it there.
        case settle(CGFloat)
        /// The end is not laid out at this offset: go to the content's end by offset, where the
        /// lazy stack lays the last rows out (and the end marker reports again).
        case snap(CGFloat)
    }

    /// `end`: the end marker's last report (nil: never laid out).
    static func verdict(_ viewport: StreamViewport, end: StreamEnd?, gap: CGFloat = BottomPin.gap, tolerance: CGFloat = 0.5) -> Verdict {
        guard viewport.height > 0, viewport.visible > 0 else { return .fine }
        guard let end, isFresh(end, viewport) else {
            // Not laid out here: the content's end (the estimate), nudged when already there so
            // the move lays the stack out again.
            let target = viewport.maxOffset
            return .snap(abs(viewport.offset - target) < tolerance ? target - 1 : target)
        }
        // Short content shows where it lies.
        guard end.content + gap > viewport.visible + tolerance else { return .fine }
        let bottom = viewport.screenY + viewport.height - viewport.insetBottom
        let miss = end.screen + gap - bottom
        guard abs(miss) >= tolerance else { return .fine }
        return .settle(viewport.offset + miss)
    }

    /// The report matches the scroll view's offset: the marker is laid out at this offset.
    static func isFresh(_ end: StreamEnd, _ viewport: StreamViewport) -> Bool {
        abs(end.screen - (end.content - viewport.offset + viewport.screenY)) < 1
    }

    /// How often the guard may write, per visit and per second: a hard cap, whatever the hold
    /// and the guard measure (they can never trade places for long, review b7 #3).
    struct Budget: Equatable {
        static let perVisit = 8
        static let perSecond = 3
        private(set) var used = 0
        private var recent: [CFTimeInterval] = []

        mutating func allow(now: CFTimeInterval) -> Bool {
            recent.removeAll { now - $0 >= 1 }
            guard used < Self.perVisit, recent.count < Self.perSecond else { return false }
            used += 1
            recent.append(now)
            return true
        }
    }

    /// Which pages the guard watches: opt-in per page. The task page opens at its head with no
    /// scroll of its own (§15.5): never there.
    enum Page: Equatable {
        case chat
        case task
    }

    /// When the guard may act at all (Colo 5915): never on a task page, never during a stream
    /// motion of its own (a far jump, jump to latest, a send's lift, a landing, the keyboard, a
    /// scroll), and then only
    /// - while the visit is untouched (entered, the list not yet dragged or tapped) and held on
    ///   the end, or
    /// - when no message is on screen at all (parked in empty space).
    static func mayAct(page: Page, untouched: Bool, held: Bool, busy: Bool, parkedInEmptySpace: Bool) -> Bool {
        guard page == .chat, !busy else { return false }
        return (untouched && held) || parkedInEmptySpace
    }

    /// No message on screen: the visible band (between the insets) lies wholly past the end of
    /// the rows or above their start. The end is the marker's report only when it is fresh (laid
    /// out at this offset): an older page loaded above moves every row down, and a stale report
    /// then put a history reader "past the end" (review b7 #1). Otherwise the scroll view's
    /// content size.
    static func isParkedInEmptySpace(_ viewport: StreamViewport, end: StreamEnd?) -> Bool {
        guard viewport.height > 0, viewport.visible > 0 else { return false }
        let fresh = end.flatMap { isFresh($0, viewport) ? $0 : nil }
        let contentEnd = fresh?.content ?? viewport.contentHeight
        guard contentEnd > 0 else { return false }
        let top = viewport.offset + viewport.insetTop
        let bottom = viewport.offset + viewport.height - viewport.insetBottom
        return top >= contentEnd || bottom <= 0
    }
}
