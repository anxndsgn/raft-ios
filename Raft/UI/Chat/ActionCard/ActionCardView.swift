import SwiftUI

// Action cards in a message's body (acard design §3–§4, §11): `agent:create`, `channel:create` and
// `channel:add_member` drawn natively, any other type as the fallback card. What it shows is
// `ActionCardRules.display`; the button opens the card's sheet through the page's
// `ActionCardCenter`.

extension RaftFont {
    /// A property's label: SF 13 (line 20).
    static let acardLabel = RaftFont(name: regular, size: 13, lineHeight: 20, relativeTo: .footnote, family: .system)
    /// A property's value: SF 15/20.
    static let acardValue = RaftFont(name: regular, size: 15, lineHeight: 20, relativeTo: .subheadline, family: .system)
    /// A computer's name: Space Mono Bold 14/20.
    static let acardComputer = RaftFont(name: monoBold, size: 14, lineHeight: 20, relativeTo: .subheadline, family: .mono)
    /// A channel's `#name`, the result row: SG SemiBold 15/20.
    static let acardStrong = RaftFont(name: semibold, size: 15, lineHeight: 20, relativeTo: .subheadline)
    /// A member chip's name, the done header's "· Completed by you": SG Medium 14/18.
    static let acardChip = RaftFont(name: medium, size: 14, lineHeight: 18, relativeTo: .subheadline)
    /// The reason's label, a status badge: SG SemiBold 12/16.
    static let acardSmallStrong = RaftFont(name: semibold, size: 12, lineHeight: 16, relativeTo: .caption)
}

extension Color {
    /// The member chip's ring: hairline; light text at 14% in dark mode (§11.4).
    static let acardChipRing = Color(light: .raftHairline, dark: Color(hex: 0xFAFAF7, alpha: 0.14))
    /// The frozen badge: stone at 50%, full in dark mode.
    static let acardFrozenBadge = Color(light: Color.raftStone.opacity(0.5), dark: .raftStone)
    /// The done card's result row: card white with an ink ring; fill in dark mode, no ring.
    static let acardResultFill = Color(light: .raftCard, dark: .raftFill)
}

extension Message {
    /// A card stands in for the message's text: a question card in a state it draws, or an
    /// action card drawn natively or as the fallback card (acard D9).
    var drawsCard: Bool {
        guard ActionCardMerge.carriesCard(actionMetadata) else { return false }
        if let question = questionCard { return QuestionCardView.draws(question) }
        return actionCard?.drawsAsCard ?? false
    }
}

struct ActionCardView: View {
    let message: Message
    let card: ActionCard
    let context: ChatContext

    @Environment(ActionCardCenter.self) private var center: ActionCardCenter?
    @Environment(Workspace.self) private var workspace: Workspace?
    @Environment(\.questionCardChannelId) private var scopeChannelId

    var body: some View {
        // Only tick the 60s clock while the card may still run out by its deadline (§2.1 ④).
        if card.expiresAt != nil, card.state == .prepared || card.state == .reconfirmRequired {
            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                content(now: timeline.date)
            }
        } else {
            content(now: Date())
        }
    }

    private func content(now: Date) -> some View {
        ActionCardContent(
            message: message,
            card: card,
            names: ActionCardNames(message: message, card: card, context: context, workspace: workspace),
            center: center,
            display: ActionCardRules.display(card, access: access, now: now),
            now: now
        )
    }

    /// §2.2's half that is the conversation's: server, archived, Guest, membership, role.
    private var access: ActionCardAccess {
        var access = ActionCardAccess(currentUserId: context.currentUserId)
        guard let workspace else { return access }
        access.serverId = workspace.serverId
        let role = workspace.taskStore.serverRole?.lowercased()
        access.isGuest = role == "guest"
        // Unknown role: not blocked here (the server refuses with its own code).
        access.canCreateAgents = role == nil || ActionCardRules.canCreateAgents(role: role)
        let privileged = role == "owner" || role == "admin"
        if let carrierId = scopeChannelId ?? message.channelId, let channel = workspace.channelList.channel(id: carrierId) {
            access.isArchived = channel.isArchived
            // Owners, admins, DMs (not in the channel list) and Lounges are never outside.
            if !privileged, channel.loungeAgentId == nil, workspace.channelList.isPreview(carrierId) || !channel.joined {
                access.outsideChannelName = channel.name
            }
        }
        return access
    }
}

