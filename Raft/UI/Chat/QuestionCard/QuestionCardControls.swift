import SwiftUI

// The card's controls (qcard-spec §4.3–§4.6, §12.4): option chips in a flow, option rows with a
// radio or a checkbox, the Other… field, and the pink Answer button with its disabled look.

// MARK: Chips (§4.3)

/// Chips left to right, wrapping (8 apart, lines 8 apart). A chip wider than the card is offered
/// the card's width (its label wraps).
struct QuestionChipFlow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var maxX: CGFloat = 0
        for subview in subviews {
            let size = Self.size(of: subview, width: width)
            if x > 0, x + size.width > width {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for subview in subviews {
            let size = Self.size(of: subview, width: bounds.width)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += lineHeight + lineSpacing
                x = bounds.minX
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }

    private static func size(of subview: LayoutSubview, width: CGFloat) -> CGSize {
        let ideal = subview.sizeThatFits(.unspecified)
        guard ideal.width > width, width.isFinite else { return ideal }
        return subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }
}

/// The chips' and the Answer button's outline: a capsule up to two lines of label, then corners
/// that stop growing, so the lines of a long option never run into them.
struct QuestionButtonShape: InsettableShape {
    /// Half a two-line chip's height at the default text size.
    static let maxRadius: CGFloat = 28

    var radius: CGFloat
    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let inner = rect.insetBy(dx: insetAmount, dy: insetAmount)
        if min(rect.width, rect.height) / 2 <= radius { return Capsule().path(in: inner) }
        return RoundedRectangle(cornerRadius: max(0, radius - insetAmount), style: .continuous).path(in: inner)
    }

    func inset(by amount: CGFloat) -> QuestionButtonShape {
        QuestionButtonShape(radius: radius, insetAmount: insetAmount + amount)
    }
}

/// An option chip: min 36 high, 8 × 14 inside, SemiBold 15/20 (Other… Medium, secondary), as many
/// lines as its label takes (from accessibility1 chips take the card's width).
struct QuestionChip: View {
    let label: String
    let chosen: Bool
    let isOther: Bool
    let enabled: Bool
    var fullWidth = false
    var hint: String?
    let action: () -> Void

    @ScaledMetric(relativeTo: .subheadline) private var minHeight: CGFloat = 36

    var body: some View {
        Button(action: action) {
            Text(verbatim: label)
                .raftFont(isOther ? .qcardOption : .chipLabel)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 8)
                .padding(.horizontal, 14)
                .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: minHeight, alignment: .leading)
        }
        .buttonStyle(QuestionChipStyle(chosen: chosen, isOther: isOther))
        .disabled(!enabled)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityHint(Text(verbatim: hint ?? ""))
    }
}

/// Default: card fill, 1.5 ink ring. Pressed or chosen: pink, ink text and ring (both schemes).
/// Disabled and not chosen: no fill, a 1pt divider ring, tertiary text.
struct QuestionChipStyle: ButtonStyle {
    let chosen: Bool
    let isOther: Bool

    @Environment(\.isEnabled) private var isEnabled
    @ScaledMetric(relativeTo: .subheadline) private var maxRadius = QuestionButtonShape.maxRadius

    func makeBody(configuration: Configuration) -> some View {
        let pink = chosen || (configuration.isPressed && isEnabled)
        let text: Color = pink ? .raftInk : !isEnabled ? .raftTextTertiary : isOther ? .raftTextSecondary : .raftTextPrimary
        let fill: Color = pink ? .raftPink : isEnabled ? .raftCard : .clear
        let ring: Color = pink ? .raftInk : isEnabled ? .qcardRing : .raftDivider
        let w = pink || isEnabled ? RaftLine.ink : RaftLine.width(1)
        let shape = QuestionButtonShape(radius: maxRadius)
        return configuration.label
            .foregroundStyle(text)
            .background {
                if fill == .clear {
                    shape.strokeBorder(ring, lineWidth: w)
                } else {
                    ZStack {
                        shape.fill(ring)
                        shape.inset(by: w).fill(fill)
                    }
                }
            }
            .contentShape(shape)
    }
}

// MARK: Rows (§4.4)

/// One choice question's options in a rounded group (the card: `raftCard`; the sheet:
/// `raftTaskBlock`), Other… last, its field under it when chosen.
struct QuestionOptionGroup: View {
    let question: CardQuestion
    let session: QuestionCardSession
    let enabled: Bool
    /// Read-only: why the options are dimmed (VoiceOver).
    var hint: String?
    var background: Color = .raftCard
    var focus: FocusState<String?>.Binding
    var haptic: () -> Void = {}

