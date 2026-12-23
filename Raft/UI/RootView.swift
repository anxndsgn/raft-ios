import SwiftUI

/// Launch → sign-in → main, cross-faded (§3, §7).
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    private enum Stage: Hashable {
        case launch
        case auth
        case main
    }

    private var stage: Stage {
        if model.signingOut { return .auth }
        switch model.session.phase {
        case .restoring: return .launch
        case .signedIn:
            if model.servers.needsChoice { return .auth }
            return model.workspace == nil ? .launch : .main
        case .signedOut, .secondFactor: return .auth
        }
    }

    var body: some View {
        @Bindable var model = model
        ZStack {
            switch stage {
            case .launch:
                // Fading out over the main UI: touches go through to it.
                LaunchView().transition(.opacity).allowsHitTesting(false)
            case .auth:
                AuthFlowView().transition(.opacity)
            case .main:
                if let workspace = model.workspace {
                    MainStage(workspace: workspace)
                        .environment(workspace)
                        .id(workspace.identityKey)
                        .transition(.opacity)
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: stage)
        .modifier(RaftToastOverlay(reportsTop: true))
        .sheet(item: $model.accountSheet, onDismiss: {
            model.flushPendingAccountLimitAlert()
        }) { mode in
            AddAccountSheet(mode: mode, initialEnvironment: model.environment)
        }
        .alert(
            L10n.t("ios_accounts_limit_alert_title", "Account limit reached"),
            isPresented: $model.showsAccountLimitAlert
        ) {
            Button(L10n.t("common_ok", "OK"), role: .cancel) {}
        } message: {
            Text(L10n.f("ios_accounts_limit_alert_message", "You can keep up to %1$d accounts signed in on this device. Sign out of one to add another.", AccountLimits.maxAccounts))
        }
        .alert(
            model.pendingSwitchDraft?.title ?? "",
            isPresented: Binding(
                get: { model.pendingSwitchDraft != nil },
                set: { if !$0 { model.pendingSwitchDraft = nil } }
            ),
            presenting: model.pendingSwitchDraft
        ) { _ in
            Button(L10n.t("common_cancel", "Cancel"), role: .cancel) {
                model.pendingSwitchDraft = nil
            }
            Button(L10n.t("ios_accounts_switch_action", "Switch"), role: .destructive) {
                model.confirmSwitchWithDraftLoss()
            }
        } message: { confirmation in
            Text(verbatim: confirmation.message)
        }
        .alert(
            model.pendingSignOut?.title ?? "",
            isPresented: Binding(
                get: { model.pendingSignOut != nil },
                set: { if !$0 { model.pendingSignOut = nil } }
            ),
            presenting: model.pendingSignOut
        ) { _ in
            Button(L10n.t("common_cancel", "Cancel"), role: .cancel) {
                model.pendingSignOut = nil
            }
            Button(L10n.t("settings_account_logout_action", "Sign out"), role: .destructive) {
                model.confirmPendingSignOut()
            }
        } message: { confirmation in
            Text(verbatim: confirmation.message)
        }
        .task { await model.start() }
        .onChange(of: model.session.phase) { model.syncWorkspace() }
        .onChange(of: model.servers.selectedServerId) { model.syncWorkspace() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.foreground() } }
        }
    }
}

/// The launch screen's look (yellow, mark) while the Keychain is read.
struct LaunchView: View {
    var body: some View {
        ZStack {
            Color("LaunchBackground").ignoresSafeArea()
            Image("LaunchMark")
                .resizable()
                .scaledToFit()
                .frame(width: 112, height: 102)
                .accessibilityLabel(Text(verbatim: "Raft"))
        }
    }
}

/// The Activity tab's icon while there is unread activity (§2.11): the tab's waveform with an
/// 8×8 pink square, 1pt ink ring, at its top-right. Drawn into an `.alwaysOriginal` bitmap (the
/// tab bar would tint a template image, and its own badge is a round number capsule), with a
/// selected and an unselected variant per appearance. The bar itself stays native.
enum ActivityTabImage {
    @MainActor private static var cache: [String: UIImage] = [:]

