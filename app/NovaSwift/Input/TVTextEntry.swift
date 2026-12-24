import SwiftUI
#if os(tvOS)
import UIKit

/// tvOS types only via the system keyboard, so a hidden `UITextField` is forced to first responder.
struct TVTextEntryBridge: UIViewRepresentable {
    @Binding var text: String
    @Binding var editing: Bool
    var placeholder: String = ""
    var keyboardType: UIKeyboardType = .default
    /// Only after a committed entry.
    var onCommit: () -> Void = {}

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField(frame: .zero)
        field.delegate = context.coordinator
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        field.placeholder = placeholder
        field.keyboardType = keyboardType
        guard editing, !field.isFirstResponder, !coordinator.presenting else { return }
        coordinator.presenting = true
        field.text = text
        // Deferred: can't mutate state or present the keyboard during a view update.
        DispatchQueue.main.async {
            // Ⓐ must not hit targets under the system keyboard.
            CursorTargets.shared.suspend("tv-keyboard")
            if !field.becomeFirstResponder() {
                // Never leave the cursor suspended if presentation fails.
                CursorTargets.shared.resume("tv-keyboard")
                coordinator.presenting = false
                coordinator.parent.editing = false
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: TVTextEntryBridge
        /// Guards against double presentation.
        var presenting = false

        init(_ parent: TVTextEntryBridge) { self.parent = parent }

        func textFieldDidEndEditing(_ field: UITextField,
                                    reason: UITextField.DidEndEditingReason) {
            presenting = false
            CursorTargets.shared.resume("tv-keyboard")
            let committed = reason == .committed
            if committed { parent.text = field.text ?? "" }
            parent.editing = false
            if committed { parent.onCommit() }
        }
    }
}

extension View {
    func tvTextEntry(text: Binding<String>, editing: Binding<Bool>,
                     placeholder: String = "",
                     keyboardType: UIKeyboardType = .default,
                     onCommit: @escaping () -> Void = {}) -> some View {
        background(
            // Not `hidden()`: it must be in the layout to become first responder.
            TVTextEntryBridge(text: text, editing: editing,
                              placeholder: placeholder,
                              keyboardType: keyboardType,
                              onCommit: onCommit)
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .accessibilityHidden(true)
        )
    }
}

struct TVCursorTextField: View {
    let placeholder: String
    @Binding var text: String
    var keyboardType: UIKeyboardType = .default
    var onCommit: () -> Void = {}
    @State private var editing = false

    var body: some View {
        CursorButton { editing = true } label: {
            HStack(spacing: 8) {
                Text(text.isEmpty ? placeholder : text)
                    .foregroundStyle(text.isEmpty ? Color.secondary : .white)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "keyboard")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.15)))
            .contentShape(Rectangle())
        }
        .tvTextEntry(text: $text, editing: $editing, placeholder: placeholder,
                     keyboardType: keyboardType, onCommit: onCommit)
    }
}
#endif
