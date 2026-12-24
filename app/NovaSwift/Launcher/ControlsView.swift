import SwiftUI
import GameController
#if os(macOS)
import AppKit
#endif

struct ControlsView: View {
    @EnvironmentObject private var model: AppModel
    /// Full-window overlay, so the host owns dismissal.
    var onClose: () -> Void
    @State private var capturing: GameAction?
    @State private var padCapturing: GameAction?
    @State private var padGeneration = 0
    @State private var tab: EditorTab = Self.preferredOpenTab()
    /// Shadow copy (0x00734bc8): OK commits, Cancel discards, Reset only previews (0x0048b280).
    @State private var draft: KeyBindings?
    @State private var conflict: GameAction?

    @State private var prefs = ControlsEditorPrefs.load()
    @State private var layer: KeyLayer = .base
    @State private var selectedKey: String?
    @State private var selectedPad: PadButton?
    @State private var hoveredAction: GameAction?
    @State private var pressed: Set<PadButton> = []
    @FocusState private var rootFocus: Bool

    private enum EditorTab: String, CaseIterable, Identifiable {
        case keyboard = "Keyboard", controller = "Controller"
        #if os(iOS)
        case touch = "Touch"
        #endif
        var id: String { rawValue }
    }

    private static func preferredOpenTab() -> EditorTab {
        if GCController.active?.extendedGamepad != nil { return .controller }
        if GCController.controllers().contains(where: { $0.extendedGamepad != nil }) { return .controller }
        #if os(tvOS)
        return .controller
        #elseif os(iOS)
        return .touch
        #else
        return .keyboard
        #endif
    }

