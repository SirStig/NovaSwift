#if os(macOS)
import SwiftUI
import NovaSwiftKit

/// The Plugin Editor's observable state: one open `PluginDocument` plus what
/// the UI is looking at. Every editor surface (browser, inspectors, galaxy
/// and system editors, previews, test runs) reads and writes through this so
/// undo, dirty state and live previews stay in step.
@MainActor
final class EditorModel: ObservableObject {
    enum Tool: Hashable { case changes, resources, galaxy, system, story, lint, project, bundleFiles }

    /// What the open document came from on disk: the plug-in's folder, its
    /// resource files, any `.nsx` graphics packs and other bundle files, and
    /// whether it's a total conversion. Nil for a new, never-saved document.
    /// Filled by the project store.
    @Published var bundle: EditorBundleInfo?
    /// Other enabled plug-ins defining each key, in load order (last wins).
    @Published var conflicts: [ResourceKey: [String]] = [:]

    @Published private(set) var document: PluginDocument
    @Published var fileURL: URL?
    @Published var format: PluginFormat = .rez

    @Published var tool: Tool = .changes
    /// A `SpecTab` raw value; consumed and cleared by the inspector.
    @Published var requestedInspectorTab: String?
    @Published var selectedType: NovaSwiftKit.FourCharCode?
    @Published var selection: ResourceKey?
    @Published var focusedSystemID: Int?

    @Published var testRunRequest: EditorTestRunRequest?

    var sessionSetup: ((EditorTestSession) -> Void)?

    @Published private(set) var revision = 0
    @Published private(set) var lastChanged: Set<ResourceKey> = []
    /// Bumps only on data changes, not Save. Not `@Published`: moves with `revision`.
    private(set) var dataRevision = 0

    @Published private(set) var dataReady = false
    @Published private(set) var referencesReady = false

    private var prepareGeneration = 0
    private var refKeysSinceSnapshot: Set<ResourceKey> = []
    private var buildingReferences = false

    /// Base game plus other enabled plug-ins, never the document itself.
    var base: ResourceCollection { document.base }
    var effective: ResourceCollection { document.effective }

    init(document: PluginDocument) {
        self.document = document
        attach()
    }

    func replaceDocument(_ doc: PluginDocument, url: URL?) {
        document.onChange = nil
        document = doc
        fileURL = url
        selection = nil
        selectedType = nil
        focusedSystemID = nil
        requestedInspectorTab = nil
        tool = doc.layer.totalCount == 0 ? .resources : .changes
        attach()
        dataRevision += 1
        revision += 1
    }

    private func attach() {
        document.onChange = { [weak self] keys in
            // PluginDocument calls back synchronously on the editing actor.
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.buildingReferences { self.refKeysSinceSnapshot.formUnion(keys) }
                self.lastChanged = keys
                self.dataRevision += 1
                self.revision += 1
            }
        }
        prepare()
    }

    /// Edits made before `dataReady` are reconciled by `adoptEffective` / `adoptReferences`.
    private func prepare() {
        prepareGeneration += 1
        let gen = prepareGeneration
        let doc = document
        buildingReferences = false
        refKeysSinceSnapshot = []
        if doc.hasEffectiveCached || doc.base.byType.isEmpty {
            dataReady = true
            referencesReady = doc.hasReferencesCached
            if !referencesReady { buildReferences(doc, gen: gen) }
            return
        }
        dataReady = false
        referencesReady = false
        let base = doc.base, layer = doc.layer, count = doc.changeCount
        Task { [weak self] in
            let built = await Task.detached(priority: .userInitiated) { () -> ResourceCollection in
                var e = base
                e.overlay(layer)
                return e
            }.value
            guard let self, gen == self.prepareGeneration else { return }
            doc.adoptEffective(built, atChangeCount: count)
            self.dataReady = true
            self.referencesReady = doc.hasReferencesCached
            if !self.referencesReady { self.buildReferences(doc, gen: gen) }
        }
    }

    private func buildReferences(_ doc: PluginDocument, gen: Int) {
        guard !buildingReferences else { return }
        buildingReferences = true
        refKeysSinceSnapshot = []
        let eff = doc.effective
        Task { [weak self] in
            let built = await Task.detached(priority: .utility) { ResourceReferences(eff) }.value
            guard let self, gen == self.prepareGeneration else { return }
            doc.adoptReferences(built, updating: self.refKeysSinceSnapshot)
            self.refKeysSinceSnapshot = []
            self.buildingReferences = false
            self.referencesReady = true
        }
    }


    @discardableResult
    func setValue(_ value: FieldValue, field: String, of key: ResourceKey) -> Bool {
        document.setValue(value, field: field, of: key.type, key.id)
    }

    func readValue(_ field: String, of key: ResourceKey) -> FieldValue? {
        guard let schema = ResourceSchemas.schema(for: key.type),
              let r = document.resource(key.type, key.id) else { return nil }
        return schema.read(field, from: r.data)
    }

    func undo() { document.undo() }
    func redo() { document.redo() }

    /// Metadata edits don't go through `onChange`.
    func metadataChanged() { revision += 1 }

    func navigate(to key: ResourceKey) {
        requestedInspectorTab = nil
        tool = .resources
        selectedType = key.type
        selection = key
    }
}
#endif

#if os(macOS)
struct EditorBundleInfo: Equatable, Sendable {
    var name: String
    /// nil for a lone file.
    var folderURL: URL?
    /// In load order; Save writes each resource back to its source file.
    var resourceFiles: [URL]
    var graphicsPacks: [URL]
    var otherFiles: [URL]
    /// Total conversion: its `Nova Files` are the base, its `Plug-Ins` the layer.
    var isTotalConversion: Bool
    var installedID: String?
}
#endif
