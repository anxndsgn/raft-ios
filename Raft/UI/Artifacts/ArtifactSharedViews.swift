import SwiftUI
import UIKit

typealias ArtifactsHomeDateBucket = ArtifactsHomeGrouping.BucketKind

// MARK: - Kind Badge

/// Monospace uppercase micro-tag for an Artifact kind (`HTML`, `MD`, `TXT`, `CSV`, `IMG`, `PDF`, `VIDEO`),
/// or a 16pt `doc.richtext` icon for `.other` (§17.3).
struct ArtifactKindBadge: View {
    let kind: ArtifactKind

    static func label(for kind: ArtifactKind) -> String? {
        switch kind {
        case .html: "HTML"
        case .markdown: "MD"
        case .text: "TXT"
        case .csv: "CSV"
        case .image: "IMG"
        case .pdf: "PDF"
        case .video: "VIDEO"
        case .other: nil
        }
    }

    static func placeholderIcon(for kind: ArtifactKind) -> String {
        switch kind {
        case .pdf: "doc"
        case .csv: "tablecells"
        case .image: "photo"
        case .video: "play.rectangle"
        case .html: "globe"
        case .markdown, .text: "doc.text"
        case .other: "doc.richtext"
        }
    }

    var body: some View {
        if let code = Self.label(for: kind) {
            Text(verbatim: code)
                .font(.custom(RaftFont.monoBold, size: 10, relativeTo: .caption2))
                .tracking(0.4)
                .foregroundStyle(Color.raftTextSecondary)
                .padding(.horizontal, 5)
                .frame(height: 18)
                .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Color.artifactHairline, lineWidth: 0.5)
                )
                .accessibilityLabel(Text(verbatim: code))
        } else {
            Image(systemName: "doc.richtext")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(Color.raftTextSecondary)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Cover View

/// Renders an Artifact's 16:10 cover or list thumbnail (§17.2):
/// 1. Screenshot (prefers `phone` when narrow, else `desktop`, top-aligned fill crop)
/// 2. Cover image (center-aligned fill crop)
/// 3. Markdown / text excerpt (leading H1/title stripped via `ArtifactLinks.withoutLeadingTitle`,
///    top-right badge avoidance, 24pt bottom fade mask)
/// 4. File type icon placeholder
struct ArtifactCoverView: View {
    enum Style: Equatable {
        case grid(cardWidth: CGFloat, topRightBadgeWidth: CGFloat, hasBottomBadges: Bool)
        case listThumb
    }

    let card: ArtifactCard
    let images: ArtifactImageStore
    var style: Style
    var isUnfollowed: Bool = false

    private var prefersPhoneScreenshot: Bool {
        switch style {
        case .listThumb: true
        case .grid(let width, _, _): width < 220
        }
    }

    private var isListThumb: Bool {
        if case .listThumb = style { return true }
        return false
    }

    var body: some View {
        ZStack {
            Color.raftCard
            coverContent
        }
        .clipped()
    }

    @ViewBuilder
    private var coverContent: some View {
        switch card.preview {
        case .screenshot(let desktop, let phone):
            let fileId = (prefersPhoneScreenshot && phone?.isEmpty == false) ? (phone ?? desktop) : desktop
            let key = ArtifactImageStore.screenshotKey(id: card.canonicalId, fileId: fileId)
            screenshotLayer(key: key, fileId: fileId)

        case .image(let path):
            let key = ArtifactImageStore.coverKey(id: card.canonicalId, path: path, version: card.version)
            coverImageLayer(key: key, path: path)

        case .excerpt:
            if let preview = card.preview,
               let stripped = ArtifactLinks.withoutLeadingTitle(excerpt: preview, title: card.title),
               case .excerpt(let text, let blocks) = stripped {
                excerptLayer(text: text, blocks: blocks)
            } else {
                placeholderLayer
            }

        case nil:
            placeholderLayer
        }
    }

    @ViewBuilder
    private func screenshotLayer(key: String, fileId: String) -> some View {
        if let uiImage = images.image(forKey: key) {
            Color.clear
                .overlay(alignment: .top) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                }
                .clipped()
        } else if images.failureKind(forKey: key) != nil {
            placeholderLayer
        } else {
            Color.raftSkeleton
                .task(id: key) {
                    _ = await images.loadScreenshot(id: card.canonicalId, fileId: fileId)
                }
        }
    }

    @ViewBuilder
    private func coverImageLayer(key: String, path: String) -> some View {
        if let uiImage = images.image(forKey: key) {
            Color.clear
                .overlay(alignment: .center) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                }
                .clipped()
        } else if images.failureKind(forKey: key) != nil {
            placeholderLayer
        } else {
            Color.raftSkeleton
                .task(id: key) {
                    _ = await images.loadCover(id: card.canonicalId, path: path, version: card.version)
                }
        }
    }

    @ViewBuilder
    private func excerptLayer(text: String, blocks: [ArtifactExcerptBlock]?) -> some View {
        switch style {
        case .listThumb:
            let snippet = excerptPlainSnippet(text: text, blocks: blocks)
            Text(verbatim: snippet)
                .font(.system(size: 6, weight: .regular))
                .lineSpacing(1.5)
                .foregroundStyle(isUnfollowed ? Color.raftTextTertiary : Color.raftTextSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(4)

        case .grid(_, let topRightBadgeWidth, let hasBottomBadges):
            let textColor: Color = isUnfollowed ? .raftTextTertiary : .raftTextSecondary
            let firstLineInset = topRightBadgeWidth > 0 ? topRightBadgeWidth + 6 : 0
            ArtifactExcerptContentView(
                text: text,
                blocks: blocks,
                textColor: textColor,
                firstLineTrailingInset: firstLineInset
            )
            .padding(.top, 9)
            .padding(.horizontal, 12)
            .padding(.bottom, hasBottomBadges ? 26 : 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 24)
                    if hasBottomBadges {
                        Color.clear.frame(height: 24)
                    }
                }
            }
        }
    }

    private var placeholderLayer: some View {
        ZStack {
            Color.raftFill
            VStack(spacing: 4) {
                Image(systemName: ArtifactKindBadge.placeholderIcon(for: card.kind))
                    .font(.system(size: isListThumb ? 20 : 28, weight: .regular))
                    .foregroundStyle(Color.raftTextTertiary)
                if !isListThumb, let code = ArtifactKindBadge.label(for: card.kind) {
                    Text(verbatim: code)
                        .font(.custom(RaftFont.monoBold, size: 10, relativeTo: .caption2))
                        .tracking(0.4)
                        .foregroundStyle(Color.raftTextTertiary)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func excerptPlainSnippet(text: String, blocks: [ArtifactExcerptBlock]?) -> String {
        if let blocks, !blocks.isEmpty {
            return blocks.compactMap { block -> String? in
                switch block {
                case .heading(_, let t), .paragraph(let t), .quote(let t), .code(_, let t):
                    return t
                case .list(_, let items):
                    return items.joined(separator: " ")
                case .table(let headers, _):
                    return headers.joined(separator: " · ")
                case .image(let alt):
                    return alt ?? L10n.t("artifacts_card_excerpt_image", "Image")
                case .images(let count):
                    return L10n.f("artifacts_card_excerpt_images", "%1$d images", count)
                case .diagram:
                    return L10n.t("artifacts_card_excerpt_diagram", "Diagram")
                case .rule:
                    return nil
                }
            }.joined(separator: "\n")
        }
        return text
    }
}

/// Renders structured Markdown excerpt blocks or plain text inside a grid cover, reserving
/// trailing space on the opening block when top-right badges are present so text never collides
/// with badges (§17.2).
private struct ArtifactExcerptContentView: View {
    let text: String
    let blocks: [ArtifactExcerptBlock]?
    let textColor: Color
    let firstLineTrailingInset: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let blocks, !blocks.isEmpty {
                ForEach(Array(blocks.prefix(6).enumerated()), id: \.offset) { index, block in
                    blockView(block)
                        .padding(.trailing, index == 0 ? firstLineTrailingInset : 0)
                }
            } else {
                let paragraphs = text
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .components(separatedBy: "\n")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                ForEach(Array(paragraphs.prefix(6).enumerated()), id: \.offset) { index, line in
                    Text(verbatim: line)
                        .font(.system(size: 12))
                        .lineSpacing(3)
                        .foregroundStyle(textColor)
                        .padding(.trailing, index == 0 ? firstLineTrailingInset : 0)
                }
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: ArtifactExcerptBlock) -> some View {
        switch block {
        case .heading(_, let headingText):
            Text(verbatim: headingText)
                .font(.system(size: 12, weight: .semibold))
                .lineSpacing(3)
                .foregroundStyle(textColor)
                .lineLimit(2)

        case .paragraph(let bodyText):
            Text(verbatim: bodyText)
                .font(.system(size: 12))
                .lineSpacing(3)
                .foregroundStyle(textColor)

        case .quote(let quoteText):
            HStack(alignment: .top, spacing: 6) {
                Rectangle()
                    .fill(Color.artifactHairline)
                    .frame(width: 2)
                Text(verbatim: quoteText)
                    .font(.system(size: 12))
                    .lineSpacing(3)
                    .foregroundStyle(textColor)
            }

        case .list(let ordered, let items):
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(items.prefix(4).enumerated()), id: \.offset) { idx, item in
                    HStack(alignment: .top, spacing: 4) {
                        Text(verbatim: ordered ? "\(idx + 1)." : "•")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.raftTextTertiary)
                        Text(verbatim: item)
                            .font(.system(size: 12))
                            .lineSpacing(2)
                            .foregroundStyle(textColor)
                    }
                }
            }

        case .code(_, let codeText):
            Text(verbatim: codeText)
                .font(.custom(RaftFont.mono, size: 10.5, relativeTo: .caption2))
                .foregroundStyle(textColor)
                .lineLimit(3)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))

        case .table(let headers, let rows):
            VStack(alignment: .leading, spacing: 2) {
                if !headers.isEmpty {
                    Text(verbatim: headers.joined(separator: " · "))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(textColor)
                        .lineLimit(1)
                }
                ForEach(Array(rows.prefix(2).enumerated()), id: \.offset) { _, row in
                    Text(verbatim: row.joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.raftTextTertiary)
                        .lineLimit(1)
                }
            }

        case .image(let alt):
            let label = (alt?.isEmpty == false)
                ? L10n.f("artifacts_card_excerpt_image_named", "Image: %1$@", alt!)
                : L10n.t("artifacts_card_excerpt_image", "Image")
            excerptMediaPill(icon: "photo", text: label)

        case .images(let count):
            let label = L10n.f("artifacts_card_excerpt_images", "%1$d images", count)
            excerptMediaPill(icon: "photo.on.rectangle", text: label)

        case .diagram:
            excerptMediaPill(icon: "chart.bar.doc.horizontal", text: L10n.t("artifacts_card_excerpt_diagram", "Diagram"))

        case .rule:
            Rectangle()
                .fill(Color.artifactHairline)
                .frame(height: 0.5)
                .padding(.vertical, 2)
        }
    }

    private func excerptMediaPill(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10))
            Text(verbatim: text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(Color.raftTextTertiary)
    }
}

