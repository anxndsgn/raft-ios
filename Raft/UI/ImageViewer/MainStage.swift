import SwiftUI

/// The tabs with what lies above them: the image viewer (31), the saved-message feedback (13.2),
/// the question cards' answering (qcard-spec §8) with its sheet (§5.2) and the action cards'
/// sheets (acard §5–§10). Built again with the workspace.
struct MainStage: View {
    let workspace: Workspace
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var viewer = ImageViewerModel()
    @State private var questions: QuestionCardCenter
    @State private var actions: ActionCardCenter
    /// A card's message on the web (the fallback card, an unsupported server).
    @State private var webURL: URL?

    init(workspace: Workspace) {
        self.workspace = workspace
        _questions = State(initialValue: QuestionCardCenter(workspace: workspace))
        _actions = State(initialValue: ActionCardCenter(workspace: workspace))
    }

    /// The card whose sheet is open, as the workspace holds it now (§10).
    private var heldSheetCard: ActionCard? {
        guard let target = actions.sheet else { return nil }
        return workspace.heldMessage(id: target.id)?.actionCard
    }

    var body: some View {
        @Bindable var questions = questions
        @Bindable var actions = actions
        ZStack {
            MainTabView()
            ImageViewerOverlay()
        }
        .environment(workspace.saved)
        .environment(viewer)
        .environment(questions)
        .environment(actions)
        .savedFeedback(workspace.saved, model: model)
        .sheet(item: $questions.sheet) { target in
            QuestionCardSheet(target: target, center: questions)
        }
        .background {
            // A second sheet host: the question cards' sheet and the action cards' come from
            // different centers.
            Color.clear
                .sheet(item: $actions.sheet) { target in
                    ActionCardSheet(target: target, center: actions)
                }
                .safariSheet($webURL)
        }
        .onChange(of: heldSheetCard) { _, card in
            if let target = actions.sheet { actions.heldCardChanged(target, card: card) }
        }
        .onChange(of: scenePhase) { _, phase in
            // Answers waiting out their Undo go before the app is suspended (§8.1).
            if phase == .background { questions.flush() }
        }
        .task {
            questions.showToast = { [model] item in
                var item = item
                item.keepsListClear = true
                model.showToast(item)
            }
            actions.showToast = { [model] item in
                var item = item
                item.keepsListClear = true
                model.showToast(item)
            }
            actions.openWeb = { url in webURL = url }
            actions.webBase = { [model] in (model.environment.webURL, model.servers.selectedServer?.slug) }
            actions.push = { [model] route in model.push(route) }
            #if DEBUG
            QuestionCardFixtures.install(on: questions, workspace: workspace)
            ActionCardFixtures.install(on: actions, workspace: workspace)
            #endif
        }
    }
}

/// The sheet of an action card's button (acard §5.2, §6.2, §7.2).
private struct ActionCardSheet: View {
    let target: ActionCardSheetTarget
    let center: ActionCardCenter

    var body: some View {
        switch target.action {
        case .agentCreate(let action):
            CreateAgentSheet(target: target, action: action, center: center)
        case .channelCreate(let action):
            CreateChannelSheet(target: target, action: action, center: center)
        case .addMember(let action):
            AddMembersSheet(target: target, action: action, center: center)
        }
    }
}
