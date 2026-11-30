import SwiftUI
import Combine
import NovaSwiftKit
import NovaSwiftStory
import NovaSwiftNet
#if canImport(GameKit)
import GameKit
#endif

/// Top-level app state: current screen, settings, and the game data library
/// (base data + plug-in catalog with enabled state).
@MainActor
final class AppModel: ObservableObject {
    /// `.editor` is the macOS-only Plugin Editor, which replaces the game UI
    /// (see docs/PLUGIN_EDITOR.md); nothing else ever routes to it.
    enum Screen: Equatable { case launcher, mainMenu, loading, game, editor }

    @Published var screen: Screen = .launcher {
        didSet {
            HangWatchdog.note("screen -> \(screen)")
            audio.setMusicAllowed(screen == .mainMenu)
        }
    }

    /// A newly-created pilot whose scenario intro is playing. Presented
    /// full-screen at the `RootView` level (not nested in any dialog sheet) so
    /// the intro slideshow always covers the whole window.
    @Published var pendingIntro: CharRes?
    /// A warning to show once the game is up: the pilot referenced resources
    /// missing from the loaded data (STR# 140 #52).
    var pendingLoadNotice: String?

    /// Where a flight-training session should hand off when it ends.
    enum TutorialExit: Equatable { case play, menu }
    /// A running flight-training session (nil = none). Presented full-screen at
    /// the `RootView` level, like `pendingIntro`.
    @Published var tutorial: TutorialExit?
    /// A new pilot has finished their intro and is being offered flight training
    /// before the game begins.
    @Published var pendingTutorialOffer = false
    /// The roster pilot whose ship was just destroyed (no escape pod) — the
    /// authentic main menu shows "<name> has been killed" for it, as the
    /// original does for a loaded pilot whose ship is gone. Session-only.
    @Published var killedPilotID: UUID?

    /// The original's new-pilot travel hint state (`DAT_007cab1c`, STR# 2002
    /// #22-31; UI-11). A created pilot starts it at -3; a loaded pilot, a jump
    /// and every arrival latch it (see `TravelHintTracker`). Session-only, as in
    /// the original (it is never saved).
    let travelHints = TravelHintTracker()

    @Published var settings: GameSettings = .load()
    @Published var bindings: KeyBindings = .load()
    @Published var padBindings: PadBindings = .load()
    /// Hold-a-button radial menus on the pad (Controls → Controller → Action Wheels).
    @Published var actionWheels: ActionWheels = .load()
    /// The on-screen flight controls' arrangement (iOS; edited in Controls → Touch).
    @Published var touchLayout: TouchLayout = .load()
    @Published var data = GameDataController()

    /// The active pad-keyboard request (see `PadKeyboardView`): a controller
    /// player on iOS/macOS cursor-clicked a text field. Presented full-screen
    /// at the `RootView` level; nil = none. tvOS uses the system fullscreen
    /// keyboard instead (`TVTextEntry`).
    @Published var padKeyboard: PadKeyboardRequest?

    /// True while the Wi-Fi import receiver (`TVWebImportPanel`) is on screen.
    /// `RootView` must not auto-advance off the launcher while this is set:
    /// leaving the launcher unmounts the wizard and kills the server, cutting
    /// the browser off mid-batch — the data can validate "complete" the moment
    /// enough files land even though more are still uploading.
    @Published var webImportActive = false

    /// Catalog browse/install state for the plug-in store (see `Store/`).
    let store = PluginsModel()

    /// Shared audio system: SFX + music, driven by `settings`. Used by the game
    /// scene (flight/combat SFX) and the launcher (UI clicks, music, sound test).
    let audio = GameAudio()

    /// The persistent player pilot (credits, cargo, outfits, hull, location). The
    /// spaceport shops against it; it saves/resumes to disk. This is the live
    /// in-session pilot.
    let pilot = PilotStore()

    /// Live multiplayer session (presence + chat now; simulation sync later).
    /// Inactive until a session is started; reached everywhere via `model.session`.
    let session = MultiplayerSession()

