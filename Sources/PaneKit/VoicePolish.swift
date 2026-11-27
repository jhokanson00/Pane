import Accelerate
import Foundation

// Voice polish: makes a narration track sound evenly professional. Everything here works on
// plain Float PCM at 48 kHz (interleaved when there's more than one channel), with no
// AVFoundation, so it can run offline on an export or live on a microphone.
//
// The offline plan takes two looks at the track:
//   1. `VoiceAnalyzer`: the long-term spectrum of the speech (quiet stretches skipped),
//      compared with a typical voice (`VoicePolish.target`), and its loudness (BS.1770).
//      `VoicePolish.settings(for:)` turns that into corrective EQ and an input gain.
//   2. The chain without its limiter, measured again, which sets the output gain that
//      lands the result at -16 LUFS (`VoicePolish.finished(_:measured:)`).
// Then `VoicePolishChain` with those settings processes the track for real.
//
// The chain, in order: input gain, high-pass at 80 Hz, corrective EQ (RBJ biquads), a
// split-band de-esser, a gentle compressor, output gain, and a true-peak lookahead
// limiter at -1 dBTP. All state carries from one block to the next, so the result doesn't
// depend on how the audio is chunked.

// MARK: - Biquad

/// One RBJ "Audio EQ Cookbook" biquad, normalized so a0 = 1.
public struct Biquad: Equatable, Sendable {
    public var b0, b1, b2, a1, a2: Double

    public init(b0: Double, b1: Double, b2: Double, a0: Double = 1, a1: Double, a2: Double) {
        self.b0 = b0 / a0
        self.b1 = b1 / a0
        self.b2 = b2 / a0
        self.a1 = a1 / a0
        self.a2 = a2 / a0
    }

    public static let identity = Biquad(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    public static func peaking(frequency: Double, q: Double, gain: Double, sampleRate: Double = VoicePolish.sampleRate) -> Biquad {
        let a = pow(10, gain / 40)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w0) / (2 * q)
        let cosine = cos(w0)
        return Biquad(b0: 1 + alpha * a, b1: -2 * cosine, b2: 1 - alpha * a,
                      a0: 1 + alpha / a, a1: -2 * cosine, a2: 1 - alpha / a)
    }

    /// A high shelf with slope `slope` (1 is the steepest without a bump).
    public static func highShelf(frequency: Double, slope: Double = 1, gain: Double,
                                 sampleRate: Double = VoicePolish.sampleRate) -> Biquad {
        let a = pow(10, gain / 40)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let cosine = cos(w0)
        let alpha = sin(w0) / 2 * sqrt((a + 1 / a) * (1 / slope - 1) + 2)
        let root = 2 * sqrt(a) * alpha
        return Biquad(b0: a * ((a + 1) + (a - 1) * cosine + root),
                      b1: -2 * a * ((a - 1) + (a + 1) * cosine),
                      b2: a * ((a + 1) + (a - 1) * cosine - root),
                      a0: (a + 1) - (a - 1) * cosine + root,
                      a1: 2 * ((a - 1) - (a + 1) * cosine),
                      a2: (a + 1) - (a - 1) * cosine - root)
    }

    public static func lowShelf(frequency: Double, slope: Double = 1, gain: Double,
                                sampleRate: Double = VoicePolish.sampleRate) -> Biquad {
        let a = pow(10, gain / 40)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let cosine = cos(w0)
        let alpha = sin(w0) / 2 * sqrt((a + 1 / a) * (1 / slope - 1) + 2)
        let root = 2 * sqrt(a) * alpha
        return Biquad(b0: a * ((a + 1) - (a - 1) * cosine + root),
                      b1: 2 * a * ((a - 1) - (a + 1) * cosine),
                      b2: a * ((a + 1) - (a - 1) * cosine - root),
                      a0: (a + 1) + (a - 1) * cosine + root,
                      a1: -2 * ((a - 1) + (a + 1) * cosine),
                      a2: (a + 1) + (a - 1) * cosine - root)
    }

