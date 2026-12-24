import SwiftUI
import UniformTypeIdentifiers
import NovaSwiftKit
#if canImport(UIKit)
import UIKit
#endif

/// The first-run **bring-your-own-data** setup assistant: a paged, graphical,
/// device-aware wizard that walks a complete newcomer from "what is this?" all
/// the way to a successful import, one small idea per screen.
///
/// It replaces the old terse launcher guide card + `ImportDataView` dialog and
/// is the single import surface everywhere (launcher first-run, and re-import
/// from Settings / the main menus via `startAtImport`). It renders inside the
/// game's own `NovaDialog` chrome so it matches every other dialog and degrades
/// gracefully before any game art exists.
///
/// Legal footing (mirrors `docs/players/GET_THE_DATA.md`): NovaSwift never bundles,
/// hosts, or generates EV Nova data or registration codes — it only *reads*
/// data the user already legally owns. The "I don't have it yet" branch points
/// out to legitimate community tools (the Windows build's .zip — no install or
/// registration needed, just unzip — Decoder Ring for owner registration, and
/// the modern-macOS "EV Nova mod 4" build) and never to game data.
struct DataSetupWizard: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL

    var onClose: () -> Void = {}
    var startAtImport: Bool

    @State private var step: WizardStep
    @State private var owns: Bool?
    @State private var device: SetupDevice = .current
    @State private var importing = false
    @State private var busy = false
    @State private var message: String?
    @State private var restoring = false

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var hSize
    private var usesFullScreenLayout: Bool { hSize == .compact }
    #else
    private var usesFullScreenLayout: Bool { false }
    #endif

    init(onClose: @escaping () -> Void = {}, startAtImport: Bool = false) {
        self.onClose = onClose
        self.startAtImport = startAtImport
        _owns = State(initialValue: startAtImport ? true : nil)
        _step = State(initialValue: startAtImport ? .importData : .welcome)
    }

    var body: some View {
        Group {
            if usesFullScreenLayout {
                fullScreenBody
            } else {
                NovaDialog(title: step.title, width: 500, buttons: footerButtons) {
                    VStack(alignment: .leading, spacing: 16) {
                        if step != .success { progressHeader }
                        stepBody
                    }
                }
            }
        }
        .novaFileImporter(isPresented: $importing,
                          allowedContentTypes: [.folder, .data],
                          allowsMultipleSelection: false,
                          onCompletion: handleImport)
        #if canImport(CloudKit)
        .task {
            if !model.data.hasBaseData, model.settings.iCloudGameData {
                await model.gameDataSync.refreshRemoteStatus()
            }
        }
        #endif
    }


    private var sequence: [WizardStep] {
        if startAtImport { return [.importData, .success] }
        switch owns {
        case .some(true):
            var s: [WizardStep] = [.welcome, .ownership, .locate]
            if device.isMobile { s.append(.transfer) }
            s += [.importData, .success]
            return s
        case .some(false):
            var s: [WizardStep] = [.welcome, .ownership, .acquireIntro, .acquireRegister, .acquireRun, .locate]
            if device.isMobile { s.append(.transfer) }
            s += [.importData, .success]
            return s
        case .none:
            return [.welcome, .ownership]
        }
    }

    private var currentIndex: Int { sequence.firstIndex(of: step) ?? 0 }

    private func goNext() {
        let seq = sequence
        guard let i = seq.firstIndex(of: step), i + 1 < seq.count else { return }
        withAnimation(.easeInOut(duration: 0.2)) { step = seq[i + 1] }
    }

    private func goBack() {
        let seq = sequence
        guard let i = seq.firstIndex(of: step), i > 0 else { onClose(); return }
        withAnimation(.easeInOut(duration: 0.2)) { step = seq[i - 1] }
    }

    private func choose(_ value: Bool) {
        owns = value
        let seq = sequence
        if let i = seq.firstIndex(of: .ownership), i + 1 < seq.count {
            withAnimation(.easeInOut(duration: 0.2)) { step = seq[i + 1] }
        }
    }

    /// e.g. Transfer only exists on mobile.
    private func setDevice(_ d: SetupDevice) {
        device = d
        if !sequence.contains(step) { step = .locate }
    }


    private var footerButtons: [NovaDialogButton] {
        switch step {
        case .ownership:
            return [backButton]
        case .importData:
            // No file picker on Apple TV; files arrive over Wi-Fi.
            if device == .appleTV {
                #if os(tvOS)
                return [backButton,
                        NovaDialogButton(title: "Continue", isDefault: true,
                                         enabled: model.data.isBaseDataComplete) { finishTVImport() }]
                #else
                return [backButton]
                #endif
            }
            return [backButton,
                    NovaDialogButton(title: "Choose Data…", isDefault: true,
                                     enabled: !busy) { importing = true }]
        case .success:
            return [NovaDialogButton(title: "Play", isDefault: true) { onClose() }]
        default:
            return [backButton, NovaDialogButton(title: "Next", isDefault: true) { goNext() }]
        }
    }

    private var backButton: NovaDialogButton {
        let isFirst = currentIndex == 0
        return NovaDialogButton(title: isFirst ? "Close" : "Back") {
            isFirst ? onClose() : goBack()
        }
    }


    /// Off the main actor: ~100 MB to copy and parse.
    private func handleImport(_ result: Result<[URL], Error>) {
        let src: URL
        do {
            guard let first = try result.get().first else { return }
            src = first
        } catch {
            message = "That didn't work — \(error.localizedDescription). Try picking the whole game folder."
            return
        }
        guard !busy else { return }
        busy = true
        message = "Copying your files…"
        let destDir = model.data.importedBaseDir
        Task {
            let outcome: Result<DataImporter.Outcome, Error> = await Task.detached(priority: .userInitiated) {
                do { return .success(try DataImporter.importBase(from: src, into: destDir)) }
                catch { return .failure(error) }
            }.value
            await model.data.reloadAsync()
            busy = false
            report(outcome)
        }
    }

    private func report(_ outcome: Result<DataImporter.Outcome, Error>) {
        guard case let .success(o) = outcome else {
            if case let .failure(error) = outcome {
                message = "That didn't work — \(error.localizedDescription). Try picking the whole game folder."
            }
            return
        }
        var text = "Imported \(o.copied) file(s)."
        if !o.failed.isEmpty {
            text += " Couldn't copy: " + o.failed.joined(separator: ", ") + "."
        }
        if !o.pendingDownload.isEmpty {
            // iCloud Drive placeholders not yet downloaded cause a silent partial import.
            text += " Still downloading from iCloud: " + o.pendingDownload.joined(separator: ", ")
                + " — wait for those to finish in the Files app, then import again."
        }
        message = text
        if model.data.isBaseDataComplete {
            #if canImport(CloudKit)
            model.uploadGameDataToCloud()   // so the player's other devices can restore it
            #endif
            withAnimation(.easeInOut(duration: 0.2)) { step = .success }
        } else if model.data.hasBaseData {
            // A partial set isn't success.
            message = text + " This isn't the full set yet — still missing: "
                + model.data.missingEssentials.joined(separator: ", ")
                + ". Pick the whole game folder to get everything at once."
        }
    }

    private func finishTVImport() {
        #if canImport(CloudKit)
        model.uploadGameDataToCloud()   // purge self-heal: back the TV's copy with iCloud
        #endif
        withAnimation(.easeInOut(duration: 0.2)) { step = .success }
    }

    #if canImport(CloudKit)
    private func beginCloudRestore() {
        guard !restoring else { return }
        restoring = true
        message = nil
        Task {
            let ok = await model.restoreGameDataFromCloud()
            restoring = false
            if ok {
                message = "Restored from iCloud."
                withAnimation(.easeInOut(duration: 0.2)) { step = .success }
            } else {
                message = model.gameDataSync.lastError ?? "Couldn't restore from iCloud — try importing instead."
            }
        }
    }
    #endif


    private var fullScreenBody: some View {
        let buttons = footerButtons
        return ZStack {
            LinearGradient(colors: [Color(red: 0.03, green: 0.06, blue: 0.15), .black],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                phoneTopBar

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(step.title)
                            .novaFont(.heading, weight: .bold, size: 26)
                            .foregroundStyle(novaAmber)
                        stepBody
                    }
                    .frame(maxWidth: 520, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .cursorScrollable()

                phoneFooter(buttons)
            }
        }
        .environment(\.setupCompact, true)
        .cursorCancel {
            if step == .success || currentIndex == 0 { onClose() } else { goBack() }
        }
        .cursorModal()
    }

    private var phoneTopBar: some View {
        let seq = sequence
        let i = currentIndex
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                ForEach(0..<seq.count, id: \.self) { n in
                    Capsule()
                        .fill(n <= i ? novaAmber : Color.white.opacity(0.14))
                        .frame(height: 4)
                }
            }
            Text("Step \(i + 1) of \(seq.count)")
                .novaFont(.caption, weight: .semibold, size: 12)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 6)
    }

    private func phoneFooter(_ buttons: [NovaDialogButton]) -> some View {
        HStack(spacing: 12) {
            ForEach(Array(buttons.enumerated()), id: \.offset) { _, b in
                phoneButton(b, fills: b.isDefault || buttons.count == 1)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .background(Color.black.opacity(0.35).ignoresSafeArea(edges: .bottom))
    }

    /// Pill style: the three-slice art is fixed width.
    private func phoneButton(_ b: NovaDialogButton, fills: Bool) -> some View {
        CursorButton { model.audio.play(.uiSelect); b.action() } label: {
            Text(b.title)
                .novaFont(.button, weight: .bold, size: 17)
                .foregroundStyle(!b.enabled ? Color(white: 0.45) : (b.isDefault ? .black : .white))
                .frame(maxWidth: fills ? .infinity : nil)
                .padding(.horizontal, 22)
                .frame(height: 50)
                .background(
                    Capsule().fill(
                        b.isDefault
                        ? LinearGradient(colors: [novaAmber, novaAmber.opacity(0.82)],
                                         startPoint: .top, endPoint: .bottom)
                        : LinearGradient(colors: [Color(white: 0.34), Color(white: 0.20)],
                                         startPoint: .top, endPoint: .bottom))
                )
                .overlay(Capsule().strokeBorder(.white.opacity(0.18)))
                .contentShape(Capsule())
        }
        .disabled(!b.enabled)
    }


    private var progressHeader: some View {
        let seq = sequence
        let i = currentIndex
        return HStack(spacing: 6) {
            ForEach(0..<seq.count, id: \.self) { n in
                Capsule()
                    .fill(n == i ? novaAmber : Color.white.opacity(0.18))
                    .frame(width: n == i ? 18 : 6, height: 6)
            }
            Spacer()
            Text("Step \(i + 1) of \(seq.count)")
                .novaFont(.caption, size: 11)
                .foregroundStyle(.secondary)
        }
    }


    @ViewBuilder private var stepBody: some View {
        switch step {
        case .welcome:
            scaffold {
                AppLogo().frame(width: 96, height: 96)
            } text: {
                Text("**NovaSwift** is the engine — it runs EV Nova on your \(device.label). The game's data (ships, missions, art and sound) is copyrighted, so it isn't bundled in.")
                    .novaFont(.body)
                Text("You bring your own copy once — like slotting a cartridge into a console. Your files are never changed or shared with anyone; if you use iCloud, they sync privately to your other devices so you only ever do this once.")
                    .novaFont(.body).foregroundStyle(.secondary)
                CursorButton {
                    model.audio.play(.uiSelect)
                    owns = true
                    withAnimation(.easeInOut(duration: 0.2)) { step = .importData }
                } label: {
                    Text("I already have my files ready — skip to import")
                        .novaFont(.caption, weight: .semibold)
                        .foregroundStyle(novaAmber)
                }
                .padding(.top, 2)
            }

        case .ownership:
            scaffold {
                WizardIcon(systemName: "questionmark.circle.fill")
            } text: {
                Text("First things first — do you already have EV Nova, or the data files from it?")
                    .novaFont(.body)
                ownershipChoices
            }

        case .acquireIntro:
            scaffold {
                WizardIcon(systemName: "archivebox.fill")
            } text: {
                Text("EV Nova isn't sold in any store anymore — Ambrosia Software closed, and it was never released on Steam, GOG, or the App Store.")
                    .novaFont(.body)
                Text("If you owned it before, you can still register and run your own copy. NovaSwift can't give you the game — it only runs data you legally own.")
                    .novaFont(.body).foregroundStyle(.secondary)
                Text("Owning and registering EV Nova is fine; sharing its data files is not. NovaSwift never includes the game — it just reads yours.")
                    .novaFont(.caption).foregroundStyle(.tertiary)
            }

        case .acquireRegister:
            scaffold {
                WizardIcon(systemName: "key.fill")
            } text: {
                Text("**Decoder Ring**, released in 2023 by Ambrosia's former president Andrew Welch, creates a valid registration code for a copy you own. It's the community-blessed way to register on a modern Mac.")
                    .novaFont(.body)
                Text("Only needed if you want to actually run the classic app. Just want the data for NovaSwift? Skip ahead — the Windows download on the next step needs no registration.")
                    .novaFont(.caption).foregroundStyle(.secondary)
                externalLink("Find Decoder Ring", url: NovaLinks.evstuff)
            }

        case .acquireRun:
            scaffold {
                WizardIcon(systemName: "square.and.arrow.down.on.square.fill")
            } text: {
                Text("**Easiest:** download the **Windows** build's .zip and unzip it. No installing, no launching — the unzipped folder already holds the game's data, ready to import next.")
                    .novaFont(.body)
                Text("Want to also play the original app on your Mac? Install the community **“EV Nova mod 4”** build instead and launch it once — its **Nova Files** folder will be ready to import too.")
                    .novaFont(.body).foregroundStyle(.secondary)
                externalLink("Get EV Nova", url: NovaLinks.evstuff)
            }

        case .locate:
            scaffold {
                FolderGlyph()
            } text: {
                locateText
                deviceSwitcher
            }

        case .transfer:
            scaffold {
                TransferGlyph(device: device)
            } text: {
                if device == .appleTV {
                    Text("Sending files to an Apple TV works over your own Wi-Fi:")
                        .novaFont(.body)
                    bulletRow("wifi", "Keep this Apple TV and your computer on the same network")
                    bulletRow("safari", "The next step shows a web address — open it in any browser on your Mac or PC")
                    bulletRow("square.and.arrow.down", "Drop your Nova Files onto that page and they arrive here instantly")
                    Text("Heads-up: tvOS may clear local storage when the TV runs low on space — if that ever happens, just send the files again the same way.")
                        .novaFont(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Get the **Nova Files** folder onto your \(device.label):")
                        .novaFont(.body)
                    bulletRow("dot.radiowaves.left.and.right", "AirDrop it from a Mac")
                    bulletRow("folder", "Or drop it into the Files app (e.g. iCloud Drive)")
                    bulletRow("square.and.arrow.up", "Or use Share → NovaSwift from another app")
                    Text("It'll be waiting in the file browser on the next step.")
                        .novaFont(.caption).foregroundStyle(.secondary)
                }
                deviceSwitcher
            }

        case .importData:
            scaffold {
                WizardIcon(systemName: device == .appleTV ? "wifi" : "square.and.arrow.down.fill")
            } text: {
                #if canImport(CloudKit)
                if !model.data.hasBaseData, let remote = model.gameDataSync.remote {
                    cloudRestoreCard(remote)
                }
                #endif
                importText
                if device == .appleTV {
                    #if os(tvOS)
                    TVWebImportPanel(destination: model.data.importedBaseDir) {
                        finishTVImport()
                    }
                    #else
                    Text("Do this step on the Apple TV itself — its setup screen shows the address to send files to.")
                        .novaFont(.caption).foregroundStyle(.secondary)
                    #endif
                }
                if busy {
                    HStack(spacing: 8) {
                        ProgressView().tint(novaAmber)
                        Text("Copying and reading your data — this can take a moment.")
                            .novaFont(.caption).foregroundStyle(.secondary)
                    }
                } else if let message {
                    Text(message).novaFont(.caption).foregroundStyle(.secondary)
                } else {
                    Text(model.data.status).novaFont(.caption).foregroundStyle(.tertiary)
                }
                deviceSwitcher
            }

        case .success:
            scaffold {
                WizardIcon(systemName: "checkmark.seal.fill")
            } text: {
                Text("Your data is imported and lives on this \(device.label). Tap **Play** to launch EV Nova.")
                    .novaFont(.body)
                if let game = model.data.game, !game.hasDialogItems(3001, [0]) {
                    Text(GameFileDiscovery.dialogLayoutsWarning)
                        .novaFont(.caption).foregroundStyle(.orange)
                }
                #if canImport(CloudKit)
                if model.settings.iCloudGameData {
                    Text("A copy is syncing to your private iCloud, so your other devices can set themselves up automatically.")
                        .novaFont(.caption).foregroundStyle(.secondary)
                }
                #endif
                if let message {
                    Text(message).novaFont(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var locateText: Text {
        switch device {
        case .mac:
            return Text("If you unzipped the **Windows** build, that folder is already your data — nothing more to find. If you're running the classic Mac app, right-click it → **Show Package Contents**; inside is a folder called **Nova Files** — that folder, or any file ending in **.ndat** or **.rez**, is your data.")
        case .iPhone, .iPad, .appleTV:
            return Text("On a Mac or PC, open EV Nova and find its **Nova Files** folder — or the **.ndat** (Mac) / **.rez** (Windows) files inside it. You'll move those to your \(device.label) next.")
        }
    }

    private var importText: Text {
        switch device {
        case .mac:
            return Text("Tap **Choose Data…** below and pick the unzipped Windows folder, your EV Nova **application folder** (or its Nova Files folder), or a single .ndat/.rez file. Picking the whole folder also grabs the original soundtrack and Charcoal/Geneva fonts.")
        case .iPhone, .iPad:
            return Text("Tap **Choose Data…** below and pick the folder — or .ndat/.rez file — you just moved over. Picking the whole game folder also grabs the soundtrack and fonts.")
        case .appleTV:
            return Text("Apple TV has no file browser, so the files come over your own Wi-Fi instead: open the address shown below in a web browser on your Mac or PC (same network) and drop your **Nova Files** in. They land directly on this Apple TV — nothing touches the internet.")
        }
    }


    private func scaffold<G: View, T: View>(@ViewBuilder graphic: () -> G,
                                            @ViewBuilder text: () -> T) -> some View {
        VStack(spacing: 16) {
            graphic()
                .frame(maxWidth: .infinity, minHeight: usesFullScreenLayout ? 88 : 130)
            VStack(alignment: .leading, spacing: 10) { text() }
                .novaFont(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var ownershipChoices: some View {
        VStack(spacing: 10) {
            choiceButton(icon: "checkmark.circle.fill",
                         title: "Yes — I own it or have the files",
                         subtitle: "Go straight to importing") { choose(true) }
            choiceButton(icon: "questionmark.circle.fill",
                         title: "Not yet, or I'm not sure",
                         subtitle: "Show me how to get it") { choose(false) }
        }
        .padding(.top, 2)
    }

    private func choiceButton(icon: String, title: String, subtitle: String,
                              action: @escaping () -> Void) -> some View {
        CursorButton { model.audio.play(.uiSelect); action() } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 24)).foregroundStyle(novaAmber)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).novaFont(.body, weight: .bold).foregroundStyle(.white)
                    Text(subtitle).novaFont(.caption).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(novaAmber.opacity(0.3)))
        }
        .buttonStyle(.novaPlain)
    }

    #if canImport(CloudKit)
    private func cloudRestoreCard(_ remote: GameDataCloudSync.RemoteArchive) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            choiceButton(icon: "icloud.and.arrow.down.fill",
                         title: "Restore from iCloud",
                         subtitle: "Your import from another device · \(remote.summary)") {
                beginCloudRestore()
            }
            .disabled(restoring)
            if restoring {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Downloading from your iCloud…")
                        .novaFont(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Or import fresh files below.")
                .novaFont(.caption).foregroundStyle(.tertiary)
        }
        .padding(.bottom, 4)
    }
    #endif

    private func bulletRow(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13)).foregroundStyle(novaAmber).frame(width: 18)
            Text(text).novaFont(.caption).foregroundStyle(.white.opacity(0.9))
            Spacer(minLength: 0)
        }
    }

    private func externalLink(_ title: String, url: URL) -> some View {
        Link(destination: url) {
            Label(title, systemImage: "arrow.up.right.square")
                .novaFont(.caption, weight: .semibold)
                .foregroundStyle(.black)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(novaAmber))
        }
        .buttonStyle(.novaPlain)
        .padding(.top, 2)
    }

    private var deviceSwitcher: some View {
        HStack(spacing: 8) {
            Text("On:").novaFont(.caption).foregroundStyle(.tertiary)
            ForEach(SetupDevice.allCases, id: \.self) { d in
                CursorButton { model.audio.play(.uiSelect); setDevice(d) } label: {
                    Group {
                        if usesFullScreenLayout {
                            Image(systemName: d.icon)
                                .font(.system(size: 15, weight: .semibold))
                                .accessibilityLabel(d.label)
                        } else {
                            Label(d.label, systemImage: d.icon)
                                .labelStyle(.titleAndIcon)
                                .lineLimit(1)
                                .fixedSize()
                                .novaFont(.caption, weight: d == device ? .bold : .regular)
                        }
                    }
                    .foregroundStyle(d == device ? .black : .secondary)
                    .frame(minWidth: usesFullScreenLayout ? 44 : nil, minHeight: usesFullScreenLayout ? 36 : nil)
                    .padding(.horizontal, usesFullScreenLayout ? 4 : 10).padding(.vertical, usesFullScreenLayout ? 0 : 5)
                    .background(Capsule().fill(d == device ? novaAmber : Color.white.opacity(0.05)))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.1)))
                }
                .buttonStyle(.novaPlain)
            }
            Spacer()
        }
        .padding(.top, 6)
    }
}


