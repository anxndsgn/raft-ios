import CoreGraphics
import Testing
import UIKit
@testable import Raft

/// 12b-A: where the long-press card lifts to (iPhone Pro Max-like screen, 5 menu rows).
@MainActor
@Suite struct MessageActionsLayoutTests {
    let screen = CGSize(width: 440, height: 956)
    let insets = UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)

    func layout(_ row: CGRect, reactions: Bool = true) -> MessageActionsOverlay.Layout {
        MessageActionsOverlay.layout(rowFrame: row, screen: screen, insets: insets, menuRows: 5, reactions: reactions)
    }

    /// Space: 62 + 8 + 56 + 10 = 136 … 956 − 34 − 8 − (5 × 46 + 12) − 10 = 662.
    @Test func midScreenShortMessageStaysPut() {
        let result = layout(CGRect(x: 0, y: 400, width: 440, height: 60))
        #expect(result.home == result.lifted)
        #expect(result.home.minY == 400 - MessageActionsOverlay.cardPadding.top)
        // Text stays at the row's 16pt inset and width.
        #expect(result.home.minX + MessageActionsOverlay.cardPadding.leading == 16)
        #expect(result.contentWidth == CGFloat(408))
        #expect(!result.isCut)
    }

    @Test func bottomMessageMovesOnlyByOverflow() {
        let result = layout(CGRect(x: 0, y: 700, width: 440, height: 80))
        // Card 700 − 12 … 780 + 12 = 792; bottom 662: up by 130.
        #expect(result.lifted.maxY == 662)
        #expect(result.home.minY - result.lifted.minY == 130)
        #expect(result.lifted.height == result.home.height)
    }

    @Test func topMessageMovesDownByOverflow() {
        let result = layout(CGRect(x: 0, y: 100, width: 440, height: 60))
        #expect(result.lifted.minY == 136)
        #expect(result.lifted.minY - result.home.minY == 48)
    }

    @Test func tallMessageIsCutToTheSpace() {
        let result = layout(CGRect(x: 0, y: 300, width: 440, height: 900))
        #expect(result.isCut)
        #expect(result.lifted.minY == 136)
        #expect(result.lifted.maxY == 662)
        #expect(result.liftedContentHeight == CGFloat(502))
        #expect(result.homeContentHeight == 900)
    }

    @Test func withoutReactionsTheSpaceStartsUnderTheSafeArea() {
        let result = layout(CGRect(x: 0, y: 60, width: 440, height: 40), reactions: false)
        #expect(result.lifted.minY == CGFloat(70))
    }
}
