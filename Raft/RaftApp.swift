import SwiftUI

@main
struct RaftApp: App {
    @State private var model: AppModel

    init() {
        // Before any hosting view: the chat knows a keyboard move before SwiftUI lays it out.
        KeyboardMotion.shared.start()
        AirCrashReports.start(apiKey: FeedbackConfig.appKey, endpoint: "https://apps.air.build/v1/ingest/crashes", teamID: FeedbackConfig.teamID)
        RaftFonts.applyAppearance()
        #if DEBUG
        if let state = DMCapsulePreview.requestedState {
            _model = State(initialValue: DMCapsulePreview.model(for: state))
            return
        }
        if let count = TaskDiscussionSeed.requestedCount {
            _model = State(initialValue: TaskDiscussionSeed.model(count: count))
            return
        }
        if let screen = ProcessInfo.processInfo.environment["RAFT_PREVIEW"], !screen.isEmpty {
            _model = State(initialValue: PreviewGallery.model(for: screen))
            return
        }
        #endif
        _model = State(initialValue: AppModel.live())
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let lang = L10n.previewLocaleIdentifier {
                RootView()
                    .environment(model)
                    .environment(\.locale, Locale(identifier: lang))
            } else {
                RootView()
                    .environment(model)
            }
            #else
            RootView()
                .environment(model)
            #endif
        }
    }
}
