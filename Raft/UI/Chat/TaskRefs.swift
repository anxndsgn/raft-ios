import SwiftUI
import UIKit

// Tasks in the chat (§15.8, 43b): task ref chips, their links, the "Create task from message"
// menu item and its sheet, and the "Created #13 · Open" toast.

// MARK: Syntax

/// Task refs in message text (web `raftRefs.ts`, raft-mobile `RaftMarkdownTaskRef.kt`): the bare
/// `#12` (a task of the conversation being read) and `#channel:#12` (task 12 of `#channel`).
enum TaskRefSyntax {
    /// `[1-9][0-9]*` (`#07` is not a task), at most 9 digits.
    static func number<S: StringProtocol>(_ text: S) -> Int? {
        guard let first = text.first, ("1"..."9").contains(first), text.count <= 9,
              text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(text)
    }

    /// Keywords before a bare `#12` (separated only by horizontal spaces) that mark a non-task
    /// reference such as `PR #49`, `pull #12`, `MR #7`, or `issue #3`.
    static let excludedPrecedingWords: Set<String> = ["pr", "pull", "mr", "issue"]

    /// True when the text immediately before `#` (in `piece`, continuing backwards into `preceding`
    /// across inline Markdown runs) is one of `excludedPrecedingWords` followed only by spaces.
    static func hasExcludedPrecedingWord(in piece: String, before hashIndex: String.Index, preceding: String = "") -> Bool {
        enum Cursor {
            case piece(String.Index)
            case preceding(String.Index)
        }
        func prev(_ cursor: Cursor) -> (Character, Cursor)? {
            switch cursor {
            case .piece(let i):
                if i > piece.startIndex {
                    let p = piece.index(before: i)
                    return (piece[p], .piece(p))
                }
                guard !preceding.isEmpty else { return nil }
                let p = preceding.index(before: preceding.endIndex)
                return (preceding[p], .preceding(p))
            case .preceding(let i):
                guard i > preceding.startIndex else { return nil }
                let p = preceding.index(before: i)
                return (preceding[p], .preceding(p))
            }
        }
        var cursor: Cursor = .piece(hashIndex)
        var sawSpace = false
        while let (ch, next) = prev(cursor), isHorizontalSpace(ch) {
            sawSpace = true
            cursor = next
        }
        guard sawSpace else { return false }

        var reversedWord: [Character] = []
        while let (ch, next) = prev(cursor), isASCIIWordChar(ch) {
            reversedWord.append(ch)
            cursor = next
            if reversedWord.count > 8 { return false }
        }
        guard !reversedWord.isEmpty else { return false }
        return excludedPrecedingWords.contains(String(reversedWord.reversed()).lowercased())
    }

    private static func isHorizontalSpace(_ ch: Character) -> Bool {
        ch == " " || ch == "\t" || ch == "\u{00A0}" || ch == "\u{3000}"
    }

    private static func isASCIIWordChar(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_")
    }

    /// `#channel` ended at `end`; when `:#12` follows, the number and the index after it. The
    /// channel name starts with a letter and holds letters, digits, `-` and `_`; the number is
    /// not followed by a word character (`#ship:#12abc` is not a ref).
    static func qualified(channel: String, in piece: String, from end: String.Index) -> (Int, String.Index)? {
        guard let first = channel.first, first.isLetter,
              channel.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        guard piece[end...].hasPrefix(":#") else { return nil }
        let start = piece.index(end, offsetBy: 2)
        var after = start
        while after < piece.endIndex, piece[after].isASCII, piece[after].isNumber { after = piece.index(after: after) }
        if after < piece.endIndex, piece[after].isLetter || piece[after].isNumber || piece[after] == "_" { return nil }
        guard let number = number(piece[start..<after]) else { return nil }
        return (number, after)
    }
}

/// A task ref as drawn: the task's channel and number, and the text it was written as.
struct TaskRefTarget: Hashable, Sendable {
    var channelId: String
    var number: Int
    /// `#12` or `#ship-mobile:#12`.
    var label: String

    var url: URL { TaskRefLink.url(self) }
}

/// The link on a task chip's text: `raft-task://open?channel=<id>&number=<n>&label=<#12>`.
/// `ChatView`'s `openURL` turns it into the task page.
enum TaskRefLink {
    static let scheme = "raft-task"

    static func url(_ target: TaskRefTarget) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "open"
        components.queryItems = [
            URLQueryItem(name: "channel", value: target.channelId),
            URLQueryItem(name: "number", value: String(target.number)),
            URLQueryItem(name: "label", value: target.label),
        ]
        return components.url ?? URL(string: "\(scheme)://open")!
    }

    static func parse(_ url: URL) -> TaskRefTarget? {
        guard url.scheme == scheme, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        func value(_ name: String) -> String? { components.queryItems?.first { $0.name == name }?.value }
        guard let channelId = value("channel"), !channelId.isEmpty,
              let number = value("number").flatMap({ Int($0) }), number > 0 else { return nil }
        return TaskRefTarget(channelId: channelId, number: number, label: value("label") ?? "#\(number)")
    }
}

