import Foundation

/// A display-only projection. The original message, its ID, and its reply
/// anchor remain intact for sync and for matching the turn's tool events.
struct AssistantReply {
    private static let header = "💭 **Reasoning:**\n```\n"
    let thought: String?
    let paragraphs: [String]

    static func completedParagraphs(in text: String) -> [String] {
        AssistantReply(text, isStreaming: true).paragraphs
    }

    static func visibleThought(_ value: String) -> String {
        var text = value
        if let marker = text.range(of: #"\n_\.\.\. \([0-9]+ more lines\)_$"#, options: .regularExpression) {
            text.replaceSubrange(marker, with: "\n（原消息中的思考内容已截断）")
        }
        return text
    }

    static func legacyThought(in text: String) -> String? {
        guard text.hasPrefix("💭 **Reasoning:**") else { return nil }
        return legacyParts(text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n"))?.thought
    }

    init(_ text: String, isStreaming: Bool = false) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if let parts = Self.legacyParts(normalized) {
            thought = parts.thought
            paragraphs = Self.split(parts.body, isStreaming: isStreaming)
        } else if isStreaming && normalized.hasPrefix(Self.header) {
            // A snapshot can end halfway through the gateway's prefix.
            thought = nil
            paragraphs = []
        } else {
            thought = nil
            paragraphs = Self.split(normalized, isStreaming: isStreaming)
        }
    }

    // Older gateways prepend this exact display block to assistant text.
    // Never remove an ordinary quote, an embedded example, or a lone fence.
    private static func legacyParts(_ text: String) -> (thought: String, body: String)? {
        guard text.hasPrefix(header) else { return nil }
        let content = text.dropFirst(header.count)
        guard let end = content.range(of: "\n```\n\n") else { return nil }
        let thought = String(content[..<end.lowerBound])
        let body = String(content[end.upperBound...])
        guard !thought.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !thought.contains("\n```") else { return nil }
        return (visibleThought(thought), body)
    }

    // A single newline stays inside the bubble. Blank lines in fenced code,
    // indented continuations, and loose Markdown lists stay together too.
    private static func split(_ text: String, isStreaming: Bool) -> [String] {
        guard text.contains("\n") else {
            return isStreaming || text.trimmingCharacters(in: .whitespaces).isEmpty ? [] : [text]
        }
        var result: [String] = []
        var lines: [String] = []
        var blanks: [String] = []
        var fence: String?
        var inList = false
        var quoted = false
        let rawLines = text.components(separatedBy: "\n")
        for (index, line) in rawLines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                lines.append(line)
                if let marker = open.first, trimmed.hasPrefix(open), trimmed.allSatisfy({ $0 == marker }) {
                    fence = nil
                }
                continue
            }
            if trimmed.isEmpty {
                if !lines.isEmpty { blanks.append(line) }
                continue
            }
            let indented = line.hasPrefix("  ") || line.hasPrefix("\t")
            let isQuote = trimmed.hasPrefix(">")
            let isListItem = trimmed.range(
                of: #"^(?:[-*+]\s+|•|[0-9]{1,9}[.)]\s+|[0-9一二三四五六七八九十]{1,9}[、）])"#,
                options: .regularExpression
            ) != nil
            if !blanks.isEmpty {
                // Wait for enough input to distinguish "2." from a new
                // paragraph. A list must never flash and then disappear.
                if isStreaming && inList && index == rawLines.count - 1 &&
                    trimmed.range(of: #"^(?:[-*+]|[0-9一二三四五六七八九十]{1,9}[.)]?)$"#,
                                  options: .regularExpression) != nil {
                    return result
                }
                if (inList && (isListItem || indented)) || (quoted && isQuote) {
                    lines.append(contentsOf: blanks)
                } else {
                    result.append(lines.joined(separator: "\n"))
                    lines.removeAll(keepingCapacity: true)
                    inList = false
                }
                blanks.removeAll(keepingCapacity: true)
            }
            inList = isListItem || (inList && indented)
            quoted = isQuote
            if let first = trimmed.first, first == "`" || first == "~" {
                let marker = trimmed.prefix(while: { $0 == first })
                if marker.count >= 3 { fence = String(marker) }
            }
            lines.append(line)
        }
        // A trailing newline creates one empty component. A second one
        // completes the previous paragraph, unless a block may continue.
        let boundary = blanks.count >= 2 && !inList && !quoted && fence == nil
        if !lines.isEmpty && (!isStreaming || boundary) {
            result.append(lines.joined(separator: "\n"))
        }
        return result
    }
}
