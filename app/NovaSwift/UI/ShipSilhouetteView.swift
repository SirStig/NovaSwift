import SwiftUI

/// Red luminance-shaded silhouette, as the original's target display.
struct ShipSilhouetteView: View {
    let sprite: CGImage
    var tint: Color = Color(red: 0.92, green: 0.22, blue: 0.18)
    /// Smooth, not nearest-neighbor, which turns the small sprite into blocks.
    var pixelated: Bool = false
    var scanLines: Bool = true

    var body: some View {
        Image(decorative: sprite, scale: 1)
            .interpolation(pixelated ? .none : .high)
            .resizable()
            .scaledToFit()
            .grayscale(1)
            .colorMultiply(tint)
            .overlay {
                if scanLines {
                    ScanLines()
                        .mask(Image(decorative: sprite, scale: 1)
                            .interpolation(pixelated ? .none : .high).resizable().scaledToFit())
                        .allowsHitTesting(false)
                }
            }
    }
}

private struct ScanLines: View {
    var body: some View {
        GeometryReader { geo in
            let lineGap: CGFloat = 3
            Canvas { ctx, size in
                var y: CGFloat = 0
                while y < size.height {
                    ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)),
                             with: .color(.black.opacity(0.35)))
                    y += lineGap
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}