// MARK: Lookup

/// What message text needs to draw task chips: which channel a bare `#12` belongs to, channel
/// ids by name for `#channel:#12`, and the store for statuses (observed: chips recolour when a
/// status arrives or changes).
struct TaskRefLookup {
    /// The channel of a bare `#12`: the conversation itself, or a task conversation's channel.
    var scopeChannelId: String?
    /// Lowercased channel name → id.
    var channelIdsByName: [String: String]
    var store: TaskStore?

    func channelId(named name: String) -> String? {
        channelIdsByName[name.lowercased()]
    }

    @MainActor func status(channelId: String, number: Int) -> TaskStatus? {
        store?.status(channelId: channelId, number: number)
    }

    @MainActor func isMissing(channelId: String, number: Int) -> Bool {
        store?.isMissing(channelId: channelId, number: number) ?? false
    }

    /// The task target to render as a chip for a bare `#word`, or nil when it should stay plain
    /// text (invalid number, no scope channel, or confirmed nonexistent).
    @MainActor func bareTarget(word: String) -> TaskRefTarget? {
        guard let scope = scopeChannelId,
              let number = TaskRefSyntax.number(word),
              !isMissing(channelId: scope, number: number) else { return nil }
        return TaskRefTarget(channelId: scope, number: number, label: "#" + word)
    }

    /// The task target to render as a chip for `#channel:#number`, or nil when the channel is
    /// unknown or the task is confirmed nonexistent.
    @MainActor func qualifiedTarget(channel: String, number: Int) -> TaskRefTarget? {
        guard let channelId = channelId(named: channel),
              !isMissing(channelId: channelId, number: number) else { return nil }
        return TaskRefTarget(channelId: channelId, number: number, label: "#\(channel):#\(number)")
    }

    /// "Task 12, In progress"; "Task #12" while the status is unknown.
    @MainActor func accessibilityLabel(_ target: TaskRefTarget) -> String {
        guard let status = status(channelId: target.channelId, number: target.number) else {
            return TaskStrings.taskNumber(target.number)
        }
        return TaskChatStrings.refA11y(target.number, status)
    }
}

// MARK: Chip square

/// The ref chip's status square (10pt, `TaskStatusSquare.image`) with the 3pt gap before the
/// digits built in; a clear image of the same size while the status loads, so the chip keeps its
/// width.
enum TaskRefChipImage {
    static let squareSize: CGFloat = 10
    /// The square bitmap has a 1pt margin; 2 more make the 3pt gap.
    static let gap: CGFloat = 2

    @MainActor private static var cache: [String: UIImage] = [:]

    @MainActor static func image(status: TaskStatus?, dark: Bool, scale: CGFloat) -> UIImage {
        let key = "\(status?.rawValue ?? "-")|\(dark)|\(scale)"
        if let hit = cache[key] { return hit }
        let square = status.map { TaskStatusSquare.image(status: $0, size: squareSize, dark: dark, scale: scale) }
            ?? TaskStatusSquare.placeholder(size: squareSize, scale: scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(scale, 1)
        let size = CGSize(width: square.size.width + gap, height: square.size.height)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            square.draw(at: .zero)
        }.withRenderingMode(.alwaysOriginal)
        cache[key] = image
        return image
    }
}

// MARK: Opening

extension AppModel {
    /// Opens a task ref's page: at once when the task is known, after one lookup otherwise.
    /// A ref that does not exist gets the "wasn't found" toast instead.
    func openTaskRef(_ target: TaskRefTarget, store: TaskStore) {
        if let task = store.cachedTask(channelId: target.channelId, number: target.number) {
            openTask(task)
            return
        }
        if store.isMissing(channelId: target.channelId, number: target.number) {
            showToast(.failure(TaskChatStrings.refMissing(target.label)))
            return
        }
        Task {
            if let task = await store.task(channelId: target.channelId, number: target.number) {
                openTask(task)
            } else if store.isMissing(channelId: target.channelId, number: target.number) {
                showToast(.failure(TaskChatStrings.refMissing(target.label)))
            } else {
                // Not answered (offline): the page shows its own loading error and retry.
                openTask(TaskRef(channelId: target.channelId, number: target.number, channelName: store.channelList.channel(id: target.channelId)?.name))
            }
        }
    }
}

// MARK: Create task from message (43b / 43c)

