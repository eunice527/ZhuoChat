import Foundation
import Combine

struct PendingMessage: Codable {
    let conversationID: String
    let messageID: String
    let text: String
    var attachmentFile: String? = nil
    var filename: String? = nil
    var mimeType: String? = nil
    // Older caches decode without this field. A definite 4xx or local-file
    // error needs an explicit user retry rather than an endless automatic loop.
    var automaticRetryBlocked: Bool? = nil
}

private struct PendingConversation: Codable {
    let id: String
    var selectWhenReady: Bool
    var automaticRetryBlocked: Bool
}

private struct CacheSnapshot: Codable {
    var server: String
    var conversations: [Conversation]
    var messages: [String: [ChatMessage]]
    // Only a history page can advance this cursor. An HTTP send receipt may
    // arrive before earlier replies that still need to be downloaded.
    var messageCursors: [String: Int]?
    // Optional so caches from older app versions remain readable.
    var activities: [String: [ActivityEvent]]?
    var selectedID: String?
    // `pending` is retained so an older build can still recover the first
    // queued item. Newer builds keep the whole FIFO outbox here.
    var pending: PendingMessage?
    var outbox: [PendingMessage]?
    var pendingConversation: PendingConversation?
}

enum ReflectionFeed: Equatable {
    case loading
    case ready([ChatReflection])
    case unavailable
    case failed
}

@MainActor
final class ChatStore: ObservableObject {
    @Published var server: String = UserDefaults.standard.string(forKey: "serverURL") ?? ""
    @Published var conversations: [Conversation] = []
    @Published var selectedID: String?
    @Published var messages: [ChatMessage] = []
    @Published private(set) var streamingReply: ChatMessage?
    private var streamRunID: UUID?
    @Published var activities: [ActivityEvent] = []
    @Published private(set) var reflectionFeed = ReflectionFeed.loading
    private var reflectionRequestID: UUID?
    // Persist only opaque IDs and their status, scoped to this connection and chat.
    private static let readKey = "reflections.readByConversation"
    @Published private var readReflections = UserDefaults.standard.dictionary(
        forKey: ChatStore.readKey
    ) as? [String: [String]] ?? [:]
    @Published private(set) var outbox: [PendingMessage] = []
    @Published private(set) var activeDeliveryID: String?
    @Published private(set) var isDelivering = false
    @Published var busy = false
    @Published var connectionText = "未连接"
    @Published var errorText: String?
    @Published var activitySyncWarning: String?
    private var cache: [String: [ChatMessage]] = [:]
    private var messageCursors: [String: Int] = [:]
    private var activityCache: [String: [ActivityEvent]] = [:]
    private var syncing = false
    private var pendingConversation: PendingConversation?
    private var conversationListVersion: UInt64 = 0
    // Ignore responses from requests started before connection settings changed.
    private var connectionVersion: UInt64 = 0
    // Saving unchanged settings should not re-register a device.
    private(set) var pushConnectionVersion: UInt64 = 0
    private var statusPollOffset = 0
    private var deliveryTask: Task<Void, Never>?
    private var deliveryRunID: UUID?

    init() { loadCache() }

    var configured: Bool { backend() != nil }
    var pending: PendingMessage? { outbox.first }
    var queuedAfterCurrentCount: Int { max(outbox.count - 1, 0) }

