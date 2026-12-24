import Foundation
import SwiftUI
import NovaSwiftKit
import NovaSwiftPluginStore

@MainActor
final class PluginsModel: ObservableObject {
    enum Transfer: Equatable {
        case working(Double?)      // download/unpack; nil = indeterminate
        case failed(String)
    }

    @Published private(set) var entries: [PluginCatalogEntry] = PluginCatalog.all
    @Published private(set) var source: PluginCatalogSource = .bundled
    @Published private(set) var remoteError: String?
    @Published private(set) var isRefreshing = false
    var isOffline: Bool { remoteError != nil }
    @Published private(set) var transfers: [String: Transfer] = [:]
    @Published private(set) var installedVersions: [String: String] = [:]

    private var tasks: [String: Task<Void, Never>] = [:]
    /// Fires before the reload so HD can be switched on; installing an HD plug-in is the opt-in.
    var onHDContentInstalled: (([URL]) -> Void)?
    private let provider = PluginCatalogProvider()
    private var didLoad = false
    private var lastRemoteLoad: Date?
    private static let staleAfter: TimeInterval = 120

    var browser: PluginBrowser { PluginBrowser(entries: entries, installedVersions: installedVersions) }

    func entry(id: String) -> PluginCatalogEntry? { entries.first { $0.id == id } }

    func loadCatalog(force: Bool = false) async {
        if !didLoad {
            didLoad = true
            let provider = self.provider
            let local = await Task.detached(priority: .userInitiated) { provider.offline() }.value
            entries = local.document.plugins
            source = local.source
        }
        guard !isRefreshing else { return }
        if !force, let last = lastRemoteLoad, Date().timeIntervalSince(last) < Self.staleAfter { return }
        isRefreshing = true
        let provider = self.provider
        let result = await Task.detached(priority: .userInitiated) { await provider.load() }.value
        if entries != result.document.plugins {
            entries = result.document.plugins
            rescanInstalled()
        }
        source = result.source
        remoteError = result.remoteError
        if result.source == .remote { lastRemoteLoad = Date() }
        isRefreshing = false
    }

    private var scanGeneration = 0
    private var pluginsRoot: URL?

    func refresh(data: GameDataController) {
        pluginsRoot = data.importedPluginsDir
        rescanInstalled()
    }

    private func rescanInstalled() {
        guard let root = pluginsRoot else { return }
        scanGeneration += 1
        let generation = scanGeneration
        let ids = entries.map(\.id)
        Task {
            let versions = await Task.detached(priority: .userInitiated) {
                var versions: [String: String] = [:]
                for id in ids where PluginInstaller.isInstalled(id: id, in: root) {
                    versions[id] = PluginInstaller.info(id: id, in: root)?.version ?? ""
                }
                return versions
            }.value
            guard generation == scanGeneration, versions != installedVersions else { return }
            installedVersions = versions
        }
    }

    private func report(_ id: String, _ progress: Double?) {
        if case .working(let old)? = transfers[id], old.map({ Int($0 * 100) }) == progress.map({ Int($0 * 100) }) { return }
        transfers[id] = .working(progress)
    }

    func status(for entry: PluginCatalogEntry) -> PluginInstallStatus { browser.status(for: entry) }
    func transfer(for entry: PluginCatalogEntry) -> Transfer? { transfers[entry.id] }

    func install(_ entry: PluginCatalogEntry, data: GameDataController) {
        guard tasks[entry.id] == nil, !entry.downloadURLs.isEmpty, !isOffline else { return }
        transfers[entry.id] = .working(nil)
        let root = data.importedPluginsDir
        let deps = browser.missingDependencies(of: entry).compactMap { self.entry(id: $0) }
        let target = entry
        tasks[entry.id] = Task.detached { [weak self] in
            do {
                for dep in deps {
                    try await PluginInstallPipeline.install(dep, into: root, progress: { p in
                        Task { @MainActor in self?.report(target.id, p) }
                    })
                }
                try await PluginInstallPipeline.install(target, into: root, progress: { p in
                    Task { @MainActor in self?.report(target.id, p) }
                })
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.transfers[target.id] = nil
                    self.installedVersions[target.id] = target.version
                    self.refresh(data: data)
                    let installed = root.appendingPathComponent(target.id, isDirectory: true)
                    let packs = GameLibrary.discoverGraphicsPacks(in: [installed])
                    let tagged = target.tags.contains { $0.caseInsensitiveCompare("HD Graphics") == .orderedSame }
                    if tagged || !packs.isEmpty { self.onHDContentInstalled?(packs) }
                    data.reload()
                    self.tasks[target.id] = nil
                }
            } catch is CancellationError {
                await MainActor.run { [weak self] in
                    self?.transfers[target.id] = nil
                    self?.tasks[target.id] = nil
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.transfers[target.id] = .failed(error.localizedDescription)
                    self?.tasks[target.id] = nil
                }
            }
        }
    }

    func cancel(_ entry: PluginCatalogEntry) {
        tasks[entry.id]?.cancel()
        tasks[entry.id] = nil
        transfers[entry.id] = nil
    }

    func dismissFailure(_ entry: PluginCatalogEntry) { transfers[entry.id] = nil }

    func delete(_ entry: PluginCatalogEntry, data: GameDataController) {
        do {
            try PluginInstaller.delete(id: entry.id, from: data.importedPluginsDir, prebundled: false)
            refresh(data: data)
            data.reload()
        } catch {
            transfers[entry.id] = .failed(error.localizedDescription)
        }
    }

    func updateAll(data: GameDataController) {
        for entry in browser.updatesAvailable { install(entry, data: data) }
    }
}
