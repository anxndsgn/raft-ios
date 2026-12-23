import GameController
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// MARK: Draft (§2.8)

/// What is being written in one conversation: text, picked mentions, As task, files.
@MainActor
@Observable
final class ComposerModel {
    struct DraftAttachment: Identifiable {
        enum State: Equatable {
            case uploading
            case uploaded(String)
            case failed(String)
        }

        /// Also its file's name on disk (`DraftStore`).
        var id = UUID()
        var filename: String
        var mimeType: String
        var data: Data
        var thumbnail: UIImage?
        /// The image as the sent row draws it (`LocalSendImages.display`), made off the main
        /// thread after it is added; the send waits for it (`preparePreviews`).
        var preview: UIImage?
        /// The decoded image's oriented pixel size (its ratio is the row's).
        var pixelSize: CGSize?
        /// The preview was made, or the data could not be decoded.
        var previewDone = false
        var state: State

        var isImage: Bool { mimeType.hasPrefix("image/") }
        /// Its id in the pending row (`LocalSendImages`).
        var localId: String { "local:\(id.uuidString.lowercased())" }
    }

    var text = "" { didSet { if text != oldValue { onChange?() } } }
    /// §24.5: the message being quoted (one at a time; a new one replaces it).
    var quote: ComposerQuote? { didSet { onChange?() } }
    var mentions: [MessageMention] = [] { didSet { onChange?() } }
    var asTask = false { didSet { onChange?() } }
    var attachments: [DraftAttachment] = [] { didSet { onChange?() } }
    /// The draft changed: the workspace saves it (`DraftStore`).
    @ObservationIgnored var onChange: (() -> Void)?
    /// The highlighted picker row (hardware keyboard ↑↓).
    var highlightedMention = 0
    /// The query whose picker was closed by a tap on the stream.
    var dismissedQuery: String?
    /// Sent: drawn empty (text hidden, one line, no tray, the placeholder) in the send's own
    /// transaction, so the field clears and the panel collapses in one frame; the view swaps in a
    /// new model once that frame is committed (`retiresAfterCommit`). Clearing the text view in
    /// the send's transaction pushed its emptied text to the screen 2 frames before the panel's
    /// layout (send-flow b6 #13).
    var sent = false { didSet { onChange?() } }

    /// The model that replaces this sent one: what was typed into the (hidden) field since the
    /// send, `sentText`, is kept.
    func successor(sentText: String) -> ComposerModel {
        let next = ComposerModel()
        // The panel does not move as the model changes, so it is not measured again.
        next.top = top
        if text != sentText, text.hasPrefix(sentText) { next.text = String(text.dropFirst(sentText.count)) }
        return next
    }

    /// A tray emptied by hand (its last file removed) goes at once, a frame after the tap,
    /// never fading over the field (send-flow b6 #5).
    static let hidesSentText = Animation.linear(duration: 0.001).delay(0.025)

    /// How long a sent model stays (`sent`) before a new one replaces it: until the collapse
    /// (S, 0.3s) has run. Replaced a frame after the send, the new model's work (the text view
    /// emptied, the keyboard's suggestions, the page's body) held the collapse's first frame on
    /// screen for ~80ms: the field was empty at its full height for 2 frames.
    static let retiresAfterCommit: Duration = .milliseconds(350)

    /// `@query` being typed at the end of the text (the picker's input), if any.
    var mentionQuery: String? {
        guard !sent, let at = text.lastIndex(of: "@") else { return nil }
        if at > text.startIndex {
            let before = text[text.index(before: at)]
            guard before.isWhitespace || "([{".contains(before) else { return nil }
        }
        let query = text[text.index(after: at)...]
        guard !query.contains(where: \.isWhitespace), query.count <= 32 else { return nil }
        let value = String(query)
        return value == dismissedQuery ? nil : value
    }

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var canSend: Bool {
        guard !sent else { return false }
        return !trimmedText.isEmpty || quote != nil || attachments.contains { if case .failed = $0.state { false } else { true } }
    }

    /// Send tapped now would leave a file behind: the draft stays, with a notice.
    var hasFailedUploads: Bool { failedUpload != nil }
    private var failedUpload: String? {
        for item in attachments { if case .failed(let reason) = item.state { return reason } }
        return nil
    }
    static var failedUploadNotice: String {
        L10n.t("composer_attachment_failed_notice", "An attachment didn’t upload, so your message wasn’t sent. Retry the upload or remove the attachment.")
    }

    /// Longer than the server takes, the quote included.
    var isTooLong: Bool {
        let content = quote?.sendArtifacts(body: trimmedText).content ?? trimmedText
        return content.count > SendMessageBody.maxContentLength
    }
    static var tooLongNotice: String {
        L10n.t("composer_too_long_notice", "This message is too long to send. Shorten it and try again.")
    }

    /// The panel's top on screen (global), where a notice about its files goes over.
    @ObservationIgnored var top: CGFloat?

    var isUploading: Bool { attachments.contains { $0.state == .uploading } }
    /// Unsent text or files: keeps the composer expanded with the keyboard down.
    var hasDraft: Bool { !sent && (!text.isEmpty || !attachments.isEmpty || quote != nil) }
    /// A draft worth keeping: not spaces and line breaks alone.
    var hasKeptDraft: Bool { !sent && (!trimmedText.isEmpty || !attachments.isEmpty || quote != nil) }
    /// Drawn empty: no text, or sent (`sent`).
    var showsEmpty: Bool { sent || text.isEmpty }

    /// Mentions still written in the text.
    var resolvedMentions: [MessageMention] {
        mentions.filter { text.localizedCaseInsensitiveContains("@" + $0.name) }
    }

    var uploadedIds: [String] {
        attachments.compactMap { if case .uploaded(let id) = $0.state { id } else { nil } }
    }

    /// Replaces `@query` with `@handle ` and remembers who it names.
    func pick(_ candidate: MentionCandidate) {
        guard let at = text.lastIndex(of: "@") else { return }
        text = String(text[..<at]) + "@" + candidate.handle + " "
        if !mentions.contains(where: { $0.id == candidate.id }) {
            mentions.append(MessageMention(type: candidate.type, id: candidate.id, name: candidate.handle))
        }
        highlightedMention = 0
    }

    func reset() {
        text = ""
        mentions = []
        asTask = false
        attachments = []
        highlightedMention = 0
        dismissedQuery = nil
    }

    // MARK: Uploads

    /// Where the files go: a sent draft's failed ones are uploaded there again (`finish`).
    @ObservationIgnored private var uploadTarget: (channelId: String, api: RaftAPI)?
    var uploadChannelId: String? { uploadTarget?.channelId }

