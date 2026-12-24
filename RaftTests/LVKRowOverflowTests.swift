import CoreText
import Litext
import SwiftUI
import Testing
import UIKit
@testable import Raft

/// LVK spike: what a one-line message row draws past its box (the ✅ and the #all chip below the
/// Litext label's last line, the presence light below the row) is not cut, and the row keeps the
/// SwiftUI list's height.
@MainActor
@Suite struct LVKRowOverflowTests {
    static let text = "收到 ✅ iOS 端的消息正常到达 #all。"

    /// The top and bottom of `view`'s drawing (`draw(_:)`) with any ink, in points from the
    /// view's top, drawn with `margin` around it (what the view's bounds would cut); nil when blank.
    func inkExtent(_ view: UIView, size: CGSize, margin: CGFloat = 20) -> (top: CGFloat, bottom: CGFloat)? {
        let scale: CGFloat = 3
        let width = Int(size.width * scale), height = Int((size.height + 2 * margin) * scale)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let rows: (Int, Int)? = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: scale, y: -scale)
            context.translateBy(x: 0, y: margin)
            UIGraphicsPushContext(context)
            view.draw(CGRect(x: 0, y: -margin, width: size.width, height: size.height + 2 * margin))
            UIGraphicsPopContext()
            let bytes = buffer.bindMemory(to: UInt8.self)
            func inked(_ y: Int) -> Bool { (0..<width).contains { bytes[(y * width + $0) * 4 + 3] > 8 } }
            guard let top = (0..<height).first(where: inked), let bottom = (0..<height).reversed().first(where: inked) else { return nil }
            return (top, bottom)
        }
        return rows.map { (CGFloat($0.0) / scale - margin, CGFloat($0.1 + 1) / scale - margin) }
    }

    /// The emoji and the chip reach past the lines Litext measures (above the first, below the
    /// last); the label drawn with the overflow at both ends (`LitextBodyView`) holds their ink.
    @Test func litextInkFitsInTheOverflow() {
        let size: CGFloat = 17
        let overflow = LitextBodyLabel.overflow(size: size)
        let label = LitextBodyView()
        label.topOverflow = overflow.top
        label.lineRenderer = ChipLineRenderer.shared
        label.attributedText = LitextMarkup.attributed(Self.text, mentions: [], currentUserId: nil, channelNames: ["all"], taskRefs: nil, size: size, leading: 5, dark: false)
        let measured = label.sizeThatFits(CGSize(width: 380, height: 0)).height
        label.frame = CGRect(x: 0, y: 0, width: 380, height: measured + overflow.top + overflow.bottom)
        label.layoutIfNeeded()
        // The text starts `overflow.top` below the view's top: its bounds start above it.
        #expect(label.bounds.minY == -overflow.top)
        let ink = inkExtent(label, size: CGSize(width: 380, height: measured))
        print("LVKRowOverflow label measured=\(measured) ink=\(String(describing: ink)) overflow=\(overflow) shown=\(label.bounds.minY)...\(label.bounds.maxY)")
        #expect(ink != nil)
        if let ink {
            #expect(ink.top >= label.bounds.minY)
            #expect(ink.bottom <= label.bounds.maxY)
        }
    }

    /// Whatever the column's width, a chip at a line's end is drawn inside it (12-24: the
    /// Artifact chip's right edge was cut).
    @Test func chipsEndInsideTheColumn() {
        let url = "https://app.raft.build/artifacts/pt_abc"
        let chips: ArtifactLinkChips = [url: ArtifactLinkChip(fullTitle: "bookmark.gallery 数据日报 2026-12-24", kind: .html)]
        let texts = ["今天的数据日报：\(url)\n\n最值得看的 3 点：", "今天的数据日报：<\(url)>\n\n最值得看的 3 点：", "今天的数据日报：<\(url)>", "去 #all 看看，还有 #all\n和 `let value = 1`"]
        // Core Text breaks and spaces a line by its language: the overrun only shows in Chinese.
        for language in ["en", "zh-Hans"] { for size in [CGFloat(14), 15, 16, 17, 19] { for text in texts {
            let markup = LitextMarkup.attributed(text, mentions: [], currentUserId: nil, channelNames: ["all"], taskRefs: nil, artifactChips: chips, size: size, leading: 5, dark: false)
            let string = NSMutableAttributedString(attributedString: markup)
            string.addAttribute(.init(kCTLanguageAttributeName as String), value: language, range: NSRange(location: 0, length: string.length))
            for width in stride(from: CGFloat(255), through: 400, by: 1.0 / 3) {
                let label = LitextBodyView()
                label.lineRenderer = ChipLineRenderer.shared
                label.attributedText = string
                let height = label.sizeThatFits(CGSize(width: width, height: 0)).height
                label.frame = CGRect(x: 0, y: 0, width: width, height: height)
                label.layoutIfNeeded()
                #expect(label.layoutLines.contains { chipEnd($0.line) != nil })
                for line in label.layoutLines {
                    let end = chipEnd(line.line).map { line.baselineOrigin.x + $0 } ?? 0
                    #expect(end <= width + 0.01, "\(text) at \(width), \(size)pt, \(language): a chip ends at \(end)")
                }
            }
        } } }
    }

    /// Where the line's last chip box ends (as `ChipLineRenderer` fills it), from its start.
    func chipEnd(_ line: CTLine) -> CGFloat? {
        (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).filter { (CTRunGetAttributes($0) as NSDictionary)[NSAttributedString.Key.raftChip] != nil }.map { run in
            var position = CGPoint.zero
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &position)
            return position.x + CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil))
        }.max()
    }

    @Test func hostRowDoesNotClip() {
        #expect(LVKHostRow(frame: .zero).clipsToBounds == false)
    }

    /// The row's height with the Litext body against the SwiftUI body, and the presence light's
    /// bottom against it (it sits 4pt below the avatar).
    @Test func oneLineRowHeightsMatchTheSwiftUIRow() {
        let directory = DirectoryStore(api: nil, serverId: "lvk-overflow")
        let attachments = AttachmentStore(api: nil)
        let row = MessageRowModel(
            id: "lvk-overflow",
            persona: .agent(id: "luke", name: "Luke", presence: .online, runtime: "Built-in Pi"),
            isMine: false,
            date: Date(timeIntervalSince1970: 1_790_000_000),
            text: Self.text,
            mentions: []
        )
        func height(litext: Bool) -> CGFloat {
            let view = MessageRowView(
                row: row,
                context: ChatContext(currentUserId: "me", channelNames: ["all"], directory: directory, attachments: attachments),
                showsAddReaction: false,
                interactive: false
            )
            .environment(\.litextMessageBody, litext)
            let host = UIHostingController(rootView: view)
            host.sizingOptions = []
            return host.sizeThatFits(in: CGSize(width: 440, height: CGFloat.greatestFiniteMagnitude)).height
        }
        let swiftUI = height(litext: false)
        let lvk = height(litext: true)
        let badgeBottom = 2 + AvatarSize.md.scaledSide(1) + 4
        print("LVKRowOverflow row swiftUI=\(swiftUI) litext=\(lvk) presenceBottom=\(badgeBottom)")
        #expect(abs(lvk - swiftUI) <= 2)
    }
    /// The rows of the user's reports drawn by the SwiftUI list's view and by the LVK row
    /// (`LVKHostRow`, the Litext body), at 3× and with 3× crops of the emoji, the chip and the
    /// presence light: printed as a PNG in base64 (`LVKPNG` lines) for the evidence folder.
    @Test func clipComparisonSnapshot() async throws {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let directory = DirectoryStore(api: nil, serverId: "lvk-overflow")
        let attachments = AttachmentStore(api: nil)
        let context = ChatContext(currentUserId: "me", channelNames: ["all"], directory: directory, attachments: attachments)
        let luke = Persona.agent(id: "luke", name: "Luke", presence: .online, runtime: "Built-in Pi")
        let date = Calendar.current.date(bySettingHour: 15, minute: 11, second: 0, of: .now)
        let rows = [
            MessageRowModel(id: "a", persona: luke, isMine: false, date: date, text: Self.text, mentions: []),
            MessageRowModel(id: "b", persona: luke, isMine: false, date: date, text: "lvk test 1 收到 ✅", mentions: []),
        ]
        func rowView(_ row: MessageRowModel, litext: Bool) -> AnyView {
            AnyView(
                MessageRowView(row: row, context: context, showsAddReaction: false, interactive: false)
                    .padding(.top, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.litextMessageBody, litext)
                    .background(Color.white)
            )
        }
        let width: CGFloat = 440
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 700)
        window.backgroundColor = .white
        window.overrideUserInterfaceStyle = .light
        let root = UIViewController()
        root.view.backgroundColor = .white
        window.rootViewController = root
        // The SwiftUI list's rows: one stack, nothing clipped.
        let old = UIHostingController(rootView: AnyView(VStack(spacing: 0) { ForEach(rows, id: \.id) { rowView($0, litext: false) } }.padding(.bottom, 12).background(Color.white)))
        old.sizingOptions = []
        let oldHeight = ceil(old.sizeThatFits(in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)).height)
        old.view.frame = CGRect(x: 0, y: 0, width: width, height: oldHeight)
        root.view.addSubview(old.view)
        // The LVK rows: one `LVKHostRow` each, at the height the list measures; first as before
        // the fix (the label its text's height, the row clipping), then as now.
        LitextBodyLabel.drawsOverflow = false
        defer { LitextBodyLabel.drawsOverflow = true }
        let beforeTop: CGFloat = 230
        var y = beforeTop
        var beforeRowTops: [CGFloat] = []
        for row in rows {
            let sizer = UIHostingController(rootView: rowView(row, litext: true))
            sizer.sizingOptions = []
            let height = max(1, ceil(sizer.sizeThatFits(in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)).height))
            let cell = LVKHostRow(frame: CGRect(x: 0, y: y, width: width, height: height))
            cell.clipsToBounds = true
            cell.show(rowView(row, litext: true))
            root.view.addSubview(cell)
            cell.layoutIfNeeded()
            beforeRowTops.append(y)
            y += height
        }
        let beforeEnd = y
        do {
            window.isHidden = false
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(400))
            window.layoutIfNeeded()
        }
        LitextBodyLabel.drawsOverflow = true
        let lvkTop: CGFloat = 460
        y = lvkTop
        var lvkRowTops: [CGFloat] = []
        for row in rows {
            let sizer = UIHostingController(rootView: rowView(row, litext: true))
            sizer.sizingOptions = []
            let height = max(1, ceil(sizer.sizeThatFits(in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)).height))
            let cell = LVKHostRow(frame: CGRect(x: 0, y: y, width: width, height: height))
            cell.show(rowView(row, litext: true))
            root.view.addSubview(cell)
            lvkRowTops.append(y)
            y += height
        }
        window.isHidden = false
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(600))
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let shot = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        window.isHidden = true
        guard let cg = shot.cgImage else { Issue.record("no image"); return }
        func crop(_ rect: CGRect) -> CGImage? { cg.cropping(to: CGRect(x: rect.minX * 3, y: rect.minY * 3, width: rect.width * 3, height: rect.height * 3)) }
        let oldFirstTop: CGFloat = 0
        // Around the presence light, the emoji and the chip of the first row (its header too).
        let zoomRect = { (top: CGFloat) in CGRect(x: 10, y: top + 14, width: 200, height: 54) }
        let chipRect = { (top: CGFloat) in CGRect(x: 240, y: top + 34, width: 110, height: 32) }
        let panels: [(String, CGImage?, CGFloat)] = [
            ("old list (SwiftUI Text), 3x render", crop(CGRect(x: 0, y: 0, width: width, height: oldHeight)), 1),
            ("LVK before (sim-lvk / 54718b3: row clips, label = text height), 3x render", crop(CGRect(x: 0, y: beforeTop, width: width, height: beforeEnd - beforeTop + 12)), 1),
            ("LVK now (row unclipped, label overflow top+bottom), 3x render", crop(CGRect(x: 0, y: lvkTop, width: width, height: y - lvkTop + 12)), 1),
            ("old: 3x zoom (light, header, emoji)", crop(zoomRect(oldFirstTop)), 3),
            ("LVK before: 3x zoom", crop(zoomRect(beforeRowTops[0])), 3),
            ("LVK now: 3x zoom", crop(zoomRect(lvkRowTops[0])), 3),
            ("old: 3x zoom (#all chip)", crop(chipRect(oldFirstTop)), 3),
            ("LVK before: 3x zoom (#all chip)", crop(chipRect(beforeRowTops[0])), 3),
            ("LVK now: 3x zoom (#all chip)", crop(chipRect(lvkRowTops[0])), 3),
        ]
        let labelHeight: CGFloat = 40
        let outWidth = panels.map { CGFloat($0.1?.width ?? 0) * $0.2 }.max() ?? 0
        let outHeight = panels.reduce(CGFloat(0)) { $0 + labelHeight + CGFloat($1.1?.height ?? 0) * $1.2 + 12 }
        let plain = UIGraphicsImageRendererFormat()
        plain.scale = 1
        let out = UIGraphicsImageRenderer(size: CGSize(width: outWidth, height: outHeight), format: plain).image { context in
            UIColor(white: 0.85, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: outWidth, height: outHeight))
            var top: CGFloat = 0
            for (title, image, zoom) in panels {
                (title as NSString).draw(at: CGPoint(x: 8, y: top + 8), withAttributes: [.font: UIFont.systemFont(ofSize: 24, weight: .semibold), .foregroundColor: UIColor.black])
                top += labelHeight
                if let image {
                    let rect = CGRect(x: 0, y: top, width: CGFloat(image.width) * zoom, height: CGFloat(image.height) * zoom)
                    context.cgContext.interpolationQuality = .none
                    UIImage(cgImage: image).draw(in: rect)
                    top += rect.height
                }
                top += 12
            }
        }
        guard let png = out.pngData() else { Issue.record("no png"); return }
        let base64 = png.base64EncodedString()
        print("LVKPNG begin \(base64.count) old=\(oldHeight) lvkRows=\(lvkRowTops) end=\(y)")
        var index = 0
        var start = base64.startIndex
        while start < base64.endIndex {
            let end = base64.index(start, offsetBy: 4000, limitedBy: base64.endIndex) ?? base64.endIndex
            print("LVKPNG \(index) \(base64[start..<end])")
            index += 1
            start = end
        }
        print("LVKPNG end")
    }
}
