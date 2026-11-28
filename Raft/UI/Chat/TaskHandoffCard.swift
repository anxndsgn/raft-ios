import SwiftUI

// The hand-off card (§15.8-3): a system line whose `actionMetadata.kind` is `task-assignment`
// and that hands the task to someone other than whoever moved it is drawn as that person's
// message, with the card as its body. Claims ("📌 Ruby took #51") and unassigns stay one-line
// notices. Rules from raft-mobile `TaskAssignmentNotice.kt` / `ThreadTaskHandoffCard.kt` (web
// `taskAssignmentNotice.ts`, `taskHandoffNotice.ts`).

// MARK: Model

/// Who moved the task, the new assignee, or who held it before.
struct TaskAssignmentParty: Hashable, Sendable {
    /// `user` or `agent`.
    var type: String
    var id: String
    /// The handle, when the server resolved it.
    var name: String?
    var displayName: String?

    func same(_ other: TaskAssignmentParty?) -> Bool {
        guard let other else { return false }
        return type == other.type && id == other.id
    }

    static func read(_ value: JSONValue?) -> TaskAssignmentParty? {
        guard case .object? = value else { return nil }
        guard let type = value?["type"]?.stringValue, type == "user" || type == "agent",
              let id = value?["id"]?.stringValue, !id.isEmpty else { return nil }
        func text(_ key: String) -> String? { value?[key]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
        return TaskAssignmentParty(type: type, id: id, name: text("name"), displayName: text("displayName"))
    }
}

/// `actionMetadata` of an assignment line: `{kind: "task-assignment", taskNumber, actor,
/// assignee?, reason?, previousAssignee?}`.
struct TaskAssignmentNotice: Hashable, Sendable {
    static let kind = "task-assignment"

    var taskNumber: Int
    var actor: TaskAssignmentParty
    /// Nil when the assignee was cleared.
    var assignee: TaskAssignmentParty?
    var reason: String?
    var previousAssignee: TaskAssignmentParty?
    /// The line says who held the task before (a party, or `null` for nobody); older lines don't.
    var previousAssigneeRecorded: Bool

    /// A hand-off to someone else than whoever moved it (with or without a reason).
    var isHandoff: Bool { assignee != nil && !(assignee?.same(actor) ?? false) }

    static func read(_ metadata: JSONValue?) -> TaskAssignmentNotice? {
        guard metadata?["kind"]?.stringValue == kind,
              case .number(let raw)? = metadata?["taskNumber"], raw.isFinite, raw >= 1, raw < 1e9,
              let actor = TaskAssignmentParty.read(metadata?["actor"]) else { return nil }
        let reason = metadata?["reason"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous: TaskAssignmentParty?
        let recorded: Bool
        switch metadata?["previousAssignee"] {
        case .null?:
            previous = nil
            recorded = true
        case let value?:
            previous = TaskAssignmentParty.read(value)
            recorded = previous != nil
        case nil:
            previous = nil
            recorded = false
        }
        return TaskAssignmentNotice(
            taskNumber: Int(raw),
            actor: actor,
            assignee: TaskAssignmentParty.read(metadata?["assignee"]),
            reason: (reason?.isEmpty ?? true) ? nil : reason,
            previousAssignee: previous,
            previousAssigneeRecorded: recorded
        )
    }
}

/// A hand-off in its conversation: who held the task before, and whether it goes back to
/// whoever handed it to the actor.
struct TaskHandoff: Hashable, Sendable {
    var notice: TaskAssignmentNotice
    var previous: TaskAssignmentParty?
    var back: Bool

    enum Title: Equatable {
        case you
        case to(String)
        case back(String)
        case reassigned(from: String, to: String)
    }

    /// Who held it before, when that was someone else than the actor ("Reassigned from A").
    var reassignedFrom: TaskAssignmentParty? {
        guard let previous, !previous.same(notice.actor) else { return nil }
        return previous
    }

    func title(me: String, name: (TaskAssignmentParty) -> String) -> Title {
        guard let assignee = notice.assignee else { return .to("") }
        if assignee.type == "user" && assignee.id == me { return .you }
        if let from = reassignedFrom { return .reassigned(from: name(from), to: name(assignee)) }
        if back { return .back(name(assignee)) }
        return .to(name(assignee))
    }