    /// The files of a saved draft or unsent message, back under their ids. `uploads`: uploaded
    /// again now (a draft; the server's copies of files never sent are not relied on), else when
    /// the message is retried (`finish`).
    func restore(_ files: [(id: UUID, file: UploadFile)], channelId: String?, api: RaftAPI, readOnly: Bool, uploads: Bool) {
        guard let channelId, !files.isEmpty else { return }
        uploadTarget = (channelId, api)
        for (id, file) in files {
            let draft = DraftAttachment(
                id: id,
                filename: file.filename,
                mimeType: file.mimeType,
                data: file.data,
                thumbnail: nil,
                state: uploads ? .uploading : .failed("")
            )
            attachments.append(draft)
            if uploads { upload(id, channelId: channelId, api: api, readOnly: readOnly) }
            if draft.isImage { decodePreview(id, data: file.data) }
        }
    }

    /// Adds files and uploads them at once (refused while read-only).
    func add(_ files: [UploadFile], channelId: String, api: RaftAPI, readOnly: Bool) {
        uploadTarget = (channelId, api)
        for file in files.prefix(max(0, 10 - attachments.count)) {
            let draft = DraftAttachment(
                filename: file.filename,
                mimeType: file.mimeType,
                data: file.data,
                thumbnail: nil,
                state: .uploading
            )
            attachments.append(draft)
            upload(draft.id, channelId: channelId, api: api, readOnly: readOnly)
            if draft.isImage { decodePreview(draft.id, data: file.data) }
        }
    }

    /// Previews being made (`decodePreview`), by attachment.
    @ObservationIgnored private var previewTasks: [UUID: Task<Void, Never>] = [:]

    private func decodePreview(_ id: UUID, data: Data) {
        guard previewTasks[id] == nil else { return }
        let scale = Self.displayScale
        previewTasks[id] = Task {
            let result = await Task.detached(priority: .userInitiated) {
                let preview = LocalSendImages.display(data, scale: scale)
                let thumb = await RaftImageCache.decode(data, maxPixel: 256)
                return (preview, thumb)
            }.value
            previewTasks[id] = nil
            guard let index = attachments.firstIndex(where: { $0.id == id }) else { return }
            attachments[index].thumbnail = result.1
            attachments[index].preview = result.0?.image
            attachments[index].pixelSize = result.0?.pixelSize
            attachments[index].previewDone = true
        }
    }

    /// An image's preview is not made yet: the send waits for it (`preparePreviews`) rather than
    /// decode it on the main thread as its row joins the stream (send-flow b6 #12).
    var needsPreviews: Bool {
        attachments.contains { $0.isImage && !$0.previewDone }
    }

    /// Makes (off the main thread) every image preview not made yet, and waits for them all.
    func preparePreviews() async {
        for item in attachments where item.isImage && !item.previewDone {
            decodePreview(item.id, data: item.data)
        }
        while let task = previewTasks.values.first {
            await task.value
        }
    }

    /// The screen's scale, for the previews' bitmaps.
    static var displayScale: CGFloat {
        let scale = UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.screen.scale }.first
            ?? UITraitCollection.current.displayScale
        return scale > 0 ? scale : 3
    }

    /// The files as the pending row shows them: each image's preview (made beforehand,
    /// `preparePreviews`; never decoded here) is put in `LocalSendImages` under its `local:` id.
    func localAttachments() -> [MessageAttachment] {
        attachments.map { item in
            var size: CGSize?
            if item.isImage, let preview = item.preview {
                LocalSendImages.shared.set(preview, for: item.localId)
                size = item.pixelSize ?? CGSize(width: preview.size.width * preview.scale, height: preview.size.height * preview.scale)
            }
            return MessageAttachment(
                id: item.localId,
                filename: item.filename,
                mimeType: item.mimeType,
                sizeBytes: Int64(item.data.count),
                width: size.map { Int($0.width.rounded()) },
                height: size.map { Int($0.height.rounded()) }
            )
        }
    }

    /// Once uploaded: the server's ids draw the same local images (`LocalSendImages.alias`).
    func aliasUploads() {
        for item in attachments {
            if case .uploaded(let id) = item.state { LocalSendImages.shared.alias(id, to: item.localId) }
        }
    }

    func retryUpload(_ id: UUID, channelId: String, api: RaftAPI, readOnly: Bool) {
        guard let index = attachments.firstIndex(where: { $0.id == id }) else { return }
        uploadTarget = (channelId, api)
        attachments[index].state = .uploading
        upload(id, channelId: channelId, api: api, readOnly: readOnly)
    }

    func remove(_ id: UUID) {
        attachments.removeAll { $0.id == id }
    }

    private func upload(_ id: UUID, channelId: String, api: RaftAPI, readOnly: Bool) {
        guard let draft = attachments.first(where: { $0.id == id }) else { return }
        guard !readOnly else {
            setState(id, .failed(StoreError.readOnly.errorDescription ?? ""))
            return
        }
        let file = UploadFile(filename: draft.filename, mimeType: draft.mimeType, data: draft.data)
        Task {
            do {
                let uploaded = try await api.uploadAttachments(channelId: channelId, files: [file])
                if let first = uploaded.first {
                    setState(id, .uploaded(first.id))
                } else {
                    setState(id, .failed(""))
                }
            } catch {
                setState(id, .failed(ErrorText.describe(error)))
            }
        }
    }

    private func setState(_ id: UUID, _ state: DraftAttachment.State) {
        guard let index = attachments.firstIndex(where: { $0.id == id }) else { return }
        attachments[index].state = state
    }

    /// Waits until no file is uploading (Send while uploading).
    func waitForUploads() async {
        while isUploading {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }
}

extension ComposerModel: PendingUploads {
    /// The sent draft's files, all up (its local images then draw the server's ids too), or why not.
    func finish(retryingFailed: Bool) async -> PendingUploadsResult {
        if retryingFailed, let uploadTarget {
            for item in attachments {
                guard case .failed = item.state else { continue }
                retryUpload(item.id, channelId: uploadTarget.channelId, api: uploadTarget.api, readOnly: false)
            }
        }
        await waitForUploads()
        if let failedUpload { return .failed(failedUpload) }
        aliasUploads()
        return .uploaded(uploadedIds)
    }
}

// MARK: Composer panel (§2.8)

/// The Join panel that stands in for the composer while a channel is previewed (§11 26): it
/// morphs into the collapsed composer once joined. A task page (42i) sets its own line ("Join
/// #x to work on this task"), or a line alone ("This channel is archived.", no button).
struct ComposerJoin {
    /// "#research".
    var channelName: String
    var isJoining = false
    var failed = false
    /// Replaces "You're previewing #name" (nil: that line).
    var message: String? = nil
    /// Replaces "Join channel" on the button (nil: that title).
    var buttonTitle: String? = nil
    /// False: the line alone, centred (nothing to join).
    var showsButton = true
    let join: () -> Void
}

struct ComposerPanel: View {
    enum Mode: Equatable {
        case channel(String)
        case directMessage(String)
        case thread
        /// A task's discussion (42): "Message this task", no As task.
        case task
    }

