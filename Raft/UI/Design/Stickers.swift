import SwiftUI
import UIKit

// Content stickers and avatars (§2.1–2.5). Everything here is solid: no glass in content.

// MARK: People

enum Presence: Hashable, Sendable {
    case online
    case busy
    case error
    case offline

    var color: Color {
        switch self {
        case .online: .raftLime
        case .busy: .raftYellow
        case .error: .raftOrange
        case .offline: .raftStone
        }
    }

    var label: String {
        switch self {
        case .online: L10n.t("member_label_connected", "Online")
        case .busy: L10n.t("ios_presence_busy", "Working")
        case .error: L10n.t("ios_agents_status_error", "Error")
        case .offline: L10n.t("member_label_offline", "Offline")
        }
    }

    /// Canonical derived agent state → avatar presence dot.
    init(state: AgentState) {
        switch state {
        case .working, .thinking: self = .busy
        case .online: self = .online
        case .error: self = .error
        case .stopped, .computerOffline, .offline, .removed: self = .offline
        }
    }

    /// Orchestrator activity → presence.
    init(activity: String?) {
        switch activity?.trimmingCharacters(in: .whitespaces).lowercased() {
        case nil, "", "offline", "inactive", "stopped", "sleeping", "disconnected": self = .offline
        case "error", "failed": self = .error
        case "working", "thinking", "busy", "running", "compacting", "tool_call", "responding": self = .busy
        default: self = .online
        }
    }
}

/// Who an avatar shows: a person (initials or photo), an agent (pixel face) or the server
/// itself (a neutral glyph, for system notices).
struct Persona: Hashable, Sendable {
    enum Kind: Hashable, Sendable { case human, agent, system }

    var id: String
    var name: String
    var kind: Kind
    var imageURL: URL?
    var pixelKey: String?
    var presence: Presence?
    var runtime: String?

    static func human(id: String, name: String, avatarURL: String? = nil, relativeTo baseURL: URL? = nil) -> Persona {
        Persona(id: id, name: name, kind: .human, imageURL: Persona.httpURL(avatarURL, relativeTo: baseURL))
    }

    static func agent(
        id: String,
        name: String,
        avatarURL: String? = nil,
        pixelKey: String? = nil,
        presence: Presence? = nil,
        runtime: String? = nil,
        relativeTo baseURL: URL? = nil
    ) -> Persona {
        let resolvedPixel = pixelKey ?? DirectoryStore.pixelKey(avatarURL)
        let resolvedImage = resolvedPixel == nil ? Persona.httpURL(avatarURL, relativeTo: baseURL) : nil
        return Persona(id: id, name: name, kind: .agent, imageURL: resolvedImage, pixelKey: resolvedPixel, presence: presence, runtime: runtime)
    }

    /// Server notices: no person behind them, so no initials.
    static func system(name: String) -> Persona {
        Persona(id: "system", name: name, kind: .system)
    }

    static func httpURL(_ text: String?, relativeTo baseURL: URL? = nil) -> URL? {
        guard let text, !text.isEmpty else { return nil }
        if text.hasPrefix("https://") || text.hasPrefix("http://") {
            return URL(string: text)
        }
        if text.hasPrefix("/"), !text.hasPrefix("//"), let baseURL,
           let resolved = URL(string: text, relativeTo: baseURL)?.absoluteURL,
           let scheme = resolved.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            return resolved
        }
        return nil
    }

    /// Up to two initials (first and last name), uppercased.
    var initials: String {
        let words = name.split { $0 == " " || $0 == "-" || $0 == "_" || $0 == "." }.filter { !$0.isEmpty }
        let letters: [Character] = switch words.count {
        case 0: []
        case 1: [words[0].first!]
        default: [words[0].first!, words[words.count - 1].first!]
        }
        return String(letters).uppercased()
    }
}

