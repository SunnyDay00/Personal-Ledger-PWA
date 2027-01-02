import LedgerCore
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct EntryNote: View {
    @Binding var draft: EntryDraft
    @Binding var typing: Bool
    @Binding var imports: [PhotosPickerItem]
    let accent: Color
    let hidden: Bool
    let paste: ([Data]) -> Void
    let activate: () -> Void
    let toggle: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        PhotosPicker(
                            selection: $imports, selectionBehavior: .ordered,
                            matching: .images, preferredItemEncoding: .current
                        ) {
                            LedgerIcon("Image", 20).foregroundStyle(Color.secondaryInk)
                        }
                        .accessibilityLabel("添加图片")
                        NoteField(
                            note: $draft.note, typing: $typing,
                            placeholder: draft.photos.isEmpty ? "点击粘贴图片或备注..." : "添加备注...", paste: paste)
                    }
                    .padding(.horizontal, 12).frame(height: 32)
                    .background(Color.disc, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12).stroke(
                            typing ? accent.opacity(0.2) : .clear, lineWidth: 2))
                    amountField(width: geo.size.width)
                    Button(action: toggle) {
                        LedgerIcon("ChevronDown", 20).foregroundStyle(Color.secondaryInk)
                            .rotationEffect(.degrees(hidden ? 180 : 0))
                            .frame(width: 36, height: 36).ledgerGlass(in: Circle())
                    }
                    .accessibilityLabel(hidden ? "展开小键盘" : "收起小键盘")
                }
            }
            .frame(height: draft.amount.isFormula && (try? draft.amount.result()) != nil ? 50 : 36)
            .padding(.horizontal, 20).padding(.vertical, 8)
            Color.border.frame(height: 1)
            if typing || !draft.quickNotes.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Array(draft.quickNotes.enumerated()), id: \.offset) { _, text in
                            Button {
                                draft.note = text
                            } label: {
                                Text(text).font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                                    .padding(.horizontal, 12).frame(height: 26)
                                    .background(Color.panel, in: Capsule())
                                    .overlay(Capsule().strokeBorder(Color.pair(0xe5e7eb, 0x3f3f46)))
                            }
                        }
                    }.padding(.horizontal, 20)
                }
                .frame(height: draft.quickNotes.isEmpty ? 0 : 26)
                .scrollIndicators(.hidden).padding(.vertical, 8)
                .background(Color.pair(0xf9fafb, 0x18181b).opacity(0.5))
                Color.border.frame(height: 1)
            }
        }
    }

    private func amountField(width: CGFloat) -> some View {
        let amount = draft.amount.display
        let size: CGFloat =
            switch amount.count {
            case ...8: 28
            case 9...10: 24
            case 11...13: 20
            case 14...16: 18
            default: 16
            }
        return Button(action: activate) {
            VStack(alignment: .trailing, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if draft.trading {
                        Text("单价 " + draft.currency).font(.system(size: 12))
                            .foregroundStyle(Color.secondaryInk).fixedSize()
                    }
                    Text(amount).font(.system(size: size, weight: .bold)).tracking(-0.5)
                        .minimumScaleFactor(0.65).frame(height: size)
                        .contentTransition(
                            reduced || draft.amount.isFormula
                                ? .identity
                                : .numericText(
                                    value: Double(draft.amount.raw) ?? 0)
                        )
                        .animation(
                            reduced || draft.amount.isFormula ? nil : .smooth(duration: 0.14), value: amount)
                }
                if draft.amount.isFormula, let total = try? draft.amount.result() {
                    Text("= " + EntryDraft.formatted(total)).font(.system(size: 11))
                        .foregroundStyle(Color.secondaryInk).frame(height: 12)
                }
            }
            .monospacedDigit().lineLimit(1).padding(.horizontal, 8).padding(.vertical, 4)
            .frame(minWidth: width * 0.34, maxWidth: width * 0.45, alignment: .trailing)
            .contentShape(Rectangle())
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(draft.field == .amount ? accent.opacity(0.15) : .clear, lineWidth: 2))
        }
    }
}

private final class PasteNoteInput: UITextField {
    var receive: (([Data]) -> Void)?

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), UIPasteboard.general.hasImages { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        // Read image bytes only on an explicit iOS paste action.
        guard UIPasteboard.general.hasImages else {
            super.paste(sender)
            return
        }
        let data = UIPasteboard.general.items.compactMap { item -> Data? in
            for (type, value) in item where UTType(type)?.conforms(to: .image) == true {
                if let raw = value as? Data { return raw }
                if let image = value as? UIImage { return image.pngData() }
            }
            return nil
        }
        if data.isEmpty { super.paste(sender) } else { receive?(data) }
    }
}

private struct NoteField: UIViewRepresentable {
    @Binding var note: String
    @Binding var typing: Bool
    let placeholder: String
    let paste: ([Data]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PasteNoteInput {
        let field = PasteNoteInput()
        field.font = .systemFont(ofSize: 14)
        field.returnKeyType = .done
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: PasteNoteInput, context: Context) {
        context.coordinator.owner = self
        field.placeholder = placeholder
        field.receive = paste
        if field.markedTextRange == nil && field.text != note { field.text = note }
        if !typing && field.isFirstResponder {
            Task { @MainActor [weak field] in field?.resignFirstResponder() }
        }
    }

    @MainActor final class Coordinator: NSObject, UITextFieldDelegate {
        var owner: NoteField
        init(_ owner: NoteField) { self.owner = owner }
        @objc func changed(_ input: UITextField) { owner.note = input.text ?? "" }
        func textFieldDidBeginEditing(_ textField: UITextField) { owner.typing = true }
        func textFieldDidEndEditing(_ textField: UITextField) {
            changed(textField)
            owner.typing = false
        }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return true
        }
    }
}
