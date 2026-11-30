import SwiftUI

/// The answers in a sheet (qcard-spec §5.2): a page at a time (the card's `pages`, else one
/// question a page), turned only with Back and Next; Answer on the last page closes the sheet and
/// the card takes its Undo. Cancel with changes asks first (as the task editor does, a swipe down
/// is held while there are changes). The draft stays in memory (D9).
struct QuestionCardSheet: View {
    let target: QuestionSheetTarget
    let center: QuestionCardCenter

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace: Workspace?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var opened: QuestionDraft
    @State private var confirmingDiscard = false
    @State private var forward = true
    @FocusState private var focus: String?
    @ScaledMetric(relativeTo: .headline) private var buttonHeight: CGFloat = 52

    init(target: QuestionSheetTarget, center: QuestionCardCenter) {
        self.target = target
        self.center = center
        _opened = State(initialValue: center.session(target.id).draft)
    }

    private var session: QuestionCardSession { center.session(target.id) }
    private var message: Message { center.current(target.message) }
    private var card: QuestionCard? { message.questionCard ?? target.message.questionCard }
    private var pages: [[CardQuestion]] { card.map(QuestionCardRules.pages) ?? [] }
    private var page: Int { min(max(session.page, 0), max(0, pages.count - 1)) }
    private var isLast: Bool { page >= pages.count - 1 }
    private var isDirty: Bool { session.draft != opened }

    private var agent: String {
        guard let card else { return "" }
        return QuestionCardNames.agent(message: message, card: card, directory: workspace?.directory)
    }

