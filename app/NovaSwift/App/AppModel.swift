import SwiftUI
import Combine
import NovaSwiftKit
import NovaSwiftStory
import NovaSwiftNet
#if canImport(GameKit)
import GameKit
#endif

@MainActor
final class AppModel: ObservableObject {
    /// `.editor` is the macOS-only Plugin Editor, which replaces the game UI
    /// and nothing else routes to it.
    enum Screen: Equatable { case launcher, mainMenu, loading, game, editor }

    @Published var screen: Screen = .launcher {
        didSet {
            HangWatchdog.note("screen -> \(screen)")
            audio.setMusicAllowed(screen == .mainMenu)
        }
    }

    /// Presented at `RootView` level so the intro covers the whole window.
    @Published var pendingIntro: CharRes?
    /// STR# 140 #52.
    var pendingLoadNotice: String?

    enum TutorialExit: Equatable { case play, menu }
    @Published var tutorial: TutorialExit?
    @Published var pendingTutorialOffer = false
    /// Menu shows "<name> has been killed". Session-only.
    @Published var killedPilotID: UUID?

    /// `DAT_007cab1c`, STR# 2002 #22-31 (UI-11). Never saved.
    let travelHints = TravelHintTracker()

    @Published var settings: GameSettings = .load()
    @Published var bindings: KeyBindings = .load()
    @Published var padBindings: PadBindings = .load()
    @Published var actionWheels: ActionWheels = .load()
    @Published var touchLayout: TouchLayout = .load()
    @Published var data = GameDataController()

    @Published var padKeyboard: PadKeyboardRequest?

    /// `RootView` must not leave the launcher while set, or the server dies mid-upload.
    @Published var webImportActive = false

    let store = PluginsModel()

    let audio = GameAudio()

    let pilot = PilotStore()

    let session = MultiplayerSession()

    let crossPlay = CrossPlayModel()
    private var crossPlayObserver: AnyCancellable?

    #if canImport(GameKit)
    let gameCenter = GameCenterManager()
    #endif

    let roster: PilotRoster

    #if canImport(CloudKit)
    let gameDataSync = GameDataCloudSync()
    #endif

    typealias SaveReason = PilotSaveReason

    /// Invalidated when the data changes.
    private var _uiGraphics: SpaceportGraphics?
    var uiGraphics: SpaceportGraphics? {
        if _uiGraphics == nil, let game = data.game { _uiGraphics = SpaceportGraphics(game: game) }
        return _uiGraphics
    }

    private var _uiTheme: NovaUITheme?
    var uiTheme: NovaUITheme {
        if _uiTheme == nil { _uiTheme = NovaUITheme(colr: data.game?.colr()) }
        return _uiTheme ?? .fallback
    }

    private var dataObserver: AnyCancellable?
    private var storeObserver: AnyCancellable?
    private var rosterObserver: AnyCancellable?
    private var sessionObserver: AnyCancellable?
    private var dataSetObserver: AnyCancellable?
    #if canImport(CloudKit)
    private var gameDataSyncObserver: AnyCancellable?
    #endif
    #if canImport(GameKit)
    private var gameCenterObserver: AnyCancellable?
    private var sessionActiveObserver: AnyCancellable?
    #endif

