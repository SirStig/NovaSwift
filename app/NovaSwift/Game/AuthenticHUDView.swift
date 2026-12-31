import SwiftUI
import NovaSwiftKit

/// Status bar from the data's `ïntf` rects and colors; falls back to `GameHUDView` without one.
struct AuthenticHUDStyle {
    let image: CGImage          // decoded backdrop PICT (e.g. #700)
    let intf: IntfRes
    var nativeSize: CGSize { CGSize(width: image.width, height: image.height) }

    /// Taller views scale the bar up, keeping the original's gap below it.
    static let unscaledHeight: CGFloat = 960

    /// 1× as in the original (ui_scale 1.0) up to `unscaledHeight`; shrinks where the view is too short for the art.
    func scale(viewHeight: CGFloat, stretched: Bool) -> CGFloat {
        guard nativeSize.height > 0 else { return 0 }
        let fill = viewHeight / nativeSize.height
        return stretched ? fill : min(fill, max(1, viewHeight / Self.unscaledHeight))
    }

    /// Capped so a portrait screen keeps its playfield.
    func barWidth(in size: CGSize, stretched: Bool) -> CGFloat {
        min(nativeSize.width * scale(viewHeight: size.height, stretched: stretched), size.width * 0.35)
    }
}

struct AuthenticHUDView: View {
    @ObservedObject var model: GameHUDModel
    let style: AuthenticHUDStyle
    var showRadar: Bool = true
    var stretched = false
    var targetSprite: (Int) -> CGImage? = { _ in nil }

    var body: some View {
        GeometryReader { geo in
            canvas.frame(height: style.nativeSize.height * style.scale(viewHeight: geo.size.height, stretched: stretched))
        }
        .background(Color.black)   // 0x004cda50 fills the strip below the art
        .allowsHitTesting(false)
    }

    private var canvas: some View {
        NovaCanvas(design: style.nativeSize, fit: .right) { layout in
            ZStack(alignment: .topLeading) {
                Image(decorative: style.image, scale: 1)
                    .interpolation(.none).resizable()
                    .novaPlace(layout, x: 0, y: 0, w: style.nativeSize.width, h: style.nativeSize.height)

                bar(layout, style.intf.shieldArea, model.shield, style.intf.shieldColor)
                bar(layout, style.intf.armorArea, model.armor, style.intf.armorColor)
                fuelBar(layout)

                if showRadar {
                    RadarContactsView(model: model,
                                      brightRadar: style.intf.brightRadar,
                                      dimRadar: style.intf.dimRadar,
                                      designWidth: CGFloat(style.intf.radarArea.width))
                        .novaPlace(layout, origin: origin(style.intf.radarArea), size: size(style.intf.radarArea))
                }

                targetReadout()
                    .novaPlace(layout, origin: origin(style.intf.targetArea), size: size(style.intf.targetArea))

                weaponReadout
                    .novaPlace(layout, origin: origin(style.intf.weaponArea), size: size(style.intf.weaponArea))
                navReadout
                    .novaPlace(layout, origin: origin(style.intf.navArea), size: size(style.intf.navArea))
                cargoReadout
                    .novaPlace(layout, origin: origin(style.intf.cargoArea), size: size(style.intf.cargoArea))
            }
            .environment(\.novaHUDFontFamily, hudFontFamily)
            // ïntf font sizes are in status bar pixels, so scale with the canvas.
            .novaTextScale(layout.scale)
        }
    }

    /// `ïntf.statusFont`, else Geneva; nil if the resource names none.
    private var hudFontFamily: String? {
        let f = style.intf.statusFont
        guard !f.isEmpty else { return nil }
        return NovaFontFallback.resolve(f, fallback: NovaFontRole.hud.family)
    }

