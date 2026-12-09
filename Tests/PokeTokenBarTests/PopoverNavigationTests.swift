import XCTest
@testable import PokeTokenBar

// 팝오버 내비게이션 리셋 계약 — 닫혔다 열릴 때 AppDelegate.togglePopover 가 reset()을 불러
// 항상 Home 으로 돌아가게 한다(설정 화면 잔류 방지).
@MainActor
final class PopoverNavigationTests: XCTestCase {
    func testDefaultsToHome() {
        let nav = PopoverNavigation()
        XCTAssertFalse(nav.showSettings)
        XCTAssertEqual(nav.tab, .home)
        XCTAssertFalse(nav.showingCollectionLog)
    }

    func testResetReturnsToHomeFromSettings() {
        let nav = PopoverNavigation()
        nav.showSettings = true
        nav.tab = .collection
        nav.showingCollectionLog = true
        nav.reset()
        XCTAssertFalse(nav.showSettings)   // 설정 화면 닫힘
        XCTAssertEqual(nav.tab, .home)     // 탭도 Home 으로
        XCTAssertTrue(nav.showingCollectionLog, "일반 재진입은 사용자가 보던 컬렉션 세그먼트를 유지")
    }

    /// 「모은 기체만」 lasts as long as the segment: reopening the popover keeps it.
    func testHangarBuiltOnlySurvivesReopening() {
        let nav = PopoverNavigation()
        XCTAssertFalse(nav.hangarBuiltOnly, "silhouettes show by default")
        nav.hangarBuiltOnly = true
        nav.reset()
        XCTAssertTrue(nav.hangarBuiltOnly)
    }

    func testOpenRepresentativeDexLeavesSettingsForCollection() {
        let nav = PopoverNavigation()
        nav.showSettings = true
        nav.showingCollectionLog = true

        nav.openRepresentativeDex()

        XCTAssertFalse(nav.showSettings)
        XCTAssertEqual(nav.tab, .collection)
        XCTAssertFalse(nav.showingCollectionLog, "포획 로그에서 설정을 열었어도 대표 선택은 도감으로 이동")
    }

    /// Clicking a sprite on Home opens that species' Pokédex page, even from Settings. The segment
    /// is kept so Back lands where the Collection tab would normally reopen.
    func testOpenDexEntryShowsDetailInCollection() {
        let nav = PopoverNavigation()
        nav.showSettings = true
        nav.showingCollectionLog = true

        nav.openDexEntry(collectionID: "25")

        XCTAssertFalse(nav.showSettings)
        XCTAssertEqual(nav.tab, .collection)
        XCTAssertEqual(nav.dexDetailCollectionID, "25", "set after the tab/settings changes that clear it")
        XCTAssertTrue(nav.showingCollectionLog, "segment is left as it was")
    }

    /// The detail page used to be `CollectionView` `@State`, dropped whenever the collection
    /// content left the screen. Each trigger must still drop it.
    func testDexDetailDroppedWhenCollectionContentLeavesScreen() {
        let triggers: [(String, (PopoverNavigation) -> Void)] = [
            ("other tab", { $0.tab = .home }),
            ("settings", { $0.showSettings = true }),
            ("recap", { $0.showingRecap = true }),
            ("segment switch", { $0.showingCollectionLog.toggle() }),
            ("popover reopen", { $0.reset() }),
        ]
        for (name, trigger) in triggers {
            let nav = PopoverNavigation()
            nav.openDexEntry(collectionID: "25")
            trigger(nav)
            XCTAssertNil(nav.dexDetailCollectionID, name)
        }
    }

    /// Writes that leave the collection content on screen must keep the page — otherwise the
    /// didSets would clear it on no-op assignments (a re-tapped tab or segment).
    func testDexDetailKeptWhileCollectionContentStaysOnScreen() {
        let keepers: [(String, (PopoverNavigation) -> Void)] = [
            ("same tab", { $0.tab = .collection }),
            ("same segment", { $0.showingCollectionLog = $0.showingCollectionLog }),
            ("settings closed", { $0.showSettings = false }),
            ("recap closed", { $0.showingRecap = false }),
        ]
        for (name, keep) in keepers {
            let nav = PopoverNavigation()
            nav.openDexEntry(collectionID: "25")
            keep(nav)
            XCTAssertEqual(nav.dexDetailCollectionID, "25", name)
        }
    }

    /// #301: Hide is a right-click. Show has to live on the popover footer, bound to the same
    /// `floatingPetEnabled` the Settings checkbox already uses. Removing the button must fail this.
    func testPopoverFooterTogglesFloatingPetWithoutOpeningSettings() throws {
        let source = try String(contentsOf: Self.popoverSource, encoding: .utf8)
        let footer = try XCTUnwrap(source.range(of: "private var footer"))
        let body = String(source[footer.lowerBound...])
        XCTAssertTrue(
            body.contains("store.floatingPetEnabled.toggle()"),
            "footer must flip floatingPetEnabled — Hide already does; Show had only Settings")
        XCTAssertTrue(body.contains("l.floatingPetHideLabel"))
        XCTAssertTrue(body.contains("l.floatingPetEnableLabel"))
        XCTAssertFalse(
            body.contains("nav.showSettings = true\n            }\n            .buttonStyle(.borderless)\n            .help(l.floatingPet"),
            "the pet control must not be a second door into Settings")
    }

    private static let popoverSource: URL = {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/PokeTokenBar/UI/PopoverView.swift")
    }()