// MARK: Names

/// The names a card shows, resolved against this workspace: never an id (§4: unknown members are
/// "Unknown member", an unknown computer "—").
@MainActor
struct ActionCardNames {
    struct Chip: Identifiable, Hashable {
        var id: String
        var name: String
        /// Nil: not found here (the gray "Unknown member" chip).
        var persona: Persona?
    }

    let message: Message
    let card: ActionCard
    let context: ChatContext
    let workspace: Workspace?

    private var directory: DirectoryStore { context.directory }

    /// Who prepared it: the requesting agent, else the requesting person, else the sender.
    var requester: String {
        if let id = card.requesterAgentId, let agent = directory.agent(id) { return agent.visibleName }
        if let id = card.requesterUserId, let member = directory.members[id] { return member.displayName ?? member.name }
        if message.senderType == "agent" || message.senderType == "user" { return directory.persona(for: message).name }
        return message.senderName ?? L10n.t("thread_agent_typing_agent_fallback", "Agent")
    }

    var executedByMe: Bool {
        guard let id = card.executedByUserId else { return false }
        return id == context.currentUserId
    }

    var executor: String {
        if let name = card.executedByUserName, !name.isEmpty { return name }
        if let id = card.executedByUserId, let member = directory.members[id] { return member.displayName ?? member.name }
        return "?"
    }

    func machine(_ id: String) -> String? {
        workspace?.agents.machines[id]?.visibleName
    }

    func channelName(_ id: String) -> String? {
        if let channel = workspace?.channelList.channel(id: id) { return channel.name }
        if let result = card.result, result.channelId == id, let name = result.channelName { return name }
        return nil
    }

    func people(_ ids: [String]) -> [Chip] {
        ids.map { id in
            guard let member = directory.members[id] else {
                return Chip(id: "u:" + id, name: L10n.t("ios_acard_unknown_member", "Unknown member"), persona: nil)
            }
            let name = [member.displayName, member.name].compactMap { $0 }.first { !$0.isEmpty } ?? member.name
            return Chip(id: "u:" + id, name: name, persona: directory.persona(type: "user", id: id, name: name))
        }
    }

    func agents(_ ids: [String]) -> [Chip] {
        ids.map { id in
            guard let agent = directory.agent(id) else {
                return Chip(id: "a:" + id, name: L10n.t("ios_acard_unknown_member", "Unknown member"), persona: nil)
            }
            return Chip(id: "a:" + id, name: agent.visibleName, persona: directory.persona(type: "agent", id: id, name: agent.visibleName))
        }
    }

    /// The card's title line (§5.1, §6.1, §7.1).
    var title: String {
        switch card.action {
        case .agentCreate(let action)?:
            return action.name.isEmpty
                ? L10n.t("ios_acard_agent_title_unnamed", "Create Agent")
                : L10n.f("ios_acard_agent_title", "Create Agent %1$@", action.name)
        case .channelCreate(let action)?:
            if action.name.isEmpty { return L10n.t("ios_acard_chcreate_title_unnamed", "Create channel") }
            return action.visibility == .private
                ? L10n.f("ios_acard_chcreate_title_private", "Create private channel #%1$@", action.name)
                : L10n.f("ios_acard_chcreate_title_public", "Create public channel #%1$@", action.name)
        case .addMember(let action)?:
            guard action.count > 0, let name = channelName(action.channelId) else {
                return L10n.t("ios_acard_addmem_title_fallback", "Add members")
            }
            return L10n.f("ios_acard_addmem_title", "Add %1$lld members to #%2$@", Int64(action.count), name)
        case nil:
            return card.presentationTitle ?? ""
        }
    }
}

// MARK: Card

private struct ActionCardContent: View {
    let message: Message
    let card: ActionCard
    let names: ActionCardNames
    let center: ActionCardCenter?
    let display: ActionCardDisplay
    let now: Date

    private var busy: Bool { center?.busy.contains(message.id) ?? false }
    private var reconfirming: Bool { center?.reconfirming.contains(message.id) ?? false }