private enum WizardStep {
    case welcome, ownership, acquireIntro, acquireRegister, acquireRun
    case locate, transfer, importData, success

    var title: String {
        switch self {
        case .welcome:         return "Welcome to NovaSwift"
        case .ownership:       return "Do you have EV Nova?"
        case .acquireIntro:    return "Getting EV Nova"
        case .acquireRegister: return "Register your copy"
        case .acquireRun:      return "Get it running"
        case .locate:          return "Find your Nova Files"
        case .transfer:        return "Move the files over"
        case .importData:      return "Import your data"
        case .success:         return "You're all set"
        }
    }
}

enum SetupDevice: CaseIterable {
    case mac, iPhone, iPad, appleTV

    var isMobile: Bool { self != .mac }

    var label: String {
        switch self {
        case .mac:     return "Mac"
        case .iPhone:  return "iPhone"
        case .iPad:    return "iPad"
        case .appleTV: return "Apple TV"
        }
    }

    var icon: String {
        switch self {
        case .mac:     return "laptopcomputer"
        case .iPhone:  return "iphone"
        case .iPad:    return "ipad"
        case .appleTV: return "appletv"
        }
    }

    static var current: SetupDevice {
        #if os(macOS)
        return .mac
        #elseif os(tvOS)
        return .appleTV
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone
        #endif
    }
}


