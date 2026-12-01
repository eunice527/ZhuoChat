import SwiftUI
import UIKit
import ImageIO

@MainActor
final class ChatAppearance: ObservableObject {
    @Published var systemHex: String { didSet { UserDefaults.standard.set(systemHex, forKey: "appearance.systemColor") } }
    @Published var backgroundHex: String { didSet { UserDefaults.standard.set(backgroundHex, forKey: "appearance.background") } }
    @Published var userBubbleHex: String { didSet { UserDefaults.standard.set(userBubbleHex, forKey: "appearance.userBubble") } }
    @Published var zhuoBubbleHex: String { didSet { UserDefaults.standard.set(zhuoBubbleHex, forKey: "appearance.zhuoBubble") } }
    @Published var bubbleOpacity: Double { didSet { UserDefaults.standard.set(bubbleOpacity, forKey: "appearance.opacity") } }
    @Published var bubbleRadius: Double { didSet { UserDefaults.standard.set(bubbleRadius, forKey: "appearance.radius") } }
    @Published private(set) var backgroundPhoto: UIImage? = nil

    init() {
        let defaults = UserDefaults.standard
        systemHex = defaults.string(forKey: "appearance.systemColor") ?? "B5D9DC"
        backgroundHex = defaults.string(forKey: "appearance.background") ?? ""
        userBubbleHex = defaults.string(forKey: "appearance.userBubble") ?? ""
        zhuoBubbleHex = defaults.string(forKey: "appearance.zhuoBubble") ?? ""
        bubbleOpacity = defaults.object(forKey: "appearance.opacity") as? Double ?? 1
        bubbleRadius = defaults.object(forKey: "appearance.radius") as? Double ?? 12
        if let url = photoURL, let data = try? Data(contentsOf: url) { backgroundPhoto = UIImage(data: data) }
    }

    var systemColor: Color {
        AppearanceColor.color(systemHex, fallback: .systemTeal)
    }

    private var photoURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ZhuoChat", isDirectory: true)
            .appendingPathComponent("background.jpg")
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
