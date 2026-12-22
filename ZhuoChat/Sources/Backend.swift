import Foundation
import Security

struct Conversation: Codable, Identifiable, Hashable {
    let conversationID: String
    let createdAt: String
    var id: String { conversationID }

    enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case createdAt = "created_at"
    }
}

struct ChatMessage: Codable, Identifiable, Hashable {
    let conversationID: String
    let messageID: String
    let seq: Int
    let role: String
    let text: String
    let createdAt: String
    let status: String?
    let kind: String?
    let mediaID: String?
    let mimeType: String?
    let transcript: String?
    let filename: String?
    let replyToMessageID: String?
    var id: String { messageID }

    enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case messageID = "message_id"
        case seq, role, text, status, kind, transcript, filename
        case mediaID = "media_id"
        case mimeType = "mime_type"
        case createdAt = "created_at"
        case replyToMessageID = "reply_to_message_id"
    }
}

// Activity is display-only. It never becomes a user message or model input.
struct ActivityEvent: Codable, Identifiable, Hashable {
    let eventID: String
    let seq: Int
    let conversationID: String
    let type: String
    let messageID: String?
    let turnID: String?
    let toolCallID: String?
    let toolName: String?
    let status: String?
    let title: String
    let detail: String?
    let createdAt: String
    // Optional values come from the adapter and are never inferred by the UI.
    let source: String?
    let sessionID: String?
    let parentSessionID: String?
    let apiRequestID: String?
    let iteration: Int?
    let completeness: String?
    let durationMs: Int?
    let toolArgsPreview: String?
    let toolResultPreview: String?
    var id: String { eventID }

    enum CodingKeys: String, CodingKey {
        case seq, type, status, title, detail, source, iteration, completeness
        case eventID = "event_id"
        case conversationID = "conversation_id"
        case messageID = "message_id"
        case turnID = "turn_id"
        case toolCallID = "tool_call_id"
        case toolName = "tool_name"
        case createdAt = "created_at"
        case sessionID = "session_id"
        case parentSessionID = "parent_session_id"
        case apiRequestID = "api_request_id"
        case durationMs = "duration_ms"
        case toolArgsPreview = "tool_args_preview"
        case toolResultPreview = "tool_result_preview"
    }
}

// Ephemeral, display-only records. These never enter chat history or the outbox.
struct ChatReflection: Decodable, Identifiable, Equatable {
    enum Kind: String, Decodable, Hashable { case thought, memory }
    enum Source: String, Decodable { case dialogue, ob, history }
    enum Status: String, Decodable { case saved, offered }

    let id: UUID
    let kind: Kind
    let source: Source
    let status: Status
    let text: String
    let createdAt: String
    let originMessageID: String?
    let offeredAt: String?
    let offeredMessageID: String?

    // A previously seen thought can be offered on a later turn.
    var readKey: String { id.uuidString + "." + status.rawValue }

    enum CodingKeys: String, CodingKey {
        case id, kind, source, status, text
        case createdAt = "created_at"
        case originMessageID = "origin_message_id"
        case offeredAt = "offered_at"
        case offeredMessageID = "offered_message_id"
    }
}
private struct ReflectionList: Decodable {
    let conversationID: String
    let items: [ChatReflection]

    enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case items
    }
}

struct ReplySnapshot: Decodable {
    let cursor: String
    let preview: ChatMessage?
    let final: ChatMessage?
}

struct ActivityList: Decodable {
    let events: [ActivityEvent]
    let nextCursor: Int
    enum CodingKeys: String, CodingKey {
        case events
        case nextCursor = "next_cursor"
    }
}

struct ConversationList: Decodable { let conversations: [Conversation] }
struct MessageList: Decodable {
    let messages: [ChatMessage]
    let nextCursor: Int
    enum CodingKeys: String, CodingKey {
        case messages
        case nextCursor = "next_cursor"
    }
}
struct SendResult: Decodable { let message: ChatMessage; let duplicate: Bool }
struct MessageDetail: Decodable { let message: ChatMessage }
struct APNsDeviceRegistration: Encodable {
    let deviceToken: String
    let environment: String
    let enabled: Bool

    enum CodingKeys: String, CodingKey {
        case deviceToken = "device_token"
        case environment, enabled
    }
}
struct APNsDeviceRegistrationResult: Decodable { let registered: Bool }

struct SendPayload: Encodable {
    let conversationID: String
    let clientMessageID: String
    let text: String
    enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
        case clientMessageID = "client_message_id"
        case text
    }
}

struct APIError: LocalizedError {
    let message: String
    let statusCode: Int?
    // True only when the same request ID may safely be retried after an
    // uncertain transport or transient server failure.
    let retryable: Bool
    init(message: String, retryable: Bool = false, statusCode: Int? = nil) {
        self.message = message
        self.retryable = retryable
        self.statusCode = statusCode
    }
    var errorDescription: String? { message }
}