    /// Cross-play (ENet): server browser, saved servers, plug-in swap for a join. See `Multiplayer/CrossPlayModel.swift`.
    let crossPlay = CrossPlayModel()
    private var crossPlayObserver: AnyCancellable?

    #if canImport(GameKit)
    /// Game Center sign-in state for online co-op. Authentication is kicked off at
    /// launch (`RootView`); it gates the "Online Co-op" entry.
    let gameCenter = GameCenterManager()
    #endif

    /// The durable library of all saved pilots (many `.evpilot` files + backups).
    /// Backed by iCloud or local storage per `settings.iCloudSaves` — built in
    /// `init` (after `settings`) so it can honour that toggle from launch.
    let roster: PilotRoster

    #if canImport(CloudKit)
    /// Cross-device game-data sync through the player's private iCloud —
    /// "import once, play everywhere". See `GameDataCloudSync`.
    let gameDataSync = GameDataCloudSync()
    #endif

    /// Why a save is being written — decides whether it's written at all (the
    /// original's cadence unless `frequentAutosave`) and whether a rotating
    /// backup is taken. See `PilotSaveReason`.
    typealias SaveReason = PilotSaveReason

    /// Authentic-UI graphics (real button / frame / backdrop PICTs) for menus and
    /// dialogs presented outside a play session. Built lazily from the loaded data
    /// and invalidated when the data changes.
    private var _uiGraphics: SpaceportGraphics?
    var uiGraphics: SpaceportGraphics? {
        if _uiGraphics == nil, let game = data.game { _uiGraphics = SpaceportGraphics(game: game) }
        return _uiGraphics
    }

