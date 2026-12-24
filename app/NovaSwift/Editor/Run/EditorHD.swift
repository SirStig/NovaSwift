#if os(macOS)
import Foundation
import NovaSwiftKit

/// Editor games use a different data set, so this installs installed packs then the document's art into the shared `HDGraphics`.
/// Total conversions skip installed packs; the game's HD state is restored after the last editor game.
final class EditorHD: @unchecked Sendable {
    static let shared = EditorHD()

    struct Inputs: Sendable {
        var plugins: [PluginBundle]
        var installed: ResourceCollection?
        var settings: GameSettings
    }

    private let lock = NSLock()
    private var installedKey: Int?
    private var owners = Set<ObjectIdentifier>()
    private var restoreTask: Task<Void, Never>?

    @MainActor
    static func inputs(app: AppModel, base: ResourceCollection?) -> Inputs {
        let usesInstalled = (base?.totalCount ?? 0) > 0
        return Inputs(plugins: app.data.plugins,
                      installed: usesInstalled ? app.data.game?.resources : nil,
                      settings: app.settings)
    }

    /// Blocking; call off the main actor.
    @discardableResult
    func ensure(collection: ResourceCollection, game: NovaGame, inputs: Inputs) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let packs = inputs.installed == nil ? [] : (HDGraphics.shared.lastSearch?.packs ?? [])
        let key = Self.fingerprint(collection: collection, inputs: inputs, packs: packs)
        if key == installedKey {
            HDGraphics.shared.update(settings: inputs.settings)
            return false
        }
        var catalog: GraphicsEnhancementCatalog
        if let installed = inputs.installed {
            catalog = GameLibrary.graphicsCatalog(resources: installed, plugins: inputs.plugins, graphicsPacks: packs)
        } else {
            catalog = GraphicsEnhancementCatalog()
        }
        catalog.addInFile(from: collection)     // the document wins over the installed art
        HDGraphics.shared.install(catalog: catalog, game: game, settings: inputs.settings)
        installedKey = key
        if inputs.settings.hdGraphics, !catalog.isEmpty {
            HDGraphics.shared.prewarm { _, _ in }
        }
        return true
    }

    var isActive: Bool { HDGraphics.shared.isActive }

    private static func fingerprint(collection: ResourceCollection, inputs: Inputs, packs: [URL]) -> Int {
        var h = Hasher()
        for r in collection.resources(of: GraphicsEnhancementType.descriptor).sorted(by: { $0.id < $1.id }) {
            h.combine(r.id); h.combine(r.data)
        }
        for r in collection.resources(of: GraphicsEnhancementType.blob).sorted(by: { $0.id < $1.id }) {
            // Size plus both ends, to avoid hashing megabytes.
            h.combine(r.id); h.combine(r.data.count)
            h.combine(r.data.prefix(256)); h.combine(r.data.suffix(256))
        }
        for t in [NovaType.shan, NovaType.spin] {
            for r in collection.resources(of: t).sorted(by: { $0.id < $1.id }) { h.combine(r.id); h.combine(r.data) }
        }
        h.combine(inputs.installed == nil)
        for p in inputs.plugins where p.isEnabled { h.combine(p.id) }
        for p in packs { h.combine(p.path) }
        return h.finalize()
    }

    private func takeInstalled() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let dirty = installedKey != nil
        installedKey = nil
        return dirty
    }


    @MainActor
    func acquire(_ owner: AnyObject) {
        owners.insert(ObjectIdentifier(owner))
        restoreTask?.cancel(); restoreTask = nil
    }

    /// Debounced so switching tools doesn't thrash.
    @MainActor
    func release(_ owner: AnyObject, app: AppModel?) {
        owners.remove(ObjectIdentifier(owner))
        guard owners.isEmpty else { return }
        restoreTask?.cancel()
        restoreTask = Task { [weak self, weak app] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, !Task.isCancelled, self.owners.isEmpty else { return }
            guard self.takeInstalled(), let app else { return }
            await app.data.reloadGraphicsPacks()
        }
    }
}
#endif