    let mode: Mode
    @Bindable var model: ComposerModel
    var focus: FocusState<Bool>.Binding
    @Environment(Workspace.self) private var workspace: Workspace?
    /// Picker rows for the current `@query` (empty: no picker).
    var candidates: [MentionCandidate] = []
    let send: () -> Void
    var pickPhotos: () -> Void = {}
    var takePhoto: () -> Void = {}
    var pickFiles: () -> Void = {}
    /// True while the photo picker, camera or file importer opened from + is on screen.
    var isPickingAttachment = false
    var retryUpload: (UUID) -> Void = { _ in }
    /// Set while the channel is previewed: the panel is the Join bar.
    var join: ComposerJoin?
    /// A tap on the quote's preview (§24.5): to the quoted message.
    var openQuote: () -> Void = {}
    /// The DM's agent will not answer now: a row over everything else in the panel.
    var reminder: DMAgentReminderBar?

    private var placeholder: String {
        switch mode {
        case .channel(let name): L10n.f("thread_composer_placeholder_channel", "Message #%1$@", name)
        case .directMessage(let name): L10n.f("thread_composer_placeholder_dm", "Message @%1$@", name)
        case .thread: L10n.t("thread_composer_placeholder_reply", "Reply in thread")
        case .task: L10n.t("ios_task_composer_ph", "Message this task")
        }
    }

    /// Collapsed: a 48pt glass capsule with +, the placeholder and a 32pt send (§2.8, XIN 5393).
    /// Expanded: the panel with tray, field and tool row (concentric with the keyboard down, r26 up).
    @State private var expanded = false
    /// An attachment was picked from + while writing: focus comes back once the picker closes.
    @State private var refocusAfterPick = false
    /// The field's height on one line, measured (`oneLineProbe`).
    @State private var oneLineHeight: CGFloat?
    /// The field's and the tray's (with its padding) heights as laid out before a send: kept while
    /// sent, as the collapse lays them out at once at their ends (`sentOut`).
    @State private var fieldHeight: CGFloat = 0
    @State private var trayHeight: CGFloat = 0
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Expanded while focused, or while a draft (text or files) is waiting.
    /// While a picker opened from the expanded panel is up, stay expanded (focus returns after it).
    private var wantsExpanded: Bool {
        focus.wrappedValue || model.hasDraft || (isPickingAttachment && refocusAfterPick)
    }