    /// Runs now: yellow with the ink ring and a pink button (§3).
    private var highlighted: Bool { display.isActionable && !busy && !reconfirming }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            switch display {
            case .done:
                ActionCardDoneBody(message: message, card: card, names: names, center: center, now: now)
            case .expired(let date):
                endedBody(icon: "clock", status: L10n.t("actionCard.person.status.expired", "Expired"), note: ActionCardRules.expiredNote(date, now: now))
            case .closed:
                endedBody(icon: "exclamationmark.circle", status: L10n.t("ios_acard_status_closed", "Closed"), note: L10n.t("ios_acard_closed_note", "This card is closed and can’t be run."))
            case .fallback:
                fallbackBody
            case .frozen, .reconfirm, .prepared:
                openBody
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(highlighted ? Color.raftHighlight : Color.raftTaskBlock, in: shape)
        .overlay {
            if highlighted { shape.strokeBorder(Color.raftTextPrimary, lineWidth: RaftLine.ink) }
        }
        // A new state is drawn at once, at its own size (the list slides the rows around it, as
        // with question cards).
        .transaction(value: card.state) { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: containerLabel))
        .accessibilityIdentifier("action-card-\(message.id)")
        .task(id: computerId) {
            if let computerId, names.machine(computerId) == nil { center?.needMachines() }
        }
    }

    // MARK: Open (§4)

    @ViewBuilder private var openBody: some View {
        ActionCardHeader(icon: icon, title: names.title)
        ActionCardProperties(rows: rows)
            .padding(.top, 10)
        if let hint = card.draftHint {
            ActionCardReason(text: hint)
                .padding(.top, 10)
        }
        statusArea
        button
            .padding(.top, 12)
        if let block = display.block {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "lock")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.raftTextTertiary)
                    .padding(.top, 2)
                Text(verbatim: block.text)
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 8)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var statusArea: some View {
        switch display {
        case .reconfirm:
            ActionCardBadge(icon: "exclamationmark.circle.fill", text: L10n.t("ios_acard_status_reconfirm", "Confirmation needed"), fill: .raftYellow)
                .padding(.top, 12)
            note(L10n.t("ios_acard_reconfirm_note", "The conversation changed after this card was prepared. Confirm again before running it."))
        case .frozen:
            ActionCardBadge(icon: "snowflake", text: L10n.t("actionCard.frozen", "Frozen"), fill: .acardFrozenBadge)
                .padding(.top, 12)
            note(card.frozenReason ?? L10n.t("ios_acard_frozen_note", "This card is frozen and can’t be run."))
        default:
            EmptyView()
        }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .raftFont(.footnote)
            .foregroundStyle(Color.raftTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 6)
    }

    private var isReconfirm: Bool {
        if case .reconfirm = display { return true }
        return false
    }

    @ViewBuilder private var button: some View {
        let enabled = display.isActionable && !busy && !reconfirming
        Button {
            guard let center else { return }
            if isReconfirm { center.reconfirm(message) } else { center.open(message) }
        } label: {
            ZStack {
                if busy {
                    ProgressView().tint(.raftInk)
                } else {
                    Text(verbatim: buttonTitle)
                        .raftFont(.qcardButton)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .buttonStyle(ActionCardButtonStyle(height: 44))
        .disabled(!enabled)
        .accessibilityLabel(Text(verbatim: buttonTitle))
        // Submitting: the spinner reads as "In progress" (an existing string; copy v2.1 has none).
        .accessibilityValue(busy ? Text(verbatim: L10n.t("ios_dm_activity_status_running", "In progress")) : Text(verbatim: ""))
        .accessibilityHint(Text(verbatim: buttonHint))
        .accessibilityIdentifier("action-card-button-\(message.id)")
    }

    private var buttonTitle: String {
        if isReconfirm {
            return reconfirming ? L10n.t("ios_acard_reconfirming", "Confirming…") : L10n.t("ios_acard_reconfirm", "Confirm again")
        }
        switch card.kind {
        case .agentCreate?: return L10n.t("ios_acard_agent_cta", "Create Agent")
        case .channelCreate?: return L10n.t("ios_acard_chcreate_cta", "Create channel")
        case .channelAddMember?, nil: return L10n.t("ios_chmem_add_title", "Add members")
        }
    }

    /// A blocked button reads its block line as the hint (the line itself is hidden, §11.1).
    private var buttonHint: String {
        if let block = display.block { return block.text }
        if isReconfirm { return L10n.t("ios_acard_reconfirm_hint_a11y", "Confirms this card so it can be run") }
        switch card.kind {
        case .agentCreate?: return L10n.t("ios_acard_agent_cta_hint_a11y", "Opens the prefilled Create Agent form")
        case .channelCreate?: return L10n.t("ios_acard_chcreate_cta_hint_a11y", "Opens the prefilled Create channel form")
        case .channelAddMember?, nil: return L10n.t("ios_acard_addmem_cta_hint_a11y", "Opens the prefilled Add members sheet")
        }
    }

    private var icon: String {
        switch card.kind {
        case .agentCreate?: "person.crop.circle.badge.plus"
        case .channelCreate?: "number.square"
        case .channelAddMember?: "person.2.badge.plus"
        case nil: "exclamationmark.circle"
        }
    }

    /// The computer the card names (its name is read once when unknown here).
    private var computerId: String? {
        guard case .agentCreate(let action)? = card.action else { return nil }
        return action.requiredComputer ?? action.suggestedComputer
    }

    // MARK: Rows (§5.1, §6.1, §7.1)

    private var rows: [ActionCardRow] {
        switch card.action {
        case .agentCreate(let action)?:
            var rows: [ActionCardRow] = []
            if let description = action.description {
                rows.append(.init(id: "desc", label: L10n.t("ios_agent_edit_desc_label", "Description"), value: .text(description)))
            } else {
                rows.append(.init(id: "desc", label: L10n.t("ios_agent_edit_desc_label", "Description"), value: .muted(L10n.t("ios_acard_agent_no_desc", "No description"))))
            }
            if action.isCloud {
                var hosting = L10n.t("ios_agent_create_hosted_by_raft", "Hosted by Raft")
                if let model = action.model { hosting += " · " + model }
                rows.append(.init(id: "hosting", label: L10n.t("ios_acard_agent_hosting", "Hosting"), value: .text(hosting)))
            } else {
                if let id = action.requiredComputer {
                    rows.append(.init(id: "required", label: L10n.t("ios_acard_agent_required_computer", "Required computer"), value: names.machine(id).map(ActionCardRow.Value.computer) ?? .text("—")))
                } else if let id = action.suggestedComputer {
                    rows.append(.init(id: "suggested", label: L10n.t("ios_acard_agent_suggested_computer", "Suggested computer"), value: names.machine(id).map(ActionCardRow.Value.computer) ?? .text("—")))
                }
                if let runtime = action.suggestedRuntime {
                    rows.append(.init(id: "runtime", label: L10n.t("ios_acard_agent_suggested_runtime", "Suggested runtime"), value: .text(AgentProfile.runtimeDisplayName(runtime))))
                }
                if let model = action.suggestedModel {
                    rows.append(.init(id: "model", label: L10n.t("ios_agent_create_model", "Model"), value: .text(model)))
                }
                if let effort = action.suggestedEffort {
                    rows.append(.init(id: "effort", label: ReasoningEffort.fieldLabel, value: .text(ReasoningEffort.name(effort))))
                }
                if !action.suggestedEnvVars.isEmpty {
                    let count = action.suggestedEnvVars.count
                    rows.append(.init(id: "env", label: L10n.t("ios_acard_agent_env_label", "Environment variables"), value: .text(L10n.f("ios_acard_agent_env_count", "%1$lld variables", Int64(count)))))
                }
            }
            return rows
        case .channelCreate(let action)?:
            var rows: [ActionCardRow] = []
            if let description = action.description {
                rows.append(.init(id: "desc", label: L10n.t("ios_chedit_description", "Description"), value: .text(description)))
            }
            if !action.initialHumans.isEmpty {
                rows.append(.init(id: "people", label: L10n.t("ios_acard_chcreate_members", "Initial members"), value: .chips(names.people(action.initialHumans))))
            }
            if !action.initialAgents.isEmpty {
                rows.append(.init(id: "agents", label: L10n.t("ios_acard_chcreate_agents", "Initial Agents"), value: .chips(names.agents(action.initialAgents))))
            }
            return rows
        case .addMember(let action)?:
            var rows: [ActionCardRow] = []
            rows.append(.init(id: "channel", label: L10n.t("ios_task_channel", "Channel"), value: names.channelName(action.channelId).map { .channel("#" + $0) } ?? .text("—")))
            if !action.humans.isEmpty {
                rows.append(.init(id: "people", label: L10n.t("ios_chmem_people", "People"), value: .chips(names.people(action.humans))))
            }
            if !action.agents.isEmpty {
                rows.append(.init(id: "agents", label: L10n.t("ios_chmem_agents", "Agents"), value: .chips(names.agents(action.agents))))
            }
            return rows
        case nil:
            return card.presentationItems.enumerated().map { index, item in
                ActionCardRow(id: "p\(index)", label: item.key, value: .text(item.value))
            }
        }
    }

    // MARK: Ended (§4.2)

    @ViewBuilder private func endedBody(icon: String, status: String, note text: String) -> some View {
        ActionCardHeader(icon: icon, title: status)
        note(text)
        Text(verbatim: names.title)
            .raftFont(.footnote)
            .foregroundStyle(Color.raftTextTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 8)
    }

    // MARK: Fallback (§4.3)

    @ViewBuilder private var fallbackBody: some View {
        ActionCardHeader(icon: "exclamationmark.circle", title: card.presentationTitle ?? "")
        if !rows.isEmpty {
            ActionCardProperties(rows: rows)
                .padding(.top, 10)
        }
        if center?.webURL(for: message) != nil {
            Button {
                center?.openOnWeb(message)
            } label: {
                HStack(spacing: 4) {
                    Text(verbatim: L10n.t("ios_open_web", "Open on the web"))
                        .raftFont(.qcardHeader)
                        .underline(true, pattern: .solid)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 12, weight: .semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(Color.raftTextPrimary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
            .accessibilityIdentifier("action-card-web-\(message.id)")
        }
    }

    // MARK: VoiceOver (§11.1)

    /// "Ruby prepared an action to create Agent spark-coder, Ready".
    private var containerLabel: String {
        let status: String
        switch display {
        case .done: status = L10n.t("ios_acard_status_done", "Done")
        case .expired: status = L10n.t("actionCard.person.status.expired", "Expired")
        case .closed: status = L10n.t("ios_acard_status_closed", "Closed")
        case .frozen: status = L10n.t("actionCard.frozen", "Frozen")
        case .reconfirm: status = L10n.t("ios_acard_status_reconfirm", "Confirmation needed")
        case .prepared: status = L10n.t("ios_acard_status_ready_a11y", "Ready")
        case .fallback: return card.presentationTitle ?? ""
        }
        let requester = names.requester
        switch card.action {
        case .agentCreate(let action)?:
            return L10n.f("ios_acard_a11y_agent", "%1$@ prepared an action to create Agent %2$@, %3$@", requester, action.name, status)
        case .channelCreate(let action)?:
            return action.visibility == .private
                ? L10n.f("ios_acard_a11y_chcreate_private", "%1$@ prepared an action to create private channel #%2$@, %3$@", requester, action.name, status)
                : L10n.f("ios_acard_a11y_chcreate_public", "%1$@ prepared an action to create public channel #%2$@, %3$@", requester, action.name, status)
        case .addMember(let action)?:
            let channel = names.channelName(action.channelId) ?? "?"
            return L10n.f("ios_acard_a11y_addmem", "%1$@ prepared an action to add %2$lld members to #%3$@, %4$@", requester, Int64(action.count), channel, status)
        case nil:
            return card.presentationTitle ?? ""
        }
    }
}

// MARK: Done (§4.1)

private struct ActionCardDoneBody: View {
    let message: Message
    let card: ActionCard
    let names: ActionCardNames
    let center: ActionCardCenter?
    let now: Date

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        header
        Text(verbatim: names.title)
            .raftFont(.footnote)
            .foregroundStyle(Color.raftTextSecondary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 8)
        if case .addMember(let action)? = card.action {
            addedMembers(action)
        }
        if let result = resultRow {
            ActionCardResultRow(kind: result.kind, title: result.title, persona: result.persona, label: result.label, hint: result.hint) {
                center?.openResult(card)
            }
            .padding(.top, 10)
        }
    }

    private var by: String {
        names.executedByMe
            ? L10n.t("ios_acard_done_by_you", "Completed by you")
            : L10n.f("ios_acard_done_by", "Completed by %1$@", names.executor)
    }

    private var time: String? {
        guard let date = RaftDate.parse(card.executedAt) else { return nil }
        return QuestionCardRules.answeredTime(date, now: now)
    }

    @ViewBuilder private var header: some View {
        let done = Text(verbatim: L10n.t("ios_acard_status_done", "Done"))
            .font(RaftFont.qcardHeader.font)
            .foregroundStyle(Color.raftTextPrimary)
        let byText = Text(verbatim: " · " + by)
            .font(RaftFont.acardChip.font)
            .foregroundStyle(Color.raftTextSecondary)
        let timeText = time.map {
            Text(verbatim: " · " + $0)
                .font(RaftFont.monoCaption.font)
                .foregroundStyle(Color.raftTextTertiary)
        }
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            QuestionDoneBadge()
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            if typeSize.isAccessibilitySize {
                // AX sizes: "· Completed by you" and the time on a line of their own (§11.3).
                VStack(alignment: .leading, spacing: 2) {
                    done
                    Text("\(Text(verbatim: by).font(RaftFont.acardChip.font).foregroundStyle(Color.raftTextSecondary))\(timeText ?? Text(verbatim: ""))")
                }
            } else {
                Text("\(done)\(byText)\(timeText ?? Text(verbatim: ""))")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: QuestionCardSpeech.join([L10n.t("ios_acard_status_done", "Done"), by, time ?? ""])))
        .accessibilityAddTraits(.isHeader)
    }

    /// The people and agents added (the result's, else the card's); "Everyone was already in"
    /// when the result names none (M3b).
    @ViewBuilder private func addedMembers(_ action: ChannelAddMemberCardAction) -> some View {
        let humans = card.result?.addedHumanIds ?? action.humans
        let agents = card.result?.addedAgentIds ?? action.agents
        if humans.isEmpty, agents.isEmpty {
            Text(verbatim: L10n.f("ios_acard_addmem_already_in", "Everyone was already in #%1$@", channelName(action) ?? "?"))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
        } else {
            let rows = [
                humans.isEmpty ? nil : ActionCardRow(id: "people", label: L10n.t("ios_chmem_people", "People"), value: .chips(names.people(humans))),
                agents.isEmpty ? nil : ActionCardRow(id: "agents", label: L10n.t("ios_chmem_agents", "Agents"), value: .chips(names.agents(agents))),
            ].compactMap { $0 }
            ActionCardProperties(rows: rows)
                .padding(.top, 10)
        }
    }

    private func channelName(_ action: ChannelAddMemberCardAction) -> String? {
        names.channelName(card.result?.channelId ?? action.channelId) ?? card.result?.channelName
    }

    private struct Result {
        var kind: ActionCardResultRow.Kind
        var title: String
        var persona: Persona?
        var label: String
        var hint: String
    }

    private var resultRow: Result? {
        switch card.action {
        case .agentCreate?:
            guard let result = card.result, let id = result.id else { return nil }
            let name = names.workspace?.directory.agent(id)?.visibleName ?? result.name ?? "?"
            let persona = names.workspace?.directory.persona(type: "agent", id: id, name: name)
            return Result(
                kind: .agent,
                title: L10n.f("ios_acard_open_agent", "Open %1$@", name),
                persona: persona,
                label: L10n.f("ios_acard_open_agent_a11y", "Open Agent %1$@", name),
                hint: L10n.t("ios_acard_open_agent_hint_a11y", "Opens this Agent’s chat")
            )
        case .channelCreate?:
            guard let result = card.result, let id = result.id else { return nil }
            let name = names.channelName(id) ?? result.name ?? "?"
            return channelResult(name)
        case .addMember(let action)?:
            guard let name = channelName(action) else { return nil }
            return channelResult(name)
        case nil:
            return nil
        }
    }

    private func channelResult(_ name: String) -> Result {
        Result(
            kind: .channel,
            title: L10n.f("ios_acard_open_channel", "Open #%1$@", name),
            persona: nil,
            label: L10n.f("ios_acard_open_channel_a11y", "Open #%1$@", name),
            hint: L10n.t("ios_acard_open_channel_hint_a11y", "Opens this channel")
        )
    }
}

/// The done card's way to what it made: the agent's chat or the channel.
struct ActionCardResultRow: View {
    enum Kind { case agent, channel }

    let kind: Kind
    let title: String
    let persona: Persona?
    let label: String
    let hint: String
    let action: () -> Void

    @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = 48
    @ScaledMetric(relativeTo: .subheadline) private var tile: CGFloat = 28
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: action) {
            HStack(spacing: 10) {
                switch kind {
                case .agent:
                    if let persona { AvatarView(persona: persona, size: .compact) }
                case .channel:
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.raftStone)
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.raftInk, lineWidth: RaftLine.ink))
                        .overlay {
                            Image(systemName: "number")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Color.raftInk)
                        }
                        .frame(width: min(tile, 40), height: min(tile, 40))
                }
                Text(verbatim: title)
                    .raftFont(.acardStrong)
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.raftTextDisabled)
            }
            .padding(.leading, 10)
            .padding(.trailing, 12)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
            .background(Color.acardResultFill, in: shape)
            .overlay {
                if scheme != .dark { shape.strokeBorder(Color.raftInk.opacity(0.1), lineWidth: 0.5) }
            }
            .contentShape(shape)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityHint(Text(verbatim: hint))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("action-card-result")
    }
}

