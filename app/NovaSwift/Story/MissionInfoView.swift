import SwiftUI
import NovaSwiftKit
import NovaSwiftStory

/// In-flight Mission Info: PICT #8517, DITL #1012. Destination comes from `activeMissionSummaries()` so it matches the map arrow.
struct MissionInfoView: View {
    let graphics: SpaceportGraphics
    let game: NovaGame
    @ObservedObject var pilot: PilotStore
    var onClose: () -> Void

    @EnvironmentObject private var appModel: AppModel
    @Environment(\.flightNav) private var flightNav
    @StateObject private var localNav = NavigationModel(game: nil, startSystemID: 128)
    @State private var nested: LandedNested?

    @State private var summaries: [StoryEngine.MissionSummary] = []
    @State private var selectedID: Int?
    @State private var showStoryGuide = false
    @State private var storyGuideFocusKey: String?

    private var storylineTags: [Int: MissionStorylineTag] {
        appModel.settings.showMissionStorylineTags ? appModel.data.storylineTags : [:]
    }

    private static let frameID = 8517

    /// DITL #1012 rects, top-left anchored. Item 5 is off-frame; headers are baked into the PICT. A plug-in's DITL overrides these.
    private struct Items {
        let list, desc, abort, done: DITLItemRect
        init(_ game: NovaGame?) {
            let l = ditlItemLookup(game, 1012)
            list  = l(1, (left: 9,   top: 24,  w: 195, h: 84))  // idx1 — mission list
            desc  = l(3, (left: 218, top: 26,  w: 242, h: 91))  // idx3 — briefing/where-to-go
            abort = l(4, (left: 57,  top: 125, w: 99,  h: 25))  // idx4 — "Abort Mission"
            done  = l(0, (left: 290, top: 125, w: 99,  h: 25))  // idx0 — "Done"
        }
    }
    private var items: Items { Items(game) }

    private let amber = Color(red: 1.0, green: 0.7, blue: 0.28)

    /// 0x00446150: snd 151 open, 152 close, 153 for Abort with nothing selected.
    private func close() {
        appModel.audio.play(.beep3)
        onClose()
    }

    var body: some View {
        content.onAppear { appModel.audio.play(.beep2) }
    }