    init() {
        // Read the preference directly: `self.settings` can't be touched before init completes.
        roster = PilotRoster(preferICloud: GameSettings.load().iCloudSaves)
        data.hdPriorityShipTypes = { [weak self] in
            self?.roster.selected.map { [$0.player.shipType] } ?? []
        }
        dataObserver = data.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        // `objectWillChange` fires on every loading tick, so only data-set changes invalidate.
        dataSetObserver = Publishers.Merge(data.$dataStamp.map { _ in () }, data.$plugins.map { _ in () })
            .sink { [weak self] in
                guard let self else { return }
                _uiGraphics = nil                // rebuild authentic-UI art against new data
                _uiTheme = nil                   // and the cölr interface theme
                store.refresh(data: data)
                offerHDGraphics(packs: HDGraphics.shared.lastSearch?.packs ?? [], force: false)
            }
        store.onHDContentInstalled = { [weak self] packs in self?.offerHDGraphics(packs: packs, force: true) }
        storeObserver = store.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        // Nested ObservableObjects must be forwarded or SwiftUI won't re-render.
        rosterObserver = roster.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        sessionObserver = session.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        crossPlayObserver = crossPlay.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        wireCrossPlay()
        #if canImport(CloudKit)
        gameDataSyncObserver = gameDataSync.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        #endif
        // NCB co-op sync is union only.
        session.playerBitsProvider = { [weak self] in self?.pilot.state.setBits ?? [] }
        // A plug-in mismatch would desync the galaxy.
        session.pluginManifestProvider = { [weak self] in self?.currentPluginManifest() ?? .empty }
        session.onRemoteBitsEarned = { [weak self] bits in
            guard let self else { return }
            let before = pilot.state.setBits
            pilot.state.setBits.formUnion(bits)      // union only — never removes
            if pilot.state.setBits != before { pilot.save() }
        }
        session.onTradeCommitted = { [weak self] give, receive in
            guard let self else { return }
            var s = pilot.state
            TradeRules.apply(give: give, receive: receive, credits: &s.credits, cargo: &s.cargo, outfits: &s.outfits)
            pilot.state = s
            pilot.save()
        }
        session.tradeHoldings = { [weak self] in
            guard let s = self?.pilot.state else { return (0, [:], [:]) }
            return (s.credits, s.cargo, s.outfits)
        }
        #if canImport(GameKit)
        gameCenterObserver = gameCenter.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        // Invites can arrive any time, so start from here. `hostID` nil means we host.
        gameCenter.onMatch = { [weak self] match, role in
            self?.startOnlineSession(match: match, role: role)
        }
        gameCenter.playerGroupProvider = { [weak self] in
            self?.currentPluginManifest().groupID ?? 0
        }
        #endif
        #if canImport(CloudKit) && canImport(GameKit)
        wireLobbyDirectory()
        sessionActiveObserver = session.$isActive
            .removeDuplicates()
            .sink { [weak self] active in
                guard !active else { return }
                Task { await self?.lobbyDirectory.withdraw() }
            }
        #endif
        audio.apply(settings: settings)
        store.refresh(data: data)
    }


    @Published var hdPromptPacks: [String]?
    private static let hdPromptSeenKey = "com.novaswift.hdPromptSeen"

    /// `force` asks even if every pack was seen.
    func offerHDGraphics(packs: [URL], force: Bool) {
        guard !settings.hdGraphics, hdPromptPacks == nil else { return }
        let names = packs.map { $0.deletingPathExtension().lastPathComponent }
        var seen = Set(UserDefaults.standard.stringArray(forKey: Self.hdPromptSeenKey) ?? [])
        let fresh = names.filter { !seen.contains($0) }
        guard force || !fresh.isEmpty else { return }
        seen.formUnion(names)
        UserDefaults.standard.set(Array(seen).sorted(), forKey: Self.hdPromptSeenKey)
        hdPromptPacks = fresh.isEmpty ? names : fresh
    }

    func enableHDGraphics() {
        hdPromptPacks = nil
        settings.hdGraphics = true
        commitSettings()
        HDGraphics.shared.update(settings: settings)
        Task { await data.prewarmHDGraphics() }
    }

    func declineHDGraphics() { hdPromptPacks = nil }

    func commitSettings() {
        settings.save()
        audio.apply(settings: settings)
        data.setManualPluginOrder(settings.enhancements.manualPluginOrder)
    }
    func commitBindings() { bindings.save() }

    func commitPadBindings() { padBindings.save() }
    func commitActionWheels() { actionWheels.save() }
    func commitTouchLayout() { touchLayout.save() }


