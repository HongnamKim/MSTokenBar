import AppKit
import SwiftUI
import Vision
import XCTest
@testable import PokeTokenBar

private struct OfflineProvider: PokeProviding {
    func line(baseSpeciesID: Int) async throws -> EvoLine { throw URLError(.notConnectedToInternet) }
    func baseSpeciesIndex() async throws -> [BaseSpecies] { [] }
    func baseSpecies(id: Int) async throws -> BaseSpecies? { nil }
}

/// The detail page replaces the grid/log, so Back rebuilds them. These drive the real `CollectionView`
/// through that round trip and read the result off the rendered pixels.
@MainActor
final class DexBackNavigationTests: XCTestCase {
    private var window: NSWindow?

    override func tearDown() async throws {
        window?.close()
        window = nil
    }

    /// A one-grade (HG) machine catalog: one cell per machine, `names[id]` as its name in every language.
    /// `emptySeries` are series without any machine.
    private func catalog(_ names: [Int: String], series: [Int: String] = [:],
                         grades: [GunplaGrade] = [.hg], emptySeries: [String] = []) throws -> MachineCatalog {
        let seriesNames = Set(series.values).union(series.count < names.count ? ["Meadow"] : []).union(emptySeries)
        return try MachineCatalog(
            machines: names.keys.sorted().map { id in
                MachineRecord(id: id, modelNumber: "X\(id)", names: ["ko": names[id]!, "en": names[id]!, "ja": names[id]!],
                              series: series[id] ?? "Meadow", faction: "efsf", rarity: .common, grades: grades,
                              gradeSources: nil, variantOf: nil, sprites: nil)
            },
            series: seriesNames.sorted().enumerated().map { order, name in
                SeriesRecord(id: name, names: ["ko": name, "en": name, "ja": name], order: order)
            })
    }

    private func hg(_ machineID: Int) -> Int { GunplaID.encode(machineID: machineID, grade: .hg) }

