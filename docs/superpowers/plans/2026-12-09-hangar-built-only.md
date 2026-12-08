# Hangar "Built only" Toggle Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a toolbar toggle to the hangar grid that leaves out the `???` silhouettes, so only built machines show.

**Architecture:** `PopoverNavigation` holds the flag in memory, next to the segment it shares a lifetime with. `CollectionView` draws the toggle in its filter toolbar and hands the flag to `DexGridView`, which passes `includeUnbuilt: !builtOnly` to the existing `CompanionStore.filteredHangarCells`. The store does not change.

**Tech Stack:** Swift 6, SwiftUI, XCTest, SwiftPM, macOS 14+.

**Spec:** `docs/superpowers/specs/2026-12-09-hangar-built-only-design.md` (Korean).

## Global Constraints

- With the toggle off, the hangar looks and behaves exactly as it does today.
- Nothing is persisted: no `UserDefaults` key, no field in `CompanionState` or the save file.
- The pre-order pick (`preorderPickCells`) never reads the flag.
- Copy, exactly: `filterBuiltOnly` = `t("모은 기체만", "Built only", "作った機体のみ")`. Model-kit wording only.
- Surgical changes: the 전용기만 button is mirrored, not refactored into a shared helper. `CompanionStore+Hangar.swift` is not touched.
- `CLAUDE.md` test rules: inject the defect once to see each new test fail; for the new branches look at `llvm-cov show --show-regions` for `^0` on the changed lines of `CompanionView.swift`.
- Git: commit messages in English, Conventional Commits, on branch `feat/hangar-built-only`. `git add` with explicit paths only. `error.log` (untracked) and `default.profraw` (tracked) must stay exactly as they are; check `git status` after every test run. Do not push.
- The shell is zsh.

## Review Focus

1. The toggle changes while the grid is on a later page: the grid goes to its first page, like every other filter change. Test: Task 2 `testBuiltOnlyGathersBuiltMachinesAndStartsOnTheFirstPage`.
2. The toggle is on and the chosen series has nothing built: the existing "no results" screen shows, and its reset button turns the toggle off too. Test: Task 2 `testResetFiltersTurnsBuiltOnlyOff`.
3. The pre-order pick opens while the toggle is on: the whole catalog is still listed. Test: Task 2 `testPreorderPickListsTheWholeCatalogWhileBuiltOnlyIsOn`.
4. The popover closes and reopens while the toggle is on: it is still on. Test: Task 1 `testHangarBuiltOnlySurvivesReopening`.
5. The toggle is on together with a search, rarity, 전용기 or sort choice: this is `filteredHangarCells` with `includeUnbuilt: false`, the path that existed before silhouettes and that `HangarCellTests` and `DexSearchAndFilterTests` already cover. No new test.

---

### Task 1: The flag and its label

**Files:**
- Modify: `Sources/PokeTokenBar/UI/PopoverView.swift` (`PopoverNavigation`, after `showingCollectionLog`)
- Modify: `Sources/PokeTokenBar/Core/Localization.swift` (after `filterShinyOnly`)
- Test: `Tests/PokeTokenBarTests/PopoverNavigationTests.swift`, `Tests/PokeTokenBarTests/Gunpla/GunplaCopyTests.swift`

**Interfaces:**
- Produces: `PopoverNavigation.hangarBuiltOnly: Bool` (default `false`, untouched by `reset()`); `L.filterBuiltOnly: String`.

- [ ] **Step 1: Write the failing tests**

`PopoverNavigationTests`:

```swift
/// 「모은 기체만」 lasts as long as the segment: reopening the popover keeps it.
func testHangarBuiltOnlySurvivesReopening() {
    let nav = PopoverNavigation()
    XCTAssertFalse(nav.hangarBuiltOnly, "silhouettes show by default")
    nav.hangarBuiltOnly = true
    nav.reset()
    XCTAssertTrue(nav.hangarBuiltOnly)
}
```

`GunplaCopyTests`: add `("filterBuiltOnly", l.filterBuiltOnly)` to the `// tabs / segments / hangar` rows of `test_noPokemonWordsInVisibleCopy`, and one test:

```swift
func test_builtOnlyFilterLabel() {
    XCTAssertEqual([L(.ko).filterBuiltOnly, L(.en).filterBuiltOnly, L(.ja).filterBuiltOnly],
                   ["모은 기체만", "Built only", "作った機体のみ"])
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift build --build-tests 2>&1 | tail -20`
Expected: compile errors naming `hangarBuiltOnly` and `filterBuiltOnly`.

- [ ] **Step 3: Add `var hangarBuiltOnly = false` to `PopoverNavigation` and `filterBuiltOnly` to `L`**

Doc comment on the property: it is the hangar grid's "built machines only" filter, kept across openings like the segment, and not saved.

- [ ] **Step 4: Run the tests**

