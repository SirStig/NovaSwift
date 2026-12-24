import SwiftUI
import UniformTypeIdentifiers

#if os(tvOS)
/// Shadows SwiftUI's `Stepper`, unavailable on tvOS.
struct Stepper<V: Strideable>: View {
    private let title: LocalizedStringKey
    @Binding private var value: V
    private let range: ClosedRange<V>?
    private let step: V.Stride
    private let onIncrement: (() -> Void)?
    private let onDecrement: (() -> Void)?

    init(_ titleKey: LocalizedStringKey, value: Binding<V>,
         in range: ClosedRange<V>, step: V.Stride = 1) {
        self.title = titleKey
        self._value = value
        self.range = range
        self.step = step
        self.onIncrement = nil
        self.onDecrement = nil
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer(minLength: 8)
            button("minus") {
                if let onDecrement { onDecrement(); return }
                let next = value.advanced(by: -step)
                if let range { value = max(next, range.lowerBound) } else { value = next }
            }
            button("plus") {
                if let onIncrement { onIncrement(); return }
                let next = value.advanced(by: step)
                if let range { value = min(next, range.upperBound) } else { value = next }
            }
        }
    }

    private func button(_ symbol: String, _ action: @escaping () -> Void) -> some View {
        CursorButton(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .frame(width: 34, height: 26)
                .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 5))
        }
    }

    fileprivate init(_ titleKey: LocalizedStringKey, value: Binding<V>,
                     range: ClosedRange<V>?, step: V.Stride,
                     onIncrement: (() -> Void)?, onDecrement: (() -> Void)?) {
        self.title = titleKey
        self._value = value
        self.range = range
        self.step = step
        self.onIncrement = onIncrement
        self.onDecrement = onDecrement
    }
}

extension Stepper where V == Int {
    init(_ titleKey: LocalizedStringKey,
         onIncrement: (() -> Void)?, onDecrement: (() -> Void)?) {
        self.init(titleKey, value: .constant(0), range: nil, step: 1,
                  onIncrement: onIncrement, onDecrement: onDecrement)
    }
}

/// tvOS system styles are huge focus cards; this stays label-sized and registers a cursor target.
struct TVCompactButtonStyle: PrimitiveButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .font(.system(size: 20, weight: .semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .foregroundStyle(prominent ? AnyShapeStyle(.black) : AnyShapeStyle(.tint))
            .background(prominent ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(white: 0.14)),
                        in: RoundedRectangle(cornerRadius: 6))
            .opacity(isEnabled ? 1 : 0.4)
        if isEnabled {
            label.cursorClickable { configuration.trigger() }
        } else {
            label.focusable(false)
        }
    }
}

struct Slider: View {
    @Binding private var value: Double
    private let range: ClosedRange<Double>
    private let onEditingChanged: (Bool) -> Void

    init(value: Binding<Double>, in range: ClosedRange<Double> = 0...1,
         onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        self._value = value
        self.range = range
        self.onEditingChanged = onEditingChanged
    }

    init(value: Binding<Double>, in range: ClosedRange<Double>, step: Double,
         onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        self.init(value: Binding(get: { value.wrappedValue },
                                 set: { v in
                                     let snapped = range.lowerBound + ((v - range.lowerBound) / step).rounded() * step
                                     value.wrappedValue = min(max(snapped, range.lowerBound), range.upperBound)
                                 }),
                  in: range, onEditingChanged: onEditingChanged)
    }

    var body: some View {
        NovaSlider(value: $value, range: range)
            .onChange(of: value) { onEditingChanged(false) }
    }
}
#endif

/// A bare Form button is invisible to the controller cursor.
struct CursorAutomaticButtonStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        #if os(tvOS)
        Button(configuration).buttonStyle(TVCompactButtonStyle())
        #else
        Button(configuration).buttonStyle(.automatic)
            .cursorClickable { if isEnabled { configuration.trigger() } }
        #endif
    }
}

#if !os(tvOS)
/// A bare `.bordered` button is invisible to the controller cursor.
struct CursorStockButtonStyle: PrimitiveButtonStyle {
    var prominent: Bool
    @Environment(\.isEnabled) private var isEnabled

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if prominent {
            Button(configuration).buttonStyle(.borderedProminent)
                .cursorClickable { if isEnabled { configuration.trigger() } }
        } else {
            Button(configuration).buttonStyle(.bordered)
                .cursorClickable { if isEnabled { configuration.trigger() } }
        }
    }
}
#endif

extension View {
    @ViewBuilder
    func novaBorderedButton() -> some View {
        #if os(tvOS)
        self.buttonStyle(TVCompactButtonStyle())
        #else
        self.buttonStyle(CursorStockButtonStyle(prominent: false))
        #endif
    }

    func novaFormButton() -> some View {
        self.buttonStyle(CursorAutomaticButtonStyle())
    }

    @ViewBuilder
    func novaProminentButton() -> some View {
        #if os(tvOS)
        self.buttonStyle(TVCompactButtonStyle(prominent: true))
        #else
        self.buttonStyle(CursorStockButtonStyle(prominent: true))
        #endif
    }

    @ViewBuilder
    func novaHiddenScrollContentBackground() -> some View {
        #if os(tvOS)
        self
        #else
        self.scrollContentBackground(.hidden)
        #endif
    }

    @ViewBuilder
    func novaFileImporter(isPresented: Binding<Bool>,
                          allowedContentTypes: [UTType],
                          allowsMultipleSelection: Bool = false,
                          onCompletion: @escaping (Result<[URL], Error>) -> Void) -> some View {
        #if os(tvOS)
        self
        #else
        self.fileImporter(isPresented: isPresented,
                          allowedContentTypes: allowedContentTypes,
                          allowsMultipleSelection: allowsMultipleSelection,
                          onCompletion: onCompletion)
        #endif
    }
}
