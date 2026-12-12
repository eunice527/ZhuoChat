import SwiftUI
import UIKit

/// Limit explicit dismissal to this chat's UITextView, even when SwiftUI
/// hasn't picked up the UIKit first responder yet.
final class ComposerKeyboard {
    fileprivate weak var textView: UITextView?

    @MainActor func dismiss() {
        guard let textView, textView.isFirstResponder else { return }
        textView.resignFirstResponder()
    }
}

/// A multiline composer whose keyboard Return key sends the message.
/// Long-press the text view to insert a newline from its system edit menu.
struct MessageComposer: View {
    @Binding var text: String
    let keyboard: ComposerKeyboard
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
            SendingTextView(text: $text, keyboard: keyboard, onSend: onSend)
        }
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(uiColor: .separator), lineWidth: 0.5))
    }
}

private struct SendingTextView: UIViewRepresentable {
    @Binding var text: String
    let keyboard: ComposerKeyboard
    var onSend: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UITextView {
        let view = ComposerTextView()
        view.delegate = context.coordinator
        keyboard.textView = view
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 8, left: 5, bottom: 8, right: 5)
        view.isScrollEnabled = true
        view.keyboardDismissMode = .none
        view.returnKeyType = .send
        view.enablesReturnKeyAutomatically = false
        view.accessibilityLabel = "给琢发消息"
        view.accessibilityHint = "键盘发送键发送消息；长按输入框可在编辑菜单中选择换行。"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        // Typing and background refreshes both run this method. Neither
        // should change editability or move the first responder.
        // Replacing text during marked-text composition breaks Chinese input.
        if view.markedTextRange == nil && view.text != text { view.text = text }
        view.accessibilityValue = text
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 180
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: min(max(size.height, 38), 130))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: SendingTextView
        private var insertingNewline = false

        init(parent: SendingTextView) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            textView.invalidateIntrinsicContentSize()
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            let insertNewline = UIAction(title: "换行", image: UIImage(systemName: "return")) { [weak self] _ in
                self?.insertNewline()
            }
            return UIMenu(children: suggestedActions + [insertNewline])
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange,
                      replacementText replacement: String) -> Bool {
            // Do not interpret the return used to complete an IME candidate as send.
            let isPasting = (textView as? ComposerTextView)?.isPastingText ?? false
            if replacement == "\n" && !insertingNewline && !isPasting && textView.markedTextRange == nil {
                parent.onSend()
                return false
            }
            return true
        }

        private func insertNewline() {
            guard let textView = parent.keyboard.textView else { return }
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