    public static func highPass(frequency: Double, q: Double, sampleRate: Double = VoicePolish.sampleRate) -> Biquad {
        let w0 = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w0) / (2 * q)
        let cosine = cos(w0)
        return Biquad(b0: (1 + cosine) / 2, b1: -(1 + cosine), b2: (1 + cosine) / 2,
                      a0: 1 + alpha, a1: -2 * cosine, a2: 1 - alpha)
    }

    /// A band-pass with 0 dB at its center.
    public static func bandPass(frequency: Double, q: Double, sampleRate: Double = VoicePolish.sampleRate) -> Biquad {
        let w0 = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w0) / (2 * q)
        return Biquad(b0: alpha, b1: 0, b2: -alpha, a0: 1 + alpha, a1: -2 * cos(w0), a2: 1 - alpha)
    }

    /// The gain at `frequency`, in dB.
    public func response(at frequency: Double, sampleRate: Double = VoicePolish.sampleRate) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        // e^{-jw} and e^{-2jw}
        let c1 = cos(w), s1 = -sin(w), c2 = cos(2 * w), s2 = -sin(2 * w)
        let numRe = b0 + b1 * c1 + b2 * c2, numIm = b1 * s1 + b2 * s2
        let denRe = 1 + a1 * c1 + a2 * c2, denIm = a1 * s1 + a2 * s2
        let power = (numRe * numRe + numIm * numIm) / max(denRe * denRe + denIm * denIm, 1e-300)
        return 10 * log10(max(power, 1e-300))
    }
}

/// A biquad's memory (transposed direct form II).
public struct BiquadState: Sendable {
    var z1 = 0.0
    var z2 = 0.0

    @inline(__always)
    mutating func process(_ x: Double, _ c: Biquad) -> Double {
        let y = c.b0 * x + z1
        z1 = c.b1 * x - c.a1 * y + z2
        z2 = c.b2 * x - c.a2 * y
        return y
    }
}

// MARK: - Settings

public enum VoicePolish {
    public static let sampleRate = 48_000.0
    /// Where the finished voice lands (EBU R128 / streaming speech level).
    public static let targetLoudness = -16.0
    /// The limiter's ceiling, in dB true peak.
    public static let ceiling = -1.0
    /// What the input gain aims for, before the compressor: low enough to leave it headroom.
    static let workingLoudness = -20.0
    /// The most each EQ band moves, either way.
    public static let maxCorrection = 6.0

    /// Third-octave centers the spectrum is measured in (nominal, Hz).
    public static let bandCenters: [Double] = [
        50, 63, 80, 100, 125, 160, 200, 250, 315, 400, 500, 630, 800,
        1000, 1250, 1600, 2000, 2500, 3150, 4000, 5000, 6300, 8000, 10000, 12500, 16000,
    ]

    /// A typical voice's long-term spectrum at the centers above, in dB (relative). It
    /// follows the long-term average speech spectrum of Byrne et al. (1994), averaged
    /// over male and female talkers: fullest around 250 to 500 Hz, then falling about 3 dB
    /// an octave above 1 kHz.
    public static let target: [Double] = [
        33.0, 38.6, 43.5, 54.4, 57.7, 56.8, 58.2, 59.8, 60.1, 59.2, 57.7, 55.0, 53.4,
        51.0, 49.6, 48.8, 48.5, 47.6, 46.4, 45.5, 44.2, 42.5, 41.5, 40.0, 38.5, 37.0,
    ]

    /// The bands the balance is judged and corrected over: 125 Hz to 8 kHz.
    public static let fitRange = 4...22

    /// The corrective EQ: fixed bands whose gains come from the analysis.
    public enum Band: Int, CaseIterable, Sendable {
        /// Boom around 125 Hz.
        case low
        /// Body, 250 to 500 Hz.
        case body
        /// Honk, 1 to 2.5 kHz.
        case mid
        /// Brightness and harshness, a shelf from about 3 kHz up.
        case high
        /// The sibilance region around 6 kHz, on top of the shelf.
        case sibilance

        public var name: String {
            switch self {
            case .low: "125-160 Hz"
            case .body: "250-500 Hz"
            case .mid: "1-2.5 kHz"
            case .high: "3-8 kHz shelf"
            case .sibilance: "6 kHz"
            }
        }

        public func filter(gain: Double) -> Biquad {
            switch self {
            case .low: .peaking(frequency: 150, q: 1.2, gain: gain)
            case .body: .peaking(frequency: 290, q: 1.0, gain: gain)
            case .mid: .peaking(frequency: 1600, q: 0.9, gain: gain)
            case .high: .highShelf(frequency: 3200, slope: 0.8, gain: gain)
            case .sibilance: .peaking(frequency: 6300, q: 1.2, gain: gain)
            }
        }
    }

    /// The fixed high-pass: 4th-order Butterworth at 80 Hz, as two biquads.
    static let highPass: [Biquad] = [
        .highPass(frequency: 80, q: 0.541_196_1),
        .highPass(frequency: 80, q: 1.306_563),
    ]