    @MainActor static func image(selected: Bool, dark: Bool, scale: CGFloat) -> UIImage {
        let key = "\(selected)|\(dark)|\(scale)"
        if let hit = cache[key] { return hit }
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        // Selected: the TabView tint (raftTextPrimary); unselected: the bar's default label color.
        let color = selected ? UIColor(Color.raftTextPrimary).resolvedColor(with: traits) : UIColor.label.resolvedColor(with: traits)
        let config = UIImage.SymbolConfiguration(textStyle: .body, scale: .large)
            .applying(UIImage.SymbolConfiguration(weight: .medium))
        guard let symbol = UIImage(systemName: "waveform.path.ecg", withConfiguration: config)?
            .withTintColor(color, renderingMode: .alwaysOriginal) else { return UIImage() }
        let glyph = symbol.size
        // Pad every side by the dot's overhang so the waveform stays centered in the item.
        let dot: CGFloat = 8
        let overhang: CGFloat = 4
        let canvas = CGSize(width: glyph.width + overhang * 2, height: glyph.height + overhang * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(scale, 1)
        let image = UIGraphicsImageRenderer(size: canvas, format: format).image { _ in
            symbol.draw(in: CGRect(x: overhang, y: overhang, width: glyph.width, height: glyph.height))
            let rect = CGRect(x: canvas.width - dot - 0.5, y: 0.5, width: dot, height: dot)
            let square = UIBezierPath(roundedRect: rect, cornerRadius: 2)
            UIColor(Color.raftPink).setFill()
            square.fill()
            square.lineWidth = 1
            UIColor(Color.raftInk).setStroke()
            square.stroke()
        }.withRenderingMode(.alwaysOriginal)
        cache[key] = image
        return image
    }
}

extension View {
    /// The pushes every tab's stack can show.
    func routeDestinations() -> some View {
        navigationDestination(for: AppRoute.self) { route in
            RouteView(route: route)
        }
    }
}

struct RouteView: View {
    let route: AppRoute
    @Environment(Workspace.self) private var workspace

    var body: some View {
        switch route {
        case .messageSearch, .artifactViewer:
            // No navigation bar (its own header): nothing to label, and the labeler's walk
            // over the window's views and accessibility elements was ~10ms of the open's
            // first frame (send-flow b6 #15).
            page
        default:
            page.backButtonAccessibility()
        }
    }

    @ViewBuilder private var page: some View {
        switch route {
        case .conversation(let ref):
            ChatView(
                store: workspace.conversation(for: ref),
                ref: ref,
                composer: workspace.composer(forKey: "chat:\(ref.channelId)"),
                unread: workspace.unreadEntry(for: ref)
            )
                .hidesTabBarWhenPushed()
        case .thread(let ref):
            ThreadView(
                store: workspace.thread(for: ref),
                composer: workspace.composer(forKey: "thread:\(ref.parentMessageId)")
            )
                .hidesTabBarWhenPushed()
        case .servers:
            ServerPickerView(showsBack: true)
        case .saved:
            SavedView()
        case .browseChannels:
            BrowseChannelsView()
        case .channelInfo(let channelId):
            ChannelInfoView(channelId: channelId)
        case .channelMembers(let channelId):
            ChannelMembersView(channelId: channelId)
        case .memberProfile(let userId, let name):
            MemberProfileView(userId: userId, nameHint: name)
        case .messageSearch:
            MessageSearchDestination()
        case .task(let ref):
            TaskPageView(ref: ref)
                .hidesTabBarWhenPushed()
        case .taskHistory(let ref):
            TaskHistoryView(ref: ref)
        case .channelTasks(let channelId):
            ChannelTasksView(channelId: channelId)
        case .agent(let agentId):
            AgentDetailView(agentId: agentId)
                .hidesTabBarWhenPushed()
        case .agentLog(let agentId):
            AgentLogView(agentId: agentId)
                .hidesTabBarWhenPushed()
        case .agentSubagent(let agentId, let runId):
            AgentSubagentDetailView(agentId: agentId, runId: runId)
                .hidesTabBarWhenPushed()
        case .agentWorkspace(let agentId):
            AgentWorkspaceView(agentId: agentId)
                .hidesTabBarWhenPushed()
        case .agentWorkspaceFile(let agentId, let path, let fileName):
            WorkspaceFilePreviewView(agentId: agentId, path: path, fileName: fileName)
                .hidesTabBarWhenPushed()
        case .agentChats(let agentId):
            AgentChatsView(agentId: agentId)
                .hidesTabBarWhenPushed()
        case .agentAppAccess(let agentId):
            AgentAppAccessView(agentId: agentId)
                .hidesTabBarWhenPushed()
        case .agentBuiltinScopes(let agentId):
            AgentBuiltinScopesView(agentId: agentId)
                .hidesTabBarWhenPushed()
        case .archivedAgents:
            ArchivedAgentsView()
                .hidesTabBarWhenPushed()
        case .agentUsage(let agentId):
            AgentUsageView(agentId: agentId)
                .hidesTabBarWhenPushed()
        case .agentReminders(let agentId):
            AgentRemindersView(agentId: agentId)
                .hidesTabBarWhenPushed()
        case .computer(let machineId):
            ComputerDetailView(machineId: machineId)
                .hidesTabBarWhenPushed()
        case .accounts:
            AccountsView()
        case .tabBarSettings:
            TabBarSettingsView()
        case .artifactViewer(let request):
            ArtifactViewerView(request: request)
                .hidesTabBarWhenPushed()
        case .channelArtifacts(let channelId, let title):
            ConversationArtifactsView(channelId: channelId, title: title)
                .hidesTabBarWhenPushed()
        }
    }
}
