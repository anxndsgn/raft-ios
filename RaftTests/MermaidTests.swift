import CoreGraphics
import Foundation
import Testing
@testable import Raft

// Mermaid diagrams in messages (§21): detection, cache keys, layout math.
struct MermaidDetectionTests {
    @Test func closedBacktickFenceIsADiagram() {
        let blocks = MessageBlocks.parse("Here it is.\n```mermaid\nflowchart TD\nA-->B\n```\nDone.")
        #expect(blocks == [.text("Here it is."), .diagram("flowchart TD\nA-->B"), .text("Done.")])
    }

    @Test func tildeFenceAndAnyCaseCount() {
        #expect(MessageBlocks.parse("~~~mermaid\npie\n~~~") == [.diagram("pie")])
        #expect(MessageBlocks.parse("```Mermaid\npie\n```") == [.diagram("pie")])
        #expect(MessageBlocks.parse("```MERMAID title=\"x\"\npie\n```") == [.diagram("pie")])
    }

    @Test func unclosedFenceStaysCodeWhileStreaming() {
        let blocks = MessageBlocks.parse("Drawing:\n```mermaid\nflowchart TD\nA-->")
        #expect(blocks == [.text("Drawing:"), .code("flowchart TD\nA-->", info: "mermaid")])
    }

    @Test func otherLanguagesAndIndentedCodeAreUnchanged() {
        #expect(MessageBlocks.parse("```swift\nlet a = 1\n```") == [.code("let a = 1", info: "swift")])
        #expect(MessageBlocks.parse("```mermaidx\npie\n```") == [.code("pie", info: "mermaidx")])
        #expect(MessageBlocks.parse("text\n\n    flowchart TD") == [.text("text"), .code("flowchart TD", info: "")])
    }

    @Test func severalDiagramsInOneMessage() {
        let blocks = MessageBlocks.parse("```mermaid\npie\n```\nand\n```mermaid\ngantt\n```")
        #expect(blocks == [.diagram("pie"), .text("and"), .diagram("gantt")])
    }

    @Test func diagramIsABlock() {
        #expect(MessageBlock.diagram("pie").isCode)
    }

    @Test func listPreviewShowsTheTypeNameWithoutBrackets() {
        let preview = PlainText.preview("Flow:\n```mermaid\nflowchart TD\nA-->B\n```")
        #expect(preview == "Flow: " + MermaidKind.flowchart.title)
        #expect(!preview.contains("["))
    }

    @Test func copyTextKeepsTheSource() {
        #expect(PlainText.from("```mermaid\npie\n```") == "pie")
    }

    @Test func kindFromFirstKeyword() {
        #expect(MermaidKind.detect("flowchart LR\nA-->B") == .flowchart)
        #expect(MermaidKind.detect("graph TD") == .flowchart)
        #expect(MermaidKind.detect("sequenceDiagram\nA->>B: hi") == .sequence)
        #expect(MermaidKind.detect("classDiagram") == .classDiagram)
        #expect(MermaidKind.detect("stateDiagram-v2") == .state)
        #expect(MermaidKind.detect("erDiagram") == .er)
        #expect(MermaidKind.detect("gitGraph") == .gitGraph)
        #expect(MermaidKind.detect("zenuml") == .other)
    }

    @Test func kindSkipsFrontmatterCommentsAndDirectives() {
        let source = "---\ntitle: Crash triage\n---\n%% a comment\n%%{init: {\"theme\": \"base\"}}%%\n\nsequenceDiagram\nA->>B: hi"
        #expect(MermaidKind.detect(source) == .sequence)
    }

    @Test func failureFromPeleCodes() {
        #expect(MermaidFailure(code: "syntax", line: 3) == .syntax(line: 3))
        #expect(MermaidFailure(code: "semantic", line: 0) == .syntax(line: nil))
        #expect(MermaidFailure(code: "unsupported-diagram", line: 0) == .unsupported)
        #expect(MermaidFailure(code: "limit", line: 0) == .tooLarge)
    }
}

struct MermaidCacheKeyTests {
    @Test func sameInputsSameKeys() {
        let a = MermaidKey(source: "pie", fontSize: 14, maxWidth: 301)
        let b = MermaidKey(source: "pie", fontSize: 14, maxWidth: 301)
        #expect(a == b)
        #expect(a.sizeKey == b.sizeKey)
    }

    @Test func sizeKeyIsSha256PlusFontAndWidth() {
        let key = MermaidKey(source: "abc", fontSize: 14, maxWidth: 301)
        #expect(key.sourceHash == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(key.sizeKey == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad-f14-w301")
    }

    @Test func sizeKeyChangesWithSourceFontAndWidthButNotTheme() {
        let base = MermaidKey(source: "pie", fontSize: 14, maxWidth: 301)
        #expect(base.sizeKey != MermaidKey(source: "pie ", fontSize: 14, maxWidth: 301).sizeKey)
        #expect(base.sizeKey != MermaidKey(source: "pie", fontSize: 15, maxWidth: 301).sizeKey)
        #expect(base.sizeKey != MermaidKey(source: "pie", fontSize: 14, maxWidth: 341).sizeKey)
        // The theme is only in the image key.
        #expect(base.imageKey(.light, clipHeight: 200) != base.imageKey(.dark, clipHeight: 200))
        #expect(base.imageKey(.light, clipHeight: 200).hasPrefix(base.sizeKey))
    }

