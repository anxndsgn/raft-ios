import QuickLook
import SwiftUI

// MARK: Long-press actions (§3-12)

/// One action in the long-press menu.
struct MessageMenuItem: Identifiable {
    let id: String
    let title: String
    let systemImage: String
    var destructive = false
    let action: () -> Void
}

/// What the overlay lifts: the row, where it was, and what can be done with it.
struct MessageActionTarget: Identifiable {
    let id = UUID()
    let row: MessageRowModel
    let frame: CGRect
    let context: ChatContext
    /// Quick reactions are offered (sent messages only).
    var reactionsEnabled: Bool
    var items: [MessageMenuItem]
    var react: (String) -> Void
    var moreReactions: () -> Void
    /// The row was a continued message (no avatar, no header): the card draws it the same way,
    /// so it lifts from exactly the frame it had in the list. Filled in by `present` from the
    /// press the row reported (`MessageInteractions.pressed`).
    var continuation = false
}

/// The state long-press, Quick Look, the emoji keyboard and the failure alert share on one
/// conversation screen.
@MainActor
@Observable
final class MessageInteractions {
    var target: MessageActionTarget?
    /// The message the emoji keyboard reacts to.
    var emojiMessageId: String?
    var emojiActive = false
    var previewURL: URL?
    var failureDetail: String?
    var showsFailureDetail = false
    var highlightedId: String?
    var liftCount = 0
    /// The message the overlay has lifted: its list row is hidden while the card stands in for
    /// it, and shown again once the card is back on its frame (12b-A6).
    var liftedId: String?
    /// Not observed: the lifted row's current frame (`.global`), kept up to date by the hidden
    /// row, so the card returns to where the row is now.
    @ObservationIgnored var liftedFrame: CGRect?
    /// Not observed: the row that was just long-pressed and whether it was a continued message.
    @ObservationIgnored var pressed: (id: String, continuation: Bool)?

    func present(_ target: MessageActionTarget) {
        liftCount += 1
        var target = target
        if let pressed, pressed.id == target.row.id { target.continuation = pressed.continuation }
        pressed = nil
        overlayPresented = true
        emojiPending = false
        liftedFrame = target.frame
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { self.target = target }
    }

    /// Shows the list row again under the card (no animation).
    func unhideLifted() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { liftedId = nil }
    }

    func dismissOverlay() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            liftedId = nil
            target = nil
        }
    }

    func pickEmoji(for messageId: String) {
        emojiMessageId = messageId
        // From the long-press overlay: its full-screen cover is still up while it animates
        // closed, and UIKit's dismissal hands first responder back to whatever held it before
        // the cover, which resigned the emoji field at once (keyboard flashed up and down,
        // XIN 6159). Open the keyboard only once the cover is gone (`overlayDidDismiss`).
        if target != nil || overlayPresented {
            emojiPending = true
        } else {
            emojiActive = true
        }
    }

    /// The overlay's full-screen cover was asked to show and has not finished dismissing.
    @ObservationIgnored var overlayPresented = false
    /// An emoji pick asked for while the overlay was still up.
    @ObservationIgnored var emojiPending = false

    /// Closes the reaction keyboard without reacting.
    func closeEmoji() {
        guard emojiActive else { return }
        emojiActive = false
        emojiMessageId = nil
    }

    func overlayDidDismiss() {
        overlayPresented = false
        guard emojiPending else { return }
        emojiPending = false
        emojiActive = true
    }

    func showFailure(_ reason: String) {
        failureDetail = reason
        showsFailureDetail = true
    }

    /// Highlights the focused message (search, Activity → message): held 1.2s, then the row
    /// fades it out over 0.8s (at once with Reduce Motion, `MessageRowView`).
    func flash(_ entryId: String) {
        highlightedId = entryId
        Task { [weak self] in
            try? await Task.sleep(for: Self.flashHold)
            guard self?.highlightedId == entryId else { return }
            self?.highlightedId = nil
        }
    }

    private static var flashHold: Duration {
        #if DEBUG
        // The design review screenshot of 29c needs the flash on screen.
        if PreviewGallery.screen == "29c" { return .seconds(600) }
        #endif
        return .milliseconds(1200)
    }
}