// MARK: Pieces

/// Icon 15 and SG SemiBold 14/18, the title not limited (channel names run to 80).
struct ActionCardHeader: View {
    let icon: String
    let title: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(Color.raftTextSecondary)
                .accessibilityHidden(true)
            Text(verbatim: title)
                .raftFont(.qcardHeader)
                .foregroundStyle(Color.raftTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One property of the card.
struct ActionCardRow: Identifiable {
    enum Value {
        case text(String)
        /// No value said so ("No description"), tertiary.
        case muted(String)
        /// A computer's name, Space Mono Bold.
        case computer(String)
        /// `#name`, SG SemiBold.
        case channel(String)
        case chips([ActionCardNames.Chip])
    }

    var id: String
    var label: String
    var value: Value

    /// What VoiceOver reads for the value (chips: their names in a list).
    var spokenValue: String {
        switch value {
        case .text(let text), .muted(let text), .computer(let text), .channel(let text): return text
        case .chips(let chips): return ListFormatter.localizedString(byJoining: chips.map(\.name))
        }
    }
}

/// The property list: label 112 wide, value beside it; stacked at accessibility sizes (§11.3).
struct ActionCardProperties: View {
    let rows: [ActionCardRow]

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var chipHeight: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(rows) { row in
                Group {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 2) {
                            label(row)
                            value(row)
                        }
                    } else {
                        // Chips: the label (line 24) is centred on the first line of chips.
                        HStack(alignment: isChips(row) ? .top : .firstTextBaseline, spacing: 8) {
                            label(row)
                                .frame(width: 112, alignment: .leading)
                                .frame(minHeight: isChips(row) ? chipHeight : nil, alignment: .center)
                            value(row)
                        }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: row.label + ", " + row.spokenValue))
            }
        }
    }

    private func isChips(_ row: ActionCardRow) -> Bool {
        if case .chips = row.value { return true }
        return false
    }

    private func label(_ row: ActionCardRow) -> some View {
        Text(verbatim: row.label)
            .raftFont(.acardLabel)
            .foregroundStyle(Color.raftTextSecondary)
            // A long label wraps in its 112 column rather than being cut (A1: "Environment
            // variables" on two lines).
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func value(_ row: ActionCardRow) -> some View {
        switch row.value {
        case .text(let text):
            valueText(text, font: .acardValue, color: .raftTextPrimary)
        case .muted(let text):
            valueText(text, font: .acardValue, color: .raftTextTertiary)
        case .computer(let text):
            valueText(text, font: .acardComputer, color: .raftTextPrimary)
        case .channel(let text):
            valueText(text, font: .acardStrong, color: .raftTextPrimary)
        case .chips(let chips):
            QuestionChipFlow(spacing: 6, lineSpacing: 6) {
                ForEach(chips) { chip in
                    ActionCardMemberChip(chip: chip)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func valueText(_ text: String, font: RaftFont, color: Color) -> some View {
        Text(verbatim: text)
            .raftFont(font)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A person or agent on the card: 24 high, r6 rounded square (not a capsule, acard §4 item 2),
/// avatar a fixed 20 (not scaled, initials 9pt) and the name; gray when not found here.
struct ActionCardMemberChip: View {
    let chip: ActionCardNames.Chip

    @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = 24

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        HStack(spacing: 5) {
            if let persona = chip.persona {
                AvatarView(persona: persona, size: .xs, fixedSide: 20)
            } else {
                // Unknown member: the same r4 ink-framed tile as the avatars (stone, `?`), a
                // fixed 20 like them (Colo).
                ZStack {
                    Color(light: .raftStone, dark: Color(hex: 0x3A3A37))
                    Image(systemName: "questionmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(light: .raftInk, dark: Color(hex: 0xE5E5E2)))
                }
                .inkFramed(side: 20, radius: 4)
                .dieCut(radius: 4)
                .accessibilityHidden(true)
            }
            Text(verbatim: chip.name)
                .raftFont(.acardChip)
                .foregroundStyle(chip.persona == nil ? Color.raftTextTertiary : Color.raftTextPrimary)
                .lineLimit(1)
        }
        .padding(.leading, 3)
        .padding(.trailing, 8)
        .frame(minHeight: height)
        .background(chip.persona == nil ? Color.raftFill : Color.raftCard, in: shape)
        .overlay(shape.strokeBorder(Color.acardChipRing, lineWidth: 0.5))
    }
}

/// The reason (`draftHint`): label and text by a 2pt rule; 8 lines until tapped (§4).
struct ActionCardReason: View {
    let text: String

    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: L10n.t("actionCard.reason", "Reason"))
                .raftFont(.acardSmallStrong)
                .foregroundStyle(Color.raftTextTertiary)
            Text(verbatim: text)
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
                .lineLimit(expanded ? nil : 8)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 10)
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.raftDivider).frame(width: 2)
        }
        .contentShape(Rectangle())
        // A cut reason shows in full once tapped (a short one is unchanged by it).
        .onTapGesture { expanded = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: L10n.t("actionCard.reason", "Reason") + ", " + text))
    }
}