    /// BS.1770 K-weighting at 48 kHz: the head's shelf, then the RLB high-pass.
    static let kWeighting: [Biquad] = [
        Biquad(b0: 1.535_124_859_586_97, b1: -2.691_696_189_406_38, b2: 1.198_392_810_852_85,
               a1: -1.690_659_293_182_41, a2: 0.732_480_774_215_85),
        Biquad(b0: 1, b1: -2, b2: 1, a1: -1.990_047_454_833_98, a2: 0.990_072_250_366_21),
    ]
}

/// What the chain does to a voice. Everything in dB unless it says otherwise.
public struct VoicePolishSettings: Equatable, Sendable {
    /// Before anything else: brings the speech near `VoicePolish.workingLoudness`.
    public var inputGain: Double = 0
    /// One gain per `VoicePolish.Band`, each within ±`VoicePolish.maxCorrection`.
    public var eq: [Double] = Array(repeating: 0, count: VoicePolish.Band.allCases.count)
    /// After the compressor: sets the final loudness.
    public var outputGain: Double = 0
    /// Off while measuring the loudness the output gain is set from.
    public var limits = true
    /// The limiter's ceiling, dBTP: under `VoicePolish.ceiling` by enough that encoding to
    /// AAC, which adds a few tenths of a dB to the peaks, still leaves the file under it.
    public var ceiling: Double = VoicePolish.ceiling - 0.5

    public var compressorThreshold: Double = -24
    public var compressorRatio: Double = 2.5
    public var compressorKnee: Double = 6
    public var compressorAttack: Double = 0.010
    public var compressorRelease: Double = 0.150

    /// The de-esser acts when the 5-9 kHz band carries more than this share of the power.
    public var deEssShare: Double = 0.3
    /// The most it takes out of that band.
    public var deEssMaxReduction: Double = 10

    public init() {}
}

// MARK: - Chain

/// The processing chain over interleaved Float PCM at 48 kHz. Keeps its own state, so feed it
/// the audio in order, in blocks of any size; allocates nothing while processing.
///
/// With the limiter on, the output runs `latency` frames behind the input: the first
/// `latency` frames out are silence, and `latency` frames of anything (zeros) at the end
/// push the last of the audio out.
public final class VoicePolishChain {
    public let channels: Int
    public let settings: VoicePolishSettings
    public var latency: Int { limiter?.latency ?? 0 }

    private let filters: [Biquad]
    private var states: [BiquadState]
    private let inputGain: Double
    private let outputGain: Double

    // De-esser: a band-pass picks out 5-9 kHz; reducing it means taking some of it away.
    private let deEssBand = Biquad.bandPass(frequency: 6700, q: 1.0)
    private var deEssStates: [BiquadState]
    private var bandPower = 0.0
    private var fullPower = 0.0
    private var deEssReduction = 0.0
    private let deEssPowerCoefficient = VoicePolishChain.coefficient(0.005)
    private let deEssAttack = VoicePolishChain.coefficient(0.002)
    private let deEssRelease = VoicePolishChain.coefficient(0.060)
    /// Below about -60 dBFS there's no voice to de-ess.
    private let deEssFloor = pow(10, -60.0 / 10)

    // Compressor (linked across channels).
    private var detector = 0.0
    private var compressorGain = 0.0
    private let detectorCoefficient = VoicePolishChain.coefficient(0.005)
    private let attack: Double
    private let release: Double

    private var limiter: TruePeakLimiter?
    private var frame: [Double]

    public init(settings: VoicePolishSettings, channels: Int = 1) {
        precondition(channels > 0)
        self.channels = channels
        self.settings = settings
        var filters = VoicePolish.highPass
        for band in VoicePolish.Band.allCases {
            let gain = band.rawValue < settings.eq.count ? settings.eq[band.rawValue] : 0
            if gain != 0 { filters.append(band.filter(gain: gain)) }
        }
        self.filters = filters
        states = Array(repeating: BiquadState(), count: filters.count * channels)
        deEssStates = Array(repeating: BiquadState(), count: channels)
        inputGain = pow(10, settings.inputGain / 20)
        outputGain = pow(10, settings.outputGain / 20)
        attack = Self.coefficient(settings.compressorAttack)
        release = Self.coefficient(settings.compressorRelease)
        limiter = settings.limits ? TruePeakLimiter(channels: channels, ceiling: settings.ceiling) : nil
        frame = Array(repeating: 0, count: channels)
    }

