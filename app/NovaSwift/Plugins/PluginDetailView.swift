import SwiftUI
import NovaSwiftKit
import NovaSwiftPluginStore
#if os(macOS)
import AppKit
#endif

/// Everything about one catalog entry, and the controls to install, update,
/// enable, disable or delete it.
struct PluginDetailView: View {
    let entry: PluginCatalogEntry
    var onOpenImage: (PluginImageViewerItem) -> Void = { _ in }
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    @State private var showFiles = false
    @State private var confirmDelete = false
    @State private var heroIndex = 0

    private static let maxContentWidth: CGFloat = 1000
    private static let wideWidth: CGFloat = 760
    private static let sidebarWidth: CGFloat = 280

    private var installedBundles: [PluginBundle] {
        model.data.plugins.filter { $0.id == entry.id || $0.id.hasPrefix(entry.id + "/") }
    }
    private var status: PluginInstallStatus { model.store.status(for: entry) }
    private var tint: Color { entry.isTotalConversion ? pluginTCTint : pluginAccent }

    var body: some View {
        GeometryReader { geo in
            let width = min(max(geo.size.width - 40, 0), Self.maxContentWidth)
            let wide = width >= Self.wideWidth
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    hero(width: width)
                    titleRow(wide: wide)
                    secondaryActions
                    if status.isInstalled && model.store.transfer(for: entry) == nil && !installedBundles.isEmpty {
                        VStack(alignment: .leading, spacing: 8) { enableControl }.pluginCardSurface()
                    }
                    if wide {
                        HStack(alignment: .top, spacing: 20) {
                            VStack(alignment: .leading, spacing: 20) {
                                about
                                compatibility
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            details.frame(width: Self.sidebarWidth)
                        }
                    } else {
                        about
                        details
                        compatibility
                    }
                }
                .frame(width: width, alignment: .leading)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            }
            .cursorScrollable()
        }
        .sheet(isPresented: $showFiles) {
            PluginFilesView(entry: entry).environmentObject(model).cursorHost()
        }
        .novaAlert("Delete \(entry.name)?", isPresented: $confirmDelete,
                   message: "The plug-in's files are removed from this device. You can install it again later.",
                   buttons: [
                    .destructive("Delete") { model.store.delete(entry, data: model.data) },
                    .cancel("Cancel") {}
                   ])
    }

    // MARK: Hero

    @ViewBuilder private func hero(width: CGFloat) -> some View {
        let shots = entry.screenshotURLs
        if shots.isEmpty {
            ZStack {
                PluginSpaceArt(tint: tint, seed: pluginArtSeed(entry.id))
                PluginIconTile(entry: entry, size: 112)
                    .shadow(color: .black.opacity(0.5), radius: 12, y: 4)
            }
            .frame(width: width, height: min(max(width * 0.3, 160), 220))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(tint.opacity(0.3)))
        } else {
            let i = min(heroIndex, shots.count - 1)
            let height = min(width * 9 / 16, 420)
            let open = { onOpenImage(PluginImageViewerItem(urls: shots, index: i)) }
            VStack(alignment: .leading, spacing: 10) {
                ZStack {
                    Color.black
                    RemoteImage(url: shots[i], contentMode: .fill, maxPixelSize: 700) { Color.clear }
                        .frame(width: width, height: height)
                        .scaleEffect(1.15)
                        .blur(radius: 30)
                        .opacity(0.45)
                    RemoteImage(url: shots[i], contentMode: .fit, maxPixelSize: 2048) {
                        ProgressView()
                    }
                    .frame(width: width, height: height)
                }
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .onTapGesture(perform: open)
                .overlay {
                    if shots.count > 1 {
                        HStack {
                            heroButton("chevron.left", "Previous screenshot", size: 40) { stepHero(-1) }
                            Spacer()
                            heroButton("chevron.right", "Next screenshot", size: 40) { stepHero(1) }
                        }
                        .padding(.horizontal, 12)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    heroButton("arrow.up.left.and.arrow.down.right", "View full size", size: 36, action: open)
                        .padding(12)
                }
                .overlay(alignment: .bottomTrailing) {
                    if shots.count > 1 {
                        Text("\(i + 1) / \(shots.count)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Color.black.opacity(0.55), in: Capsule())
                            .padding(12)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08)).allowsHitTesting(false))
                if shots.count > 1 { heroThumbnails(shots, selected: i) }
            }
        }
    }

    private func heroThumbnails(_ shots: [URL], selected: Int) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Array(shots.enumerated()), id: \.offset) { i, url in
                    let on = i == selected
                    Button { withAnimation(.easeOut(duration: 0.2)) { heroIndex = i } } label: {
                        RemoteImage(url: url, contentMode: .fill, maxPixelSize: 700) {
                            Color.primary.opacity(0.08)
                        }
                        .frame(width: 112, height: 63)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(on ? pluginAccent : Color.primary.opacity(0.12), lineWidth: on ? 2.5 : 1))
                        .opacity(on ? 1 : 0.6)
                    }
                    .buttonStyle(.novaPlain)
                    .accessibilityLabel("Screenshot \(i + 1)")
                }
            }
            .padding(.vertical, 3)
        }
        .cursorScrollable()
    }

    private func heroButton(_ symbol: String, _ label: String, size: CGFloat,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Color.black.opacity(0.55), in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.15)))
                .contentShape(Circle())
        }
        .buttonStyle(.novaPlain)
        .accessibilityLabel(label)
    }

    private func stepHero(_ delta: Int) {
        let n = entry.screenshotURLs.count
        guard n > 1 else { return }
        withAnimation(.easeOut(duration: 0.2)) { heroIndex = (min(heroIndex, n - 1) + delta + n) % n }
    }

    // MARK: Title and actions

    @ViewBuilder private func titleRow(wide: Bool) -> some View {
        if wide {
            HStack(alignment: .center, spacing: 16) {
                identity
                Spacer(minLength: 16)
                VStack(alignment: .trailing, spacing: 6) { primaryAction(trailing: true) }
            }
        } else {
            VStack(alignment: .leading, spacing: 14) {
                identity
                primaryAction(trailing: false)
            }
        }
    }

    private var identity: some View {
        HStack(alignment: .center, spacing: 14) {
            PluginIconTile(entry: entry, size: 64)
                .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.name).font(.title.weight(.bold)).lineLimit(2)
                Text("by \(entry.author)").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                FlowLayout(spacing: 6) {
                    PluginBadge(text: "v\(entry.version)", systemImage: "tag", color: .white)
                    if entry.isTotalConversion {
                        PluginBadge(text: "Total conversion", systemImage: "sparkles", color: pluginTCTint)
                    }
                    if case .updateAvailable(let from, _) = status {
                        PluginBadge(text: from.map { "Update from v\($0)" } ?? "Update available",
                                    systemImage: "arrow.triangle.2.circlepath", color: .orange)
                    } else if status.isInstalled {
                        PluginBadge(text: "Installed", systemImage: "checkmark", color: .green)
                    }
                }
            }
        }
    }

    /// Get / Update, or the running download with Cancel, or a failure with Try again.
    @ViewBuilder private func primaryAction(trailing: Bool) -> some View {
        if let transfer = model.store.transfer(for: entry) {
            switch transfer {
            case .working(let p):
                HStack(spacing: 12) {
                    PluginProgressBar(progress: p).frame(minWidth: 160, maxWidth: 260)
                    Button("Cancel", role: .cancel) { model.store.cancel(entry) }.novaBorderedButton()
                }
            case .failed(let message):
                Button { model.store.install(entry, data: model.data) } label: {
                    Label("Try again", systemImage: "arrow.clockwise").font(.headline).padding(.horizontal, 6)
                }.novaProminentButton()
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(.orange)
                    .multilineTextAlignment(trailing ? .trailing : .leading)
                    .frame(maxWidth: 320, alignment: trailing ? .trailing : .leading)
            }
        } else {
            switch status {
            case .notInstalled:
                Button { model.store.install(entry, data: model.data) } label: {
                    Label(entry.sizeBytes.map { "Get  \u{00B7}  \(formatPluginSize($0))" } ?? "Get",
                          systemImage: "arrow.down.circle.fill")
                        .font(.headline).padding(.horizontal, 6).padding(.vertical, 2)
                }.novaProminentButton().disabled(entry.downloadURLs.isEmpty || model.store.isOffline)
            case .updateAvailable:
                Button { model.store.install(entry, data: model.data) } label: {
                    Label("Update to v\(entry.version)", systemImage: "arrow.triangle.2.circlepath")
                        .font(.headline).padding(.horizontal, 6).padding(.vertical, 2)
                }.novaProminentButton().disabled(model.store.isOffline)
            case .installed:
                EmptyView()
            }
            if model.store.isOffline && !status.isInstalled {
                Label("You're offline. Connect to download.", systemImage: "wifi.slash")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var hasLinks: Bool {
        #if os(tvOS)
        return false
        #else
        return PluginCatalogEntry.webLink(entry.homepageURL) != nil || PluginCatalogEntry.webLink(entry.sourceURL) != nil
        #endif
    }

    /// Show files, Show in Finder, Delete, Website, Source.
    @ViewBuilder private var secondaryActions: some View {
        let manage = status.isInstalled && model.store.transfer(for: entry) == nil
        if manage || hasLinks {
            FlowLayout(spacing: 8) {
                if manage { manageButtons }
                links
            }
        }
    }

    @ViewBuilder private var manageButtons: some View {
        Button { showFiles = true } label: { Label("Show files", systemImage: "doc.on.doc") }.novaBorderedButton()
        #if os(macOS)
        if let bundle = installedBundles.first,
           let url = pluginRevealURL(bundle, pluginsRoot: model.data.importedPluginsDir) {
            Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                Label("Show in Finder", systemImage: "folder")
            }.novaBorderedButton()
        }
        #endif
        Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
            .novaBorderedButton()
    }

    @ViewBuilder private var links: some View {
        #if !os(tvOS)
        if let url = PluginCatalogEntry.webLink(entry.homepageURL) {
            Button { openURL(url) } label: { Label("Website", systemImage: "safari") }.novaBorderedButton()
        }
        if let url = PluginCatalogEntry.webLink(entry.sourceURL) {
            Button { openURL(url) } label: { Label("Source", systemImage: "chevron.left.forwardslash.chevron.right") }
                .novaBorderedButton()
        }
        #endif
    }

    @ViewBuilder private var enableControl: some View {
        if let bundle = installedBundles.first {
            if model.data.manualPluginOrder || bundle.isTotalConversion {
                Toggle(isOn: Binding(get: { bundle.isEnabled },
                                     set: { model.data.setPlugin(bundle.id, enabled: $0) })) {
                    Text(bundle.isTotalConversion ? "Play this total conversion" : "Enabled").font(.headline)
                }
                .cursorClickable { model.data.setPlugin(bundle.id, enabled: !bundle.isEnabled) }
                if bundle.isTotalConversion {
                    Text("Only one total conversion can be active. Turning this on turns the others off.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                PluginChip(text: "Loads automatically", symbol: "checkmark.circle", tint: .green)
                Text("This plug-in loads automatically with the others, in file-name order, as in the original game. Turn on Manual plug-in order in Settings to pick which ones load.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Body sections

    private var about: some View {
        VStack(alignment: .leading, spacing: 10) {
            PluginSectionHeader(symbol: "book", title: "About")
            Group {
                let long = entry.description.isEmpty ? entry.summary : entry.description
                if let attributed = try? AttributedString(
                    markdown: long, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                    Text(attributed)
                } else {
                    Text(long)
                }
            }
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .pluginCardSurface()
        }
    }

    private var compatibility: some View {
        VStack(alignment: .leading, spacing: 10) {
            PluginSectionHeader(symbol: "checkmark.seal.fill", title: "Compatibility")
            VStack(alignment: .leading, spacing: 10) {
                note("externaldrive.badge.person.crop", "Needs your own copy of EV Nova's game data. NovaSwift doesn't include it.")
                if entry.isTotalConversion {
                    note("sparkles", "A total conversion replaces the stock scenario. Only one can be played at a time.")
                }
                if let min = entry.minNovaSwiftVersion {
                    note("app.badge", "Needs NovaSwift \(min) or newer.")
                }
                ForEach(entry.dependencies, id: \.self) { dep in
                    let installed = model.store.installedVersions[dep] != nil
                    note(installed ? "checkmark.circle" : "arrow.down.circle",
                         "Requires \(model.store.entry(id: dep)?.name ?? dep)" + (installed ? " (installed)" : " (installed automatically)"))
                }
            }
            .pluginCardSurface()
        }
    }

    private func note(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol).font(.subheadline).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A short "we only link to it" note, unless the license text already says so.
    private var hostingNote: String? {
        let license = entry.license?.lowercased() ?? ""
        if license.contains("host") || license.contains("redistribut") { return nil }
        return "NovaSwift links to the author's own download and doesn't host or redistribute the file."
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            PluginSectionHeader(symbol: "info.circle", title: "Details")
            VStack(alignment: .leading, spacing: 0) {
                detailRow("Version", "v\(entry.version)")
                rowDivider
                detailRow("Author", entry.author)
                rowDivider
                detailRow("Kind", entry.kind.label, valueColor: tint)
                if let size = entry.sizeBytes {
                    rowDivider
                    detailRow("Size", formatPluginSize(size))
                }
                if let d = entry.updatedDate ?? entry.addedDate {
                    rowDivider
                    detailRow(entry.updatedDate == nil ? "Added" : "Updated", d)
                }
                rowDivider
                detailRow("Downloads from", entry.downloadHost)
                if !entry.tags.isEmpty {
                    rowDivider
                    stackedRow("Tags") {
                        FlowLayout(spacing: 6) {
                            ForEach(entry.tags, id: \.self) { PluginChip(text: $0) }
                        }
                    }
                }
                if let license = entry.license {
                    rowDivider
                    stackedRow("License") {
                        Text(license).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let hostingNote {
                    rowDivider
                    Label(hostingNote, systemImage: "link")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 9)
                }
            }
            .padding(.vertical, -4)
            .pluginCardSurface()
        }
    }

    private func detailRow(_ label: String, _ value: String, valueColor: Color = .primary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).fontWeight(.semibold).foregroundStyle(valueColor)
                .multilineTextAlignment(.trailing).lineLimit(2)
        }
        .font(.subheadline)
        .padding(.vertical, 9)
    }

    private func stackedRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 9)
    }

    private var rowDivider: some View {
        Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
    }
}

/// The files an installed plug-in put on disk.
struct PluginFilesView: View {
    let entry: PluginCatalogEntry
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let files = PluginInstaller.files(id: entry.id, in: model.data.importedPluginsDir)
        VStack(spacing: 0) {
            HStack {
                Text("\(entry.name) files").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.novaBorderedButton()
            }.padding()
            List {
                if files.isEmpty {
                    Text("No files found on this device.").foregroundStyle(.secondary)
                }
                ForEach(files) { file in
                    HStack {
                        Text(file.path).font(.callout.monospaced()).lineLimit(2)
                        Spacer()
                        Text(formatPluginSize(file.size)).foregroundStyle(.secondary).font(.caption)
                    }
                }
            }
            .novaHiddenScrollContentBackground()
            .cursorScrollable()
        }
        .cursorCancel { dismiss() }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 360)
        #endif
    }
}
