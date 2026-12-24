import XCTest
@testable import NovaSwiftKit

final class TextFormattingTests: XCTestCase {

    // MARK: Display names

    func testDisplayNameStripsSemicolonAnnotation() {
        XCTAssertEqual("Shuttle;Second-Hand - poor".novaDisplayName, "Shuttle")
        XCTAssertEqual("Heavy Shuttle;Second-Hand - upgrade".novaDisplayName, "Heavy Shuttle")
        XCTAssertEqual("Zephyr;Cloaking+fast jump".novaDisplayName, "Zephyr")
        XCTAssertEqual("Recover Stolen Art;Special".novaDisplayName, "Recover Stolen Art")
    }

    func testDisplayNameTrimsTrailingSpace() {
        XCTAssertEqual("Lightning; Wild Geese".novaDisplayName, "Lightning")
    }

    func testDisplayNamePassesThroughPlainNames() {
        XCTAssertEqual("Viper".novaDisplayName, "Viper")
        XCTAssertEqual("Asteroid Miner".novaDisplayName, "Asteroid Miner")
        XCTAssertEqual("".novaDisplayName, "")
    }

    /// 0x004cd230 scans from the end.
    func testDisplayNameLeadingSemicolonBecomesEmpty() {
        XCTAssertEqual(";internal".novaDisplayName, "")
    }

    func testDisplayNameCutsAtLastSemicolon() {
        XCTAssertEqual("A;B;C".novaDisplayName, "A;B")
        XCTAssertEqual("AB ;; note".novaDisplayName, "AB")
        XCTAssertEqual(" Lead;x".novaDisplayName, " Lead")
    }

    // MARK: Grid names (FUN_0046e6d0)