    /// One-pole smoothing coefficient for time constant `seconds`.
    static func coefficient(_ seconds: Double) -> Double {
        1 - exp(-1 / (max(seconds, 1e-6) * VoicePolish.sampleRate))
    }

    /// Processes interleaved samples in place.
    public func process(_ samples: UnsafeMutableBufferPointer<Float>) {
        let frames = samples.count / channels
        let filterCount = filters.count
        let shareThreshold = settings.deEssShare
        let threshold = settings.compressorThreshold
        let slope = 1 / settings.compressorRatio - 1
        let knee = settings.compressorKnee
        for index in 0..<frames {
            let base = index * channels
            var peakPower = 0.0
            var peakBand = 0.0
            for channel in 0..<channels {
                var x = Double(samples[base + channel]) * inputGain
                let stateBase = channel * filterCount
                for stage in 0..<filterCount {
                    x = states[stateBase + stage].process(x, filters[stage])
                }
                let band = deEssStates[channel].process(x, deEssBand)
                peakPower = max(peakPower, x * x)
                peakBand = max(peakBand, band * band)
                // Kept for after the de-esser decides: the band goes in the last slot.
                frame[channel] = x
                samples[base + channel] = Float(band)
            }

            // De-esser: when 5-9 kHz carries more than its share of the power, take enough of
            // it away to bring it back toward that share.
            bandPower += deEssPowerCoefficient * (peakBand - bandPower)
            fullPower += deEssPowerCoefficient * (peakPower - fullPower)
            var wanted = 0.0
            if fullPower > deEssFloor {
                let share = bandPower / fullPower
                if share > shareThreshold {
                    wanted = min(settings.deEssMaxReduction, 10 * log10(share / shareThreshold))
                }
            }
            deEssReduction += (wanted > deEssReduction ? deEssAttack : deEssRelease) * (wanted - deEssReduction)
            let keep = pow(10, -deEssReduction / 20)

            var level = 0.0
            for channel in 0..<channels {
                let band = Double(samples[base + channel])
                let y = frame[channel] - (1 - keep) * band
                frame[channel] = y
                level = max(level, y * y)
            }

            // Compressor: RMS-ish detector, soft knee, gain smoothed with attack and release.
            detector += detectorCoefficient * (level - detector)
            let levelDB = 10 * log10(detector + 1e-20)
            let over = levelDB - threshold
            var target = 0.0
            if 2 * over > knee {
                target = slope * over
            } else if 2 * over > -knee {
                let into = over + knee / 2
                target = slope * into * into / (2 * knee)
            }
            compressorGain += (target < compressorGain ? attack : release) * (target - compressorGain)
            let gain = pow(10, compressorGain / 20) * outputGain
            for channel in 0..<channels {
                frame[channel] *= gain
            }

            if let limiter {
                limiter.process(&frame)
            }
            for channel in 0..<channels {
                samples[base + channel] = Float(frame[channel])
            }
        }
    }

    public func process(_ samples: inout [Float]) {
        samples.withUnsafeMutableBufferPointer { process($0) }
    }
}

// MARK: - Limiter

/// A lookahead limiter that holds the true peak (BS.1770 style, 4× oversampled) at or below
/// its ceiling. The gain can only fall within the lookahead, so it is all the way down before
/// a peak arrives, then recovers gently.
final class TruePeakLimiter {
    let channels: Int
    /// Samples the gain has to come down in.
    static let ramp = 234
    let latency = TruePeakLimiter.ramp + TruePeakInterpolator.delay

    private let ceiling: Double
    private var interpolators: [TruePeakInterpolator]
    private var previousSegment = 0.0
    // Sliding minimum of the needed gain over ramp + 1 samples (a monotonic queue).
    private var queueValues: [Double]
    private var queueIndices: [Int]
    private var queueHead = 0
    private var queueCount = 0
    // Box average of that minimum over `ramp` samples.
    private var box: [Double]
    private var boxSum: Double
    private var boxPosition = 0
    private var gain = 1.0
    private let releaseCoefficient = VoicePolishChain.coefficient(0.080)
    private var delay: [Double]
    private var delayPosition = 0
    private var position = 0

