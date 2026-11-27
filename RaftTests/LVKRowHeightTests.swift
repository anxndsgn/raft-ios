import SwiftUI
import Testing
import UIKit
@testable import Raft

/// Build 8 §x: a ListViewKit row is measured by a fresh copy of its SwiftUI view (the sizer); a
/// row whose drawn content then took another height (an image's real ratio coming with its load,
/// in place of the 4:3 placeholder the sizer measured) kept the measured height, its content
/// centred in it: 50–90pt of blank around image rows in #general-feedback and #help. The row is
/// measured again at the height it draws, its content at its top.
///
/// Build 8 §d: the landing on a message (search, Activity) positions it as the SwiftUI stream did.
@MainActor
@Suite struct LVKRowHeightTests {
    /// A row standing in for an image row: the sizer's copy never appears, so it keeps the
    /// placeholder's height; the drawn copy takes `loaded` once on screen (the image came in).
    struct LoadingBox: View {
        let placeholder: CGFloat
        let loaded: CGFloat
        @State private var height: CGFloat?

        var body: some View {
            Color.blue
                .frame(height: height ?? placeholder)
                .padding(.top, 16)
                .task {
                    try? await Task.sleep(for: .milliseconds(50))
                    height = loaded
                }
        }
    }

    struct FixedBox: View {
        let height: CGFloat
        var body: some View { Color.green.frame(height: height).padding(.top, 16) }
    }

    func onScreen(_ container: LVKChatContainer) -> UIWindow? {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return nil }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        let root = UIViewController()
        window.rootViewController = root
        container.frame = root.view.bounds
        root.view.addSubview(container)
        window.isHidden = false
        return window
    }

    func item(_ id: String) -> LVKChatItem { LVKChatItem(id: id, kind: .loadingOlder) }

    @Test func aRowDrawnShorterThanMeasuredIsMeasuredAgain() async throws {
        let container = LVKChatContainer()
        container.render = { item in
            switch item.id {
            case "image": AnyView(LoadingBox(placeholder: 180, loaded: 120))
            default: AnyView(FixedBox(height: 40))
            }
        }
        guard let window = onScreen(container) else { return }
        defer { window.isHidden = true }
        container.update(items: [item("a"), item("image"), item("b")], environment: EnvironmentValues(), styleKey: "test")
        container.layoutIfNeeded()
        let measured = container.list.rectForRow(with: "image").height
        #expect(measured == 196)
        // The drawn row's image comes in; the row reports its height and is measured again.
        for _ in 0..<40 where container.list.rectForRow(with: "image").height != 136 {
            try await Task.sleep(for: .milliseconds(25))
        }
        let image = container.list.rectForRow(with: "image")
        let below = container.list.rectForRow(with: "b")
        print("LVKRowHeight measured \(measured) → drawn \(image.height); next row at +\(below.minY - image.maxY)")
        #expect(image.height == 136)
        // No blank between the image row and the next: it starts where the image row ends.
        #expect(abs(below.minY - image.maxY) < 0.5)
    }

    @Test func landingOffsetCentresTheRowInTheVisibleArea() {
        // Pro Max, #all: the list 870pt tall (to the composer), rows under 120pt (status bar and
        // title): the searched message's middle half way between them, 495pt from the top.
        let row = CGRect(x: 0, y: 2727, width: 440, height: 70)
        let y = LVKChatContainer.landingOffset(row: row, height: 870, top: 120, range: -120...5000)
        #expect(abs((row.midY - y) - 495) < 0.5)
        // Near the top of the content: as near as the content allows.
        #expect(LVKChatContainer.landingOffset(row: CGRect(x: 0, y: 40, width: 440, height: 70), height: 870, top: 120, range: -120...5000) == -120)
        // Near the end: on the end.
        #expect(LVKChatContainer.landingOffset(row: CGRect(x: 0, y: 5600, width: 440, height: 70), height: 870, top: 120, range: -120...5000) == 5000)
    }
}