    /// Jump meter: whole jumps (100 fuel each) paint `ïntf.fuelFull`, the remainder `fuelPartial`.
    @ViewBuilder
    private func fuelBar(_ layout: NovaLayout) -> some View {
        let r = style.intf.fuelArea
        let frac = min(1, max(0, model.fuel))
        let fullFrac: Double = model.maxFuel > 0
            ? min(frac, Double(model.jumps) * 100 / model.maxFuel)
            : frac
        let partialFrac = max(0, frac - fullFrac)
        if fullFrac > 0 { segment(layout, r, from: 0, to: fullFrac, style.intf.fuelFull) }
        if partialFrac > 0 { segment(layout, r, from: fullFrac, to: frac, style.intf.fuelPartial) }
    }

    /// 0x0045ea66 / 0x0045ebe8.
    private func bar(_ layout: NovaLayout, _ r: NovaRect, _ value: Double, _ c: NovaColor) -> some View {
        segment(layout, r, from: 0, to: min(1, max(0, value)), c)
    }

    /// Wide rects fill from the left; tall ones (height >= width) from the bottom, in whole pixels.
    private func segment(_ layout: NovaLayout, _ r: NovaRect, from a: Double, to b: Double, _ c: NovaColor) -> some View {
        let w = CGFloat(r.width), h = CGFloat(r.height)
        let tall = h >= w
        let len = tall ? h : w
        let start = (len * CGFloat(a)).rounded(.down), end = (len * CGFloat(b)).rounded(.down)
        let size = max(0, end - start)
        return Rectangle().fill(color(c))
            .novaPlace(layout,
                       x: tall ? CGFloat(r.left) : CGFloat(r.left) + start,
                       y: tall ? CGFloat(r.top) + h - end : CGFloat(r.top),
                       w: tall ? w : size, h: tall ? size : h)
    }

