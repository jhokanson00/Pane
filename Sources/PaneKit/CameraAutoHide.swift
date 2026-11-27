import CoreGraphics
import Foundation

/// Hides the camera circle while the pointer is over it, so what's under it (and the
/// pointer itself) can be seen. The camera fades out quickly when the pointer comes
/// within a small margin of the circle, and fades back in once the pointer has been away
/// for a moment, so skimming the edge doesn't make it flicker.
///
/// Everything is worked out from the times it's given (video frame times, or the
/// bubble's clock), never from animations, so the recording and the bubble agree and the
/// result can be tested.
public struct CameraAutoHide: Sendable, Equatable {
    /// How far outside the circle still counts as over it, as a fraction of its radius.
    public static let margin = 0.12
    /// Seconds the pointer must be away before the camera starts coming back.
    public static let hold = 0.4
    /// Seconds to fade out, and to fade back in.
    public static let fadeOut = 0.2
    public static let fadeIn = 0.3
    /// Below this opacity the camera counts as hidden, for effects drawn at export.
    public static let hiddenBelow = 0.5

    /// Fading out (true) or in. Each fade is worked out from when it began, so the
    /// opacity at a moment doesn't depend on how many frames came before it.
    private var hiding = false
    /// When the current fade began, and how shown (0 to 1, before easing) it was then.
    private var fadeStart = 0.0
    private var levelAtStart = 1.0
    private var lastTime = 0.0
    /// When the pointer was last over the circle.
    private var lastNear: Double?

    public init() {}

    /// Whether `point` is over a circle at `center` with `radius`, or within the margin
    /// around it. All in the same units (pixels or points), not normalized.
    public static func isNear(_ point: CGPoint, center: CGPoint, radius: Double) -> Bool {
        guard radius > 0 else { return false }
        let reach = radius * (1 + margin)
        let dx = point.x - center.x, dy = point.y - center.y
        return dx * dx + dy * dy <= reach * reach
    }

    /// Moves on to `time` and returns how visible the camera is (0 hidden, 1 shown).
    /// Times should not go backwards; one that does is treated as the last time given.
    /// - Parameter pointerNear: The pointer is over the circle (see `isNear`). Pass false
    ///   when where it is isn't known.
    public mutating func opacity(pointerNear: Bool, at rawTime: Double) -> Double {
        let time = max(rawTime, lastTime)
        lastTime = time
        if pointerNear { lastNear = time }
        let wantsHidden = lastNear.map { time - $0 < Self.hold } ?? false
        if wantsHidden != hiding {
            // Coming back starts exactly when the hold ran out, which may be between frames.
            let switchTime = wantsHidden ? time : max(fadeStart, (lastNear ?? time) + Self.hold)
            levelAtStart = level(at: switchTime)
            fadeStart = switchTime
            hiding = wantsHidden
        }
        return Self.eased(level(at: time))
    }

    /// The current opacity without moving time on.
    public var opacity: Double { Self.eased(level(at: lastTime)) }

    /// How shown the camera is at `time` (0 to 1, before easing), in the current fade.
    private func level(at time: Double) -> Double {
        let elapsed = max(0, time - fadeStart)
        return hiding ? max(0, levelAtStart - elapsed / Self.fadeOut) : min(1, levelAtStart + elapsed / Self.fadeIn)
    }

    static func eased(_ value: Double) -> Double {
        let v = min(1, max(0, value))
        return v * v * (3 - 2 * v)
    }

    /// Spans of video time when the camera was hidden (opacity below `hiddenBelow`), from
    /// each frame's time and opacity, in time order. A span runs from the first hidden
    /// frame to the first shown one after it (or the last frame).
    public static func hiddenSpans(frames: [(time: Double, opacity: Double)]) -> [CameraHiddenSpan] {
        var spans: [CameraHiddenSpan] = []
        var start: Double?
        for frame in frames {
            let hidden = frame.opacity < hiddenBelow
            if hidden, start == nil {
                start = frame.time
            } else if !hidden, let begun = start {
                spans.append(CameraHiddenSpan(start: begun, end: frame.time))
                start = nil
            }
        }
        if let begun = start, let last = frames.last {
            spans.append(CameraHiddenSpan(start: begun, end: last.time))
        }
        return spans
    }
}

/// A stretch of the video (seconds) when the camera circle was hidden because the
/// pointer was over it: the screen under it was showing.
public struct CameraHiddenSpan: Codable, Sendable, Equatable {
    public var start: Double
    public var end: Double

    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }

    enum CodingKeys: String, CodingKey {
        case start = "s", end = "e"
    }
}

extension Array where Element == CameraHiddenSpan {
    /// The camera was hidden at `time`.
    public func contains(time: Double) -> Bool {
        contains { time >= $0.start && time < $0.end }
    }

    /// The camera was hidden for the whole of `start...end`.
    public func covers(from start: Double, to end: Double) -> Bool {
        contains { start >= $0.start && end <= $0.end }
    }

    var isPlausible: Bool {
        allSatisfy { FileAttribute.isPlausibleTime($0.start) && FileAttribute.isPlausibleTime($0.end) && $0.end >= $0.start }
    }
}

extension PointerTrack {
    /// The camera circle at `time`: nil while the camera was hidden, since the screen
    /// and the real pointer showed there then.
    public func cameraCircle(at time: Double) -> CGRect? {
        (cameraHidden ?? []).contains(time: time) ? nil : cameraCircle
    }
}
