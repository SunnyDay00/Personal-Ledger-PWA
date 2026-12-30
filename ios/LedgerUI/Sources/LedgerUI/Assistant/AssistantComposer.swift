import SwiftUI
import UIKit

/// Keep Return, Shift-Return and marked text distinct on the software and hardware keyboards.
struct AssistantComposer: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let enabled: Bool
    let placeholder: String
    let send: () -> Void

    final class Editor: UITextView {
        var insertingBreak = false
        override var keyCommands: [UIKeyCommand]? {
            let command = UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(insertBreak))
            command.wantsPriorityOverSystemBehavior = true
            return [command]
        }

        @objc private func insertBreak() {
            guard isEditable, markedTextRange == nil else { return }
            insertingBreak = true
            defer { insertingBreak = false }
            insertText("\n")
        }
    }

    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        var owner: AssistantComposer
        init(_ owner: AssistantComposer) { self.owner = owner }

        func textViewDidBeginEditing(_ view: UITextView) { owner.focused = true }
        func textViewDidEndEditing(_ view: UITextView) { owner.focused = false }
        func textViewDidChange(_ view: UITextView) {
            owner.text = view.text
            view.invalidateIntrinsicContentSize()
        }
        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool
        {
            guard text == "\n", view.markedTextRange == nil, (view as? Editor)?.insertingBreak != true else {
                return true
            }
            if owner.enabled { owner.send() }
            return false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> Editor {
        let view = Editor()
        view.backgroundColor = .clear
        view.textColor = .label
        view.font = .systemFont(ofSize: 14)
        view.textContainerInset = UIEdgeInsets(top: 11, left: 0, bottom: 11, right: 0)
        view.textContainer.lineFragmentPadding = 0
        view.returnKeyType = .send
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }
    func updateUIView(_ view: Editor, context: Context) {
        context.coordinator.owner = self
        view.accessibilityLabel = placeholder
        if view.isFirstResponder && (!focused || !enabled) { view.resignFirstResponder() }
        view.isEditable = enabled
        if view.markedTextRange == nil && view.text != text { view.text = text }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Editor, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(120, max(40, ceil(height))))
    }
}
