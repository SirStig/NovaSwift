import SwiftUI

/// Native chrome (`UiWindow_Draw` 0x004d0d00): Chicago 12, greys in 16-bit units, bevel `FUN_004d0a50`, focus rect `FUN_004d0bd0`, 17x17 check box.
enum ClassicUiWindow {
    static func grey(_ v: Double) -> Color { Color(white: v / 65535) }
    static let buttonFill = grey(35000)
    static let buttonLight = grey(50000)
    static let buttonDark = grey(15000)
    static let buttonPressedFill = grey(25000)
    static let fontSize: CGFloat = 12
    static var font: Font { .custom("Chicago", size: fontSize) }
}

/// `FUN_004d0a50`.
struct ClassicBevel: Shape {
    var topLeft: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        if topLeft {
            p.move(to: CGPoint(x: r.minX + 1.5, y: r.maxY - 1))
            p.addLine(to: CGPoint(x: r.minX + 1.5, y: r.minY + 1.5))
            p.addLine(to: CGPoint(x: r.maxX - 1, y: r.minY + 1.5))
        } else {
            p.move(to: CGPoint(x: r.minX + 1, y: r.maxY - 1.5))
            p.addLine(to: CGPoint(x: r.maxX - 1.5, y: r.maxY - 1.5))
            p.addLine(to: CGPoint(x: r.maxX - 1.5, y: r.minY + 1))
        }
        return p
    }
}

struct ClassicUiButtonStyle: ButtonStyle {
    var isFocused = false
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(ClassicUiWindow.font)
            .foregroundStyle(.black)
            .padding(.horizontal, 10)
            .frame(minWidth: 70, minHeight: 20)
            .background(pressed ? ClassicUiWindow.buttonPressedFill : ClassicUiWindow.buttonFill)
            .overlay(ClassicBevel(topLeft: true)
                .stroke(pressed ? ClassicUiWindow.buttonDark : ClassicUiWindow.buttonLight, lineWidth: 1))
            .overlay(ClassicBevel(topLeft: false)
                .stroke(pressed ? ClassicUiWindow.buttonLight : ClassicUiWindow.buttonDark, lineWidth: 1))
            .overlay {
                if isFocused {
                    Rectangle().inset(by: 3)
                        .stroke(.black, style: StrokeStyle(lineWidth: 1, dash: [1, 1]))
                }
            }
    }
}

struct ClassicUiCheckBox: View {
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 3) {
                ZStack {
                    ClassicUiWindow.buttonFill
                    ClassicBevel(topLeft: true).stroke(ClassicUiWindow.buttonLight, lineWidth: 1)
                    ClassicBevel(topLeft: false).stroke(ClassicUiWindow.buttonDark, lineWidth: 1)
                    if isOn {
                        Path { p in
                            p.move(to: CGPoint(x: 3, y: 3)); p.addLine(to: CGPoint(x: 14, y: 14))
                            p.move(to: CGPoint(x: 14, y: 3)); p.addLine(to: CGPoint(x: 3, y: 14))
                        }
                        .stroke(.black, lineWidth: 1)
                    }
                }
                .frame(width: 17, height: 17)
                Text(title).font(ClassicUiWindow.font).foregroundStyle(.black)
            }
        }
        .buttonStyle(.novaPlain)
    }
}

struct ClassicUiWindowPanel<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        content()
            .font(ClassicUiWindow.font)
            .foregroundStyle(.black)
            .background(Color.white)
            .overlay(Rectangle().stroke(.black, lineWidth: 1))
    }
}
