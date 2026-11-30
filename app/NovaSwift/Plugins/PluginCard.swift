import SwiftUI
import NovaSwiftKit
import NovaSwiftPluginStore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Rounded icon tile: the catalog icon, else (for installed plug-ins) one built
/// from the plug-in's own resources, else a symbol for the plug-in's kind.
struct PluginIconTile: View {
    @EnvironmentObject private var model: AppModel
    let entry: PluginCatalogEntry
    var size: CGFloat = 56
    @State private var generated: Image?

    private var isInstalled: Bool { model.store.status(for: entry).isInstalled }

    var body: some View {
        RemoteImage(url: entry.iconURL, maxPixelSize: 256) {
            ZStack {
                symbolTile
                if let generated {
                    generated.resizable().aspectRatio(contentMode: .fit).padding(size * 0.08)
                        .background(Color.black.opacity(0.35))
                }
            }
        }
        .task(id: "\(entry.id)|\(isInstalled)|\(entry.iconURL == nil)") {
            generated = nil
            guard isInstalled else { return }
            let id = entry.id, root = model.data.importedPluginsDir
            let data = await Task.detached(priority: .utility) {
                PluginIconGenerator.iconPNG(for: id, pluginsRoot: root)
            }.value
            guard let data else { return }
            #if canImport(UIKit)
            if let ui = UIImage(data: data) { generated = Image(uiImage: ui) }
            #elseif canImport(AppKit)
            if let ns = NSImage(data: data) { generated = Image(nsImage: ns) }
            #endif
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    }

    private var symbolTile: some View {
        ZStack {
            LinearGradient(colors: [tint.opacity(0.75), tint.opacity(0.35)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: entry.kind.symbolName)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
        }
    }

    private var tint: Color {
        switch entry.kind {
        case .totalConversion: return pluginTCTint
        case .patch: return .teal
        case .gameplay: return .orange
        default: return .gray
        }
    }
}

struct PluginBadge: View {
    let text: String
    var systemImage: String?
    var color: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(color.opacity(0.16), in: Capsule())
        .lineLimit(1)
    }
}

/// Install-state pill used on cards and in the detail header: Get / Update / Installed / Failed,
/// and while a download runs, a compact progress indicator.
struct PluginStateLabel: View {
    @EnvironmentObject private var model: AppModel
    let entry: PluginCatalogEntry

    private func pill(_ text: String, _ symbol: String, _ color: Color, filled: Bool = false) -> some View {
        Label(text, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(filled ? Color.black : color)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(filled ? color : color.opacity(0.16), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(filled ? 0 : 0.4)))
            .lineLimit(1)
    }

    var body: some View {
        if let t = model.store.transfer(for: entry) {
            switch t {
            case .working(let p):
                pill(p.map { "\(Int($0 * 100))%" } ?? "Downloading…", "arrow.down.circle", pluginAccent)
            case .failed:
                pill("Failed", "exclamationmark.triangle.fill", .orange)
            }
        } else {
            switch model.store.status(for: entry) {
            case .notInstalled: pill("Get", "arrow.down.circle.fill", pluginAccent)
            case .installed: pill("Installed", "checkmark.circle.fill", .green)
            case .updateAvailable: pill("Update", "arrow.triangle.2.circlepath.circle.fill", .orange)
            }
        }
    }
}

struct PluginCard: View {
    @EnvironmentObject private var model: AppModel
    let entry: PluginCatalogEntry
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 0) {
                PluginHeroImage(entry: entry, height: 148)
                VStack(alignment: .leading, spacing: 8) {
                    Text(entry.name).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                    Text(entry.summary)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(3).multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        ForEach(entry.tags.prefix(2), id: \.self) { PluginBadge(text: $0) }
                        Spacer(minLength: 0)
                        PluginStateLabel(entry: entry)
                    }
                    if case .working(let p)? = model.store.transfer(for: entry) {
                        PluginProgressBar(progress: p)
                    }
                }
                .padding(14)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.novaPlain)
        .environment(\.cursorHoverScale, 1.015)
        .accessibilityLabel("\(entry.name) by \(entry.author)")
    }
}

/// The picture strip at the top of a plug-in card: its first screenshot, else its
/// icon over generated space art. The frame is fixed before the image is laid in,
/// so a wide screenshot can never widen the card past its grid column.
struct PluginHeroImage: View {
    let entry: PluginCatalogEntry
    var height: CGFloat

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .overlay {
                RemoteImage(url: entry.screenshotURLs.first, contentMode: .fill, maxPixelSize: 700) { fallback }
            }
            .overlay(alignment: .topLeading) {
                if entry.isTotalConversion {
                    PluginBadge(text: "Total conversion", systemImage: "sparkles", color: .white)
                        .background(Color.black.opacity(0.55), in: Capsule())
                        .padding(10)
                }
            }
            .clipped()
    }

    private var fallback: some View {
        ZStack {
            PluginSpaceArt(tint: tint, seed: pluginArtSeed(entry.id))
            if entry.iconURL != nil {
                PluginIconTile(entry: entry, size: height * 0.48)
                    .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
            } else {
                Image(systemName: entry.kind.symbolName)
                    .font(.system(size: height * 0.26, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    private var tint: Color {
        switch entry.kind {
        case .totalConversion: return pluginTCTint
        case .patch: return .teal
        case .gameplay: return .orange
        default: return pluginAccent
        }
    }
}

/// Large card for the "Featured total conversions" row: icon, name and blurb over procedural space art.
struct PluginFeaturedCard: View {
    @EnvironmentObject private var model: AppModel
    let entry: PluginCatalogEntry
    let onOpen: () -> Void

    private var tint: Color { entry.isTotalConversion ? pluginTCTint : pluginAccent }

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 0) {
                PluginHeroImage(entry: entry, height: 190)
                    .overlay {
                        LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                    }
                    .overlay(alignment: .bottomLeading) {
                        HStack(alignment: .center, spacing: 12) {
                            if entry.iconURL != nil && !entry.screenshotURLs.isEmpty {
                                PluginIconTile(entry: entry, size: 44)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name).font(.title3.weight(.bold)).lineLimit(1)
                                Text("by \(entry.author)").font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(14)
                    }
                VStack(alignment: .leading, spacing: 10) {
                    Text(entry.summary).font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                    if case .working(let p)? = model.store.transfer(for: entry) { PluginProgressBar(progress: p) }
                    HStack(spacing: 6) {
                        if !entry.isTotalConversion, let tag = entry.tags.first {
                            PluginBadge(text: tag, systemImage: "sparkles", color: pluginAccent)
                        } else if let tag = entry.tags.first {
                            PluginBadge(text: tag)
                        }
                        Spacer(minLength: 0)
                        PluginStateLabel(entry: entry)
                    }
                }
                .padding(14)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(tint.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(tint.opacity(0.4)))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.novaPlain)
        .environment(\.cursorHoverScale, 1.015)
        .accessibilityLabel("Featured: \(entry.name) by \(entry.author)")
    }
}
