import SwiftUI
import UIKit

// MARK: - Message Artifact Cards Stack (§17.3)

/// Renders compact Artifact cards below a chat message's text for any Artifact URLs it contains.
struct MessageArtifactCardsStack: View {
    let messageText: String
    var hostConversationId: String? = nil

    @Environment(Workspace.self) private var workspace: Workspace?

    var body: some View {
        if let workspace, workspace.artifactFlags.isArtifactsEnabled {
            let targets = ArtifactLinks.extractTargets(
                from: messageText,
                appHosts: workspace.artifactFlags.appHosts,
                limit: 10
            )
            if !targets.isEmpty {
                let visibleTargets = targets.filter { target in
                    if case .unavailable = workspace.artifactSummaries.answer(for: target.ref) {
                        return false
                    }
                    return true
                }
                Group {
                    if !visibleTargets.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(visibleTargets, id: \.ref.cacheKey) { target in
                                switch workspace.artifactSummaries.answer(for: target.ref) {
                                case .ok(let card):
                                    ArtifactMessageCard(
                                        target: target,
                                        card: card,
                                        hostConversationId: hostConversationId
                                    )
                                case .deleted(let info):
                                    ArtifactDeletedMessageCard(info: info)
                                case .unavailable:
                                    EmptyView()
                                case nil:
                                    ArtifactLoadingMessageCard()
                                }
                            }
                        }
                        .padding(.top, 8)
                    } else {
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
                .onAppear {
                    workspace.artifactSummaries.request(targets.map(\.ref))
                }
                .task(id: targets.map(\.ref.cacheKey)) {
                    workspace.artifactSummaries.request(targets.map(\.ref))
                }
            }
        }
    }
}

// MARK: - Compact Artifact Card (§17.3)

struct ArtifactMessageCard: View {
    let target: ArtifactLinkTarget
    let card: ArtifactCard
    let hostConversationId: String?

    @Environment(AppModel.self) private var model: AppModel?
    @Environment(Workspace.self) private var workspace: Workspace?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase

    @State private var hadPicture = false
    @State private var holdingPictureSince: Date?
    @State private var isPressed = false
    @State private var isVisible = false

    private static let maxCardWidth: CGFloat = 340
    private static let maxPreviewHeight: CGFloat = 120
    private static let maxExcerptHeight: CGFloat = 72
    private static let excerptFadeHeight: CGFloat = 24
    private static let pollIntervalSeconds: UInt64 = 15
    private static let maxPollDuration: TimeInterval = 600 // 10 minutes

    private var surfaceColor: Color {
        isPressed ? .raftFill : .raftCard
    }

    private var showsSettled: Bool {
        (workspace?.artifactFlags.isSettledEnabled ?? false) && card.isSettled
    }

