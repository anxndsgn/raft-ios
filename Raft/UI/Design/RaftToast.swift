import SwiftUI

/// What a toast says (§15.9). `.plain` is the old "Copied" pill (unchanged look); `.success` and
/// `.failure` carry an icon, and any toast may carry one action ("Open").
struct RaftToastItem: Identifiable, Equatable {
    enum Kind: Equatable, Sendable {
        case plain
        case success
        case failure
    }

    struct Action {
        var title: String
        var perform: @MainActor () -> Void
    }

    let id: UUID
    var text: String
    var subtitle: String?
    var kind: Kind
    var action: Action?
    /// 3 s, 5 s with an action; the plain pill keeps its old 2 s unless given one.
    var duration: Duration
    /// A chat list held on its end lifts its last rows above this toast while it shows (the
    /// question card's "Answer sent": over the card just answered, it covered "You answered").
    var keepsListClear = false
    /// Text up to three lines with the action on its own line under it, left-aligned (the action
    /// cards' "Open on the web" toasts, acard §9: their sentence is too long to share a line).
    var stacksAction = false
    /// Shown over this (global) line instead of at the usual place, with room for all its text:
    /// a notice about something in the composer must not lie on it.
    var line: CGFloat?
    /// The usual toast, 8pt over this (global) line: the composer's top, whatever its height.
    var floor: CGFloat?

    init(text: String, subtitle: String? = nil, kind: Kind = .plain, action: Action? = nil, duration: Duration? = nil) {
        id = UUID()
        self.text = text
        self.subtitle = subtitle
        self.kind = kind
        self.action = action
        self.duration = duration ?? (action != nil ? .seconds(5) : (kind == .plain ? .seconds(2) : .seconds(3)))
    }

    static func success(_ text: String, subtitle: String? = nil, action: Action? = nil, duration: Duration? = nil) -> RaftToastItem {
        RaftToastItem(text: text, subtitle: subtitle, kind: .success, action: action, duration: duration)
    }

    static func failure(_ text: String, subtitle: String? = nil, action: Action? = nil, duration: Duration? = nil) -> RaftToastItem {
        RaftToastItem(text: text, subtitle: subtitle, kind: .failure, action: action, duration: duration)
    }

    /// A failure about what is in the composer, over the composer's top. Two sentences: 7 s.
    static func above(_ line: CGFloat?, _ text: String) -> RaftToastItem {
        var item = failure(text, duration: .seconds(7))
        item.line = line
        return item
    }

    static func == (lhs: RaftToastItem, rhs: RaftToastItem) -> Bool {
        lhs.id == rhs.id && lhs.text == rhs.text && lhs.subtitle == rhs.subtitle && lhs.kind == rhs.kind && lhs.action?.title == rhs.action?.title
    }
}

/// The toast (§15.9): glass capsule 44 high, padding 16, at most screen − 64 wide; icon 15pt,
/// SG Medium 14 text (two lines), SG Bold 14 underlined action. Comes up 12pt with opacity
/// (`.snappy(0.25)`, opacity only with Reduce Motion); swipe down closes it. VoiceOver hears it,
/// and a toast with an action takes focus. `RootView` shows it at bottom 110 (fixed for now, §8).
struct RaftToast: View {
    let item: RaftToastItem
    var onDismiss: () -> Void = {}

    @AccessibilityFocusState private var focused: Bool
    @State private var drag: CGFloat = 0

