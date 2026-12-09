import AppKit
import Vision
import XCTest

/// The lines of text `host` draws, Vision's best reading of each.
///
/// Read a SwiftUI control from what it draws, not from the AppKit view behind it: that view is the
/// SDK's choice. Built with the macOS 27 SDK, `Picker(.menu)` has no `NSPopUpButton`, so tests that
/// counted pop-up buttons found none on a page that showed its picker. Vision may join neighbouring
/// labels into one line, so match with `contains`. Mount `host` in a `FixedScaleWindow`: Vision
/// misreads a 1x render.
@MainActor
func renderedLines(in host: NSView) throws -> [String] {
    host.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US"]
    try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([request])
    return request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
}
