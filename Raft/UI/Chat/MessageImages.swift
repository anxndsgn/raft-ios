import ImageIO
import SwiftUI
import UIKit

// MARK: Image cache

/// Decoded message images (thumbnails, Saved rows) in memory, evicted under pressure; one
/// download per URL at a time. Thumbnails (`cdn.raft.build/thumbs/…`) are unsigned and public.
@MainActor
final class RaftImageCache {
    static let shared = RaftImageCache()

    private let images: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 300
        cache.totalCostLimit = 80 * 1024 * 1024
        return cache
    }()
    private var loads: [URL: Task<UIImage?, Never>] = [:]

    func image(for url: URL) -> UIImage? {
        images.object(forKey: url as NSURL)
    }

    /// Drops all cached thumbnails and cancels in-flight loads (account switch / sign-out).
    func clear() {
        for load in loads.values { load.cancel() }
        loads.removeAll()
        images.removeAllObjects()
    }

    func load(_ url: URL) async -> UIImage? {
        if let image = image(for: url) { return image }
        if let load = loads[url] { return await load.value }
        let load = Task<UIImage?, Never>.detached(priority: .userInitiated) {
            guard let (data, response) = try? await URLSession.shared.data(from: url) else { return nil }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
            return await RaftImageCache.decode(data)
        }
        loads[url] = load
        let image = await load.value
        loads[url] = nil
        if let image { keep(image, for: url) }
        return image
    }

    /// Decodes off the main thread, ready to draw. A thumbnail larger than any tile can show
    /// (320pt at 3x, with room for the viewer's placeholder) is downsampled while decoding: a
    /// full-size bitmap per tile cost memory and scaling on every frame it was on screen.
    nonisolated static func decode(_ data: Data, maxPixel: CGFloat = 1280) async -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        if max(width, height) > maxPixel {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return UIImage(cgImage: cgImage)
            }
        }
        guard let image = UIImage(data: data) else { return nil }
        return await image.byPreparingForDisplay() ?? image
    }

    /// Keeps `image` as what `url` shows (its thumbnail was refused, the original was drawn).
    func keep(_ image: UIImage, for url: URL) {
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        images.setObject(image, forKey: url as NSURL, cost: max(1, cost))
    }

    #if DEBUG
    /// Preview gallery: a locally drawn image behind a made-up URL (nothing is downloaded).
    func debugSeed(_ image: UIImage, for url: URL) {
        images.setObject(image, forKey: url as NSURL)
    }
    #endif
}

/// Loads what a tile draws, trying again by itself: a signed URL can expire and a weak network
/// can drop a request, and neither should leave a grey tile. Every try after a failure signs a
/// new URL; the last one takes the original when the thumbnail will not come.
@MainActor
enum MessageImageLoader {
    /// Waits before the second and the third try.
    static let delays: [Duration] = [.seconds(1), .seconds(3)]

    static func load(
        _ attachment: MessageAttachment,
        store: AttachmentStore,
        fetch: @MainActor (URL) async -> UIImage? = { await RaftImageCache.shared.load($0) },
        sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async -> UIImage? {
        let thumbnail = MessageImageLayout.thumbnailURL(attachment)
        for attempt in 0...delays.count {
            if attempt > 0 { try? await sleep(delays[attempt - 1]) }
            guard !Task.isCancelled else { return nil }
            let last = attempt == delays.count
            if let thumbnail, !(last && MessageImageLayout.isDecodable(attachment.mimeType)) {
                if let image = await fetch(thumbnail) { return image }
                continue
            }
            guard let signed = try? await store.url(for: attachment.id) else { continue }
            if let image = await fetch(signed) {
                if let thumbnail { RaftImageCache.shared.keep(image, for: thumbnail) }
                return image
            }
            // Expired or refused: the next try, automatic or by a tap, signs a new one.
            store.forgetURL(for: attachment.id)
        }
        return nil
    }
}

// MARK: Images this device sends

/// The send flow's one motion (send-flow b6, "S"): the composer collapsing, the new row pushing
/// in, a sent row coming to full opacity, a failure line opening.
extension Animation {
    static let raftSend = Animation.spring(duration: 0.3, bounce: 0)
}

/// Images this device sends, by attachment id: the pending row draws them from the tap (`local:`
/// ids), and once uploaded the server's ids point to the same image, so the sent row keeps
/// drawing it at the same size, with no download, no placeholder and no swap. The newest 60.
@MainActor
final class LocalSendImages {
    static let shared = LocalSendImages()