    /// `shïp.Flags` 0x0200 hides shield/armor; 0x0100 shows armor % instead of "Shields Down".
    @ViewBuilder
    private func targetReadout() -> some View {
        if !model.targetName.isEmpty {
            let sprite = model.targetShipTypeID.flatMap { targetSprite($0) }
            VStack(spacing: 2) {
                Text(model.targetName)
                    .novaFont(.hud, weight: .bold, size: statusSize)
                    // The original panel has no hostility colour (UI-10).
                    .foregroundStyle(color(style.intf.brightText))
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                if !model.targetSubtitle.isEmpty {
                    Text(model.targetSubtitle).novaFont(.hud, size: subtitleSize)
                        .foregroundStyle(color(style.intf.dimText))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                }
                if let sprite {
                    ShipSilhouetteView(sprite: sprite, tint: targetTint)
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Spacer(minLength: 2)
                }
                // Original status row (UI-10). shïp Flags 0x0200 or përs negative ShieldMod shows only the TargetCode, centred.
                if model.targetHidesShieldArmorLine {
                    Text(model.targetCode).novaFont(.hud, size: subtitleSize)
                        .foregroundStyle(color(style.intf.dimText))
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if !model.targetStatusLabel.isEmpty {
                            Text(model.targetStatusLabel).novaFont(.hud, size: subtitleSize)
                                .foregroundStyle(color(style.intf.dimText))
                                .lineLimit(1).minimumScaleFactor(0.6)
                        }
                        Text(model.targetStatusValue)
                            .novaFont(.hud, weight: .semibold, size: subtitleSize).monospacedDigit()
                            .foregroundStyle(color(style.intf.brightText))
                            .lineLimit(1).minimumScaleFactor(0.6)
                        Spacer(minLength: 0)
                        if !model.targetCode.isEmpty {
                            Text(model.targetCode).novaFont(.hud, size: subtitleSize)
                                .foregroundStyle(color(style.intf.dimText))
                                .lineLimit(1).minimumScaleFactor(0.6)
                        }
                    }
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            // The original never draws planets here (UI-10).
            Text(model.noTargetText).novaFont(.hud, size: subtitleSize)
                .foregroundStyle(color(style.intf.dimText))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }

    /// Red for every contact, as the original.
    private var targetTint: Color { Color(red: 0.85, green: 0.34, blue: 0.28) }

    private var weaponReadout: some View {
        VStack(spacing: 1) {
            if !model.weaponName.isEmpty {
                Text(weaponLabel).novaFont(.hud, weight: .semibold, size: statusSize)
                    .foregroundStyle(color(style.intf.brightText))
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
            } else {
                Text("No Secondary Weapon").novaFont(.hud, size: subtitleSize)
                    .foregroundStyle(color(style.intf.dimText))
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var weaponLabel: String {
        model.weaponAmmo >= 0 ? "\(model.weaponName) - \(model.weaponAmmo)" : model.weaponName
    }

    /// `ïntf.NavArea`: destination only, as the original.
    private var navReadout: some View {
        VStack(spacing: 1) {
            if !model.navTitle.isEmpty {
                // The original's three states (0x0045e400; UI-10).
                Text(model.navTitle).novaFont(.hud, size: subtitleSize)
                    .foregroundStyle(color(style.intf.dimText))
                    .lineLimit(1).minimumScaleFactor(0.6)
                if !model.navName.isEmpty {
                    Text(model.navName)
                        .novaFont(.hud, weight: .semibold, size: statusSize)
                        .foregroundStyle(color(model.navNameDim ? style.intf.dimText : style.intf.brightText))
                        .multilineTextAlignment(.center)
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                }
            } else if !model.navCourseSystemName.isEmpty {
                // Grayed while inside the no-jump zone.
                Text(model.navCourseSystemName)
                    .novaFont(.hud, weight: .semibold, size: statusSize)
                    .foregroundStyle(color(model.canJumpNow ? style.intf.brightText : style.intf.dimText))
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                Text("\(model.navCourseJumps) jump\(model.navCourseJumps == 1 ? "" : "s")")
                    .novaFont(.hud, size: subtitleSize).monospacedDigit()
                    .foregroundStyle(color(style.intf.dimText))
            } else {
                Text("No Destination").novaFont(.hud, size: subtitleSize)
                    .foregroundStyle(color(style.intf.dimText))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var cargoReadout: some View {
        VStack(spacing: 2) {
            // One row per commodity (0x004612c0), then Free and, with mission cargo or junk, Special.
            ForEach(Array(model.cargoByCommodity.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 4) {
                    Text(row.name).novaFont(.hud, size: subtitleSize)
                        .foregroundStyle(color(style.intf.dimText))
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Spacer(minLength: 2)
                    Text("\(row.tons)").novaFont(.hud, size: subtitleSize).monospacedDigit()
                        .foregroundStyle(color(style.intf.brightText))
                }
            }
            HStack(spacing: 4) {
                Text("Free:").novaFont(.hud, size: subtitleSize)
                    .foregroundStyle(color(style.intf.dimText))
                Text("\(max(0, model.cargoCapacity - model.cargoUsed))")
                    .novaFont(.hud, weight: .semibold, size: statusSize).monospacedDigit()
                    .foregroundStyle(color(style.intf.brightText))
            }
            if !model.cargoSpecial.isEmpty {
                HStack(spacing: 4) {
                    Text("Special:").novaFont(.hud, size: subtitleSize)
                        .foregroundStyle(color(style.intf.dimText))
                    Text(model.cargoSpecial).novaFont(.hud, size: subtitleSize)
                        .foregroundStyle(color(style.intf.brightText))
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
            }
            Spacer(minLength: 2)
            VStack(spacing: 1) {
                Text("Credits:").novaFont(.hud, size: subtitleSize)
                    .foregroundStyle(color(style.intf.dimText))
                Text(model.credits.creditsHUD)
                    .novaFont(.hud, weight: .semibold, size: statusSize).monospacedDigit()
                    .foregroundStyle(color(style.intf.brightText))
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            Spacer(minLength: 2)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// ïntf font sizes, used unscaled (0x004cda50); 0 falls back to the `.hud` size.
    private var statusSize: CGFloat {
        (style.intf.statusFontSize > 0 ? CGFloat(style.intf.statusFontSize) : NovaFontRole.hud.baseSize)
    }
    private var subtitleSize: CGFloat {
        (style.intf.subtitleFontSize > 0 ? CGFloat(style.intf.subtitleFontSize) : NovaFontRole.hud.baseSize)
    }

    private func origin(_ r: NovaRect) -> CGPoint { CGPoint(x: r.left, y: r.top) }
    private func size(_ r: NovaRect) -> CGSize { CGSize(width: r.width, height: r.height) }
    private func color(_ c: NovaColor) -> Color { novaSwiftUIColor(c) }
}

fileprivate func novaSwiftUIColor(_ c: NovaColor, brightness: Double = 1) -> Color {
    Color(red: Double(c.r) / 255 * brightness,
          green: Double(c.g) / 255 * brightness,
          blue: Double(c.b) / 255 * brightness)
}

/// Hostiles `brightRadar`, others `dimRadar`; an IFF overrides with allegiance colours.
private struct RadarContactsView: View {
    @ObservedObject var model: GameHUDModel
    let brightRadar: NovaColor
    let dimRadar: NovaColor
    /// Status bar pixels, so the home arrow keeps original lengths.
    var designWidth: CGFloat = 0

    /// BrightRadar, or IFF cyan (0,FFFF,FFFF) with an IFF (0x00465f00, 0x0045d600).
    private var playerMarker: Color {
        model.hasIFF ? Color(red: 0, green: 1, blue: 1) : novaSwiftUIColor(brightRadar)
    }

    /// Without IFF the original draws contacts in DimRadar and only the target blinks BrightRadar (OS-05).
    /// IFF overrides with allegiance colours.
    private func radarColor(_ rel: RadarRelationship, iff: Color? = nil) -> Color {
        if model.hasIFF { return iff ?? rel.color }
        return novaSwiftUIColor(dimRadar)
    }

    var body: some View {
        GeometryReader { geo in
            let cx = geo.size.width / 2, cy = geo.size.height / 2
            let radius = min(geo.size.width, geo.size.height) / 2 - 2
            ZStack {
                Color.clear.onAppear {
                    // Logs if the placed rect is degenerate (radar invisible).
                    if geo.size.width < 2 || geo.size.height < 2 {
                        Log.radar.error("RadarContactsView got a degenerate size \(geo.size.width, privacy: .public)x\(geo.size.height, privacy: .public) — radar will render invisibly")
                    } else {
                        Log.radar.debug("RadarContactsView size=\(geo.size.width, privacy: .public)x\(geo.size.height, privacy: .public) planetBlips=\(model.planetBlips.count, privacy: .public) blips=\(model.blips.count, privacy: .public)")
                    }
                }
                TimelineView(.periodic(from: .now, by: 0.25)) { timeline in
                    let blinkOn = Int(timeline.date.timeIntervalSinceReferenceDate / 0.25) % 2 == 0
                    Canvas { ctx, size in
                        // With IFF the radar is filled black first (0x0045d0a0); without, the PICT shows through.
                        if model.hasIFF {
                            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
                        }
                        // Interference (OS-05): this refresh shows only noise.
                        if model.radarStatic {
                            if !model.radarPatterns.isEmpty {
                                if let cg = model.radarPatterns[128 + Int.random(in: 0..<10)] {
                                    let img = ctx.resolve(Image(decorative: cg, scale: 1))
                                    let w = CGFloat(cg.width), h = CGFloat(cg.height)
                                    var y: CGFloat = 0
                                    while y < size.height {
                                        var x: CGFloat = 0
                                        while x < size.width {
                                            ctx.draw(img, at: CGPoint(x: x, y: y), anchor: .topLeading)
                                            x += w
                                        }
                                        y += h
                                    }
                                }
                                return
                            }
                            for _ in 0..<Int(size.width * size.height / 12) {
                                let r = CGRect(x: .random(in: 0..<size.width), y: .random(in: 0..<size.height),
                                               width: 1, height: 1)
                                ctx.fill(Path(r), with: .color(novaSwiftUIColor(dimRadar)))
                            }
                            return
                        }
                        for b in model.planetBlips {
                            let d = radarPlanetBlipDiameter(worldRadius: b.worldRadius)
                            let r = CGRect(x: cx + b.x * radius - d / 2, y: cy + b.y * radius - d / 2, width: d, height: d)
                            ctx.stroke(Path(ellipseIn: r), with: .color(radarColor(b.relationship, iff: b.iffColor)), lineWidth: 1)
                            if b.isTarget && blinkOn {
                                let ring = r.insetBy(dx: -2.5, dy: -2.5)
                                ctx.stroke(Path(ellipseIn: ring), with: .color(.white), lineWidth: 1.4)
                            }
                        }
                        for b in model.blips {
                            if let pc = b.playerColor {
                                let r = CGRect(x: cx + b.x * radius - 2, y: cy + b.y * radius - 2, width: 4, height: 4)
                                ctx.fill(Path(ellipseIn: r), with: .color(pc))
                                if let name = b.playerName {
                                    ctx.draw(Text(name).font(.system(size: 6, weight: .bold)).foregroundColor(pc),
                                             at: CGPoint(x: cx + b.x * radius, y: cy + b.y * radius - 6))
                                }
                                continue
                            }
                            let side: CGFloat = b.large ? 3 : 2
                            let r = CGRect(x: cx + b.x * radius - side / 2, y: cy + b.y * radius - side / 2,
                                           width: side, height: side)
                            if b.isTarget && !model.hasIFF {
                                // No IFF: only the target blinks BrightRadar.
                                ctx.fill(Path(r), with: .color(novaSwiftUIColor(blinkOn ? brightRadar : dimRadar)))
                                continue
                            }
                            // With IFF the target alternates IFF colour and BrightRadar (0x0045d600).
                            let dot: Color = (b.isTarget && blinkOn) ? novaSwiftUIColor(brightRadar)
                                                                     : radarColor(b.relationship, iff: b.iffColor)
                            ctx.fill(b.large ? Path(r) : Path(ellipseIn: r), with: .color(dot))
                        }
                        // Home arrow far from origin (0x0045d600): shaft 25-50 px, 6 px wings at ±135°.
                        if blinkOn, let bearing = model.radarHomeBearing {
                            let px = designWidth > 0 ? size.width / designWidth : 1
                            func polar(_ from: CGPoint, _ deg: Double, _ len: CGFloat) -> CGPoint {
                                let rad = deg * .pi / 180
                                return CGPoint(x: from.x + CGFloat(sin(rad)) * len * px,
                                               y: from.y - CGFloat(cos(rad)) * len * px)
                            }
                            let center = CGPoint(x: cx, y: cy)
                            let tip = polar(center, bearing, 50)
                            var arrow = Path()
                            arrow.move(to: polar(center, bearing, 25))
                            arrow.addLine(to: tip)
                            for wing in [-135.0, 135.0] {
                                arrow.move(to: tip)
                                arrow.addLine(to: polar(tip, bearing + wing, 6))
                            }
                            ctx.stroke(arrow, with: .color(novaSwiftUIColor(dimRadar)), lineWidth: max(1, px))
                        }
                    }
                }
                .clipShape(Circle())   // contacts scroll off the rim, never pile on it
                ZStack {
                    RadarPlayerArrow().fill(playerMarker)
                    RadarPlayerArrow().stroke(.white.opacity(0.7), lineWidth: 0.5)
                }
                .frame(width: 9, height: 12)
                .rotationEffect(.degrees(model.headingDegrees))
                .position(x: cx, y: cy)
            }
        }
    }
}
