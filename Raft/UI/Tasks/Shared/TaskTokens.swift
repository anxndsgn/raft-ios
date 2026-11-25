import SwiftUI

// Task colours (§15.1), kept out of `Tokens.swift`. Square = the status square's fill;
// Soft = the chip background.

extension Color {
    /// Same in light and dark (the old app's dark #FF6900 was too loud).
    static let taskTodo = Color(hex: 0xF8A16F)
    static let taskTodoSoft = Color(light: Color(hex: 0xFDE6DE), dark: Color(hex: 0x9E511E, alpha: 0.18))
    static let taskProgress = Color(hex: 0x27CCF3)
    static let taskProgressSoft = Color(light: Color(hex: 0xD7F2FE), dark: Color(hex: 0x005F7A, alpha: 0.18))
    static let taskReview = Color(light: Color(hex: 0xBBAFE6), dark: Color(hex: 0x9D8ADA))
    static let taskReviewSoft = Color(light: Color(hex: 0xEFECF9), dark: Color(hex: 0x6853A0, alpha: 0.24))
    static let taskDone = Color(light: Color(hex: 0xA9D877), dark: Color(hex: 0x20C16B))
    static let taskDoneSoft = Color(light: Color(hex: 0xDCFAC1), dark: Color(hex: 0x167641, alpha: 0.18))
    static let taskClosed = Color(light: Color(hex: 0xC0B9B1), dark: Color(hex: 0x8F8F8D))
    static let taskClosedSoft = Color(light: Color(hex: 0xE0DCD7), dark: Color(hex: 0x32322F))
    /// A stale task's time (no update for 3 days): 5.3:1 on white, 7.9:1 on the dark card.
    static let raftWarning = Color(light: Color(hex: 0xA8520F), dark: Color(hex: 0xF8A16F))
    /// The warm block behind task facts, handoff cards and source previews: warm on the white
    /// canvas, the card colour in dark (where both canvases are the same).
    static let raftTaskBlock = Color(light: .raftCanvasWarm, dark: .raftCard)
}

extension TaskStatus {
    /// The square's fill; nil for the hollow ones (Backlog, Unknown).
    var squareFill: Color? {
        switch self {
        case .todo: .taskTodo
        case .inProgress: .taskProgress
        case .inReview: .taskReview
        case .done: .taskDone
        case .closed: .taskClosed
        case .backlog, .unknown: nil
        }
    }

    /// The chip background (`raftFill` for Backlog and Unknown).
    var softFill: Color {
        switch self {
        case .todo: .taskTodoSoft
        case .inProgress: .taskProgressSoft
        case .inReview: .taskReviewSoft
        case .done: .taskDoneSoft
        case .closed: .taskClosedSoft
        case .backlog, .unknown: .raftFill
        }
    }

    /// The SF Symbol inside the square (colour-blind safe), if any.
    var squareSymbol: String? {
        switch self {
        case .inProgress: "play.fill"
        case .inReview: "eye.fill"
        case .done: "checkmark"
        case .closed: "xmark"
        case .unknown: "questionmark"
        case .backlog, .todo: nil
        }
    }

    /// Hollow, dashed tertiary edge.
    var isHollow: Bool { squareFill == nil }
}