    init(channels: Int, ceiling: Double) {
        self.channels = channels
        // A hair under, so rounding in the running sums can't put a peak over.
        self.ceiling = pow(10, (ceiling - 0.05) / 20)
        interpolators = Array(repeating: TruePeakInterpolator(), count: channels)
        queueValues = Array(repeating: 1, count: Self.ramp + 2)
        queueIndices = Array(repeating: 0, count: Self.ramp + 2)
        box = Array(repeating: 1, count: Self.ramp)
        boxSum = Double(Self.ramp)
        delay = Array(repeating: 0, count: (Self.ramp + TruePeakInterpolator.delay) * channels)
    }

    func process(_ frame: inout [Double]) {
        // The highest point (between samples too) around the sample `delay` back.
        var segment = 0.0
        for channel in 0..<channels {
            segment = max(segment, interpolators[channel].push(frame[channel]))
        }
        let peak = max(segment, previousSegment)
        previousSegment = segment
        let needed = peak > ceiling ? ceiling / peak : 1

        // Sliding minimum.
        let capacity = queueValues.count
        while queueCount > 0 {
            let last = (queueHead + queueCount - 1) % capacity
            guard queueValues[last] >= needed else { break }
            queueCount -= 1
        }
        let slot = (queueHead + queueCount) % capacity
        queueValues[slot] = needed
        queueIndices[slot] = position
        queueCount += 1
        while queueIndices[queueHead] <= position - (Self.ramp + 1) {
            queueHead = (queueHead + 1) % capacity
            queueCount -= 1
        }
        let minimum = queueValues[queueHead]

        boxSum += minimum - box[boxPosition]
        box[boxPosition] = minimum
        boxPosition = (boxPosition + 1) % Self.ramp
        let smooth = min(boxSum / Double(Self.ramp), 1)
        gain = smooth < gain ? smooth : gain + releaseCoefficient * (smooth - gain)

        let base = delayPosition * channels
        for channel in 0..<channels {
            let delayed = delay[base + channel]
            delay[base + channel] = frame[channel]
            frame[channel] = delayed * gain
        }
        delayPosition = (delayPosition + 1) % latency
        position += 1
    }
}

/// 4× oversampling for true peak: each new sample gives the highest point between the
/// samples `delay` and `delay - 1` back (both included).
struct TruePeakInterpolator {
    static let taps = 12
    /// How far back the measured stretch is.
    static let delay = 6
    /// Windowed-sinc taps for the three points between two samples, each summing to 1.
    static let phases: [[Double]] = (1...3).map { phase in
        let fraction = Double(phase) / 4
        // Taps for samples c-5 ... c+6, where the point lies between c and c+1.
        let raw = (-5...6).map { k -> Double in
            let t = fraction - Double(k)
            let sinc = t == 0 ? 1 : sin(Double.pi * t) / (Double.pi * t)
            let window = 0.5 * (1 + cos(Double.pi * t / 6.5))
            return sinc * window
        }
        let sum = raw.reduce(0, +)
        return raw.map { $0 / sum }
    }

    private var history = [Double](repeating: 0, count: taps)
    private var head = 0

    /// Adds a sample; returns the peak between the samples 6 and 5 back.
    mutating func push(_ x: Double) -> Double {
        history[head] = x
        head = (head + 1) % Self.taps
        // history in time order: oldest at `head`.
        @inline(__always) func at(_ i: Int) -> Double { history[(head + i) % Self.taps] }
        // c = index 5 in time order (6 back from the newest at 11).
        var peak = max(abs(at(5)), abs(at(6)))
        for phase in Self.phases {
            var y = 0.0
            for i in 0..<Self.taps { y += phase[i] * at(i) }
            peak = max(peak, abs(y))
        }
        return peak
    }
}

// MARK: - Meters

/// Integrated loudness by ITU-R BS.1770-4 / EBU R128: K-weighted, in 400 ms blocks that
/// overlap by 75%, gated at -70 LUFS and then 10 LU under the ungated level. Every channel
/// counts the same (right for mono and stereo).
public final class LoudnessMeter {
    public let channels: Int
    private var states: [BiquadState]
    private var sum = 0.0
    private var count = 0
    /// Mean square of each 100 ms stretch, summed over channels.
    private(set) var stretches: [Double] = []
    private static let stretch = 4800

    public init(channels: Int = 1) {
        self.channels = channels
        states = Array(repeating: BiquadState(), count: channels * 2)
    }

    public func feed(_ samples: UnsafeBufferPointer<Float>) {
        let frames = samples.count / channels
        let k0 = VoicePolish.kWeighting[0], k1 = VoicePolish.kWeighting[1]
        for index in 0..<frames {
            for channel in 0..<channels {
                var x = Double(samples[index * channels + channel])
                x = states[channel * 2].process(x, k0)
                x = states[channel * 2 + 1].process(x, k1)
                sum += x * x
            }
            count += 1
            if count == Self.stretch {
                stretches.append(sum / Double(Self.stretch))
                sum = 0
                count = 0
            }
        }
    }