// MARK: - Formatting

enum ArtifactFormatting {
    nonisolated(unsafe) private static let fullWeekdayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEE")
        return formatter
    }()

    nonisolated(unsafe) private static let shortMonthDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()

    /// Formats an Artifact author using Camo's exact L10n keys.
    static func authorText(actor: ArtifactActor, readerId: String?) -> String {
        if actor.type != "agent",
           let readerId, !readerId.isEmpty,
           actor.id == readerId {
            return L10n.t("artifacts_dashboard_author_you", "You")
        }

        let baseName = actor.displayName.isEmpty ? actor.name : actor.displayName
        if baseName.isEmpty {
            return L10n.t("artifacts_dashboard_author_unknown", "Someone")
        }

        if actor.type == "agent", let obo = actor.onBehalfOf {
            if let readerId, !readerId.isEmpty, obo.id == readerId {
                return "\(baseName) \(L10n.t("artifacts_dashboard_author_for_you", "for you"))"
            }
            let personName = (obo.displayName?.isEmpty == false ? obo.displayName : obo.name) ?? ""
            if !personName.isEmpty {
                return "\(baseName) \(L10n.f("artifacts_dashboard_author_for_person", "for %1$@", personName))"
            }
        }

        return baseName
    }

    /// Resolves an `ArtifactActor` to a Raft `Persona` for `AvatarView`.
    @MainActor
    static func persona(for actor: ArtifactActor, directory: DirectoryStore?) -> Persona {
        let name = actor.displayName.isEmpty ? actor.name : actor.displayName
        let display = name.isEmpty ? L10n.t("artifacts_dashboard_author_unknown", "Someone") : name
        if let directory, let id = actor.id, !id.isEmpty {
            return directory.persona(type: actor.type, id: id, name: display, avatarURL: actor.avatarUrl)
        }
        if actor.type == "agent" {
            return .agent(id: actor.id ?? display, name: display, pixelKey: DirectoryStore.pixelKey(actor.avatarUrl))
        }
        return .human(id: actor.id ?? display, name: display, avatarURL: actor.avatarUrl)
    }

    /// Formats an Artifact's home location.
    static func locationText(
        home: ArtifactHome,
        serverName: String?,
        fromAnotherServer: Bool? = nil
    ) -> String {
        switch home.kind {
        case .public:
            if fromAnotherServer == true {
                return L10n.t("artifacts_dashboard_public_from_another_server", "Public · from another server")
            }
            return L10n.t("artifacts_scope_public", "Anyone with the link")

        case .server:
            if let serverName, !serverName.isEmpty {
                return L10n.f("artifacts_dashboard_scope_server_named", "Everyone in %1$@", serverName)
            }
            return L10n.t("artifacts_scope_server", "Whole server")

        case .conversation:
            guard let conv = home.conversation else {
                return L10n.t("artifacts_scope_shared_channel", "Shared channel")
            }
            let lowerType = conv.type.lowercased()
            if lowerType == "dm" || lowerType == "direct_message" || lowerType == "direct" {
                let peer = (conv.peerDisplayName?.isEmpty == false ? conv.peerDisplayName : nil) ?? conv.name
                if !peer.isEmpty {
                    return L10n.f("artifacts_home_dm", "Direct message with %1$@", peer)
                }
                return L10n.t("artifacts_scope_shared_channel", "Shared channel")
            }
            if conv.name.isEmpty {
                return L10n.t("artifacts_scope_shared_channel", "Shared channel")
            }
            if lowerType == "private" || lowerType == "private_channel" {
                return conv.name
            }
            return "#\(conv.name)"
        }
    }

    /// SF Symbol icon for an Artifact's home location.
    static func locationIcon(home: ArtifactHome) -> String {
        switch home.kind {
        case .public:
            return "globe"
        case .server:
            return "building.2"
        case .conversation:
            guard let conv = home.conversation else { return "number" }
            let lowerType = conv.type.lowercased()
            if lowerType == "dm" || lowerType == "direct_message" || lowerType == "direct" {
                return "bubble.left"
            }
            if lowerType == "private" || lowerType == "private_channel" {
                return "lock"
            }
            return "number"
        }
    }

    /// Concise relative timestamp consistent with Rafto (`RaftDate` + `RaftFormat`):
    /// `now`, `5m`, `2h` today; `Thu` within 7 days; `Nov 12` older.
    static func relativeTime(
        isoString: String?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        guard let date = RaftDate.parse(isoString) else { return "" }
        let seconds = max(0, now.timeIntervalSince(date))
        if calendar.isDate(date, inSameDayAs: now) {
            if seconds < 60 { return L10n.t("activity_list_time_now", "now") }
            if seconds < 3600 { return "\(Int(seconds / 60))m" }
            return "\(Int(seconds / 3600))h"
        }
        return RaftFormat.listTime(date, now: now, calendar: calendar)
    }

    /// Section header title for an `ArtifactsHomeDateBucket`.
    static func groupTitle(for bucket: ArtifactsHomeDateBucket, calendar: Calendar = .current) -> String {
        switch bucket {
        case .today:
            return L10n.t("artifacts_dashboard_group_today", "Today")
        case .yesterday:
            return L10n.t("artifacts_dashboard_group_yesterday", "Yesterday")
        case .thisWeek:
            return L10n.t("artifacts_dashboard_group_this_week", "This week")
        case .lastWeek:
            return L10n.t("artifacts_dashboard_group_last_week", "Last week")
        case .earlier:
            return L10n.t("artifacts_dashboard_group_earlier", "Earlier")
        case .weekdayDate(let date):
            let weekday = fullWeekdayFormatter.string(from: date)
            let monthDay = shortMonthDayFormatter.string(from: date)
            return L10n.f("artifacts_dashboard_group_weekday_date", "%1$@, %2$@", weekday, monthDay)
        }
    }

    /// Highlights case-insensitive occurrences of `query` in `title` with `raftYellow` (§17.2 60k).
    static func highlightedTitle(_ title: String, query: String) -> AttributedString {
        var attributed = AttributedString(title)
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return attributed }

        var searchStart = title.startIndex
        while searchStart < title.endIndex,
              let range = title.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<title.endIndex) {
            if let attrRange = Range(range, in: attributed) {
                attributed[attrRange].backgroundColor = Color.raftYellow
                attributed[attrRange].foregroundColor = Color.raftInk
            }
            searchStart = range.upperBound
        }
        return attributed
    }
}