    /// The viewer was handed the task or handed it off (the yellow card).
    func involves(me: String) -> Bool {
        func isMe(_ party: TaskAssignmentParty?) -> Bool { party?.type == "user" && party?.id == me }
        return isMe(notice.assignee) || isMe(notice.actor)
    }
}

enum TaskHandoffTimeline {
    /// The hand-offs among `messages` (oldest first), by message id (web `taskHandoffTimeline`).
    static func handoffs(_ messages: [Message]) -> [String: TaskHandoff] {
        var result: [String: TaskHandoff] = [:]
        var holder: TaskAssignmentParty?
        // Who gave the task to whom, latest last.
        var given: [(to: TaskAssignmentParty, by: TaskAssignmentParty)] = []
        for message in messages where message.senderType == "system" || message.messageType == "system" {
            guard let notice = TaskAssignmentNotice.read(message.actionMetadata) else { continue }
            if notice.isHandoff, let assignee = notice.assignee {
                let lastGiver = given.last(where: { $0.to.same(notice.actor) })?.by
                result[message.id] = TaskHandoff(
                    notice: notice,
                    previous: notice.previousAssigneeRecorded ? notice.previousAssignee : holder,
                    back: lastGiver?.same(assignee) ?? false
                )
            }
            if let assignee = notice.assignee { given.append((assignee, notice.actor)) }
            holder = notice.assignee
        }
        return result
    }
}

// MARK: Row

/// The hand-off as its actor's message (avatar, name, time) with the card as its body (44).
struct TaskHandoffRow: View {
    let message: Message
    let handoff: TaskHandoff
    let context: ChatContext
    let open: (TaskRefTarget) -> Void

    @ScaledMetric(relativeTo: .body) private var avatarScale: CGFloat = 1

    private var notice: TaskAssignmentNotice { handoff.notice }

