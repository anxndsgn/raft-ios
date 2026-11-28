import Foundation
import Testing
import SwiftUI
import UIKit
@testable import Raft

struct ArtifactLinkChipTests {
    private let hosts: Set<String> = ["app.raft.build"]
    private let url = "https://app.raft.build/artifacts/pt_abc"

    private func card(_ title: String, kind: ArtifactKind = .html) -> ArtifactCard {
        let actor = ArtifactActor(type: "user", id: "u_1", name: "remy", displayName: "Remy")
        return ArtifactCard(
            id: "pt_abc", url: url, title: title, kind: kind, version: 1, author: actor,
            createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z",
            home: ArtifactHome(kind: .server), settledKeyPresent: true
        )
    }

    @Test func titlesCutAt28WithCJKCountingTwo() {
        #expect(ArtifactLinkChip.truncated("Pricing draft") == "Pricing draft")
        let long = String(repeating: "a", count: 30)
        #expect(ArtifactLinkChip.truncated(long) == String(repeating: "a", count: 27) + "…")
        #expect(ArtifactLinkChip.truncated(String(repeating: "a", count: 28)).count == 28)
        let cjk = String(repeating: "定", count: 15)
        #expect(ArtifactLinkChip.truncated(cjk) == String(repeating: "定", count: 13) + "…")
        #expect(ArtifactLinkChip.truncated(String(repeating: "定", count: 14)) == String(repeating: "定", count: 14))
    }

    @Test func titleNeverBreaksInside() {
        let text = ArtifactLinkChip.unbreakable("Q3 plan")
        #expect(!text.contains(" "))
        #expect(text == "Q\u{2060}3\u{2060}\u{00A0}\u{2060}p\u{2060}l\u{2060}a\u{2060}n")
    }

    @Test func iconsFollowKind() {
        #expect(ArtifactLinkChip.symbol(for: .html) == "doc.richtext")
        #expect(ArtifactLinkChip.symbol(for: .pdf) == "doc.text")
        #expect(ArtifactLinkChip.symbol(for: .image) == "photo")
        #expect(ArtifactLinkChip.symbol(for: .video) == "video")
        #expect(ArtifactLinkChip.symbol(for: .csv) == "tablecells")
        #expect(ArtifactLinkChip.symbol(for: .other) == "doc")
    }

    @Test func onlyFetchedSummariesBecomeChips() {
        let text = "see \(url)."
        let none = ArtifactLinkChipResolver.chips(for: text, appHosts: hosts) { _ in nil }
        #expect(none.isEmpty)
        let missing = ArtifactLinkChipResolver.chips(for: text, appHosts: hosts) { _ in .unavailable }
        #expect(missing.isEmpty)
        let ok = ArtifactLinkChipResolver.chips(for: text, appHosts: hosts) { _ in .ok(card("Pricing")) }
        #expect(ok[url]?.fullTitle == "Pricing")
        let empty = ArtifactLinkChipResolver.chips(for: text, appHosts: hosts) { _ in .ok(card("  ")) }
        #expect(empty[url]?.fullTitle == "pt_abc")
        let other = ArtifactLinkChipResolver.chips(for: "https://example.com/artifacts/pt_abc", appHosts: hosts) { _ in .ok(card("x")) }
        #expect(other.isEmpty)
    }

    @Test func onlyBareLinksAreChips() throws {
        let chips: ArtifactLinkChips = [url: ArtifactLinkChip(fullTitle: "Pricing", kind: .html)]
        let link = try #require(URL(string: url))
        #expect(ArtifactLinkChipResolver.chip(text: url, link: link, in: chips) != nil)
        #expect(ArtifactLinkChipResolver.chip(text: "the pricing draft", link: link, in: chips) == nil)
    }