/// Agent face backgrounds (raft-design `assets/Agents/README.md`).
enum AgentFace {
    private static let backgrounds: [String: Color] = {
        let cyan = Color.raftCyan, yellow = Color.raftYellow, pink = Color.raftPink, orange = Color.raftOrange
        let lime = Color.raftLime, lavender = Color.raftLavender, red = Color.raftRed, slate = Color.raftSlate
        return [
            "robot": cyan, "antenna": yellow, "visor": pink, "drone": cyan, "tv": orange, "led": lime, "catbot": lavender, "boxbot": red,
            "cat": yellow, "dog": cyan, "fox": cyan, "frog": lavender, "bunny": cyan, "bear": lime, "penguin": cyan, "owl": slate,
            "alien": lime, "star": yellow, "rocket": slate, "planet": lavender, "moon": slate, "ufo": lavender, "astronaut": orange, "satellite": lavender,
            "bell": slate, "terminal": pink, "bulb": lavender, "magnifier": yellow, "pencil": cyan, "plane": cyan, "clipboard": orange, "floppy": yellow,
            "onigiri": lime, "donut": cyan, "icecream": cyan, "strawberry": lavender, "pizza": cyan, "egg": pink, "cookie": orange, "cupcake": yellow,
            "crown": yellow, "diamond": cyan, "heart": pink, "sword": lavender, "shield": slate, "potion": lavender, "key": lavender, "chest": cyan,
            "sun": red, "cloud": cyan, "bolt": slate, "umbrella": cyan, "rainbow": cyan, "snowman": cyan, "raincloud": slate, "partlysunny": cyan,
            "tree": lime, "mushroom": pink, "cactus": yellow, "tulip": lime, "sunflower": cyan, "pine": lavender, "leaf": cyan, "sprout": cyan,
            "ghost": lavender, "skull": orange, "eye": lavender, "flame": orange, "pumpkin": lavender, "bat": orange, "wizard": lavender, "spider": pink,
        ]
    }()

    /// All known pixel avatar keys (sorted for deterministic shuffling/tests).
    static let allKeys: [String] = backgrounds.keys.sorted()

    /// A known face key (unknown and missing keys draw the default robot).
    static func key(_ value: String?) -> String {
        guard let value, backgrounds[value] != nil else { return "robot" }
        return value
    }

    static func background(_ key: String) -> Color { backgrounds[key] ?? .raftCyan }
}

enum AvatarSize {
    case xs, sm, md, lg
    /// 28: search results (29b).
    case compact
    /// 32: list rows — Home DMs, channel members, New message (28). 10×10 presence light.
    case row
    /// 24: the image viewer's sender (31).
    case mini
    /// 44: the DM header (33a), corner 6, not scaled with Dynamic Type (the bar is laid out on it).
    case header
    /// 72: a person's profile (§19.2), corner 12, initials SG 700 26, not scaled.
    case profile

    var side: CGFloat {
        switch self {
        case .xs: 19
        case .sm: 27
        case .md: 35
        case .lg: 51
        case .compact: 28
        case .row: 32
        case .mini: 24
        case .header: 44
        case .profile: 72
        }
    }

    var initialsSize: CGFloat {
        switch self {
        case .xs: 8
        case .sm: 11
        case .md: 13
        case .lg: 18
        case .compact: 11
        case .row: 12
        case .mini: 10
        case .header: 18
        case .profile: 26
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .header: 6
        case .profile: 12
        default: 4
        }
    }

    /// The largest Dynamic Type scale of the side. List tiles (row, compact) stop at 44
    /// (大字号补充 B.1); the rest at 1.6×; the header does not scale.
    var maxScale: CGFloat {
        switch self {
        case .header, .profile: 1
        case .row, .compact: 44 / side
        default: 1.6
        }
    }

    /// The side at a `@ScaledMetric` scale (`scale` is 1 at the default text size).
    func scaledSide(_ scale: CGFloat, max: CGFloat? = nil) -> CGFloat {
        let value = side * Swift.min(scale, maxScale)
        return max.map { Swift.min(value, $0) } ?? value
    }
}