    /// Held until a match forms; guests take the host's rules.
    struct OnlineHostConfig: Equatable {
        var lobbyName: String
        var rules: SessionRules
        var listPublicly: Bool
    }
    @Published var onlineHostConfig: OnlineHostConfig?

    var multiplayerDisplayName: String {
        let name = pilot.state.pilotName
        return name.isEmpty ? "Captain" : name
    }

    #if canImport(CloudKit) && canImport(GameKit)
    let lobbyDirectory = OnlineLobbyDirectory()

    /// `GKMatchRequest` caps at 4.
    private func wireLobbyDirectory() {
        lobbyDirectory.liveStateProvider = { [weak self] in
            guard let self else { return (playerCount: 1, isOpen: false) }
            let count = max(self.session.players.count, 1)
            return (playerCount: count, isOpen: self.session.isActive && count < 4)
        }
    }

    /// Only the invite admits them; clear the knock only if it was sent.
    func acceptJoinRequest(_ request: OnlineJoinRequest) async {
        guard await gameCenter.invite(playerID: request.playerID,
                                      into: session.gameCenterMatch) else { return }
        await lobbyDirectory.resolveJoinRequest(request)
    }

    func declineJoinRequest(_ request: OnlineJoinRequest) async {
        await lobbyDirectory.resolveJoinRequest(request)
    }

    /// Independent of `session`: a lone host has no `GKMatch`.
    func publishOnlineLobby(_ config: OnlineHostConfig) async {
        let manifest = currentPluginManifest()
        await lobbyDirectory.publish(OnlineLobby(
            hostPlayerID: GKLocalPlayer.local.gamePlayerID,
            name: config.lobbyName.isEmpty ? "\(multiplayerDisplayName)'s Lobby" : config.lobbyName,
            hostName: multiplayerDisplayName,
            playerCount: max(session.players.count, 1),
            maxPlayers: 4,
            pluginCount: manifest.count,
            pluginSignature: manifest.signature,
            allowPvP: config.rules.allowPvP))
    }
    #endif

    #if canImport(GameKit)
    /// Enter the game before starting the session: `startGameCenter` reads the pilot's system.
    func startOnlineSession(match: GKMatch, role: OnlineRole) {
        guard data.hasBaseData else {
            gameCenter.lastError = "Add your EV Nova data files before playing online."
            return
        }
        if screen != .game { finishLoadingIntoGame() }
        let config = role == .hosting ? onlineHostConfig : nil
        session.startGameCenter(
            match: match, displayName: multiplayerDisplayName,
            systemID: pilot.state.currentSystem,
            shipTypeID: pilot.state.shipType,
            role: role,
            lobbyName: config?.lobbyName ?? "",
            rules: config?.rules ?? .fullStakes)
        onlineHostConfig = nil
        #if canImport(CloudKit)
        if case .guest = role {
            Task { await lobbyDirectory.clearMyJoinRequest(playerID: session.localPlayerID) }
        }
        #endif
    }
    #endif


    /// Cached by id + size + mtime; classifying parses every container.
    private var pluginHashCache: [String: PluginGameplay.Result] = AppModel.loadGameplayCache()
    private static let gameplayCacheKey = "com.novaswift.mp.gameplayCache.v1"

    private static func loadGameplayCache() -> [String: PluginGameplay.Result] {
        guard let d = UserDefaults.standard.data(forKey: gameplayCacheKey),
              let v = try? JSONDecoder().decode([String: PluginGameplay.Result].self, from: d) else { return [:] }
        return v
    }
    private func saveGameplayCache() {
        let live = Set(data.plugins.map { pluginStamp($0) })
        let kept = pluginHashCache.filter { live.contains($0.key) }
        if let d = try? JSONEncoder().encode(kept) { UserDefaults.standard.set(d, forKey: Self.gameplayCacheKey) }
    }