    /// The game-wide `cölr` interface theme (button/list/grid/progress colours +
    /// fonts), resolved once from the loaded data and reused by all native
    /// chrome via `\.novaTheme`. Rebuilt when the data changes (plug-in toggle,
    /// import), same as `uiGraphics`.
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
        // Build the roster honouring the saved iCloud preference. Read the
        // preference directly (not via `self.settings`, which the class-init
        // rule forbids touching before every stored property is set) — it's the
        // same persisted blob `settings`'s initializer loads. Falls back to
        // local storage transparently if iCloud isn't reachable.
        roster = PilotRoster(preferICloud: GameSettings.load().iCloudSaves)
        // HD art for the selected pilot's ship is prepared before the rest.
        data.hdPriorityShipTypes = { [weak self] in
            self?.roster.selected.map { [$0.player.shipType] } ?? []
        }
        // Re-publish when the data controller changes so views observing AppModel refresh.
        dataObserver = data.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        // Only a new data set (or plug-in list) invalidates what's built from it.
        // `objectWillChange` also fires for every loading-progress tick, dozens
        // of times a second — rebuilding the spaceport art, re-scanning the
        // plug-in folders and re-checking HD packs on each one was a real cost.
        dataSetObserver = Publishers.Merge(data.$dataStamp.map { _ in () }, data.$plugins.map { _ in () })
            .sink { [weak self] in
                guard let self else { return }
                _uiGraphics = nil                // rebuild authentic-UI art against new data
                _uiTheme = nil                   // and the cölr interface theme
                store.refresh(data: data)
                // HD packs found by a load (e.g. copied into the plug-ins folder by hand).
                offerHDGraphics(packs: HDGraphics.shared.lastSearch?.packs ?? [], force: false)
            }
        store.onHDContentInstalled = { [weak self] packs in self?.offerHDGraphics(packs: packs, force: true) }
        // The Plugins screen reads the catalog, install state and downloads through
        // `model.store`; without this it only redrew when something else changed.
        storeObserver = store.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        // The roster is a nested ObservableObject reached through `model.roster`;
        // SwiftUI only re-renders on the *observed* object's change, so forward
        // its changes (pilot list, selection, iCloud/local state) up to AppModel
        // so the menus and Settings status update live.
        rosterObserver = roster.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        // Forward the multiplayer session's changes (presence/chat/unread) up so
        // views observing AppModel refresh, same as `roster`/`data`.
        sessionObserver = session.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        crossPlayObserver = crossPlay.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        wireCrossPlay()
        #if canImport(CloudKit)
        // Forward game-data sync state (remote availability, phase) the same way
        // so the setup wizard's restore card appears/updates live.
        gameDataSyncObserver = gameDataSync.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        #endif
        // Co-op story (NCB) sync: let the session read our control-bit vector to
        // share bits we earn in a shared storyline, and union bits a partner earns
        // into ours — strictly non-destructive (see `MultiplayerSession`).
        session.playerBitsProvider = { [weak self] in self?.pilot.state.setBits ?? [] }
        // Plug-in compatibility: the session verifies a joiner runs the same
        // enabled plug-ins as the host (a mismatch would desync the shared galaxy).
        session.pluginManifestProvider = { [weak self] in self?.currentPluginManifest() ?? .empty }
        session.onRemoteBitsEarned = { [weak self] bits in
            guard let self else { return }
            let before = pilot.state.setBits
            pilot.state.setBits.formUnion(bits)      // union only — never removes
            if pilot.state.setBits != before { pilot.save() }
        }
        // Trade / hand-off: apply a committed trade to the pilot — remove what we
        // gave, add what we received (credits, cargo, outfits) — then save.
        session.onTradeCommitted = { [weak self] give, receive in
            guard let self else { return }
            var s = pilot.state
            // The same arithmetic the Godot build applies (NovaSwiftNet.TradeRules).
            TradeRules.apply(give: give, receive: receive, credits: &s.credits, cargo: &s.cargo, outfits: &s.outfits)
            pilot.state = s
            pilot.save()
        }
        session.tradeHoldings = { [weak self] in
            guard let s = self?.pilot.state else { return (0, [:], [:]) }
            return (s.credits, s.cargo, s.outfits)
        }
        #if canImport(GameKit)
        // Forward Game Center sign-in changes so the "Online Co-op" entry updates.
        gameCenterObserver = gameCenter.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        // An accepted invite can arrive at any time — in flight, on the main menu,
        // from the Game Center app — so the session starts from here rather than
        // from whichever screen happens to be up. `hostID` is the inviter (nil when
        // we initiated, i.e. we host).
        gameCenter.onMatch = { [weak self] match, role in
            self?.startOnlineSession(match: match, role: role)
        }
        gameCenter.playerGroupProvider = { [weak self] in
            self?.currentPluginManifest().groupID ?? 0
        }
        #endif
        #if canImport(CloudKit) && canImport(GameKit)
        wireLobbyDirectory()
        // Pull our advert the moment the session ends, however it ends — Leave, a
        // dropped match, a quit. A listed lobby that nobody is hosting is worse
        // than no listing: it's a join request that will never be answered.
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

    // MARK: HD graphics prompt

    /// Pack names to ask about ("Enable HD Graphics?"), or nil when no prompt is up.
    @Published var hdPromptPacks: [String]?
    private static let hdPromptSeenKey = "com.novaswift.hdPromptSeen"

    /// Ask once per new pack while HD is off. `force` asks even if every pack
    /// was seen before (the player just installed HD content on purpose).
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

    /// Persist settings whenever they change materially, and push audio changes live.
    func commitSettings() {
        settings.save()
        audio.apply(settings: settings)
        data.setManualPluginOrder(settings.enhancements.manualPluginOrder)
    }
    func commitBindings() { bindings.save() }

    func commitPadBindings() { padBindings.save() }
    func commitActionWheels() { actionWheels.save() }
    func commitTouchLayout() { touchLayout.save() }

    // MARK: Online sessions

    /// Lobby name + stakes the player chose when hosting online. Held from the
    /// host-setup sheet until a match actually forms: matchmaking can take a while,
    /// and an invite accepted from outside the app has no sheet to read them from.
    /// Cleared once consumed; ignored when we join as a guest (the host owns rules).
    struct OnlineHostConfig: Equatable {
        var lobbyName: String
        var rules: SessionRules
        /// Advertise in the public lobby list. Off = invite-only.
        var listPublicly: Bool
    }
    @Published var onlineHostConfig: OnlineHostConfig?