private struct SetupCompactKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var setupCompact: Bool {
        get { self[SetupCompactKey.self] }
        set { self[SetupCompactKey.self] = newValue }
    }
}

private struct WizardIcon: View {
    let systemName: String
    @Environment(\.setupCompact) private var compact
    var body: some View {
        let d: CGFloat = compact ? 84 : 118
        Image(systemName: systemName)
            .font(.system(size: compact ? 38 : 54, weight: .semibold))
            .foregroundStyle(LinearGradient(colors: [.white, novaAmber],
                                            startPoint: .top, endPoint: .bottom))
            .frame(width: d, height: d)
            .background(Circle().fill(novaAmber.opacity(0.12)))
            .overlay(Circle().strokeBorder(novaAmber.opacity(0.35), lineWidth: 1))
    }
}

private struct FolderGlyph: View {
    @Environment(\.setupCompact) private var compact
    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Image(systemName: "folder.fill")
                    .font(.system(size: compact ? 56 : 74))
                    .foregroundStyle(LinearGradient(colors: [novaAmber, novaAmber.opacity(0.72)],
                                                    startPoint: .top, endPoint: .bottom))
                Text("Nova Files")
                    .novaFont(.caption, weight: .bold, size: 10)
                    .foregroundStyle(.black.opacity(0.75))
                    .offset(y: 9)
            }
            HStack(spacing: 8) {
                DataFileChip(ext: ".ndat")
                DataFileChip(ext: ".rez")
            }
        }
    }
}