    public func feed(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { feed($0) }
    }

    /// LUFS; -infinity when there's less than 400 ms or it's all silence.
    public var integrated: Double {
        guard stretches.count >= 4 else { return -.infinity }
        var blocks: [Double] = []
        blocks.reserveCapacity(stretches.count - 3)
        for start in 0...(stretches.count - 4) {
            blocks.append((stretches[start] + stretches[start + 1] + stretches[start + 2] + stretches[start + 3]) / 4)
        }
        func loudness(_ power: Double) -> Double { -0.691 + 10 * log10(power) }
        let absolute = blocks.filter { $0 > 0 && loudness($0) > -70 }
        guard !absolute.isEmpty else { return -.infinity }
        let relative = loudness(absolute.reduce(0, +) / Double(absolute.count)) - 10
        let gated = absolute.filter { loudness($0) > relative }
        guard !gated.isEmpty else { return -.infinity }
        return loudness(gated.reduce(0, +) / Double(gated.count))
    }
}

/// The highest true peak (4× oversampled), in dBTP.
public final class TruePeakMeter {
    public let channels: Int
    private var interpolators: [TruePeakInterpolator]
    private var peak = 0.0

    public init(channels: Int = 1) {
        self.channels = channels
        interpolators = Array(repeating: TruePeakInterpolator(), count: channels)
    }

    public func feed(_ samples: UnsafeBufferPointer<Float>) {
        let frames = samples.count / channels
        for index in 0..<frames {
            for channel in 0..<channels {
                peak = max(peak, interpolators[channel].push(Double(samples[index * channels + channel])))
            }
        }
    }

    public func feed(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { feed($0) }
    }

    /// dBTP, counting the last few samples too (they're still in the interpolator).
    public var truePeak: Double {
        var copy = interpolators
        var highest = peak
        for channel in 0..<channels {
            for _ in 0..<TruePeakInterpolator.delay {
                highest = max(highest, copy[channel].push(0))
            }
        }
        return 20 * log10(max(highest, 1e-12))
    }
}

// MARK: - Analysis

/// What the analysis found in a voice track.
public struct VoiceAnalysis: Equatable, Sendable {
    /// Integrated loudness, LUFS.
    public var loudness: Double
    /// Speech level in each third-octave band (`VoicePolish.bandCenters`), dB (relative).
    public var bands: [Double]
    /// How many analysis frames counted as speech.
    public var speechFrames: Int

    /// Each band against the typical voice, in dB, with the 250 Hz band as the reference.
    /// Raw third-octave levels, so a room's comb-filter dips and the voice's harmonics show.
    public var balanceFrom250: [Double] {
        let reference = bands[7] - VoicePolish.target[7]
        return zip(bands, VoicePolish.target).map { $0 - $1 - reference }
    }

    /// Each band against the typical voice, in dB, smoothed across neighboring bands (about
    /// two-thirds of an octave, the detail an EQ can shape) and lined up by the average
    /// difference between 125 Hz and 8 kHz.
    public var balance: [Double] {
        let smoothed = VoicePolish.smoothed(zip(bands, VoicePolish.target).map { $0 - $1 })
        let range = VoicePolish.fitRange
        let mean = range.map { smoothed[$0] }.reduce(0, +) / Double(range.count)
        return smoothed.map { $0 - mean }
    }

    /// The largest `balance` difference between 125 Hz and 8 kHz.
    public var worstDeviation: Double {
        VoicePolish.fitRange.map { abs(balance[$0]) }.max() ?? 0
    }
}

/// Reads a voice track once: its long-term speech spectrum and its loudness.
public final class VoiceAnalyzer {
    public let channels: Int
    static let frameLength = 8192
    static let hop = 4096

    private let meter: LoudnessMeter
    private var pending: [Float] = []
    private var frameLevels: [Double] = []
    private var framePowers: [[Double]] = []
    private let window: [Float]
    private let setup: FFTSetup
    private let log2n = vDSP_Length(13)
    private let bandBins: [Range<Int>]

