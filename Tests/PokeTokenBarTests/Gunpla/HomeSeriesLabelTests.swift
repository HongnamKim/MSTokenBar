import XCTest
@testable import PokeTokenBar

/// Home shows the series the kit in progress comes from, under its name.
@MainActor
final class HomeSeriesLabelTests: XCTestCase {
    private typealias F = PreorderFixture

    func testBuildingKitShowsItsSeriesInTheCurrentLanguage() throws {
        var state = CompanionState()
        state.language = .ko
        state.active = F.building(F.zaku)
        XCTAssertEqual(try F.store(state).currentSeriesName, "기동전사 건담")

        state.language = .en
        state.active = F.building(F.unicorn)
        XCTAssertEqual(try F.store(state).currentSeriesName, "Mobile Suit Gundam Unicorn")
    }

    func testBoxHasNoSeriesLabel() throws {
        XCTAssertNil(try F.store().currentSeriesName)
    }
}
