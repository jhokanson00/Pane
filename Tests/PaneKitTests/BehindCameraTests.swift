import CoreGraphics
import XCTest
@testable import PaneKit

/// Which of the screen clip's findings Send to Final Cut adds: text the camera hid.
final class BehindCameraTests: XCTestCase {
    /// The camera circle in the bottom-right corner.
    private let camera = CGRect(x: 0.75, y: 0.05, width: 0.2, height: 0.35)

    private func finding(_ text: String, _ rect: CGRect, from start: Double = 0, to end: Double = 10,
                         kind: SensitiveKind = .email) -> Finding {
        Finding(kind: kind, text: text, samples: [BoxSample(time: start, rect: rect), BoxSample(time: end, rect: rect)],
                start: start, end: end)
    }

    func testTextBehindTheCameraIsAdded() {
        let hidden = finding("me@example.com", CGRect(x: 0.8, y: 0.1, width: 0.1, height: 0.02))
        let added = Finding.behindCamera([hidden], camera: camera, existing: [])
        XCTAssertEqual(added.map(\.id), [hidden.id])
    }

    func testTextPartlyBehindTheCameraIsAdded() {
        let partly = finding("me@example.com", CGRect(x: 0.7, y: 0.1, width: 0.1, height: 0.02))
        XCTAssertEqual(Finding.behindCamera([partly], camera: camera, existing: []).count, 1)
    }

    func testTextAwayFromTheCameraIsLeftToTheRecordingsScan() {
        let elsewhere = finding("me@example.com", CGRect(x: 0.1, y: 0.8, width: 0.1, height: 0.02))
        XCTAssertTrue(Finding.behindCamera([elsewhere], camera: camera, existing: []).isEmpty)
    }

    func testTextThatScrollsBehindTheCameraIsAdded() {
        // Starts in the open, then scrolls down behind the camera.
        let moving = Finding(kind: .phone, text: "555-0100", samples: [
            BoxSample(time: 0, rect: CGRect(x: 0.8, y: 0.6, width: 0.1, height: 0.02)),
            BoxSample(time: 2, rect: CGRect(x: 0.8, y: 0.2, width: 0.1, height: 0.02)),
        ], start: 0, end: 2)
        // The recording's scan saw it only while it was in the open.
        let seen = finding("555-0100", CGRect(x: 0.8, y: 0.6, width: 0.1, height: 0.02), from: 0, to: 0.5, kind: .phone)
        XCTAssertEqual(Finding.behindCamera([moving], camera: camera, existing: [seen]).count, 1)
    }

    func testTextTheRecordingAlreadyBlursThereIsntAddedTwice() {
        let rect = CGRect(x: 0.72, y: 0.1, width: 0.1, height: 0.02)
        let screen = finding("me@example.com", rect)
        let already = finding("ME@example.com", rect.offsetBy(dx: 0.002, dy: 0))
        XCTAssertTrue(Finding.behindCamera([screen], camera: camera, existing: [already]).isEmpty)
    }

    func testABlurTurnedOffStaysOff() {
        let rect = CGRect(x: 0.72, y: 0.1, width: 0.1, height: 0.02)
        var off = finding("me@example.com", rect)
        off.isEnabled = false
        XCTAssertTrue(Finding.behindCamera([finding("me@example.com", rect)], camera: camera, existing: [off]).isEmpty)
    }

    func testTheSameTextElsewhereDoesntCountAsCovered() {
        // The same email shows twice: the recording's scan found the one in the open only.
        let open = finding("me@example.com", CGRect(x: 0.1, y: 0.8, width: 0.1, height: 0.02))
        let hidden = finding("me@example.com", CGRect(x: 0.8, y: 0.1, width: 0.1, height: 0.02))
        let added = Finding.behindCamera([open, hidden], camera: camera, existing: [open])
        XCTAssertEqual(added.map(\.id), [hidden.id])
    }

    func testOtherTextOverTheSameSpotDoesntCountAsCovered() {
        // The recording's scan read only the part showing beside the camera, as other text.
        let rect = CGRect(x: 0.7, y: 0.1, width: 0.1, height: 0.02)
        let part = finding("le.com", rect)
        XCTAssertEqual(Finding.behindCamera([finding("me@example.com", rect)], camera: camera, existing: [part]).count, 1)
    }

    func testWithoutTheCameraAnythingNotCoveredIsAdded() {
        let open = finding("me@example.com", CGRect(x: 0.1, y: 0.8, width: 0.1, height: 0.02))
        let other = finding("you@example.com", CGRect(x: 0.1, y: 0.5, width: 0.1, height: 0.02))
        let added = Finding.behindCamera([open, other], camera: nil, existing: [open])
        XCTAssertEqual(added.map(\.id), [other.id])
    }
}