    @Test @MainActor func litextDrawsTheChipForABareLinkOnly() {
        let chips: ArtifactLinkChips = [url: ArtifactLinkChip(fullTitle: "Pricing", kind: .html)]
        func text(_ content: String) -> String {
            LitextMarkup.attributed(content, mentions: [], currentUserId: nil, channelNames: [], taskRefs: nil, artifactChips: chips, size: 17, leading: 5, dark: false).string
                .replacingOccurrences(of: "\u{2060}", with: "")
        }
        let bare = text("see <\(url)>")
        #expect(bare.contains("Pricing"))
        #expect(!bare.contains("https://"))
        let named = text("see [the draft](\(url))")
        #expect(named.contains("the draft"))
        #expect(!named.contains("Pricing"))
    }

    @Test @MainActor func artifactChipFillsWithThePressedColourWhilePressed() throws {
        let chips: ArtifactLinkChips = [url: ArtifactLinkChip(fullTitle: "Pricing", kind: .html)]
        let text = LitextMarkup.attributed("see <\(url)>", mentions: [], currentUserId: nil, channelNames: [], taskRefs: nil, artifactChips: chips, size: 17, leading: 5, dark: false)
        var found: LitextChip?
        text.enumerateAttribute(.raftChip, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if let value = value as? LitextChip { found = value; stop.pointee = true }
        }
        let chip = try #require(found)
        let pressed = UIColor(Color.raftArtifactChipPressed)
        #expect(chip.currentFill == chip.fill)
        chip.isPressed = true
        #expect(chip.currentFill.cgColor.components == pressed.cgColor.components)
    }

    @Test @MainActor func onlyWebLinksGetTheLinkMenu() {
        let label = LitextBodyView()
        label.attributedText = NSAttributedString(string: "x")
        #expect(LitextLinkMenu.webLink(in: label, at: .zero) == nil)
    }

    @Test func spokenLabelReadsTheFullTitle() {
        let title = String(repeating: "Long title ", count: 5)
        let chip = ArtifactLinkChip(fullTitle: title, kind: .html)
        let spoken = ArtifactLinkChipResolver.spoken("see \(url)", chips: [url: chip])
        #expect(spoken.contains(title))
        #expect(spoken.hasPrefix("see Artifact"))
    }
}

struct ArtifactViewerPageLookTests {
    private func rgb(_ color: UIColor?) -> [Int]? {
        guard let color else { return nil }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return [r, g, b, a].map { Int(($0 * 255).rounded()) }
    }

    @Test func cssColorsParse() {
        #expect(rgb(ArtifactViewerScripts.cssColor("#0F1A2B")) == [15, 26, 43, 255])
        #expect(rgb(ArtifactViewerScripts.cssColor("#fff")) == [255, 255, 255, 255])
        #expect(rgb(ArtifactViewerScripts.cssColor("rgb(16, 24, 40)")) == [16, 24, 40, 255])
        #expect(rgb(ArtifactViewerScripts.cssColor("rgba(16, 24, 40, 0.5)")) == [16, 24, 40, 128])
        #expect(ArtifactViewerScripts.cssColor("rgba(0, 0, 0, 0)") == nil)
        #expect(ArtifactViewerScripts.cssColor("transparent") == nil)
        #expect(ArtifactViewerScripts.cssColor(nil) == nil)
    }

    @Test func pageLookPrefersTopBarThenThemeColor() {
        let json = ##"{"splash":true,"ready":false,"bodyTop":52,"width":390,"theme":"#101828","bar":"rgb(1, 2, 3)","canvas":"rgb(255, 255, 255)"}"##
        let look = ArtifactViewerScripts.PageLook.parse(json)
        #expect(look?.splash == true)
        #expect(look?.bodyTop == 52)
        #expect(rgb(look?.chromeColor) == [1, 2, 3, 255])
        var noBar = look
        noBar?.bar = nil
        #expect(rgb(noBar?.chromeColor) == [16, 24, 40, 255])
        #expect(ArtifactViewerScripts.PageLook.parse("nope") == nil)
    }
}
