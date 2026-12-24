import SwiftUI
import NovaSwiftKit
import NovaSwiftStory

/// The Shipyard "Info" dialog. Photo variant: DITL #1019 on PICT #8507; hull without a picture: DITL #1005 on PICT #8506.
/// Nova Swift presentation (`modernDialogs`) draws its own card instead.
struct ShipInfoView: View {
    @EnvironmentObject private var model: AppModel
    let graphics: SpaceportGraphics
    let ship: ShipRes?
    /// Cost line override (Shipyard passes the net price); nil shows base `cost`.
    var priceText: String? = nil
    var onDone: () -> Void

    private var game: NovaGame { graphics.game }

    var body: some View {
        Group {
            if model.settings.modernDialogs {
                modernCard
            } else {
                authentic
            }
        }
        .cursorCancel(onDone)
    }


    @ViewBuilder private var authentic: some View {
        if let ship, let photo = picture(ship), let frame = graphics.pict(8507) {
            photoDialog(ship, photo: photo, frame: frame)
        } else if let ship, let frame = graphics.pict(8506) {
            textDialog(ship, frame: frame)
        } else {
            modernCard
        }
    }

    private func photoDialog(_ ship: ShipRes, photo: (image: CGImage, isDedicated: Bool), frame: CGImage) -> some View {
        let d = DITLPlacement(game, 1019, frame: frame)
        return NovaMenu(frame: frame, overlay: true) { space in
            let pic = d.rect(6, top: 6, left: 7, bottom: 406, right: 607)
            ShipyardPictureView(picture: photo).frame(width: pic.width, height: pic.height).clipped()
                .ditlPlace(space, d, pic)
            let name = d.rect(2, top: 413, left: 7, bottom: 437, right: 607)
            NovaText(ship.displayName, size: 15, width: name.width, align: .center, weight: .bold)
                .ditlPlace(space, d, name)
            let stats = d.rect(4, top: 442, left: 11, bottom: 534, right: 267)
            authStatBlock(ship).frame(width: stats.width, height: stats.height, alignment: .topLeading)
                .ditlPlace(space, d, stats)
            let weapons = d.rect(7, top: 442, left: 266, bottom: 501, right: 608)
            authWeaponsBlock(ship, width: max(0, weapons.width - 2))
                .frame(width: weapons.width, height: weapons.height, alignment: .topLeading)
                .ditlPlace(space, d, weapons)
            let ok = d.rect(0, top: 507, left: 503, bottom: 532, right: 602)
            NovaButton(graphics: graphics,
                       title: graphics.buttonLabel(SpaceportLabel.done, fallback: "Done"),
                       ditl: ok, action: onDone)
                .ditlPlace(space, d, ok)
        }
    }