/// A square sticker avatar (§2.2): initials or photo for people, a pixel face for agents, and
/// for agents an optional presence light cut out of `ringColor` (the background it sits on).
struct AvatarView: View {
    let persona: Persona
    var size: AvatarSize = .md
    var showsPresence = false
    var ringColor: Color = .raftCanvas
    /// A cap on the scaled side (Activity's 35 avatars stop at 44 like the list tiles).
    var maxSide: CGFloat?
    /// A side that does not scale with Dynamic Type (action-card chips, Colo AX3 review): the
    /// initials are then a fixed 9pt, and left out (the plain tile) when they don't fit.
    var fixedSide: CGFloat?
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    private var side: CGFloat { fixedSide ?? size.scaledSide(scale, max: maxSide) }

    /// Side / unscaled side: glyphs and the presence light follow it.
    private var factor: CGFloat { side / size.side }

    var body: some View {
        let side = self.side
        let shape = RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
        content(side: side)
            .inkFramed(side: side, radius: size.cornerRadius)
            .dieCut(radius: size.cornerRadius)
            .overlay(alignment: .bottomTrailing) {
                if showsPresence, persona.kind == .agent, let presence = persona.presence {
                    presenceLight(presence)
                }
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func content(side: CGFloat) -> some View {
        switch persona.kind {
        case .agent:
            if let url = persona.imageURL {
                AvatarImage(url: url)
            } else {
                let key = AgentFace.key(persona.pixelKey)
                ZStack {
                    AgentFace.background(key)
                    Image("Agents/\(key)")
                        .resizable()
                        .interpolation(.none)
                        .clipShape(.rect(cornerRadius: 1.5))
                        .padding(size == .xs ? 0 : max(0, 1.5 - RaftLine.ink))
                }
            }
        case .system:
            ZStack {
                Color.raftFill
                Image(systemName: "gearshape.fill")
                    .font(.system(size: size.initialsSize * factor, weight: .regular))
                    .foregroundStyle(Color.raftTextSecondary)
            }
        case .human:
            // A photo fills the whole tile (no lavender behind it: its edge leaked as a light
            // hairline, Colo); the lavender initials only without one.
            if let url = persona.imageURL {
                AvatarImage(url: url)
            } else {
                ZStack {
                    Color.raftLavender
                    if fixedSide != nil {
                        fixedInitials
                    } else {
                        Text(verbatim: persona.initials)
                        .font(.custom(RaftFont.bold, size: size.initialsSize * factor))
                        .tracking(-0.02 * size.initialsSize)
                        .foregroundStyle(Color.raftInk)
                    }
                }
            }
        }
    }

    /// Fixed-size initials: never scaled, never truncated; nothing when they don't fit the tile.
    private var fixedInitials: some View {
        ViewThatFits(in: .horizontal) {
            Text(verbatim: persona.initials)
                .font(.custom(RaftFont.bold, fixedSize: 9))
                .tracking(-0.18)
                .foregroundStyle(Color.raftInk)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 1)
            Color.clear
        }
    }

    private func presenceLight(_ presence: Presence) -> some View {
        let small = size == .xs
        // Grows with the avatar, at most 11 (大字号补充 B.1).
        let base: CGFloat = small ? 7 : (size == .row ? 10 : 11)
        let side = min(base * factor, max(base, 11))
        let ring: CGFloat = small ? 1 : 1.5
        return RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(presence.color)
            .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(Color.raftInk, lineWidth: small ? RaftLine.width(1) : RaftLine.ink))
            .frame(width: side, height: side)
            .padding(ring)
            .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(ringColor))
            .offset(x: small ? 3 : 4, y: small ? 3 : 4)
    }
}

/// A face photo, from memory when it was seen before: a row that appears (a message just sent,
/// a row scrolled in) shows it in its first frame, not the initials for a frame while it loads.
struct AvatarImage: View {
    private struct LoadKey: Hashable {
        let url: URL
        let version: Int
    }

    let url: URL
    @State private var image: UIImage?

    init(url: URL) {
        self.url = url
        _image = State(initialValue: AvatarImageCache.shared.image(for: url))
    }

    var body: some View {
        let version = AvatarImageCache.shared.version(for: url)
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.clear
            }
        }
        .task(id: LoadKey(url: url, version: version)) {
            if let cached = AvatarImageCache.shared.image(for: url) {
                image = cached
            } else {
                image = await AvatarImageCache.shared.load(url)
            }
        }
    }
}