    /// First call is slow; see `warmPluginManifest()`.
    func currentPluginManifest() -> PluginManifest {
        let requirements = data.plugins.filter(\.isEnabled).map { bundle -> PluginRequirement in
            let stamp = pluginStamp(bundle)
            let result = pluginHashCache[stamp] ?? {
                let r = PluginGameplay.analyze(bundle)
                pluginHashCache[stamp] = r
                saveGameplayCache()
                return r
            }()
            return PluginRequirement(id: bundle.id, name: bundle.name, contentHash: result.hash, cosmetic: result.cosmetic)
        }
        return PluginManifest(requirements)
    }

    func currentPluginRequirements() -> PluginRequirements {
        let tc = data.plugins.first { $0.isEnabled && $0.isTotalConversion }
        return PluginRequirements(plugins: currentPluginManifest().plugins, totalConversion: tc?.id, addOns: tc?.addOnIDs ?? [])
    }

    func warmPluginManifest() async {
        let missing = data.plugins.filter { $0.isEnabled && pluginHashCache[pluginStamp($0)] == nil }
        guard !missing.isEmpty else { return }
        let stamps = missing.map { ($0, pluginStamp($0)) }
        let results = await Task.detached(priority: .utility) {
            stamps.map { ($0.1, PluginGameplay.analyze($0.0)) }
        }.value
        for (stamp, r) in results { pluginHashCache[stamp] = r }
        saveGameplayCache()
        objectWillChange.send()
    }

    private func pluginStamp(_ bundle: PluginBundle) -> String {
        let fm = FileManager.default
        var parts = [bundle.id]
        for url in bundle.allFileURLs.sorted(by: { $0.path < $1.path }) {
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? -1
            let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
            parts.append("\(url.lastPathComponent)|\(size)|\(Int(mtime))")
        }
        return parts.joined(separator: ";")
    }

    func prepareAudioAndData() {
        data.reloadIfNeeded()
        audio.attach(game: data.game)
        audio.setMusic(url: data.musicTrackURL())
        audio.apply(settings: settings)
        audio.startMusicIfEnabled()
    }

    func startGame() {
        guard data.hasBaseData else { return }
        screen = .mainMenu
    }

    func beginPlay() {
        screen = .loading
    }

    func finishLoadingIntoGame() {
        prepareAudioAndData()
        if let game = data.game {
            pilot.ensureStarted(game: game)
            pilot.migrateIfNeeded(game: game)
        }
        screen = .game
    }


    func offerTutorialAfterNewPilot() {
        if settings.tutorialHints, !TutorialProgress.hasCompleted, data.game != nil {
            pendingTutorialOffer = true
        } else {
            beginPlay()
        }
    }

    func startTutorial(exit: TutorialExit) {
        pendingTutorialOffer = false
        tutorial = exit
    }

    func skipTutorialOffer() {
        pendingTutorialOffer = false
        beginPlay()
    }

    func finishTutorial() {
        let exit = tutorial
        tutorial = nil
        TutorialProgress.hasCompleted = true
        if exit == .play { beginPlay() }
    }


    @discardableResult
    func createPilot(name: String, isMale: Bool, strictPlay: Bool = false, scenario: CharRes,
                     nickname: String = "", shipName: String? = nil) -> CharRes? {
        prepareAudioAndData()
        guard let game = data.game else { return nil }
        let save = roster.create(name: name, isMale: isMale, strictPlay: strictPlay, scenario: scenario, game: game,
                                 nickname: nickname, shipName: shipName)
        roster.setSelected(save.id)                 // a new pilot becomes the loaded one
        pilot.begin(state: save.player, rosterID: save.id)
        pilot.migrateIfNeeded(game: game)
        travelHints.beginNewPilot()                 // new_pilot_flow end: hint state -3
        return scenario
    }