    func testGridNameSplitsOnceOnEitherCase() {
        XCTAssertEqual(#"IR Missile\nLauncher"#.novaGridName, "IR Missile\nLauncher")
        let (a, b) = #"A\NB\nC"#.novaGridLines
        XCTAssertEqual(a, "A")
        XCTAssertEqual(b, "BC")
        XCTAssertNil("Plain".novaGridLines.1)
        XCTAssertEqual(#"X\"#.novaGridLines.0, #"X\"#)
    }

    // MARK: Grouped numbers (0x00465af0)

    func testGroupedNumberFormat() {
        XCTAssertEqual(NovaNumberFormat.grouped(0), "0")
        XCTAssertEqual(NovaNumberFormat.grouped(999), "999")
        XCTAssertEqual(NovaNumberFormat.grouped(-5000), "-5000")
        XCTAssertEqual(NovaNumberFormat.grouped(1005), "1,005")
        XCTAssertEqual(NovaNumberFormat.grouped(12345), "12,345")
        XCTAssertEqual(NovaNumberFormat.grouped(999_999), "999,999")
        XCTAssertEqual(NovaNumberFormat.grouped(1_000_000), "1.00M")
        XCTAssertEqual(NovaNumberFormat.grouped(1_239_999), "1.23M")
        XCTAssertEqual(NovaNumberFormat.grouped(25_050_000), "25.05M")
    }

    // MARK: Bit conditionals

    func testBitConditionalBothBranches() {
        let src = #"This is a {b001 "great and terrific" "lousy, terrible"} example."#
        XCTAssertEqual(NovaDescFormatter.render(src, context: .init(isBitSet: { $0 == 1 })),
                       "This is a great and terrific example.")
        XCTAssertEqual(NovaDescFormatter.render(src, context: .init(isBitSet: { _ in false })),
                       "This is a lousy, terrible example.")
    }

    func testBitConditionalSingleStringSubstitutesNothingWhenFalse() {
        let src = #"You are{b010 " a hero"}."#
        XCTAssertEqual(NovaDescFormatter.render(src, context: .init(isBitSet: { $0 == 10 })),
                       "You are a hero.")
        XCTAssertEqual(NovaDescFormatter.render(src, context: .init(isBitSet: { _ in false })),
                       "You are.")
    }

    func testNegatedBitTest() {
        let src = #"{!b005 "absent" "present"}"#
        XCTAssertEqual(NovaDescFormatter.render(src, context: .init(isBitSet: { _ in false })), "absent")
        XCTAssertEqual(NovaDescFormatter.render(src, context: .init(isBitSet: { $0 == 5 })), "present")
    }

    func testRealOutfitDescriptionShape() {
        let src = #"available nearly everywhere{b424 ", though it is illegal"}."#
        XCTAssertEqual(NovaDescFormatter.render(src, context: .init(isBitSet: { _ in false })),
                       "available nearly everywhere.")
        XCTAssertEqual(NovaDescFormatter.render(src, context: .init(isBitSet: { $0 == 424 })),
                       "available nearly everywhere, though it is illegal.")
    }

    // MARK: Escapes

    func testEscapedQuotesInsideStrings() {
        let src = #"My name is {b002 "Dave \"pipeline\" Williams"}"#
        XCTAssertEqual(NovaDescFormatter.render(src, context: .init(isBitSet: { $0 == 2 })),
                       #"My name is Dave "pipeline" Williams"#)
    }

    // MARK: Gender

    func testGenderConditional() {
        let src = #"the player is {G "a male character" "a female pilot"}."#
        XCTAssertEqual(NovaDescFormatter.render(src, context: .init(isMale: true)),
                       "the player is a male character.")
        XCTAssertEqual(NovaDescFormatter.render(src, context: .init(isMale: false)),
                       "the player is a female pilot.")
    }

    func testNegatedGenderConditional() {
        XCTAssertEqual(NovaDescFormatter.render(#"{!G "she" "he"}"#, context: .init(isMale: true)), "he")
    }

    // MARK: Registration

    func testRegistrationConditional() {
        let src = #"you {P "have paid" "haven't paid"}."#
        XCTAssertEqual(NovaDescFormatter.render(src, context: .init(isRegistered: true)), "you have paid.")
        XCTAssertEqual(NovaDescFormatter.render(src, context: .init(isRegistered: false)), "you haven't paid.")
    }

    /// 0x0044a4d0.
    func testRegistrationWithDayCount() {
        let src = #"{P30 "veteran" "newcomer"}"#
        XCTAssertEqual(NovaDescFormatter.render(src, context: .init(isRegistered: true, daysRegistered: 45)), "veteran")
        XCTAssertEqual(NovaDescFormatter.render(src, context: .init(isRegistered: true, daysRegistered: 10)), "veteran")
    }

    // MARK: Original quirks (MS-21)

    func testMalformedSequencesAreSwallowedLikeTheOriginal() {
        XCTAssertEqual(NovaDescFormatter.render("a { b c"), "a ")
        XCTAssertEqual(NovaDescFormatter.render(#"{b12 "unterminated"#), "")
        XCTAssertEqual(NovaDescFormatter.render("{zzz \"x\"} tail"), "")
        XCTAssertEqual(NovaDescFormatter.render("{b \"no digits\"}!"), "!")
        XCTAssertEqual(NovaDescFormatter.render("plain text"), "plain text")
    }

    /// Original quirk: the `!` latch never resets.
    func testNegateLatchCarriesToLaterConditionals() {
        let src = #"{!b1 "A" "a"} {b2 "B" "b"} {G "M" "F"}"#
        let out = NovaDescFormatter.render(src, context: .init(isBitSet: { $0 == 2 }, isMale: true))
        XCTAssertEqual(out, "A b F")
    }

    func testMultipleConditionalsInOneBody() {
        let src = #"{b1 "A" "a"} and {b2 "B" "b"} and {G "M" "F"}"#
        let out = NovaDescFormatter.render(src, context: .init(isBitSet: { $0 == 2 }, isMale: false))
        XCTAssertEqual(out, "a and B and F")
    }

    // MARK: Newlines

    func testNormalizesClassicMacNewlines() {
        XCTAssertEqual(NovaDescFormatter.render("one\rtwo"), "one\ntwo")
        XCTAssertEqual(NovaDescFormatter.render("one\r\ntwo"), "one\ntwo")
        XCTAssertEqual(NovaDescFormatter.render("one\ntwo"), "one\ntwo")
    }
}