    @ScaledMetric(relativeTo: .subheadline) private var markSide: CGFloat = 22

    private var mark: QuestionMark.Kind { question.kind == .multiple ? .checkbox : .radio }
    private var range: ClosedRange<Int> { QuestionCardRules.itemRange(question) }
    private var otherOn: Bool { session.draft.otherOn.contains(question.id) }
    /// Multiple choice at its maximum: unticked rows are dimmed.
    private var full: Bool {
        question.kind == .multiple && session.draft.choices(question.id).count + (otherOn ? 1 : 0) >= range.upperBound
    }
    /// Separators and the Other… field start under the text (x = 44 at the default size).
    private var textInset: CGFloat { 12 + markSide + 10 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(question.options.enumerated()), id: \.element.value) { index, option in
                if index > 0 { separator }
                let chosen = session.draft.isChosen(question.id, option.value)
                QuestionOptionRow(
                    label: option.label,
                    mark: mark,
                    chosen: chosen,
                    isOther: false,
                    enabled: enabled && (chosen || !full),
                    hint: hint
                ) {
                    tap(option.value)
                }
            }
            if question.offersOther {
                separator
                QuestionOptionRow(
                    label: L10n.t("actionCard.question.other", "Other…"),
                    mark: mark,
                    chosen: otherOn,
                    isOther: true,
                    enabled: enabled && (otherOn || !full),
                    hint: hint ?? (enabled ? L10n.t("qcard_a11y_other_hint", "Lets you write your own answer") : nil)
                ) {
                    tapOther()
                }
                if otherOn {
                    QuestionOtherField(question: question, text: otherText, enabled: enabled, focus: focus)
                        .padding(.leading, textInset)
                        .padding(.trailing, 12)
                        .padding(.bottom, 12)
                }
            }
        }
        .background(background, in: shape)
        .clipShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: question.text))
    }

    private var separator: some View {
        Rectangle()
            .fill(Color.raftHairline)
            .frame(height: 0.5)
            .padding(.leading, textInset)
            .accessibilityHidden(true)
    }

    private func tap(_ value: String) {
        guard enabled else { return }
        if question.kind == .multiple {
            session.draft.toggle(question.id, value, max: range.upperBound)
        } else {
            guard !session.draft.isChosen(question.id, value) || otherOn else { return }
            session.draft.choose(question.id, value)
            if focus.wrappedValue == question.id { focus.wrappedValue = nil }
        }
        haptic()
    }

    private func tapOther() {
        guard enabled else { return }
        if question.kind == .single, otherOn { return }
        session.draft.toggleOther(question.id, single: question.kind == .single, max: range.upperBound)
        focus.wrappedValue = session.draft.otherOn.contains(question.id) ? question.id : nil
        haptic()
    }

    private var otherText: Binding<String> {
        Binding(
            get: { session.draft.otherText[question.id] ?? "" },
            set: { session.draft.otherText[question.id] = String($0.prefix(question.otherMaxLength)) }
        )
    }
}

/// A row: min 44, 10 × 12 inside, a 22 mark then the label (Medium 15/20, no line limit).
struct QuestionOptionRow: View {
    let label: String
    let mark: QuestionMark.Kind
    let chosen: Bool
    let isOther: Bool
    let enabled: Bool
    var hint: String?
    let action: () -> Void

    @ScaledMetric(relativeTo: .subheadline) private var markSide: CGFloat = 22
    @ScaledMetric(relativeTo: .subheadline) private var lineHeight: CGFloat = 20
    @ScaledMetric(relativeTo: .subheadline) private var minHeight: CGFloat = 44

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                QuestionMark(kind: mark, chosen: chosen, enabled: enabled, side: markSide)
                    // Centred on the first line.
                    .padding(.top, (lineHeight - markSide) / 2)
                Text(verbatim: label)
                    .raftFont(.qcardOption)
                    .foregroundStyle(!enabled && !chosen ? Color.raftTextTertiary : isOther ? Color.raftTextSecondary : Color.raftTextPrimary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(QuestionRowStyle())
        .disabled(!enabled)
        .accessibilityAddTraits(mark == .checkbox ? .isToggle : [])
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityHint(Text(verbatim: hint ?? ""))
    }
}

