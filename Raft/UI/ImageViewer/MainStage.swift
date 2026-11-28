import SwiftUI

/// The tabs with what lies above them: the image viewer (31), the saved-message feedback (13.2)
/// and the question cards' answering (qcard-spec §8) with its sheet (§5.2). Built again with the
/// workspace.
struct MainStage: View {
    let workspace: Workspace
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var viewer = ImageViewerModel()
    @State private var questions: QuestionCardCenter

    init(workspace: Workspace) {
        self.workspace = workspace
        _questions = State(initialValue: QuestionCardCenter(workspace: workspace))
    }

    var body: some View {
        @Bindable var questions = questions
        ZStack {
            MainTabView()
            ImageViewerOverlay()
        }
        .environment(workspace.saved)
        .environment(viewer)
        .environment(questions)
        .savedFeedback(workspace.saved, model: model)
        .sheet(item: $questions.sheet) { target in
            QuestionCardSheet(target: target, center: questions)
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
            #if DEBUG
            QuestionCardFixtures.install(on: questions, workspace: workspace)
            #endif
        }
    }
}
