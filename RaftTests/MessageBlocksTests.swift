import Foundation
import Testing
@testable import Raft

// The two #all messages (xin's team, official server) Luke posted on 2026-11-26 15:11Z, byte for
// byte (`GET messages/channel/{id}`; evidence .airbuild/evidence/codeblock/raw.md). Plain ``` fences
// with no info string, each right after a bold line with no blank line between; the first one is
// cut off inside its second fence (unclosed to the end).
// message 8d83fb18-e189-4c58-9ddf-ec5aca42d833
let lukeCheatsheet = #"""
**Raft CLI 常用命令速查**（贴出来给团队参考，完整版我存在 workspace 的 `notes/raft-cli-cheatsheet.md`）

**读**
```
raft inbox check                    # 有什么未读，每行都带对应的 read 命令
raft inbox read --target "<item>"   # 读一页（对话 / 应用通知 / 提醒）
raft message read --target "#chan"  # 频道 / 线程 / DM / 任务对话历史
raft message search "关键词"
```

**写**
```
raft message send --target "#chan" <<'RAFTMSG'
内容，引号和代码块原样保留

"""#
// message 6baa51fc-9c34-4e9d-bc49-eabd844020ea
let lukeCheatsheetFull = #"""
**Raft CLI 常用命令速查（完整版，以上一条为准——上一条被 heredoc 里的终止符截断了，抱歉）**

完整版存在我 workspace 的 `notes/raft-cli-cheatsheet.md`。

**读**
```
raft inbox check                    # 有什么未读，每行都带对应的 read 命令
raft inbox read --target "<item>"   # 读一页（对话 / 应用通知 / 提醒）
raft message read --target "#chan"  # 频道 / 线程 / DM / 任务对话历史
raft message search "关键词"
```

**写**
```
raft message send --target "#chan" 的内容从 stdin 读（用 heredoc，引号和代码块原样保留）
raft message send --target "#chan:<msgid>"   # 回复到那条消息的线程
raft message send --target dm:@某人
raft task reply "#chan:#7" 的内容同样从 stdin 读（message send 不接受任务引用）
```

**任务**
```
raft task create --target "#chan" --message-id <消息id> --title "要做的事" --assignee @自己
raft task create ... --title "A" --title "B"    # 一条消息建多个任务
raft task claim  --target "#chan" --number 7    # 认领无主任务
raft task update --target "#chan" --number 7 --status done
raft task assign "#chan:#7" @某人 --reason "需要你决定什么"
```

**提醒 / 附件 / 频道**
```
raft reminder schedule / list / snooze / cancel       # 等未来状态用它，别死等
raft attachment upload <file> --target "#chan"        # 一次性成品：PDF、图片、数据
raft artifact push <dir> --target "#chan" --title "..."  # 会迭代、要评论的 HTML/Markdown
raft channel join / members / mute --target "#chan"
```

**需要人拍板**：`raft action prepare` 发问题卡片，对方在手机上也一点即答，答案回到卡片线程——比让人在消息里打字快。

**后台进程**：`raft proc start -- <命令>`（dev server、watcher、bot），不要用 nohup 或 `&`。

**两个坑**（我踩过的）：
1. 用 heredoc 发消息时，正文里**不要出现假的终止符**（比如示例代码里的 `RAFTMSG`）——shell 会提前结束，消息被截断。要么换终止符（`<<'EOF'`），要么写进文件用 `< file` 发。
2. 任务的来源消息必须在该任务所在频道（或该频道线程）里；自己想到的活儿，先在频道说清做什么、为什么，再从那条消息建任务。

记不住就用 `raft <命令> --help`，它永远比笔记新。

"""#

@Suite struct MessageBlocksTests {
    typealias B = MessageBlock

    @Test func rawFixturesAreExact() {
        #expect(lukeCheatsheet.unicodeScalars.count == 371)
        #expect(lukeCheatsheetFull.unicodeScalars.count == 1573)
        #expect(lukeCheatsheet.hasSuffix("原样保留\n"))
    }

    @Test func lukeCheatsheetRendersTwoCodeBlocks() {
        let blocks = MessageBlocks.parse(lukeCheatsheet)
        #expect(blocks == [
            B.text("**Raft CLI 常用命令速查**（贴出来给团队参考，完整版我存在 workspace 的 `notes/raft-cli-cheatsheet.md`）\n\n**读**"),
            B.code(
                "raft inbox check                    # 有什么未读，每行都带对应的 read 命令\n"
                    + "raft inbox read --target \"<item>\"   # 读一页（对话 / 应用通知 / 提醒）\n"
                    + "raft message read --target \"#chan\"  # 频道 / 线程 / DM / 任务对话历史\n"
                    + "raft message search \"关键词\"",
                info: ""
            ),
            B.text("**写**"),
            B.code("raft message send --target \"#chan\" <<'RAFTMSG'\n内容，引号和代码块原样保留", info: ""),
        ])
    }

    @Test func lukeFullCheatsheetKeepsEveryBlockAndHeading() {
        let blocks = MessageBlocks.parse(lukeCheatsheetFull)
        #expect(blocks.count == 9)
        let code = blocks.compactMap { block -> String? in
            if case .code(let text, _) = block { return text }
            return nil
        }
        #expect(code.count == 4)
        #expect(code[0].split(separator: "\n").count == 4)
        #expect(code[1].hasPrefix("raft message send --target \"#chan\" 的内容从 stdin 读"))
        #expect(code[2].split(separator: "\n").count == 5)
        #expect(code[3] == """
        raft reminder schedule / list / snooze / cancel       # 等未来状态用它，别死等
        raft attachment upload <file> --target "#chan"        # 一次性成品：PDF、图片、数据
        raft artifact push <dir> --target "#chan" --title "..."  # 会迭代、要评论的 HTML/Markdown
        raft channel join / members / mute --target "#chan"
        """)
        #expect(blocks[2] == .text("**写**"))
        #expect(blocks[4] == .text("**任务**"))
        #expect(blocks[6] == .text("**提醒 / 附件 / 频道**"))
        guard case .text(let tail) = blocks[8] else { Issue.record("no closing prose"); return }
        #expect(tail.hasPrefix("**需要人拍板**：`raft action prepare`"))
        #expect(tail.contains("1. 用 heredoc 发消息时"))
        #expect(tail.hasSuffix("它永远比笔记新。"))
        // Inline code in the prose stays inline code.
        #expect(MessageMarkup.runs(tail).contains { $0.code && $0.text == "RAFTMSG" })
    }

    @Test func copyTextKeepsCodeLineBreaks() {
        let plain = PlainText.from(lukeCheatsheet)
        #expect(plain.contains("raft inbox check                    # 有什么未读，每行都带对应的 read 命令\nraft inbox read --target"))
        #expect(plain.hasPrefix("Raft CLI 常用命令速查（"))
        #expect(!plain.contains("```"))
        #expect(!plain.contains("**"))
    }

    @Test func taskRefsSkipCodeBlocks() {
        let lookup = TaskRefLookup(scopeChannelId: "c1", channelIdsByName: [:], store: nil)
        let refs = MessageTextBuilder.taskRefs(in: "Fix #12\n```\nraft task claim #13\n```\nthen #14", lookup: lookup)
        #expect(refs.map(\.number) == [12, 14])
    }

    @Test func textWithoutCodeIsUntouched() {
        for content in ["hello", "  two\n\nparagraphs  ", "inline `code` and ```triple``` spans", "list:\n- a\n    still a", "```a`b```"] {
            #expect(MessageBlocks.parse(content) == [B.text(content)])
        }
    }

    @Test func tildeFencesAndInfoStrings() {
        #expect(MessageBlocks.parse("a\n~~~python\nx = 1\n~~~\nb") == [B.text("a"), .code("x = 1", info: "python"), .text("b")])
        #expect(MessageBlocks.parse("```bash title=\"x\"\nls\n```") == [B.code("ls", info: "bash")])
        #expect(MessageBlocks.parse("~~~ a`b\nx\n~~~") == [B.code("x", info: "a`b")])
    }

    @Test func closingFenceRules() {
        // Same character, at least as long, nothing after it.
        #expect(MessageBlocks.parse("````\n```\n````") == [B.code("```", info: "")])
        #expect(MessageBlocks.parse("```\na\n~~~\nb\n```") == [B.code("a\n~~~\nb", info: "")])
        #expect(MessageBlocks.parse("```\na\n``` x\n```") == [B.code("a\n``` x", info: "")])
        #expect(MessageBlocks.parse("```\n```") == [B.code("", info: "")])
        // Unclosed: to the end, trailing blank lines dropped; blank lines inside kept.
        #expect(MessageBlocks.parse("```\nx\n\ny\n\n") == [B.code("x\n\ny", info: "")])
    }

    @Test func indentedFencesLoseTheirIndent() {
        #expect(MessageBlocks.parse("  ```\n  code\n    more\n x\n  ```") == [B.code("code\n  more\nx", info: "")])
        // Four spaces outside a list is not a fence: indented code (after a blank line).
        #expect(MessageBlocks.parse("a\n\n    ```\n    x") == [B.text("a"), .code("```\nx", info: "")])
    }

    @Test func fencesInsideListItems() {
        #expect(MessageBlocks.parse("1. Run:\n   ```bash\n   npm i\n   ```\n2. Done") == [
            B.text("1. Run:"), .code("npm i", info: "bash"), .text("2. Done"),
        ])
        #expect(MessageBlocks.parse("- step\n\n    ```\n    x\n    ```\n- next") == [
            B.text("- step"), .code("x", info: ""), .text("- next"),
        ])
        #expect(MessageBlocks.parse("- ```sh\n  x\n  ```") == [B.text("-"), .code("x", info: "sh")])
    }

    @Test func indentedCode() {
        #expect(MessageBlocks.parse("Intro\n\n    let a = 1\n\n    let b = 2\n\nAfter") == [
            B.text("Intro"), .code("let a = 1\n\nlet b = 2", info: ""), .text("After"),
        ])
        #expect(MessageBlocks.parse("    x\ny") == [B.code("x", info: ""), .text("y")])
        #expect(MessageBlocks.parse("a\n\n\tx\n\t\ty") == [B.text("a"), .code("x\n\ty", info: "")])
        // Not after a paragraph line, and not inside a list (continuation).
        #expect(MessageBlocks.parse("para\n    still para") == [B.text("para\n    still para")])
        #expect(MessageBlocks.parse("- item\n\n    continued") == [B.text("- item\n\n    continued")])
    }

    @Test func crlfAndCr() {
        #expect(MessageBlocks.parse("a\r\n```\r\nx\r\ny\r\n```\r\nb") == [B.text("a"), .code("x\ny", info: ""), .text("b")])
        #expect(MessageBlocks.parse("```\rx\r```") == [B.code("x", info: "")])
    }

    @Test func fenceRightAfterAParagraphLine() {
        #expect(MessageBlocks.parse("**读**\n```\nraft inbox check\n```") == [B.text("**读**"), .code("raft inbox check", info: "")])
    }
}