// MARK: - Badges

struct ArtifactSettledBadge: View {
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .bold))
            Text(verbatim: L10n.t("artifacts_settled_tag", "Settled"))
                .raftFont(.grotesk(RaftFont.semibold, 11, relativeTo: .caption2))
                .lineLimit(1)
        }
        .foregroundStyle(Color.raftTextPrimary)
        .padding(.horizontal, 6)
        .frame(height: 20)
        .background(Color.artifactSettledSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

struct ArtifactPublicBadge: View {
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "globe")
                .font(.system(size: 10, weight: .semibold))
            Text(verbatim: L10n.t("artifacts_dashboard_public_badge", "Public"))
                .raftFont(.grotesk(RaftFont.semibold, 11, relativeTo: .caption2))
                .lineLimit(1)
        }
        .foregroundStyle(Color.raftTextPrimary)
        .padding(.horizontal, 6)
        .frame(height: 20)
        .background(Color.artifactPublicSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

struct ArtifactUnfollowedBadge: View {
    var body: some View {
        Image(systemName: "bell.slash")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color.raftTextTertiary)
            .padding(.horizontal, 5)
            .frame(height: 20)
            .background(Color.raftCard, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.artifactHairline, lineWidth: 1)
            )
            .accessibilityLabel(Text(verbatim: L10n.t("ios_artifact_card_unfollowed_a11y", "Not following")))
    }
}