    var body: some View {
        Group {
            if item.kind == .plain && item.action == nil {
                ToastPill(text: item.text)
            } else {
                capsule
            }
        }
        .offset(y: max(0, drag))
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { drag = $0.translation.height }
                .onEnded { value in
                    if value.translation.height > 24 || value.predictedEndTranslation.height > 60 {
                        onDismiss()
                    } else {
                        withAnimation(.snappy(duration: 0.25)) { drag = 0 }
                    }
                }
        )
        .task(id: item.id) {
            drag = 0
            let spoken = [item.text, item.subtitle].compactMap { $0 }.joined(separator: ". ")
            AccessibilityNotification.Announcement(spoken).post()
            if item.action != nil {
                try? await Task.sleep(for: .milliseconds(300))
                focused = true
            }
        }
    }

    @ViewBuilder
    private var capsule: some View {
        if item.stacksAction, let action = item.action {
            stacked(action)
        } else {
            inline
        }
    }

    /// acard §9: icon beside up to three lines of text, the action on a line of its own under
    /// them; padding 12/16, corner 22.
    private func stacked(_ action: RaftToastItem.Action) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if let icon {
                Image(systemName: icon.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(icon.color)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: item.text)
                    .raftFont(.grotesk(RaftFont.medium, 14, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    action.perform()
                    onDismiss()
                } label: {
                    Text(verbatim: action.title)
                        .raftFont(.grotesk(RaftFont.bold, 14, relativeTo: .subheadline))
                        .underline(true, color: .raftTextPrimary)
                        .foregroundStyle(Color.raftTextPrimary)
                        .frame(minHeight: 32, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityFocused($focused)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .raftGlass(AnyShape(RoundedRectangle(cornerRadius: 22, style: .continuous)))
        .accessibilityElement(children: .contain)
    }

    private var inline: some View {
        HStack(spacing: 12) {
            if let icon {
                Image(systemName: icon.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(icon.color)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.text)
                    .raftFont(.grotesk(RaftFont.medium, 14, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(item.line == nil ? 2 : 6)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle = item.subtitle, !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .raftFont(.footnote)
                        .foregroundStyle(Color.raftTextSecondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let action = item.action {
                Button {
                    action.perform()
                    onDismiss()
                } label: {
                    Text(verbatim: action.title)
                        .raftFont(.grotesk(RaftFont.bold, 14, relativeTo: .subheadline))
                        .underline(true, color: .raftTextPrimary)
                        .baselineOffset(0)
                        .foregroundStyle(Color.raftTextPrimary)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityFocused($focused)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, isCapsule ? 0 : 10)
        .frame(minHeight: 44)
        .raftGlass(isCapsule ? AnyShape(Capsule()) : AnyShape(RoundedRectangle(cornerRadius: 20, style: .continuous)))
        .accessibilityElement(children: .contain)
    }

    private var isCapsule: Bool { item.subtitle == nil && item.line == nil }

    private var icon: (name: String, color: Color)? {
        switch item.kind {
        case .plain: nil
        case .success: ("checkmark.circle.fill", .taskDone)
        case .failure: ("exclamationmark.circle.fill", .raftDanger)
        }
    }
}

/// Where the toast sits and how it moves in.
struct RaftToastOverlay: ViewModifier {
    /// Whether this overlay's toast is the one the chat list keeps its end clear of
    /// (`RaftToastItem.keepsListClear`): the root's, over the chat. A sheet's own overlay draws
    /// the same toast at its own place (above AddMembersSheet's button bar, 62pt higher) and,
    /// writing last as the sheet went, left the list lifted that much too far until the toast
    /// left (an action card done from its sheet).
    var reportsTop = false

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The bottom the toasts stand on, in global space.
    @State private var bottom: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .overlay {
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { bottom = $0 }
            }
            .overlay(alignment: .bottom) {
                if let toast = model.toast {
                    // Padding 32 a side: at most screen − 64 wide.
                    RaftToast(item: toast) { model.dismissToast(id: toast.id) }
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { top in
                            guard reportsTop else { return }
                            model.toastTop = toast.keepsListClear && model.toast?.id == toast.id ? top : nil
                        }
                        .padding(.horizontal, 32)
                        .padding(.bottom, padding(toast))
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 12)))
                        .id(toast.id)
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.2) : .snappy(duration: 0.25), value: model.toast)
    }

    private func padding(_ toast: RaftToastItem) -> CGFloat {
        if let floor = toast.floor { return max(8, bottom - floor + 8) }
        return toast.line.map { max(110, bottom - $0 + 10) } ?? 110
    }
}
