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
        // The card's edges are 10pt from the screen's.
        #expect(result.home.minX == 10)
        #expect(result.home.maxX == 430)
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

    /// Folded Duo: the row spans the content area (here 0…386, the side rail to its right); the
    /// card keeps 10pt from both of its edges.
    @Test func cardKeepsTenPointsInsideTheContentArea() {
        let result = MessageActionsOverlay.layout(rowFrame: CGRect(x: 0, y: 300, width: 386, height: 60), screen: CGSize(width: 466, height: 678), insets: UIEdgeInsets(top: 20, left: 0, bottom: 20, right: 80), menuRows: 6, reactions: true)
        #expect(result.home.minX == 10)
        #expect(result.home.maxX == 376)
        #expect(result.contentWidth == CGFloat(354))
        // Lifted it is drawn at exactly this frame (the lift is the shadow only, no scale).
        #expect(result.lifted.minX == 10)
        #expect(result.lifted.maxX == 376)
        let moved = MessageActionsOverlay.layout(rowFrame: CGRect(x: 0, y: 560, width: 386, height: 80), screen: CGSize(width: 466, height: 678), insets: UIEdgeInsets(top: 20, left: 0, bottom: 20, right: 80), menuRows: 6, reactions: true)
        #expect(moved.lifted.minY < moved.home.minY)
        #expect(moved.lifted.minX == 10)
        #expect(moved.lifted.width == 366)
    }

    /// 250…300, as wide as the widest row on one line (plus the 6pt padding on each side).
    @Test func menuWidthFollowsTheWidestRowWithinItsBounds() {
        #expect(MessageActionsOverlay.menuWidth(widestRow: 150) == 250)
        #expect(MessageActionsOverlay.menuWidth(widestRow: 260) == 272)
        #expect(MessageActionsOverlay.menuWidth(widestRow: 400) == 300)
    }

    /// A measured menu taller than rows × 46 (wrapped rows) moves the card by its real height.
    @Test func measuredMenuHeightIsWhatTheCardMakesRoomFor() {
        let result = MessageActionsOverlay.layout(rowFrame: CGRect(x: 0, y: 700, width: 440, height: 80), screen: screen, insets: insets, menuRows: 5, menuHeight: 300, reactions: true)
        // 956 − 34 − 8 − 300 − 10 = 604.
        #expect(result.lifted.maxY == 604)
        #expect(result.menuHeight == 300)
        #expect(!result.menuScrolls)
    }

    /// Large text on the folded Duo: the menu would push its last rows off the screen, so it
    /// takes what is left beside the card at its least (64) and scrolls; all of it stays on screen.
    @Test func menuTallerThanTheScreenAllowsIsCappedAndScrolls() {
        let screen = CGSize(width: 466, height: 678)
        let insets = UIEdgeInsets(top: 20, left: 0, bottom: 20, right: 80)
        let result = MessageActionsOverlay.layout(rowFrame: CGRect(x: 0, y: 300, width: 386, height: 200), screen: screen, insets: insets, menuRows: 6, menuHeight: 528, reactions: true)
        // Top 20 + 8 + 56 + 10 = 94; the menu's bottom 678 − 20 − 8 = 650; 650 − 10 − 64 − 94 = 482.
        #expect(result.menuHeight == 482)
        #expect(result.menuScrolls)
        #expect(result.lifted.minY == 94)
        #expect(result.lifted.height == 64)
        #expect(result.lifted.maxY + MessageActionsOverlay.gap + result.menuHeight == 650)
    }

    @Test func withoutReactionsTheSpaceStartsUnderTheSafeArea() {
        let result = layout(CGRect(x: 0, y: 60, width: 440, height: 40), reactions: false)
        #expect(result.lifted.minY == CGFloat(70))
    }
}
