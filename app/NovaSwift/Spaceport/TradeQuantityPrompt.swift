import SwiftUI

/// DITL #1003 "qty" (172x72): type an exact amount.
struct TradeQuantityPrompt: View {
    let title: String
    let range: ClosedRange<Int>
    var unitLabel: String = "tons"
    var onConfirm: (Int) -> Void
    var onCancel: () -> Void

    @State private var text: String
    private let classic: Bool

    init(title: String, range: ClosedRange<Int>, initial: Int, unitLabel: String = "tons",
         onConfirm: @escaping (Int) -> Void, onCancel: @escaping () -> Void) {
        self.title = title
        self.range = range
        self.unitLabel = unitLabel
        self._text = State(initialValue: "\(min(max(initial, 0), range.upperBound))")
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        self.classic = !GameSettings.load().modernDialogs
    }

    private var typed: Int { Int(text.filter(\.isNumber)) ?? 0 }

    /// A value above the maximum resets the field to it and stays open, as the original does.
    private func confirm() {
        if typed > range.upperBound { text = "\(range.upperBound)"; return }
        onConfirm(typed)
    }

    var body: some View {
        Group {
            if classic { classicBody } else { modernBody }
        }
        .cursorDefault(confirm)
        .cursorCancel(onCancel)
    }

    /// DITL #1003: prompt item 2, field item 3, OK item 1, Cancel item 4.
    private var classicBody: some View {
        ClassicUiWindowPanel {
            ZStack(alignment: .topLeading) {
                Color.white
                Text(title)
                    .lineLimit(2).minimumScaleFactor(0.6)
                    .frame(width: 102, height: 16, alignment: .topLeading)
                    .offset(x: 6, y: 8)
                TextField("", text: $text)
                    .onChange(of: text) { _, new in
                        let digits = new.filter(\.isNumber)
                        if digits != new { text = digits }
                    }
                    .textFieldStyle(.plain)
                    .font(ClassicUiWindow.font)
                    .foregroundStyle(.black)
                    .padding(.horizontal, 2)
                    .frame(width: 51, height: 16)
                    .background(Color.white)
                    .overlay(ClassicBevel(topLeft: true).stroke(ClassicUiWindow.buttonDark, lineWidth: 1))
                    .overlay(ClassicBevel(topLeft: false).stroke(ClassicUiWindow.buttonLight, lineWidth: 1))
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    #if !os(tvOS)
                    .onKeyPress(.escape) { onCancel(); return .handled }
                    #endif
                    .padTextEntry(title, text: $text, onCommit: confirm)
                    .offset(x: 112, y: 8)
                Button("OK", action: confirm)
                    .buttonStyle(ClassicUiButtonStyle(isFocused: true))
                    .frame(width: 70, height: 20)
                    .cursorClickable(confirm)
                    #if os(macOS) || os(iOS)
                    .keyboardShortcut(.defaultAction)
                    #endif
                    .offset(x: 92, y: 42)
                Button("Cancel", action: onCancel)
                    .buttonStyle(ClassicUiButtonStyle())
                    .frame(width: 70, height: 20)
                    .cursorClickable(onCancel)
                    #if os(macOS) || os(iOS)
                    .keyboardShortcut(.cancelAction)
                    #endif
                    .offset(x: 10, y: 42)
            }
            .frame(width: 172, height: 72, alignment: .topLeading)
        }
        .novaTextScale(1)
    }

    private var modernBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .novaFont(.body, weight: .bold).foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                NovaTextField(placeholder: "\(range.upperBound)", text: $text)
                    .onChange(of: text) { _, new in
                        let digits = new.filter(\.isNumber)
                        if digits != new { text = digits }
                    }
                    .frame(width: 96)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    #if !os(tvOS)
                    // The focused text field eats Escape before `.cancelAction` sees it.
                    .onKeyPress(.escape) { onCancel(); return .handled }
                    #endif
                Text("of \(range.upperBound) \(unitLabel) max")
                    .novaFont(.body).foregroundStyle(.gray)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Spacer()
                footerButton("Cancel", isDefault: false, action: onCancel)
                footerButton("OK", isDefault: true, action: confirm)
            }
        }
        .padding(20)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(white: 0.1), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.2)))
        // novaResponsive's GeometryReader can clip the sheet footer on macOS, so set the scale directly.
        .novaTextScale(1)
    }

    private func footerButton(_ title: String, isDefault: Bool, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .novaFont(.button)
                .foregroundStyle(!enabled ? Color(white: 0.45) : (isDefault ? .black : .white))
                .padding(.horizontal, 16).padding(.vertical, 6)
                .background(
                    Capsule().fill(
                        isDefault
                        ? LinearGradient(colors: [novaAmber, novaAmber.opacity(0.82)], startPoint: .top, endPoint: .bottom)
                        : LinearGradient(colors: [Color(white: 0.34), Color(white: 0.20)], startPoint: .top, endPoint: .bottom))
                )
                .overlay(Capsule().strokeBorder(.white.opacity(0.18)))
        }
        .buttonStyle(.novaPlain)
        .disabled(!enabled)
        #if os(macOS) || os(iOS)
        .keyboardShortcut(isDefault ? .defaultAction : .cancelAction)
        #endif
    }
}