// Keep credentials inside the configured endpoint's origin. URLSession's
// redirect defaults must not decide whether a bearer token is forwarded.
private final class SameOriginRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let original = task.originalRequest, let from = original.url,
              let to = request.url, Self.sameOrigin(from, to),
              original.httpMethod?.uppercased() == request.httpMethod?.uppercased() else {
            completionHandler(nil)
            return
        }
        var redirected = request
        redirected.setValue(original.value(forHTTPHeaderField: "Authorization"),
                            forHTTPHeaderField: "Authorization")
        completionHandler(redirected)
    }

    private static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        guard let left = URLComponents(url: a, resolvingAgainstBaseURL: false),
              let right = URLComponents(url: b, resolvingAgainstBaseURL: false),
              left.user == nil, left.password == nil, right.user == nil, right.password == nil,
              let scheme = left.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"), right.scheme?.lowercased() == scheme,
              let host = left.host?.lowercased(), !host.isEmpty,
              right.host?.lowercased() == host else { return false }
        let standardPort = scheme == "https" ? 443 : 80
        return (left.port ?? standardPort) == (right.port ?? standardPort)
    }
}

struct Backend {
    // Shared session preserves the redirect guard for JSON, media and uploads.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration, delegate: SameOriginRedirectDelegate(), delegateQueue: nil)
    }()
    let baseURL: URL
    let token: String
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    static func isAllowedServerURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(),
              !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return false }
        if scheme == "https" { return true }
        // Loopback HTTP is solely for local simulator/development tests; an
        // iPhone cannot use its own loopback to reach the Windows computer.
        return scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
    }

    init(baseURL: URL, token: String) {
        self.baseURL = baseURL
        self.token = token
    }

    private func request<T: Decodable>(
        _ method: String, path: [String], query: [URLQueryItem] = [], body: Data? = nil
    ) async throws -> T {
        let endpoint = path.reduce(baseURL) { $0.appendingPathComponent($1) }
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw APIError(message: "服务器地址不正确")
        }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw APIError(message: "服务器地址不正确") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.timeoutInterval = 20
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw APIError(message: "服务器没有返回有效响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { throw APIError(message: "连接凭证不正确", statusCode: 401) }
            throw APIError(message: "服务器返回错误（\(http.statusCode)）",
                           retryable: http.statusCode == 408 || http.statusCode == 429 || http.statusCode >= 500,
                           statusCode: http.statusCode)
        }
        do { return try decoder.decode(T.self, from: data) }
        // The server may already have accepted the request. Retrying uses the same ID.
        catch { throw APIError(message: "服务器回复格式暂时无法识别", retryable: true) }
    }

    func replySnapshot(conversationID: String, after: String) async throws -> ReplySnapshot {
        try await request("GET", path: ["v1", "stream"], query: [
            URLQueryItem(name: "conversation_id", value: conversationID),
            URLQueryItem(name: "after", value: after)
        ])
    }

    func conversations() async throws -> [Conversation] {
        let result: ConversationList = try await request("GET", path: ["v1", "conversations"])
        return result.conversations
    }

    func createConversation(id: String) async throws -> Conversation {
        let body = try encoder.encode(["client_conversation_id": id])
        let result: Conversation = try await request("POST", path: ["v1", "conversations"], body: body)
        guard result.conversationID == id else {
            throw APIError(message: "电脑端返回了不同的会话编号，请检查通道版本后重试。")
        }
        return result
    }

    func messages(conversationID: String, after: Int) async throws -> MessageList {
        try await request("GET", path: ["v1", "messages"], query: [
            URLQueryItem(name: "conversation_id", value: conversationID),
            URLQueryItem(name: "after", value: String(after))
        ])
    }

    func registerAPNsDevice(deviceToken: String, environment: String, enabled: Bool) async throws {
        let payload = APNsDeviceRegistration(deviceToken: deviceToken, environment: environment, enabled: enabled)
        let result: APNsDeviceRegistrationResult = try await request(
            "POST", path: ["v1", "push-devices", "apns"], body: encoder.encode(payload)
        )
        guard result.registered == enabled else {
            throw APIError(message: enabled ? "电脑端未确认注册这台设备。" : "电脑端未确认关闭通知。")
        }
    }


    func events(conversationID: String, after: Int) async throws -> ActivityList {
        let page: ActivityList = try await request("GET", path: ["v1", "events"], query: [
            URLQueryItem(name: "conversation_id", value: conversationID),
            URLQueryItem(name: "after", value: String(after))
        ])
        // The activity cursor is independent of messages. A wrong-room or
        // incomplete page must not push it past a later memory or tool event.
        var cursor = after
        for event in page.events {
            guard event.conversationID == conversationID, event.seq > cursor else {
                throw APIError(message: "过程记录与当前会话不匹配")
            }
            cursor = event.seq
        }
        guard cursor == page.nextCursor else { throw APIError(message: "过程记录分页不完整") }
        return page
    }

    func reflections(conversationID: String) async throws -> [ChatReflection] {
        let result: ReflectionList = try await request("GET", path: ["v1", "reflections"], query: [
            URLQueryItem(name: "conversation_id", value: conversationID)
        ])
        guard result.conversationID == conversationID,
              Set(result.items.map(\.id)).count == result.items.count else {
            throw APIError(message: "念头与记忆信息不匹配")
        }
        return result.items
    }

    func media(mediaID: String) async throws -> Data {
        guard UUID(uuidString: mediaID) != nil else { throw APIError(message: "文件标识不正确") }
        let url = ["v1", "media", mediaID].reduce(baseURL) { $0.appendingPathComponent($1) }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty else {
            throw APIError(message: "文件暂时无法加载")
        }
        return data
    }
    func message(messageID: String) async throws -> ChatMessage {
        let detail: MessageDetail = try await request("GET", path: ["v1", "messages", messageID])
        return detail.message
    }
    func send(conversationID: String, messageID: String, text: String) async throws -> SendResult {
        let payload = SendPayload(conversationID: conversationID, clientMessageID: messageID, text: text)
        return try await request("POST", path: ["v1", "messages"], body: encoder.encode(payload))
    }

    func sendAttachment(conversationID: String, messageID: String, fileURL: URL,
                        filename: String, mimeType: String) async throws -> SendResult {
        let values = try fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize,
              size > 0, size <= 25 * 1024 * 1024 else {
            throw APIError(message: "文件不能为空，大小不能超过 25 MB")
        }
        let endpoint = ["v1", "attachments"].reduce(baseURL) { $0.appendingPathComponent($1) }
        let boundary = "ZhuoBoundary-\(UUID().uuidString)"
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 120
        // Keep names as Unicode but strip header delimiters and path separators.
        let safeName = String(filename.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) || $0 == "\"" || $0 == "\\" || $0 == "/" ? "_" : String($0)
        }.joined().prefix(180))
        let safeType = mimeType.contains("\r") || mimeType.contains("\n") ? "application/octet-stream" : mimeType
        let bodyURL = try await Self.makeAttachmentBody(
            boundary: boundary, conversationID: conversationID, messageID: messageID,
            fileURL: fileURL, filename: safeName, mimeType: safeType
        )
        defer { try? FileManager.default.removeItem(at: bodyURL) }
        try Task.checkCancellation()
        let (responseData, response) = try await Self.session.upload(for: request, fromFile: bodyURL)
        guard let http = response as? HTTPURLResponse else { throw APIError(message: "服务器没有返回有效响应") }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { throw APIError(message: "连接凭证不正确") }
            if http.statusCode == 413 { throw APIError(message: "文件太大，请选择 25 MB 以内的文件") }
            throw APIError(message: "服务器返回错误（\(http.statusCode)）",
                           retryable: http.statusCode == 408 || http.statusCode == 429 || http.statusCode >= 500)
        }
        do { return try decoder.decode(SendResult.self, from: responseData) }
        catch { throw APIError(message: "服务器回复格式暂时无法识别", retryable: true) }
    }

    /// Builds multipart on disk so a large attachment is never read into the
    /// main actor and copied again into an in-memory HTTP body.
    private static func makeAttachmentBody(
        boundary: String, conversationID: String, messageID: String,
        fileURL: URL, filename: String, mimeType: String
    ) async throws -> URL {
        let header = [
            "--\(boundary)",
            "Content-Disposition: form-data; name=\"conversation_id\"",
            "", conversationID,
            "--\(boundary)",
            "Content-Disposition: form-data; name=\"client_message_id\"",
            "", messageID,
            "--\(boundary)",
            "Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"",
            "Content-Type: \(mimeType)",
            "", ""
        ].joined(separator: "\r\n")
        let footer = "\r\n--\(boundary)--\r\n"
        let bodyURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZhuoChat-upload-\(UUID().uuidString).multipart")
        let headerData = Data(header.utf8)
        let footerData = Data(footer.utf8)
        return try await Task.detached(priority: .utility) {
            let fileManager = FileManager.default
            guard fileManager.createFile(atPath: bodyURL.path, contents: nil) else {
                throw APIError(message: "无法准备上传文件")
            }
            var finished = false
            defer {
                if !finished { try? fileManager.removeItem(at: bodyURL) }
            }
            let destination = try FileHandle(forWritingTo: bodyURL)
            defer { try? destination.close() }
            let source = try FileHandle(forReadingFrom: fileURL)
            defer { try? source.close() }

            try Task.checkCancellation()
            try destination.write(contentsOf: headerData)
            while let chunk = try source.read(upToCount: 64 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                try destination.write(contentsOf: chunk)
            }
            try destination.write(contentsOf: footerData)
            finished = true
            return bodyURL
        }.value
    }
}

enum Credentials {
    private static let service = "ZhuoChat.server"
    private static let account = "token"

    static func load() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let token = String(data: data, encoding: .utf8) else { return "" }
        return token
    }

    static func save(_ token: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if token.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw APIError(message: "无法删除连接凭证")
            }
            return
        }
        let data = Data(token.utf8)
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
                throw APIError(message: "无法保存连接凭证")
            }
        } else if status != errSecSuccess {
            throw APIError(message: "无法保存连接凭证")
        }
    }
}