/// Decoded avatars in memory (evicted under pressure); one download per URL at a time.
/// Downsampled to 256px max side with per-URL `@Observable` version slots so invalidating one
/// avatar never triggers redraws across unrelated avatars.
@MainActor
final class AvatarImageCache {
    static let shared = AvatarImageCache()

    @MainActor
    @Observable
    final class VersionSlot {
        var version: Int = 0
    }

    private let images: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 400
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()
    private var loads: [URL: (version: Int, task: Task<UIImage?, Never>)] = [:]
    private var bypassURLCache: Set<URL> = []
    var fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
        try await URLSession.shared.data(for: $0)
    }
    /// Bumped per URL on `invalidate` so live `AvatarImage` views reload even when the URL string
    /// stayed the same, without invalidating other URLs.
    private var versionSlots: [URL: VersionSlot] = [:]

    private func slot(for url: URL) -> VersionSlot {
        if let existing = versionSlots[url] { return existing }
        let created = VersionSlot()
        versionSlots[url] = created
        return created
    }

    func version(for url: URL) -> Int {
        slot(for: url).version
    }

    func image(for url: URL) -> UIImage? {
        images.object(forKey: url as NSURL)
    }

    /// Drops the cached bitmap and `URLCache` entry for `url`, and marks the next load to bypass
    /// local HTTP cache.
    func invalidate(_ url: URL) {
        images.removeObject(forKey: url as NSURL)
        loads[url]?.task.cancel()
        loads[url] = nil
        URLCache.shared.removeCachedResponse(for: URLRequest(url: url))
        bypassURLCache.insert(url)
        slot(for: url).version += 1
    }

    func invalidate(avatarURL: String?, relativeTo baseURL: URL? = nil) {
        guard let url = Persona.httpURL(avatarURL, relativeTo: baseURL) else { return }
        invalidate(url)
    }

    /// Drops all cached avatar bitmaps and cancels in-flight downloads (account switch / sign-out).
    func clear() {
        for entry in loads.values { entry.task.cancel() }
        loads.removeAll()
        images.removeAllObjects()
        bypassURLCache.removeAll()
        for slot in versionSlots.values { slot.version += 1 }
        versionSlots.removeAll()
    }

    func load(_ url: URL) async -> UIImage? {
        if let image = image(for: url) { return image }
        let startVersion = versionSlots[url]?.version ?? 0
        if let existing = loads[url], existing.version == startVersion {
            return await existing.task.value
        }
        let ignoreCache = bypassURLCache.remove(url) != nil
        var request = URLRequest(url: url)
        if ignoreCache { request.cachePolicy = .reloadIgnoringLocalCacheData }
        let fetch = self.fetch
        let task = Task<UIImage?, Never>.detached(priority: .utility) {
            guard let (data, response) = try? await fetch(request) else { return nil }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
            // Avatars are drawn at most 72pt (216px at 3x); downsample off main thread.
            return await RaftImageCache.decode(data, maxPixel: 256)
        }
        loads[url] = (startVersion, task)
        let image = await task.value
        if loads[url]?.version == startVersion { loads[url] = nil }
        guard (versionSlots[url]?.version ?? 0) == startVersion else { return nil }
        if let image {
            let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
            images.setObject(image, forKey: url as NSURL, cost: max(1, cost))
        }
        return image
    }
}

