import CoreGraphics
import XCTest
@testable import PaneKit

final class CameraAutoHideTests: XCTestCase {
    func testNearIncludesASmallMargin() {
        let center = CGPoint(x: 100, y: 100)
        XCTAssertTrue(CameraAutoHide.isNear(CGPoint(x: 100, y: 100), center: center, radius: 50))
        XCTAssertTrue(CameraAutoHide.isNear(CGPoint(x: 150, y: 100), center: center, radius: 50), "on the edge")
        XCTAssertTrue(CameraAutoHide.isNear(CGPoint(x: 155, y: 100), center: center, radius: 50), "inside the margin")
        XCTAssertFalse(CameraAutoHide.isNear(CGPoint(x: 157, y: 100), center: center, radius: 50), "past the margin")
        // The corner of the square around the circle is outside the circle.
        XCTAssertFalse(CameraAutoHide.isNear(CGPoint(x: 145, y: 145), center: center, radius: 50))
        XCTAssertFalse(CameraAutoHide.isNear(center, center: center, radius: 0))
    }

    /// Runs the hider at 30 frames a second with the pointer over the camera between
    /// `near` (seconds), returning each frame's time and opacity.
    private func run(near: ClosedRange<Double>?, until end: Double, fps: Double = 30) -> [(time: Double, opacity: Double)] {
        var hider = CameraAutoHide()
        var frames: [(time: Double, opacity: Double)] = []
        var frame = 0
        while Double(frame) / fps <= end + 1e-9 {
            let time = 100 + Double(frame) / fps // any clock: only differences count
            let isNear = near.map { $0.contains(Double(frame) / fps) } ?? false
            frames.append((Double(frame) / fps, hider.opacity(pointerNear: isNear, at: time)))
            frame += 1
        }
        return frames
    }

    private func opacity(_ frames: [(time: Double, opacity: Double)], at time: Double) -> Double {
        frames.min { abs($0.time - time) < abs($1.time - time) }!.opacity
    }

    func testStaysUpWhenThePointerIsAway() {
        XCTAssertTrue(run(near: nil, until: 3).allSatisfy { $0.opacity == 1 })
    }

    func testFadesOutQuicklyAndBackAfterAHold() {
        // Over the camera from 1 s to 2 s.
        let frames = run(near: 1...2, until: 4)
        XCTAssertEqual(opacity(frames, at: 1), 1, "the fade starts from the first frame over it")
        let halfway = opacity(frames, at: 1.1)
        XCTAssertGreaterThan(halfway, 0.2)
        XCTAssertLessThan(halfway, 0.8)
        XCTAssertEqual(opacity(frames, at: 1 + CameraAutoHide.fadeOut + 0.01), 0, "gone after the fade out")
        XCTAssertEqual(opacity(frames, at: 1.8), 0)
        // Left at 2 s: hidden through the hold, then back over the fade in.
        XCTAssertEqual(opacity(frames, at: 2 + CameraAutoHide.hold - 0.05), 0, "held")
        let rising = opacity(frames, at: 2 + CameraAutoHide.hold + CameraAutoHide.fadeIn / 2)
        XCTAssertGreaterThan(rising, 0.2)
        XCTAssertLessThan(rising, 0.8)
        XCTAssertEqual(opacity(frames, at: 2 + CameraAutoHide.hold + CameraAutoHide.fadeIn + 0.05), 1)
    }

    func testSkimmingTheEdgeDoesNotFlicker() {
        // Over it for a frame every 0.3 s (less than the hold): stays hidden throughout.
        var hider = CameraAutoHide()
        var values: [Double] = []
        for frame in 0..<90 {
            let time = Double(frame) / 30
            let isNear = frame % 9 == 0
            values.append(hider.opacity(pointerNear: isNear, at: time))
        }
        XCTAssertTrue(values[10...].allSatisfy { $0 == 0 }, "\(values)")
    }

    func testOpacityComesFromFrameTimesNotFrameCount() {
        // The same movement at 30 and 60 frames a second fades the same.
        let slow = run(near: 1...2, until: 3.5, fps: 30)
        let fast = run(near: 1...2, until: 3.5, fps: 60)
        for time in stride(from: 0.0, through: 3.4, by: 0.1) {
            XCTAssertEqual(opacity(slow, at: time), opacity(fast, at: time), accuracy: 0.001, "at \(time)")
        }
    }

    func testALongGapJumpsStraightToTheTarget() {
        // A pause in recording: no frames for a while.
        var hider = CameraAutoHide()
        XCTAssertEqual(hider.opacity(pointerNear: true, at: 0), 1)
        XCTAssertEqual(hider.opacity(pointerNear: true, at: 5), 0)
        XCTAssertEqual(hider.opacity(pointerNear: false, at: 10), 1)
    }

    func testHiddenSpansFromFrames() {
        let frames = run(near: 1...2, until: 4)
        let spans = CameraAutoHide.hiddenSpans(frames: frames)
        XCTAssertEqual(spans.count, 1)
        let span = try! XCTUnwrap(spans.first)
        XCTAssertEqual(span.start, 1 + CameraAutoHide.fadeOut / 2, accuracy: 0.04)
        XCTAssertEqual(span.end, 2 + CameraAutoHide.hold + CameraAutoHide.fadeIn / 2, accuracy: 0.04)

        XCTAssertTrue(spans.contains(time: 1.5))
        XCTAssertFalse(spans.contains(time: 0.5))
        XCTAssertTrue(spans.covers(from: 1.3, to: 2.2))
        XCTAssertFalse(spans.covers(from: 0.5, to: 1.5))

        // Still hidden at the end: the span runs to the last frame.
        let open = CameraAutoHide.hiddenSpans(frames: [(0, 1), (1, 0.2), (2, 0)])
        XCTAssertEqual(open, [CameraHiddenSpan(start: 1, end: 2)])
        XCTAssertEqual(CameraAutoHide.hiddenSpans(frames: []), [])
    }

