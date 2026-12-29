import Foundation
import SwiftUI
import CoreText
import NovaSwiftKit
import NovaSwiftStory
import NovaSwiftPluginStore

/// Locates game data and the plug-in catalog, tracks which plug-ins are enabled,
/// and produces a merged `NovaGame` for the engine.
///
/// Data sources, in priority order:
///  1. User-imported base data in Application Support (the mobile BYO-data path).
///  2. A dev override via the `NOVASWIFT_DATA` environment variable (points at a
///     `Nova Files` folder) — used when running from the repo.
///  3. A bundled plug-in catalog (prebundled, toggleable).
@MainActor
final class GameDataController: ObservableObject {
    @Published private(set) var hasBaseData = false
    @Published private(set) var plugins: [PluginBundle] = []
    @Published private(set) var failedPluginFiles: [PluginLoadFailure] = []
    @Published private(set) var status: String = "No game data imported yet."

    /// `hasBaseData` flips on any one file; gate "import done" on `isBaseDataComplete`.
    @Published private(set) var missingEssentials: [String] = []
    var isBaseDataComplete: Bool { hasBaseData && missingEssentials.isEmpty }

    /// Changes on every reload, unlike `hasBaseData`.
    @Published private(set) var dataStamp = UUID()

    /// Kept apart from `status` so prewarm chatter doesn't overwrite the launcher summary.
    @Published private(set) var prewarmProgress: PrewarmProgress?
    /// Never decreases.
    @Published private(set) var prewarmFraction: Double = 0

    private(set) var game: NovaGame?
    private var loaded = false

    /// Off (the original): every installed plug-in loads alphabetically (`GameLibrary.originalPluginOrder`).
    @Published private(set) var manualPluginOrder = GameSettings.load().enhancements.manualPluginOrder
    private var pluginsAreManual = false

    private(set) var storylineTags: [Int: MissionStorylineTag] = [:]
    private var storylineTagCache: StorylineTagCache?

    init() {
        Self.registerBundledFallbackFonts()
    }


    private var appSupport: URL {
        NovaStorage.root.appendingPathComponent("NovaSwift", isDirectory: true)
    }

    var importedBaseDir: URL { appSupport.appendingPathComponent("Base/Nova Files", isDirectory: true) }
    var importedPluginsDir: URL { appSupport.appendingPathComponent("Plugins", isDirectory: true) }

    private var bundledPluginsDir: URL? {
        Bundle.main.url(forResource: "Plugins", withExtension: nil)
    }

    nonisolated static let audioExtensions: Set<String> = GameFileDiscovery.audioExtensions

    nonisolated static func discoverAudioFiles(in directory: URL) -> [URL] {
        GameFileDiscovery.discoverAudioFiles(in: directory)
    }

    /// Copyrighted fonts: imported by the player, never bundled.
    nonisolated static let fontExtensions: Set<String> = GameFileDiscovery.fontExtensions

    nonisolated static func discoverFontFiles(in directory: URL) -> [URL] {
        GameFileDiscovery.discoverFontFiles(in: directory)
    }

    nonisolated static let videoExtensions: Set<String> = GameFileDiscovery.videoExtensions

    nonisolated static func discoverVideoFiles(in directory: URL) -> [URL] {
        GameFileDiscovery.discoverVideoFiles(in: directory)
    }

    nonisolated static func registerFonts(from directory: URL) {
        for url in discoverFontFiles(in: directory) { registerFont(at: url) }
        NovaFontAvailability.reset()
    }

    /// SIL-OFL stand-ins for Charcoal/Geneva (`NovaFontFallback`).
    nonisolated static func registerBundledFallbackFonts() {
        for name in NovaFontFallback.bundledFontFileNames {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf")
                ?? Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts")
            else {
                Log.data.error("Bundled fallback font \(name, privacy: .public).ttf not found in app bundle")
                continue
            }
            registerFont(at: url)
        }
        NovaFontAvailability.reset()
    }