/// A server's square avatar (§2.2): #141412 with a yellow initial in both appearances; dark
/// mode adds a 1pt white@12% ring. Drawn as a bitmap so toolbar glass (Home's capsule, the
/// switcher popover) keeps the colors instead of adapting the dark fill for legibility.
struct ServerAvatar: View {
    let name: String
    var side: CGFloat = 35
    var cornerRadius: CGFloat = 4
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Image(uiImage: Self.image(initial: initial, side: side, radius: cornerRadius, dark: scheme == .dark, scale: displayScale))
            .renderingMode(.original)
            .resizable()
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }

    private var initial: String {
        String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased()
    }

    @MainActor private static var cache: [String: UIImage] = [:]

    @MainActor static func clearCache() {
        cache.removeAll()
    }

    @MainActor static func image(initial: String, side: CGFloat, radius: CGFloat = 4, dark: Bool, scale: CGFloat) -> UIImage {
        let key = "\(initial)|\(side)|\(radius)|\(dark)|\(scale)"
        if let hit = cache[key] { return hit }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(scale, 1)
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        let image = UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
            let path = UIBezierPath(roundedRect: rect, cornerRadius: radius)
            UIColor(red: 0x14 / 255, green: 0x14 / 255, blue: 0x12 / 255, alpha: 1).setFill()
            path.fill()
            if dark {
                let ring = UIBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: radius - 0.5)
                ring.lineWidth = 1
                UIColor(white: 1, alpha: 0.12).setStroke()
                ring.stroke()
            }
            let font = UIFont(name: RaftFont.bold, size: side <= 28 ? 15 : 17) ?? .systemFont(ofSize: side <= 28 ? 15 : 17, weight: .bold)
            let text = NSAttributedString(string: initial, attributes: [.font: font, .foregroundColor: UIColor(Color.raftYellow)])
            let size = text.size()
            text.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2))
        }.withRenderingMode(.alwaysOriginal)
        cache[key] = image
        return image
    }
}

/// A channel's square tile (§2.3). `row`: the 32×32 list tile (corner 6) of Home's channel rows.
struct ChannelTile: View {
    var isPrivate = false
    var isMuted = false
    var large = false
    var row = false
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 27
    @ScaledMetric(relativeTo: .body) private var rowSide: CGFloat = 32
    @ScaledMetric(relativeTo: .body) private var rowGlyph: CGFloat = 16

    var body: some View {
        // List tiles: 32 scaled, at most 44; the # / lock with them, at most 22 (大字号补充 B.1).
        let size = large ? 64 : (row ? min(rowSide, 44) : min(side, 44))
        let radius: CGFloat = row ? 6 : 4
        let scale = min(side, 44) / 27
        let glyph: CGFloat = large ? (isPrivate ? 26 : 30)
            : row ? min(rowGlyph, 22) * (isPrivate ? 15.0 / 16 : 1)
            : (isPrivate ? 13 : 14) * scale
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(large ? Color.raftCyan : Color.raftStone)
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.raftInk, lineWidth: RaftLine.ink))
            .overlay {
                Image(systemName: isPrivate ? "lock.fill" : "number")
                    .font(.system(size: glyph, weight: .bold))
                    .foregroundStyle(Color.raftInk)
            }
            .frame(width: size, height: size)
            .dieCut(radius: radius)
            .modifier(HardShadowIf(enabled: large))
            .opacity(isMuted ? 0.5 : 1)
            .accessibilityHidden(true)
    }
}

private struct HardShadowIf: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.hardShadow(3) } else { content }
    }
}

// MARK: Stickers

/// Count, mention and thread stickers (§2.1).
struct RaftSticker: View {
    enum Kind: Hashable {
        case count(Int)
        case mention
        case thread(Int)
    }

    let kind: Kind
    @ScaledMetric(relativeTo: .caption) private var height: CGFloat = 20

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        HStack(spacing: 2) {
            switch kind {
            case .count(let value):
                Text(verbatim: Self.clamp(value))
            case .mention:
                Image(systemName: "at").font(.system(size: 13, weight: .semibold))
            case .thread(let value):
                Image(systemName: "bubble.left.and.bubble.right").font(.system(size: 12))
                Text(verbatim: Self.clamp(value))
            }
        }
        .font(RaftFont.monoSticker.font)
        .foregroundStyle(Color.raftInk)
        .padding(.horizontal, kind == .mention ? 0 : 4)
        .frame(minWidth: height, minHeight: height, maxHeight: height)
        .background(kind == .mention ? Color.raftYellow : Color.raftPink, in: shape)
        .overlay(shape.strokeBorder(Color.raftInk, lineWidth: RaftLine.ink))
        .dieCut()
        .fixedSize()
        .accessibilityHidden(true)
    }

    static func clamp(_ value: Int) -> String { value > 99 ? "99+" : String(value) }
}