    func play(_ save: PilotSave) {
        prepareAudioAndData()
        killedPilotID = nil
        roster.setSelected(save.id)
        var state = save.player
        if let game = data.game {
            let repaired = state.normalizeForLoad(outfitExists: { game.outfit($0) != nil },
                                                  junkExists: { game.junk($0) != nil },
                                                  shipExists: { game.ship($0) != nil },
                                                  fallbackShipID: game.ships().first?.id)
            if repaired {
                Log.pilot.notice("play: pilot \(save.id, privacy: .public) referenced missing plug-in data; repaired on load")
                let notice = game.stringList(140)?.string(at: 52) ?? ""
                pendingLoadNotice = notice.isEmpty ? nil : notice
            }
            // Explored nebulae are per session (D-1).
            let engine = StoryEngine(game: game, player: state)
            engine.pilotOpened()
            state = engine.player
        }
        pilot.begin(state: state, rosterID: save.id)
        travelHints.latch()                         // a loaded pilot has no hints (pilot_file.cpp:1602)
        // Migrate here too: an unmigrated pilot would take off with no guns.
        if let game = data.game { pilot.migrateIfNeeded(game: game) }
        beginPlay()
    }

    /// False when no pilot is unambiguously selected.
    @discardableResult
    func enterShip() -> Bool {
        guard let save = roster.selected else { return false }
        // 0x00486ed0 action 3.
        if save.id == killedPilotID {
            audio.play(.beep4)
            return true
        }
        play(save)
        return true
    }

    func setICloudSaves(_ on: Bool) {
        settings.iCloudSaves = on
        commitSettings()
        roster.useICloud(on)
    }

    #if canImport(CloudKit)

    /// tvOS restores automatically since the system may purge the cache.
    func syncGameDataWithCloud() async {
        guard settings.iCloudGameData else { return }
        if data.hasBaseData {
            await gameDataSync.uploadIfNeeded(baseDir: data.importedBaseDir)
        } else {
            await gameDataSync.refreshRemoteStatus()
            #if os(tvOS)
            if gameDataSync.remote != nil { await restoreGameDataFromCloud() }
            #endif
        }
    }

    func uploadGameDataToCloud() {
        guard settings.iCloudGameData else { return }
        let dir = data.importedBaseDir
        Task { await gameDataSync.uploadIfNeeded(baseDir: dir) }
    }

    @discardableResult
    func restoreGameDataFromCloud() async -> Bool {
        do {
            try await gameDataSync.restore(into: data.importedBaseDir)
            await data.reloadAsync()
            return data.hasBaseData
        } catch {
            return false
        }
    }
    #endif

    /// Adopts rosterless sessions (dev autoplay).
    func autosave(reason: SaveReason) {
        guard pilot.started else { return }     // e.g. a Strict Play pilot just deleted
        guard reason.shouldSave(frequentAutosave: settings.enhancements.frequentAutosave,
                                strictPlay: pilot.state.isStrictPlay) else {
            Log.pilot.debug("autosave(\(String(describing: reason), privacy: .public)): skipped — not an original save point")
            return
        }
        HangWatchdog.note("autosave(\(reason))")
        let id = pilot.rosterID ?? roster.adopt(state: pilot.state, game: data.game).id
        if pilot.rosterID == nil { pilot.bind(rosterID: id) }
        roster.persist(id: id, state: pilot.state, game: data.game, backup: reason.wantsBackup)
    }

    /// FL-03.
    func deleteStrictPlayPilot() {
        guard let id = pilot.rosterID else { return }
        Log.pilot.notice("deleting pilot \(id, privacy: .public) due to strict play death")
        roster.deleteAfterStrictPlayDeath(id)
        pilot.reset()
    }

    func returnToMainMenu() {
        audio.stopAllLoops()   // no beam/ambient loop bleeds from the game into the menu
        screen = data.hasBaseData ? .mainMenu : .launcher
    }

    func exitToLauncher() {
        audio.stopAllLoops()
        screen = .launcher
    }
}
