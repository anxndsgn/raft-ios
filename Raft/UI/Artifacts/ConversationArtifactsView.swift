import SwiftUI

/// Conversation-scoped Artifacts list (§17.6, pushed from chat ⋯ → Artifacts).
struct ConversationArtifactsView: View {
    let channelId: String
    let title: String

    @Environment(AppModel.self) private var model
    @Environment(Workspace.self) private var workspace

    @State private var store: ConversationArtifactsStore?

    private var activeStore: ConversationArtifactsStore? {
        store?.channelId == channelId ? store : nil
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                content
                    .padding(.top, 12)
                Color.clear.frame(height: 24)
            }
        }
        .background(Color.raftCanvasWarm.ignoresSafeArea())
        .raftNavigationTitle(
            L10n.t("ios_conv_artifacts_title", "Artifacts"),
            subtitle: title.isEmpty ? nil : title
        )
        .refreshable {
            await detachedRefresh {
                await activeStore?.load()
            }
        }
        .resolvesAvatars(workspace.directory, avatarNeeds)
        .task(id: channelId) {
            let nextStore = workspace.conversationArtifacts(channelId: channelId)
            store = nextStore
            await nextStore.load()
        }
    }

    @ViewBuilder
    private var content: some View {
        if let activeStore {
            if !activeStore.hasLoaded && activeStore.isLoading {
                ArtifactsListSkeleton()
                    .transition(.opacity)
            } else if activeStore.error != nil && activeStore.rows.isEmpty {
                LoadErrorView(
                    title: L10n.t("ios_conv_artifacts_load_failed", "Couldn’t load Artifacts."),
                    top: 80
                ) {
                    Task { await activeStore.load() }
                }
            } else if activeStore.hasLoaded && activeStore.rows.isEmpty {
                EmptyStateView(
                    title: L10n.t("ios_conv_artifacts_empty_title", "No Artifacts in this conversation"),
                    detail: L10n.t(
                        "ios_conv_artifacts_empty_detail",
                        "Artifacts created or shared here will show up in this list."
                    ),
                    top: 120
                ) {
                    ArtifactStickerArt(systemImage: "doc.text", color: .raftYellow)
                }
            } else {
                RaftGroupCard {
                    ForEach(Array(activeStore.rows.enumerated()), id: \.element.id) { index, card in
                        if index > 0 { RowDivider(inset: 102) }
                        ArtifactListRow(
                            card: card,
                            news: ArtifactDashboardNews(),
                            images: workspace.artifactImages,
                            directory: workspace.directory,
                            readerId: workspace.currentUserId,
                            serverName: model.servers.selectedServer?.displayName,
                            isDimmed: false,
                            showsLocation: false,
                            showsVersion: true,
                            showsSettledBadge: workspace.artifactFlags.isSettledEnabled,
                            onTap: { openArtifact(card) }
                        )
                    }

                    if activeStore.hasMore {
                        RowDivider(inset: 0)
                        showMoreRow(activeStore)
                    }
                }
            }
        } else {
            ArtifactsListSkeleton()
        }
    }

    private func showMoreRow(_ activeStore: ConversationArtifactsStore) -> some View {
        Button {
            Task { await activeStore.loadMore() }
        } label: {
            HStack {
                Spacer()
                if activeStore.isLoadingMore {
                    ProgressView()
                } else {
                    Text(verbatim: L10n.t("thread_files_artifacts_show_more", "Show more Artifacts"))
                        .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftTextPrimary)
                }
                Spacer()
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .disabled(activeStore.isLoadingMore)
        .accessibilityIdentifier("conv-artifacts-show-more")
    }

    private func openArtifact(_ card: ArtifactCard) {
        model.push(.artifactViewer(ArtifactViewerRequest(
            id: card.canonicalId,
            version: nil,
            hostConversationId: channelId,
            panel: nil,
            commentId: nil,
            initialCard: card,
            titleHint: card.title
        )))
    }

    private var avatarNeeds: AvatarNeeds {
        var needs = AvatarNeeds()
        needs.add(channel: channelId)
        for card in activeStore?.rows ?? [] {
            needs.add(type: card.author.type, id: card.author.id, avatarURL: card.author.avatarUrl)
        }
        return needs
    }
}