    private var unseenPillText: String? {
        guard let unseen = card.unseen else { return nil }
        var parts: [String] = []
        if unseen.newerVersion {
            parts.append(L10n.t("artifacts_dashboard_new_version", "Updated"))
        }
        if unseen.newComments > 0 {
            let fallback = unseen.newComments == 1 ? "%1$d new comment" : "%1$d new comments"
            parts.append(L10n.f("artifacts_dashboard_new_comments", fallback, unseen.newComments))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var hasPills: Bool {
        showsSettled || unseenPillText != nil
    }

    private var isPicturePreview: Bool {
        switch card.preview {
        case .screenshot, .image:
            return true
        case .excerpt, nil:
            return false
        }
    }

    private var strippedExcerptText: String? {
        guard let preview = card.preview, case .excerpt = preview else { return nil }
        guard let stripped = ArtifactLinks.withoutLeadingTitle(excerpt: preview, title: card.title),
              case .excerpt(let text, let blocks) = stripped else {
            return nil
        }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty { return cleaned }
        guard let blocks, !blocks.isEmpty else { return nil }
        let rendered = Self.plainExcerptText(from: blocks)
        return rendered.isEmpty ? nil : rendered
    }

    private var isHoldingPicture: Bool {
        hadPicture && !isPicturePreview && strippedExcerptText == nil
    }

    private var fallbackDescription: String? {
        guard let raw = card.description?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private var displayTitle: String {
        let trimmed = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? L10n.t("artifacts_activity_untitled", "Untitled Artifact") : trimmed
    }

    private var authorName: String {
        let display = card.author.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !display.isEmpty { return display }
        let raw = card.author.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? L10n.t("artifacts_activity_someone", "Someone") : raw
    }

    private var relativeTime: String? {
        let date = RaftDate.parse(card.updatedAt) ?? RaftDate.parse(card.createdAt)
        return date.map { RaftFormat.relative($0) }
    }

    private var versionBehindText: String? {
        guard card.pinned, let latest = card.latestVersion, latest > card.version else { return nil }
        return L10n.f("artifacts_card_version_behind", "v%1$d · latest v%2$d", card.version, latest)
    }

    private var displayedCommentCount: Int {
        max(card.commentCount, card.unseen?.newComments ?? 0)
    }

    private struct PollKey: Equatable {
        let holding: Bool
        let active: Bool
        let visible: Bool
        let key: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: openCard) {
                VStack(alignment: .leading, spacing: 0) {
                    topRow
                    previewArea
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(ArtifactCardPressStyle(pressed: $isPressed))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: cardA11yLabel))
            .accessibilityHint(Text(L10n.t("ios_artifact_card_open_hint_a11y", "Opens this Artifact")))
            .accessibilityAddTraits(.isButton)

            footerRow
        }
        .frame(maxWidth: Self.maxCardWidth, alignment: .leading)
        .background(surfaceColor, in: .raftRect(12))
        .clipShape(.raftRect(12))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.artifactHairline, lineWidth: 0.5)
        )
        .onAppear {
            isVisible = true
            syncPictureHoldState()
        }
        .onDisappear {
            isVisible = false
        }
        .onChange(of: card.preview) { _, _ in
            syncPictureHoldState()
        }
        .task(id: PollKey(
            holding: isHoldingPicture,
            active: scenePhase == .active,
            visible: isVisible,
            key: target.ref.cacheKey
        )) {
            guard isHoldingPicture, scenePhase == .active, isVisible, let workspace else { return }
            let start = holdingPictureSince ?? Date()
            if holdingPictureSince == nil { holdingPictureSince = start }
            while !Task.isCancelled {
                if Date().timeIntervalSince(start) >= Self.maxPollDuration { break }
                try? await Task.sleep(for: .seconds(Self.pollIntervalSeconds))
                guard !Task.isCancelled else { break }
                if Date().timeIntervalSince(start) >= Self.maxPollDuration { break }
                _ = await workspace.artifactSummaries.refresh(target.ref)
            }
        }
        .accessibilityIdentifier("artifact-message-card-\(card.canonicalId)")
    }

    // MARK: Top Row

    private var topRow: some View {
        HStack(alignment: .top, spacing: 8) {
            fileTypeBadge
                .padding(.top, 1)

            if hasPills {
                ArtifactHeaderWrappingLayout(horizontalSpacing: 8, verticalSpacing: 6, minInlineRemaining: 128) {
                    Text(verbatim: displayTitle)
                        .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftTextPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    pillsRow
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(verbatim: displayTitle)
                    .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.top, 10)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var fileTypeBadge: some View {
        if let code = Self.kindBadgeCode(card.kind) {
            Text(verbatim: code)
                .font(.custom(RaftFont.monoBold, size: 10, relativeTo: .caption2))
                .foregroundStyle(Color.raftTextSecondary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 5)
                .frame(height: 18)
                .background(Color.raftFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Color.artifactHairline, lineWidth: 0.5)
                )
        } else {
            Image(systemName: "doc.richtext")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.raftTextSecondary)
                .frame(width: 18, height: 18)
        }
    }

    private var pillsRow: some View {
        HStack(spacing: 6) {
            if showsSettled {
                Text(L10n.t("artifacts_settled_tag", "Settled"))
                    .font(.custom(RaftFont.semibold, size: 11, relativeTo: .caption2))
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.artifactSettledSoft, in: Capsule())
            }
            if let unseenPillText {
                Text(verbatim: unseenPillText)
                    .font(.custom(RaftFont.monoBold, size: 11, relativeTo: .caption2))
                    .foregroundStyle(Color.raftInk)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.raftPink, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.raftInk, lineWidth: RaftLine.ink))
            }
        }
    }

    // MARK: Preview Area (4 mutually exclusive options)

    @ViewBuilder
    private var previewArea: some View {
        switch card.preview {
        case .screenshot(let desktop, let phone):
            let fileId = (horizontalSizeClass == .compact ? phone : nil) ?? desktop
            screenshotPreview(fileId: fileId)
        case .image(let path):
            coverImagePreview(path: path)
        case .excerpt, nil:
            if isHoldingPicture {
                pictureHoldPlaceholder
            } else if let excerpt = strippedExcerptText {
                excerptPreview(excerpt)
            } else if let desc = fallbackDescription {
                Text(verbatim: desc)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.raftTextSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 2)
            }
        }
    }

    @ViewBuilder
    private func screenshotPreview(fileId: String) -> some View {
        let key = ArtifactImageStore.screenshotKey(id: card.canonicalId, fileId: fileId)
        let image = workspace?.artifactImages.image(forKey: key)
        pictureContainer(image: image, alignment: .top)
            .task(id: key) {
                guard let workspace else { return }
                _ = await workspace.artifactImages.loadScreenshot(id: card.canonicalId, fileId: fileId)
            }
    }

    @ViewBuilder
    private func coverImagePreview(path: String) -> some View {
        let key = ArtifactImageStore.coverKey(id: card.canonicalId, path: path, version: card.version)
        let image = workspace?.artifactImages.image(forKey: key)
        pictureContainer(image: image, alignment: .center)
            .task(id: key) {
                guard let workspace else { return }
                _ = await workspace.artifactImages.loadCover(id: card.canonicalId, path: path, version: card.version)
            }
    }

    private func pictureContainer(image: UIImage?, alignment: Alignment) -> some View {
        ZStack {
            Color.raftFill
            if let image {
                Color.clear
                    .overlay(alignment: alignment) {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    }
                    .transition(.opacity)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(Color.raftTextDisabled)
            }
        }
        .aspectRatio(16 / 10, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: Self.maxPreviewHeight)
        .clipped()
        .animation(.easeOut(duration: 0.2), value: image != nil)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.artifactHairline).frame(height: 0.5)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.artifactHairline).frame(height: 0.5)
        }
    }

    private var pictureHoldPlaceholder: some View {
        ZStack {
            Color.raftFill
            Image(systemName: "photo")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(Color.raftTextDisabled)
        }
        .aspectRatio(16 / 10, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: Self.maxPreviewHeight)
        .clipped()
        .overlay(alignment: .top) {
            Rectangle().fill(Color.artifactHairline).frame(height: 0.5)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.artifactHairline).frame(height: 0.5)
        }
    }

    private func excerptPreview(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 14))
            .lineSpacing(2)
            .foregroundStyle(Color.raftTextSecondary)
            .lineLimit(4)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, maxHeight: Self.maxExcerptHeight, alignment: .topLeading)
            .clipped()
            .overlay(alignment: .bottom) {
                LinearGradient(
                    colors: [surfaceColor.opacity(0), surfaceColor],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: Self.excerptFadeHeight)
                .allowsHitTesting(false)
            }
            .padding(.horizontal, 12)
    }

    // MARK: Footer Row

    private var footerRow: some View {
        HStack(spacing: 0) {
            Button(action: openCard) {
                HStack(spacing: 4) {
                    Text(verbatim: authorName)
                        .raftFont(.caption)
                        .foregroundStyle(Color.raftTextSecondary)
                        .lineLimit(1)
                        .layoutPriority(-1)

                    if let relativeTime {
                        footerDot
                        Text(verbatim: relativeTime)
                            .raftFont(.caption)
                            .foregroundStyle(Color.raftTextTertiary)
                            .lineLimit(1)
                            .fixedSize()
                    }

                    if let versionBehindText {
                        footerDot
                        Text(verbatim: versionBehindText)
                            .raftFont(.monoCaption)
                            .foregroundStyle(Color(light: Color(hex: 0xB85D00), dark: .raftOrange))
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .padding(.leading, 12)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .padding(.trailing, displayedCommentCount > 0 ? 4 : 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(ArtifactCardPressStyle(pressed: $isPressed))
            .accessibilityHidden(true)

            if displayedCommentCount > 0 {
                Button(action: openComments) {
                    HStack(spacing: 4) {
                        footerDot
                        Image(systemName: "bubble.left")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.raftTextSecondary)
                        Text(verbatim: "\(displayedCommentCount)")
                            .raftFont(.caption)
                            .foregroundStyle(Color.raftTextSecondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .padding(.leading, 4)
                    .padding(.trailing, 12)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -10)
                .accessibilityLabel(Text(verbatim: commentsA11yLabel))
                .accessibilityHint(Text(L10n.t("ios_artifact_card_open_comments_hint_a11y", "Opens comments")))
                .accessibilityIdentifier("artifact-message-card-comments-\(card.canonicalId)")
            }
        }
    }

    private var footerDot: some View {
        Text(verbatim: "·")
            .raftFont(.caption)
            .foregroundStyle(Color.raftTextTertiary)
            .fixedSize()
    }

    // MARK: Actions & State

    private func openCard() {
        let hasNewComments = (card.unseen?.newComments ?? 0) > 0
        model?.openArtifact(ArtifactViewerRequest(
            id: card.canonicalId,
            version: target.version ?? card.version,
            hostConversationId: hostConversationId,
            panel: hasNewComments ? .comments : nil,
            commentId: hasNewComments ? card.unseen?.firstNewComment : nil,
            initialCard: card,
            titleHint: displayTitle
        ))
    }

    private func openComments() {
        model?.openArtifact(ArtifactViewerRequest(
            id: card.canonicalId,
            version: target.version ?? card.version,
            hostConversationId: hostConversationId,
            panel: .comments,
            commentId: card.unseen?.firstNewComment,
            initialCard: card,
            titleHint: displayTitle
        ))
    }

    private func syncPictureHoldState() {
        if isPicturePreview {
            hadPicture = true
            holdingPictureSince = nil
        } else if hadPicture && strippedExcerptText == nil {
            if holdingPictureSince == nil {
                holdingPictureSince = Date()
            }
        } else {
            holdingPictureSince = nil
        }
    }

    // MARK: Accessibility

    private var cardA11yLabel: String {
        var parts: [String] = []
        if let code = Self.kindBadgeCode(card.kind) {
            parts.append(code)
        }
        parts.append(displayTitle)
        if showsSettled {
            parts.append(L10n.t("artifacts_settled_tag", "Settled"))
        }
        if let unseen = card.unseen {
            if unseen.newerVersion {
                parts.append(L10n.t("artifacts_dashboard_new_version", "Updated"))
            }
            if unseen.newComments > 0 {
                let fallback = unseen.newComments == 1 ? "%1$d new comment" : "%1$d new comments"
                parts.append(L10n.f("artifacts_dashboard_new_comments", fallback, unseen.newComments))
            }
        }
        parts.append(authorName)
        if let relativeTime {
            parts.append(relativeTime)
        }
        if let versionBehindText {
            parts.append(versionBehindText)
        }
        return parts.joined(separator: ", ")
    }

    private var commentsA11yLabel: String {
        let fallback = displayedCommentCount == 1 ? "1 comment" : "%1$d comments"
        return L10n.f("artifacts_card_comments", fallback, displayedCommentCount)
    }

    // MARK: Helpers

    private static func kindBadgeCode(_ kind: ArtifactKind) -> String? {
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

    private static func plainExcerptText(from blocks: [ArtifactExcerptBlock]) -> String {
        var lines: [String] = []
        for block in blocks {
            switch block {
            case .heading(_, let text), .paragraph(let text), .quote(let text), .code(_, let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { lines.append(trimmed) }
            case .list(let ordered, let items):
                for (index, item) in items.enumerated() {
                    let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    lines.append(ordered ? "\(index + 1). \(trimmed)" : "• \(trimmed)")
                }
            case .table(let headers, let rows):
                let headerLine = headers.joined(separator: " · ").trimmingCharacters(in: .whitespacesAndNewlines)
                if !headerLine.isEmpty { lines.append(headerLine) }
                for row in rows.prefix(2) {
                    let rowLine = row.joined(separator: " · ").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rowLine.isEmpty { lines.append(rowLine) }
                }
            case .image(let alt):
                if let alt = alt?.trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty {
                    lines.append(L10n.f("artifacts_card_excerpt_image_named", "Image: %1$@", alt))
                } else {
                    lines.append(L10n.t("artifacts_card_excerpt_image", "Image"))
                }
            case .images(let count):
                let fallback = count == 1 ? "1 image" : "%1$d images"
                lines.append(L10n.f("artifacts_card_excerpt_images", fallback, count))
            case .diagram:
                lines.append(L10n.t("artifacts_card_excerpt_diagram", "Diagram"))
            case .rule:
                continue
            }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Deleted Artifact Card (§17.3)

struct ArtifactDeletedMessageCard: View {
    let info: ArtifactDeletedInfo

    private var title: String {
        let trimmed = info.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? L10n.t("artifacts_activity_untitled", "Untitled Artifact") : trimmed
    }

    private var deletedLine: String {
        let who = info.deletedByName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let when = info.deletedAt.flatMap(RaftDate.parse).map { RaftFormat.relative($0) }
        switch (who?.isEmpty == false ? who : nil, when) {
        case (let name?, let time?):
            return L10n.f("artifacts_card_deleted_by", "Deleted by %1$@ %2$@", name, time)
        case (let name?, nil):
            return L10n.f("artifacts_card_deleted_by_name", "Deleted by %1$@", name)
        case (nil, let time?):
            return L10n.f("artifacts_card_deleted_at", "Deleted %1$@", time)
        case (nil, nil):
            return L10n.t("artifacts_card_deleted", "Deleted")
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "doc.richtext")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.raftTextDisabled)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .raftFont(.grotesk(RaftFont.semibold, 15, relativeTo: .subheadline))
                    .foregroundStyle(Color.raftTextTertiary)
                    .lineLimit(2)
                Text(verbatim: deletedLine)
                    .raftFont(.footnote)
                    .foregroundStyle(Color.raftTextTertiary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: 340, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.artifactHairline, lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Loading Skeleton Card (§17.3)

struct ArtifactLoadingMessageCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SkeletonBlock(width: 34, height: 18)
                SkeletonBlock(width: 168, height: 16)
            }
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.raftSkeleton)
                .frame(maxWidth: .infinity)
                .frame(height: 96)
            SkeletonBlock(width: 124, height: 12)
        }
        .padding(12)
        .frame(maxWidth: 340, alignment: .leading)
        .background(Color.raftCard, in: .raftRect(12))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.artifactHairline, lineWidth: 0.5)
        )
        .opacity(pulse ? 0.55 : 1)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L10n.t("artifacts_card_loading", "Loading Artifact")))
    }
}

// MARK: - Press Style & Responsive Header Layout

private struct ArtifactCardPressStyle: ButtonStyle {
    @Binding var pressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, isPressed in
                pressed = isPressed
            }
    }
}