    var body: some View {
        VStack(spacing: 10) {
            header
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.07).ignoresSafeArea())
        .cursorCancel(padCapturing == nil ? { cancel() } : nil)
        .cursorDefault(padCapturing == nil ? { commitKeys() } : nil)
        .novaResponsive()
        .focusable()
        .focused($rootFocus)
        .onAppear { if draft == nil { draft = model.bindings } }
        .onKeyPress(phases: .down) { press in
            guard let action = capturing else { return .ignored }
            let token = KeyToken.from(press)
            if token == "escape" || token.isEmpty { capturing = nil; return .handled }
            capture(token, for: action)
            return .handled
        }
        #if os(macOS)
        // Bare modifiers never reach `onKeyPress`.
        .background {
            if capturing != nil { ModifierFlagsBridge(onChange: captureModifier) }
        }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidConnect)) { _ in
            padGeneration += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidDisconnect)) { _ in
            padGeneration += 1
            endPadCapture()
        }
        .onChange(of: tab) { _, _ in clearSelection() }
        .onChange(of: prefs) { _, new in
            new.save()
            selectedKey = nil       // key ids belong to the previous layout
        }
        .onChange(of: layer) { _, _ in selectedKey = nil }
        .task(id: tab == .controller) { await pollPressed() }
        .onDisappear { endPadCapture() }
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .keyboard:
            KeyboardTab(keys: keys, prefs: $prefs, layer: $layer, capturing: capturing,
                        selectedKey: $selectedKey, hoveredAction: $hoveredAction, conflicts: conflicts,
                        onKeyTap: keyTapped, onActionTap: keyActionTapped, onUnbind: unbindKey)
        case .controller:
            ControllerTab(prefs: $prefs, bindings: model.padBindings, pad: pad, capturing: padCapturing,
                          selectedButton: $selectedPad, hoveredAction: $hoveredAction, pressed: pressed,
                          onButtonTap: padButtonTapped, onActionTap: padActionTapped, onUnbind: unbindPad)
        #if os(iOS)
        case .touch:
            TouchTab()
        #endif
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            CursorButton(action: resetToDefaults) {
                Label("Reset to Defaults", systemImage: "arrow.counterclockwise")
                    .novaFont(.body).foregroundStyle(.red)
            }
            if conflict != nil {
                Text("Two actions share a key (red) — change one, then press Done.")
                    .novaFont(.caption).foregroundStyle(.red)
            }
            Spacer()
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Text("Controls").novaFont(.title, weight: .bold).foregroundStyle(novaAmber)
            NovaSegmentedPicker(selection: $tab, options: Array(EditorTab.allCases)) { $0.rawValue }
                .frame(maxWidth: 420)
            Spacer(minLength: 12)
            CursorButton { cancel() } label: { EditorChip(text: "Cancel") }
            CursorButton { commitKeys() } label: { EditorChip(text: "Done", highlighted: true) }
        }
    }

    private func cancel() {
        draft = nil
        onClose()
    }

    private func resetToDefaults() {
        switch tab {
        case .keyboard:
            var preview = keys
            preview.resetToDefaults(modern: model.settings.enhancements.modernKeyBindings)
            draft = preview
            conflict = nil
            capturing = nil
        case .controller:
            model.padBindings.resetToDefaults()
            model.commitPadBindings()
        #if os(iOS)
        case .touch:
            model.touchLayout = .default
            model.commitTouchLayout()
        #endif
        }
    }

    private func clearSelection() {
        capturing = nil
        selectedKey = nil
        selectedPad = nil
        hoveredAction = nil
        endPadCapture()
    }


    #if os(macOS)
    private func captureModifier(_ flags: NSEvent.ModifierFlags) {
        guard let action = capturing, let token = bareModifierToken(flags) else { return }
        capture(token, for: action)
    }
    #endif

    private var keys: KeyBindings { draft ?? model.bindings }

    private var keyRows: [GameAction] {
        GameAction.Category.allCases.flatMap { category in GameAction.allCases.filter { $0.category == category } }
    }

    private var conflicts: Set<GameAction> {
        let held = Dictionary(grouping: keyRows.filter { !keys.token(for: $0).isEmpty }, by: { keys.token(for: $0) })
        var set = Set(held.values.filter { $0.count > 1 }.flatMap { $0 })
        if let conflict { set.insert(conflict) }
        return set
    }

    /// 0x0048b6d0.
    private func capture(_ token: String, for action: GameAction) {
        guard KeyBindings.isCapturable(token) else { beep(); return }
        var edited = keys
        edited.assign(action, to: token)
        draft = edited
        conflict = nil
        let rows = keyRows
        if let i = rows.firstIndex(of: action), i + 1 < rows.count {
            capturing = rows[i + 1]
            showLayer(of: rows[i + 1])
        } else {
            capturing = nil
        }
    }

    private func commitKeys() {
        capturing = nil
        if let clash = keys.firstConflict(in: keyRows) {
            conflict = clash
            beep()
            return
        }
        if let draft { model.bindings = draft; model.commitBindings() }
        onClose()
    }

    private func beep() {
        #if os(macOS)
        NSSound.beep()
        #endif
    }

    private func showLayer(of action: GameAction) {
        let token = keys.token(for: action)
        if !token.isEmpty { layer = KeyLayer.of(token: token) }
    }

    private func keyActionTapped(_ action: GameAction) {
        if let id = selectedKey,
           let cap = KeyboardLayouts.layout(prefs.keyboardSize ?? .automatic).keys.first(where: { $0.id == id }) {
            assignKey(cap, to: action)
            selectedKey = nil
            return
        }
        selectedKey = nil
        capturing = (capturing == action) ? nil : action
        if capturing != nil {
            showLayer(of: action)
            rootFocus = true        // pull focus off the search field so key presses reach capture
        }
    }

    private func keyTapped(_ cap: KeyCap) {
        if let action = capturing {
            assignKey(cap, to: action)
            capturing = nil
        } else {
            selectedKey = (selectedKey == cap.id) ? nil : cap.id
        }
    }

    private func assignKey(_ cap: KeyCap, to action: GameAction) {
        guard let token = cap.token(on: layer), KeyBindings.isCapturable(cap.token) else { beep(); return }
        var edited = keys
        edited.assign(action, to: token)
        draft = edited
        conflict = nil
    }

    private func unbindKey(_ action: GameAction) {
        var edited = keys
        edited.assign(action, to: "")
        draft = edited
        conflict = nil
        if capturing == action { capturing = nil }
    }


    private var pad: GCExtendedGamepad? {
        _ = padGeneration   // re-read when a controller (dis)connects
        return GCController.active?.extendedGamepad
    }

    private func pollPressed() async {
        guard tab == .controller else { pressed = []; return }
        while !Task.isCancelled {
            let now: Set<PadButton> = pad.map { pad in Set(PadButton.allCases.filter { $0.isPressed(on: pad) }) } ?? []
            if now != pressed { pressed = now }
            try? await Task.sleep(nanoseconds: 33_000_000)
        }
    }

    private func padActionTapped(_ action: GameAction) {
        // Turning is the fixed left stick.
        if action == .turnLeft || action == .turnRight { return }
        if let button = selectedPad {
            model.padBindings.rebind(action, to: button)
            model.commitPadBindings()
            selectedPad = nil
            return
        }
        padCapturing == action ? endPadCapture() : beginPadCapture(action)
    }

    private func padButtonTapped(_ button: PadButton) {
        if let action = padCapturing {
            model.padBindings.rebind(action, to: button)
            model.commitPadBindings()
            endPadCapture()
        } else {
            selectedPad = (selectedPad == button) ? nil : button
        }
    }

    private func unbindPad(_ action: GameAction) {
        model.padBindings.unbind(action)
        model.commitPadBindings()
    }

    private func beginPadCapture(_ action: GameAction) {
        endPadCapture()
        selectedPad = nil
        padCapturing = action
        guard let pad else { return }
        // Park the cursor so the pressed button doesn't also click. 6 s timeout so a pad-only player can't get stuck.
        CursorTargets.shared.suspend("pad-capture")
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            if padCapturing == action { endPadCapture() }
        }
        pad.valueChangedHandler = { pad, element in
            guard let button = PadButton.match(element, on: pad) else { return }
            DispatchQueue.main.async {
                guard padCapturing == action else { return }
                model.padBindings.rebind(action, to: button)
                model.commitPadBindings()
                endPadCapture()
            }
        }
    }

    private func endPadCapture() {
        CursorTargets.shared.resume("pad-capture")
        padCapturing = nil
        GCController.active?.extendedGamepad?.valueChangedHandler = nil
    }
}