extension View {
    /// The long-press overlay, emoji keyboard, Quick Look and failure alert of a conversation.
    func messageInteractions(_ interactions: MessageInteractions, react: @escaping (String, String) -> Void) -> some View {
        modifier(MessageInteractionsModifier(interactions: interactions, react: react))
    }
}

private struct MessageInteractionsModifier: ViewModifier {
    @Bindable var interactions: MessageInteractions
    let react: (String, String) -> Void

    func body(content: Content) -> some View {
        content
            .background(alignment: .bottomLeading) {
                EmojiPickerField(isActive: $interactions.emojiActive) { emoji in
                    if let id = interactions.emojiMessageId { react(id, emoji) }
                    interactions.emojiMessageId = nil
                }
                .frame(width: 1, height: 1)
                .accessibilityHidden(true)
            }
            .overlay {
                // The reaction keyboard has no field on screen to tap away from: a tap, a scroll
                // or a swipe down on the conversation closes it (it reacts to nothing).
                if interactions.emojiActive {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { interactions.closeEmoji() }
                        .gesture(DragGesture(minimumDistance: 6).onChanged { _ in interactions.closeEmoji() })
                        .accessibilityHidden(true)
                        .accessibilityIdentifier("emoji-dismiss-layer")
                }
            }
            .environment(interactions)
            .fullScreenCover(item: $interactions.target, onDismiss: { interactions.overlayDidDismiss() }) { target in
                MessageActionsOverlay(target: target, interactions: interactions) {
                    interactions.dismissOverlay()
                }
                .presentationBackground(.clear)
            }
            .sensoryFeedback(.impact(weight: .medium), trigger: interactions.liftCount)
            .quickLookPreview($interactions.previewURL)
            .alert(L10n.t("thread_send_failure_details", "Details"), isPresented: $interactions.showsFailureDetail) {
                Button(L10n.t("common_ok", "OK"), role: .cancel) {}
            } message: {
                Text(verbatim: L10n.f("thread_send_failure_summary", "Send failed: %1$@", interactions.failureDetail ?? ""))
            }
    }
}

/// Dim layer, quick reactions, the lifted message and the action menu (12b-A, XIN 5817).
///
/// The card starts on the pressed row's own frame (the row is hidden under it) and lifts in
/// place: only the lift shadow fades in (no scale, so the card keeps its 10pt from the content
/// area's edges lifted too). It moves only when it would not fit
/// between the reaction bar and the menu, and then only by the overflow; a message taller than
/// that space is cut to it (its start kept, the last 32pt fading out). Translation, lift, dim,
/// reaction bar and menu all ride one spring; closing runs it back to the row's frame, then
/// shows the row again.
struct MessageActionsOverlay: View {
    let target: MessageActionTarget
    let interactions: MessageInteractions
    let dismiss: () -> Void

    static let quickReactions = ["👍", "❤️", "🎉", "👀", "🔥", "😂"]
    static let spring = Animation.spring(duration: 0.35, bounce: 0.12)

    /// The card's edge sits 10pt inside the row's (the screen's edges on iPhone; on the folded Duo
    /// the content area's left edge and the side rail), with 6pt of padding: the message's text
    /// stays exactly where it was in the list (the row's own 16pt inset) and wraps the same.
    static let cardInset: CGFloat = 10
    static let cardPadding = EdgeInsets(top: 12, leading: 6, bottom: 12, trailing: 6)
    /// The menu's width: its widest row on one line, from 250 to 300. Only a row that does not
    /// fit in 300 (long translations, large text) wraps; the others stay on one line.
    nonisolated static let menuMinWidth: CGFloat = 250
    nonisolated static let menuMaxWidth: CGFloat = 300
    nonisolated static let menuPadding: CGFloat = 6

    /// The menu's outer width for rows whose widest one-line width is `widestRow`.
    nonisolated static func menuWidth(widestRow: CGFloat) -> CGFloat {
        min(max(widestRow + menuPadding * 2, menuMinWidth), menuMaxWidth)
    }
    /// The list row's horizontal padding (`MessageRowView`).
    static let rowPadding: CGFloat = 16
    static let reactionBarHeight: CGFloat = 56
    static let gap: CGFloat = 10
    static let fadeHeight: CGFloat = 32