    /// The name other players see. Local lobbies additionally tag secondary dev
    /// instances so two copies on one machine are tellable apart; online is always
    /// a real person, so it stays clean.
    var multiplayerDisplayName: String {
        let name = pilot.state.pilotName
        return name.isEmpty ? "Captain" : name
    }

    #if canImport(CloudKit) && canImport(GameKit)
    /// The public lobby list. Discovery only — it advertises a lobby and carries
    /// join requests; Game Center still forms and runs every match.
    let lobbyDirectory = OnlineLobbyDirectory()

    /// Keep our advert's roster count honest, and stop advertising a lobby that has
    /// filled up (`GKMatchRequest` caps a match at 4).
    private func wireLobbyDirectory() {
        lobbyDirectory.liveStateProvider = { [weak self] in
            guard let self else { return (playerCount: 1, isOpen: false) }
            let count = max(self.session.players.count, 1)
            return (playerCount: count, isOpen: self.session.isActive && count < 4)
        }
    }

    /// Approve a knock: invite them in, then clear it so they stop waiting.
    ///
    /// The invite is what actually admits them — approving in the directory alone
    /// does nothing, which is what keeps a lobby gated. Only clear the knock if the
    /// invite really went out: dismissing a failed one drops the player from the
    /// host's list having never been sent anything, and they'd wait for an invite
    /// that doesn't exist.
    func acceptJoinRequest(_ request: OnlineJoinRequest) async {
        guard await gameCenter.invite(playerID: request.playerID,
                                      into: session.gameCenterMatch) else { return }
        await lobbyDirectory.resolveJoinRequest(request)
    }

    func declineJoinRequest(_ request: OnlineJoinRequest) async {
        await lobbyDirectory.resolveJoinRequest(request)
    }