/// A gray count for muted conversations (no sticker).
struct MutedCount: View {
    let value: Int
    var body: some View {
        Text(verbatim: RaftSticker.clamp(value))
            .raftFont(.monoCaption)
            .foregroundStyle(Color.raftTextTertiary)
    }
}

/// The unread / mention / thread stickers of a row, mention first.
struct UnreadStickers: View {
    var unread: Int
    var mention: Bool
    var threadUnread: Int = 0
    var muted = false

    var body: some View {
        HStack(spacing: 4) {
            if muted && !mention {
                if unread > 0 { MutedCount(value: unread) }
            } else {
                if mention { RaftSticker(kind: .mention) }
                if unread > 0 {
                    RaftSticker(kind: .count(unread))
                } else if threadUnread > 0 {
                    RaftSticker(kind: .thread(threadUnread))
                }
            }
        }
    }
}

// MARK: Lines and headers

/// A centered label between two 1pt lines (§2.6 `DateLine`).
struct DateLine: View {
    let text: String
    var strong = false

    var body: some View {
        HStack(spacing: 12) {
            Rectangle().fill(Color.raftDivider).frame(height: 1)
            Text(verbatim: text)
                .raftFont(strong ? .grotesk(RaftFont.semibold, 12, relativeTo: .caption) : .caption)
                .foregroundStyle(Color.raftTextTertiary)
                .fixedSize()
            Rectangle().fill(Color.raftDivider).frame(height: 1)
        }
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A group title over a card: title, optional count, optional trailing control (§2.13).
struct SectionHeader<Trailing: View>: View {
    let title: String
    var count: Int?
    var top: CGFloat = 20
    var bottom: CGFloat = 8
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: title)
                .raftFont(.footnoteStrong)
                .foregroundStyle(Color.raftTextTertiary)
                .accessibilityAddTraits(.isHeader)
            if let count {
                Text(verbatim: String(count))
                    .raftFont(.monoCaption)
                    .foregroundStyle(Color.raftTextTertiary)
            }
            Spacer(minLength: 8)
            trailing()
        }
        // Aligned with the tiles inside the cards under it: card 16 + row 14 (§2.13 通用列宽).
        .padding(.horizontal, 30)
        .padding(.top, top)
        .padding(.bottom, bottom)
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(title: String, count: Int? = nil, top: CGFloat = 20, bottom: CGFloat = 8) {
        self.init(title: title, count: count, top: top, bottom: bottom) { EmptyView() }
    }
}

/// Inline navigation title with an optional subtitle (§2.12).
///
/// Title and subtitle follow the text size up to XXXL (大字号补充 A): AX sizes stop there and a
/// long press shows the full title in the Large Content Viewer. The bar hosts its items at its
/// own text size, so the page's size comes in as `typeSize` (read outside the toolbar).
struct NavTitle: View {
    let title: String
    var hashPrefix = false
    var subtitle: String?
    var typeSize: DynamicTypeSize?

    var body: some View {
        let content = VStack(spacing: 0) {
            ((hashPrefix ? Text(verbatim: "# ").foregroundStyle(Color.raftTextTertiary) : Text(verbatim: ""))
                .raftStyle(.navTitle)
                + Text(verbatim: title).raftStyle(.navTitle).foregroundStyle(Color.raftTextPrimary))
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(0.85)
            if let subtitle, !subtitle.isEmpty {
                Text(verbatim: subtitle)
                    .raftFont(.caption)
                    .foregroundStyle(Color.raftTextTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityShowsLargeContentViewer {
            Text(verbatim: (hashPrefix ? "# " : "") + title)
        }
        if let typeSize {
            content.dynamicTypeSize(min(typeSize, .xxxLarge))
        } else {
            content.dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
    }
}

// MARK: Typing

/// Three square dots cycling opacity (static under Reduce Motion).
struct TypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.2, paused: reduceMotion)) { context in
            let phase = reduceMotion ? 0 : Int(context.date.timeIntervalSinceReferenceDate / 0.4) % 3
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.raftTextTertiary)
                        .frame(width: 4, height: 4)
                        .opacity([1, 0.6, 0.3][(index + 3 - phase) % 3])
                }
            }
        }
        .accessibilityHidden(true)
    }
}