Run: `swift test --filter 'PopoverNavigationTests|GunplaCopyTests' 2>&1 | tail -15`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/PokeTokenBar/UI/PopoverView.swift Sources/PokeTokenBar/Core/Localization.swift Tests/PokeTokenBarTests/PopoverNavigationTests.swift Tests/PokeTokenBarTests/Gunpla/GunplaCopyTests.swift docs/superpowers/specs/2026-12-09-hangar-built-only-design.md docs/superpowers/plans/2026-12-09-hangar-built-only.md
git commit -m "feat(hangar): add the built-only flag and its label"
```

---

### Task 2: The toggle and the grid

**Files:**
- Modify: `Sources/PokeTokenBar/UI/CompanionView.swift` (`CollectionView.resetFilters`, `CollectionView.body`, `CollectionView.filterToolbar`, `DexGridView`)
- Test: `Tests/PokeTokenBarTests/DexBackNavigationTests.swift`

**Interfaces:**
- Consumes: `PopoverNavigation.hangarBuiltOnly`, `L.filterBuiltOnly` (Task 1); `CompanionStore.filteredHangarCells(..., includeUnbuilt:)` (existing).
- Produces: `DexGridView` takes `builtOnly: Bool` (after `sortOption`).

- [ ] **Step 1: Give the test stores unbuilt machines**

`makeStore()` becomes `makeStore(built: [Int] = Array(1...20))`: the catalog keeps all 20 machines, `state.dex` holds only `built`. `makeSeriesStore()` becomes `makeSeriesStore(built: [Int] = [1, 2])` the same way. Existing callers are unchanged.

- [ ] **Step 2: Write the failing tests** (under `// MARK: Hangar grid`)

```swift
/// Built 1 and 20 of 20: silhouettes 2…16 fill page 1, so machine 20 is on page 2.
func testBuiltOnlyGathersBuiltMachinesAndStartsOnTheFirstPage() async throws {
    let store = try makeStore(built: [1, 20])
    let navigation = PopoverNavigation()
    navigation.tab = .collection
    let root = host(store, navigation)
    try await waitForText("Oldest", in: root)
    XCTAssertFalse(try isRendered("Mon20", in: root))

    // Page 2, the way Back from machine 20's detail page lands there.
    navigation.dexDetailCollectionID = try XCTUnwrap(store.dexSpecies.first { $0.id == hg(20) }).collectionID
    try await press(store.l.back, in: root)
    try await waitForText("Mon20", in: root)

    navigation.hangarBuiltOnly = true
    try await waitForText("Oldest", in: root)
    XCTAssertTrue(try isRendered("Mon20", in: root), "both built machines share the only page")

    navigation.hangarBuiltOnly = false
    try await waitUntilGone("Mon20", in: root)   // page 1 again, like any other filter change
    XCTAssertTrue(try isRendered("Oldest", in: root))
}

/// The pick names every machine, so an unbuilt one (Mon16) reads; machine 20 stays on page 2.
func testPreorderPickListsTheWholeCatalogWhileBuiltOnlyIsOn() async throws {
    let store = try makeStore(built: [1, 20])
    let navigation = PopoverNavigation()
    navigation.hangarBuiltOnly = true
    navigation.openPreorderPick()
    let root = host(store, navigation)
    try await waitForText("Mon16", in: root)
    XCTAssertFalse(try isRendered("Mon20", in: root))
}

/// The toggle is an icon: it is told apart by the room it takes from the search field (28 + 4 spacing).
func testBuiltOnlyToggleShowsOnlyOnTheHangarGrid() async throws {
    let store = try makeStore()
    let navigation = PopoverNavigation()
    navigation.tab = .collection
    let root = host(store, navigation)
    try await waitForText("Oldest", in: root)
    let grid = try searchFieldWidth(in: root)

    // Every step changes the width, so each wait is a real sync with the new screen.
    navigation.openPreorderPick()
    try await waitForSearchFieldWidth(grid + 32, in: root)       // pre-order pick: hidden
    navigation.openRepresentativeDex()
    try await waitForSearchFieldWidth(grid, in: root)            // second-pet pick: shown
    navigation.showingCollectionLog = true
    try await waitForSearchFieldWidth(grid + 32, in: root)       // build log: hidden
}

func testPressingBuiltOnlyTogglesTheFilter() async throws {
    try skipSyntheticClicksOnGitHub()
    let store = try makeStore(built: [1, 20])
    let navigation = PopoverNavigation()
    navigation.tab = .collection
    let root = host(store, navigation)
    try await waitForText("Oldest", in: root)

    try press(try builtOnlyToggle(in: root), in: root)
    try await waitForText("Mon20", in: root)
    XCTAssertTrue(navigation.hangarBuiltOnly)

    try press(try builtOnlyToggle(in: root), in: root)
    try await waitUntilGone("Mon20", in: root)
    XCTAssertFalse(navigation.hangarBuiltOnly)
}

/// Harbor has only an unbuilt machine: with the toggle on, choosing it leaves nothing to show.
func testResetFiltersTurnsBuiltOnlyOff() async throws {
    try skipSyntheticClicksOnGitHub()
    let store = try makeSeriesStore(built: [1])
    let navigation = PopoverNavigation()
    navigation.tab = .collection
    navigation.hangarBuiltOnly = true
    let root = host(store, navigation)
    try await waitForText("Maple", exactly: true, in: root)
    guard try await openSeriesList(store, in: root) else { return }
    guard try await pressUntil("Harbor", showing: [store.l.noSearchResults], hiding: ["Maple", store.l.back],
                               in: root) else { return }

    guard try await pressUntil(store.l.clearFilters, showing: ["Maple"], hiding: [store.l.noSearchResults],
                               in: root) else { return }
    XCTAssertFalse(navigation.hangarBuiltOnly)
}
```