    @State private var shown = false
    /// The row's frame the card closes to (the live one, read when closing).
    @State private var homeFrame: CGRect?
    @State private var closing = false
    /// The card's opacity: at the end it fades over the row it matches, so the bars the card
    /// covered on its home frame (composer, title) come back softly instead of popping.
    @State private var cardOpacity: Double = 1
    /// The menu's own size (its rows, wrapped at large text), once laid out; until then the
    /// layout estimates rows × 46.
    @State private var menuSize: CGSize?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(Workspace.self) private var workspace: Workspace?
    @AppStorage(MessageCollapse.storageKey) private var collapsesLong = false

    private var windowInsets: UIEdgeInsets {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene?.keyWindow?.safeAreaInsets ?? .zero
    }

    private var animation: Animation { reduceMotion ? .easeOut(duration: 0.2) : Self.spring }

    var body: some View {
        GeometryReader { proxy in
            let layout = Self.layout(
                rowFrame: homeFrame ?? target.frame,
                screen: proxy.size,
                insets: windowInsets,
                menuRows: target.items.count,
                menuHeight: menuSize?.height,
                reactions: target.reactionsEnabled
            )
            let card = shown ? layout.lifted : layout.home
            let contentHeight = shown ? layout.liftedContentHeight : layout.homeContentHeight
            let popScale: CGFloat = shown || reduceMotion ? 1 : 0.9
            ZStack(alignment: .topLeading) {
                dimLayer
                    .onTapGesture(perform: close)
                    .accessibilityAction(.escape, close)
                if target.reactionsEnabled {
                    reactionBar
                        .scaleEffect(popScale, anchor: .bottomLeading)
                        .opacity(shown ? 1 : 0)
                        .offset(x: card.minX + 14, y: card.minY - Self.gap - Self.reactionBarHeight)
                }
                cardView(width: card.width, contentWidth: layout.contentWidth, contentHeight: contentHeight, cut: layout.isCut)
                    .opacity(cardOpacity)
                    .offset(x: card.minX, y: card.minY)
                menu(height: layout.menuHeight, scrolls: layout.menuScrolls)
                    .scaleEffect(popScale, anchor: .topLeading)
                    .opacity(shown ? 1 : 0)
                    .offset(x: card.minX + 14, y: card.maxY + Self.gap)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .accessibilityAddTraits(.isModal)
        .onAppear {
            withAnimation(animation) { shown = true }
            // The row goes once the card is drawn over it (a frame later), never before.
            Task { @MainActor in
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { interactions.liftedId = target.row.id }
            }
        }
    }

    struct Layout: Equatable {
        /// The card where the row is (its first and last frame).
        var home: CGRect
        /// The card lifted: moved only by what does not fit, cut to the space when taller.
        var lifted: CGRect
        var contentWidth: CGFloat
        var homeContentHeight: CGFloat
        var liftedContentHeight: CGFloat
        var isCut: Bool
        /// The menu's height on screen: its own, or what is left beside a card cut to its least
        /// (rows wrapped at large text on a short screen), and then it scrolls.
        var menuHeight: CGFloat
        var menuScrolls: Bool
    }

    /// 12b-A2…4. The space for the card: from the safe area's top + 8 + the reaction bar (56) +
    /// 10, to the screen's bottom − the safe area's bottom − 8 − the menu − 10. The menu is
    /// `menuHeight` when it has been measured, else rows × 46 + 12; it never takes more than
    /// leaves the card its least height (64), so all of it stays on screen.
    static func layout(rowFrame: CGRect, screen: CGSize, insets: UIEdgeInsets, menuRows: Int, menuHeight measuredMenu: CGFloat? = nil, reactions: Bool) -> Layout {
        let padding = cardPadding
        let home = CGRect(
            x: rowFrame.minX + cardInset,
            y: rowFrame.minY - padding.top,
            width: max(0, rowFrame.width - cardInset * 2),
            height: rowFrame.height + padding.top + padding.bottom
        )
        let leastCard = padding.top + padding.bottom + 40
        let top = insets.top + 8 + (reactions ? reactionBarHeight + gap : 0)
        let limit = screen.height - insets.bottom - 8
        let fullMenu = measuredMenu ?? CGFloat(menuRows) * 46 + 12
        let menuRoom = max(46 * 2 + menuPadding * 2, limit - gap - leastCard - top)
        let menuHeight = min(fullMenu, menuRoom)
        let bottom = limit - menuHeight - gap
        let space = max(leastCard, bottom - top)
        let height = min(home.height, space)
        var y = home.minY
        if y + height > bottom { y = bottom - height }
        if y < top { y = top }
        let lifted = CGRect(x: home.minX, y: y, width: home.width, height: height)
        let vertical = padding.top + padding.bottom
        return Layout(
            home: home,
            lifted: lifted,
            contentWidth: max(0, rowFrame.width - rowPadding * 2),
            homeContentHeight: rowFrame.height,
            liftedContentHeight: max(0, height - vertical),
            isCut: height < home.height - 0.5,
            menuHeight: menuHeight,
            menuScrolls: fullMenu > menuHeight + 0.5
        )
    }

    private var dimLayer: some View {
        Group {
            if reduceTransparency {
                Color.raftInk.opacity(0.45)
            } else {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(Color.raftInk.opacity(0.18))
            }
        }
        .opacity(shown ? 1 : 0)
        .ignoresSafeArea()
    }

    private func close() {
        guard !closing else { return }
        closing = true
        // Back to where the row is now (the keyboard may have gone down meanwhile).
        let live = interactions.liftedFrame ?? target.frame
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { homeFrame = live }
        withAnimation(animation) {
            shown = false
        } completion: {
            // The row first, under the card on the same frame; then the card fades over it and
            // the overlay goes.
            interactions.unhideLifted()
            withAnimation(.easeOut(duration: 0.12)) {
                cardOpacity = 0
            } completion: {
                dismiss()
            }
        }
    }

    // MARK: Pieces

    private var reactionBar: some View {
        let mine = Set(target.row.reactions.filter { $0.reactorIds.contains(target.context.currentUserId) }.map(\.emoji))
        return HStack(spacing: 2) {
            ForEach(Self.quickReactions, id: \.self) { emoji in
                Button {
                    target.react(emoji)
                    close()
                } label: {
                    Text(verbatim: emoji)
                        .font(.system(size: 26))
                        .frame(width: 42, height: 42)
                        .background {
                            if mine.contains(emoji) { Circle().fill(Color.raftHighlight) }
                        }
                }
                .buttonStyle(EmojiPressStyle())
                .accessibilityLabel(Text(verbatim: emoji))
                .accessibilityAddTraits(mine.contains(emoji) ? .isSelected : [])
            }
            Button {
                close()
                target.moreReactions()
            } label: {
                Image(systemName: "face.smiling")
                    .font(.system(size: 22))
                    .foregroundStyle(Color.raftTextSecondary)
                    .frame(width: 42, height: 42)
            }
            .buttonStyle(EmojiPressStyle())
            .accessibilityLabel(Text(L10n.t("thread_action_add_reaction", "Add reaction")))
        }
        .padding(.horizontal, 8)
        .frame(height: 56)
        .raftGlass(Capsule(), interactive: true)
    }

    /// The target is folded in the list now (the setting on, its body over the trigger, not opened).
    private var foldedOnScreen: Bool {
        guard collapsesLong, let store = workspace?.collapse else { return false }
        let key = target.row.message?.id ?? target.row.id
        return store.isFoldable(key) && !store.isExpanded(key)
    }

    private func cardView(width: CGFloat, contentWidth: CGFloat, contentHeight: CGFloat, cut: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return MessageRowView(
            row: target.row,
            context: target.context,
            continuation: target.continuation,
            showsAddReaction: false,
            interactive: false,
            horizontalPadding: 0
        )
        // §23.8: a message folded on screen is lifted folded (its fade and Show more, inert),
        // drawn by the Litext body as in the list.
        // §24: a message with quotes is drawn as in the list too (its quote blocks, the reply's
        // whole body), not as the plain text's `>` lines.
        .environment(\.litextMessageBody, foldedOnScreen || QuoteDisplay.mayQuote(target.row.text))
        .allowsHitTesting(false)
        .frame(width: contentWidth, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        // Cut to the space, the message's start kept; the last 32pt fade into the card.
        .frame(width: contentWidth, height: contentHeight, alignment: .top)
        .clipped()
        .overlay(alignment: .bottom) {
            LinearGradient(colors: [Color.raftCanvas.opacity(0), Color.raftCanvas], startPoint: .top, endPoint: .bottom)
                .frame(height: min(Self.fadeHeight, contentHeight))
                .opacity(cut && shown ? 1 : 0)
        }
        .padding(Self.cardPadding)
        .frame(width: width, alignment: .topLeading)
        // On its home frame the card's surface is not there yet: its padding would cover the
        // edges of the rows above and below. It fills in with the lift.
        .background(Color.raftCanvas.opacity(shown ? 1 : 0), in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.black.opacity(shown ? 0.06 : 0), lineWidth: 0.5))
        // `shadowLift`: the whole lift (no scale). In with the lift, out with the same spring.
        .shadow(color: Color.black.opacity(shown ? 0.18 : 0), radius: 20, y: 18)
        .accessibilityHidden(true)
    }

    /// The menu, its own size; capped (`height` < its own) it scrolls inside the same glass.
    @ViewBuilder
    private func menu(height: CGFloat, scrolls: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        if scrolls {
            ScrollView(.vertical) { menuRows }
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: menuSize?.width, height: height)
                .clipShape(shape)
                .raftGlass(shape)
        } else {
            menuRows.raftGlass(shape)
        }
    }

    private var menuRows: some View {
        MenuColumn {
            ForEach(target.items) { item in
                Button {
                    close()
                    item.action()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: item.systemImage)
                            .font(.system(size: 20))
                            .frame(width: 24)
                        Text(verbatim: item.title)
                            .raftFont(.rowTitleMedium)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(item.destructive ? Color.raftDanger : Color.raftTextPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .frame(minHeight: 46)
                    .contentShape(.rect(cornerRadius: 16))
                }
                .buttonStyle(MenuRowStyle())
                .accessibilityIdentifier("message-action-\(item.id)")
            }
        }
        .padding(Self.menuPadding)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            // Retargets the lift with the same spring when it lands mid-way.
            withAnimation(shown ? animation : nil) { menuSize = size }
        }
    }
}