struct ArtifactNewsBadge: View {
    enum Kind {
        case mention
        case updated
    }

    let kind: Kind
    var compact: Bool = false

    private var labelText: String {
        switch kind {
        case .mention: L10n.t("artifacts_dashboard_mentioned", "Mentions you")
        case .updated: L10n.t("artifacts_dashboard_new_version", "Updated")
        }
    }

    var body: some View {
        Group {
            if compact {
                Group {
                    switch kind {
                    case .mention:
                        Text(verbatim: "@")
                            .font(.custom(RaftFont.monoBold, size: 11, relativeTo: .caption2))
                    case .updated:
                        Image(systemName: "arrow.up")
                            .font(.system(size: 11, weight: .bold))
                    }
                }
                .foregroundStyle(Color.raftInk)
                .frame(width: 20, height: 20)
            } else {
                Text(verbatim: labelText)
                    .font(.custom(RaftFont.monoBold, size: 11, relativeTo: .caption2))
                    .foregroundStyle(Color.raftInk)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .frame(height: 20)
            }
        }
        .background(Color.raftPink, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(Color.raftInk, lineWidth: RaftLine.ink)
        )
        .accessibilityLabel(Text(verbatim: labelText))
    }
}

struct ArtifactCommentBadge: View {
    let commentCount: Int
    let newComments: Int

