import Foundation

/// Shared by Apple `DataImporter` and Godot `GameDataImport`: finds soundtrack, fonts, holovids and `EVNova.ini` beside resource files.
public enum GameFileDiscovery {
    public static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "aiff", "aif", "wav"]
    public static let fontExtensions: Set<String> = ["ttf", "otf"]
    public static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]

    public static func discover(in directory: URL, extensions exts: Set<String>) -> [URL] {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: directory, includingPropertiesForKeys: nil,
                                    options: [.skipsHiddenFiles]) else { return [] }
        return e.compactMap { $0 as? URL }.filter { exts.contains($0.pathExtension.lowercased()) }
    }

    public static func discoverAudioFiles(in directory: URL) -> [URL] { discover(in: directory, extensions: audioExtensions) }
    public static func discoverFontFiles(in directory: URL) -> [URL] { discover(in: directory, extensions: fontExtensions) }
    public static func discoverVideoFiles(in directory: URL) -> [URL] { discover(in: directory, extensions: videoExtensions) }

    public static func iniFiles(in directory: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []).filter {
            $0.lastPathComponent.caseInsensitiveCompare("EVNova.ini") == .orderedSame
        }
    }

    public static func importableFiles(in directory: URL) -> [URL] {
        GameLibrary.discoverResourceFiles(in: directory)
            + discoverAudioFiles(in: directory)
            + discoverFontFiles(in: directory)
            + discoverVideoFiles(in: directory)
            + iniFiles(in: directory)
    }

    /// DITL 3001 from `Nova.rez`; only a warning, screens fall back to NovaSwift dialogs.
    public static func lacksDialogLayouts(_ merged: ResourceCollection) -> Bool {
        merged.resource(NovaType.ditl, 3001) == nil
    }

    public static let dialogLayoutsWarning =
        "The game's dialog layouts (Nova.rez) weren't found, so a few screens (New Pilot, naming prompts, "
        + "the original Preferences) use NOVA Swift's own dialogs. Windows: pick the whole game folder that "
        + "holds EV Nova.exe and Nova.rez, not just Nova Files. Mac (WineNova): pick the EV Nova folder in "
        + "Applications, which contains EV Nova.app."

    /// Conservative: only what would wedge the app or game.
    public static func missingEssentials(in merged: ResourceCollection) -> [String] {
        var missing: [String] = []
        let counts = Dictionary(uniqueKeysWithValues: merged.typeCounts.map { ($0.type, $0.count) })
        let gameplay: [(FourCharCode, String)] = [
            (NovaType.ship, "ships"), (NovaType.syst, "star systems"),
            (NovaType.spob, "planets"), (NovaType.outfit, "outfits"),
            (NovaType.weapon, "weapons"),
        ]
        let absent = gameplay.filter { counts[$0.0, default: 0] == 0 }.map(\.1)
        if !absent.isEmpty {
            missing.append("game data (\(absent.joined(separator: "/")))")
        }
        // rlëD 8050, in Nova Graphics 3.
        if merged.resource(NovaType.rleD, 8050) == nil {
            missing.append("menu art (Nova Graphics)")
        }
        return missing
    }
}