    /// 20 machines = 2 grid pages: machines 1…16, then 17…20. `built` are the ones in the save; the rest
    /// of the catalog shows as silhouettes.
    private func makeStore(built: [Int] = Array(1...20)) throws -> CompanionStore {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dex-back-\(UUID()).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        // A word avoids the ambiguous digit in Mon1, which Vision reads as Mont/Monl. It is also what
        // tests look for to tell that the grid shows page 1: on CI a single trailing digit is a coin
        // toss (Mon5 read as Mons, Mon7 as Mon?), while two digits (Mon20) read reliably.
        let names = Dictionary(uniqueKeysWithValues: (1...20).map { ($0, $0 == 1 ? "Oldest" : "Mon\($0)") })
        var state = CompanionState()
        state.language = .en
        state.dex = built.map { id in
            DexEntry(id: "entry-\(id)", baseID: hg(id), finalID: hg(id), chainOrder: [hg(id)], rarity: .common,
                     caughtAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(id)),
                     names: [hg(id): ["en": names[id]!]])
        }
        try JSONEncoder().encode(state).write(to: file)
        return CompanionStore(provider: try catalog(names), fileURL: file)
    }

    private func host(_ store: CompanionStore, _ navigation: PopoverNavigation) -> NSView {
        let host = NSHostingView(rootView: CollectionView(store: store, navigation: navigation)
            .frame(width: PopoverMetrics.contentWidth, height: 520)
            .background(Color.white)
            .environment(\.colorScheme, .light))
        host.frame = NSRect(x: 0, y: 0, width: PopoverMetrics.contentWidth, height: 520)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: PopoverMetrics.contentWidth, height: 520),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.orderFront(nil)
        self.window = window
        return host
    }

    // MARK: Rendered text (the accessibility tree stays empty without an AX client)

    /// `candidates`: Vision's top readings. The pager's "2/2" still reads as "212", so tests check
    /// which species a page shows instead.
    private struct Word {
        let candidates: [String]
        let box: CGRect   // normalized, y-up
        let readings: [VNRecognizedText]

        /// Spaces are ignored: Vision splits and joins words inconsistently.
        func reads(_ text: String, exactly: Bool) -> Bool {
            let wanted = text.replacingOccurrences(of: " ", with: "")
            return candidates.contains {
                let candidate = $0.replacingOccurrences(of: " ", with: "")
                return exactly ? candidate == wanted : candidate.contains(wanted)
            }
        }

        /// Vision may combine neighboring labels into one observation. Click this label's glyphs,
        /// rather than the midpoint of that whole row (which can be a different control).
        func focused(on text: String) throws -> Word? {
            for reading in readings {
                guard let range = reading.string.range(of: text),
                      let rectangle = try reading.boundingBox(for: range) else { continue }
                return Word(candidates: candidates, box: rectangle.boundingBox, readings: readings)
            }
            return nil
        }
    }

    /// Reads the screen at a fixed 2x. The window's own scale is 1x on the display-less CI runner, where
    /// Vision misread the 11pt chip labels ("Harbor" as "Barbor" or "(arbor", "Willow" missed) and the
    /// test re-clicked a chip that had already toggled. Boxes are normalized, so clicks are unaffected.
    private func words(in host: NSView) throws -> [Word] { try words(on: render(host)) }

    private func render(_ host: NSView) throws -> NSBitmapImageRep {
        host.layoutSubtreeIfNeeded()
        let scale = 2.0
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * scale),
            pixelsHigh: Int(host.bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    private func words(on bitmap: NSBitmapImageRep) throws -> [Word] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([request])
        return request.results?.compactMap { observation in
            let readings = observation.topCandidates(10)
            return readings.isEmpty ? nil : Word(candidates: readings.map(\.string),
                                                 box: observation.boundingBox, readings: readings)
        } ?? []
    }

    /// Polls: SwiftUI renders a state change a run-loop turn or two later.
    @discardableResult
    private func waitForText(_ text: String, exactly: Bool = false, in host: NSView,
                             file: StaticString = #filePath, line: UInt = #line) async throws -> Word? {
        let deadline = ContinuousClock.now + .seconds(5)
        var seen: [Word] = []
        repeat {
            seen = try words(in: host)
            if let match = seen.first(where: { $0.reads(text, exactly: exactly) }) { return match }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        XCTFail("\(text) not rendered. Seen: \(seen.map(\.candidates))", file: file, line: line)
        return nil
    }

    /// Clicks the control under a rendered label. Back is a borderless button that AppKit backs with an
    /// untitled `NSButton`; a synthetic mouse-down there blocks in its tracking loop waiting for a
    /// queued mouse-up, so that one is pressed directly. Plain SwiftUI buttons take the events.
    private func press(_ word: Word, in host: NSView) throws {
        let y = host.isFlipped ? 1 - word.box.midY : word.box.midY   // Vision boxes are y-up
        let point = NSPoint(x: word.box.midX * host.bounds.width, y: y * host.bounds.height)
        var view = host.hitTest(host.convert(point, to: host.superview))
        while let current = view, !(current is NSButton) { view = current.superview }
        if let button = view as? NSButton {
            button.performClick(nil)
            return
        }
        let window = try XCTUnwrap(host.window)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: host.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
    }

    private func isRendered(_ text: String, exactly: Bool = false, in host: NSView) throws -> Bool {
        try words(in: host).contains { $0.reads(text, exactly: exactly) }
    }

    /// Polls like `waitForText`: a label that changes in place fades out over a few frames.
    private func waitUntilGone(_ text: String, in host: NSView,
                               file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while try isRendered(text, in: host) {
            guard ContinuousClock.now < deadline else {
                return XCTFail("\(text) is still rendered", file: file, line: line)
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Presses the control labeled `text` until the screen changes: `opens` appears, or `text` goes
    /// away. Right after a transition the view tree can still hit-test the previous screen (seen on
    /// CI), so a press that lands there is retried.
    private func press(_ text: String, exactly: Bool = false, opens: String? = nil, in host: NSView,
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<5 {
            let word = try await waitForText(text, exactly: exactly, in: host, file: file, line: line)
            try press(XCTUnwrap(word, file: file, line: line), in: host)
            let deadline = ContinuousClock.now + .seconds(1)
            repeat {
                try await Task.sleep(for: .milliseconds(50))
                let changed = try opens.map { try isRendered($0, in: host) }
                    ?? !isRendered(text, exactly: exactly, in: host)
                if changed { return }
            } while ContinuousClock.now < deadline
        }
        XCTFail("Pressing \(text) never changed the screen", file: file, line: line)
    }

    /// Opens machine 18 (page 2) the way Home's sprite does, then presses the detail page's Back.
    private func openPageTwoSpeciesAndGoBack(_ store: CompanionStore, _ navigation: PopoverNavigation,
                                             _ host: NSView) async throws {
        let species = try XCTUnwrap(store.dexSpecies.first { $0.id == hg(18) })
        navigation.dexDetailCollectionID = species.collectionID
        try await press(store.l.back, in: host)
    }

    // MARK: Hangar series list

    /// Presses `label` until the screen shows and hides the given texts. Uses the same complete rendered
    /// state before and after each attempt: once a press has landed the screen is a different one, and a
    /// blind second press at the same spot would hit whatever is there now.
    private func pressUntil(_ label: String, showing: [String], hiding: [String] = [],
                            in root: NSView, file: StaticString = #filePath,
                            line: UInt = #line) async throws -> Bool {
        func reached(_ seen: [Word]) -> Bool {
            showing.allSatisfy { text in seen.contains { $0.reads(text, exactly: false) } }
                && hiding.allSatisfy { text in !seen.contains { $0.reads(text, exactly: false) } }
        }
        var seen = try words(in: root)
        for attempt in 1...5 {
            if reached(seen) { return true }
            let target = try XCTUnwrap(try seen.compactMap { try $0.focused(on: label) }
                .max { $0.box.midY < $1.box.midY },
                "No glyph bounds for \(label). Seen: \(seen.map(\.candidates))", file: file, line: line)
            print("Series click \(attempt): candidates=\(target.candidates) glyphBox=\(target.box)")
            try press(target, in: root)
            let deadline = ContinuousClock.now + .seconds(1)
            repeat {
                try await Task.sleep(for: .milliseconds(50))
                seen = try words(in: root)
                if reached(seen) { return true }
            } while ContinuousClock.now < deadline
        }
        try saveSeriesRender(root, phase: "failed")
        XCTFail("Pressing \(label) did not show \(showing) / hide \(hiding). Seen: \(seen.map(\.candidates))",
                file: file, line: line)
        return false
    }

    /// CI already uploads this directory. Keep exact pixels alongside the click/OCR diagnostics.
    private func saveSeriesRender(_ root: NSView, phase: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["PTB_SNAPSHOT_SCREENSHOT_DIR"] else { return }
        let destination = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        root.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
        root.cacheDisplay(in: root.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: destination.appendingPathComponent("dex-series-\(phase).png"))
    }

    func testClickBoundsFocusOnTheRequestedTextInsideAMergedObservation() throws {
        let renderer = ImageRenderer(content: Text("Before Middle After")
            .font(.system(size: 24)).foregroundStyle(.black)
            .padding(16).background(Color.white))
        renderer.scale = 2
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: XCTUnwrap(renderer.cgImage)).perform([request])
        let observation = try XCTUnwrap(request.results?.first { result in
            result.topCandidates(10).contains { $0.string.contains("Before Middle After") }
        })
        let readings = observation.topCandidates(10)
        let merged = Word(candidates: readings.map(\.string), box: observation.boundingBox, readings: readings)
        let middle = try XCTUnwrap(try merged.focused(on: "Middle"))
        XCTAssertGreaterThan(middle.box.minX, merged.box.minX)
        XCTAssertLessThan(middle.box.maxX, merged.box.maxX)
    }

    /// The series row and the list's rows are plain SwiftUI buttons, pressed with synthetic mouse events.
    /// On the GitHub runner those were often not delivered to the series chips this list replaced (OCR
    /// read the chip at the right spot, yet five presses never selected it), and the new controls have
    /// not run there yet. Locally, and in `release.sh`'s test gate, these run every time. See the defect
    /// log (OCR scale entry).
    private func skipSyntheticClicksOnGitHub() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true",
                      "synthetic clicks are not delivered reliably on the GitHub macOS runner")
    }

    /// Maple is in Meadow and Willow in Harbor; Vacant is a series without machines. `built` are the
    /// machines in the save.
    private func makeSeriesStore(built: [Int] = [1, 2]) throws -> CompanionStore {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dex-series-\(UUID()).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        var state = CompanionState()
        state.language = .en
        state.dex = built.map { id in
            DexEntry(baseID: hg(id), finalID: hg(id), chainOrder: [hg(id)], rarity: .common, caughtAt: Date())
        }
        try JSONEncoder().encode(state).write(to: file)
        // Two grades with only HG owned keeps each series at 1/2, so no pixel completion medal sits next
        // to a series name (read as "8" at 1x). The medal is not what these tests check.
        return CompanionStore(provider: try catalog([1: "Maple", 2: "Willow"], series: [1: "Meadow", 2: "Harbor"],
                                                    grades: [.hg, .mg], emptySeries: ["Vacant"]),
                              fileURL: file)
    }

    /// Opens the series list from the grid: its rows replace the machines.
    private func openSeriesList(_ store: CompanionStore, in root: NSView, file: StaticString = #filePath,
                                line: UInt = #line) async throws -> Bool {
        try await pressUntil(store.l.hangarSeriesLabel, showing: [store.l.back, "Meadow"],
                             hiding: ["Maple", "Willow", "Mon"], in: root, file: file, line: line)
    }

    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    /// The series row's clear button. It is an icon, so Vision has no text to find: take the borderless
    /// button (AppKit-backed, like Back) on the line of the series name. Menus are pop-up buttons.
    private func seriesClearButton(in root: NSView) throws -> NSButton? {
        guard let name = try words(in: root).compactMap({ try $0.focused(on: "Harbor") }).first else { return nil }
        let y = (root.isFlipped ? 1 - name.box.midY : name.box.midY) * root.bounds.height
        return descendants(root).compactMap { $0 as? NSButton }.first { button in
            let frame = button.convert(button.bounds, to: root)
            return !(button is NSPopUpButton) && frame.minY <= y && y <= frame.maxY
        }
    }

    /// The filter toolbar's row as drawn. Its buttons are icons, so Vision has no text to find, and what
    /// backs a SwiftUI control in AppKit is the SDK's choice (on the macOS 15 runner the search field was
    /// not the first `NSTextField`). The 「모은 기체만」 toggle is drawn differently on and off, so it is
    /// read from these pixels instead: where they change with the flag, there is a toggle.
    private struct ToolbarRow {
        let rows: Range<Int>        // pixel rows of the 2x render, top-down
        let size: (width: Int, height: Int)   // the whole render, in pixels
        let pixels: [UInt8]         // RGBA

        /// The pixel columns where two captures of the same rows differ; nil when they match. A handful of
        /// stray pixels is not a control.
        func changedColumns(from other: ToolbarRow) -> ClosedRange<Int>? {
            var columns: [Int] = []
            for i in stride(from: 0, to: min(pixels.count, other.pixels.count), by: 4)
            where (0..<3).contains(where: { abs(Int(pixels[i + $0]) - Int(other.pixels[i + $0])) > 24 }) {
                columns.append((i / 4) % size.width)
            }
            guard columns.count > 40, let low = columns.min(), let high = columns.max() else { return nil }
            return low...high
        }

        /// The middle of `columns` on this row, as a point `press` takes.
        func word(at columns: ClosedRange<Int>) -> Word {
            let x = CGFloat(columns.lowerBound + columns.upperBound) / 2 / CGFloat(size.width)
            let y = 1 - CGFloat(rows.lowerBound + rows.upperBound) / 2 / CGFloat(size.height)   // y-up
            return Word(candidates: [], box: CGRect(x: x, y: y, width: 0, height: 0), readings: [])
        }
    }

    /// `rows` nil = find the row by the search placeholder; pass an earlier capture's rows to read the same
    /// rows of the same screen again.
    private func toolbarRow(in root: NSView, rows: Range<Int>? = nil) throws -> ToolbarRow {
        let bitmap = try render(root)
        let rows = try rows ?? {
            let placeholder = try XCTUnwrap(try words(on: bitmap).first { $0.reads("Search name", exactly: false) },
                                            "no search placeholder")
            // The buttons are taller than the text: 12px (6pt) more each way covers them.
            let top = Int((1 - placeholder.box.maxY) * CGFloat(bitmap.pixelsHigh)) - 12
            let bottom = Int((1 - placeholder.box.minY) * CGFloat(bitmap.pixelsHigh)) + 12
            return max(0, top)..<min(bitmap.pixelsHigh, bottom)
        }()
        let data = try XCTUnwrap(bitmap.bitmapData)
        var pixels: [UInt8] = []
        for row in rows {
            pixels.append(contentsOf: UnsafeBufferPointer(start: data + row * bitmap.bytesPerRow,
                                                          count: bitmap.pixelsWide * 4))
        }
        return ToolbarRow(rows: rows, size: (bitmap.pixelsWide, bitmap.pixelsHigh), pixels: pixels)
    }

    /// Polls until the toolbar row differs from `before`: SwiftUI renders a state change a turn or two later.
    private func waitForToolbarChange(from before: ToolbarRow, in root: NSView) async throws -> ClosedRange<Int>? {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            if let columns = try toolbarRow(in: root, rows: before.rows).changedColumns(from: before) { return columns }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        return nil
    }

    func testSeriesListRowFiltersTheGridAndAllClearsIt() async throws {
        try skipSyntheticClicksOnGitHub()
        let store = try makeSeriesStore()
        let navigation = PopoverNavigation()
        navigation.tab = .collection
        let root = host(store, navigation)
        try await waitForText("Maple", exactly: true, in: root)
        try await waitForText("Willow", exactly: true, in: root)
        try saveSeriesRender(root, phase: "before")

        guard try await openSeriesList(store, in: root) else { return }
        try saveSeriesRender(root, phase: "list")
        guard try await pressUntil("Harbor", showing: ["Willow"], hiding: ["Maple", store.l.back], in: root)
        else { return }
        // The series row now names the selection.
        try await waitForText("Harbor", in: root)
        try saveSeriesRender(root, phase: "harbor")

        guard try await openSeriesList(store, in: root) else { return }
        guard try await pressUntil(store.l.hangarSeriesAll, showing: ["Maple", "Willow"], hiding: [store.l.back],
                                   in: root) else { return }
        try await waitUntilGone("Harbor", in: root)   // the series row is back to All
        try saveSeriesRender(root, phase: "restored")
    }

    /// A series with nothing to show is listed but cannot be chosen.
    func testSeriesListRowWithoutMachinesIsInert() async throws {
        try skipSyntheticClicksOnGitHub()
        let store = try makeSeriesStore()
        let navigation = PopoverNavigation()
        navigation.tab = .collection
        let root = host(store, navigation)
        try await waitForText("Maple", exactly: true, in: root)
        guard try await openSeriesList(store, in: root) else { return }

        let vacant = try XCTUnwrap(try words(in: root).compactMap { try $0.focused(on: "Vacant") }.first)
        try press(vacant, in: root)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(try isRendered("Vacant", in: root), "the list is still open")
        XCTAssertTrue(try isRendered(store.l.back, in: root))

        // The same press on a series with machines does land, so the row above was disabled, not missed.
        guard try await pressUntil("Harbor", showing: ["Willow"], hiding: ["Maple", store.l.back], in: root)
        else { return }
    }

    func testSeriesClearButtonRemovesTheFilter() async throws {
        try skipSyntheticClicksOnGitHub()
        let store = try makeSeriesStore()
        let navigation = PopoverNavigation()
        navigation.tab = .collection
        let root = host(store, navigation)
        try await waitForText("Maple", exactly: true, in: root)
        XCTAssertNil(try seriesClearButton(in: root), "nothing to clear while every series shows")
        guard try await openSeriesList(store, in: root) else { return }
        guard try await pressUntil("Harbor", showing: ["Willow"], hiding: ["Maple", store.l.back], in: root)
        else { return }

        try XCTUnwrap(try seriesClearButton(in: root)).performClick(nil)

        try await waitForText("Maple", exactly: true, in: root)
        try await waitForText("Willow", exactly: true, in: root)
        try await waitUntilGone("Harbor", in: root)   // the series row is back to All
    }

    /// Back leaves the filter and the page alone; choosing a series starts on its first page.
    func testBackFromSeriesListKeepsThePageAndChoosingASeriesResetsIt() async throws {
        try skipSyntheticClicksOnGitHub()
        let store = try makeStore()
        let navigation = PopoverNavigation()
        navigation.tab = .collection
        let root = host(store, navigation)
        try await openPageTwoSpeciesAndGoBack(store, navigation, root)
        try await waitForText("Mon20", in: root)

        guard try await openSeriesList(store, in: root) else { return }
        try await press(store.l.back, in: root)
        try await waitForText("Mon20", in: root)

        guard try await openSeriesList(store, in: root) else { return }
        guard try await pressUntil("Meadow", showing: ["Oldest"], hiding: [store.l.back, "Mon20"], in: root)
        else { return }
    }

    /// Opened from Settings to pick the second pet: choosing a series must not leave that mode.
    func testChoosingASeriesKeepsDisplayPetPickMode() async throws {
        try skipSyntheticClicksOnGitHub()
        let store = try makeSeriesStore()
        let navigation = PopoverNavigation()
        navigation.openRepresentativeDex()
        let root = host(store, navigation)
        try await waitForText("Willow", exactly: true, in: root)
        guard try await openSeriesList(store, in: root) else { return }
        guard try await pressUntil("Harbor", showing: ["Willow"], hiding: ["Maple", store.l.back], in: root)
        else { return }
        XCTAssertTrue(navigation.pickingDisplayPet)

        // The cell still picks the machine instead of opening its detail page.
        let cell = try await waitForText("Willow", exactly: true, in: root)
        try press(try XCTUnwrap(cell), in: root)
        let deadline = ContinuousClock.now + .seconds(2)
        while !navigation.showSettings, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(navigation.showSettings, "picking returns to Settings")
        XCTAssertEqual(store.representativeDexSpecies?.id, hg(2))
        XCTAssertNil(navigation.dexDetailCollectionID)
    }

    // MARK: Hangar grid

    func testBackFromDetailReturnsToThePageOfThatSpecies() async throws {
        let store = try makeStore()
        let navigation = PopoverNavigation()
        navigation.tab = .collection
        let root = host(store, navigation)
        try await waitForText("Oldest", in: root)

        try await openPageTwoSpeciesAndGoBack(store, navigation, root)

        try await waitForText("Mon20", in: root)
        // Only the page comes back: the species is not selected, so the footer does not name it.
        let footer = try words(in: root).filter { $0.box.midY < 0.05 }   // y-up: the bottom strip
        XCTAssertFalse(footer.contains { $0.reads("Mon18", exactly: false) }, "Seen: \(footer.map(\.candidates))")
    }

    func testReturnPageIsUsedOnlyOnce() async throws {
        let store = try makeStore()
        let navigation = PopoverNavigation()
        navigation.tab = .collection
        let root = host(store, navigation)
        try await openPageTwoSpeciesAndGoBack(store, navigation, root)
        try await waitForText("Mon20", in: root)

        navigation.showingCollectionLog = true
        try await Task.sleep(for: .milliseconds(100))
        navigation.showingCollectionLog = false

        try await waitForText("Oldest", in: root)
    }

    /// Back to the log must not leave the grid's return page behind for the next segment switch.
    func testBackToTheLogLeavesTheGridOnItsFirstPage() async throws {
        let store = try makeStore()
        let navigation = PopoverNavigation()
        navigation.tab = .collection
        navigation.showingCollectionLog = true
        let root = host(store, navigation)
        try await openPageTwoSpeciesAndGoBack(store, navigation, root)
        try await waitForText("Mon20", in: root)   // the log's top row

        navigation.showingCollectionLog = false

        try await waitForText("Oldest", in: root)
    }

    // MARK: Hangar grid — 「모은 기체만」

    /// Built 1 and 20 of 20: silhouettes 2…16 fill page 1, so machine 20 is on page 2.
    func testBuiltOnlyGathersBuiltMachinesAndStartsOnTheFirstPage() async throws {
        let store = try makeStore(built: [1, 20])
        let navigation = PopoverNavigation()
        navigation.tab = .collection
        let root = host(store, navigation)
        try await waitForText("Oldest", in: root)
        XCTAssertFalse(try isRendered("Mon20", in: root))
        try saveSeriesRender(root, phase: "built-only-off")

        // Page 2, the way Back from machine 20's detail page lands there.
        navigation.dexDetailCollectionID = try XCTUnwrap(store.dexSpecies.first { $0.id == hg(20) }).collectionID
        try await press(store.l.back, in: root)
        try await waitForText("Mon20", in: root)

        navigation.hangarBuiltOnly = true
        try await waitForText("Oldest", in: root)
        XCTAssertTrue(try isRendered("Mon20", in: root), "both built machines share the only page")
        try saveSeriesRender(root, phase: "built-only-on")

        navigation.hangarBuiltOnly = false
        try await waitUntilGone("Mon20", in: root)   // page 1 again, like any other filter change
        XCTAssertTrue(try isRendered("Oldest", in: root))
    }

    /// The pick names every machine, so unbuilt ones read. Any of several names will do: the CI runner
    /// misreads single names (Mon16 as Mon18).
    func testPreorderPickListsTheWholeCatalogWhileBuiltOnlyIsOn() async throws {
        let store = try makeStore(built: [1, 20])
        let navigation = PopoverNavigation()
        navigation.hangarBuiltOnly = true
        navigation.openPreorderPick()
        let root = host(store, navigation)
        let unbuilt = (10...15).map { "Mon\($0)" }
        let deadline = ContinuousClock.now + .seconds(5)
        var seen: [Word] = []
        repeat {
            seen = try words(in: root)
            if seen.contains(where: { word in unbuilt.contains { word.reads($0, exactly: false) } }) { return }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        XCTFail("no unbuilt machine is listed. Seen: \(seen.map(\.candidates))")
    }

    /// The toggle is drawn differently on and off, so a screen's toolbar row differs between the flag's two
    /// values exactly when the toggle is on that screen. Each capture enters its screen from the grid and
    /// waits for the screen's own text, so it never reads a frame from before the flag changed.
    func testBuiltOnlyToggleShowsOnlyOnTheHangarGrid() async throws {
        let store = try makeStore()
        let navigation = PopoverNavigation()
        navigation.tab = .collection
        let root = host(store, navigation)
        try await waitForText("Oldest", in: root)

        let screens: [(marker: String, enter: () -> Void, leave: () -> Void)] = [
            ("total", { navigation.showingCollectionLog = true }, { navigation.showingCollectionLog = false }),
            ("Pick a Mobile Suit", { navigation.openPreorderPick() }, { navigation.pickingPreorder = false }),
            ("Pick a suit to float", { navigation.openRepresentativeDex() }, { navigation.pickingDisplayPet = false }),
        ]
        func capture(rows: [Range<Int>?]) async throws -> [ToolbarRow] {
            var captured: [ToolbarRow] = []
            for (screen, rows) in zip(screens, rows) {
                screen.enter()
                try await waitForText(screen.marker, in: root)
                captured.append(try toolbarRow(in: root, rows: rows))
                screen.leave()
                try await waitUntilGone(screen.marker, in: root)
            }
            return captured
        }

        let grid = try toolbarRow(in: root)
        let off = try await capture(rows: screens.map { _ in nil })
        navigation.hangarBuiltOnly = true
        let onGrid = try await waitForToolbarChange(from: grid, in: root)
        XCTAssertNotNil(onGrid, "hangar grid: the toggle is drawn")
        let on = try await capture(rows: off.map(\.rows))

        XCTAssertNil(on[0].changedColumns(from: off[0]), "build log: no toggle")
        XCTAssertNil(on[1].changedColumns(from: off[1]), "pre-order pick: no toggle")
        XCTAssertNotNil(on[2].changedColumns(from: off[2]), "second-pet pick: the toggle is drawn")
    }

    func testPressingBuiltOnlyTogglesTheFilter() async throws {
        try skipSyntheticClicksOnGitHub()
        let store = try makeStore(built: [1, 20])
        let navigation = PopoverNavigation()
        navigation.tab = .collection
        let root = host(store, navigation)
        try await waitForText("Oldest", in: root)

        // Where the toolbar row changes when the flag flips is where the toggle is.
        let row = try toolbarRow(in: root)
        navigation.hangarBuiltOnly = true
        let columns = try await waitForToolbarChange(from: row, in: root)
        let toggle = row.word(at: try XCTUnwrap(columns, "no toggle"))
        navigation.hangarBuiltOnly = false
        try await waitUntilGone("Mon20", in: root)

        try press(toggle, in: root)
        try await waitForText("Mon20", in: root)
        XCTAssertTrue(navigation.hangarBuiltOnly)

        try press(toggle, in: root)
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

    // MARK: Catch log

    /// Oldest is the first catch, so it is the log's last row — off screen until scrolled to.
    func testBackFromDetailReturnsTheLogToWhereItWas() async throws {
        let store = try makeStore()
        let navigation = PopoverNavigation()
        navigation.tab = .collection
        navigation.showingCollectionLog = true
        let root = host(store, navigation)
        try await waitForText("Mon20", in: root)
        let log = try XCTUnwrap(descendants(root).compactMap { $0 as? NSScrollView }
            .max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
        // LazyVStack grows the document as rows are realized, so keep scrolling to the end.
        var row: Word?
        for _ in 0..<20 where row == nil {
            let clip = log.contentView
            let bottom = (log.documentView?.frame.height ?? 0) - clip.bounds.height
            clip.scroll(to: NSPoint(x: 0, y: clip.isFlipped ? bottom : 0))
            log.reflectScrolledClipView(clip)
            try await Task.sleep(for: .milliseconds(100))
            row = try words(in: root).first { $0.reads("Oldest", exactly: true) }
        }
        XCTAssertNotNil(row, "scrolling never reached Oldest")
        try await press("Oldest", exactly: true, opens: store.l.back, in: root)
        try await press(store.l.back, in: root)

        try await waitForText("Oldest", exactly: true, in: root)

        // Like the grid's page, the position does not survive a segment switch.
        navigation.showingCollectionLog = false
        try await Task.sleep(for: .milliseconds(100))
        navigation.showingCollectionLog = true
        try await waitForText("Mon20", in: root)
    }
}