    public init(channels: Int = 1) {
        self.channels = channels
        meter = LoudnessMeter(channels: channels)
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                             count: Self.frameLength, isHalfWindow: false)
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        let binWidth = VoicePolish.sampleRate / Double(Self.frameLength)
        bandBins = VoicePolish.bandCenters.indices.map { index in
            // Exact third-octave centers, 1000 * 2^(k/3), with edges a sixth of an octave out.
            let center = 1000 * pow(2, Double(index - 13) / 3)
            let low = Int((center * pow(2, -1.0 / 6) / binWidth).rounded(.up))
            let high = Int((center * pow(2, 1.0 / 6) / binWidth).rounded(.up))
            return max(low, 1)..<min(max(high, low + 1), Self.frameLength / 2)
        }
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    public func feed(_ samples: UnsafeBufferPointer<Float>) {
        meter.feed(samples)
        let frames = samples.count / channels
        pending.reserveCapacity(pending.count + frames)
        for index in 0..<frames {
            var sum: Float = 0
            for channel in 0..<channels { sum += samples[index * channels + channel] }
            pending.append(sum / Float(channels))
        }
        var start = 0
        while pending.count - start >= Self.frameLength {
            analyzeFrame(at: start)
            start += Self.hop
        }
        if start > 0 { pending.removeFirst(start) }
    }

    public func feed(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { feed($0) }
    }

    private func analyzeFrame(at start: Int) {
        let n = Self.frameLength
        var frame = [Float](repeating: 0, count: n)
        var meanSquare: Float = 0
        pending.withUnsafeBufferPointer { source in
            let slice = UnsafeBufferPointer(rebasing: source[start..<(start + n)])
            vDSP_measqv(slice.baseAddress!, 1, &meanSquare, vDSP_Length(n))
            vDSP_vmul(slice.baseAddress!, 1, window, 1, &frame, 1, vDSP_Length(n))
        }
        frameLevels.append(10 * log10(Double(meanSquare) + 1e-20))

        var real = [Float](repeating: 0, count: n / 2)
        var imaginary = [Float](repeating: 0, count: n / 2)
        var power = [Float](repeating: 0, count: n / 2)
        real.withUnsafeMutableBufferPointer { realPointer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                frame.withUnsafeBytes { bytes in
                    vDSP_ctoz(bytes.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(n / 2))
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(n / 2))
            }
        }
        framePowers.append(bandBins.map { bins in
            var total = 0.0
            for bin in bins { total += Double(power[bin]) }
            return total
        })
    }

    /// The result, or nil when there's no speech to go on.
    public var analysis: VoiceAnalysis? {
        let loudness = meter.integrated
        guard loudness > -70, !frameLevels.isEmpty else { return nil }
        // Speech frames: within 25 dB of the loud end (95th percentile), and above -60 dBFS.
        let sorted = frameLevels.sorted()
        let loud = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        let threshold = max(-60, loud - 25)
        var sums = [Double](repeating: 0, count: VoicePolish.bandCenters.count)
        var speech = 0
        for (level, powers) in zip(frameLevels, framePowers) where level >= threshold {
            speech += 1
            for index in sums.indices { sums[index] += powers[index] }
        }
        guard speech > 0 else { return nil }
        let bands = sums.map { 10 * log10($0 / Double(speech) + 1e-30) }
        return VoiceAnalysis(loudness: loudness, bands: bands, speechFrames: speech)
    }
}

// MARK: - Planning

public extension VoicePolish {
    /// Corrective EQ and input gain for a voice with this analysis; the output gain still
    /// needs the second look (`finished(_:measured:)`).
    static func settings(for analysis: VoiceAnalysis) -> VoicePolishSettings {
        var settings = VoicePolishSettings()
        settings.eq = correction(for: analysis.bands)
        // How much the EQ moves the loudness, from the speech spectrum.
        var before = 0.0, after = 0.0
        for (index, center) in bandCenters.enumerated() {
            let power = pow(10, analysis.bands[index] / 10)
            let weighting = kWeighting.reduce(0) { $0 + $1.response(at: center) }
            before += power * pow(10, weighting / 10)
            after += power * pow(10, (weighting + response(eq: settings.eq, at: center)) / 10)
        }
        let change = 10 * log10(max(after, 1e-30) / max(before, 1e-30))
        settings.inputGain = min(40, max(-40, workingLoudness - analysis.loudness - change))
        return settings
    }

    /// The settings with the output gain that brings `measured` (the loudness out of the
    /// chain without its limiter) to the target.
    static func finished(_ settings: VoicePolishSettings, measured: Double) -> VoicePolishSettings {
        var finished = settings
        finished.limits = true
        finished.outputGain = measured.isFinite ? min(30, max(-30, targetLoudness - measured)) : 0
        return finished
    }