/// The menu's rows, as wide as the widest one on a single line (`MessageActionsOverlay.menuWidth`),
/// stacked; a row wider than the cap is offered the cap and wraps.
private struct MenuColumn: Layout {
    private func width(_ subviews: Subviews) -> CGFloat {
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return MessageActionsOverlay.menuWidth(widestRow: widest) - MessageActionsOverlay.menuPadding * 2
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = width(subviews)
        let height = subviews.reduce(0) { $0 + $1.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for subview in subviews {
            let height = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
            subview.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height
        }
    }
}

private struct EmojiPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Circle().fill(Color.raftInk.opacity(configuration.isPressed ? 0.07 : 0)))
            .scaleEffect(configuration.isPressed ? 1.12 : 1)
            .animation(.spring(duration: 0.2), value: configuration.isPressed)
    }
}

private struct MenuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.raftTextPrimary.opacity(configuration.isPressed ? 0.07 : 0)))
    }
}

// MARK: Links

enum Permalink {
    /// `https://<web>/s/<server>/channel|dm/<channelId>?msg=<id>` (a reply adds
    /// `thread=<threadChannelId>:<parentId>`), as the web app builds them.
    static func message(base: URL, serverSlug: String?, channelId: String, isDirectMessage: Bool, messageId: String, thread: (channelId: String, parentId: String)? = nil) -> URL {
        var url = base
        if let serverSlug, !serverSlug.isEmpty { url = url.appending(path: "s/\(serverSlug)") }
        url = url.appending(path: "\(isDirectMessage ? "dm" : "channel")/\(channelId)")
        var items: [URLQueryItem] = []
        if let thread { items.append(URLQueryItem(name: "thread", value: "\(thread.channelId):\(thread.parentId)")) }
        items.append(URLQueryItem(name: "msg", value: messageId))
        return url.appending(queryItems: items)
    }
}
