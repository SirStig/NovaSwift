import SwiftUI
import NovaSwiftKit

/// DLOG 3001 (max 64 chars, leading "the " dropped, `nv_ShowPrompt` 0x00497900) and 3002 YesNo.
extension View {
    func classicTextPrompt(isPresented: Binding<Bool>, prompt: String, text: Binding<String>,
                           onOK: @escaping (String) -> Void, onCancel: @escaping () -> Void) -> some View {
        modifier(ClassicPromptModifier(isPresented: isPresented, prompt: prompt, text: text,
                                       okTitle: nil, cancelTitle: nil, fit: true, onOK: { onOK($0 ?? "") }, onCancel: onCancel))
    }

    func classicConfirm(isPresented: Binding<Bool>, prompt: String, okTitle: String? = nil,
                        cancelTitle: String? = nil, fit: Bool = true, onOK: @escaping () -> Void,
                        onCancel: @escaping () -> Void = {}) -> some View {
        modifier(ClassicPromptModifier(isPresented: isPresented, prompt: prompt, text: nil,
                                       okTitle: okTitle, cancelTitle: cancelTitle, fit: fit,
                                       onOK: { _ in onOK() }, onCancel: onCancel))
    }
}

/// At most 64 bytes, leading "the " removed.
func classicPromptAnswer(_ s: String) -> String {
    var t = s
    if t.lowercased().hasPrefix("the ") { t = String(t.dropFirst(4)) }
    return t
}

private struct ClassicPromptModifier: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @Binding var isPresented: Bool
    let prompt: String
    var text: Binding<String>?
    let okTitle: String?
    let cancelTitle: String?
    let fit: Bool
    let onOK: (String?) -> Void
    let onCancel: () -> Void

    /// Falls back to the in-app alert if 3001/3002 lack the bound items, else the window has no way out.
    private var classic: Bool {
        guard !model.settings.modernDialogs, let game = model.data.game else { return false }
        return text == nil ? game.hasDialogItems(3002, [0, 2, 4]) : game.hasDialogItems(3001, [0, 2, 4, 5])
    }

    private func ok() {
        if let text {
            guard text.wrappedValue.utf8.count <= 64 else { model.audio.play(.uiError); return }
            // Action before dismiss, so `Binding(get: { item != nil })` callers still see their item.
            let answer = classicPromptAnswer(text.wrappedValue)
            onOK(answer)
            isPresented = false
        } else {
            onOK(nil)
            isPresented = false
        }
    }

    private func cancel() {
        onCancel()
        isPresented = false
    }

    func body(content: Content) -> some View {
        if classic {
            content.overlay {
                if isPresented {
                    ZStack {
                        Color.black.opacity(0.55).ignoresSafeArea()
                        ClassicDITLDialog(
                            game: model.data.game, graphics: model.uiGraphics,
                            id: text == nil ? 3002 : 3001,
                            fallbackSize: CGSize(width: 354, height: 140),
                            fixedScale: fit ? nil : 1,
                            texts: [2: prompt],
                            edits: text.map { [4: $0] } ?? [:],
                            actions: text == nil ? [0: ok, 4: cancel] : [0: ok, 5: cancel],
                            buttonTitles: [0: okTitle, (text == nil ? 4 : 5): cancelTitle]
                                .compactMapValues { $0 },
                            defaultItem: 0, cancelItem: text == nil ? 4 : 5)
                    }
                    .cursorModal()
                    .transition(.opacity)
                }
            }
        } else {
            content.novaAlert(prompt, isPresented: $isPresented, text: text, buttons: [
                .cancel(cancelTitle ?? "Cancel") { onCancel() },
                NovaAlertButton(title: okTitle ?? "OK") {
                    if let text, text.wrappedValue.utf8.count > 64 {
                        model.audio.play(.uiError)
                        // Re-present after the alert's own dismiss lands.
                        DispatchQueue.main.async { isPresented = true }
                    } else {
                        onOK(text.map { classicPromptAnswer($0.wrappedValue) })
                    }
                },
            ])
        }
    }
}