    var body: some View {
        GlassEffectContainer {
            panel
        }
        .onAppear {
            expanded = wantsExpanded
            #if DEBUG
            // Gallery 15 shows the expanded panel without a draft (spec still, no keyboard).
            if PreviewGallery.screen == "15" { expanded = true }
            #endif
        }
        .onChange(of: wantsExpanded) { _, target in setExpanded(target) }
        .onChange(of: isPickingAttachment) { _, picking in
            guard !picking, refocusAfterPick else { return }
            refocusAfterPick = false
            // Let the picker finish sliding away before the keyboard comes back.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                focus.wrappedValue = true
            }
        }
        .animation(.raftSend, value: model.attachments.count)
        .animation(.raftSend, value: model.quote)
        .animation(.raftSend, value: reminder?.reminder.spokenKey)
    }

    private func setExpanded(_ target: Bool) {
        guard target != expanded else { return }
        let animation: Animation = reduceMotion
            ? .easeInOut(duration: 0.2)
            : (target ? .spring(response: 0.35, dampingFraction: 0.86) : .raftSend)
        withAnimation(animation) { expanded = target }
    }

    /// Starts the morph on the tap itself, together with the keyboard (the focus change
    /// lands ~0.3 s later). If focus never arrives, fall back to the collapsed capsule.
    private func expandFromTap() {
        guard !expanded else { return }
        focus.wrappedValue = true
        setExpanded(true)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            if !wantsExpanded { setExpanded(false) }
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let join {
                joinContent(join)
                    .transition(.opacity.animation(.easeOut(duration: 0.15)))
            } else {
                if let reminder {
                    reminder.transition(.opacity)
                }
                if expanded, let quote = model.quote, !model.sent {
                    // §24.5 (137): over the text, a hairline under it.
                    VStack(spacing: 0) {
                        ComposerQuoteBar(quote: quote, open: openQuote, remove: {
                            withAnimation(.raftSend) { model.quote = nil }
                        })
                        .padding(EdgeInsets(top: 8, leading: 16, bottom: 6, trailing: 4))
                        Rectangle().fill(Color.raftHairline).frame(height: 0.5)
                            .padding(.horizontal, 16)
                    }
                    .transition(.opacity)
                }
                let tray = expanded && !model.attachments.isEmpty
                if tray {
                    // Full panel width: the tray's own content margins inset the thumbnails to
                    // the field's text (16), so they scroll out to the panel's edge.
                    AttachmentTray(model: model, retry: retryUpload)
                        .padding(EdgeInsets(top: 10, leading: 0, bottom: 8, trailing: 0))
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            if !model.sent { trayHeight = height }
                        }
                        // Sent: stays in place and closes (its height to 0, on S) and fades with
                        // the field's text (`SentFade`), so every frame of the collapse is drawn
                        // from one clock (send-flow b7 r2). Removed (a transition), it was gone
                        // while the panel still stood at its full height, or left behind.
                        .sentFade(sentProgress, sent: model.sent, out: sentOut)
                        .frame(height: model.sent ? 0 : nil, alignment: .top)
                        .clipped()
                        // Emptied by hand: gone at once, never fading over the field (b6 #5).
                        .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(ComposerModel.hidesSentText)))
                }
                // +, field, As task and send are always laid out together against the panel's
                // current width, so in every frame of the morph (and if focus lands before
                // `expanded` flips) + and send hug the edges; nothing is left behind fading.
                ComposerLayout(expanded: expanded, topInset: tray && !model.sent ? 0 : 10) {
                    attachMenu
                    field
                    asTaskToggle
                    sendButton(size: expanded ? 36 : 32)
                }
                // After a join the bar's content fades in as it settles into the capsule.
                .transition(.asymmetric(
                    insertion: .opacity.animation(.easeOut(duration: 0.2).delay(reduceMotion ? 0 : 0.12)),
                    removal: .opacity.animation(.easeOut(duration: 0.15))
                ))
            }
        }
        .padding(joinPadding)
        .frame(minHeight: 48)
        .contentShape(ComposerGlass.shape(focused: focus.wrappedValue || tallJoin))
        // The Join bar is drawn solid (the Reduce Transparency look): the system glass's own
        // drop shadow showed as a grey shadow under it (Colo). Joining crossfades to the glass
        // composer instead of morphing.
        .modifier(ComposerGlass(focused: focus.wrappedValue || tallJoin, namespace: glass, reduceTransparency: reduceTransparency || join != nil, dark: scheme == .dark))
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { model.top = $0 }
        .onAppear { workspace?.registerComposer(model) }
        .onDisappear { workspace?.unregisterComposer(model) }
        .onChange(of: ObjectIdentifier(model)) { _, _ in
            workspace?.registerComposer(model)
        }
    }

    /// Accessibility sizes: the Join bar takes two rows (text over a full-width button), r26.
    private var tallJoin: Bool { join != nil && typeSize.isAccessibilitySize }

    private var joinPadding: EdgeInsets {
        guard let join else { return EdgeInsets() }
        return tallJoin
            ? EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
            : EdgeInsets(top: 0, leading: 18, bottom: 0, trailing: join.showsButton ? 6 : 18)
    }

    /// 26 (XIN 5464): one row the size of the collapsed composer: "You're previewing #name" (or
    /// the failure line) and the 36pt pink Join channel. Accessibility sizes: two rows.
    @ViewBuilder private func joinContent(_ join: ComposerJoin) -> some View {
        if !join.showsButton {
            // A line alone (a task's archived channel or older task, 42i): centred, two lines at most.
            joinMessage(join)
                .lineLimit(tallJoin ? nil : 2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: tallJoin ? nil : 48)
                .padding(.vertical, tallJoin ? 2 : 6)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("composer-readonly-line")
        } else if tallJoin {
            VStack(spacing: 10) {
                joinMessage(join)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
                joinButton(join, height: 44, fullWidth: true)
            }
        } else {
            // Never cut in the middle ("You're pr…#chit-chat"): the whole sentence, else only the
            // channel name (the title already says Preview), else just the button, centred.
            ViewThatFits(in: .horizontal) {
                joinRow(join) { joinMessage(join) }
                if !join.failed {
                    joinRow(join) {
                        Text(verbatim: join.channelName)
                            .raftFont(.footnote)
                            .foregroundStyle(Color.raftTextSecondary)
                    }
                }
                joinButton(join, height: 36, fullWidth: false)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    // Centred in the capsule: undo the row's uneven 18 / 6 padding.
                    .offset(x: -6)
            }
            .frame(minHeight: 48)
        }
    }

    /// One row: the text (never truncated: `fixedSize`, so `ViewThatFits` moves to the next
    /// tier instead) and the button.
    private func joinRow<Message: View>(_ join: ComposerJoin, @ViewBuilder message: () -> Message) -> some View {
        HStack(spacing: 10) {
            message()
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 8)
            joinButton(join, height: 36, fullWidth: false)
        }
    }

    @ViewBuilder private func joinMessage(_ join: ComposerJoin) -> some View {
        if join.failed {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 13))
                    .accessibilityHidden(true)
                Text(L10n.t("ios_join_failed", "Couldn’t join. Try again."))
                    .font(.custom(RaftFont.semibold, size: 13, relativeTo: .footnote))
            }
            .foregroundStyle(Color.raftDanger)
        } else {
            Text(join.message ?? L10n.f("ios_join_previewing", "You’re previewing %1$@", join.channelName))
                .raftFont(.footnote)
                .foregroundStyle(Color.raftTextSecondary)
        }
    }

    /// The pink capsule: measures `height` (no system glass padding); loading swaps the label for
    /// a spinner and keeps the width.
    private func joinButton(_ join: ComposerJoin, height: CGFloat, fullWidth: Bool) -> some View {
        Button(action: join.join) {
            Text(join.buttonTitle ?? L10n.t("thread_action_join_channel", "Join channel"))
                .font(.custom(RaftFont.semibold, size: 15, relativeTo: .subheadline))
                .foregroundStyle(Color.raftInk)
                .fixedSize()
                .opacity(join.isJoining ? 0 : 1)
                .overlay { if join.isJoining { ProgressView().tint(.raftInk) } }
                .padding(.horizontal, 16)
                .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: height)
        }
        .buttonStyle(PinkPillButtonStyle())
        .allowsHitTesting(!join.isJoining)
        .accessibilityLabel(Text(join.buttonTitle ?? L10n.t("thread_action_join_channel", "Join channel")))
        .accessibilityHint(Text(L10n.f("ios_join_hint", "Join %1$@ to send messages", join.channelName)))
        .accessibilityValue(join.isJoining ? Text(L10n.t("ios_join_loading", "Joining")) : Text(verbatim: ""))
        .accessibilityIdentifier("join-channel")
    }

    private var field: some View {
        // The typed text follows Dynamic Type uncapped; the placeholder stops at XXXL and stays
        // on one line (大字号补充 B.4), so it is drawn over an empty prompt rather than as one.
        TextField(text: typedText, prompt: Text(verbatim: ""), axis: .vertical) {
            Text(verbatim: placeholder)
        }
        .font(RaftFont.body.font)
        .foregroundStyle(Color.raftTextPrimary)
        .lineLimit(expanded ? 1...5 : 1...1)
        // Sent: the text fades out as the panel collapses, on the collapse's own clock
        // (`SentFade`): never an empty panel at its full height, never text in a closed one
        // (send-flow b6 #13, b7 r2).
        .sentFade(sentProgress, sent: model.sent, out: sentOut)
        // Empty and expanded: one line's height (`oneLineProbe`), so a send's emptied field is
        // one line in the send's own transaction and the panel collapses on its S spring. The
        // text view's height followed a programmatic clear ~0.1s later, and the panel snapped.
        .frame(height: expanded && model.showsEmpty ? oneLineHeight : nil, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if !model.sent { fieldHeight = height }
        }
        // Sent, the fading text is cut at the closing field, never drawn over the tool row.
        .clipShape(SentClip(clips: model.sent))
        .background(alignment: .top) { oneLineProbe }
        .overlay(alignment: .leading) {
            // Always there (shown while empty): inserted by the send, it would join at the
            // collapse's end value, drawn in full over the text still fading.
            Text(verbatim: placeholder)
                .font(RaftFont.body.font)
                .foregroundStyle(Color.raftTextTertiary)
                .lineLimit(1)
                .truncationMode(.tail)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                // Sent: in once the text has gone (`SentFade`).
                .sentFade(sentProgress, sent: model.sent, incoming: true, idle: model.text.isEmpty ? 1 : 0, out: sentOut)
                // Typing: gone with the first letter, back with the last deleted (`typedText`
                // animates the field's height, not this).
                .transaction(value: model.text) { transaction in
                    if !model.sent { transaction.animation = nil }
                }
        }
        .focused(focus)
        .padding(.top, expanded ? 2 : 0)
        .padding(.bottom, expanded ? 6 : 0)
        // Collapsed: the whole placeholder area (full capsule height) focuses and expands.
        .frame(minHeight: expanded ? nil : 48)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { if join == nil { expandFromTap() } })
        .onKeyPress(.upArrow) { moveHighlight(-1) }
        .onKeyPress(.downArrow) { moveHighlight(1) }
        .onKeyPress(.return) {
            guard !candidates.isEmpty else { return .ignored }
            model.pick(candidates[min(model.highlightedMention, candidates.count - 1)])
            return .handled
        }
        .accessibilityHint(expanded ? Text(verbatim: "") : Text(L10n.t("ios_composer_hint", "Double-tap to write a message")))
        .accessibilityIdentifier("composer-field")
    }

    /// The field's text, typed: a change that wraps onto another line (or back) grows the field,
    /// the panel and the bar, and the list resting on the composer with them, on one short
    /// curve, as the send's collapse does. Unanimated, the list stepped 22pt in one frame on the
    /// second line (build 9 review g, build 8 #all too).
    private var typedText: Binding<String> {
        Binding(
            get: { model.text },
            set: { text in
                guard text != model.text else { return }
                withAnimation(reduceMotion ? nil : Self.lineAnimation) { model.text = text }
            }
        )
    }

    static let lineAnimation: Animation = .smooth(duration: 0.2)

    /// An empty field like `field`, hidden: its height is one line's (`oneLineHeight`).
    private var oneLineProbe: some View {
        TextField(text: .constant(""), prompt: Text(verbatim: ""), axis: .vertical) { EmptyView() }
            .font(RaftFont.body.font)
            .lineLimit(1...5)
            .fixedSize(horizontal: false, vertical: true)
            .hidden()
            .disabled(true)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { oneLineHeight = $0 }
    }

    private func moveHighlight(_ delta: Int) -> KeyPress.Result {
        guard !candidates.isEmpty else { return .ignored }
        model.highlightedMention = (model.highlightedMention + delta + candidates.count) % candidates.count
        return .handled
    }

    /// "As task" (channels only): shown in the expanded tool row, left of send.
    @ViewBuilder private var asTaskToggle: some View {
        if case .channel = mode {
            Button {
                model.asTask.toggle()
            } label: {
                HStack(spacing: 7) {
                    RaftCheckbox(isOn: model.asTask)
                    Text(L10n.t("thread_composer_as_task", "As task"))
                        .font(.custom(RaftFont.semibold, size: 14, relativeTo: .subheadline))
                        .foregroundStyle(Color.raftTextPrimary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(expanded ? 1 : 0)
            .allowsHitTesting(expanded)
            .accessibilityHidden(!expanded)
            .accessibilityAddTraits(model.asTask ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("as-task")
        } else {
            Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
        }
    }

    /// + (XIN 5390): one system menu for Photo library / Camera / File. Opening it keeps the
    /// keyboard; once the picker closes, focus returns to the field if it was being written in.
    private var attachMenu: some View {
        Menu {
            Button {
                startPick(pickPhotos)
            } label: {
                Label(L10n.t("ios_attach_photo", "Photo library"), systemImage: "photo")
            }
            if mode != .thread {
                Button {
                    startPick(takePhoto)
                } label: {
                    Label(L10n.t("ios_attach_camera", "Camera"), systemImage: "camera")
                }
                .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
            }
            Button {
                startPick(pickFiles)
            } label: {
                Label(L10n.t("ios_attach_menu_file", "File"), systemImage: "paperclip")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.raftTextPrimary)
                .frame(width: 32, height: 32)
                .background(Color.raftTextPrimary.opacity(0.06), in: Circle())
                // 44×44 hit area around the 32pt circle.
                .contentShape(Rectangle().inset(by: -6))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuOrder(.fixed)
        .menuIndicator(.hidden)
        .accessibilityLabel(Text(L10n.t("ios_attach_menu", "Add attachment")))
        .accessibilityHint(Text(L10n.t("ios_attach_menu_hint", "Opens attachment options")))
        .accessibilityIdentifier("composer-attach")
    }

    private func startPick(_ open: () -> Void) {
        // From the collapsed capsule the keyboard stays down; the new attachment expands the panel.
        refocusAfterPick = focus.wrappedValue
        open()
    }

    /// 36pt in the tool row, 32pt in the collapsed capsule (same styles).
    @ViewBuilder private func sendButton(size: CGFloat) -> some View {
        let glyph: CGFloat = size >= 36 ? 17 : 15
        let label = size - 12
        // Sent: the pink button stays laid out (it moves with the tool row) and fades with the
        // text while the grey one fades in under it (`SentFade`). Swapped by a transition, the
        // pink one faded where it stood, under the collapsing panel (a ghost, b7 r2).
        if model.canSend || model.sent {
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: glyph, weight: .bold))
                    .foregroundStyle(Color.raftInk)
                    .frame(width: label, height: label)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .tint(.raftPink)
            .allowsHitTesting(!model.sent)
            .sentFade(sentProgress, sent: model.sent, out: sentOut)
            .background {
                // Always there under it (drawn while sent): inserted by the send, it would join
                // at the collapse's end value.
                disabledSendButton(glyph: glyph, label: label)
                    .sentFade(sentProgress, sent: model.sent, incoming: true, idle: 0, out: sentOut)
                    .accessibilityHidden(true)
            }
            .accessibilityLabel(Text(L10n.t("ios_send", "Send")))
            .accessibilityIdentifier("send-button")
            .transition(.opacity)
        } else {
            disabledSendButton(glyph: glyph, label: label)
                .accessibilityLabel(Text(L10n.t("ios_send", "Send")))
                .accessibilityIdentifier("send-button")
                .transition(.opacity)
        }
    }

    private func disabledSendButton(glyph: CGFloat, label: CGFloat) -> some View {
        Button {} label: {
            Image(systemName: "arrow.up")
                .font(.system(size: glyph, weight: .bold))
                .foregroundStyle(Color.raftTextDisabled)
                .frame(width: label, height: label)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .disabled(true)
    }

    /// The sent draft's collapse, 0 → 1 on S in the send's transaction (`SentFade`).
    private var sentProgress: Double { model.sent ? 1 : 0 }

    /// Where a send's text is gone (`SentFade.outEnd(collapse:)`): from the panel's height above
    /// its end, as laid out before the send (the tray, less the 10pt inset the field gets back,
    /// and the field's lines beyond one).
    private var sentOut: Double {
        let tray = expanded && !model.attachments.isEmpty ? max(0, trayHeight - 10) : 0
        let lines = max(0, fieldHeight - (oneLineHeight ?? fieldHeight))
        return SentFade.outEnd(collapse: tray + lines)
    }
}

/// A sent draft clears on its collapse's own clock. `model.sent` flips in the send's S
/// transaction, so `progress` (0 → 1) runs on the very curve the panel closes on: the text,
/// tray and pink send fade out over its first `outEnd`, the placeholder and grey send fade in
/// after. Each frame draws both from the same instant, whatever frame the transaction's first
/// lands on. Before, a 25ms delay hid the text on the collapse's first or second frame, where S
/// (slow to start) had closed 5-15% of the panel: one or two frames of an empty panel at nearly
/// its full height (send-flow b7 r2, #all 17.659, Duo 20.616).
///
/// The panel's height runs on that same curve, so at `progress` it still stands
/// (1 − progress) · collapse above its end. The text is gone once that is at most `emptyRest`
/// (`outEnd(collapse:)`), never at a fixed third of the way: an image's tray and caption
/// (~125pt) were empty at a third with ~80pt still to close, 2 frames of an empty panel ~45pt
/// taller than its end on the Pro Max (send-flow b7 r3 #7); a line or two of text (≤ 30pt)
/// keeps the third.
enum SentFade {
    static let outEnd = 0.35
    static let inStart = 0.35
    static let inEnd = 0.7
    /// The most of the collapse (pt) left to close once the panel is drawn empty.
    static let emptyRest: CGFloat = 20

    /// Where the text is gone for a collapse of `collapse` pt (its panel's height above its end).
    static func outEnd(collapse: CGFloat) -> Double {
        guard collapse > 0 else { return outEnd }
        return min(0.9, max(outEnd, 1 - Double(emptyRest / collapse)))
    }

    /// `idle`: the opacity while not sent. `out`: where the text is gone (`outEnd(collapse:)`);
    /// the placeholder and grey send come in after it, over the same share of what is left.
    static func opacity(_ progress: Double, sent: Bool, incoming: Bool, idle: Double = 1, out: Double = outEnd) -> Double {
        guard sent else { return idle }
        if incoming {
            let span = (1 - out) * (inEnd - inStart) / (1 - outEnd)
            return min(1, max(0, (progress - out) / span))
        }
        return min(1, max(0, 1 - progress / out))
    }
}

private struct SentFadeModifier: ViewModifier, Animatable {
    nonisolated var progress: Double
    let sent: Bool
    let incoming: Bool
    let idle: Double
    let out: Double

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.opacity(SentFade.opacity(progress, sent: sent, incoming: incoming, idle: idle, out: out))
    }
}

private extension View {
    func sentFade(_ progress: Double, sent: Bool, incoming: Bool = false, idle: Double = 1, out: Double = SentFade.outEnd) -> some View {
        modifier(SentFadeModifier(progress: progress, sent: sent, incoming: incoming, idle: idle, out: out))
    }
}

/// Clips to the view's (animated) bounds while `clips`, else draws freely. Not animatable: it
/// switches in the send's transaction.
private struct SentClip: Shape {
    var clips: Bool
    var animatableData: EmptyAnimatableData {
        get { EmptyAnimatableData() }
        set {}
    }

    func path(in rect: CGRect) -> Path {
        Path(clips ? rect : rect.insetBy(dx: -2000, dy: -2000))
    }
}

/// The composer's controls: [+, field, As task, send].
/// Collapsed (48pt capsule): + 8pt from the left, send (32) 8pt from the right, both centred,
/// the field between them (48 … width − 48); As task is hidden.
/// Expanded: insets top 10 (0 under the tray) / leading 16 / trailing 10 / bottom 8; the field on
/// top, then a 36pt tool row: + 10pt from the left, send (36) 10pt from the right, As task 10pt
/// before send. One layout for both, so a change of `expanded` moves the same views (no
/// fading copies) and every frame is placed against the panel's current width.
private struct ComposerLayout: Layout {
    var expanded: Bool
    var topInset: CGFloat

    private static let rowHeight: CGFloat = 36

    private func fieldWidth(_ width: CGFloat) -> CGFloat {
        max(0, expanded ? width - 26 : width - 96)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        guard subviews.count > 1 else { return CGSize(width: width, height: 48) }
        let field = subviews[1].sizeThatFits(ProposedViewSize(width: fieldWidth(width), height: nil))
        let height = expanded
            ? topInset + field.height + Self.rowHeight + 8
            : max(48, field.height)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 4 else { return }
        let plus = subviews[0], field = subviews[1], asTask = subviews[2], send = subviews[3]
        let fieldProposal = ProposedViewSize(width: fieldWidth(bounds.width), height: nil)
        let sendSize = send.sizeThatFits(.unspecified)
        if expanded {
            field.place(at: CGPoint(x: bounds.minX + 16, y: bounds.minY + topInset), proposal: fieldProposal)
            let rowMid = bounds.maxY - 8 - Self.rowHeight / 2
            plus.place(at: CGPoint(x: bounds.minX + 10, y: rowMid), anchor: .leading, proposal: .unspecified)
            send.place(at: CGPoint(x: bounds.maxX - 10, y: rowMid), anchor: .trailing, proposal: .unspecified)
            asTask.place(at: CGPoint(x: bounds.maxX - 10 - sendSize.width - 10, y: rowMid), anchor: .trailing, proposal: .unspecified)
        } else {
            field.place(at: CGPoint(x: bounds.minX + 48, y: bounds.midY), anchor: .leading,
                        proposal: ProposedViewSize(width: fieldProposal.width, height: bounds.height))
            plus.place(at: CGPoint(x: bounds.minX + 8, y: bounds.midY), anchor: .leading, proposal: .unspecified)
            send.place(at: CGPoint(x: bounds.maxX - 8, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
            // Hidden (opacity 0) until expanded; parked where it appears in the tool row.
            asTask.place(at: CGPoint(x: bounds.maxX - 8 - sendSize.width - 10, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
        }
    }
}

/// One glass shape for the capsule, the expanded panel and the Join bar.
/// Keyboard down: concentric with the display corners (the bar sits 38pt from the screen's
/// left, right and bottom edges; on a 62pt-corner screen that resolves to 24, the 48pt
/// capsule's half height). Keyboard up: the r26 panel.
private struct ComposerGlass: ViewModifier {
    let focused: Bool
    let namespace: Namespace.ID
    let reduceTransparency: Bool
    let dark: Bool

    /// Keyboard down: concentric with the display, never less than 24 (the 48pt bar's half
    /// height, i.e. a capsule). Where the display's shape can't be resolved (e.g. iPhone Duo)
    /// `.concentric` alone comes out square; the minimum makes that case the capsule.
    static func shape(focused: Bool) -> ConcentricRectangle {
        ConcentricRectangle(corners: focused ? .fixed(focusedRadius) : .concentric(minimum: .fixed(24)), isUniform: true)
    }

    /// The panel's corners over the keyboard.
    static let focusedRadius: CGFloat = 26

    func body(content: Content) -> some View {
        let shape = Self.shape(focused: focused)
        if reduceTransparency {
            content
                .background(dark ? Color(hex: 0x2C2C29) : Color.raftCard, in: shape)
                .overlay(shape.stroke(dark ? Color.white.opacity(0.12) : Color.raftInk.opacity(0.12), lineWidth: 0.5))
        } else {
            // The glass alone left messages behind it readable, colliding with the placeholder;
            // the thin material under it blurs them to light and dark only, as the title capsule
            // (`GlassTitle`) does.
            content
                .background(.ultraThinMaterial, in: shape)
                .glassEffect(.regular.interactive(), in: shape)
                .glassEffectID("composer", in: namespace)
        }
    }
}

// MARK: Composer bar insets (§2.8)

extension View {
    /// Keyboard down: 38pt from the screen's left, right and bottom edges (whatever the
    /// device's bottom safe area), so the concentric glass shares the display's corner centre.
    /// Keyboard up: 10pt sides, 8pt above the keyboard. Driven by the keyboard's notification,
    /// on its own animation (`KeyboardPresence`), so the change rides the keyboard's move.
    ///
    /// The page holding the bar ignores the container's bottom safe area
    /// (`composerPageBottom()`), so the bar is measured from the screen's bottom edge, or from the
    /// keyboard's top while it is up.
    func composerBarInsets(focused: Bool) -> some View {
        modifier(ComposerBarInsets(focused: focused))
    }

    /// For the scroll view carrying the composer as its bottom bar: lays it out against the
    /// screen's bottom edge (and the keyboard), not the container's bottom safe area. That safe
    /// area still holds the tab bar for the first frames of a push from a tab's root (the pushed
    /// page hides the bar only once it is in), so a bottom-anchored list placed in that first
    /// layout landed 49pt too high and jumped down when the bar went. The home indicator is
    /// added back by `composerBarInsets`, from the window, which never changes in a push.
    func composerPageBottom() -> some View {
        ignoresSafeArea(.container, edges: .bottom)
    }
}

struct ComposerBarInsets: ViewModifier {
    let focused: Bool
    static let screenInset: CGFloat = 38
    static let keyboardGap: CGFloat = 8
    static let keyboardSides: CGFloat = 10

    /// The window's bottom safe area (home indicator), without the keyboard.
    private var bottomSafeArea: CGFloat {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene?.keyWindow?.safeAreaInsets.bottom ?? 0
    }

    func body(content: Content) -> some View {
        let keyboardUp = KeyboardPresence.shared.up
        let hardwareKeyboard = GCKeyboard.coalesced != nil
        content
            .padding(.horizontal, Self.sides(focused: focused, keyboardUp: keyboardUp, hardwareKeyboard: hardwareKeyboard))
            .padding(.bottom, Self.bottom(focused: focused, keyboardUp: keyboardUp, hardwareKeyboard: hardwareKeyboard, bottomSafeArea: bottomSafeArea))
            .background(alignment: .bottom) {
                // Over the keyboard, the band between the composer and the keyboard is the
                // page's canvas, as under a channel resting on its end: the list runs on under
                // the composer, and rows below it (a list not on its end: the task page, a DM
                // scrolled up) showed through the 8pt band and the keyboard's glass (build 9
                // review e/g). From behind the panel's rounded bottom corners (rows peeked
                // through them too) to well under the keyboard, moving with the bar.
                if keyboardUp {
                    Color.raftCanvas
                        .frame(height: ComposerGlass.focusedRadius + Self.keyboardGap + Self.underKeyboard)
                        .offset(y: Self.underKeyboard)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    /// How far the canvas under the bar runs on under the keyboard.
    static let underKeyboard: CGFloat = 480

    /// From the screen's bottom edge (keyboard down) or the keyboard's top (up). By the keyboard,
    /// not by focus: a tap close drops the focus before the keyboard's notification (by focus,
    /// the bar popped up 30pt before the keyboard moved), and the focus lands before an open's
    /// (a 4pt step, XIN 5902 B).
    ///
    /// Focused with a hardware keyboard (no software keyboard): 8 above the home indicator.
    static func bottom(focused: Bool, keyboardUp: Bool, hardwareKeyboard: Bool, bottomSafeArea: CGFloat) -> CGFloat {
        if keyboardUp { return keyboardGap }
        return focused && hardwareKeyboard ? keyboardGap + bottomSafeArea : screenInset
    }

    /// 10pt over the keyboard (or focused with a hardware keyboard), the screen inset at rest.
    static func sides(focused: Bool, keyboardUp: Bool, hardwareKeyboard: Bool) -> CGFloat {
        keyboardUp || (focused && hardwareKeyboard) ? keyboardSides : screenInset
    }
}

// MARK: Attachment tray (§3-13)

struct AttachmentTray: View {
    @Bindable var model: ComposerModel
    let retry: (UUID) -> Void
    @Environment(\.colorScheme) private var scheme

    /// The composer field's text inset (`ComposerLayout`, expanded): the first thumbnail lines up
    /// with the text under it.
    static let textInset: CGFloat = 16

    /// §13 (Colo, XIN 5820): leading-aligned, one image too. A horizontal scroll view centres
    /// content narrower than itself, so the content is aligned to the leading edge
    /// (`.alignment` anchor) and the view itself fills the width from the leading edge. The 8pt
    /// above and the trailing margin leave room for the ✕, which overhangs its tile by 6pt
    /// (the scroll view clips at its bounds).
    var body: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(model.attachments) { item in
                        tile(item)
                    }
                }
                .padding(.top, 8)
            }
            .scrollIndicators(.hidden)
            .contentMargins(.horizontal, Self.textInset, for: .scrollContent)
            .defaultScrollAnchor(.leading, for: .alignment)
            .frame(maxWidth: .infinity, alignment: .leading)
            if model.isUploading {
                ProgressView().controlSize(.mini).tint(.raftInk)
                    .padding(.trailing, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 10)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.raftHairline).frame(height: 0.5)
                .padding(.horizontal, 10)
        }
    }

    @ViewBuilder private func tile(_ item: ComposerModel.DraftAttachment) -> some View {
        Group {
            if item.isImage, let thumbnail = item.thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 64, height: 64)
                    .clipShape(.rect(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.raftInk.opacity(0.2), lineWidth: 0.5))
                    .opacity(item.state == .uploading ? 0.8 : 1)
            } else {
                fileBlock(item)
            }
        }
        .overlay {
            if case .failed = item.state, item.isImage, item.thumbnail != nil {
                Button {
                    retry(item.id)
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "exclamationmark.circle").font(.system(size: 18, weight: .semibold))
                        // The short word fits a 64pt tile; the full "Upload failed" is the label.
                        Text(L10n.t("ios_composer_upload_failed_short", "Failed"))
                            .font(.custom(RaftFont.semibold, size: 11, relativeTo: .caption2))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                    }
                    .padding(.horizontal, 4)
                    .foregroundStyle(Color(uiColor: .systemRed))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // The thumbnail stays visible under a scrim: white 72% (black 55% in dark).
                    .background(scheme == .dark ? Color.black.opacity(0.55) : Color.white.opacity(0.72), in: .rect(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(L10n.t("thread_composer_attachment_upload_failed", "Upload failed")))
                .accessibilityHint(Text(L10n.t("ios_composer_retry_upload_hint", "Retries the upload")))
            } else if item.state == .uploading, item.isImage, item.thumbnail != nil {
                ProgressView().controlSize(.small).tint(.raftInk)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button {
                model.remove(item.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Color(red: 40 / 255, green: 38 / 255, blue: 36 / 255, opacity: 0.82), in: Circle())
                    .overlay(Circle().strokeBorder(.white, lineWidth: RaftLine.ink))
                    .contentShape(Rectangle().inset(by: -12))
            }
            .buttonStyle(.plain)
            .offset(x: 6, y: -6)
            .accessibilityLabel(Text(L10n.f("ios_remove_attachment", "Remove %1$@", item.filename)))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: item.filename))
    }

    /// Non-image draft: tile + name + size. A failed upload swaps the size for a red
    /// "Upload failed" line and the whole block becomes the retry button.
    @ViewBuilder private func fileBlock(_ item: ComposerModel.DraftAttachment) -> some View {
        let failed: Bool = {
            if case .failed = item.state { return true }
            return false
        }()
        let block = HStack(spacing: 8) {
            FileTypeTile(filename: item.filename, mimeType: item.mimeType, small: true)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: item.filename)
                    .font(.custom(RaftFont.semibold, size: 13, relativeTo: .footnote))
                    .foregroundStyle(Color.raftTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if failed {
                    HStack(spacing: 3) {
                        Image(systemName: "exclamationmark.circle").font(.system(size: 11, weight: .semibold))
                        Text(L10n.t("thread_composer_attachment_upload_failed", "Upload failed"))
                            .font(.custom(RaftFont.semibold, size: 12, relativeTo: .caption))
                            .lineLimit(1)
                    }
                    .foregroundStyle(Color.raftDanger)
                } else {
                    Text(verbatim: RaftFormat.bytes(Int64(item.data.count)))
                        .raftFont(.monoCaption)
                        .foregroundStyle(Color.raftTextTertiary)
                }
            }
            .frame(maxWidth: 140, alignment: .leading)
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .frame(height: 52)
        .background(TrayFill(), in: .rect(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(failed ? Color.raftDanger.opacity(0.5) : Color.raftInk.opacity(0.16), lineWidth: failed ? 1 : 0.5)
        )
        if failed {
            Button {
                retry(item.id)
            } label: {
                block
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text(L10n.t("thread_send_failure_retry", "Retry")))
        } else {
            block
        }
    }
}

private struct TrayFill: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        environment.colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.7)
    }
}

// MARK: Mention picker (§2.9)

struct MentionPicker: View {
    let query: String
    let candidates: [MentionCandidate]
    let highlighted: Int
    let pick: (MentionCandidate) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: query.isEmpty ? L10n.t("ios_mention_members", "Members") : L10n.f("ios_mention_members_matching", "Members matching “%1$@”", query))
                .font(.custom(RaftFont.semibold, size: 12, relativeTo: .caption))
                .foregroundStyle(Color.raftTextTertiary)
                .padding(EdgeInsets(top: 4, leading: 10, bottom: 6, trailing: 10))
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                Button {
                    pick(candidate)
                } label: {
                    row(candidate, selected: index == highlighted)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("mention-\(candidate.handle)")
            }
        }
        .padding(8)
        .raftGlass(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func row(_ candidate: MentionCandidate, selected: Bool) -> some View {
        HStack(spacing: 10) {
            AvatarView(persona: candidate.persona, size: .sm, showsPresence: candidate.isAgent, ringColor: .raftCard)
            highlightedName(candidate.name)
                .lineLimit(1)
            Text(verbatim: "@\(candidate.handle)")
                .raftFont(.monoCaption)
                .foregroundStyle(Color.raftTextTertiary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if candidate.isAgent {
                Text(L10n.t("composer_mention_actor_agent", "Agent"))
                    .raftFont(.monoSmall)
                    .foregroundStyle(Color.raftTextSecondary)
                    .padding(.horizontal, 5)
                    .frame(height: 16)
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.raftDivider, lineWidth: 1))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 48)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.raftHighlight)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.raftHighlightStroke, lineWidth: 1))
            }
        }
        .contentShape(.rect(cornerRadius: 14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [candidate.name, candidate.isAgent ? L10n.t("member_label_agent", "Agent") : nil, "@\(candidate.handle)"].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(.isButton)
    }

    /// The name with the typed prefix in Bold.
    private func highlightedName(_ name: String) -> Text {
        let base = Font.custom(RaftFont.medium, size: 16, relativeTo: .body)
        let strong = Font.custom(RaftFont.bold, size: 16, relativeTo: .body)
        guard !query.isEmpty, let range = name.range(of: query, options: [.caseInsensitive, .anchored]) ?? name.range(of: " " + query, options: .caseInsensitive).map({ name.index(after: $0.lowerBound)..<$0.upperBound }) else {
            return Text(verbatim: name).font(base).foregroundStyle(Color.raftTextPrimary)
        }
        return Text(verbatim: String(name[..<range.lowerBound])).font(base).foregroundStyle(Color.raftTextPrimary)
            + Text(verbatim: String(name[range])).font(strong).foregroundStyle(Color.raftTextPrimary)
            + Text(verbatim: String(name[range.upperBound...])).font(base).foregroundStyle(Color.raftTextPrimary)
    }
}