    /// Advertise a lobby the player just opened publicly.
    ///
    /// Deliberately independent of `session`: `minPlayers = 2` means a host alone
    /// has no `GKMatch` and therefore no session at all, so anything that waited for
    /// one could never advertise an empty lobby — the only kind worth advertising.
    /// The advert names `GKLocalPlayer.local.gamePlayerID`, which is the same id the
    /// session will adopt as its peer id once a match does form.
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
    /// Bring up an online session around a connected match, from wherever the
    /// player happens to be. `hostID` is the inviter, or nil when we initiated.
    ///
    /// Entering the game has to happen *before* the session starts: `startGameCenter`
    /// reads the pilot's current system, and `finishLoadingIntoGame` is what
    /// guarantees a pilot is started to read it from.
    func startOnlineSession(match: GKMatch, role: OnlineRole) {
        guard data.hasBaseData else {
            gameCenter.lastError = "Add your EV Nova data files before playing online."
            return
        }
        if screen != .game { finishLoadingIntoGame() }
        // Only a host's own config applies; a guest takes the host's rules over the
        // wire. `.autoMatch` has no config either — nobody set one up.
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
            // We're in — stop waiting and take our own knock back down. No-ops when
            // we came from an invite we never asked for.
            Task { await lobbyDirectory.clearMyJoinRequest(playerID: session.localPlayerID) }
        }
        #endif
    }
    #endif

    // MARK: Multiplayer plug-in compatibility

    /// Gameplay hashes + cosmetic flags cached by a per-file stamp (id + size + mtime), so building the manifest
    /// only re-reads plug-ins whose files actually changed. Persisted: classifying parses every container.
    private var pluginHashCache: [String: PluginGameplay.Result] = AppModel.loadGameplayCache()
    private static let gameplayCacheKey = "com.novaswift.mp.gameplayCache.v1"

    private static func loadGameplayCache() -> [String: PluginGameplay.Result] {
        guard let d = UserDefaults.standard.data(forKey: gameplayCacheKey),
              let v = try? JSONDecoder().decode([String: PluginGameplay.Result].self, from: d) else { return [:] }
        return v
    }
    private func saveGameplayCache() {
        // Bounded: only stamps of currently-discovered plug-ins are kept.
        let live = Set(data.plugins.map { pluginStamp($0) })
        let kept = pluginHashCache.filter { live.contains($0.key) }
        if let d = try? JSONEncoder().encode(kept) { UserDefaults.standard.set(d, forKey: Self.gameplayCacheKey) }
    }

    /// The local player's enabled-plug-in manifest, used to verify two players run the same GAMEPLAY content
    /// before playing together (`PluginGameplay`: art / sound / UI-only plug-ins are flagged `cosmetic` and
    /// never gate a join). Cheap after the first call; `warmPluginManifest()` does the first call off the main thread.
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

    /// What this install can offer a server / compare against one: gameplay plug-ins, the enabled total
    /// conversion and its add-ons.
    func currentPluginRequirements() -> PluginRequirements {
        let tc = data.plugins.first { $0.isEnabled && $0.isTotalConversion }
        return PluginRequirements(plugins: currentPluginManifest().plugins, totalConversion: tc?.id, addOns: tc?.addOnIDs ?? [])
    }

    /// Classifies + hashes the enabled plug-ins off the main thread so the first Multiplayer open doesn't hitch.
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

    /// Make sure data is loaded and the audio system is wired to it (music track +
    /// decoded SFX). Safe to call repeatedly.
    func prepareAudioAndData() {
        data.reloadIfNeeded()
        audio.attach(game: data.game)
        audio.setMusic(url: data.musicTrackURL())
        audio.apply(settings: settings)
        audio.startMusicIfEnabled()
    }

    /// From the port's native launcher, opens the authentic EV Nova main menu.
    /// The launcher only offers this once game data is present — there is no
    /// data-less "demo" to fall back to — but guard it anyway since `screen`
    /// is otherwise settable from anywhere.
    func startGame() {
        guard data.hasBaseData else { return }
        screen = .mainMenu
    }

    /// From the authentic main menu, New Pilot / Enter Ship begins play.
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

    // MARK: Flight training

    /// After a new pilot's intro, offer flight training — but only the first time
    /// (until completed/skipped once) and only when the tutorial-hints preference
    /// is on. Otherwise go straight into the game. Replayable any time from the
    /// main menu regardless of this gate.
    func offerTutorialAfterNewPilot() {
        if settings.tutorialHints, !TutorialProgress.hasCompleted, data.game != nil {
            pendingTutorialOffer = true
        } else {
            beginPlay()
        }
    }

    /// Begin a flight-training session. `exit` decides what happens when it ends.
    func startTutorial(exit: TutorialExit) {
        pendingTutorialOffer = false
        tutorial = exit
    }

    /// The player declined training from the new-pilot offer — go straight to play.
    func skipTutorialOffer() {
        pendingTutorialOffer = false
        beginPlay()
    }

    /// End the current training session (finished or skipped). Records that it's
    /// been seen so it isn't auto-offered again, then hands off per its `exit`.
    func finishTutorial() {
        let exit = tutorial
        tutorial = nil
        TutorialProgress.hasCompleted = true
        if exit == .play { beginPlay() }
    }

    // MARK: Multi-pilot flow (roster + scenarios)

    /// Create a new pilot from a chosen starting scenario and adopt it as the
    /// live pilot. Does not change the screen — the new-pilot UI shows the intro
    /// and then calls `beginPlay()`.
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

    /// Resume a saved pilot from the roster and enter the game. Marks it as the
    /// loaded pilot so "Enter Ship" resumes *this* one next time (rather than
    /// whatever happens to be newest).
    func play(_ save: PilotSave) {
        prepareAudioAndData()
        killedPilotID = nil
        roster.setSelected(save.id)
        var state = save.player
        if let game = data.game {
            // Loads at full shield/armor, with gone plug-in data pruned (UI-03).
            let repaired = state.normalizeForLoad(outfitExists: { game.outfit($0) != nil },
                                                  junkExists: { game.junk($0) != nil },
                                                  shipExists: { game.ship($0) != nil },
                                                  fallbackShipID: game.ships().first?.id)
            if repaired {
                Log.pilot.notice("play: pilot \(save.id, privacy: .public) referenced missing plug-in data; repaired on load")
                // The original warns before "preparing universe" (STR# 140 #52).
                let notice = game.stringList(140)?.string(at: 52) ?? ""
                pendingLoadNotice = notice.isEmpty ? nil : notice
            }
            // Explored nebulae are per session: opening the pilot re-runs
            // the region events of every explored system (D-1).
            let engine = StoryEngine(game: game, player: state)
            engine.pilotOpened()
            state = engine.player
        }
        pilot.begin(state: state, rosterID: save.id)
        travelHints.latch()                         // a loaded pilot has no hints (pilot_file.cpp:1602)
        // Migrate at adoption as well as at `finishLoadingIntoGame`. It's
        // idempotent, and the cost of a path that somehow skips it is no longer
        // cosmetic: the player's loadout is built purely from `outfits`, so an
        // un-migrated pilot would take off with no guns.
        if let game = data.game { pilot.migrateIfNeeded(game: game) }
        beginPlay()
    }

    /// "Enter Ship" — resume the *selected* (loaded) pilot. Returns false when
    /// there's no unambiguous pilot to resume (none selected, or several exist
    /// and the player hasn't chosen one), so the menu opens the pilot picker
    /// instead of silently grabbing the newest save.
    @discardableResult
    func enterShip() -> Bool {
        guard let save = roster.selected else { return false }
        // The loaded pilot was killed: Enter Ship only beeps until the pilot
        // is opened again (0x00486ed0 action 3).
        if save.id == killedPilotID {
            audio.play(.beep4)
            return true
        }
        play(save)
        return true
    }

    /// Turn iCloud pilot syncing on or off: persist the preference and migrate
    /// existing pilots into the new store (local ⇄ iCloud). Falls back to local
    /// transparently if iCloud isn't reachable.
    func setICloudSaves(_ on: Bool) {
        settings.iCloudSaves = on
        commitSettings()
        roster.useICloud(on)
    }

    #if canImport(CloudKit)
    // MARK: Game-data iCloud sync ("import once, play everywhere")

    /// The launch-time sync pass (`RootView.onAppear`). With data present,
    /// make sure the player's private iCloud holds this data set (fingerprint-
    /// guarded, so it's one cheap metadata fetch on every launch after the
    /// first). Without data, learn whether iCloud has a set to restore — the
    /// setup wizard offers it; tvOS just takes it, because a missing data dir
    /// there usually means the system purged the caches sandbox and silent
    /// self-heal beats making the player fetch their computer.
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

    /// Fire-and-forget upload after a successful import (wizard file pick,
    /// tvOS Wi-Fi receiver). No-op when the toggle is off or nothing changed.
    func uploadGameDataToCloud() {
        guard settings.iCloudGameData else { return }
        let dir = data.importedBaseDir
        Task { await gameDataSync.uploadIfNeeded(baseDir: dir) }
    }

    /// Download the archived data set from the player's iCloud and load it.
    /// Returns whether playable data resulted; failure details are on
    /// `gameDataSync.lastError` for the wizard to show.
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

    /// Persist the live pilot into its durable roster file (+ backup on land /
    /// manual save). A session that never went through `createPilot`/`play`
    /// (a dev autoplay run) has no roster id yet — adopt it into the roster
    /// now instead of leaving it un-persisted for the whole session.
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

    /// Strict Play death without a pod (FL-03): delete the live pilot's save,
    /// its backups and its iCloud/local copies, and forget the live mirror, so
    /// there's nothing to resume.
    func deleteStrictPlayPilot() {
        guard let id = pilot.rosterID else { return }
        Log.pilot.notice("deleting pilot \(id, privacy: .public) due to strict play death")
        roster.deleteAfterStrictPlayDeath(id)
        pilot.reset()
    }

    /// Back to the authentic EV Nova main menu (e.g. from the in-game pause menu).
    func returnToMainMenu() {
        audio.stopAllLoops()   // no beam/ambient loop bleeds from the game into the menu
        screen = data.hasBaseData ? .mainMenu : .launcher
    }

    /// All the way out to the port's native launcher.
    func exitToLauncher() {
        audio.stopAllLoops()
        screen = .launcher
    }
}