    private var images: [String: UIImage] = [:]
    private var order: [String] = []
    private let limit = 60

    func image(for id: String) -> UIImage? { images[id] }

    func set(_ image: UIImage, for id: String) {
        if images[id] == nil { order.append(id) }
        images[id] = image
        while order.count > limit { images[order.removeFirst()] = nil }
    }

    /// The uploaded file `id` is the local image `localId`.
    func alias(_ id: String, to localId: String) {
        guard let image = images[localId] else { return }
        set(image, for: id)
    }

    /// Drops all locally cached outgoing images (account switch / sign-out).
    func clear() {
        images.removeAll()
        order.removeAll()
    }

    static func isLocal(_ id: String) -> Bool { id.hasPrefix("local:") }

    /// The draft file a `local:` id stands for (`ComposerModel.DraftAttachment.localId`).
    static func fileId(_ id: String) -> UUID? { isLocal(id) ? UUID(uuidString: String(id.dropFirst(6))) : nil }

    /// The image as the sent row draws it, made off the main thread before the row joins the
    /// stream (send-flow b6 #12): oriented, decoded, and drawn into a bitmap of the tile's own
    /// size at `scale` (aspect fill of `MessageImageLayout.first`), so its first frame on screen
    /// neither decodes, converts nor scales it on the main thread. `pixelSize`: the oriented
    /// decoded size (its ratio is the row's). Nil for data the system cannot decode.
    nonisolated static func display(_ data: Data, scale: CGFloat) -> (image: UIImage, pixelSize: CGSize)? {
        let scale = max(scale, 1)
        guard let decoded = preview(data, maxPixel: 320 * scale)?.cgImage else { return nil }
        let pixels = CGSize(width: decoded.width, height: decoded.height)
        guard pixels.width > 0, pixels.height > 0 else { return nil }
        let size = displaySize(pixels: pixels)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.preferredRange = .standard
        let alpha = decoded.alphaInfo
        format.opaque = alpha == .none || alpha == .noneSkipFirst || alpha == .noneSkipLast
        let source = UIImage(cgImage: decoded)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            source.draw(in: CGRect(origin: .zero, size: size))
        }
        return (image, pixels)
    }

    /// The bitmap's size in points for an image of `pixels`: the first tile's size
    /// (`MessageImageLayout.first`), widened or heightened to keep the image's ratio where the
    /// tile clamps it (the tile then crops it, as `scaledToFill` does).
    nonisolated static func displaySize(pixels: CGSize) -> CGSize {
        let tile = MessageImageLayout.first(width: Int(pixels.width.rounded()), height: Int(pixels.height.rounded()), column: MessageImageLayout.maxWidth)
        let fill = max(tile.width / pixels.width, tile.height / pixels.height)
        return CGSize(width: (pixels.width * fill).rounded(), height: (pixels.height * fill).rounded())
    }

    /// The image drawn in rows: oriented, at most `maxPixel` on its long side (a row draws it at
    /// most 240×320pt). Nil for data the system cannot decode.
    nonisolated static func preview(_ data: Data, maxPixel: CGFloat = 960) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

// MARK: Layout (31a)

/// Sizes of the in-message images: the first at most 240 wide (height by its ratio, 120–320, 4:3
/// when unknown), the rest a two-column grid of 116×87 tiles, five at most.
enum MessageImageLayout {
    static let maxWidth: CGFloat = 240
    static let spacing: CGFloat = 8
    static let maxShown = 5
    static let tile = CGSize(width: (maxWidth - spacing) / 2, height: ((maxWidth - spacing) / 2) * 3 / 4)

    static func first(width: Int?, height: Int?, column: CGFloat) -> CGSize {
        let side = min(maxWidth, max(column, 1))
        guard let width, let height, width > 0, height > 0 else { return CGSize(width: side, height: side * 3 / 4) }
        let natural = side * CGFloat(height) / CGFloat(width)
        return CGSize(width: side, height: min(320, max(120, natural)))
    }

    /// The images shown (the first five).
    static func shown<T>(_ images: [T]) -> [T] { Array(images.prefix(maxShown)) }

    /// "+N" on the fifth tile: the images past the five shown (0 for none).
    static func overflow(count: Int) -> Int { max(0, count - maxShown) }