enum TaskMessageMenu {
    /// "Create task from message" is offered in channels and DMs the person can write tasks in;
    /// not in previews, threads or task conversations, and not on system lines or deleted messages.
    static func offersCreateTask(kind: ConversationKind, isPreview: Bool, canWrite: Bool, message: Message) -> Bool {
        guard kind == .channel || kind == .directMessage, !isPreview, canWrite, !message.isDeleted else { return false }
        return message.senderType != "system" && message.messageType != "system"
    }

    static func item(_ action: @escaping () -> Void) -> MessageMenuItem {
        MessageMenuItem(id: "task", title: TaskChatStrings.fromMessage, systemImage: "checkmark.square", action: action)
    }

    /// Adds the item under "Copy text" (43b) when it is offered.
    static func insert(into items: inout [MessageMenuItem], offered: Bool, action: @escaping () -> Void) {
        guard offered else { return }
        let index = items.firstIndex { $0.id == "copy" }.map { $0 + 1 } ?? items.count
        items.insert(item(action), at: index)
    }
}

extension View {
    /// Opens `raft-task://` links in views outside `ChatView` (threads, head-only task pages).
    func taskRefLinks(taskStore: TaskStore, model: AppModel) -> some View {
        modifier(TaskRefLinksModifier(taskStore: taskStore, model: model))
    }

    /// The chat's task hooks: task links open the task page (or say it was not found), and the
    /// New task sheet from a message, which ends in the "Created #13 · Open" toast (43c).
    func taskChat(newTaskFrom: Binding<Message?>, channelId: String, taskStore: TaskStore, model: AppModel) -> some View {
        modifier(TaskChatModifier(newTaskFrom: newTaskFrom, channelId: channelId, taskStore: taskStore, model: model))
    }
}

private struct TaskRefLinksModifier: ViewModifier {
    let taskStore: TaskStore
    let model: AppModel

    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            if let target = TaskRefLink.parse(url) {
                MainActor.assumeIsolated { model.openTaskRef(target, store: taskStore) }
                return .handled
            }
            return .systemAction
        })
    }
}

private struct TaskChatModifier: ViewModifier {
    @Binding var newTaskFrom: Message?
    let channelId: String
    let taskStore: TaskStore
    let model: AppModel
    @Environment(\.questionCardChannelId) private var questionCardChannelId

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                if let target = TaskRefLink.parse(url) {
                    MainActor.assumeIsolated { model.openTaskRef(target, store: taskStore) }
                    return .handled
                }
                let hostConversationId = questionCardChannelId == nil ? channelId : nil
                let handled = MainActor.assumeIsolated {
                    model.handleArtifactURL(url, hostConversationId: hostConversationId)
                }
                return handled ? .handled : .systemAction
            })
            .sheet(item: $newTaskFrom) { message in
                NewTaskSheet(origin: .message(message, channelId: channelId)) { task in
                    newTaskFrom = nil
                    let model = model
                    model.showToast(.success(
                        TaskChatStrings.created(task.number),
                        action: RaftToastItem.Action(title: TaskChatStrings.open) { model.openTask(task) }
                    ))
                }
            }
            #if DEBUG
            .task {
                // Preview gallery 43c: the sheet over the chat.
                guard TaskPreviewGalleryWP4.opensSheet, channelId == TaskPreviewGalleryWP4.channelId else { return }
                try? await Task.sleep(for: .milliseconds(700))
                newTaskFrom = TaskPreviewGalleryWP4.sourceMessage
            }
            #endif
    }
}

/// Shows the New task sheet for a message picked in the long-press overlay, once the overlay
/// (a full-screen cover) has gone: a sheet asked for while it is still up is dropped.
@MainActor
func presentAfterOverlay(_ interactions: MessageInteractions, _ show: @escaping @MainActor () -> Void) {
    Task { @MainActor in
        var waited = 0
        while interactions.target != nil, waited < 30 {
            try? await Task.sleep(for: .milliseconds(50))
            waited += 1
        }
        try? await Task.sleep(for: .milliseconds(50))
        show()
    }
}

// MARK: Strings

enum TaskChatStrings {
    static var fromMessage: String { L10n.t("ios_task_from_message", "Create task from message") }
    /// "#12 wasn't found. It may have been deleted."
    static func refMissing(_ label: String) -> String {
        L10n.f("ios_task_ref_missing", "%1$@ wasn’t found. It may have been deleted.", label)
    }
    /// "Task 12, In progress".
    static func refA11y(_ number: Int, _ status: TaskStatus) -> String {
        L10n.f("ios_task_ref_a11y", "Task %1$d, %2$@", number, TaskStrings.statusName(status))
    }
    /// Same key and English as WP2's sheet uses.
    static func created(_ number: Int) -> String { L10n.f("ios_task_created", "Created #%1$d", number) }
    static var open: String { L10n.t("ios_task_open", "Open") }
}