    /// Each value averaged with its neighbors (1/4, 1/2, 1/4); the ends stay as they are.
    static func smoothed(_ values: [Double]) -> [Double] {
        guard values.count > 2 else { return values }
        var result = values
        for index in 1..<(values.count - 1) {
            result[index] = 0.25 * values[index - 1] + 0.5 * values[index] + 0.25 * values[index + 1]
        }
        return result
    }

    /// The high-pass and EQ together at `frequency`, in dB.
    static func response(eq: [Double], at frequency: Double) -> Double {
        var total = highPass.reduce(0) { $0 + $1.response(at: frequency) }
        for band in Band.allCases where band.rawValue < eq.count && eq[band.rawValue] != 0 {
            total += band.filter(gain: eq[band.rawValue]).response(at: frequency)
        }
        return total
    }

    /// EQ gains that bring a spectrum closest to the typical voice's shape between 125 Hz
    /// and 8 kHz, each within ±`maxCorrection`. The difference is smoothed across
    /// neighboring bands first, so one odd band doesn't steer it, and the overall level
    /// is left free (the loudness is set later).
    static func correction(for bands: [Double]) -> [Double] {
        precondition(bands.count == bandCenters.count)
        let difference = smoothed(zip(bands, target).map { $0 - $1 })
        let range = Array(fitRange)
        let frequencies = range.map { bandCenters[$0] }
        var gains = [Double](repeating: 0, count: Band.allCases.count)

        // The overall level is free, so the errors are taken from the median: a region the
        // EQ can't fully correct (clamped) then doesn't pull the other bands off with it.
        func errors(_ gains: [Double]) -> [Double] {
            let residual = range.indices.map { difference[range[$0]] + response(eq: gains, at: frequencies[$0]) }
            let sorted = residual.sorted()
            let median = sorted[sorted.count / 2]
            return residual.map { $0 - median }
        }
        // Coordinate descent. Each band's dB response is close to linear in its gain, so
        // a few dozen rounds settle it.
        let ridge = 0.005
        for _ in 0..<60 {
            for band in Band.allCases {
                let b = band.rawValue
                var up = gains, down = gains
                up[b] += 0.5
                down[b] -= 0.5
                let shape = frequencies.indices.map {
                    (response(eq: up, at: frequencies[$0]) - response(eq: down, at: frequencies[$0]))
                }
                let energy = shape.reduce(0) { $0 + $1 * $1 }
                guard energy > 1e-9 else { continue }
                let error = errors(gains)
                let gradient = zip(error, shape).reduce(0) { $0 + $1.0 * $1.1 }
                let step = (gradient + ridge * Double(range.count) * gains[b]) / (energy + ridge * Double(range.count))
                gains[b] = min(maxCorrection, max(-maxCorrection, gains[b] - step))
            }
        }
        return gains.map { ($0 * 10).rounded() / 10 }
    }

    /// Plans the polish for a voice, reading it twice through `chunks`, which starts the
    /// audio over (interleaved Float at 48 kHz) each time it's called. Nil when there's no
    /// speech in it.
    static func plan(channels: Int, chunks: () throws -> AnyIterator<[Float]>) rethrows -> VoicePolishPlan? {
        let analyzer = VoiceAnalyzer(channels: channels)
        for chunk in try chunks() { analyzer.feed(chunk) }
        guard let analysis = analyzer.analysis else { return nil }
        var settings = settings(for: analysis)
        settings.limits = false
        let chain = VoicePolishChain(settings: settings, channels: channels)
        let meter = LoudnessMeter(channels: channels)
        for var chunk in try chunks() {
            chain.process(&chunk)
            meter.feed(chunk)
        }
        return VoicePolishPlan(analysis: analysis, settings: finished(settings, measured: meter.integrated))
    }

    /// Polishes a whole recording held in memory (for tests and short clips); same length out.
    static func process(_ samples: [Float], settings: VoicePolishSettings, channels: Int = 1) -> [Float] {
        let chain = VoicePolishChain(settings: settings, channels: channels)
        var output = samples + [Float](repeating: 0, count: chain.latency * channels)
        chain.process(&output)
        return Array(output.dropFirst(chain.latency * channels))
    }
}

/// The analysis of a voice and the settings that polish it.
public struct VoicePolishPlan: Equatable, Sendable {
    public var analysis: VoiceAnalysis
    public var settings: VoicePolishSettings
}
