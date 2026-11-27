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

    /// The lowest row of `view`'s drawing (`draw(_:)`) with any ink, in points; nil when blank.
    func lowestInk(_ view: UIView, size: CGSize) -> CGFloat? {
        let scale: CGFloat = 3
        let width = Int(size.width * scale), height = Int(size.height * scale)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let found: Int? = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: scale, y: -scale)
            UIGraphicsPushContext(context)
            view.draw(CGRect(origin: .zero, size: size))
            UIGraphicsPopContext()
            let bytes = buffer.bindMemory(to: UInt8.self)
            for y in stride(from: height - 1, through: 0, by: -1) {
                for x in 0..<width where bytes[(y * width + x) * 4 + 3] > 8 {
                    return y
                }
            }
            return nil
        }
        return found.map { CGFloat($0 + 1) / scale }
    }

    @Test func litextLastLineInkFitsInTheOverflow() {
        let size: CGFloat = 17
        let label = TextLabelView()
        label.lineRenderer = ChipLineRenderer.shared
        label.attributedText = LitextMarkup.attributed(Self.text, mentions: [], currentUserId: nil, channelNames: ["all"], taskRefs: nil, size: size, leading: 5, dark: false)
        let measured = label.sizeThatFits(CGSize(width: 380, height: 0)).height
        let canvas = CGSize(width: 380, height: measured + 40)
        label.frame = CGRect(origin: .zero, size: canvas)
        label.layoutIfNeeded()
        let ink = lowestInk(label, size: canvas)
        let overflow = LitextBodyLabel.overflow(size: size)
        print("LVKRowOverflow label measured=\(measured) lowestInk=\(ink ?? -1) overflow=\(overflow) drawnHeight=\(measured + overflow)")
        #expect(ink != nil)
        if let ink { #expect(ink <= measured + overflow) }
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
}
