import Foundation
import NovaSwiftKit

public enum SpaceportStory {
    public static func barText(game: NovaGame, spob: SpobRes) -> String {
        let t = game.descText(spob.id + 9872)
        return t.isEmpty ? "The spaceport bar is quiet tonight." : t
    }

    public static func barPictureID(game: NovaGame, spob: SpobRes) -> Int? {
        game.desc(spob.id + 9872)?.pictureID
    }

    /// PICT `NewsPic` if >= 128 else 9000; STR# 8100 headline, crön news or STR# 8101, else STR# 2002 #191.
    public static func holovid(game: NovaGame, player: PlayerState, spob: SpobRes) -> (pict: Int, text: String) {
        let stationGovt: Int? = spob.government >= 128 ? spob.government : nil
        let pict: Int
        if let g = stationGovt.flatMap({ game.govt($0) }), g.newsPic >= 128 { pict = g.newsPic } else { pict = 9000 }
        let seed = StoryEngine.landingSeed(player: player, spobID: spob.id)
        let headline = StoryEngine(game: game, player: player, seed: seed &+ 1).newsHeadline()
        let engine = StoryEngine(game: game, player: player, seed: seed)
        let cron = engine.stationNews(forGovt: stationGovt)
        let items = cron.isEmpty ? engine.genericNews().map { [$0] } ?? [] : cron
        let story = items.isEmpty ? " " + OriginalText(game: game).misc(191) : items.joined(separator: "\n\n")
        return (pict, headline.isEmpty ? story : headline + "\n\n" + story)
    }
}