/// Places the title and inline status pills on one line when at least `minInlineRemaining` points
/// remain next to the title (and the pills fit); otherwise wraps the pills directly below the title.
private struct ArtifactHeaderWrappingLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 6
    var minInlineRemaining: CGFloat = 128

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else {
            return subviews.first?.sizeThatFits(proposal) ?? .zero
        }
        let maxWidth = proposal.width ?? 300
        let titleIdeal = subviews[0].sizeThatFits(.unspecified)
        let pillsIdeal = subviews[1].sizeThatFits(.unspecified)
        let remaining = maxWidth - titleIdeal.width - horizontalSpacing

        if remaining >= minInlineRemaining, pillsIdeal.width <= remaining {
            let height = max(titleIdeal.height, pillsIdeal.height)
            return CGSize(width: maxWidth, height: height)
        }

        let titleWrapped = subviews[0].sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
        let pillsWrapped = subviews[1].sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
        return CGSize(
            width: maxWidth,
            height: titleWrapped.height + verticalSpacing + pillsWrapped.height
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else {
            subviews.first?.place(at: bounds.origin, proposal: proposal)
            return
        }
        let maxWidth = bounds.width
        let titleIdeal = subviews[0].sizeThatFits(.unspecified)
        let pillsIdeal = subviews[1].sizeThatFits(.unspecified)
        let remaining = maxWidth - titleIdeal.width - horizontalSpacing

        if remaining >= minInlineRemaining, pillsIdeal.width <= remaining {
            let rowHeight = max(titleIdeal.height, pillsIdeal.height)
            let titleY = bounds.minY + (rowHeight - titleIdeal.height) / 2
            let pillsY = bounds.minY + (rowHeight - pillsIdeal.height) / 2
            subviews[0].place(
                at: CGPoint(x: bounds.minX, y: titleY),
                proposal: ProposedViewSize(width: titleIdeal.width, height: titleIdeal.height)
            )
            subviews[1].place(
                at: CGPoint(x: bounds.maxX - pillsIdeal.width, y: pillsY),
                proposal: ProposedViewSize(width: pillsIdeal.width, height: pillsIdeal.height)
            )
            return
        }

        let titleWrapped = subviews[0].sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
        let pillsWrapped = subviews[1].sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            proposal: ProposedViewSize(width: maxWidth, height: titleWrapped.height)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + titleWrapped.height + verticalSpacing),
            proposal: ProposedViewSize(width: maxWidth, height: pillsWrapped.height)
        )
    }
}
