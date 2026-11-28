import SwiftUI

/// The chat's ⋯ (§15.13, 44d–f): a glass circle at the top right of a channel or DM, the same
/// component as the task page's ⋯ (label "More options"). Its system menu: "Tasks" with the open
/// count as a badge (Todo + In progress, In review with it; not Backlog; none at 0) → the
/// channel's task list (41); then, in its own section, "Channel info" → 27 — in a DM "Profile",
/// shown only once there is a profile to open (`profile`).
///
/// The count is read from `TaskStore`'s cache when the menu draws; opening the menu sends
/// nothing. The cache is filled once per channel when the chat appears (and kept up to date by
/// realtime changes).
struct ChatMoreMenu: View {
    let channelId: String
    var isDirectMessage = false
    /// A DM's peer profile; nil hides the row (there is no profile page yet).
    var profile: (() -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    private var label: String { L10n.t("ios_task_more", "More options") }

    private var artifactsTitle: String {
        if isDirectMessage {
            if let dm = workspace.channelList.directMessages.first(where: { $0.id == channelId }) {
                return dm.displayTitle(currentUserId: workspace.currentUserId)
            }
            return L10n.t("thread_direct_message_title", "Direct message")
        }
        if let channel = workspace.channelList.channel(id: channelId), !channel.name.isEmpty {
            return "#\(channel.name)"
        }
        return ""
    }

    var body: some View {
        let count = workspace.taskStore.cachedOpenCount(channelId: channelId) ?? 0
        Menu {
            Section {
                Button {
                    model.push(.channelTasks(channelId))
                } label: {
                    Label(L10n.t("ios_channel_info_tasks", "Tasks"), systemImage: "checkmark.square")
                }
                .badge(count)
                .accessibilityLabel(Text(verbatim: Self.tasksAccessibilityLabel(openCount: count)))
                .accessibilityIdentifier("chat-more-tasks")

                if workspace.artifactFlags.isArtifactsEnabled {
                    Button {
                        model.push(.channelArtifacts(channelId: channelId, title: artifactsTitle))
                    } label: {
                        Label(L10n.t("ios_chat_more_artifacts", "Artifacts"), systemImage: "doc.richtext")
                    }
                    .accessibilityIdentifier("chat-more-artifacts")
                }
            }
            Section {
                if isDirectMessage {
                    if let profile {
                        Button(action: profile) {
                            Label(L10n.t("ios_chat_more_profile", "Profile"), systemImage: "person.circle")
                        }
                        .accessibilityIdentifier("chat-more-profile")
                    }
                } else {
                    Button {
                        model.push(.channelInfo(channelId))
                    } label: {
                        Label(L10n.t("ios_channel_info_title", "Channel info"), systemImage: "info.circle")
                    }
                    .accessibilityIdentifier("chat-more-info")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel(Text(verbatim: label))
        .raftLargeContent(systemImage: "ellipsis", label: label)
        .accessibilityIdentifier("chat-more")
        .task(id: channelId) {
            let store = workspace.taskStore
            guard store.cachedOpenCount(channelId: channelId) == nil else { return }
            _ = await store.openCount(channelId: channelId)
        }
    }

    /// "Tasks, 3 open"; "Tasks" at 0.
    static func tasksAccessibilityLabel(openCount: Int) -> String {
        guard openCount > 0 else { return L10n.t("ios_channel_info_tasks", "Tasks") }
        return L10n.f("ios_chat_more_tasks_a11y", "Tasks, %1$d open", openCount)
    }
}
