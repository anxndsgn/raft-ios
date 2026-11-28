import SwiftUI
import UIKit

/// The status square (§15.1): the one status visual of every task UI. 14 in rows, menus and
/// history; 10 in chips and ref chips. Radius size × 0.2, 1.5 ink edge (plus the 1pt die-cut ring
/// in dark), an inner symbol per status. Backlog and Unknown are hollow with a dashed tertiary
/// edge. Hidden from VoiceOver: the status name belongs to the element's label.
struct TaskStatusSquare: View {
    let status: TaskStatus
    var size: CGFloat = 14

    var body: some View {
        let radius = size * 0.2
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            if let fill = status.squareFill {
                shape.fill(fill)
                shape.strokeBorder(Color.raftInk, lineWidth: RaftLine.ink)
            } else {
                shape.strokeBorder(Color.raftTextTertiary, style: StrokeStyle(lineWidth: RaftLine.ink, dash: [2, 1.5]))
            }
            if let symbol = status.squareSymbol {
                Image(systemName: symbol)
                    .font(.system(size: Self.symbolSize(for: size), weight: .heavy))
                    .foregroundStyle(status == .unknown ? Color.raftTextTertiary : Color.raftInk)
            }
        }
        .frame(width: size, height: size)
        .background {
            if !status.isHollow {
                shape.fill(Color.raftDieCut).padding(-1)
            }
        }
        .accessibilityHidden(true)
    }

    /// 8pt in the 14 square, 6pt in the 10 square.
    static func symbolSize(for size: CGFloat) -> CGFloat {
        size >= 14 ? 8 : 6
    }

    // MARK: Bitmap

    @MainActor private static var cache: [String: UIImage] = [:]

    /// The square as an `.alwaysOriginal` bitmap, for `Menu` / `Picker` labels (which drop
    /// SwiftUI views) and inline `Text(Image(uiImage:))` in ref chips. The canvas has a 1pt margin
    /// for the dark die-cut ring, so the image is `size + 2` points.
    @MainActor static func image(status: TaskStatus, size: CGFloat = 14, dark: Bool, scale: CGFloat) -> UIImage {
        let key = "\(status.rawValue)|\(size)|\(dark)|\(scale)"
        if let hit = cache[key] { return hit }
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        func ui(_ color: Color) -> UIColor { UIColor(color).resolvedColor(with: traits) }
        let margin: CGFloat = 1
        let canvas = CGSize(width: size + margin * 2, height: size + margin * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(scale, 1)
        let image = UIGraphicsImageRenderer(size: canvas, format: format).image { _ in
            let rect = CGRect(x: margin, y: margin, width: size, height: size)
            let radius = size * 0.2
            if let fill = status.squareFill {
                if dark {
                    ui(.raftDieCut).setFill()
                    UIBezierPath(roundedRect: rect.insetBy(dx: -margin, dy: -margin), cornerRadius: radius + margin).fill()
                }
                let body = UIBezierPath(roundedRect: rect, cornerRadius: radius)
                ui(fill).setFill()
                body.fill()
                let edge = UIBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), cornerRadius: max(0, radius - 0.75))
                edge.lineWidth = 1.5
                ui(.raftInk).setStroke()
                edge.stroke()
            } else {
                let edge = UIBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), cornerRadius: max(0, radius - 0.75))
                edge.lineWidth = 1.5
                edge.setLineDash([2, 1.5], count: 2, phase: 0)
                ui(.raftTextTertiary).setStroke()
                edge.stroke()
            }
            if let name = status.squareSymbol {
                let color = status == .unknown ? ui(.raftTextTertiary) : ui(.raftInk)
                let config = UIImage.SymbolConfiguration(pointSize: symbolSize(for: size), weight: .heavy)
                if let symbol = UIImage(systemName: name, withConfiguration: config)?.withTintColor(color, renderingMode: .alwaysOriginal) {
                    let glyph = symbol.size
                    symbol.draw(in: CGRect(x: rect.midX - glyph.width / 2, y: rect.midY - glyph.height / 2, width: glyph.width, height: glyph.height))
                }
            }
        }.withRenderingMode(.alwaysOriginal)
        cache[key] = image
        return image
    }

    /// A clear bitmap the size of `image(…)`: a ref chip keeps its width while the status loads.
    @MainActor static func placeholder(size: CGFloat = 10, scale: CGFloat) -> UIImage {
        let key = "placeholder|\(size)|\(scale)"
        if let hit = cache[key] { return hit }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(scale, 1)
        let image = UIGraphicsImageRenderer(size: CGSize(width: size + 2, height: size + 2), format: format).image { _ in }
        cache[key] = image
        return image
    }
}

/// `TaskStatusSquare.image` for the current appearance and scale.
struct TaskStatusSquareImage: View {
    let status: TaskStatus
    var size: CGFloat = 14
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Image(uiImage: TaskStatusSquare.image(status: status, size: size, dark: scheme == .dark, scale: displayScale))
            .renderingMode(.original)
            .accessibilityHidden(true)
    }
}

#if DEBUG
#Preview("Squares") {
    VStack(spacing: 12) {
        ForEach([CGFloat(14), 10], id: \.self) { size in
            HStack(spacing: 12) {
                ForEach(TaskStatus.allCases, id: \.self) { TaskStatusSquare(status: $0, size: size) }
            }
        }
        HStack(spacing: 12) {
            ForEach(TaskStatus.allCases, id: \.self) { TaskStatusSquareImage(status: $0) }
        }
    }
    .padding()
}
#endif