    /// A build-log row opens its own build; every other way of opening or leaving a detail page forgets it.
    func testOpenDexDetailRemembersTheBuildUntilThePageChanges() {
        let nav = PopoverNavigation()
        nav.tab = .collection
        nav.openDexDetail(collectionID: "25", instanceID: "entry-1")
        XCTAssertEqual(nav.dexDetailCollectionID, "25")
        XCTAssertEqual(nav.dexDetailInstanceID, "entry-1")

        nav.dexDetailCollectionID = "26"             // a hangar cell
        XCTAssertNil(nav.dexDetailInstanceID)

        nav.openDexDetail(collectionID: "25", instanceID: "entry-1")
        nav.openDexEntry(collectionID: "25")         // a Home sprite, the same page
        XCTAssertEqual(nav.dexDetailCollectionID, "25")
        XCTAssertNil(nav.dexDetailInstanceID)

        nav.openDexDetail(collectionID: "25", instanceID: "entry-1")
        nav.dexDetailCollectionID = nil              // Back
        XCTAssertNil(nav.dexDetailInstanceID)

        nav.openDexDetail(collectionID: "25", instanceID: "entry-1")
        nav.tab = .home                              // leaving the tab
        XCTAssertNil(nav.dexDetailCollectionID)
        XCTAssertNil(nav.dexDetailInstanceID)
    }

    func testPreorderPickOpensTheHangarAndCancelReturnsToTheShop() {
        let nav = PopoverNavigation()
        nav.tab = .shop
        nav.showingCollectionLog = true
        nav.openPreorderPick()
        XCTAssertEqual(nav.tab, .collection)
        XCTAssertTrue(nav.pickingPreorder)
        XCTAssertFalse(nav.showingCollectionLog)
        nav.finishPreorderPick(purchased: false)
        XCTAssertEqual(nav.tab, .shop)
        XCTAssertFalse(nav.pickingPreorder)
    }

    func testPreorderPurchaseGoesHome() {
        let nav = PopoverNavigation()
        nav.openPreorderPick()
        nav.finishPreorderPick(purchased: true)
        XCTAssertEqual(nav.tab, .home)
        XCTAssertFalse(nav.pickingPreorder)
    }

    func testPreorderPickEndsWhenLeavingSwitchingOrReopening() {
        let triggers: [(String, (PopoverNavigation) -> Void)] = [
            ("other tab", { $0.tab = .home }),
            ("build log", { $0.showingCollectionLog = true }),
            ("reopen", { $0.reset() }),
            ("display-pet pick", { $0.openRepresentativeDex() }),
        ]
        for (name, trigger) in triggers {
            let nav = PopoverNavigation()
            nav.openPreorderPick()
            trigger(nav)
            XCTAssertFalse(nav.pickingPreorder, name)
        }
    }

    func testDisplayPetAndPreorderPicksExcludeEachOther() {
        let nav = PopoverNavigation()
        nav.openRepresentativeDex()
        nav.openPreorderPick()
        XCTAssertFalse(nav.pickingDisplayPet)
        XCTAssertTrue(nav.pickingPreorder)
    }
}

final class RepresentativeLocalizationTests: XCTestCase {
    func testEnglishSettingsLabelsIncludeLatestMainStrings() {
        let l = L(.en)

        XCTAssertEqual(l.todayTokensShort, "Today's tokens")
        XCTAssertEqual(l.limitPercent, "Limit %")
    }

    /// Settings opens the hangar in pick mode; a pick returns to Settings, and leaving the hangar cancels it.
    @MainActor
    func testDisplayPetPickModeOpensHangarAndReturnsToSettings() {
        let nav = PopoverNavigation()
        nav.showSettings = true
        nav.showingCollectionLog = true
        nav.openRepresentativeDex()
        XCTAssertTrue(nav.pickingDisplayPet)
        XCTAssertEqual(nav.tab, .collection)
        XCTAssertFalse(nav.showingCollectionLog, "pick mode needs the hangar grid, not the build log")
        XCTAssertFalse(nav.showSettings)

        nav.finishDisplayPetPick()
        XCTAssertFalse(nav.pickingDisplayPet)
        XCTAssertTrue(nav.showSettings)

        nav.openRepresentativeDex()
        nav.tab = .home
        XCTAssertFalse(nav.pickingDisplayPet, "leaving the hangar cancels the pick")
        nav.openRepresentativeDex()
        nav.reset()
        XCTAssertFalse(nav.pickingDisplayPet, "closing the popover cancels the pick")
    }

    /// 대표 기체는 메뉴바와 플로팅 펫에 함께 쓰이는 독립 개념이다. 모든 언어가 pet 전용 표현으로
    /// 되돌아가거나 언어 추가 뒤 한 언어만 빠지지 않도록 사용자가 보는 핵심 액션을 고정한다.
    func testRepresentativeActionsAreLocalizedInEverySupportedLanguage() {
        let expected: [(AppLanguage, label: String, follow: String, choose: String, set: String)] = [
            (.ko, "함께 띄울 기체", "함께 띄우기 해제", "격납고에서 선택…", "함께 띄우기"),
            (.en, "Second floating suit", "Stop showing", "Choose in Hangar…", "Show beside"),
            (.ja, "一緒に浮かべる機体", "表示をやめる", "格納庫で選ぶ…", "一緒に浮かべる"),
        ]

        XCTAssertEqual(expected.map(\.0), AppLanguage.allCases)
        for item in expected {
            let l = L(item.0)
            XCTAssertEqual(l.representativePokemonLabel, item.label)
            XCTAssertEqual(l.representativeFollowCurrent, item.follow)
            XCTAssertEqual(l.representativeChooseFromDex, item.choose)
            XCTAssertEqual(l.representativeSet, item.set)
            XCTAssertFalse(l.representativeBadge.isEmpty)
        }
    }
}