    var body: some View {
        if newComments > 0 {
            let total = max(commentCount, newComments)
            HStack(spacing: 3) {
                Image(systemName: "bubble.left")
                    .font(.system(size: 10.5, weight: .semibold))
                Text(verbatim: L10n.f("artifacts_dashboard_comment_badge_new", "%1$d · %2$d new", total, newComments))
                    .font(.custom(RaftFont.monoBold, size: 11, relativeTo: .caption2))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.raftInk)
            .padding(.horizontal, 6)
            .frame(height: 20)
            .background(Color.raftPink, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.raftInk, lineWidth: RaftLine.ink)
            )
            .accessibilityLabel(Text(verbatim: L10n.f(
                "artifacts_dashboard_comment_badge_new_label",
                "%1$@, %2$@",
                L10n.f("artifacts_card_comments", "%1$d comments", total),
                L10n.f("artifacts_dashboard_new_comments", "%1$d new comments", newComments)
            )))
        } else if commentCount > 0 {
            HStack(spacing: 3) {
                Image(systemName: "bubble.left")
                    .font(.system(size: 10.5, weight: .medium))
                Text(verbatim: "\(commentCount)")
                    .font(.custom(RaftFont.monoBold, size: 11, relativeTo: .caption2))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.raftTextSecondary)
            .padding(.horizontal, 6)
            .frame(height: 20)
            .background(Color.raftCard, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.artifactHairline, lineWidth: 1)
            )
            .accessibilityLabel(Text(verbatim: L10n.f("artifacts_card_comments", "%1$d comments", commentCount)))
        }
    }
}