    /// Decodable by the system; other image types use `rasterPreviewUrl`.
    static func isDecodable(_ mimeType: String) -> Bool {
        let type = mimeType.lowercased()
        guard type.hasPrefix("image/") else { return false }
        return !["image/svg+xml", "image/x-adobe-dng", "image/x-canon-cr2", "image/x-nikon-nef", "image/vnd.adobe.photoshop", "image/x-icon"].contains(type)
    }

    /// What a tile draws: the thumbnail, else the raster preview of a type the system cannot
    /// draw; nil when only the signed original is left (fetched separately).
    static func thumbnailURL(_ attachment: MessageAttachment) -> URL? {
        if let url = Persona.httpURL(attachment.thumbnailUrl) { return url }
        if !isDecodable(attachment.mimeType), let url = Persona.httpURL(attachment.rasterPreviewUrl) { return url }
        return nil
    }
}

// MARK: Message images (31a)

/// A message's images: one large, then a grid; a tap opens the viewer at that image.
struct MessageImageGroup: View {
    let images: [MessageAttachment]
    let sender: Persona
    let date: Date?
    let store: AttachmentStore
    /// No viewer (lifted copy): the row's own open handler.
    var fallbackOpen: (MessageAttachment) -> Void = { _ in }
    var interactive = true

    /// Pixel size of the first image once loaded, for attachments that arrive without width/height
    /// (all of them, live): the 4:3 placeholder then takes the real ratio. The stream's scroll
    /// position is tracked by message id, so the visible message stays put while this row grows.
    @State private var loadedFirstSize: CGSize?

    private func firstSize(_ first: MessageAttachment) -> CGSize {
        // Sent from here: the local image's own ratio, before and after the server has it (its
        // width and height can be missing, or not oriented), so the row never changes height.
        if let local = LocalSendImages.shared.image(for: first.id)?.size, local.width > 0, local.height > 0 {
            return MessageImageLayout.first(width: Int(local.width.rounded()), height: Int(local.height.rounded()), column: MessageImageLayout.maxWidth)
        }
        if let w = first.width, let h = first.height, w > 0, h > 0 {
            return MessageImageLayout.first(width: w, height: h, column: MessageImageLayout.maxWidth)
        }
        let known = loadedFirstSize
            ?? MessageImageLayout.thumbnailURL(first).flatMap { RaftImageCache.shared.image(for: $0)?.size }
        return MessageImageLayout.first(
            width: known.map { Int($0.width.rounded()) },
            height: known.map { Int($0.height.rounded()) },
            column: MessageImageLayout.maxWidth
        )
    }

    var body: some View {
        let shown = MessageImageLayout.shown(images)
        VStack(alignment: .leading, spacing: MessageImageLayout.spacing) {
            if let first = shown.first {
                tile(first, index: 0, size: firstSize(first)) { image in
                    if loadedFirstSize == nil, first.width == nil || first.height == nil { loadedFirstSize = image.size }
                }
            }
            let rest = Array(shown.dropFirst())
            if !rest.isEmpty {
                LazyVGrid(
                    columns: [GridItem(.fixed(MessageImageLayout.tile.width), spacing: MessageImageLayout.spacing), GridItem(.fixed(MessageImageLayout.tile.width))],
                    alignment: .leading,
                    spacing: MessageImageLayout.spacing
                ) {
                    // By position: a sent message's files change id when the server's copy
                    // replaces its pending row, and the tiles stay (their images are kept).
                    ForEach(Array(rest.enumerated()), id: \.offset) { offset, attachment in
                        let index = offset + 1
                        tile(attachment, index: index, size: MessageImageLayout.tile, overflow: index == MessageImageLayout.maxShown - 1 ? MessageImageLayout.overflow(count: images.count) : 0)
                    }
                }
                .frame(width: MessageImageLayout.maxWidth, alignment: .leading)
            }
        }
    }

    private func tile(_ attachment: MessageAttachment, index: Int, size: CGSize, overflow: Int = 0, onImage: @escaping (UIImage) -> Void = { _ in }) -> some View {
        MessageImageTile(
            attachment: attachment,
            index: index,
            count: images.count,
            size: size,
            overflow: overflow,
            store: store,
            interactive: interactive,
            onImage: onImage
        ) { viewer in
            if let viewer {
                viewer.open(images: images, at: index, sender: sender, date: date, attachments: store)
            } else {
                fallbackOpen(attachment)
            }
        }
    }
}

struct MessageImageTile: View {
    let attachment: MessageAttachment
    let index: Int
    let count: Int
    let size: CGSize
    var overflow = 0
    let store: AttachmentStore
    var interactive = true
    var onImage: (UIImage) -> Void = { _ in }
    let open: (ImageViewerModel?) -> Void