    @Test func fractionalInputsAreNormalised() {
        #expect(MermaidKey(source: "pie", fontSize: 14.01, maxWidth: 301.4).sizeKey == MermaidKey(source: "pie", fontSize: 14, maxWidth: 301).sizeKey)
        #expect(MermaidKey(source: "pie", fontSize: 16.5, maxWidth: 301).sizeKey.hasSuffix("-f16.5-w301"))
    }
}

struct MermaidFitTests {
    @Test func narrowDiagramKeepsItsSize() {
        let fit = MermaidFit.fit(size: CGSize(width: 194, height: 300), innerWidth: 301, maxHeight: 437)
        #expect(fit.scale == 1)
        #expect(fit.displaySize == CGSize(width: 194, height: 300))
        #expect(!fit.isCapped)
    }

    @Test func slightlyWideDiagramScalesToTheWidth() {
        // Spec 100: three branches lay out 348 wide in 301.
        let fit = MermaidFit.fit(size: CGSize(width: 348, height: 365), innerWidth: 301, maxHeight: 437)
        #expect(abs(fit.scale - 301.0 / 348.0) < 0.0001)
        #expect(abs(fit.displaySize.width - 301) < 0.001)
        #expect(!fit.clipsRight)
    }

    @Test func scaleStopsAtThreeQuartersAndClipsRight() {
        let fit = MermaidFit.fit(size: CGSize(width: 872, height: 101), innerWidth: 301, maxHeight: 437)
        #expect(fit.scale == 0.75)
        #expect(fit.clipsRight)
        #expect(fit.displaySize.width == 301)
        #expect(abs(fit.displaySize.height - 75.75) < 0.001)
        #expect(fit.isCapped)
    }

    @Test func tallDiagramIsCapped() {
        let fit = MermaidFit.fit(size: CGSize(width: 194, height: 712), innerWidth: 301, maxHeight: 437)
        #expect(fit.clipsBottom)
        #expect(fit.displaySize.height == 437)
    }

    @Test func capHeightClamp() {
        #expect(MermaidFit.maxHeight(windowHeight: 874) == 437)
        #expect(MermaidFit.maxHeight(windowHeight: 568) == 320)
        #expect(MermaidFit.maxHeight(windowHeight: 1366) == 480)
    }

    @Test func labelSizeFollowsBodyAndCapsAt22() {
        #expect(MermaidFit.fontSize(bodySize: 15, dynamicTypeScale: 1) == 14)
        #expect(MermaidFit.fontSize(bodySize: 17, dynamicTypeScale: 1) == 16)
        #expect(MermaidFit.fontSize(bodySize: 17, dynamicTypeScale: 2) == 22)
    }

    @Test func estimatedHeightCountsArrowLines() {
        #expect(MermaidFit.estimatedHeight(source: "flowchart TD\nA-->B\nB-->C", maxHeight: 437) == 172)
        #expect(MermaidFit.estimatedHeight(source: String(repeating: "A-->B\n", count: 20), maxHeight: 437) == 437)
    }

    @Test func exportScaleKeepsLongSideUnder4096() {
        #expect(MermaidFit.exportScale(size: CGSize(width: 300, height: 400)) == 3)
        let scale = MermaidFit.exportScale(size: CGSize(width: 300, height: 2000))
        #expect((2000 + 48) * scale <= 4096.001)
    }

    @Test func cardHeightAndMetricsCacheAreSafeOffMainThread() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mermaid-cache-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = MermaidMetricsCache(directory: dir)
        let source = "flowchart TD\nA-->B\nB-->C"
        let fontSize: CGFloat = 14
        let width: CGFloat = 325
        let maxHeight: CGFloat = 437
        let key = MermaidKey(source: source, fontSize: fontSize, maxWidth: width - 24)

        // Cache miss on a background thread falls back to estimated height without touching @MainActor.
        let estimated = await Task.detached(priority: .userInitiated) {
            MermaidBlockView.cardHeight(source: source, fontSize: fontSize, width: width, maxHeight: maxHeight, cache: cache)
        }.value
        #expect(estimated == 30 + 2 + MermaidFit.estimatedHeight(source: source, maxHeight: maxHeight) + 12)

        // Persist metrics and verify a fresh cache loads from disk off the main thread.
        let stored = MermaidMetrics(width: 194, height: 280, type: "flowchart", count: 3, accTitle: nil, accDescr: nil)
        cache.store(stored, for: key, persist: true)
        let coldCache = MermaidMetricsCache(directory: dir)
        let layout = MermaidCardHeightLayout(height: { w in
            MermaidBlockView.cardHeight(source: source, fontSize: fontSize, width: w, maxHeight: maxHeight, cache: coldCache)
        })
        let fitted = await Task.detached(priority: .userInitiated) {
            layout.height(width)
        }.value
        let expectedFitted: CGFloat = 30 + 2 + 280 + 12
        #expect(fitted == expectedFitted)

        // Wide diagram that clips horizontally adds the 44pt wide band instead of 12pt.
        let wideKey = MermaidKey(source: source + "\nC-->D", fontSize: fontSize, maxWidth: width - 24)
        let wideMetrics = MermaidMetrics(width: 872, height: 100, type: "flowchart", count: 4, accTitle: nil, accDescr: nil)
        coldCache.store(wideMetrics, for: wideKey, persist: false)
        let wideHeight = await Task.detached(priority: .userInitiated) {
            MermaidBlockView.cardHeight(source: source + "\nC-->D", fontSize: fontSize, width: width, maxHeight: maxHeight, cache: coldCache)
        }.value
        #expect(abs(wideHeight - (30 + 2 + 75 + 44)) < 0.001)
    }
}
