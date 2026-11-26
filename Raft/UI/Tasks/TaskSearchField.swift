import SwiftUI
import UIKit

/// The task lists' search field (§15.3 / 41): the glass capsule of every search field (§14),
/// 44 high, `magnifyingglass` 17, clear button while there is text. It scrolls with the content
/// (not pinned) and has no Cancel circle beside it.
///
/// It takes focus only when the person asks for it (a tap, the clear button, or an assistive
/// technology activating it). The field is the first text field of its page, and focus came back
/// to it by itself: on the tab's first appearance, after a pushed task page was popped and after
/// the New task sheet was cancelled, raising the keyboard over the list. So an unfocused field
/// lets taps through to the capsule (which focuses it on purpose), any other focus is turned
/// down, and focus is let go when the page goes off screen so nothing restores it on return.
struct TaskSearchField: View {
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var prompt = L10n.t("ios_tasks_search", "Search tasks")
    /// Set by the person's tap until the field loses focus again.
    @State private var requested = false

    private func requestFocus() {
        requested = true
        focus.wrappedValue = true
    }

    /// VoiceOver, Switch Control and Full Keyboard Access focus the field without a tap.
    private var assistiveFocus: Bool {
        UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.raftTextPrimary)
                .accessibilityHidden(true)
            TextField(text: $text, prompt: Text(verbatim: prompt).foregroundStyle(Color.raftTextTertiary)) {
                Text(verbatim: prompt)
            }
            .font(.system(size: 17))
            .foregroundStyle(Color.raftTextPrimary)
            .focused(focus)
            // Unfocused, taps go to the capsule's own tap (a deliberate focus).
            .allowsHitTesting(focus.wrappedValue)
            .submitLabel(.search)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .accessibilityAddTraits(.isSearchField)
            .accessibilityIdentifier("tasks-search-field")
            .onChange(of: text) { _, value in
                if value.count > TaskQuery.maxSearchLength { text = String(value.prefix(TaskQuery.maxSearchLength)) }
            }
            if !text.isEmpty {
                Button {
                    text = ""
                    requestFocus()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color(uiColor: .systemBackground), Color.raftTextTertiary)
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(L10n.t("search_home_clear", "Clear")))
                .accessibilityIdentifier("tasks-search-clear")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, text.isEmpty ? 14 : 4)
        .frame(height: 44)
        .contentShape(Capsule())
        .onTapGesture { requestFocus() }
        .onChange(of: focus.wrappedValue) { _, focused in
            if !focused {
                requested = false
            } else if !requested && !assistiveFocus {
                focus.wrappedValue = false
            }
        }
        .onDisappear {
            requested = false
            focus.wrappedValue = false
        }
        .raftGlass(Capsule(), interactive: true)
        .padding(.horizontal, 16)
    }
}