/// The status badge: reconfirm (yellow) or frozen (stone); 22 high, r4 (acard §4 item 4).
struct ActionCardBadge: View {
    let icon: String
    let text: String
    let fill: Color

    @ScaledMetric(relativeTo: .caption) private var height: CGFloat = 22

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .accessibilityHidden(true)
            Text(verbatim: text)
                .raftFont(.acardSmallStrong)
        }
        .foregroundStyle(Color.raftInk)
        .padding(.leading, 6)
        .padding(.trailing, 8)
        .frame(minHeight: height)
        .background(fill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

/// The card's button: pink with ink text; disabled white with a faint ink ring (white at 8% and
/// a white ring at 12% in dark mode, §4).
struct ActionCardButtonStyle: ButtonStyle {
    /// At the default text size; scaled with Dynamic Type.
    let height: CGFloat

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark
        let text: Color = isEnabled ? .raftInk : dark ? Color(hex: 0x636360) : Color.raftInk.opacity(0.3)
        let fill: Color = isEnabled ? .raftPink : dark ? Color.white.opacity(0.08) : Color.white.opacity(0.6)
        let ring: Color = dark ? Color.white.opacity(0.12) : Color.raftInk.opacity(0.16)
        return configuration.label
            .foregroundStyle(text)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: height * scale)
            .background(fill, in: Capsule())
            .overlay {
                if !isEnabled { Capsule().strokeBorder(ring, lineWidth: 0.5) }
            }
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