// MARK: Pickers

/// The camera (`UIImagePickerController`).
struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

enum AttachmentImport {
    /// Photos picked in `PhotosPicker`, read as files.
    static func load(_ items: [PhotosPickerItem]) async -> [UploadFile] {
        var files: [UploadFile] = []
        for (index, item) in items.enumerated() {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            let type = item.supportedContentTypes.first { $0.conforms(to: .image) } ?? .jpeg
            let ext = type.preferredFilenameExtension ?? "jpg"
            let mime = type.preferredMIMEType ?? "image/jpeg"
            files.append(UploadFile(filename: "IMG_\(Int(Date().timeIntervalSince1970))_\(index + 1).\(ext)", mimeType: mime, data: data))
        }
        return files
    }

    /// Files from `.fileImporter` (security-scoped).
    static func load(_ urls: [URL]) -> [UploadFile] {
        urls.compactMap { url in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return nil }
            let type = UTType(filenameExtension: url.pathExtension)
            return UploadFile(filename: url.lastPathComponent, mimeType: type?.preferredMIMEType ?? "application/octet-stream", data: data)
        }
    }

    static func load(_ image: UIImage) -> UploadFile? {
        guard let data = image.jpegData(compressionQuality: 0.85) else { return nil }
        return UploadFile(filename: "Photo_\(Int(Date().timeIntervalSince1970)).jpg", mimeType: "image/jpeg", data: data)
    }
}

// MARK: Emoji keyboard

/// A hidden text field that opens the emoji keyboard; the first emoji typed is the pick.
struct EmojiPickerField: UIViewRepresentable {
    @Binding var isActive: Bool
    let onPick: (String) -> Void

    final class Field: UITextField {
        override var textInputContextIdentifier: String? { "raft.emoji" }
        override var textInputMode: UITextInputMode? {
            UITextInputMode.activeInputModes.first { $0.primaryLanguage == "emoji" } ?? super.textInputMode
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.alpha = 0.02
        field.tintColor = .clear
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        if isActive, !field.isFirstResponder {
            DispatchQueue.main.async { field.becomeFirstResponder() }
        } else if !isActive, field.isFirstResponder {
            DispatchQueue.main.async { field.resignFirstResponder() }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: EmojiPickerField
        init(_ parent: EmojiPickerField) { self.parent = parent }

        @objc func changed(_ field: UITextField) {
            guard let text = field.text, let first = text.first else { return }
            field.text = ""
            guard first.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.properties.isEmoji && $0.value > 0x238C }) else { return }
            parent.onPick(String(first))
            parent.isActive = false
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            if parent.isActive { parent.isActive = false }
        }
    }
}