// MARK: - Empty State Sticker

struct ArtifactStickerArt: View {
    let systemImage: String
    var color: Color
    var side: CGFloat = 72
    var symbolSize: CGFloat = 32
    var radius: CGFloat = 12

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape
            .fill(color)
            .overlay(shape.strokeBorder(Color.raftInk, lineWidth: RaftLine.ink))
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: symbolSize, weight: .heavy))
                    .foregroundStyle(Color.raftInk)
            }
            .frame(width: side, height: side)
            .dieCut(radius: radius)
            .hardShadow(3)
            .accessibilityHidden(true)
    }
}

// MARK: - Shared List Row (§17.2 60b & §17.6 62b)

struct ArtifactListRow: View {
    let card: ArtifactCard
    let news: ArtifactDashboardNews
    let images: ArtifactImageStore
    let directory: DirectoryStore?
    let readerId: String?
    let serverName: String?
    var isDimmed: Bool = false
    var showsLocation: Bool = true
    var showsVersion: Bool = false
    var showsSettledBadge: Bool = true
    var searchQuery: String = ""
    var timestampISO: String? = nil
    let onTap: () -> Void

    private var isUnfollowed: Bool { card.following == false }
    private var displayTitle: String { card.displayTitleForHome }
    private var authorString: String { ArtifactFormatting.authorText(actor: card.author, readerId: readerId) }
    private var locationString: String {
        ArtifactFormatting.locationText(home: card.home, serverName: serverName, fromAnotherServer: card.fromAnotherServer)
    }
    private var timeString: String {
        ArtifactFormatting.relativeTime(isoString: timestampISO ?? card.updatedAt)
    }
    private var newsKind: ArtifactNewsBadge.Kind? {
        if news.hasMention { return .mention }
        if news.hasNewerVersion { return .updated }
        return nil
    }

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .center, spacing: 12) {
                ArtifactCoverView(card: card, images: images, style: .listThumb, isUnfollowed: isUnfollowed)
                    .frame(width: 76, height: 47.5)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.artifactHairline, lineWidth: 0.5)
                    )
                    .saturation(isDimmed ? 0 : 1)

                VStack(alignment: .leading, spacing: 3) {
                    titleText
                        .raftFont(.grotesk(RaftFont.medium, 16, relativeTo: .body))
                        .foregroundStyle(isUnfollowed ? Color.raftTextTertiary : Color.raftTextPrimary)
                        .lineLimit(1)

                    metaLine
                        .raftFont(.grotesk(RaftFont.medium, 12, relativeTo: .caption))
                        .foregroundStyle(Color.raftTextTertiary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                trailingBadges
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .frame(minHeight: 72)
            .contentShape(Rectangle())
            .opacity(isDimmed ? 0.55 : 1)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: accessibilityDescription))
        .accessibilityHint(Text(verbatim: L10n.t("ios_artifact_card_open_hint_a11y", "Opens this Artifact")))
    }

    @ViewBuilder
    private var titleText: some View {
        if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(verbatim: displayTitle)
        } else {
            Text(ArtifactFormatting.highlightedTitle(displayTitle, query: searchQuery))
        }
    }

    private var metaLine: some View {
        var parts: [String] = [authorString]
        if showsVersion {
            parts.append(L10n.f("artifacts_card_version", "v%1$d", card.version))
        } else if showsLocation {
            parts.append(locationString)
        }
        if !timeString.isEmpty {
            parts.append(timeString)
        }
        return Text(verbatim: parts.joined(separator: " · "))
    }

    @ViewBuilder
    private var trailingBadges: some View {
        let hasTopBadge = newsKind != nil || (showsSettledBadge && card.isSettled) || card.home.kind == .public || isUnfollowed
        let hasCommentBadge = card.commentCount > 0 || news.newComments > 0

        if hasTopBadge || hasCommentBadge {
            VStack(alignment: .trailing, spacing: 6) {
                if let newsKind {
                    ArtifactNewsBadge(kind: newsKind)
                } else if showsSettledBadge && card.isSettled {
                    ArtifactSettledBadge()
                } else if card.home.kind == .public {
                    ArtifactPublicBadge()
                } else if isUnfollowed {
                    ArtifactUnfollowedBadge()
                }

                if hasCommentBadge {
                    ArtifactCommentBadge(commentCount: card.commentCount, newComments: news.newComments)
                }
            }
        }
    }

    private var accessibilityDescription: String {
        var parts: [String] = [displayTitle, authorString]
        if showsVersion {
            parts.append(L10n.f("artifacts_card_version", "v%1$d", card.version))
        } else if showsLocation {
            parts.append(locationString)
        }
        if !timeString.isEmpty { parts.append(timeString) }
        if showsSettledBadge && card.isSettled { parts.append(L10n.t("artifacts_settled_tag", "Settled")) }
        if card.home.kind == .public { parts.append(L10n.t("artifacts_dashboard_public_badge", "Public")) }
        if isUnfollowed { parts.append(L10n.t("ios_artifact_card_unfollowed_a11y", "Not following")) }
        if news.hasMention { parts.append(L10n.t("artifacts_dashboard_mentioned", "Mentions you")) }
        else if news.hasNewerVersion { parts.append(L10n.t("artifacts_dashboard_new_version", "Updated")) }
        if card.commentCount > 0 { parts.append(L10n.f("artifacts_card_comments", "%1$d comments", card.commentCount)) }
        if news.newComments > 0 { parts.append(L10n.f("artifacts_dashboard_new_comments", "%1$d new comments", news.newComments)) }
        return parts.joined(separator: ", ")
    }
}
