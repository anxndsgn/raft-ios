#if DEBUG
import Foundation

/// Headings, tables and code in a real conversation (`RAFT_PREVIEW=…`):
///
/// - `md`: all of it, Chinese and English, one message after the other.
/// - `md-tables`: a table narrower than the message, one wider, a half-written one and lines
///   that only look like a table.
/// - `md-code`: code with long lines scrolling sideways, one block with a language, one without;
///   `md-code-wrap`: the same with every block wrapped. The wrap button works in all of them.
@MainActor
enum Batch2RenderPreview {
    private static let screens = ["md", "md-tables", "md-code", "md-code-wrap"]

    static func handles(_ screen: String) -> Bool { screens.contains(screen) }

    static func install(_ screen: String, model: AppModel, workspace: Workspace) {
        CodeWrapPreference.shared.debugShow(screen == "md-code-wrap")
        let ref = ConversationRef(channelId: "c-mobile", title: "ship-mobile", kind: .channel)
        let store = workspace.conversation(for: ref)
        store.debugSeed(phase: .loaded, messages: messages(screen))
        model.homePath = [.conversation(ref)]
    }

    private static func messages(_ screen: String) -> [Message] {
        let contents: [String] = switch screen {
        case "md-tables": [narrowTable, wideTable, halfTable, notTables]
        case "md-code", "md-code-wrap": [swiftCode, plainCode]
        default: [headings, narrowTable, wideTable, swiftCode, plainCode, chinese]
        }
        return contents.enumerated().map { index, content in
            let agent = index.isMultiple(of: 2)
            return message(index + 1, agent: agent, minutes: Double(contents.count - index) * 4, content)
        }
    }

    // MARK: Contents

    private static let headings = """
    # Release 2.4

    The build is on internal testing. What is left before **Friday**:

    ## Before noon
    Close the last two crashes and update `CHANGELOG.md`.

    ### Who does what
    @leo reviews the notes, @maya signs off in #release.
    #release stays as it is, no heading: there is no space after the sign.
    """

    private static let narrowTable = """
    Crash rate by build:

    | Build | Users | Crashes |
    | :-- | --: | :-: |
    | 2.3.1 | 1,204 | 0.4% |
    | **2.4.0** | 318 | 0.1% |
    """

    private static let wideTable = """
    ## Open items
    | Item | Owner | Status | Notes | Due |
    | :--- | :--- | :---: | :--- | ---: |
    | Login crash | @leo | `fixed` | The session was read before it was restored, now it waits for the restore to finish | Dec 1 |
    | Release notes | @atlas | in review | See [the draft](https://example.com/notes), **two sections** are missing | Dec 2 |
    | 中文截图 | @maya | 未开始 | 需要五张 6.9 英寸的截图，浅色和深色各一套 | Dec 3 |
    | Rollout \\| phase 1 | @ruby | | | Dec 5 |

    The dates are for the testers, not for the store.
    """

    /// As a message being written ends: a header and no line under it yet.
    private static let halfTable = """
    Still being written:

    | Step | Result |
    | --
    """

    private static let notTables = """
    None of these is a table:

    a | b, just a line with a pipe

    | One | Two |
    | --- |
    | the line above has too few cells | so all of it stays text |
    """

    private static let swiftCode = """
    The fix waits for the session:

    ```swift
    func restoreSession(from store: SecureStore, retries: Int = 3) async throws -> Session {
        for attempt in 0..<retries {
            if let saved = try await store.read(Session.self, forKey: "session"), !saved.isExpired(at: .now) {
                return saved
            }
            guard attempt < retries - 1 else { break }

            try await Task.sleep(for: .milliseconds(200 * (attempt + 1))) // wait a little longer each time
        }
        throw SessionError.signedOut
    }
    ```

    Tests are green.
    """

    private static let plainCode = """
    Output of the last run:

    ```
    Test Suite 'SessionTests' passed at 2026-11-27 09:41:12.220
        Executed 48 tests, with 0 failures (0 unexpected) in 3.812 (3.901) seconds
    /Users/runner/work/raft-ios/raft-ios/Build/Products/Release-iphoneos/Raft.app/Frameworks/Session.framework
    ```
    """

    private static let chinese = """
    ## 今天的进度
    登录崩溃已经修好，下午发 **2.4.0**。

    | 任务 | 负责人 | 状态 |
    | --- | --- | :-: |
    | 修复登录崩溃 | @leo | 完成 |
    | 更新说明 | @maya | 进行中 |

    ```bash
    # 上传到内部测试，日志写到 build/upload.log
    ./scripts/upload.sh --build 318 --group "内部测试" --notes "修复登录崩溃，更新中文说明" 2>&1 | tee build/upload.log
    ```
    """

    // MARK: Messages

    private static func message(_ seq: Int, agent: Bool, minutes: Double, _ content: String) -> Message {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let mentions = [("leo", "u-leo", "user"), ("maya", "u-maya", "user"), ("atlas", "a-atlas", "agent"), ("ruby", "a-ruby", "agent")]
            .filter { content.contains("@" + $0.0) }
            .map { ["type": $0.2, "id": $0.1, "name": $0.0] }
        let object: [String: Any] = [
            "id": "md\(seq)", "seq": seq, "senderType": agent ? "agent" : "user",
            "senderId": agent ? "a-nova" : "u-leo", "senderName": agent ? "Nova" : "Leo Park",
            "content": content, "createdAt": formatter.string(from: Date().addingTimeInterval(-minutes * 60)),
            "mentions": mentions, "reactions": [String](), "attachments": [String](),
        ]
        do {
            return try RaftJSON.decode(Message.self, from: JSONSerialization.data(withJSONObject: object))
        } catch {
            fatalError("Batch 2 preview message does not decode: \(error)")
        }
    }
}
#endif