    private var cacheURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ZhuoChat", isDirectory: true)
            .appendingPathComponent("messages.json")
    }

    private func loadCache() {
        guard let url = cacheURL, let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(CacheSnapshot.self, from: data),
              saved.server == server else { return }
        conversations = saved.conversations
        cache = saved.messages
        messageCursors = saved.messageCursors ?? saved.messages.mapValues { $0.map(\.seq).max() ?? 0 }
        // Do not let a foreign event from an older cache move this room's
        // cursor or expose a different conversation's recalled text.
        for (room, records) in saved.activities ?? [:] {
            var seen = Set<String>()
            activityCache[room] = records.filter {
                $0.conversationID == room && seen.insert($0.eventID).inserted
            }
        }
        selectedID = saved.selectedID
        outbox = saved.outbox ?? saved.pending.map { [$0] } ?? []
        pendingConversation = saved.pendingConversation
        if let selectedID {
            messages = cache[selectedID] ?? []
            activities = activityCache[selectedID] ?? []
        }
    }

    @discardableResult
    private func saveCache() -> Bool {
        guard let url = cacheURL else {
            errorText = "本机缓存不可用，无法安全保存待发送消息。"
            return false
        }
        let snapshot = CacheSnapshot(server: server, conversations: conversations,
                                     messages: cache, messageCursors: messageCursors, activities: activityCache,
                                     selectedID: selectedID, pending: outbox.first, outbox: outbox,
                                     pendingConversation: pendingConversation)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            errorText = "本机缓存保存失败，待发送的消息不会自动送出。"
            return false
        }
    }

    private func backend() -> Backend? {
        let raw = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw), Backend.isAllowedServerURL(url) else { return nil }
        let token = Credentials.load()
        guard !token.isEmpty else { return nil }
        return Backend(baseURL: url, token: token)
    }

    func saveSettings(server newServer: String, token: String) throws {
        let trimmedServer = newServer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedServer), Backend.isAllowedServerURL(url) else {
            throw APIError(message: "请填写完整的 HTTPS 服务器地址；仅本机测试可使用 localhost HTTP。")
        }
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw APIError(message: "请填写连接凭证")
        }
        if server != trimmedServer && !outbox.isEmpty {
            throw APIError(message: "还有待发送内容。请先重试，或放弃本机队列中的内容，再更换地址。")
        }
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokenChanged = Credentials.load() != trimmedToken
        try Credentials.save(trimmedToken)
        connectionVersion &+= 1
        streamingReply = nil
        clearReflectionFeed()
        if server != trimmedServer || tokenChanged {
            pushConnectionVersion = connectionVersion
            readReflections = [:]
            UserDefaults.standard.removeObject(forKey: Self.readKey)
        }
        if tokenChanged {
            // A corrected credential may resolve a previous authorization error.
            outbox = outbox.map { item in
                var updated = item
                updated.automaticRetryBlocked = false
                return updated
            }
        }
        if tokenChanged { pendingConversation?.automaticRetryBlocked = false }
        if server != trimmedServer {
            cancelOutboxDelivery()
            conversations = []; cache = [:]; activityCache = [:]; selectedID = nil
            messageCursors = [:]
            messages = []; activities = []; outbox = []; pendingConversation = nil
            activitySyncWarning = nil
        }
        server = trimmedServer
        UserDefaults.standard.set(server, forKey: "serverURL")
        connectionText = "准备连接"
        errorText = nil
        saveCache()
    }

    func syncPushNotifications(deviceToken: String, environment: String, enabled: Bool) async throws {
        guard let backend = backend() else { throw APIError(message: "请先保存电脑地址和连接凭证。") }
        try await backend.registerAPNsDevice(deviceToken: deviceToken, environment: environment, enabled: enabled)
    }

    func refreshConversations() async {
        guard let backend = backend() else { connectionText = "请先设置连接"; return }
        let version = connectionVersion
        conversationListVersion &+= 1
        let listVersion = conversationListVersion
        do {
            let received = try await backend.conversations()
            guard version == connectionVersion, listVersion == conversationListVersion,
                  !Task.isCancelled else { return }
            conversations = received
            if selectedID == nil, pendingConversation == nil, let first = received.first { select(first) }
            connectionText = "已连接"
            saveCache()
            await retryOutbox()
        } catch {
            guard version == connectionVersion, listVersion == conversationListVersion,
                  !Task.isCancelled else { return }
            connectionText = (error as? APIError)?.message ?? "暂时无法连接"
        }
    }

    func select(_ conversation: Conversation) {
        // A late creation acknowledgement must respect a subsequent choice.
        pendingConversation?.selectWhenReady = false
        display(conversation)
        saveCache()
    }

    private func display(_ conversation: Conversation) {
        if selectedID != conversation.conversationID {
            streamingReply = nil
            clearReflectionFeed()
        }
        selectedID = conversation.conversationID
        activitySyncWarning = nil
        messages = cache[conversation.conversationID] ?? []
        activities = activityCache[conversation.conversationID] ?? []
    }

    @discardableResult
    func createConversation(automatic: Bool = false) async -> Bool {
        guard let backend = backend(), !busy else { return false }
        if automatic {
            guard let intent = pendingConversation, !intent.automaticRetryBlocked else { return false }
        } else if pendingConversation == nil {
            pendingConversation = PendingConversation(id: UUID().uuidString.lowercased(),
                                                      selectWhenReady: true, automaticRetryBlocked: false)
        } else {
            pendingConversation?.selectWhenReady = true
            pendingConversation?.automaticRetryBlocked = false
        }
        guard let intent = pendingConversation, saveCache() else { return false }
        let version = connectionVersion
        busy = true
        defer { busy = false }
        do {
            let conversation = try await backend.createConversation(id: intent.id)
            guard version == connectionVersion, !Task.isCancelled,
                  let current = pendingConversation, current.id == intent.id else { return false }
            conversationListVersion &+= 1
            if !conversations.contains(where: { $0.id == conversation.id }) {
                conversations.insert(conversation, at: 0)
            }
            pendingConversation = nil
            if current.selectWhenReady { display(conversation) }
            guard saveCache() else { pendingConversation = current; return false }
            connectionText = "已连接"
            errorText = nil
            return current.selectWhenReady
        } catch {
            guard version == connectionVersion, !Task.isCancelled,
                  pendingConversation?.id == intent.id else { return false }
            let mayRetry = (error as? APIError)?.retryable ?? (error is URLError)
            pendingConversation?.automaticRetryBlocked = !mayRetry
            errorText = mayRetry ? "新会话尚未确认，连接恢复后会继续。" : error.localizedDescription
            saveCache()
            return false
        }
    }

    private func retryOutbox() async {
        if pending != nil { _ = await retryPending(automatic: true) }
        guard !Task.isCancelled else { return }
        if pendingConversation != nil { await createConversation(automatic: true) }
    }

    // Replaceable previews live only in the active foreground chat. A long
    // poll wakes on paragraph boundaries, independently of history sync.
    func watchReplyStream(conversationID: String) async {
        let runID = UUID()
        streamRunID = runID
        defer {
            if streamRunID == runID {
                streamRunID = nil
                streamingReply = nil
            }
        }
        var cursor = ""
        var version = connectionVersion
        var backoff: UInt64 = 1
        while !Task.isCancelled && selectedID == conversationID && streamRunID == runID {
            if version != connectionVersion {
                version = connectionVersion
                cursor = ""
            }
            guard let api = backend() else { return }
            do {
                let snapshot = try await api.replySnapshot(conversationID: conversationID, after: cursor)
                guard !Task.isCancelled, selectedID == conversationID, streamRunID == runID else { return }
                guard version == connectionVersion else { continue }
                backoff = 1
                guard snapshot.cursor != cursor else { continue }
                cursor = snapshot.cursor
                if let final = snapshot.final, final.conversationID == conversationID,
                   final.role == "assistant", final.seq > 0, final.status == "saved" {
                    // Do not advance the history cursor. There may be earlier
                    // messages in flight, including a second user submission.
                    var history = cache[conversationID] ?? []
                    if !history.contains(where: { $0.messageID == final.messageID }) {
                        history.append(final)
                        history.sort { $0.seq < $1.seq }
                        cache[conversationID] = history
                        messages = history
                        saveCache()
                    }
                    streamingReply = nil
                    await refreshMessages()
                } else if let frame = snapshot.preview, frame.conversationID == conversationID,
                          frame.role == "assistant", frame.status == "streaming", frame.seq == 0,
                          !messages.contains(where: { $0.messageID == frame.messageID }) {
                    if streamingReply != frame { streamingReply = frame }
                } else if streamingReply != nil {
                    streamingReply = nil
                    await refreshMessages()
                }
            } catch {
                guard !Task.isCancelled, selectedID == conversationID, streamRunID == runID else { return }
                // Offline or a previous server: normal message sync remains live.
                if streamingReply != nil { streamingReply = nil }
                cursor = ""
                do { try await Task.sleep(nanoseconds: backoff * 1_000_000_000) }
                catch { return }
                backoff = min(30, backoff * 2)
            }
        }
    }

    var hasUnreadReflections: Bool {
        guard let selectedID, case .ready(let items) = reflectionFeed else { return false }
        let seen = Set(readReflections[selectedID] ?? [])
        return items.contains { !seen.contains($0.readKey) }
    }

    func markReflectionsRead(_ keys: [String], in conversationID: String) {
        guard selectedID == conversationID, !keys.isEmpty,
              case .ready(let items) = reflectionFeed else { return }
        let seen = Set(readReflections[conversationID] ?? []).union(keys)
        let current = items.map(\.readKey).filter { seen.contains($0) }
        guard current != readReflections[conversationID] else { return }
        readReflections[conversationID] = current
        UserDefaults.standard.set(readReflections, forKey: Self.readKey)
    }

    func clearReflectionFeed() {
        reflectionRequestID = nil
        reflectionFeed = .loading
    }

    // Do not block message sync or report a chat connection failure if an
    // older gateway lacks this optional endpoint. A refresh replaces the
    // entire short-lived feed, including removals and saved → offered changes.
    func refreshReflections(in conversationID: String) async {
        guard selectedID == conversationID, !Task.isCancelled, let backend = backend() else { return }
        let requestID = UUID()
        reflectionRequestID = requestID
        let version = connectionVersion
        let next: ReflectionFeed
        do {
            let items = try await backend.reflections(conversationID: conversationID)
            next = .ready(items)
        } catch let error as APIError where error.statusCode == 404 || error.statusCode == 405 {
            next = .unavailable
        } catch {
            next = .failed
        }
        guard !Task.isCancelled, version == connectionVersion, selectedID == conversationID,
              requestID == reflectionRequestID else { return }
        if reflectionFeed != next { reflectionFeed = next }
    }

    func refreshMessages() async {
        guard !syncing, let conversationID = selectedID, let backend = backend() else { return }
        let version = connectionVersion
        syncing = true
        defer { syncing = false }
        let cursor = messageCursors[conversationID] ?? 0
        do {
            let result = try await backend.messages(conversationID: conversationID, after: cursor)
            guard version == connectionVersion, !Task.isCancelled else { return }
            var all = cache[conversationID] ?? []
            var existing = Set(all.map(\.messageID))
            all.append(contentsOf: result.messages.filter { existing.insert($0.messageID).inserted })
            // Rotate through pending statuses rather than letting five older
            // unanswered turns permanently starve newer messages.
            let unresolved = all.filter { $0.role == "user" && ($0.status == "queued" || $0.status == "dispatching" || $0.status == "dispatched" || $0.status == "processing") }
            if !unresolved.isEmpty {
                let start = statusPollOffset % unresolved.count
                let count = min(5, unresolved.count)
                for offset in 0..<count {
                    let candidate = unresolved[(start + offset) % unresolved.count]
                    if let updated = try? await backend.message(messageID: candidate.messageID),
                       let index = all.firstIndex(where: { $0.messageID == candidate.messageID }) {
                        all[index] = updated
                    }
                    guard version == connectionVersion, !Task.isCancelled else { return }
                }
                statusPollOffset = (start + count) % unresolved.count
            } else {
                statusPollOffset = 0
            }
            // Sending can finish while the detail requests above are suspended.
            all.append(contentsOf: (cache[conversationID] ?? []).filter { existing.insert($0.messageID).inserted })
            all.sort { $0.seq < $1.seq }
            cache[conversationID] = all
            messageCursors[conversationID] = max(cursor, result.nextCursor)
            if selectedID == conversationID {
                messages = all
                if let frame = streamingReply, existing.contains(frame.messageID) { streamingReply = nil }
            }
            // Activity has its own cursor; an unavailable event endpoint must
            // not mark ordinary chat disconnected.
            let eventCursor = (activityCache[conversationID] ?? []).map(\.seq).max() ?? 0
            if let result = try? await backend.events(conversationID: conversationID, after: eventCursor) {
                guard version == connectionVersion, !Task.isCancelled else { return }
                var allEvents = activityCache[conversationID] ?? []
                var known = Set(allEvents.map(\.eventID))
                allEvents.append(contentsOf: result.events.filter { known.insert($0.eventID).inserted })
                allEvents.sort { $0.seq < $1.seq }
                activityCache[conversationID] = allEvents
                if selectedID == conversationID {
                    activities = allEvents
                    activitySyncWarning = nil
                }
            } else if version == connectionVersion, !Task.isCancelled, selectedID == conversationID {
                activitySyncWarning = "过程同步暂时不可用，记录可能不完整。"
            }
            guard version == connectionVersion, !Task.isCancelled else { return }
            connectionText = "已连接"
            saveCache()
            // A successful request shows that connectivity has returned. The
            // original message ID is reused, so the server can deduplicate it.
            await retryOutbox()
        } catch {
            guard version == connectionVersion, !Task.isCancelled else { return }
            connectionText = "暂时无法连接"
        }
    }

    func enqueue(_ text: String) -> Bool {
        guard let conversationID = selectedID else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard text.unicodeScalars.count <= 10_000 else {
            errorText = "消息太长，请分成几条发送。"
            return false
        }
        let item = PendingMessage(conversationID: conversationID, messageID: UUID().uuidString.lowercased(), text: text)
        // Never send a new ID before it can survive an app restart. Keep
        // the user's draft in the composer if it could not be saved.
        outbox.append(item)
        guard saveCache() else {
            outbox.removeLast()
            return false
        }
        startOutboxDelivery()
        return true
    }

    func audioData(mediaID: String) async throws -> Data {
        try await mediaData(mediaID: mediaID)
    }

    func mediaData(mediaID: String) async throws -> Data {
        guard let backend = backend() else { throw APIError(message: "请先设置连接") }
        let version = connectionVersion
        let data = try await backend.media(mediaID: mediaID)
        guard version == connectionVersion, !Task.isCancelled else { throw CancellationError() }
        return data
    }

    private func pendingFileURL(_ message: PendingMessage) -> URL? {
        guard let file = message.attachmentFile, UUID(uuidString: file) != nil,
              let directory = cacheURL?.deletingLastPathComponent() else { return nil }
        return directory.appendingPathComponent("outgoing", isDirectory: true).appendingPathComponent(file)
    }

    private static func writeOutgoingAttachment(_ data: Data, to url: URL) async throws {
        try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }.value
    }

    func sendAttachment(to conversationID: String, data: Data, filename: String, mimeType: String) async {
        guard conversationID == selectedID else {
            errorText = "会话已更换，请重新选择附件。"
            return
        }
        let version = connectionVersion
        guard !data.isEmpty, data.count <= 25 * 1024 * 1024 else {
            errorText = "文件不能为空，大小不能超过 25 MB。"
            return
        }
        let id = UUID().uuidString.lowercased()
        var message = PendingMessage(conversationID: conversationID, messageID: id, text: filename)
        message.attachmentFile = id
        message.filename = filename
        message.mimeType = mimeType
        guard let url = pendingFileURL(message) else { errorText = "无法保存待发送的文件"; return }
        do {
            try await Self.writeOutgoingAttachment(data, to: url)
            guard !Task.isCancelled, version == connectionVersion, conversationID == selectedID else {
                try? FileManager.default.removeItem(at: url)
                if !Task.isCancelled { errorText = "连接或会话已更换，请重新选择附件。" }
                return
            }
            outbox.append(message)
            guard saveCache() else {
                outbox.removeLast()
                try? FileManager.default.removeItem(at: url)
                return
            }
            startOutboxDelivery()
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: url)
        } catch {
            errorText = "无法在手机上准备这个文件，请再试一次。"
        }
    }

    func stopRetrying(messageID: String? = nil) {
        guard let item = outbox.first,
              messageID == nil || item.messageID == messageID else { return }
        cancelOutboxDelivery()
        outbox.removeFirst()
        errorText = nil
        guard saveCache() else {
            outbox.insert(item, at: 0)
            return
        }
        if let url = pendingFileURL(item) { try? FileManager.default.removeItem(at: url) }
        startOutboxDelivery()
    }

    /// Stops the in-flight request but keeps the durable queue entry. The
    /// server might have received it just before cancellation, so a retry
    /// deliberately reuses the same client message ID.
    func cancelActiveDelivery() {
        guard let item = outbox.first, activeDeliveryID == item.messageID else { return }
        cancelOutboxDelivery()
        var paused = item
        paused.automaticRetryBlocked = true
        outbox[0] = paused
        errorText = item.attachmentFile == nil
            ? "已停止发送；是否送达无法确认。可重试或放弃这条消息。"
            : "已停止照片上传；是否送达无法确认。可重试或放弃这张照片。"
        guard saveCache() else { outbox[0] = item; return }
    }

    func retryPending(automatic: Bool = false) async -> Bool {
        guard !outbox.isEmpty, backend() != nil else { return false }
        if automatic && outbox[0].automaticRetryBlocked == true { return false }
        if !automatic && outbox[0].automaticRetryBlocked == true {
            outbox[0].automaticRetryBlocked = false
        }
        // In particular, do not send when persisting the outgoing ID failed.
        guard saveCache() else { return false }
        startOutboxDelivery()
        return true
    }

    /// Starts exactly one serial worker. A photo must finish (or be explicitly
    /// stopped and discarded) before later text is delivered, so the server
    /// receives the conversation in the order the user composed it.
    private func startOutboxDelivery() {
        guard deliveryTask == nil, let first = outbox.first,
              first.automaticRetryBlocked != true, backend() != nil else { return }
        let runID = UUID()
        deliveryRunID = runID
        isDelivering = true
        deliveryTask = Task { [weak self] in
            guard let self else { return }
            await self.deliverOutbox(runID: runID)
        }
    }

    private func cancelOutboxDelivery() {
        deliveryTask?.cancel()
        deliveryTask = nil
        deliveryRunID = nil
        activeDeliveryID = nil
        isDelivering = false
    }

    private func finishOutboxDelivery(runID: UUID) {
        guard deliveryRunID == runID else { return }
        deliveryTask = nil
        deliveryRunID = nil
        activeDeliveryID = nil
        isDelivering = false
    }

    private func deliverOutbox(runID: UUID) async {
        defer { finishOutboxDelivery(runID: runID) }
        while !Task.isCancelled {
            guard deliveryRunID == runID, let item = outbox.first,
                  item.automaticRetryBlocked != true, let backend = backend() else { return }
            let version = connectionVersion
            activeDeliveryID = item.messageID
            do {
                var outgoingFile: URL?
                let receipt: SendResult
                if item.attachmentFile != nil {
                    guard let url = pendingFileURL(item), let filename = item.filename else {
                        throw APIError(message: "手机上找不到待发送的文件")
                    }
                    receipt = try await backend.sendAttachment(
                        conversationID: item.conversationID, messageID: item.messageID,
                        fileURL: url, filename: filename,
                        mimeType: item.mimeType ?? "application/octet-stream"
                    )
                    outgoingFile = url
                } else {
                    receipt = try await backend.send(
                        conversationID: item.conversationID, messageID: item.messageID, text: item.text
                    )
                }
                guard !Task.isCancelled, deliveryRunID == runID, version == connectionVersion,
                      outbox.first?.messageID == item.messageID else { return }
                guard receipt.message.conversationID == item.conversationID,
                      receipt.message.messageID == item.messageID, receipt.message.role == "user" else {
                    throw APIError(message: "电脑端回复的消息编号不匹配，请检查连接。")
                }
                var history = cache[item.conversationID] ?? []
                if !history.contains(where: { $0.messageID == item.messageID }) {
                    history.append(receipt.message)
                    history.sort { $0.seq < $1.seq }
                    cache[item.conversationID] = history
                    if selectedID == item.conversationID { messages = history }
                }
                outbox.removeFirst()
                // Persist the acknowledgement before deleting a local attachment.
                // If this fails, keep both the ID and file for a safe retry.
                guard saveCache() else {
                    outbox.insert(item, at: 0)
                    return
                }
                if let outgoingFile { try? FileManager.default.removeItem(at: outgoingFile) }
                errorText = nil
                connectionText = "已连接"
                // Refresh independently: a slow poll must never hold the queue or keyboard.
                Task { await refreshMessages() }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, deliveryRunID == runID, version == connectionVersion,
                      outbox.first?.messageID == item.messageID else { return }
                var updated = item
                if let error = error as? APIError {
                    updated.automaticRetryBlocked = !error.retryable
                    errorText = error.retryable ? "发送结果尚未确认，连接恢复后会重试。" : error.message
                } else if error is URLError {
                    updated.automaticRetryBlocked = false
                    connectionText = "暂时无法连接"
                    errorText = "发送结果尚未确认，连接恢复后会重试。"
                } else {
                    updated.automaticRetryBlocked = true
                    errorText = "发送未完成，请检查消息或文件后重试。"
                }
                outbox[0] = updated
                saveCache()
                return
            }
        }
    }
}