    private var title: String {
        (card?.questions.count ?? 1) == 1
            ? L10n.t("actionCard.question.form.title.one", "Answer Question")
            : L10n.t("actionCard.question.form.title.other", "Answer Questions")
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                if pages.indices.contains(page) {
                    pageView(page)
                        .id(page)
                        .transition(.asymmetric(
                            insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                            removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)
                        ))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()
            .background(Color.raftCanvas.ignoresSafeArea())
            .safeAreaInset(edge: .bottom, spacing: 0) { bar }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("common_cancel", "Cancel")) { cancel() }
                        .accessibilityIdentifier("question-sheet-cancel")
                }
            }
            .raftNavigationTitle(title, barButtons: true)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.raftCanvas)
        .interactiveDismissDisabled(isDirty)
        .confirmationDialog(
            Text(verbatim: L10n.t("qcard_discard_title", "Discard your answers?")),
            isPresented: $confirmingDiscard,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                session.draft = QuestionDraft()
                session.page = 0
                center.sheet = nil
            } label: {
                Text(verbatim: L10n.t("qcard_discard", "Discard"))
            }
            Button(role: .cancel) {} label: {
                Text(verbatim: L10n.t("qcard_keep_editing", "Keep editing"))
            }
        }
        .onChange(of: card?.state) { _, state in
            guard let state, state != .prepared else { return }
            ended(state)
        }
    }

    // MARK: Page

    private func pageView(_ index: Int) -> some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if QuestionCardRules.showsPageCounter(pages) {
                    Text(verbatim: L10n.f("actionCard.question.page", "Question %1$lld of %2$lld", Int64(index + 1), Int64(pages.count)))
                        .raftFont(.monoCaption)
                        .foregroundStyle(Color.raftTextTertiary)
                        .padding(.top, 4)
                }
                ForEach(Array(pages[index].enumerated()), id: \.element.id) { offset, question in
                    questionView(question)
                        .padding(.top, offset == 0 ? 8 : 24)
                }
                if index == pages.count - 1 {
                    Text(verbatim: L10n.f("actionCard.question.form.visibility", "%1$@ and everyone who can read this conversation will see your answers.", agent))
                        .raftFont(.footnote)
                        .foregroundStyle(Color.raftTextTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 14)
                        .id(Self.visibilityNote)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        // The keyboard up for the last page's last field (notes): the note under it comes up
        // above the button bar with it. The system only keeps the field in view, and the note's
        // second line stayed under Back / Answer (build 9 review 4, q3/15).
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { old, new in
            guard new < old - 0.5 else { return }
            revealNote(index, proxy)
        }
        .onChange(of: focus) { revealNote(index, proxy) }
        }
    }

    private static let visibilityNote = "question-sheet-visibility"

    private func revealNote(_ index: Int, _ proxy: ScrollViewProxy) {
        guard index == pages.count - 1, let focus, pages[index].last?.id == focus else { return }
        withAnimation(.easeOut(duration: 0.25)) {
            proxy.scrollTo(Self.visibilityNote, anchor: .bottom)
        }
    }

    @ViewBuilder private func questionView(_ question: CardQuestion) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            QuestionTitle(question: question, number: nil, font: .qcardSheetQuestion)
            switch question.kind {
            case .single, .multiple:
                QuestionOptionGroup(
                    question: question,
                    session: session,
                    enabled: true,
                    background: .raftTaskBlock,
                    focus: $focus,
                    haptic: { center.haptic(.selection) }
                )
                .padding(.top, 16)
            case .text:
                QuestionTextField(question: question, text: textBinding(question), focus: $focus)
                    .padding(.top, 16)
            case .unknown:
                EmptyView()
            }
        }
    }

    private func textBinding(_ question: CardQuestion) -> Binding<String> {
        Binding(
            get: { session.draft.text[question.id] ?? "" },
            set: { session.draft.text[question.id] = String($0.prefix(question.textMaxLength)) }
        )
    }

    // MARK: Buttons

    /// Next checks this page; Answer checks every question.
    private var issue: QuestionIssue? {
        guard let card, pages.indices.contains(page) else { return .chooseFirst }
        return QuestionCardRules.firstIssue(isLast ? card.questions : pages[page], session.draft)
    }

    @ViewBuilder private var bar: some View {
        Group {
            if typeSize >= .accessibility2 {
                VStack(spacing: 12) {
                    nextButton
                    if page > 0 { backButton }
                }
            } else {
                HStack(spacing: 12) {
                    if page > 0 { backButton }
                    nextButton
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private var nextButton: some View {
        Button(action: advance) {
            Text(verbatim: isLast ? L10n.t("actionCard.question.form.submit", "Answer") : L10n.t("actionCard.question.next", "Next"))
                .raftFont(.buttonLabel)
        }
        .buttonStyle(QuestionAnswerButtonStyle(height: 52))
        .disabled(issue != nil)
        .accessibilityHint(Text(verbatim: issue.map(QuestionIssueText.text) ?? ""))
        .accessibilityIdentifier(isLast ? "question-sheet-answer" : "question-sheet-next")
    }

    private var backButton: some View {
        Button(action: back) {
            Text(verbatim: L10n.t("actionCard.question.back", "Back"))
                .raftFont(.buttonLabelSecondary)
                .foregroundStyle(Color.raftTextPrimary)
                .frame(maxWidth: .infinity, minHeight: buttonHeight)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .raftGlass(Capsule(), interactive: true)
        .accessibilityIdentifier("question-sheet-back")
    }

    private func advance() {
        guard issue == nil, let card else { return }
        focus = nil
        if isLast {
            center.sheet = nil
            center.submit(message, values: QuestionCardRules.values(card, session.draft), fromSheet: true)
            return
        }
        forward = true
        withAnimation(.snappy(duration: 0.3)) { session.page = page + 1 }
        center.haptic(.selection)
    }

    private func back() {
        guard page > 0 else { return }
        focus = nil
        forward = false
        withAnimation(.snappy(duration: 0.3)) { session.page = page - 1 }
        center.haptic(.selection)
    }

    private func cancel() {
        focus = nil
        if isDirty {
            confirmingDiscard = true
        } else {
            center.sheet = nil
        }
    }

    /// The card ended while the sheet was open: it closes, and a toast says why (§5.2).
    private func ended(_ state: ActionCardState) {
        guard let card else { return }
        center.sheet = nil
        let text: String
        switch state {
        case .executed:
            text = L10n.f("actionCard.question.answeredBy", "Answered by %1$@", QuestionCardNames.answerer(card, directory: workspace?.directory))
        case .withdrawn:
            text = card.questions.count == 1
                ? L10n.f("actionCard.question.withdrawnLine.one", "%1$@ withdrew this question.", agent)
                : L10n.f("actionCard.question.withdrawnLine.other", "%1$@ withdrew these questions.", agent)
        case .frozen:
            text = L10n.t("actionCard.frozen", "Frozen")
        case .closed:
            text = L10n.t("tasks_status_closed", "Closed")
        default:
            text = L10n.t("actionCard.person.status.expired", "Expired")
        }
        model.showToast(.failure(text))
    }
}

/// A text question's field (§5.2): radius 12, card fill, 12 × 14 inside, body text; several lines
/// (4–10, at least 96 high) unless `multiline` is false (one line, 44). The count under it.
struct QuestionTextField: View {
    let question: CardQuestion
    @Binding var text: String
    var focus: FocusState<String?>.Binding

    @ScaledMetric(relativeTo: .body) private var multilineHeight: CGFloat = 96
    @ScaledMetric(relativeTo: .body) private var lineHeight: CGFloat = 44

    private var multiline: Bool { question.multiline != false }

    private var placeholder: String { L10n.t("actionCard.question.otherPlaceholder", "Write your answer") }

    var body: some View {
        let focused = focus.wrappedValue == question.id
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .trailing, spacing: 6) {
            Group {
                if multiline {
                    TextField(text: $text, prompt: Text(verbatim: placeholder).foregroundStyle(Color.raftTextTertiary), axis: .vertical) {
                        Text(verbatim: question.text)
                    }
                    .lineLimit(4...10)
                } else {
                    TextField(text: $text, prompt: Text(verbatim: placeholder).foregroundStyle(Color.raftTextTertiary)) {
                        Text(verbatim: question.text)
                    }
                    .submitLabel(.done)
                    .onSubmit { focus.wrappedValue = nil }
                }
            }
            .raftFont(.body)
            .foregroundStyle(Color.raftTextPrimary)
            .focused(focus, equals: question.id)
            .padding(.vertical, multiline ? 12 : 10)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: multiline ? multilineHeight : lineHeight, alignment: multiline ? .topLeading : .leading)
            .raftBorderedSurface(
                radius: 12,
                fill: Color.raftCard,
                border: focused ? Color.raftTextPrimary : Color.raftFieldRing,
                lineWidth: focused ? RaftLine.ink : RaftLine.width(1)
            )
            .background {
                if focused { shape.stroke(Color.raftHighlight.opacity(0.35), lineWidth: 8) }
            }
            .contentShape(shape)
            .onTapGesture { focus.wrappedValue = question.id }
            .accessibilityIdentifier("question-text-\(question.id)")
            Text(verbatim: "\(text.count) / \(question.textMaxLength)")
                .raftFont(.monoCaption)
                .foregroundStyle(Color.raftTextTertiary)
                .accessibilityHidden(true)
        }
    }
}