    // MARK: - Saved with the pointer

    private let circle = CGRect(x: 0.8, y: 0.05, width: 0.15, height: 0.27)

    func testTrackUncoversTheCircleWhileHidden() {
        let track = PointerTrack(samples: [], clicks: [], pointSize: 0.001, cameraCircle: circle,
                                 cameraHidden: [CameraHiddenSpan(start: 2, end: 3)])
        XCTAssertEqual(track.cameraCircle(at: 1), circle)
        XCTAssertNil(track.cameraCircle(at: 2.5))
        XCTAssertEqual(track.cameraCircle(at: 3), circle)
    }

    func testOldTracksWithoutHiddenSpansStillLoad() throws {
        // A track as saved before Pane could hide the camera.
        let old = """
        {"samples":[{"t":0,"x":0.5,"y":0.5,"h":false}],"clicks":[],"pointSize":0.001,
         "cameraCircle":[[0.8,0.05],[0.15,0.27]]}
        """
        let track = try JSONDecoder().decode(PointerTrack.self, from: Data(old.utf8))
        XCTAssertNil(track.cameraHidden)
        XCTAssertEqual(track.cameraCircle(at: 1), track.cameraCircle)
        XCTAssertNotNil(track.cameraCircle)

        let keys = try JSONDecoder().decode(ShortcutTrack.self, from: Data(#"{"presses":[]}"#.utf8))
        XCTAssertNil(keys.cameraHidden)
    }

    func testHiddenSpansSaveWithTheVideoFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hidden-\(UUID()).mp4")
        try Data("not really a video".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let track = PointerTrack(samples: [.init(time: 0, x: 0.5, y: 0.5, isHand: false)], clicks: [],
                                 pointSize: 0.001, cameraCircle: circle,
                                 cameraHidden: [CameraHiddenSpan(start: 1, end: 2.5)])
        try track.save(to: url)
        XCTAssertEqual(PointerTrack.load(from: url), track)

        let keys = ShortcutTrack(presses: [], cameraCircle: circle, cameraHidden: [CameraHiddenSpan(start: 1, end: 2)])
        try keys.save(to: url)
        XCTAssertEqual(ShortcutTrack.load(from: url), keys)
    }

    func testNonsenseHiddenSpansAreRejected() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hidden-\(UUID()).mp4")
        try Data("not really a video".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let track = PointerTrack(samples: [], clicks: [], pointSize: 0.001, cameraCircle: circle,
                                 cameraHidden: [CameraHiddenSpan(start: 3, end: .infinity)])
        try? track.save(to: url)
        XCTAssertNil(PointerTrack.load(from: url))
    }

    // MARK: - Effects use the uncovered circle

    func testClickRingsShowInTheCircleWhileTheCameraWasHidden() throws {
        let inside = CGPoint(x: circle.midX, y: circle.midY)
        let clicks: [PointerTrack.Click] = [
            .init(time: 1, x: inside.x, y: inside.y, button: .left, isHand: false, duration: 0.1),
            .init(time: 3, x: inside.x, y: inside.y, button: .left, isHand: false, duration: 0.1),
        ]
        let track = PointerTrack(samples: [.init(time: 0, x: inside.x, y: inside.y, isHand: false),
                                           .init(time: 5, x: inside.x, y: inside.y, isHand: false)],
                                 clicks: clicks, pointSize: 1.0 / 900, cameraCircle: circle,
                                 cameraHidden: [CameraHiddenSpan(start: 2.5, end: 4)])
        var style = PointerEffectStyle()
        style.highlight = false
        let renderer = try XCTUnwrap(PointerRenderer(track: track, style: style, videoSize: CGSize(width: 1600, height: 900)))
        XCTAssertFalse(renderer.isActive(at: 1.1), "behind the camera")
        XCTAssertTrue(renderer.isActive(at: 3.1), "the camera was hidden")
    }

    func testBadgesAndCaptionsMayUseTheCornerWhileTheCameraWasHidden() throws {
        let canvas = CGSize(width: 1280, height: 720)
        // A circle right where the pill and caption would go.
        let middle = CGRect(x: 0.42, y: 0.03, width: 0.16, height: 0.28)
        let press = ShortcutTrack.Press(time: 1, shortcut: KeyShortcut(modifiers: [.command], key: "C"))
        let size = CGSize(width: 200, height: 60)

        let shown = try XCTUnwrap(ShortcutBadgeRenderer(
            track: ShortcutTrack(presses: [press], cameraCircle: middle), videoSize: canvas))
        let centered = shown.placement(size: size, in: canvas, cameraShown: false)
        XCTAssertNotEqual(shown.placement(size: size, in: canvas), centered, "moves clear of the camera")
        XCTAssertEqual(centered.midX, 640, accuracy: 1)

        let captions = Captions(cues: [Caption(start: 1, end: 2, text: "Hello")], language: "en")
        let renderer = try XCTUnwrap(CaptionRenderer(captions: captions, videoSize: canvas, cameraCircle: middle,
                                                     cameraHidden: [CameraHiddenSpan(start: 0.5, end: 2.5)]))
        let box = CGSize(width: 300, height: 60)
        XCTAssertNotEqual(renderer.place(box), renderer.place(box, cameraShown: false))
    }
}