    private var content: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
                .contentShape(Rectangle()).onTapGesture { close() }
            if let frame = graphics.pict(Self.frameID) {
                chrome(frame: frame)
            }
        }
        .novaResponsive()
        .cursorCancel(close)
        .cursorModal()
        .onAppear(perform: rebuild)
        // 0x00446150 action 6, command slot 9.
        .missionWindowKeys { press in
            guard nested == nil else { return false }
            let map = appModel.bindings.token(for: .galaxyMap)
            guard !map.isEmpty, KeyToken.from(press) == map else { return false }
            openMap()
            return true
        }
        .sheet(item: $nested) { kind in
            LandedWindowCover(kind: kind, graphics: graphics, pilot: pilot, nav: flightNav ?? localNav,
                              fullscreenMap: appModel.settings.fullscreenGalaxyMap,
                              closeToken: appModel.bindings.token(for: .playerInfo),
                              onClose: { nested = nil })
                .cursorHost()
        }
        .storylineGuideSheet(isPresented: $showStoryGuide, game: game, player: { pilot.state },
                             storylineKey: storyGuideFocusKey)
    }

    private var selected: StoryEngine.MissionSummary? {
        summaries.first { $0.id == selectedID }
    }

    private func rebuild() {
        let engine = StoryEngine(game: game, player: pilot.state)
        summaries = engine.activeMissionSummaries()
        if selectedID == nil || !summaries.contains(where: { $0.id == selectedID }) {
            selectedID = summaries.first?.id
        }
    }

    private func openStoryline(_ key: String) {
        storyGuideFocusKey = key
        showStoryGuide = true
    }

    /// Preselects the destination only with flags 0x0100.
    private func openMap() {
        let preselect = selected.flatMap {
            StoryEngine(game: game, player: pilot.state).activeMissionMapSystem($0.id)
        }
        if flightNav == nil { localNav.configure(game: game, startSystemID: pilot.state.currentSystem) }
        nested = .map(preselect)
    }

    private func abortSelected() {
        guard let m = selected, m.canAbort else { return }
        let engine = StoryEngine(game: game, player: pilot.state)
        engine.abortMission(m.id)
        pilot.state = engine.player
        pilot.save()
        rebuild()
    }


    private func cx(_ i: (left: Int, top: Int, w: Int, h: Int), _ nw: CGFloat) -> CGFloat { CGFloat(i.left) - nw / 2 }
    private func cy(_ i: (left: Int, top: Int, w: Int, h: Int), _ nh: CGFloat) -> CGFloat { CGFloat(i.top) - nh / 2 }

    private func chrome(frame: CGImage) -> some View {
        let nw = CGFloat(frame.width), nh = CGFloat(frame.height)
        let space = NovaSpace(width: nw, height: nh)
        return GeometryReader { geo in
            let scale = novaFrameScale(frame: CGSize(width: nw, height: nh), viewport: geo.size)
            ZStack(alignment: .topLeading) {
                Image(decorative: frame, scale: 1).interpolation(.high).resizable()
                    .frame(width: nw, height: nh)

                // 0x00446e00, item 6.
                NovaText(OriginalText(game: game).date(for: pilot.state), size: 10,
                         color: Color(white: 0.75), width: 122, align: .trailing)
                    .novaPlace(space, 343 - nw / 2, 4 - nh / 2)

                missionList
                    .frame(width: CGFloat(items.list.w), height: CGFloat(items.list.h), alignment: .top)
                    .clipped()
                    .novaPlace(space, cx(items.list, nw), cy(items.list, nh))

                description
                    .frame(width: CGFloat(items.desc.w), height: CGFloat(items.desc.h), alignment: .topLeading)
                    .clipped()
                    .novaPlace(space, cx(items.desc, nw), cy(items.desc, nh))

                // STR# 150 #35 and #5 (0x00446e00).
                NovaButton(graphics: graphics,
                           title: graphics.buttonLabel(SpaceportLabel.abort, fallback: "Abort"),
                           width: CGFloat(items.abort.w - 26),
                           enabled: selected?.canAbort ?? false,
                           onRefused: { if selected == nil { appModel.audio.play(.beep4) } },
                           action: abortSelected)
                    .novaPlace(space, cx(items.abort, nw), cy(items.abort, nh))

                NovaButton(graphics: graphics,
                           title: graphics.buttonLabel(SpaceportLabel.done, fallback: "Done"),
                           width: CGFloat(items.done.w - 26), action: close)
                    .novaPlace(space, cx(items.done, nw), cy(items.done, nh))

                #if os(iOS) || os(tvOS)
                NovaButton(graphics: graphics, title: "Map", width: 73, action: openMap)
                    .accessibilityLabel("Show the selected mission on the galaxy map")
                    .novaPlace(space, 174 - nw / 2, cy(items.done, nh))
                #endif
            }
            .frame(width: nw, height: nh, alignment: .topLeading)
            .cursorScaleEffect(scale)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }

    @ViewBuilder
    private var missionList: some View {
        if summaries.isEmpty {
            VStack {
                Spacer()
                NovaText("No active missions.", size: 11, color: Color(white: 0.6),
                         width: CGFloat(items.list.w), align: .center)
                Spacer()
            }
        } else {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(summaries) { m in
                        HStack(spacing: 3) {
                            Button { selectedID = m.id } label: {
                                NovaText((m.failed ? "• " : "") + m.name, size: 11,
                                         color: m.id == selectedID ? .white : Color(white: 0.78),
                                         width: CGFloat(items.list.w) - 24, align: .leading)
                                    .padding(.vertical, 3).padding(.leading, 5)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.novaPlain)
                            if let tag = storylineTags[m.id] {
                                StorylineTagBadge(title: tag.title) { openStoryline(tag.key) }
                                    .padding(.trailing, 4)
                            }
                        }
                        .background(m.id == selectedID ? amber.opacity(0.28) : .clear)
                    }
                }
            }
            .cursorScrollable()
        }
    }

    /// Only the QuickBrief, wildcards expanded (0x00446e00).
    @ViewBuilder
    private var description: some View {
        if let m = selected {
            ScrollView(showsIndicators: false) {
                NovaText(m.payload, size: 10, color: Color(white: 0.82),
                         width: CGFloat(items.desc.w), align: .leading)
            }
            .cursorScrollable()
        }
    }
}
