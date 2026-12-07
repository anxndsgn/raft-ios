import Foundation
import Testing
@testable import Raft

/// Micro-benchmarks for Rafto's hottest CPU paths (JSON decoding, date parsing, regex/markup,
/// Litext attributed text caching, Home/Task store derivations, realtime event decoding, and
/// streaming message updates). Used to measure concrete before/after speedups.
struct PerfBenchmarkTests {
    private static func elapsedMs(_ body: () throws -> Void) rethrows -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        try body()
        return (CFAbsoluteTimeGetCurrent() - start) * 1000
    }

    private static func sampleMessagePageData(count: Int = 50) -> Data {
        var msgs: [String] = []
        msgs.reserveCapacity(count)
        for i in 1...count {
            let day = String(format: "%02d", (i % 28) + 1)
            let hour = String(format: "%02d", i % 24)
            let minute = String(format: "%02d", (i * 7) % 60)
            let msg = """
            {"id":"m-\(i)","seq":\(i),"channelId":"c-1","senderType":"\(i % 3 == 0 ? "agent" : "user")","senderId":"u-\(i % 10)","senderName":"User \(i % 10)","content":"Here is message #\(i) with **bold**, `inline_code`, @alice and #general plus task #\(i)","createdAt":"2026-11-\(day)T\(hour):\(minute):12.345Z","attachments":[{"id":"att-\(i)","filename":"shot-\(i).png","mimeType":"image/png","sizeBytes":245760,"width":1200,"height":800}],"reactions":[{"emoji":"👍","count":2,"reactorIds":["u-1","u-2"],"reactorNames":["Alice","Bob"]}],"mentions":[{"type":"user","id":"u-1","name":"alice"}],"threadSummary":{"threadChannelId":"t-\(i)","replyCount":3,"unreadCount":1}}
            """
            msgs.append(msg)
        }
        var summaries: [String] = []
        for i in stride(from: 1, through: count, by: 5) {
            summaries.append("""
            "m-\(i)":{"threadChannelId":"t-\(i)","parentMessageId":"m-\(i)","replyCount":3,"unreadCount":1,"lastReplyAt":"2026-11-20T12:00:00.000Z","participantIds":["u-1","u-2"],"latestReplies":[{"messageId":"r-\(i)","seq":\(1000 + i),"preview":"Looks good!","senderId":"u-2","senderType":"user","senderName":"Bob","createdAt":"2026-11-20T12:00:00.000Z"}],"followed":true}
            """)
        }
        let json = """
        {"messages":[\(msgs.joined(separator: ","))],"historyLimited":false,"threadSummariesByParentMessageId":{\(summaries.joined(separator: ","))}}
        """
        return Data(json.utf8)
    }

    @MainActor @Test func benchmarkHotPaths() throws {
        // 1. MessagePage decoding (50 rich messages x 20)
        let pageData = Self.sampleMessagePageData(count: 50)
        var decodedCount = 0
        let decodeMs = try Self.elapsedMs {
            for _ in 0..<20 {
                let page = try RaftJSON.decode(MessagePage.self, from: pageData)
                decodedCount += page.messages.count
            }
        }
        #expect(decodedCount == 1000)

        // 2. SocketPacket + RealtimeEvent decoding (200 frames)
        let socketFrame = #"2["message:new",{"message":{"id":"m-999","seq":999,"channelId":"c-1","senderType":"agent","senderId":"a-1","senderName":"Bot","content":"Hello **world** `code`","createdAt":"2026-11-20T06:38:12.123Z","attachments":[{"id":"a1","filename":"f.png","mimeType":"image/png","sizeBytes":1024}],"reactions":[{"emoji":"🔥","count":1,"reactorIds":["u-1"],"reactorNames":["A"]}],"mentions":[{"type":"user","id":"u-1","name":"A"}]}}]"#
        var eventsDecoded = 0
        let socketMs = Self.elapsedMs {
            for _ in 0..<200 {
                if let packet = SocketPacket.parse(socketFrame), let name = packet.eventName {
                    _ = RealtimeEvent.decode(name: name, args: packet.arguments)
                    eventsDecoded += 1
                }
            }
        }
        #expect(eventsDecoded == 200)

        // 3. Uncached RaftDate.parse (5,000 unique timestamps, ISO + Postgres)
        let dates: [String] = (0..<5000).map { i in
            let sec = i % 60
            let min = (i / 60) % 60
            let hr = (i / 3600) % 24
            if i % 2 == 0 {
                return String(format: "2026-11-20T%02d:%02d:%02d.%03dZ", hr, min, sec, i % 1000)
            } else {
                return String(format: "2026-11-20 %02d:%02d:%02d.%06d+00", hr, min, sec, (i * 13) % 1_000_000)
            }
        }
        var parsedDates = 0
        let dateMs = Self.elapsedMs {
            for text in dates {
                if RaftDate.parse(text) != nil { parsedDates += 1 }
            }
        }
        #expect(parsedDates == 5000)

        // 4. ArtifactLinks.extractTargets on 1,000 chat messages (80% plain, 20% URLs)
        let appHosts: Set<String> = ["app.raft.build"]
        let samples: [String] = (0..<1000).map { i in
            i % 5 == 0
                ? "Check out https://app.raft.build/artifacts/pt_11111111-2222-3333-4444-555555555555 for details"
                : "Just a normal chat message number \(i) with no links at all"
        }
        var targetTotal = 0
        let artifactRegexMs = Self.elapsedMs {
            for text in samples {
                targetTotal += ArtifactLinks.extractTargets(from: text, appHosts: appHosts).count
            }
        }
        #expect(targetTotal == 200)

        // 5. LitextMarkup.attributed caching on messages containing `#` (100 messages x 5 passes)
        LitextMarkup.clearCache()
        let channelNames = Set((0..<80).map { "channel-\($0)" })
        let hashMessages = (0..<100).map { i in
            "Heading #\(i) in #channel-\(i % 20) with **bold** and `code_\(i)` and @alice"
        }
        let core = TestCore(session: sampleSession())
        let prefs = AppPreferences.inMemory(readOnly: true)
        let channelList = ChannelListStore(api: core.api, serverId: "s-1", currentUserId: "u-1")
        let taskStore = TaskStore(api: core.api, serverId: "s-1", currentUserId: "u-1", preferences: prefs, channelList: channelList)
        let taskRefs = TaskRefLookup(scopeChannelId: "c-1", channelIdsByName: ["channel-0": "c-0"], store: taskStore)
        var attrLen = 0
        let litextMs = Self.elapsedMs {
            for _ in 0..<5 {
                for text in hashMessages {
                    attrLen += LitextMarkup.attributed(
                        text,
                        mentions: [MessageMention(type: "user", id: "u-1", name: "alice")],
                        currentUserId: "u-1",
                        channelNames: channelNames,
                        taskRefs: taskRefs,
                        artifactChips: [:],
                        size: 17,
                        leading: 5,
                        dark: false
                    ).length
                }
            }
        }
        #expect(attrLen > 0)

        // 6. ChannelListStore + HomeSections (80 channels + 60 DMs x 100 body passes)
        let channelsJSON = (0..<80).map { i in
            """
            {"id":"c-\(i)","name":"channel-\(i)","type":"channel","joined":true,"lastMessageAt":"2026-11-20T06:00:\(String(format: "%02d", i % 60))Z","maxReadSeq":10}
            """
        }.joined(separator: ",")
        let dmsJSON = (0..<60).map { i in
            """
            {"id":"d-\(i)","name":"dm-\(i)","type":"dm","peerType":"\(i % 2 == 0 ? "agent" : "user")","peerId":"p-\(i)","peerName":"peer-\(i)","lastMessageAt":"2026-11-20T05:00:\(String(format: "%02d", i % 60))Z","maxReadSeq":5}
            """
        }.joined(separator: ",")
        let decodedChannels = try RaftJSON.decode([Channel].self, from: Data("[\(channelsJSON)]".utf8))
        let decodedDMs = try RaftJSON.decode(DirectMessageList.self, from: Data("[\(dmsJSON)]".utf8)).dms
        channelList.debugSeed(phase: .loaded, channels: decodedChannels, directMessages: decodedDMs)
        var homeRowCount = 0
        let homeMs = Self.elapsedMs {
            for _ in 0..<100 {
                let _ = channelList.attentionCount
                let sections = HomeSections.make(
                    channelRows: channelList.channelRows,
                    directMessageRows: channelList.directMessageRows,
                    directMessages: channelList.directMessages,
                    pinnedRefs: [SidebarOrder.PinnedRef(kind: "channel", id: "c-0"), SidebarOrder.PinnedRef(kind: "agent", id: "p-2")],
                    hiddenDmIds: [],
                    unreadIds: ["c-1", "d-1"]
                )
                homeRowCount += sections.channels.count + sections.directMessages.count
            }
        }
        #expect(homeRowCount > 0)

        // 7. TaskStore writableChannels + TaskGrouping (80 channels, 300 tasks x 30 passes)
        let sampleTasks: [TaskItem] = (0..<300).map { i in
            let statuses: [TaskStatus] = [.inProgress, .inReview, .todo, .backlog, .done, .closed]
            return TaskItem(
                id: "t-\(i)",
                number: i + 1,
                channelId: "c-\(i % 80)",
                channelName: "channel-\(i % 80)",
                title: "Task number \(i)",
                status: statuses[i % statuses.count],
                creator: TaskActor(type: "user", id: "u-1", name: "Me"),
                assignee: TaskActor(type: "user", id: "u-1", name: "Me"),
                createdAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(i * 60)),
                updatedAt: Date(timeIntervalSince1970: 1_700_100_000 + Double(i * 60))
            )
        }
        taskStore.debugSeed(tasks: sampleTasks, mineAssigned: sampleTasks.prefix(150).map(\.id), mineStarted: sampleTasks.dropFirst(150).map(\.id))
        var taskOps = 0
        let taskMs = Self.elapsedMs {
            for _ in 0..<30 {
                taskOps += taskStore.writableChannels.count
                taskOps += taskStore.mineGroups().count
                taskOps += taskStore.allGroups().count
                taskOps += taskStore.boardColumns(.all).count
            }
        }
        #expect(taskOps > 0)

        // 8. ConversationStore live receive (100 msgs) + streaming applyUpdate (100 tail chunks)
        let conv = ConversationStore(channelId: "c-1", kind: .channel, title: "general", currentUserId: "u-1", api: core.api, preferences: prefs)
        let initialPage = try RaftJSON.decode(MessagePage.self, from: pageData)
        conv.debugSeed(phase: .loaded, messages: initialPage.messages)
        let convMs = Self.elapsedMs {
            for i in 51...150 {
                conv.receive(makeMessage(messageJSON(id: "m-\(i)", seq: Int64(i), channelId: "c-1")))
            }
            var tail = conv.messages.last!
            for chunk in 1...100 {
                tail.content += " word\(chunk)"
                conv.applyUpdate(tail)
            }
        }
        #expect(conv.messages.count == 150)

        // 9. MessageMarkup.runs + plain on 100 long markdown messages (uncached)
        MessageMarkup.clearCache()
        let longMarkdown = (0..<100).map { i in
            (0..<15).map { j in "Paragraph \(i)-\(j) with **bold \(j)** and `code_\(j)` and [link](https://example.com/\(j)) and @alice" }.joined(separator: "\n")
        }
        var plainChars = 0
        let markupMs = Self.elapsedMs {
            for text in longMarkdown {
                _ = MessageMarkup.runs(text)
                plainChars += MessageMarkup.plain(text).count
            }
        }
        #expect(plainChars > 0)

        // 10. RaftFormat.spoken + AgentFormat.relative (200 calls each)
        let now = Date()
        let past = now.addingTimeInterval(-3600)
        var fmtChars = 0
        let fmtMs = Self.elapsedMs {
            for _ in 0..<200 {
                fmtChars += RaftFormat.spoken(past, now: now).count
                fmtChars += AgentFormat.relative(past, now: now).count
            }
        }
        #expect(fmtChars > 0)

        print(String(format: """
        PERF_BENCHMARK_SUMMARY:
          1_decode_1000_msgs_ms:     %.2f
          2_socket_200_frames_ms:    %.2f
          3_date_parse_5000_ms:      %.2f
          4_artifact_regex_1000_ms:  %.2f
          5_litext_hash_500_ms:      %.2f
          6_home_sections_100x_ms:   %.2f
          7_tasks_groups_30x_ms:     %.2f
          8_conv_live_stream_ms:     %.2f
          9_markup_long_100_ms:      %.2f
          10_formatters_400_ms:      %.2f
          TOTAL_MS:                  %.2f
        """, decodeMs, socketMs, dateMs, artifactRegexMs, litextMs, homeMs, taskMs, convMs, markupMs, fmtMs,
             decodeMs + socketMs + dateMs + artifactRegexMs + litextMs + homeMs + taskMs + convMs + markupMs + fmtMs))
    }
}
