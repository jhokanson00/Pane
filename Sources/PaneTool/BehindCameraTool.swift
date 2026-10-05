import CoreImage
import Foundation
import PaneKit

/// `pane-tool behind-camera`: what Send to Final Cut adds to the screen clip, the text
/// the camera hid from the scan.
///
/// With `--pretend x y w h` (normalized, bottom-left origin) it needs only a screen clip:
/// it covers that area with a solid patch, as a stand-in for the camera, scans the
/// covered copy as the recording, and checks what the screen clip has behind the patch.
enum BehindCameraTool {
    static func run(_ args: [String]) async throws {
        let usage = "usage: pane-tool behind-camera <video> [screen.mp4] | behind-camera --pretend x y w h <screen.mp4>"
        if args.count == 7, args[1] == "--pretend" {
            let numbers = args[2...5].compactMap(Double.init)
            guard numbers.count == 4 else { fail(usage) }
            let camera = CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
            let screen = URL(fileURLWithPath: args[6])
            let covered = FileManager.default.temporaryDirectory.appendingPathComponent("pane-pretend-camera.mp4")
            try await RedactionExporter.export(source: screen, to: covered, findings: [], effects: [Patch(rect: camera)])
            print("Covered \(describe(camera)) in \(covered.path)")
            let existing = try await RecordingScanner.scan(url: covered, options: .init()).findings
            print("\(existing.count) blurs from scanning the covered copy")
            try await report(screen: screen, camera: camera, existing: existing)
            return
        }

        guard args.count == 2 || args.count == 3 else { fail(usage) }
        let url = URL(fileURLWithPath: args[1])
        let screen = args.count == 3 ? URL(fileURLWithPath: args[2])
            : url.deletingLastPathComponent().appendingPathComponent(VideoLibrary.clipsFolderName)
                .appendingPathComponent("Screen.mp4")
        guard FileManager.default.fileExists(atPath: screen.path) else { fail("No screen clip at \(screen.path)") }
        let camera = PointerTrack.load(from: url)?.cameraCircle ?? ShortcutTrack.load(from: url)?.cameraCircle
        print("Camera circle: " + (camera.map(describe)
            ?? "not saved, so anything the recording's blurs don't cover counts"))
        // The blurs Review has for the recording, or a fresh scan if it has none.
        let existing: [Finding]
        if let saved = Finding.load(from: url) {
            existing = saved
            print("\(saved.count) blurs saved with the recording")
        } else {
            existing = try await RecordingScanner.scan(url: url, options: .init()).findings
            print("\(existing.count) blurs from scanning the recording")
        }
        try await report(screen: screen, camera: camera, existing: existing)
    }

    private static func report(screen: URL, camera: CGRect?, existing: [Finding]) async throws {
        let screenFindings = try await RecordingScanner.scan(url: screen, options: .init()).findings
        let behind = Finding.behindCamera(screenFindings, camera: camera, existing: [])
        let added = Finding.behindCamera(screenFindings, camera: camera, existing: existing)
        print("\(screenFindings.count) found in the screen clip, \(behind.count) behind the camera; "
              + "\(added.count) not already blurred, added for Final Cut:")
        for finding in added {
            print("  \(finding.kind.rawValue) \(formatTime(finding.start))–\(formatTime(finding.end))  "
                  + "\"\(finding.maskedText)\"  first box \(describe(finding.samples.first!.rect))")
        }
    }

    private static func describe(_ rect: CGRect) -> String {
        String(format: "x=%.3f y=%.3f w=%.3f h=%.3f", rect.minX, rect.minY, rect.width, rect.height)
    }

    /// A solid gray patch where the camera would be.
    private struct Patch: FrameEffect {
        let rect: CGRect

        func isActive(at time: Double) -> Bool { true }

        func apply(to frame: CIImage, at time: Double) -> CIImage {
            let size = frame.extent
            let area = CGRect(x: size.minX + rect.minX * size.width, y: size.minY + rect.minY * size.height,
                              width: rect.width * size.width, height: rect.height * size.height)
            return CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: area).composited(over: frame)
        }
    }
}