Helpers, next to `seriesClearButton`:

- `searchFieldWidth(in:) throws -> CGFloat`: the width of the first `NSTextField` among `descendants(root)` (the search field is the only AppKit text field on the screen).
- `waitForSearchFieldWidth(_ expected: CGFloat, in:) async throws`: polls every 50 ms for 5 s until the width is within 0.5 of `expected`, else `XCTFail` naming both widths.
- `builtOnlyToggle(in:) throws -> Word?`: a `Word` with no candidates whose `box` is the toggle's centre, normalized and y-up. The centre is on the midline of the sort menu (the first `NSPopUpButton`) and 50 pt left of its leading edge: 4 spacing + 28 전용기만 + 4 spacing + half of its own 28. It is nil when `hitTest` at that point lands in an `NSTextField` or `NSText` (the tests unwrap it with a message): without the toggle the search field is there, and a synthetic mouse-down on a text field can block in its tracking loop.

- [ ] **Step 3: Run them to see them fail**

Run: `swift test --filter DexBackNavigationTests 2>&1 | tail -40`
Expected: four of the new tests fail (`Oldest` never joins `Mon20`, width never `+32`, no toggle at its spot, the "no results" screen never shows). `testPreorderPickListsTheWholeCatalogWhileBuiltOnlyIsOn` passes already: it guards the pick, and Step 7 proves it can fail. Every existing test in the class passes. If `searchFieldWidth` finds no `NSTextField`, stop and report it: the helper's premise is wrong.

- [ ] **Step 4: Wire the grid**

`DexGridView` gets `let builtOnly: Bool` and passes `includeUnbuilt: !builtOnly` in the non-pick branch only. `.onChange(of: builtOnly) { page = 0; selectedID = nil }` joins the other filter resets. `CollectionView.body` passes `builtOnly: nav.hangarBuiltOnly`.

- [ ] **Step 5: Draw the toggle and reset it**

In `filterToolbar`, before the 전용기만 button and only while `!navigation.showingCollectionLog && !navigation.pickingPreorder`: a `.plain` button that flips `navigation.hangarBuiltOnly` inside the same `withAnimation(.easeInOut(duration: 0.15))`. It copies the 전용기만 button's metrics (13 pt symbol in a 16×16 frame, 6/4 padding, 6 pt corner, 0.5 pt border). Symbol `checkmark.circle` off, `checkmark.circle.fill` on; on-state colours are the sort menu's active ones (`Color.accentColor`, fill `0.12`, border `0.5`). `.help` and `.accessibilityLabel` are `store.l.filterBuiltOnly`. `resetFilters()` also sets `navigation.hangarBuiltOnly = false`. The toolbar's `HStack` spacing goes from 6 to 4 (decided during execution): at 6 the narrower search field clipped the English placeholder's ellipsis.

- [ ] **Step 6: Run the tests**

Run: `swift test --filter DexBackNavigationTests 2>&1 | tail -40`
Expected: all pass. For the click test, save a render (`PTB_SNAPSHOT_SCREENSHOT_DIR=<scratch dir>`, `saveSeriesRender`) once and confirm the 50 pt offset lands on the toggle; keep the render for the PR.

- [ ] **Step 7: Inject each defect once, see the test fail, restore**

| Defect | Test that must fail |
|---|---|
| `includeUnbuilt: true` regardless of `builtOnly` | `testBuiltOnlyGathersBuiltMachinesAndStartsOnTheFirstPage` |
| drop `.onChange(of: builtOnly)` | same test, at `waitUntilGone("Mon20")` |
| pick branch filters to built cells when `builtOnly` | `testPreorderPickListsTheWholeCatalogWhileBuiltOnlyIsOn` |
| draw the toggle unconditionally | `testBuiltOnlyToggleShowsOnlyOnTheHangarGrid` |
| `resetFilters()` leaves the flag | `testResetFiltersTurnsBuiltOnlyOff` |

- [ ] **Step 8: Full gate and region coverage**

Run: `./scripts/test-gate.sh 2>&1 | tail -25`
Expected: every test passes and the coverage threshold holds. Then `xcrun llvm-cov show <bin> -instr-profile=<profdata> Sources/PokeTokenBar/UI/CompanionView.swift --show-regions` and read the changed lines: no `^0` on the toggle's condition, its action, the `onChange`, or the `resetFilters` line. `git status` shows only this plan's files.

- [ ] **Step 9: Commit**

```bash
git add Sources/PokeTokenBar/UI/CompanionView.swift Tests/PokeTokenBarTests/DexBackNavigationTests.swift
git commit -m "feat(hangar): add a toggle that shows built machines only"
```
