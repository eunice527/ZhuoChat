import SwiftUI
import UIKit

/// A multiline composer whose keyboard Return key sends the message.
/// The keyboard accessory inserts a newline without consuming a place in the chat bar.
struct MessageComposer: View {
    @Binding var text: String
    var isEnabled: Bool
    var onSend: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text("给琢发消息")
                    .foregroundStyle(.secondary)
                    .padding(.leading, 9)
                    .padding(.top, 8)
                    .allowsHitTesting(false)
            }
            SendingTextView(text: $text, isEnabled: isEnabled, onSend: onSend)
        }
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(uiColor: .separator), lineWidth: 0.5))
        .opacity(isEnabled ? 1 : 0.6)
    }
}

private struct SendingTextView: UIViewRepresentable {
    @Binding var text: String
    var isEnabled: Bool
    var onSend: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UITextView {
        let view = ComposerTextView()
        view.delegate = context.coordinator
        context.coordinator.textView = view
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 8, left: 5, bottom: 8, right: 5)
        view.isScrollEnabled = true
        view.returnKeyType = .send
        view.enablesReturnKeyAutomatically = false
        view.accessibilityLabel = "给琢发消息"
        view.accessibilityHint = "键盘发送键发送消息；键盘上方的换行按钮插入新行。"

        let toolbar = UIToolbar()
        toolbar.sizeToFit()
        toolbar.items = [
            UIBarButtonItem(title: "换行", style: .plain,
                            target: context.coordinator, action: #selector(Coordinator.insertNewline)),
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
        ]
        view.inputAccessoryView = toolbar
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        // Replacing text during marked-text composition breaks Chinese input.
        if view.markedTextRange == nil && view.text != text { view.text = text }
        view.isEditable = isEnabled
        view.accessibilityValue = text
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 180
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: min(max(size.height, 38), 130))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: SendingTextView
        weak var textView: UITextView?
        private var insertingNewline = false

        init(parent: SendingTextView) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            textView.invalidateIntrinsicContentSize()
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange,
                      replacementText replacement: String) -> Bool {
            // Do not interpret the return used to complete an IME candidate as send.
            let isPasting = (textView as? ComposerTextView)?.isPastingText ?? false
            if replacement == "\n" && !insertingNewline && !isPasting && textView.markedTextRange == nil {
                guard parent.isEnabled else { return false }
                parent.onSend()
                return false
            }
            return true
        }

        @objc func insertNewline() {
            guard parent.isEnabled, let textView else { return }
            insertingNewline = true
            textView.insertText("\n")
            insertingNewline = false
            parent.text = textView.text
        }
    }
}

/// A paste consisting only of a newline is still content, not the Send key.
private final class ComposerTextView: UITextView {
    private(set) var isPastingText = false

    override func paste(_ sender: Any?) {
        isPastingText = true
        defer { isPastingText = false }
        super.paste(sender)
    }
}
