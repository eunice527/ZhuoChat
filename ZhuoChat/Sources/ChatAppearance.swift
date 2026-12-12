import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class ChatAppearance: ObservableObject {
    @Published var systemHex: String { didSet { UserDefaults.standard.set(systemHex, forKey: "appearance.systemColor") } }
    @Published var backgroundHex: String { didSet { UserDefaults.standard.set(backgroundHex, forKey: "appearance.background") } }
    @Published var userBubbleHex: String { didSet { UserDefaults.standard.set(userBubbleHex, forKey: "appearance.userBubble") } }
    @Published var zhuoBubbleHex: String { didSet { UserDefaults.standard.set(zhuoBubbleHex, forKey: "appearance.zhuoBubble") } }
    @Published var bubbleOpacity: Double { didSet { UserDefaults.standard.set(bubbleOpacity, forKey: "appearance.opacity") } }
    @Published var bubbleRadius: Double { didSet { UserDefaults.standard.set(bubbleRadius, forKey: "appearance.radius") } }
    @Published private(set) var backgroundPhoto: UIImage? = nil
    @Published private(set) var avatarPhoto: UIImage? = nil
    @Published private(set) var userAvatarPhoto: UIImage? = nil

    init() {
        let defaults = UserDefaults.standard
        systemHex = defaults.string(forKey: "appearance.systemColor") ?? "B5D9DC"
        backgroundHex = defaults.string(forKey: "appearance.background") ?? ""
        userBubbleHex = defaults.string(forKey: "appearance.userBubble") ?? ""
        zhuoBubbleHex = defaults.string(forKey: "appearance.zhuoBubble") ?? ""
        bubbleOpacity = defaults.object(forKey: "appearance.opacity") as? Double ?? 1
        bubbleRadius = defaults.object(forKey: "appearance.radius") as? Double ?? 12
        if let url = photoURL, let data = try? Data(contentsOf: url) { backgroundPhoto = UIImage(data: data) }
        if let url = avatarURL, let data = try? Data(contentsOf: url) { avatarPhoto = UIImage(data: data) }
        if let url = userAvatarURL, let data = try? Data(contentsOf: url) { userAvatarPhoto = UIImage(data: data) }
    }

    var systemColor: Color {
        AppearanceColor.color(systemHex, fallback: .systemTeal)
    }

    private var photoURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ZhuoChat", isDirectory: true)
            .appendingPathComponent("background.jpg")
    }

    private var avatarURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ZhuoChat", isDirectory: true)
            .appendingPathComponent("avatar.jpg")
    }

    private var userAvatarURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ZhuoChat", isDirectory: true)
            .appendingPathComponent("user-avatar.jpg")
    }

    func setPhoto(data: Data) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048
              ] as CFDictionary),
              let encoded = UIImage(cgImage: image).jpegData(compressionQuality: 0.85),
              let url = photoURL else { throw APIError(message: "这张图片无法读取") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        backgroundPhoto = UIImage(data: encoded)
    }

    func removePhoto() throws {
        if let url = photoURL, FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        backgroundPhoto = nil
    }

    func setAvatar(data: Data) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 512
              ] as CFDictionary),
              let encoded = UIImage(cgImage: image).jpegData(compressionQuality: 0.85),
              let url = avatarURL else { throw APIError(message: "这张图片无法读取") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        avatarPhoto = UIImage(data: encoded)
    }

    func removeAvatar() throws {
        if let url = avatarURL, FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        avatarPhoto = nil
    }

    func setUserAvatar(data: Data) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 512
              ] as CFDictionary),
              let encoded = UIImage(cgImage: image).jpegData(compressionQuality: 0.85),
              let url = userAvatarURL else { throw APIError(message: "这张图片无法读取") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        userAvatarPhoto = UIImage(data: encoded)
    }

    func removeUserAvatar() throws {
        if let url = userAvatarURL, FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        userAvatarPhoto = nil
    }
}

enum AppearanceColor {
    static func color(_ hex: String, fallback: UIColor) -> Color {
        guard hex.count == 6, let value = UInt64(hex, radix: 16) else { return Color(uiColor: fallback) }
        return Color(red: Double((value >> 16) & 255) / 255,
                     green: Double((value >> 8) & 255) / 255,
                     blue: Double(value & 255) / 255)
    }

    static func hex(_ color: Color) -> String? {
        let ui = UIColor(color)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard ui.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "%02X%02X%02X", byte(red), byte(green), byte(blue))
    }
}

/// Produces a chat-friendly copy of a still photo before it enters the
/// durable outgoing queue. The original remains untouched in Photos.
enum ChatPhotoOptimizer {
    struct PreparedPhoto {
        let data: Data
        let filename: String
        let mimeType: String
        let wasOptimized: Bool
    }

    private static let maximumPixelSize = 2048
    private static let passthroughByteCount = 1_500_000
    private static let jpegQuality: CGFloat = 0.82

    static func prepareForUpload(_ data: Data, sendOriginal: Bool = false) async throws -> PreparedPhoto {
        try await Task.detached(priority: .userInitiated) {
            try Self.prepareSynchronously(data, sendOriginal: sendOriginal)
        }.value
    }

    private static func prepareSynchronously(_ data: Data, sendOriginal: Bool) throws -> PreparedPhoto {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), type.conforms(to: .image) else {
            throw APIError(message: "无法识别这张照片的格式")
        }

        let original = PreparedPhoto(
            data: data,
            filename: "照片." + (type.preferredFilenameExtension ?? "jpg"),
            mimeType: type.preferredMIMEType ?? "application/octet-stream",
            wasOptimized: false
        )

        // "Original" asks Photos for its current representation and sends it
        // unchanged. It may still be rejected by the server's 25 MB limit.
        guard !sendOriginal else { return original }

        // Animated formats must stay intact; a single thumbnail would discard
        // all frames. Small stills are already quick to send and retain their
        // source encoding.
        guard CGImageSourceGetCount(source) == 1 else { return original }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        guard data.count > passthroughByteCount || max(width, height) > maximumPixelSize else {
            return original
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return original
        }
        try Task.checkCancellation()

        // Keep PNG screenshots crisp as well as preserving transparency.
        let outputType: UTType = hasAlpha(thumbnail) || type == .png ? .png : .jpeg
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, outputType.identifier as CFString, 1, nil
        ) else { return original }
        let destinationOptions: [CFString: Any] = outputType == .jpeg
            ? [kCGImageDestinationLossyCompressionQuality: jpegQuality]
            : [:]
        CGImageDestinationAddImage(destination, thumbnail, destinationOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length < data.count else {
            return original
        }
        try Task.checkCancellation()
        return PreparedPhoto(
            data: output as Data,
            filename: "照片." + (outputType.preferredFilenameExtension ?? "jpg"),
            mimeType: outputType.preferredMIMEType ?? "image/jpeg",
            wasOptimized: true
        )
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast:
            return true
        default:
            return false
        }
    }
}
