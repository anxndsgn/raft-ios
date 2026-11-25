import SwiftUI

/// The task lists' search field (§15.3 / 41): the glass capsule of every search field (§14),
/// 44 high, `magnifyingglass` 17, clear button while there is text. It scrolls with the content
/// (not pinned) and has no Cancel circle beside it.
struct TaskSearchField: View {
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var prompt = L10n.t("ios_tasks_search", "Search tasks")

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
                    focus.wrappedValue = true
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
        .onTapGesture { focus.wrappedValue = true }
        .raftGlass(Capsule(), interactive: true)
        .padding(.horizontal, 16)
    }
}
