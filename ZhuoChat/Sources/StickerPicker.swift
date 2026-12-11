import Foundation
import SwiftUI
import UIKit

struct ChatSticker: Identifiable, Hashable {
    let resourceName: String
    let filename: String
    let title: String

    var id: String { resourceName }

    private var resourceURL: URL? {
        Bundle.main.url(forResource: resourceName, withExtension: "jpg")
            ?? Bundle.main.url(forResource: resourceName, withExtension: "jpg", subdirectory: "Stickers")
    }

    var previewImage: UIImage? {
        guard let resourceURL else { return nil }
        return UIImage(contentsOfFile: resourceURL.path)
    }

    func imageData() throws -> Data {
        guard let resourceURL else { throw APIError(message: "表情包资源不存在") }
        return try Data(contentsOf: resourceURL)
    }

    static let all: [ChatSticker] = [
        ChatSticker(resourceName: "sticker-001", filename: "001-要爱.jpg", title: "要爱"),
        ChatSticker(resourceName: "sticker-002", filename: "002-笑.jpg", title: "笑"),
        ChatSticker(resourceName: "sticker-003", filename: "003-摸摸头.jpg", title: "摸摸头"),
        ChatSticker(resourceName: "sticker-004", filename: "004-啊这.jpg", title: "啊这"),
        ChatSticker(resourceName: "sticker-005", filename: "005-拿刀.jpg", title: "拿刀"),
        ChatSticker(resourceName: "sticker-006", filename: "006-得意.jpg", title: "得意"),
        ChatSticker(resourceName: "sticker-007", filename: "007-懵.jpg", title: "懵"),
        ChatSticker(resourceName: "sticker-008", filename: "008-潜伏.jpg", title: "潜伏"),
        ChatSticker(resourceName: "sticker-009", filename: "009-望着你.jpg", title: "望着你"),
        ChatSticker(resourceName: "sticker-010", filename: "010-揉揉.jpg", title: "揉揉"),
        ChatSticker(resourceName: "sticker-011", filename: "011-抱手机.jpg", title: "抱手机"),
        ChatSticker(resourceName: "sticker-012", filename: "012-上头.jpg", title: "上头"),
        ChatSticker(resourceName: "sticker-013", filename: "013-要咬人.jpg", title: "要咬人"),
        ChatSticker(resourceName: "sticker-014", filename: "014-震惊.jpg", title: "震惊"),
        ChatSticker(resourceName: "sticker-015", filename: "015-委屈.jpg", title: "委屈"),
        ChatSticker(resourceName: "sticker-016", filename: "016-喜欢.jpg", title: "喜欢"),
        ChatSticker(resourceName: "sticker-017", filename: "017-看呆.jpg", title: "看呆"),
        ChatSticker(resourceName: "sticker-018", filename: "018-走神.jpg", title: "走神"),
        ChatSticker(resourceName: "sticker-019", filename: "019-扑.jpg", title: "扑"),
        ChatSticker(resourceName: "sticker-020", filename: "020-被安慰.jpg", title: "被安慰"),
        ChatSticker(resourceName: "sticker-021", filename: "021-抱住.jpg", title: "抱住"),
        ChatSticker(resourceName: "sticker-022", filename: "022-击掌.jpg", title: "击掌")
    ]
}

struct StickerPicker: View {
    @Environment(\.dismiss) private var dismiss
    let onSelect: (ChatSticker) -> Void

    private let columns = [GridItem(.adaptive(minimum: 78), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(ChatSticker.all) { sticker in
                        Button {
                            onSelect(sticker)
                            dismiss()
                        } label: {
                            VStack(spacing: 6) {
                                if let image = sticker.previewImage {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(height: 72)
                                } else {
                                    Image(systemName: "exclamationmark.triangle")
                                        .frame(height: 72)
                                }
                                Text(sticker.title)
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("发送表情包：\(sticker.title)")
                    }
                }
                .padding()
            }
            .navigationTitle("表情包")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
