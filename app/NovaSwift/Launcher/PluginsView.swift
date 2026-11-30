import SwiftUI
import UniformTypeIdentifiers
import NovaSwiftKit
import NovaSwiftPluginStore

/// Plugins: browse the catalog, install and update, enable and disable, check
/// load order, import your own files. Modern layout only, full screen on every
/// platform (the Classic/Enhanced/Nova Swift modes do not restyle it).
struct PluginsView: View {
    @EnvironmentObject private var model: AppModel
    /// Closes this screen (injected by the full-screen overlay presenter).
    var onClose: () -> Void = {}

    enum Tab: String, CaseIterable, Identifiable {
        case browse = "Browse", installed = "Installed", loadOrder = "Load order"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .browse: return "icloud.and.arrow.down"
            case .installed: return "tray.full"
            case .loadOrder: return "list.number"
            }
        }
    }

    @State private var tab: Tab = .browse
    @State private var filter: PluginFilter = .popular
    @State private var query = ""
    @State private var selected: PluginCatalogEntry?
    @State private var viewer: PluginImageViewerItem?
    @State private var showingImporter = false
    @State private var importMessage: String?
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    /// Phone-sized screen: the pinned chrome (title bar + tab row + search) ate most of a
    /// landscape iPhone, leaving a sliver to scroll. In compact mode the title bar tightens,
    /// the tab pill rides in it when there's room (landscape), and the search field moves
    /// into the scrolling content so it scrolls away with the filter chips.
    private var compact: Bool {
        #if os(iOS)
        return verticalSizeClass == .compact || horizontalSizeClass == .compact
        #else
        return false
        #endif
    }
    /// Short screen (landscape phone): every point of height matters.
    private var shortScreen: Bool {
        #if os(iOS)
        return verticalSizeClass == .compact
        #else
        return false
        #endif
    }

    var body: some View {
        let _ = NSLog("TMPHACK body entries=%d src=%@ refreshing=%d", model.store.entries.count, model.store.source.rawValue, model.store.isRefreshing ? 1 : 0)
        ZStack {
            LinearGradient(colors: [Color(white: 0.06), Color(white: 0.11)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                if selected == nil && !shortScreen { tabBar }
                content
            }
            if viewer != nil {
                PluginImageViewer(item: $viewer)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .animation(.easeOut(duration: 0.18), value: viewer != nil)
        .foregroundStyle(.primary)
        .task {
            await model.store.loadCatalog()
            model.store.refresh(data: model.data)
            if ProcessInfo.processInfo.environment["TMP_RELOAD_LOOP"] != nil { // TMPHACK
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(6))
                    NSLog("TMPHACK reload start")
                    await model.store.loadCatalog(force: true)
                    NSLog("TMPHACK reload done \(model.store.entries.count) \(model.store.source)")
                }
            }
        }
        .onReceive(model.data.$plugins) { _ in model.store.refresh(data: model.data) }
        .novaFileImporter(isPresented: $showingImporter,
                          allowedContentTypes: [.zip, .folder, .data, .item],
                          allowsMultipleSelection: true,
                          onCompletion: handleImport)
        .novaAlert("Import", isPresented: Binding(get: { importMessage != nil },
                                                  set: { if !$0 { importMessage = nil } }),
                   message: importMessage,
                   buttons: [NovaAlertButton(title: "OK") { importMessage = nil }])
        // Ⓑ steps back out of a plug-in's detail page first, then closes the screen.
        .cursorCancel {
            if viewer != nil { viewer = nil } else if selected != nil { selected = nil } else { onClose() }
        }
        .cursorModal()
    }

    // MARK: Chrome

    private var topBar: some View {
        HStack(spacing: 12) {
            if let entry = selected {
                Button { selected = nil } label: { Label("Back", systemImage: "chevron.left") }
                    .novaBorderedButton()
                Text(entry.name).font(.title2.weight(.bold)).lineLimit(1)
            } else {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.system(size: compact ? 15 : 18, weight: .semibold))
                    .foregroundStyle(pluginAccent)
                    .frame(width: compact ? 30 : 38, height: compact ? 30 : 38)
                    .background(pluginAccent.opacity(0.18), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                if !(shortScreen && horizontalNarrow) {
                    Text("Plugins").font(compact ? .headline : .title2.weight(.bold)).lineLimit(1)
                }
                // Landscape phone: the tab pill lives in the title bar (no separate tab row).
                if shortScreen { tabPill }
            }
            Spacer(minLength: 8)
            #if !os(tvOS)
            Button { showingImporter = true } label: {
                if compact {
                    Image(systemName: "square.and.arrow.down.on.square")
                } else {
                    Label("Import", systemImage: "square.and.arrow.down.on.square")
                }
            }
            .novaBorderedButton().accessibilityLabel("Import")
            #endif
            Button { Task { await model.store.loadCatalog(force: true) } } label: {
                Image(systemName: "arrow.clockwise")
            }
            .novaBorderedButton().accessibilityLabel("Refresh catalog")
            Button("Done", action: onClose).novaProminentButton()
        }
        .padding(.horizontal, compact ? 12 : 20).padding(.vertical, compact ? 6 : 12)
    }

    /// Too narrow for title + pill + buttons on one line even in landscape (small iPhones).
    private var horizontalNarrow: Bool {
        #if os(iOS)
        return UIScreen.main.bounds.width < 700
        #else
        return false
        #endif
    }

    /// Icon segmented pill (Browse / Installed / Load order), with the search field alongside on Browse.
    private var tabBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                tabPill
                Spacer(minLength: 12)
                if tab == .browse && !compact { searchField.frame(maxWidth: 340) }
            }
            VStack(alignment: .leading, spacing: 10) {
                tabPill
                // Compact: the search field scrolls with the Browse content instead.
                if tab == .browse && !compact { searchField }
            }
        }
        .padding(.horizontal, compact ? 12 : 20).padding(.bottom, compact ? 6 : 8)
    }

    private var tabPill: some View {
        HStack(spacing: 4) {
            ForEach(Tab.allCases) { t in
                let on = t == tab
                CursorButton { tab = t } label: {
                    Label(t.rawValue, systemImage: t.symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(on ? Color.black : Color.primary)
                        .padding(.horizontal, compact ? 10 : 14).padding(.vertical, compact ? 6 : 8)
                        .background(on ? pluginAccent : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                }
            }
        }
        .padding(4)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder private var content: some View {
        if let entry = selected {
            PluginDetailView(entry: entry, onOpenImage: { viewer = $0 })
        } else {
            switch tab {
            case .browse: browse
            case .installed: InstalledPluginsView(onImport: { showingImporter = true },
                                                  onOpen: { selected = $0 },
                                                  onBrowse: { tab = .browse })
            case .loadOrder: LoadOrderView()
            }
        }
    }

    // MARK: Browse

    private var results: [PluginCatalogEntry] { model.store.browser.results(filter: filter, query: query) }

    private var showFeatured: Bool { filter == .popular && query.trimmingCharacters(in: .whitespaces).isEmpty }
    /// Pinned plug-ins first, then the highest-ranked total conversions, four at most.
    private var featured: [PluginCatalogEntry] {
        let pinned = model.store.browser.results(filter: .popular).filter(\.featured)
        let fill = model.store.browser.results(filter: .totalConversions)
            .filter { tc in !pinned.contains { $0.id == tc.id } }
        return Array((pinned + fill).prefix(4))
    }

    private var browse: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Compact: search lives here so it scrolls away (see `compact`).
                if compact { searchField }
                filterChips
                banners
                if results.isEmpty {
                    emptyState
                } else {
                    if showFeatured && !featured.isEmpty {
                        PluginSectionHeader(symbol: "sparkles",
                                            title: featured.allSatisfy(\.isTotalConversion)
                                                ? "Featured total conversions" : "Featured",
                                            note: featured.allSatisfy(\.isTotalConversion)
                                                ? "Whole new games on the Nova engine"
                                                : "Standout plug-ins, then the big total conversions",
                                            tint: pluginTCTint)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 16) {
                                ForEach(featured) { entry in
                                    PluginFeaturedCard(entry: entry) { selected = entry }
                                        .frame(width: featuredWidth)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .cursorScrollable()
                        PluginSectionHeader(symbol: "square.grid.2x2", title: "All plug-ins",
                                            note: "\(results.count) plug-ins")
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: gridMinimum), spacing: 16, alignment: .top)],
                              spacing: 16) {
                        ForEach(results) { entry in
                            PluginCard(entry: entry) { selected = entry }
                        }
                    }
                }
                Text("Plug-in files download straight from each author's own site. NovaSwift doesn't host or change them, and you need your own copy of EV Nova to play any of them.")
                    .font(.footnote).foregroundStyle(.tertiary).padding(.top, 8)
            }
            .padding(.horizontal, compact ? 12 : 20).padding(.bottom, 24)
        }
        .cursorScrollable()
    }

    /// Offline / refreshing / update-all cards.
    @ViewBuilder private var banners: some View {
        if let notice = catalogNotice {
            PluginBanner(symbol: "wifi.slash", tint: .orange, title: "You're offline", message: notice) {
                Button { Task { await model.store.loadCatalog(force: true) } } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                }.novaBorderedButton()
            }
        } else if model.store.isRefreshing && model.store.source != .remote {
            PluginBanner(symbol: "arrow.clockwise", tint: .blue, title: "Refreshing the catalog...", showsSpinner: true)
        }
        let updates = model.store.browser.updatesAvailable
        if !updates.isEmpty && filter != .updates && !model.store.isOffline {
            PluginBanner(symbol: "arrow.triangle.2.circlepath", tint: .orange,
                         title: "\(updates.count) update\(updates.count == 1 ? "" : "s") available",
                         message: updates.prefix(3).map(\.name).joined(separator: ", ") + (updates.count > 3 ? "..." : "")) {
                Button { model.store.updateAll(data: model.data) } label: {
                    Label("Update all", systemImage: "arrow.down.circle.fill")
                }.novaProminentButton()
            }
        }
    }

    private var featuredWidth: CGFloat {
        #if os(tvOS)
        return 560
        #else
        return compact ? 300 : 380
        #endif
    }

    private var gridMinimum: CGFloat {
        #if os(tvOS)
        return 420
        #else
        return 290
        #endif
    }

    private var catalogNotice: String? {
        guard model.store.isOffline else { return nil }
        let which = model.store.source == .cache ? "the last catalog downloaded" : "the catalog that came with the app"
        return "You're offline. Showing \(which); downloads and updates are off until you reconnect."
    }

    @ViewBuilder private var searchField: some View {
        #if os(tvOS)
        EmptyView()
        #else
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search plug-ins, authors, tags", text: $query)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .padTextEntry("Search plug-ins", text: $query)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.novaPlain).foregroundStyle(.secondary)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        #endif
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(PluginFilter.allCases) { f in
                    let count = f == .updates ? model.store.browser.updatesAvailable.count : 0
                    let on = filter == f
                    Button { filter = f } label: {
                        Label(count > 0 ? "\(f.title) (\(count))" : f.title, systemImage: f.symbolName)
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(on ? pluginAccent : Color.primary.opacity(0.1), in: Capsule())
                            .foregroundStyle(on ? Color.black : Color.primary)
                    }
                    .buttonStyle(.novaPlain)
                }
            }
        }
        .cursorScrollable()
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            PluginEmptyIllustration()
            Text(filter == .updates && query.isEmpty ? "Everything is up to date" : "Nothing here").font(.headline)
            Text(query.isEmpty ? "Try a different filter." : "No plug-ins match \u{201C}\(query)\u{201D}.")
                .font(.subheadline).foregroundStyle(.secondary)
            if !query.isEmpty || filter != .popular {
                Button { query = ""; filter = .popular } label: {
                    Label("Clear search and filters", systemImage: "xmark.circle")
                }.novaBorderedButton()
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 30)
    }

    // MARK: Import

    private func handleImport(_ result: Result<[URL], Error>) {
        do {
            let urls = try result.get()
            var done: [String] = []
            for url in urls { done.append(try model.data.importPlugin(from: url)) }
            guard !done.isEmpty else { return }
            let list = done.map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ")
            importMessage = model.data.manualPluginOrder
                ? "Imported \(list). Switch it on under Installed."
                : "Imported \(list). It loads with your other plug-ins next time you start a game."
            tab = .installed
        } catch {
            importMessage = "That didn't work: \(error.localizedDescription)"
        }
    }
}