    @Environment(ImageViewerModel.self) private var viewer: ImageViewerModel?
    @Environment(\.colorScheme) private var scheme
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    init(attachment: MessageAttachment, index: Int, count: Int, size: CGSize, overflow: Int = 0, store: AttachmentStore, interactive: Bool = true, onImage: @escaping (UIImage) -> Void = { _ in }, open: @escaping (ImageViewerModel?) -> Void) {
        self.attachment = attachment
        self.index = index
        self.count = count
        self.size = size
        self.overflow = overflow
        self.store = store
        self.interactive = interactive
        self.onImage = onImage
        self.open = open
        // From memory when it was seen before: a row scrolled back into view draws its image in
        // its first frame, not the skeleton for a frame while the load task starts.
        _image = State(initialValue: LocalSendImages.shared.image(for: attachment.id)
            ?? MessageImageLayout.thumbnailURL(attachment).flatMap { RaftImageCache.shared.image(for: $0) })
    }

    var body: some View {
        #if RAFT_PERF
        let _ = PerfMonitor.count("tile")
        #endif
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button {
            if failed {
                failed = false
                attempt += 1
            } else {
                open(viewer)
            }
        } label: {
            ZStack {
                Color.raftSkeleton
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if failed {
                    Image(systemName: "photo")
                        .font(.system(size: 22))
                        .foregroundStyle(Color.raftTextTertiary)
                }
                if overflow > 0 {
                    Color.raftInk.opacity(0.55)
                    Text(verbatim: L10n.f("ios_image_overflow", "+%1$d", overflow))
                        .font(.custom(RaftFont.bold, size: 20, relativeTo: .title3))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(scheme == .dark ? Color.white.opacity(0.18) : Color.raftInk.opacity(0.18), lineWidth: 0.5))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .allowsHitTesting(interactive)
        // The viewer flies out of (and back into) this frame; hidden while it shows this image.
        .opacity(viewer?.hiddenAttachmentId == attachment.id ? 0 : 1)
        .transaction(value: viewer?.hiddenAttachmentId == attachment.id) { $0.animation = nil }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .global)
        } action: { frame in
            if interactive { viewer?.noteSource(frame, for: attachment.id) }
        }
        .accessibilityLabel(Text(verbatim: a11yLabel))
        .accessibilityHint(failed ? Text(L10n.t("common_retry", "Retry")) : Text(L10n.t("ios_image_open_hint", "Opens image viewer")))
        .accessibilityAddTraits(.isImage)
        .task(id: "\(attachment.id)#\(attempt)") { await load() }
        #if DEBUG
        .task {
            // Preview gallery 31, 31c, 31d: the viewer opens out of 31a's store hero.
            guard let screen = PreviewGallery.screen, ["31", "31c", "31d"].contains(screen), interactive, attachment.id == "img-hero" else { return }
            try? await Task.sleep(for: .milliseconds(700))
            open(viewer)
        }
        #endif
    }

    private var a11yLabel: String {
        let counter = L10n.f("image_lightbox_counter", "%1$d of %2$d", index + 1, count)
        var parts = ["\(L10n.t("ios_image", "Image")) \(counter)"]
        if !attachment.filename.isEmpty { parts.append(attachment.filename) }
        return parts.joined(separator: ", ")
    }

    private func load() async {
        // Sent from here: the local image, never downloaded.
        if let local = LocalSendImages.shared.image(for: attachment.id) {
            if image !== local { image = local }
            onImage(local)
            viewer?.noteThumbnail(local, for: attachment.id)
            return
        }
        guard !LocalSendImages.isLocal(attachment.id) else { return }
        if let cached = MessageImageLayout.thumbnailURL(attachment).flatMap({ RaftImageCache.shared.image(for: $0) }) {
            image = cached
            onImage(cached)
            viewer?.noteThumbnail(cached, for: attachment.id)
            return
        }
        guard let loaded = await MessageImageLoader.load(attachment, store: store) else {
            // Scrolled away: the row's next appearance loads again.
            if !Task.isCancelled { failed = true }
            return
        }
        failed = false
        image = loaded
        onImage(loaded)
        viewer?.noteThumbnail(loaded, for: attachment.id)
    }
}