private struct DataFileChip: View {
    let ext: String
    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: "doc.fill")
                .font(.system(size: 20)).foregroundStyle(.white.opacity(0.85))
            Text(ext).novaFont(.caption, weight: .bold, size: 9).foregroundStyle(novaAmber)
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.12)))
    }
}

private struct TransferGlyph: View {
    let device: SetupDevice
    @Environment(\.setupCompact) private var compact
    var body: some View {
        HStack(spacing: 14) {
            deviceImage("laptopcomputer")
            VStack(spacing: 3) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 22)).foregroundStyle(novaAmber)
                Image(systemName: "arrow.right")
                    .font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary)
            }
            deviceImage(device == .mac ? "iphone" : device.icon)
        }
    }

    private func deviceImage(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: compact ? 36 : 46))
            .foregroundStyle(LinearGradient(colors: [.white, novaAmber],
                                            startPoint: .top, endPoint: .bottom))
    }
}
#if os(tvOS)
/// Advance only on batch-done AND complete data: advancing mid-batch tears down the server.
private struct TVWebImportPanel: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var server: WebImportServer
    let onDataReady: () -> Void
    @State private var reloadTask: Task<Void, Never>?

    init(destination: URL, onDataReady: @escaping () -> Void) {
        _server = StateObject(wrappedValue: WebImportServer(destinationDir: destination))
        self.onDataReady = onDataReady
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let address = server.displayAddress {
                Text(address)
                    .font(.system(size: 22, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .foregroundStyle(novaAmber)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 8)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            } else if server.isRunning {
                Text("Receiver running: open http://<this Apple TV's address>:\(String(WebImportServer.port))/?k=\(server.accessCode) (the address is in Settings → Network).")
                    .novaFont(.caption).foregroundStyle(.secondary)
            } else {
                Text("Starting the Wi-Fi receiver…")
                    .novaFont(.caption).foregroundStyle(.secondary)
            }
            if let last = server.receivedFiles.last {
                Label("\(server.receivedFiles.count) received — latest: \(last)",
                      systemImage: "checkmark.circle.fill")
                    .novaFont(.caption)
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .onAppear {
            server.onFileReceived = { scheduleReload() }
            server.onBatchComplete = { @MainActor in await batchFinished() }
            server.start()
            // Holds RootView here: advancing mid-batch would kill the server.
            model.webImportActive = true
        }
        .onDisappear {
            server.stop()
            reloadTask?.cancel()
            model.webImportActive = false
        }
    }

    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            await model.data.reloadAsync()
        }
    }

    /// The return value is shown on the uploader page.
    @MainActor private func batchFinished() async -> String {
        reloadTask?.cancel()
        await model.data.reloadAsync()
        if model.data.isBaseDataComplete {
            // Let the response reach the browser before the server goes away.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 700_000_000)
                onDataReady()
            }
            return "✓ All set — pick up on your Apple TV."
        }
        if model.data.hasBaseData {
            return "Received, but still missing: "
                + model.data.missingEssentials.joined(separator: ", ")
                + ". Send the rest of your Nova Files (easiest: drop the whole folder)."
        }
        return "No usable EV Nova data received yet — drop the Nova Files folder, its .ndat/.rez files, or a .zip of the game."
    }
}
#endif