    nonisolated static func registerFont(at url: URL) {
        var error: Unmanaged<CFError>?
        let ok = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
        if !ok, let error {
            let nsError = error.takeUnretainedValue() as Error as NSError
            if nsError.code != CTFontManagerError.alreadyRegistered.rawValue {
                Log.data.error("Font registration failed for \(url.lastPathComponent, privacy: .public): \(nsError, privacy: .public)")
            }
        }
    }

    private func resolveBaseDir() -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: importedBaseDir.path),
           !GameLibrary.discoverResourceFiles(in: importedBaseDir).isEmpty {
            return importedBaseDir
        }
        if let dev = ProcessInfo.processInfo.environment["NOVASWIFT_DATA"],
           !dev.isEmpty, fm.fileExists(atPath: dev) {
            return URL(fileURLWithPath: dev)
        }
        return nil
    }

    private func resolvePluginDirs() -> [URL] {
        var dirs: [URL] = []
        if let b = bundledPluginsDir { dirs.append(b) }
        if FileManager.default.fileExists(atPath: importedPluginsDir.path) {
            dirs.append(importedPluginsDir)
        }
        if let dev = ProcessInfo.processInfo.environment["NOVASWIFT_PLUGINS"], !dev.isEmpty {
            dirs.append(URL(fileURLWithPath: dev))
        }
        return dirs
    }


    func reloadIfNeeded() { if !loaded { reload() } }

    func reloadIfNeededAsync() async { if !loaded { await reloadAsync() } }

    /// Reports go through an `AsyncStream` because per-callback Tasks have no ordering guarantee.
    func prewarm() async {
        guard let game else { return }
        let reports = AsyncStream<PrewarmProgress> { continuation in
            Task.detached(priority: .userInitiated) {
                game.prewarm { continuation.yield($0) }
                continuation.finish()
            }
        }
        // Reports arrive per sprite; publish about 20 a second.
        var lastPublished = Date.distantPast
        for await report in reports {
            let now = Date()
            guard report.completed >= report.total || report.phase != prewarmProgress?.phase
                    || now.timeIntervalSince(lastPublished) >= 0.05 else { continue }
            lastPublished = now
            prewarmProgress = report
            prewarmFraction = max(prewarmFraction, report.fraction)
        }
        await prewarmHDGraphics()
        await prewarmStorylineTags(game: game)
    }

    func reloadGraphicsPacks() async {
        guard let game else { return }
        let dirs = resolvePluginDirs()
        let packs = GameLibrary.discoverGraphicsPacks(in: dirs)
        let graphics = GameLibrary.graphicsCatalog(resources: game.resources, plugins: plugins,
                                                   graphicsPacks: packs, flatPluginOrder: !pluginsAreManual)
        HDGraphics.shared.noteSearch(dirs: dirs, packs: packs)
        HDGraphics.shared.install(catalog: graphics, game: game, settings: GameSettings.load())
        await prewarmHDGraphics()
    }

    private var hdPrewarmTask: Task<Void, Never>?

    func prewarmHDGraphics() async {
        // Clear a finished task ourselves: awaiting it doesn't suspend, so waiting for the owner would spin the main actor.
        while let running = hdPrewarmTask {
            await running.value
            if hdPrewarmTask == running { hdPrewarmTask = nil }
        }
        let task = Task { await runHDPrewarm() }
        hdPrewarmTask = task
        await task.value
        if hdPrewarmTask == task { hdPrewarmTask = nil }
    }

    var hdPriorityShipTypes: () -> [Int] = { [] }

    private func runHDPrewarm() async {
        HDGraphics.shared.update(settings: GameSettings.load())
        guard HDGraphics.shared.isActive else { return }
        let phase = "Preparing HD graphics"
        let first = Set(hdPriorityShipTypes().compactMap { game?.shan($0)?.baseSpriteID })
        let reports = AsyncStream<PrewarmProgress> { continuation in
            Task.detached(priority: .userInitiated) {
                HDGraphics.shared.prewarm(first: first) { done, total in
                    continuation.yield(PrewarmProgress(phase: phase, completed: done, total: total))
                }
                continuation.finish()
            }
        }
        var lastPublished = Date.distantPast
        for await report in reports {
            let now = Date()
            guard report.completed >= report.total || report.phase != prewarmProgress?.phase
                    || now.timeIntervalSince(lastPublished) >= 0.05 else { continue }
            lastPublished = now
            prewarmProgress = report
        }
    }

    private func prewarmStorylineTags(game: NovaGame) async {
        prewarmProgress = PrewarmProgress(phase: "Charting storylines", completed: 0, total: 1)
        if let cached = storylineTagCache?.load() {
            storylineTags = cached
            prewarmProgress = PrewarmProgress(phase: "Charting storylines", completed: 1, total: 1)
            prewarmFraction = max(prewarmFraction, 1)
            return
        }
        let cache = storylineTagCache
        let tags = await Task.detached(priority: .userInitiated) {
            StorylineAnalyzer(game: game).storylineTags()
        }.value
        storylineTags = tags
        prewarmProgress = PrewarmProgress(phase: "Charting storylines", completed: 1, total: 1)
        prewarmFraction = max(prewarmFraction, 1)
        cache?.store(tags)
    }

    func reload() {
        HangWatchdog.note("data reload")
        guard let (baseDir, baseFiles) = prepareReload() else { return }
        do {
            let sink = PluginLoadFailureSink()
            let (merged, dropped) = try Self.mergeData(baseFiles: baseFiles, plugins: plugins, flat: !pluginsAreManual,
                                                       fallback: sessionPluginOverride == nil, failures: sink)
            failedPluginFiles = sink.failures
            switchOffIncompleteTC(dropped)
            applyMerged(merged, baseDir: baseDir, baseFiles: baseFiles, droppedTC: dropped)
        } catch {
            applyMergeFailure(String(describing: error), baseDir: baseDir)
        }
    }

    func reloadAsync() async {
        guard let (baseDir, baseFiles) = prepareReload() else { return }
        let pluginsSnapshot = plugins
        let flat = !pluginsAreManual
        let fallback = sessionPluginOverride == nil
        let sink = PluginLoadFailureSink()
        let (merged, dropped, errorText): (ResourceCollection?, String?, String?) =
            await Task.detached(priority: .userInitiated) {
                do {
                    let r = try Self.mergeData(baseFiles: baseFiles, plugins: pluginsSnapshot, flat: flat,
                                               fallback: fallback, failures: sink)
                    return (r.merged, r.droppedTC, nil)
                } catch { return (nil, nil, String(describing: error)) }
            }.value
        failedPluginFiles = sink.failures
        if let merged {
            switchOffIncompleteTC(dropped)
            applyMerged(merged, baseDir: baseDir, baseFiles: baseFiles, droppedTC: dropped)
        } else {
            applyMergeFailure(errorText ?? "unknown error", baseDir: baseDir)
        }
    }

    /// No fallback during a server's borrowed plug-in set, which must match exactly.
    private nonisolated static func mergeData(baseFiles: [URL], plugins: [PluginBundle], flat: Bool, fallback: Bool,
                                              failures: PluginLoadFailureSink) throws -> (merged: ResourceCollection, droppedTC: String?) {
        guard fallback else {
            return (try GameLibrary.merge(baseFiles: baseFiles, plugins: plugins, flatPluginOrder: flat, failures: failures), nil)
        }
        return try GameLibrary.mergePlayable(baseFiles: baseFiles, plugins: plugins, flatPluginOrder: flat, failures: failures)
    }

    private func switchOffIncompleteTC(_ id: String?) {
        guard id != nil else { return }
        for i in plugins.indices where plugins[i].isTotalConversion { plugins[i].isEnabled = false }
        Self.savePluginState(plugins)
    }

    private func prepareReload() -> (baseDir: URL, baseFiles: [URL])? {
        loaded = true
        var discovered: [PluginBundle] = []
        for dir in resolvePluginDirs() {
            discovered.append(contentsOf: GameLibrary.discoverPlugins(in: dir))
        }
        // Persisted state wins for order; in-memory enables are merged so a just-made toggle survives a reload.
        let persisted = Self.loadPluginState()
        let inMemory = Set(pluginsAreManual ? plugins.filter(\.isEnabled).map(\.id) : [])
        plugins = PluginSet.arrange(discovered: discovered,
                                    persisted: persisted.map { PluginEnableState(id: $0.id, isEnabled: $0.isEnabled) },
                                    inMemoryEnabled: inMemory, manual: manualPluginOrder,
                                    tcAddOns: tcAddOnLists)
        // Multiplayer server plug-in set: applied over the player's choices and never saved.
        if let only = sessionPluginOverride {
            for i in plugins.indices { plugins[i].isEnabled = only.contains(plugins[i].id) }
        }
        pluginsAreManual = manualPluginOrder
        Log.data.debug("reload: \(self.plugins.count, privacy: .public) plug-in(s) discovered, \(self.plugins.filter(\.isEnabled).count, privacy: .public) enabled")

        guard let baseDir = resolveBaseDir() else {
            hasBaseData = false
            missingEssentials = []
            game = nil
            status = "No EV Nova data found. Import your game data to play. \(plugins.count) plug-in(s) ready."
            Log.data.notice("reload: no base game data found (checked \(self.importedBaseDir.path, privacy: .public) and NOVASWIFT_DATA) — \(self.plugins.count, privacy: .public) plug-in(s) ready but nothing to play")
            return nil
        }
        Log.data.info("reload: using base data at \(baseDir.path, privacy: .public)")
        Self.registerFonts(from: baseDir)
        // Total conversions ship fonts (Sillycon.ttf) that their `ïntf.statusFont` names.
        for url in TCAddOns.fontFiles(in: mediaDirectories()) { Self.registerFont(at: url) }
        NovaFontAvailability.reset()
        return (baseDir, GameLibrary.discoverResourceFiles(in: baseDir))
    }

    #if os(macOS)
    func editorMergeInputs() -> (baseFiles: [URL], flatPluginOrder: Bool)? {
        guard let dir = resolveBaseDir() else { return nil }
        return (GameLibrary.discoverResourceFiles(in: dir), !pluginsAreManual)
    }
    #endif

    /// `[<STR# id>] S<n>`, from the data folder or its parent.
    nonisolated static func loadIniOverrides(near baseDir: URL) -> [Int: [Int: String]] {
        for dir in [baseDir, baseDir.deletingLastPathComponent()] {
            let hit = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?
                .first { $0.caseInsensitiveCompare("EVNova.ini") == .orderedSame }
            if let hit, let data = try? Data(contentsOf: dir.appendingPathComponent(hit)) {
                return IniStringOverrides.parse(data)
            }
        }
        return [:]
    }

    private func applyMerged(_ merged: ResourceCollection, baseDir: URL, baseFiles: [URL], droppedTC: String? = nil) {
        let fingerprint = GameLibrary.fingerprint(baseFiles: baseFiles, plugins: plugins, flatPluginOrder: !pluginsAreManual)
        let spriteCache = SpriteDiskCache(fingerprint: fingerprint)
        var newGame = NovaGame(merged, spriteCache: spriteCache)
        newGame.iniStringOverrides = Self.loadIniOverrides(near: baseDir)
        game = newGame
        // In-file NSgx resources and `.nsx` sidecars.
        let graphicsDirs = resolvePluginDirs()
        let graphicsPacks = GameLibrary.discoverGraphicsPacks(in: graphicsDirs)
        let graphics = GameLibrary.graphicsCatalog(resources: merged, plugins: plugins,
                                                   graphicsPacks: graphicsPacks, flatPluginOrder: !pluginsAreManual)
        HDGraphics.shared.noteSearch(dirs: graphicsDirs, packs: graphicsPacks)
        HDGraphics.shared.install(catalog: graphics, game: newGame, settings: GameSettings.load())
        Task { await prewarmHDGraphics() }
        if let game { CreditsFormatting.refresh(from: game) }
        storylineTagCache = StorylineTagCache(fingerprint: fingerprint)
        storylineTags = [:]   // stale from any previous data set until `prewarm()` recomputes
        hasBaseData = true
        dataStamp = UUID()
        missingEssentials = Self.findMissingEssentials(in: merged)
        status = "Loaded \(merged.totalCount) resources from base + \(plugins.filter(\.isEnabled).count) plug-in(s)."
        if let droppedTC {
            status += " \u{201C}\(droppedTC)\u{201D} is an incomplete total conversion, so it was switched off."
        }
        if !missingEssentials.isEmpty {
            status += " Still missing: \(missingEssentials.joined(separator: ", ")) — add the rest of your Nova Files."
        }
        let byType = merged.typeCounts.map { "\($0.type)=\($0.count)" }.joined(separator: ", ")
        Log.data.info("reload: loaded \(merged.totalCount, privacy: .public) resource(s) from base (\(baseFiles.count, privacy: .public) file(s)) + \(self.plugins.filter(\.isEnabled).count, privacy: .public) plug-in(s) — by type: \(byType, privacy: .public)")
    }

    /// Only things whose absence wedges the app, so unusual data sets aren't blocked.
    private nonisolated static func findMissingEssentials(in merged: ResourceCollection) -> [String] {
        GameFileDiscovery.missingEssentials(in: merged)   // shared with the Godot frontend's importer
    }

    private func applyMergeFailure(_ message: String, baseDir: URL) {
        hasBaseData = false
        missingEssentials = []
        game = nil
        status = "Failed to load data: \(message)"
        Log.data.error("reload: failed to merge game data from \(baseDir.path, privacy: .public): \(message, privacy: .public)")
    }

    func setManualPluginOrder(_ on: Bool) {
        guard on != manualPluginOrder else { return }
        manualPluginOrder = on
        if loaded { reload() }
    }


    /// While non-nil, exactly these plug-in ids are enabled, whatever the player's saved choices say. Nothing
    /// is persisted: set it back to nil and the player's own set is back. Used to join a server that runs
    /// a different plug-in set (docs/development/MULTIPLAYER.md).
    private(set) var sessionPluginOverride: Set<String>?

    var enabledPluginIDs: Set<String> { Set(plugins.filter(\.isEnabled).map(\.id)) }

    /// Tear down any flight scene first: the loaded `NovaGame` is replaced.
    func setSessionPluginOverride(_ ids: Set<String>?) async {
        sessionPluginOverride = ids
        await reloadAsync()
    }

    func setPlugin(_ id: String, enabled: Bool) {
        guard sessionPluginOverride == nil else { return }   // the Plugins screen is read-only during a borrowed set
        // Total conversions can be toggled even without manual plug-in order.
        guard PluginSet.setEnabled(&plugins, id: id, enabled: enabled, manual: manualPluginOrder) else { return }
        Self.savePluginState(plugins)
        reload()
    }


    /// An enhancement: the original needs files copied into the conversion's Plug-Ins folder. Same JSON as Godot's `tcAddOns`.
    @Published private(set) var tcAddOnLists: TCAddOns.Lists = GameDataController.loadTCAddOnLists()
    private static let tcAddOnsKey = "com.novaswift.plugins.tcaddons.v1"

    private static func loadTCAddOnLists() -> TCAddOns.Lists {
        guard let data = UserDefaults.standard.data(forKey: tcAddOnsKey),
              let l = try? JSONDecoder().decode(TCAddOns.Lists.self, from: data) else { return [:] }
        return l
    }

    private func commitTCAddOns(_ changed: Bool) {
        guard changed else { return }
        if let data = try? JSONEncoder().encode(tcAddOnLists) { UserDefaults.standard.set(data, forKey: Self.tcAddOnsKey) }
        TCAddOns.apply(tcAddOnLists, to: &plugins)
        reload()
    }
    func addOnAdd(tc: String, id: String) { var l = tcAddOnLists; let c = TCAddOns.add(&l, tc: tc, id: id); tcAddOnLists = l; commitTCAddOns(c) }
    func addOnRemove(tc: String, id: String) { var l = tcAddOnLists; let c = TCAddOns.remove(&l, tc: tc, id: id); tcAddOnLists = l; commitTCAddOns(c) }
    func addOnSetEnabled(tc: String, id: String, enabled: Bool) {
        var l = tcAddOnLists; let c = TCAddOns.setEnabled(&l, tc: tc, id: id, enabled: enabled); tcAddOnLists = l; commitTCAddOns(c)
    }
    func addOnMove(tc: String, id: String, by offset: Int) {
        var l = tcAddOnLists; let c = TCAddOns.move(&l, tc: tc, id: id, by: offset); tcAddOnLists = l; commitTCAddOns(c)
    }

    /// "Nova Plug-ins" before "Nova Files", as the original.
    func mediaDirectories() -> TCAddOns.MediaDirectories {
        var m = TCAddOns.mediaDirectories(plugins: plugins, baseDir: resolveBaseDir())
        if TCAddOns.selectedTC(plugins) == nil {
            for d in resolvePluginDirs() where !m.plugIns.contains(d.standardizedFileURL) { m.plugIns.append(d.standardizedFileURL) }
        }
        return m
    }

    /// Later plug-ins override earlier ones' `(type,id)` resources.
    func movePlugin(id: String, by offset: Int) {
        guard PluginSet.move(&plugins, id: id, by: offset, manual: manualPluginOrder) else { return }
        Self.savePluginState(plugins)
        reload()
    }

    func movePlugin(id: String, toIndex index: Int) {
        guard let from = plugins.firstIndex(where: { $0.id == id }) else { return }
        let target = max(0, min(plugins.count - 1, index))
        var delta = target - from
        guard delta != 0 else { return }
        let step = delta > 0 ? 1 : -1
        var moved = false
        while delta != 0 {
            guard PluginSet.move(&plugins, id: id, by: step, manual: manualPluginOrder) else { break }
            moved = true
            delta -= step
        }
        guard moved else { return }
        Self.savePluginState(plugins)
        reload()
    }

    /// Array order is the load order.
    private struct PersistedPluginState: Codable {
        let id: String
        let isEnabled: Bool
    }

    private static let pluginStateKey = "com.novaswift.plugins.state.v2"

    private static func loadPluginState() -> [PersistedPluginState] {
        guard let data = UserDefaults.standard.data(forKey: pluginStateKey),
              let s = try? JSONDecoder().decode([PersistedPluginState].self, from: data) else { return [] }
        return s
    }

    private static func savePluginState(_ plugins: [PluginBundle]) {
        let s = plugins.map { PersistedPluginState(id: $0.id, isEnabled: $0.isEnabled) }
        if let data = try? JSONEncoder().encode(s) {
            UserDefaults.standard.set(data, forKey: pluginStateKey)
        }
    }

    /// Prebundled plug-ins can be disabled but not deleted.
    func isPrebundled(_ plugin: PluginBundle) -> Bool {
        guard let bundled = bundledPluginsDir, let first = plugin.allFileURLs.first else { return false }
        return first.path.hasPrefix(bundled.path)
    }

    func deletePlugin(_ plugin: PluginBundle) {
        guard !isPrebundled(plugin) else { return }
        let fm = FileManager.default
        let folder = importedPluginsDir.appendingPathComponent(plugin.id, isDirectory: true)
        if fm.fileExists(atPath: folder.path) {
            try? fm.removeItem(at: folder)
        } else {
            for url in plugin.fileURLs { try? fm.removeItem(at: url) }
        }
        reload()
    }

    @discardableResult
    func importPlugin(from src: URL) throws -> String {
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        try fm.createDirectory(at: importedPluginsDir, withIntermediateDirectories: true)
        let ext = src.pathExtension.lowercased()
        let id: String

        if ext == "zip" {
            // `PluginInstaller.install` deletes its input, so pass it a copy.
            id = src.deletingPathExtension().lastPathComponent
            let tmp = fm.temporaryDirectory.appendingPathComponent(src.lastPathComponent)
            if fm.fileExists(atPath: tmp.path) { try? fm.removeItem(at: tmp) }
            try fm.copyItem(at: src, to: tmp)
            _ = try PluginInstaller.install(archiveAt: tmp, id: id, into: importedPluginsDir)
        } else {
            var isDir: ObjCBool = false
            fm.fileExists(atPath: src.path, isDirectory: &isDir)
            // Classic Mac resource files often have no extension; store them as .rez.
            let looksLikeResourceFile = !isDir.boolValue && !GameLibrary.resourceExtensions.contains(ext)
                && ["", "rsrc", "res"].contains(ext) && (try? ResourceFile.read(contentsOf: src)) != nil
            guard isDir.boolValue || GameLibrary.resourceExtensions.contains(ext) || looksLikeResourceFile else {
                throw PluginInstallError.unsupportedArchive
            }
            id = looksLikeResourceFile
                ? src.deletingPathExtension().lastPathComponent + ".rez" : src.lastPathComponent
            let dest = importedPluginsDir.appendingPathComponent(id, isDirectory: isDir.boolValue)
            // Staged, so an interrupted copy (iCloud) can't leave a partial plug-in.
            let staging = fm.temporaryDirectory.appendingPathComponent("plugin-\(UUID().uuidString)", isDirectory: isDir.boolValue)
            defer { try? fm.removeItem(at: staging) }
            try fm.copyItem(at: src, to: staging)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.moveItem(at: staging, to: dest)
        }
        reload()
        return id
    }

    func defaultPlayerShip() -> ShipRes? {
        game?.ship(128) ?? game?.ships().first
    }

    /// `STR# 130` #2 (`FUN_004ab5d0`): plug-ins then Nova Files; bare name, `.mov`, `.mp3`.
    func musicTrackURL() -> URL? {
        guard let name = game?.stringList(130)?.string(at: 2), !name.isEmpty else { return nil }
        let fm = FileManager.default
        let media = mediaDirectories()
        let folders: [String: [URL]] = ["Nova Plug-ins": media.plugIns, "Nova Files": media.novaFiles]
        for candidate in OriginalAudio.musicCandidates(name: name) {
            for dir in folders[candidate.folder] ?? [] {
                let direct = dir.appendingPathComponent(candidate.file)
                if fm.fileExists(atPath: direct.path) { return direct }
                if let hit = Self.discoverAudioFiles(in: dir).first(where: {
                    $0.lastPathComponent.caseInsensitiveCompare(candidate.file) == .orderedSame
                }) { return hit }
            }
        }
        return nil
    }

    /// "Race 1.mov".."Race 4.mov"; index = winner colour (1 blue, 2 green, 3 yellow, 4 red).
    func raceVideoURL(index: Int) -> URL? {
        videoURL(named: "Race \(index).mov")
    }

    func videoURL(named name: String) -> URL? {
        // Ui_PlayMovieFileModal 0x0049db00: no movies with "QuickTime Movies" off.
        guard GameSettings.load().playMovies else { return nil }
        // Ui_PlayMovieFileModal (0x0049db00): "Nova Plug-ins" first, then "Nova Files".
        return TCAddOns.findMedia(named: name, in: mediaDirectories())
    }
}
