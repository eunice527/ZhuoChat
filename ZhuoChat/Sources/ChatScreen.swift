import SwiftUI
import PhotosUI
import UIKit
import UniformTypeIdentifiers

struct ChatScreen: View {
    private static let messageListBottomID = "message-list-bottom"

    private enum FocusedField: Hashable {
        case composer
    }

    @EnvironmentObject private var store: ChatStore
    @EnvironmentObject private var appearance: ChatAppearance
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft = ""
    @FocusState private var focusedField: FocusedField?
    @State private var showSettings = false
    @State private var showConversations = false
    @State private var pendingDiscardID: String?
    @StateObject private var audio = AudioPlayback()
    @State private var revealedTranscripts: Set<String> = []
    @State private var showAttachments = false
    @State private var showFileImporter = false
    @State private var showStickerPicker = false
    @State private var selectedAttachmentPhoto: PhotosPickerItem?
    @State private var optimizingPhoto = false
    @State private var sendOriginalPhoto = false
    @State private var attachmentConversationID: String?
    @State private var stickerConversationID: String?
    @State private var selectedProcess: ProcessSelection?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text(store.connectionText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.vertical, 6)

                if let warning = store.activitySyncWarning {
                    Text(warning)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                }

                if let error = store.errorText {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                }

                if !store.configured {
                    ContentUnavailableView {
                        Label("还没有连接", systemImage: "link")
                    } description: {
                        Text("在设置里填写电脑的地址和连接凭证。")
                    } actions: {
                        if let item = store.pending {
                            Text(item.text)
                            Button("放弃这条待发送内容") { pendingDiscardID = item.messageID }
                        }
                    }
                } else if store.selectedID == nil {
                    ContentUnavailableView {
                        Label("开始一段聊天", systemImage: "bubble.left.and.bubble.right")
                    } description: {
                        Text("创建会话后，就可以给琢发消息。")
                    } actions: {
                        Button("新会话") { Task { await store.createConversation() } }
                            .disabled(store.busy)
                    }
                } else {
                    messageList
                    composer
                }
            }
            .navigationTitle("琢")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("会话") { showConversations = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("设置") { showSettings = true }
                }
            }
            .confirmationDialog("放弃这条待发送内容？", isPresented: Binding(
                get: { pendingDiscardID != nil },
                set: { if !$0 { pendingDiscardID = nil } }
            ), titleVisibility: .visible) {
                Button("放弃发送", role: .destructive) {
                    if let messageID = pendingDiscardID { store.stopRetrying(messageID: messageID) }
                    pendingDiscardID = nil
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这只会放弃本机队列，不会撤回可能已经送出的消息。")
            }
            .sheet(item: $selectedProcess) { process in
                ProcessSheet(selection: process)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .onChange(of: store.selectedID) { _, _ in
                selectedProcess = nil
                stickerConversationID = nil
                showStickerPicker = false
                showAttachments = false
                attachmentConversationID = nil
            }
            .sheet(isPresented: $showSettings) { SettingsScreen() }
            .sheet(isPresented: $showConversations) { ConversationsScreen() }
            .sheet(isPresented: $showStickerPicker, onDismiss: { stickerConversationID = nil }) {
                StickerPicker { sticker in
                    sendSticker(sticker)
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first, let target = attachmentConversationID else { return }
                    let useOriginal = sendOriginalPhoto
                    Task { await importFile(url, target: target, useOriginal: useOriginal) }
                case .failure:
                    store.errorText = "无法选择这个文件，请再试一次。"
                }
            }
            .onChange(of: selectedAttachmentPhoto) { _, item in
                guard let item, let target = attachmentConversationID else { return }
                let useOriginal = sendOriginalPhoto
                Task {
                    optimizingPhoto = true
                    defer {
                        selectedAttachmentPhoto = nil
                        optimizingPhoto = false
                    }
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self) else {
                            throw APIError(message: "照片无法读取")
                        }
                        let photo = try await ChatPhotoOptimizer.prepareForUpload(data, sendOriginal: useOriginal)
                        await store.sendAttachment(to: target, data: photo.data, filename: photo.filename,
                                                   mimeType: photo.mimeType)
                    } catch is CancellationError {
                        // The picker or view disappeared; do not show an error for that.
                    } catch {
                        store.errorText = (error as? APIError)?.message ?? "照片无法读取，请再试一次。"
                    }
                }
            }
            // iOS can suspend an app in the background. Restart the poll as
            // soon as the scene returns to the foreground and catch up by ID.
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                var justOpened = true
                while !Task.isCancelled {
                    if store.configured && (justOpened || store.selectedID == nil) {
                        await store.refreshConversations()
                    }
                    if store.selectedID != nil && !Task.isCancelled {
                        await store.refreshMessages()
                    }
                    justOpened = false
                    do { try await Task.sleep(nanoseconds: 3_000_000_000) }
                    catch { break }
                }
            }
        }
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(timelineItems) { item in
                        switch item {
                        case .message(let message):
                            if message.role == "system" {
                                Text("系统提示：\(message.text)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .id(message.messageID)
                            } else {
                            HStack(alignment: .bottom, spacing: 8) {
                                if message.role != "user" { messageAvatar(for: message) }
                                VStack(alignment: message.role == "user" ? .trailing : .leading, spacing: 3) {
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text(message.role == "user" ? "我" : "琢")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        if message.role == "assistant",
                                           let process = processForMessage(message) {
                                            processButton(process)
                                        }
                                    }
                                    messageContent(message)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 9)
                                        .background {
                                            RoundedRectangle(cornerRadius: CGFloat(appearance.bubbleRadius))
                                                .fill(AppearanceColor.color(
                                                    message.role == "user" ? appearance.userBubbleHex : appearance.zhuoBubbleHex,
                                                    fallback: .secondarySystemBackground
                                                ).opacity(appearance.bubbleOpacity))
                                        }
                                        .frame(maxWidth: 320, alignment: message.role == "user" ? .trailing : .leading)
                                    HStack(spacing: 5) {
                                        if message.role == "user", let status = statusLabel(message.status) {
                                            Text(status)
                                        }
                                        if let timestamp = messageTime(message.createdAt) {
                                            Text(timestamp)
                                        }
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                }
                                if message.role == "user" { messageAvatar(for: message) }
                            }
                            .frame(maxWidth: .infinity, alignment: message.role == "user" ? .trailing : .leading)
                            .id(message.messageID)
                            }
                        case .activity(let event):
                            HStack(spacing: 8) {
                                Text("琢").foregroundStyle(.secondary)
                                processButton(processForEvent(event), labelOverride: event.type == "capture_gap" ? event.title : nil)
                            }
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(item.id)
                        }
                    }
                    if let pending = store.pending, pending.conversationID == store.selectedID {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(pending.text)
                            Text(pendingStatusText(pending))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if store.queuedAfterCurrentCount > 0 {
                                Text("后续 \(store.queuedAfterCurrentCount) 条会按顺序发送")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            HStack {
                                if store.activeDeliveryID == pending.messageID {
                                    Button(pending.attachmentFile == nil ? "取消发送" : "取消上传") {
                                        store.cancelActiveDelivery()
                                    }
                                }
                                Button("重试") { Task { _ = await store.retryPending() } }
                                    .disabled(store.isDelivering)
                                Button("放弃") { pendingDiscardID = pending.messageID }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Self.messageListBottomID)
                }
                .padding()
            }
            .scrollDismissesKeyboard(.immediately)
            .contentShape(Rectangle())
            .onTapGesture { focusedField = nil }
            .background {
                GeometryReader { geometry in
                    ZStack {
                        AppearanceColor.color(appearance.backgroundHex, fallback: .systemBackground)
                        if let photo = appearance.backgroundPhoto {
                            Image(uiImage: photo)
                                .resizable()
                                .scaledToFill()
                                .frame(width: geometry.size.width, height: geometry.size.height)
                                .clipped()
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                }
            }
            .task(id: store.selectedID) {
                guard store.selectedID != nil else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                proxy.scrollTo(Self.messageListBottomID, anchor: .bottom)
            }
            .onChange(of: timelineItems.last?.id) { _, _ in
                Task { @MainActor in
                    await Task.yield()
                    withAnimation {
                        proxy.scrollTo(Self.messageListBottomID, anchor: .bottom)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func messageAvatar(for message: ChatMessage) -> some View {
        if message.role == "assistant", let avatar = appearance.avatarPhoto {
            configuredAvatar(avatar, label: "琢的头像")
        } else if message.role == "user", let avatar = appearance.userAvatarPhoto {
            configuredAvatar(avatar, label: "我的头像")
        } else {
            Image(systemName: message.role == "user" ? "person.fill" : "sparkles")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(message.role == "user" ? appearance.systemColor : Color.secondary)
                .frame(width: 32, height: 32)
                .background(Color(uiColor: .secondarySystemBackground), in: Circle())
                .overlay(Circle().stroke(Color(uiColor: .separator), lineWidth: 0.5))
                .accessibilityLabel(message.role == "user" ? "我的头像" : "琢的头像")
        }
    }

    private func configuredAvatar(_ avatar: UIImage, label: String) -> some View {
        Image(uiImage: avatar)
            .resizable()
            .scaledToFill()
            .frame(width: 32, height: 32)
            .clipShape(Circle())
            .overlay(Circle().stroke(Color(uiColor: .separator), lineWidth: 0.5))
            .accessibilityLabel(label)
    }

    private func replyForActivity(_ event: ActivityEvent) -> ChatMessage? {
        guard let sourceID = event.messageID else { return nil }
        return store.messages.filter { $0.role == "assistant" && $0.replyToMessageID == sourceID }
            .min { $0.seq < $1.seq }
    }

    private func processForMessage(_ message: ChatMessage) -> ProcessSelection? {
        guard let sourceID = message.replyToMessageID,
              let first = store.activities.first(where: { $0.messageID == sourceID }),
              replyForActivity(first)?.messageID == message.messageID else { return nil }
        return ProcessSelection(messageID: sourceID, turnID: nil, eventID: nil, sessionID: nil)
    }

    private func processForEvent(_ event: ActivityEvent) -> ProcessSelection {
        if let messageID = event.messageID {
            return ProcessSelection(messageID: messageID, turnID: nil, eventID: nil, sessionID: nil)
        }
        if let turnID = event.turnID, !turnID.isEmpty,
           let sessionID = event.sessionID, !sessionID.isEmpty {
            return ProcessSelection(messageID: nil, turnID: turnID, eventID: nil, sessionID: sessionID)
        }
        // Without a session identity even matching turn strings are not proof
        // of a common process; leave each event independently accessible.
        return ProcessSelection(messageID: nil, turnID: nil, eventID: event.eventID, sessionID: nil)
    }

    private var timelineItems: [TimelineItem] {
        // Keep a single entry per confidently identified processing group. Never
        // attach an unassociated event to an adjacent reply based only on time.
        let unlinked = store.activities.filter { replyForActivity($0) == nil }.sorted { $0.seq < $1.seq }
        var seen = Set<String>()
        let anchors = unlinked.filter { seen.insert(processForEvent($0).id).inserted }
        return (store.messages.map(TimelineItem.message) + anchors.map(TimelineItem.activity)).sorted {
            if $0.createdAt == $1.createdAt { return $0.id < $1.id }
            return $0.createdAt < $1.createdAt
        }
    }

    private func processButton(_ process: ProcessSelection, labelOverride: String? = nil) -> some View {
        let events = store.activities.filter { process.matches($0) }
        return Button { selectedProcess = process } label: {
            HStack(spacing: 3) {
                Text(labelOverride ?? (process.messageID == nil ? "未归类过程" : processLabel(events)))
                Image(systemName: "chevron.up").font(.system(size: 9, weight: .semibold))
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .buttonStyle(.plain)
        .accessibilityHint("打开思考与行动")
    }

    @ViewBuilder
    private func messageContent(_ message: ChatMessage) -> some View {
        if message.kind == "image", let mediaID = message.mediaID {
            ChatImage(mediaID: mediaID)
        } else if message.kind == "file" {
            if let mediaID = message.mediaID {
                ChatFile(mediaID: mediaID, filename: message.filename ?? "文件")
            } else { Label("文件暂不可用", systemImage: "doc") }
        } else if message.kind == "audio" {
            VStack(alignment: .leading, spacing: 8) {
                if message.mediaID != nil {
                    HStack {
                        Button {
                            Task { await audio.toggle(message: message, store: store) }
                        } label: {
                            Label(audio.activeID == message.messageID && audio.playing ? "暂停语音" : "播放语音",
                                  systemImage: audio.activeID == message.messageID && audio.playing ? "pause.fill" : "play.fill")
                        }
                        .disabled(audio.loading)
                        if audio.loading && audio.activeID == message.messageID { ProgressView() }
                    }
                } else {
                    Text("语音暂时不可用")
                }
                if let transcript = message.transcript, !transcript.isEmpty {
                    Button(revealedTranscripts.contains(message.id) ? "收起文字" : "转文字") {
                        if revealedTranscripts.contains(message.id) { revealedTranscripts.remove(message.id) }
                        else { revealedTranscripts.insert(message.id) }
                    }
                    if revealedTranscripts.contains(message.id) {
                        Text(transcript)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                } else {
                    Text("原文暂不可用").font(.caption).foregroundStyle(.secondary)
                }
                if audio.activeID == message.messageID, let error = audio.errorText {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            Text(message.text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
    private func statusLabel(_ status: String?) -> String? {
        switch status {
        case "queued": return "等待交给琢"
        case "dispatching": return "正在交给琢的通道"
        case "dispatched": return "琢的通道已接收"
        case "processing": return "琢正在处理"
        case "completed": return "处理完成"
        case "failed": return "交付出错，琢可能已经收到"
        case "interrupted": return "交付结果不确定，请先确认琢是否收到"
        default: return nil
        }
    }

    private func messageTime(_ value: String) -> String? {
        guard let date = processDate(value) else { return nil }
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        if calendar.isDateInToday(date) {
            formatter.dateFormat = "HH:mm"
        } else if calendar.component(.year, from: date) == calendar.component(.year, from: Date()) {
            formatter.dateFormat = "M月d日 HH:mm"
        } else {
            formatter.dateFormat = "yyyy年M月d日 HH:mm"
        }
        return formatter.string(from: date)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let pending = store.pending {
                Text(composerQueueText(pending))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if optimizingPhoto {
                Text(sendOriginalPhoto ? "正在读取原图…" : "正在优化照片…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom) {
                Button {
                    stickerConversationID = store.selectedID
                    focusedField = nil
                    showStickerPicker = true
                } label: { Image(systemName: "face.smiling") }
                    .accessibilityLabel("表情包")
                    .disabled(store.busy)
                Button {
                    if !showAttachments { attachmentConversationID = store.selectedID }
                    withAnimation { showAttachments.toggle() }
                } label: { Image(systemName: "plus.circle") }
                    .accessibilityLabel(showAttachments ? "关闭附件" : "添加附件")
                    .disabled(store.busy)
                MessageComposer(
                    text: $draft,
                    isEnabled: !store.busy,
                    isFocused: Binding(
                        get: { focusedField == .composer },
                        set: { isFocused in
                            focusedField = isFocused ? .composer : nil
                        }
                    ),
                    onSend: sendDraft
                )
            }
            if showAttachments {
                HStack(spacing: 24) {
                    PhotosPicker(
                        selection: $selectedAttachmentPhoto,
                        matching: .images,
                        preferredItemEncoding: sendOriginalPhoto ? .current : .automatic
                    ) {
                        Label("照片", systemImage: "photo")
                    }
                    Button { showFileImporter = true } label: { Label("文件", systemImage: "doc") }
                    Button { sendOriginalPhoto.toggle() } label: {
                        Label("原图", systemImage: sendOriginalPhoto ? "checkmark.square.fill" : "square")
                    }
                    .accessibilityLabel("发送原图")
                    .accessibilityValue(sendOriginalPhoto ? "已勾选" : "未勾选")
                    Spacer()
                }
                .disabled(store.busy || optimizingPhoto)
                .padding(.vertical, 12)
                if sendOriginalPhoto {
                    Text("原图最大 25 MB，上传会更慢。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
    }

    private func sendDraft() {
        // The durable outgoing row owns the text, even if its ACK is lost.
        if store.enqueue(draft) { draft = "" }
    }

    private func pendingStatusText(_ pending: PendingMessage) -> String {
        if store.activeDeliveryID == pending.messageID {
            return pending.attachmentFile == nil ? "正在发送" : "照片正在上传"
        }
        if pending.automaticRetryBlocked == true {
            return pending.attachmentFile == nil ? "等待重试或放弃" : "照片等待重试或放弃"
        }
        return "发送结果尚未确认"
    }

    private func composerQueueText(_ pending: PendingMessage) -> String {
        let current = pending.attachmentFile == nil ? "一条消息" : "一张照片"
        let location = pending.conversationID == store.selectedID ? "" : "另一段会话的"
        let following = store.queuedAfterCurrentCount > 0
            ? " 后面还有 \(store.queuedAfterCurrentCount) 条待发送。"
            : ""
        if store.activeDeliveryID == pending.messageID {
            return "\(location)\(current)正在发送；你仍可继续输入，内容会按顺序排队。\(following)"
        }
        return "\(location)\(current)等待重试；你仍可继续输入，内容会按顺序排队。\(following)"
    }

    private func sendSticker(_ sticker: ChatSticker) {
        guard let target = stickerConversationID, store.selectedID == target else {
            store.errorText = "会话已更换，请重新选择表情包。"
            return
        }
        do {
            let data = try sticker.imageData()
            Task {
                guard store.selectedID == target else {
                    store.errorText = "会话已更换，请重新选择表情包。"
                    return
                }
                await store.sendAttachment(to: target, data: data, filename: sticker.filename, mimeType: "image/jpeg")
            }
        } catch {
            store.errorText = "表情包无法读取，请再试一次。"
        }
    }

    private func importFile(_ url: URL, target: String, useOriginal: Bool) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let attributes = try url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
            let type = attributes.contentType ?? UTType(filenameExtension: url.pathExtension) ?? .data
            // A large image may become small enough after chat optimization;
            // non-image files must still respect the server's 25 MB limit.
            if let size = attributes.fileSize, size > 25 * 1024 * 1024, useOriginal || !type.conforms(to: .image) {
                throw APIError(message: "文件大小不能超过 25 MB。")
            }
            let data = try await readImportedFile(url)
            if type.conforms(to: .image) {
                let photo = try await ChatPhotoOptimizer.prepareForUpload(data, sendOriginal: useOriginal)
                await store.sendAttachment(to: target, data: photo.data, filename: photo.filename,
                                           mimeType: photo.mimeType)
            } else {
                await store.sendAttachment(to: target, data: data, filename: url.lastPathComponent,
                                           mimeType: type.preferredMIMEType ?? "application/octet-stream")
            }
        } catch { store.errorText = (error as? APIError)?.message ?? "文件无法读取，请再试一次。" }
    }

    private func readImportedFile(_ url: URL) async throws -> Data {
        try await Task.detached(priority: .utility) {
            try Data(contentsOf: url, options: .mappedIfSafe)
        }.value
    }
}

private enum TimelineItem: Identifiable {
    case message(ChatMessage)
    case activity(ActivityEvent)

    var id: String {
        switch self {
        case .message(let message): return "message:" + message.messageID
        case .activity(let event): return "activity:" + event.eventID
        }
    }
    var createdAt: String {
        switch self {
        case .message(let message): return message.createdAt
        case .activity(let event): return event.createdAt
        }
    }
}

/// A group is identified by the gateway's input message or turn, never by
/// temporal proximity to another conversation. Unidentified events stay alone.
private struct ProcessSelection: Identifiable {
    let messageID: String?
    let turnID: String?
    let eventID: String?
    let sessionID: String?

    var id: String {
        if let messageID { return "message:" + messageID }
        if let turnID, let sessionID { return "turn:" + sessionID + ":" + turnID }
        return "event:" + (eventID ?? "")
    }

    func matches(_ event: ActivityEvent) -> Bool {
        if let messageID { return event.messageID == messageID }
        if let turnID, let sessionID {
            return event.messageID == nil && event.turnID == turnID && event.sessionID == sessionID
        }
        return event.eventID == eventID
    }
}

private func processDate(_ value: String) -> Date? {
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: value) { return date }
    return ISO8601DateFormatter().date(from: value)
}

private func processLabel(_ events: [ActivityEvent]) -> String {
    let ordered = events.filter { $0.type == "processing" }.sorted { $0.seq < $1.seq }
    guard let start = ordered.first(where: { $0.status == "started" }) else { return "查看过程" }
    guard let end = ordered.last(where: { $0.status != "started" }) else { return "正在处理" }
    guard let startDate = processDate(start.createdAt), let endDate = processDate(end.createdAt),
          endDate >= startDate else { return "查看过程" }
    return "已思考 \(Int(endDate.timeIntervalSince(startDate).rounded())) 秒"
}

// UI-only grouping keeps the original events and their metadata intact.
// A group of adjacent fragments is not a claim that they came from one
// request or that the stream is continuous or complete.
private struct ActivityDisplayGroup: Identifiable {
    var events: [ActivityEvent]
    var id: String { events[0].eventID }
}

private struct ProcessSheet: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    let selection: ProcessSelection

    private var events: [ActivityEvent] {
        store.activities.filter { selection.matches($0) }.sorted { $0.seq < $1.seq }
    }

    // Keep every observed event, in the order persisted by the adapter.
    // In particular, do not hide a start event merely because another event
    // has the same tool ID: retries and provider behaviour can be ambiguous.
    private var visibleEvents: [ActivityEvent] {
        events.filter { $0.type != "processing" }
    }

    // A child indentation is derived only from explicit, unambiguous
    // child-session / parent-session pairs in these events. Cycles or
    // contradictory parent identities remain flat.
    private var sessionParents: [String: String] {
        var candidates: [String: Set<String>] = [:]
        for event in events {
            guard let child = event.sessionID, !child.isEmpty,
                  let parent = event.parentSessionID, !parent.isEmpty,
                  child != parent else { continue }
            candidates[child, default: []].insert(parent)
        }
        var result: [String: String] = [:]
        for (child, parents) in candidates where parents.count == 1 {
            result[child] = parents.first
        }
        return result
    }

    private func sessionDepth(_ event: ActivityEvent) -> Int {
        guard var session = event.sessionID, !session.isEmpty else { return 0 }
        let parents = sessionParents
        var seen: Set<String> = [session]
        var depth = 0
        while let parent = parents[session] {
            if seen.contains(parent) { return 0 }
            seen.insert(parent)
            depth += 1
            session = parent
        }
        // The visual indent is capped to fit on a phone; the underlying event
        // order, session identifiers, and parent relationships stay untouched.
        return min(depth, 4)
    }

    // Consecutive fragments can share a visual disclosure when all known
    // scope fields match; this does not assert same request if its ID is nil.
    // Any different/unknown scope, tool event or known request is a boundary.
    private var displayGroups: [ActivityDisplayGroup] {
        var groups: [ActivityDisplayGroup] = []
        for event in visibleEvents {
            if let previous = groups.last?.events.last,
               canDisplayTogether(previous, event) {
                groups[groups.count - 1].events.append(event)
            } else {
                groups.append(ActivityDisplayGroup(events: [event]))
            }
        }
        return groups
    }

    private func canDisplayTogether(_ a: ActivityEvent, _ b: ActivityEvent) -> Bool {
        guard a.type == "reasoning_delta", b.type == "reasoning_delta",
              let session = a.sessionID, !session.isEmpty, b.sessionID == session,
              let turn = a.turnID, !turn.isEmpty, b.turnID == turn,
              let iteration = a.iteration, b.iteration == iteration else { return false }
        // Known different request IDs must never share even a visual group.
        // A nil ID stays explicitly unknown, not a fabricated request ID.
        return a.apiRequestID == b.apiRequestID && a.parentSessionID == b.parentSessionID
    }

    private func eventTitle(_ event: ActivityEvent) -> String {
        (event.type == "reasoning_delta" || event.type == "reasoning") ? "思考片段" : event.title
    }

    private func sourceLabel(_ event: ActivityEvent) -> String? {
        switch event.source {
        case "hermes.tool_hook": return "来源：工具事件"
        case "hermes.stream_hook": return "来源：模型流事件"
        case "hermes.api_hook": return "来源：模型调用事件"
        case "hermes.subagent_hook": return "来源：子任务事件"
        case "zhuo_app.queue": return "来源：App 通道"
        default: return nil
        }
    }

    @ViewBuilder
    private func eventDetails(_ event: ActivityEvent) -> some View {
        if let detail = event.detail, !detail.isEmpty {
            Text(detail)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else if (event.toolArgsPreview ?? "").isEmpty && (event.toolResultPreview ?? "").isEmpty {
            Text("暂未收到更多内容。")
                .font(.caption).foregroundStyle(.secondary)
        }
        if let args = event.toolArgsPreview, !args.isEmpty {
            Text("工具请求参数（不代表已执行成功）")
                .font(.caption2).foregroundStyle(.secondary)
            Text(args).font(.system(.caption, design: .monospaced))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        if let result = event.toolResultPreview, !result.isEmpty {
            Text("工具返回")
                .font(.caption2).foregroundStyle(.secondary)
            Text(result).font(.system(.caption, design: .monospaced))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        if let source = sourceLabel(event) {
            Text(source).font(.caption2).foregroundStyle(.secondary)
        }
        if let iteration = event.iteration {
            Text("模型调用：\(iteration)")
                .font(.caption2).foregroundStyle(.secondary)
        }
        if let duration = event.durationMs, duration >= 0 {
            Text("耗时：\(duration) 毫秒")
                .font(.caption2).foregroundStyle(.secondary)
        }
        if event.completeness == "partial" {
            Text("此内容存在截断或缺漏。")
                .font(.caption2).foregroundStyle(.secondary)
        } else if event.completeness != "complete" {
            Text("是否完整尚未确认。")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let processing = events.last(where: { $0.type == "processing" }) {
                        Text(processing.title).font(.caption).foregroundStyle(.secondary)
                        Text("用时包含工具处理和网络等待").font(.caption).foregroundStyle(.secondary)
                    }
                    if !events.contains(where: {
                        ($0.type == "reasoning_delta" || $0.type == "reasoning") && !($0.detail ?? "").isEmpty
                    }) {
                        Text("暂未收到可展示的思考内容；可能尚未接入，或上游没有提供。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if !visibleEvents.isEmpty {
                        Text("思考与操作")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        Text("按接收顺序显示；部分过程可能尚未接入或未被记录。")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(displayGroups) { group in
                            if let first = group.events.first {
                                VStack(alignment: .leading, spacing: 4) {
                                    if sessionDepth(first) > 0 {
                                        Text("子任务")
                                            .font(.caption2).foregroundStyle(.secondary)
                                    }
                                    if group.events.count > 1 {
                                        DisclosureGroup {
                                            VStack(alignment: .leading, spacing: 10) {
                                                Text("这些片段可能不连续，也不一定来自同一次请求。")
                                                    .font(.caption).foregroundStyle(.secondary)
                                                LazyVStack(alignment: .leading, spacing: 10) {
                                                    ForEach(group.events) { fragment in
                                                        VStack(alignment: .leading, spacing: 5) {
                                                            Text("收到的片段 · \(fragment.seq)")
                                                                .font(.caption2).foregroundStyle(.secondary)
                                                            eventDetails(fragment)
                                                        }
                                                        .frame(maxWidth: .infinity, alignment: .leading)
                                                    }
                                                }
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        } label: {
                                            Text("收到的思考片段（可能不连续）")
                                                .font(.subheadline)
                                        }
                                    } else {
                                        DisclosureGroup {
                                            VStack(alignment: .leading, spacing: 5) {
                                                eventDetails(first)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        } label: {
                                            Text(eventTitle(first)).font(.subheadline)
                                        }
                                    }
                                }
                                .padding(.leading, CGFloat(sessionDepth(first)) * 14)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle("思考与行动")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
        }
    }
}

private struct ChatImage: View {
    @EnvironmentObject private var store: ChatStore
    let mediaID: String
    @State private var picture: UIImage?
    @State private var failed = false
    var body: some View {
        Group {
            if let picture {
                Image(uiImage: picture).resizable().scaledToFit().frame(maxWidth: 240, maxHeight: 320)
            } else if failed {
                Label("照片暂时无法加载", systemImage: "photo")
            } else { ProgressView() }
        }
        .task(id: mediaID) {
            do { picture = UIImage(data: try await store.mediaData(mediaID: mediaID)); failed = picture == nil }
            catch { failed = true }
        }
    }
}

private struct ChatFile: View {
    @EnvironmentObject private var store: ChatStore
    let mediaID: String
    let filename: String
    @State private var localURL: URL?
    @State private var loading = false
    @State private var failed = false
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(filename, systemImage: "doc")
                .fixedSize(horizontal: false, vertical: true)
            if let localURL {
                ShareLink(item: localURL, preview: SharePreview(filename)) { Text("打开或分享") }
            } else {
                Button(loading ? "正在准备…" : "下载文件") { Task { await download() } }
                    .disabled(loading)
            }
            if failed { Text("文件暂时无法加载，请重试。").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func download() async {
        loading = true
        defer { loading = false }
        do {
            let data = try await store.mediaData(mediaID: mediaID)
            // The remote name is display data, never trusted as a path.
            let cleanName = filename.replacingOccurrences(of: "\\", with: "/")
                .components(separatedBy: "/").last ?? "文件"
            let safeName = cleanName.isEmpty || cleanName == "." || cleanName == ".." ? "文件" : cleanName
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ZhuoChat-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(safeName)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            localURL = url
            failed = false
        } catch { failed = true }
    }
}

struct ConversationsScreen: View {
    @EnvironmentObject private var store: ChatStore
    @EnvironmentObject private var appearance: ChatAppearance
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Button("新会话") {
                    Task {
                        if await store.createConversation() { dismiss() }
                    }
                }
                .disabled(!store.configured || store.busy)

                Section("聊天记录") {
                    ForEach(store.conversations) { conversation in
                        Button {
                            store.select(conversation)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text("会话")
                                    Text(conversation.createdAt)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if conversation.id == store.selectedID { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
            }
            .navigationTitle("会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
            .task { await store.refreshConversations() }
        }
    }
}

struct SettingsScreen: View {
    @EnvironmentObject private var store: ChatStore
    @EnvironmentObject private var appearance: ChatAppearance
    @Environment(\.dismiss) private var dismiss
    @State private var server = ""
    @State private var token = ""
    @State private var error: String?
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var selectedAvatarPhoto: PhotosPickerItem?
    @State private var selectedUserAvatarPhoto: PhotosPickerItem?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://服务器地址", text: $server)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    SecureField("连接凭证", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("连接电脑")
                } footer: {
                    Text("凭证保存在本机钥匙串中。需要远程连接时，请使用可访问的安全地址。")
                }
                Section {
                    ColorPicker("系统颜色", selection: colorBinding(\.systemHex, fallback: .systemTeal), supportsOpacity: false)
                    ColorPicker("聊天背景颜色", selection: colorBinding(\.backgroundHex, fallback: .systemBackground), supportsOpacity: false)
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label("选择背景照片", systemImage: "photo")
                    }
                    PhotosPicker(selection: $selectedAvatarPhoto, matching: .images) {
                        Label("选择琢的头像", systemImage: "person.crop.circle")
                    }
                    PhotosPicker(selection: $selectedUserAvatarPhoto, matching: .images) {
                        Label("选择我的头像", systemImage: "person.crop.circle.fill")
                    }
                    if appearance.backgroundPhoto != nil {
                        Button("移除背景照片") {
                            do { try appearance.removePhoto(); selectedPhoto = nil }
                            catch { self.error = "无法移除背景照片" }
                        }
                    }
                    if appearance.avatarPhoto != nil {
                        Button("移除琢的头像") {
                            do { try appearance.removeAvatar(); selectedAvatarPhoto = nil }
                            catch { self.error = "无法移除琢的头像" }
                        }
                    }
                    if appearance.userAvatarPhoto != nil {
                        Button("移除我的头像") {
                            do { try appearance.removeUserAvatar(); selectedUserAvatarPhoto = nil }
                            catch { self.error = "无法移除我的头像" }
                        }
                    }
                    ColorPicker("我的气泡颜色", selection: colorBinding(\.userBubbleHex, fallback: .secondarySystemBackground), supportsOpacity: false)
                    ColorPicker("琢的气泡颜色", selection: colorBinding(\.zhuoBubbleHex, fallback: .secondarySystemBackground), supportsOpacity: false)
                    VStack(alignment: .leading) {
                        Text("气泡不透明度 \(Int((appearance.bubbleOpacity * 100).rounded()))%")
                        Slider(value: $appearance.bubbleOpacity, in: 0...1)
                    }
                    VStack(alignment: .leading) {
                        Text("气泡圆角")
                        Slider(value: $appearance.bubbleRadius, in: 0...28)
                    }
                } header: {
                    Text("聊天外观")
                } footer: {
                    Text("系统颜色用于按钮、链接和其他控件。外观更改会立即保存在这台手机，背景照片优先于背景颜色。")
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        do {
                            try store.saveSettings(server: server, token: token)
                            dismiss()
                            Task { await store.refreshConversations() }
                        } catch { self.error = error.localizedDescription }
                    }
                }
            }
            .onAppear { server = store.server; token = Credentials.load() }
            .onChange(of: selectedPhoto) { _, item in
                guard let item else { return }
                Task {
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self) else {
                            throw APIError(message: "这张图片无法读取")
                        }
                        try appearance.setPhoto(data: data)
                    } catch { self.error = "无法加载背景照片，请再试一次。" }
                }
            }
            .onChange(of: selectedAvatarPhoto) { _, item in
                guard let item else { return }
                Task {
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self) else {
                            throw APIError(message: "这张图片无法读取")
                        }
                        try appearance.setAvatar(data: data)
                    } catch { self.error = "无法加载琢的头像，请再试一次。" }
                }
            }
            .onChange(of: selectedUserAvatarPhoto) { _, item in
                guard let item else { return }
                Task {
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self) else {
                            throw APIError(message: "这张图片无法读取")
                        }
                        try appearance.setUserAvatar(data: data)
                    } catch { self.error = "无法加载我的头像，请再试一次。" }
                }
            }
        }
    }

    private func colorBinding(_ keyPath: ReferenceWritableKeyPath<ChatAppearance, String>, fallback: UIColor) -> Binding<Color> {
        Binding(
            get: { AppearanceColor.color(appearance[keyPath: keyPath], fallback: fallback) },
            set: { if let hex = AppearanceColor.hex($0) { appearance[keyPath: keyPath] = hex } }
        )
    }
}