/// Rows darken to `raftFill` while pressed.
struct QuestionRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.raftFill : Color.clear)
    }
}

/// Radio: a 22 circle, ink ring, card fill; chosen: pink with an 8pt ink dot. Checkbox: 20 square
/// (radius 4) in the same 22; chosen: pink with an ink tick.
struct QuestionMark: View {
    enum Kind: Equatable {
        case radio
        case checkbox
    }

    let kind: Kind
    let chosen: Bool
    let enabled: Bool
    let side: CGFloat

    private var ring: Color { chosen ? .raftInk : enabled ? .qcardRing : .raftDivider }
    private var fill: Color { chosen ? .raftPink : .raftCard }

    var body: some View {
        let w = chosen || enabled ? RaftLine.ink : RaftLine.width(1)
        Group {
            switch kind {
            case .radio:
                ZStack {
                    Circle().fill(ring)
                    Circle().fill(fill).padding(w)
                    if chosen {
                        Circle().fill(Color.raftInk).frame(width: side * 8 / 22, height: side * 8 / 22)
                    }
                }
                .frame(width: side, height: side)
            case .checkbox:
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous).fill(ring)
                    RoundedRectangle(cornerRadius: max(0, 4 - w), style: .continuous).fill(fill).padding(w)
                    if chosen {
                        Image(systemName: "checkmark")
                            .font(.system(size: side * 12 / 22, weight: .heavy))
                            .foregroundStyle(Color.raftInk)
                    }
                }
                .frame(width: side - 2, height: side - 2)
                .padding(1)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: Other… (§4.5)

/// One line, 40 high, radius 10, card fill; a faint ring, focused a 1.5 ink ring with a 4pt
/// yellow glow. At most `other.maxLength` characters (the binding cuts the rest).
struct QuestionOtherField: View {
    let question: CardQuestion
    @Binding var text: String
    let enabled: Bool
    var focus: FocusState<String?>.Binding

    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 40

    private var placeholder: String {
        if let given = question.other?.placeholder?.trimmingCharacters(in: .whitespacesAndNewlines), !given.isEmpty { return given }
        return L10n.t("actionCard.question.otherPlaceholder", "Write your answer")
    }

    var body: some View {
        let focused = focus.wrappedValue == question.id
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        TextField(text: $text, prompt: Text(verbatim: placeholder).foregroundStyle(Color.raftTextTertiary)) {
            Text(verbatim: placeholder)
        }
        .raftFont(.callout)
        .foregroundStyle(Color.raftTextPrimary)
        .focused(focus, equals: question.id)
        .submitLabel(.done)
        .onSubmit { focus.wrappedValue = nil }
        .disabled(!enabled)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
        .raftBorderedSurface(
            radius: 10,
            fill: Color.raftCard,
            border: focused ? Color.raftTextPrimary : Color.raftFieldRing,
            lineWidth: focused ? RaftLine.ink : RaftLine.width(1)
        )
        .background {
            if focused { shape.stroke(Color.raftHighlight.opacity(0.35), lineWidth: 8) }
        }
        .accessibilityIdentifier("question-other-\(question.id)")
    }
}

// MARK: Answer button (§4.6)

/// Pink capsule, ink label; disabled: white at 60% with a faint ink ring and ink at 30% (dark:
/// white at 8%, #636360), as the system's dimmed glass was too faint on the yellow card.
struct QuestionAnswerButtonStyle: ButtonStyle {
    /// At the default text size; scaled with Dynamic Type.
    let height: CGFloat
    var fullWidth = true

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @ScaledMetric(relativeTo: .body) private var maxRadius = QuestionButtonShape.maxRadius

    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark
        let text: Color = isEnabled ? .raftInk : dark ? Color(hex: 0x636360) : Color.raftInk.opacity(0.3)
        let fill: Color = isEnabled ? .raftPink : dark ? Color.white.opacity(0.08) : Color.white.opacity(0.6)
        let shape = QuestionButtonShape(radius: maxRadius)
        return configuration.label
            .foregroundStyle(text)
            .padding(.horizontal, fullWidth ? 16 : 0)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: height * scale)
            .background(fill, in: shape)
            .overlay {
                if !isEnabled, !dark { shape.strokeBorder(Color.raftInk.opacity(0.16), lineWidth: 0.5) }
            }
            .contentShape(shape)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
