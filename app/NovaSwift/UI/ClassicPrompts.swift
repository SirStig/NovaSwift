import SwiftUI
import NovaSwiftKit

/// The original's two small modal prompts, in the native window chrome:
/// DLOG/DITL 3001 "Text Input" (prompt text, edit field, OK / Cancel; the
/// answer is limited to 64 characters and a leading "the " is dropped,
/// `nv_ShowPrompt` 0x00497900) and 3002 "YesNo" (prompt text, OK / Cancel).
/// With modern dialog chrome they fall back to an in-app `novaAlert`.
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

/// What `nv_ShowPrompt` stores: at most 64 bytes, a leading "the " removed.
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
    /// False inside a small frame: draw at natural size instead of fitting the screen.
    let fit: Bool
    let onOK: (String?) -> Void
    let onCancel: () -> Void

    /// The native DLOG/DITL dialog, but only when the loaded data still has
    /// the items it binds (prompt text, edit field, both buttons). A missing
    /// or replaced 3001/3002 would otherwise draw an empty white window with
    /// no way out, so it falls back to the in-app alert.
    private var classic: Bool {
        guard !model.settings.modernDialogs, let game = model.data.game else { return false }
        return text == nil ? game.hasDialogItems(3002, [0, 2, 4]) : game.hasDialogItems(3001, [0, 2, 4, 5])
    }

    private func ok() {
        if let text {
            // Over 64 bytes: beep and stay open.
            guard text.wrappedValue.utf8.count <= 64 else { model.audio.play(.uiError); return }
            // Action first, then dismiss — the order `NovaAlert` uses, so a
            // `Binding(get: { item != nil })` caller still sees its item.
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
            // In-app rather than a system alert, so a controller can answer it.
            // OK re-checks the 64-byte limit; on failure it re-presents.
            content.novaAlert(prompt, isPresented: $isPresented, text: text, buttons: [
                .cancel(cancelTitle ?? "Cancel") { onCancel() },
                NovaAlertButton(title: okTitle ?? "OK") {
                    if let text, text.wrappedValue.utf8.count > 64 {
                        model.audio.play(.uiError)
                        // Over the limit: beep and stay open (re-present after
                        // the alert's own dismiss lands).
                        DispatchQueue.main.async { isPresented = true }
                    } else {
                        onOK(text.map { classicPromptAnswer($0.wrappedValue) })
                    }
                },
            ])
        }
    }
}