    private var actor: Persona {
        context.directory.persona(type: notice.actor.type, id: notice.actor.id, name: notice.actor.displayName ?? notice.actor.name)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AvatarView(persona: actor, size: .md, showsPresence: true, ringColor: .raftCanvas)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                header
                TaskHandoffCard(handoff: handoff, context: context, open: open)
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: actor.name)
                .raftFont(.author)
                .foregroundStyle(Color.raftTextPrimary)
                .lineLimit(1)
                .layoutPriority(1)
            if actor.kind == .agent, let runtime = actor.runtime {
                Text(verbatim: runtime)
                    .raftFont(.caption)
                    .foregroundStyle(Color.raftTextTertiary)
                    .lineLimit(1)
            }
            if let date = message.createdDate {
                Text(verbatim: RaftFormat.clock(date))
                    .raftFont(.monoCaption)
                    .foregroundStyle(Color.raftTextTertiary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The card: "Assigned to Ruby" / "#12 Task title" / the reason (§15.8-3).
struct TaskHandoffCard: View {
    let handoff: TaskHandoff
    let context: ChatContext
    let open: (TaskRefTarget) -> Void

    private var notice: TaskAssignmentNotice { handoff.notice }
    private var me: String { context.currentUserId }

    private var target: TaskRefTarget? {
        context.taskScopeChannelId.map { TaskRefTarget(channelId: $0, number: notice.taskNumber, label: "#\(notice.taskNumber)") }
    }

    private var task: TaskItem? {
        guard let target else { return nil }
        return context.taskStore?.cachedTask(channelId: target.channelId, number: target.number)
    }

    private func name(_ party: TaskAssignmentParty) -> String {
        context.directory.persona(type: party.type, id: party.id, name: party.displayName ?? party.name).name
    }

    private var titleText: String {
        switch handoff.title(me: me, name: name) {
        case .you: TaskChatStrings.handoffYou
        case .to(let name): TaskChatStrings.handoffTo(name)
        case .back(let name): TaskChatStrings.handoffBack(name)
        case .reassigned(let from, let to): TaskChatStrings.handoffReassigned(from, to)
        }
    }

    var body: some View {
        let involved = handoff.involves(me: me)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button {
            if let target { open(target) }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "person.fill.checkmark")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.raftTextSecondary)
                    Text(verbatim: titleText)
                        .font(.custom(RaftFont.semibold, size: 14, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftTextPrimary)
                }
                HStack(spacing: 6) {
                    if let status = task?.status {
                        TaskStatusSquare(status: status, size: 14)
                    } else {
                        Color.clear.frame(width: 14, height: 14)
                    }
                    Text(verbatim: "#\(notice.taskNumber)")
                        .raftFont(.monoRef)
                        .foregroundStyle(Color.raftTextTertiary)
                        .fixedSize()
                    if let title = task?.displayTitle {
                        Text(verbatim: title)
                            .font(.custom(RaftFont.medium, size: 15, relativeTo: .subheadline))
                            .foregroundStyle(Color.raftTextPrimary)
                            .lineLimit(1)
                    }
                }
                .padding(.top, 6)
                if let reason = notice.reason {
                    MessageText(
                        content: reason,
                        currentUserId: me,
                        font: .footnote,
                        color: .raftTextSecondary,
                        lineLimit: 4,
                        taskRefs: context.taskRefs
                    )
                    .multilineTextAlignment(.leading)
                    .padding(.top, 6)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(involved ? Color.raftHighlight : Color.raftTaskBlock, in: shape)
            .overlay {
                if involved { shape.strokeBorder(Color.raftInk, lineWidth: RaftLine.ink) }
            }
            .contentShape(shape)
        }
        .buttonStyle(TaskHandoffCardStyle(shape: shape))
        .task(id: target) {
            guard let target, let store = context.taskStore, store.status(channelId: target.channelId, number: target.number) == nil else { return }
            store.resolveRef(channelId: target.channelId, number: target.number)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: a11yLabel))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("task-handoff-\(notice.taskNumber)")
    }

    /// "Leo assigned #12 to Ruby", then the task's title, status and the reason.
    private var a11yLabel: String {
        let actor = notice.actor.type == "user" && notice.actor.id == me ? L10n.withYouSuffix(name(notice.actor)) : name(notice.actor)
        let assignee = notice.assignee.map { $0.type == "user" && $0.id == me ? L10n.withYouSuffix(name($0)) : name($0) } ?? ""
        var parts: [String]
        if let from = handoff.reassignedFrom {
            parts = [TaskChatStrings.handoffReassignedA11y(actor, notice.taskNumber, name(from), assignee)]
        } else if handoff.back {
            parts = [TaskChatStrings.handoffBackA11y(actor, notice.taskNumber, assignee)]
        } else {
            parts = [TaskChatStrings.handoffA11y(actor, notice.taskNumber, assignee)]
        }
        if let task {
            parts.append(task.displayTitle)
            parts.append(TaskStrings.statusName(task.status))
        }
        if let reason = notice.reason { parts.append(PlainText.from(reason)) }
        return parts.joined(separator: ", ")
    }
}

/// Pressed: the card darkens 4%.
private struct TaskHandoffCardStyle: ButtonStyle {
    let shape: RoundedRectangle

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                if configuration.isPressed { shape.fill(Color.raftInk.opacity(0.04)) }
            }
    }
}

extension TaskChatStrings {
    static var handoffYou: String { L10n.t("ios_task_handoff_you", "Assigned to you") }
    static func handoffTo(_ name: String) -> String { L10n.f("ios_task_handoff_to", "Assigned to %1$@", name) }
    static func handoffBack(_ name: String) -> String { L10n.f("ios_task_handoff_back", "Assigned back to %1$@", name) }
    static func handoffReassigned(_ from: String, _ to: String) -> String {
        L10n.f("ios_task_handoff_re", "Reassigned from %1$@ to %2$@", from, to)
    }
    static func handoffA11y(_ actor: String, _ number: Int, _ assignee: String) -> String {
        L10n.f("ios_task_handoff_a11y", "%1$@ assigned #%2$d to %3$@", actor, number, assignee)
    }
    static func handoffBackA11y(_ actor: String, _ number: Int, _ assignee: String) -> String {
        L10n.f("ios_task_handoff_back_a11y", "%1$@ assigned #%2$d back to %3$@", actor, number, assignee)
    }
    static func handoffReassignedA11y(_ actor: String, _ number: Int, _ from: String, _ to: String) -> String {
        L10n.f("ios_task_handoff_re_a11y", "%1$@ reassigned #%2$d from %3$@ to %4$@", actor, number, from, to)
    }
}