    private func textDialog(_ ship: ShipRes, frame: CGImage) -> some View {
        let d = DITLPlacement(game, 1005, frame: frame)
        return NovaMenu(frame: frame, overlay: true) { space in
            let name = d.rect(2, top: 3, left: 3, bottom: 27, right: 243)
            NovaText(ship.displayName, size: 13, width: name.width, align: .center, weight: .bold)
                .ditlPlace(space, d, name)
            let body = d.rect(4, top: 32, left: 9, bottom: 246, right: 243)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 6) {
                    authStatBlock(ship)
                    authWeaponsBlock(ship, width: max(0, body.width - 8))
                    let blurb = classDescription(ship)
                    if !blurb.isEmpty {
                        NovaText(blurb, size: 9, width: max(0, body.width - 8), align: .leading).padding(.top, 2)
                    }
                }
            }
            .cursorScrollable()
            .frame(width: body.width, height: body.height, alignment: .topLeading)
            .ditlPlace(space, d, body)
            let ok = d.rect(0, top: 253, left: 86, bottom: 278, right: 160)
            NovaButton(graphics: graphics,
                       title: graphics.buttonLabel(SpaceportLabel.done, fallback: "Done"),
                       ditl: ok, action: onDone)
                .ditlPlace(space, d, ok)
        }
    }

    private func authStatBlock(_ s: ShipRes) -> some View {
        HStack(alignment: .top, spacing: 12) {
            authStatColumn([("Speed", "\(s.speed)"), ("Accel", "\(s.acceleration)"),
                            ("Turn", "\(s.turnRate)"), ("Mass", "\(s.mass)"),
                            ("Cargo", "\(s.cargoSpace)"), ("Fuel", "\(s.fuelCapacity / 100)")])
            authStatColumn([("Shield", "\(s.shield)"), ("Armor", "\(s.armor)"),
                            ("Guns", "\(s.maxGuns)"), ("Turrets", "\(s.maxTurrets)"),
                            ("Crew", "\(s.crew)"), ("Cost", priceText ?? s.cost.creditsAbbreviated)])
        }
    }

    private func authStatColumn(_ rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(rows, id: \.0) { label, value in
                HStack(spacing: 4) {
                    NovaText(label, size: 9, color: .gray, width: 44, align: .leading)
                    NovaText(value, size: 9, width: 66, align: .leading, shrinkToFit: true)
                }
            }
        }
    }

    private func authWeaponsBlock(_ s: ShipRes, width: CGFloat) -> some View {
        let weapons = standardWeapons(s)
        return VStack(alignment: .leading, spacing: 2) {
            NovaText("Standard Weapons", size: 10, weight: .bold)
            NovaText(weapons.isEmpty ? "None" : weapons.joined(separator: ", "),
                     size: 9, color: weapons.isEmpty ? .gray : .white, width: width, align: .leading)
        }
    }

    private func classDescription(_ s: ShipRes) -> String {
        SpaceportShops.classDescription(s, game: game)
    }


    private static let frameSize = CGSize(width: 520, height: 480)

    @ViewBuilder private var modernCard: some View {
        GeometryReader { geo in
            let scale = novaFrameScale(frame: Self.frameSize, viewport: geo.size)
            modernCardBody
                .frame(width: Self.frameSize.width, height: Self.frameSize.height)
                .background(
                    RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.06))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(novaAmber.opacity(0.4)))
                )
                .cursorScaleEffect(scale)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }

    @ViewBuilder private var modernCardBody: some View {
        if let ship {
            VStack(spacing: 8) {
                modernPicture
                NovaText(ship.displayName, size: 15, width: 460, align: .center, weight: .bold)
                if !ship.subtitle.novaDisplayName.isEmpty {
                    NovaText(ship.subtitle.novaDisplayName, size: 11, color: .gray, width: 460, align: .center)
                }
                Divider().overlay(novaAmber.opacity(0.3)).frame(width: 440)
                HStack(alignment: .top, spacing: 24) {
                    modernStatColumn(modernLeftStats(ship))
                    modernStatColumn(modernRightStats(ship))
                    modernWeaponsColumn(ship).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(width: 460, alignment: .leading)
                Spacer(minLength: 0)
                HStack {
                    Spacer()
                    NovaButton(graphics: graphics,
                               title: graphics.buttonLabel(SpaceportLabel.done, fallback: "Done"),
                               width: 73, action: onDone)
                }
                .frame(width: 460)
            }
            .padding(18)
        } else {
            VStack(spacing: 16) {
                NovaText("No ship information available.", size: 12)
                NovaButton(graphics: graphics,
                           title: graphics.buttonLabel(SpaceportLabel.done, fallback: "Done"),
                           width: 73, action: onDone)
            }
            .padding(18)
        }
    }

    @ViewBuilder private var modernPicture: some View {
        ZStack {
            Color.black
            if let ship, let picture = picture(ship) {
                ShipyardPictureView(picture: picture)
            } else {
                Image(systemName: "airplane").font(.system(size: 48)).foregroundStyle(.gray)
            }
        }
        .frame(width: 220, height: 200).clipped()
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.12)))
    }

    private func modernLeftStats(_ s: ShipRes) -> [(String, String)] {
        [("Speed", "\(s.speed)"), ("Accel", "\(s.acceleration)"), ("Turn", "\(s.turnRate)"),
         ("Mass", "\(s.mass)"), ("Cargo", "\(s.cargoSpace) t"), ("Fuel", modernFuel(s))]
    }

    private func modernRightStats(_ s: ShipRes) -> [(String, String)] {
        [("Shield", "\(s.shield)"), ("Armor", "\(s.armor)"), ("Guns", "\(s.maxGuns)"),
         ("Turrets", "\(s.maxTurrets)"), ("Crew", "\(s.crew)"), ("Cost", priceText ?? s.cost.creditsAbbreviated)]
    }

    private func modernFuel(_ s: ShipRes) -> String {
        let jumps = s.fuelCapacity / 100
        guard jumps > 0 else { return "—" }
        return "\(jumps) jump\(jumps == 1 ? "" : "s")"
    }

    private func modernStatColumn(_ rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(rows, id: \.0) { label, value in
                HStack(spacing: 6) {
                    NovaText(label, size: 11, color: .gray, width: 52, align: .leading)
                    NovaText(value, size: 11, width: 62, align: .leading, shrinkToFit: true)
                }
            }
        }
    }

    @ViewBuilder private func modernWeaponsColumn(_ s: ShipRes) -> some View {
        let weapons = standardWeapons(s)
        let outfits = standardOutfits(s)
        VStack(alignment: .leading, spacing: 3) {
            NovaText("Standard Weapons", size: 11, weight: .bold)
            if weapons.isEmpty {
                NovaText("None", size: 10, color: .gray)
            } else {
                ForEach(weapons, id: \.self) { NovaText($0, size: 10, width: 168, align: .leading) }
            }
            if !outfits.isEmpty {
                NovaText("Standard Outfits", size: 11, weight: .bold).padding(.top, 5)
                ForEach(outfits, id: \.self) { NovaText($0, size: 10, width: 168, align: .leading) }
            }
        }
    }


    private func picture(_ s: ShipRes) -> (image: CGImage, isDedicated: Bool)? {
        if let pic = graphics.shipPicture(s) { return (pic, true) }
        if let frame = graphics.shipFallbackPicture(s) { return (frame, false) }
        return nil
    }

    private func standardWeapons(_ s: ShipRes) -> [String] { SpaceportShops.standardWeapons(s, game: game) }

    private func standardOutfits(_ s: ShipRes) -> [String] { SpaceportShops.standardOutfits(s, game: game) }
}
