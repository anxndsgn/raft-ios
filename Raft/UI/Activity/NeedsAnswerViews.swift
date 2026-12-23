import SwiftUI

/// "Needs your answer": on Activity rows, thread previews and task chips. Read as part of the
/// row it is on (`text`), never on its own.
struct NeedsAnswerTag: View {
    nonisolated static var text: String { L10n.t("question_needs_you_tag", "Needs your answer") }

    private static let font = RaftFont(name: RaftFont.semibold, size: 11, lineHeight: 16, relativeTo: .caption2)
    @ScaledMetric(relativeTo: .caption2) private var height: CGFloat = 20

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Text(verbatim: Self.text)
            .raftFont(Self.font)
            .foregroundStyle(Color.raftMineCount)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .frame(height: height)
            .background(Color.raftHighlight, in: shape)
            .overlay(shape.strokeBorder(Color.raftHighlightStroke, lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// "3 to answer" over Activity's segments: a tap shows only what waits, another shows it all.
struct ToAnswerFilterRow: View {
    let count: Int
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: toggle) {
            HStack(spacing: 8) {
                Image(systemName: "questionmark.bubble")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(isOn ? Color.raftMineCount : Color.raftTextSecondary)
                    .accessibilityHidden(true)
                Text(verbatim: L10n.f("activity_questions_pending", "%1$lld to answer", Int64(count)))
                    .raftFont(.chipLabel)
                    .foregroundStyle(isOn ? Color.raftMineCount : Color.raftTextPrimary)
                    .contentTransition(.numericText(value: Double(count)))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(isOn ? Color.raftHighlight : Color.raftCard, in: shape)
            .overlay(shape.strokeBorder(isOn ? Color.raftHighlightStroke : Color.raftHairline, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityHint(Text(verbatim: hint))
        .accessibilityIdentifier("activity-to-answer")
    }

    private var hint: String {
        isOn
            ? L10n.t("activity_questions_pending_on_hint_a11y", "Shows everything again")
            : L10n.t("activity_questions_pending_hint_a11y", "Shows only items that need your answer")
    }
}
