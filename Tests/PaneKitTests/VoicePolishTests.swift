import AVFoundation
import XCTest
@testable import PaneKit

final class VoicePolishTests: XCTestCase {
    private let rate = VoicePolish.sampleRate

    // MARK: - Signals

    private func sine(_ frequency: Double, amplitude: Double = 1, seconds: Double, phase: Double = 0) -> [Float] {
        (0..<Int(seconds * rate)).map { Float(amplitude * sin(2 * .pi * frequency * Double($0) / rate + phase)) }
    }

    /// Repeatable noise (a linear congruential generator), -1...1.
    private func noise(count: Int, seed: UInt64 = 1) -> [Float] {
        var state = seed
        return (0..<count).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(Double(state >> 11) / Double(1 << 53) * 2 - 1)
        }
    }

    /// Something like a voice: noise with a falling spectrum, in syllables, with pauses and
    /// a bright, hissy "s" now and then.
    private func speechLike(seconds: Double, level: Float = 0.05) -> [Float] {
        let white = noise(count: Int(seconds * rate))
        var low = 0.0, lower = 0.0
        var output = [Float](repeating: 0, count: white.count)
        for (index, x) in white.enumerated() {
            low += 0.05 * (Double(x) - low)
            lower += 0.01 * (low - lower)
            let t = Double(index) / rate
            let syllable = max(0, sin(2 * .pi * 4 * t))
            let phrase = sin(2 * .pi * 0.25 * t) > -0.3 ? 1.0 : 0.0
            let hiss = (Int(t * 2) % 5 == 0 && t.truncatingRemainder(dividingBy: 0.5) < 0.12) ? Double(x) * 0.6 : 0
            output[index] = Float((lower * 6 + low * 1.5) * syllable * phrase + hiss * phrase) * level * 10
        }
        return output
    }

    private func truePeak(_ samples: [Float]) -> Double {
        let meter = TruePeakMeter()
        meter.feed(samples)
        return meter.truePeak
    }

    private func loudness(_ samples: [Float]) -> Double {
        let meter = LoudnessMeter()
        meter.feed(samples)
        return meter.integrated
    }

    private func plan(_ samples: [Float]) -> VoicePolishPlan? {
        VoicePolish.plan(channels: 1) {
            // In uneven chunks, like a reader's buffers.
            var start = 0
            return AnyIterator {
                guard start < samples.count else { return nil }
                let end = min(samples.count, start + 1024 + start % 777)
                defer { start = end }
                return Array(samples[start..<end])
            }
        }
    }

    // MARK: - Filters

    func testFilterResponsesHitTheirMarks() {
        XCTAssertEqual(Biquad.peaking(frequency: 1000, q: 1, gain: 6).response(at: 1000), 6, accuracy: 0.01)
        XCTAssertEqual(Biquad.peaking(frequency: 1000, q: 1, gain: -6).response(at: 1000), -6, accuracy: 0.01)
        XCTAssertEqual(Biquad.peaking(frequency: 1000, q: 1, gain: 6).response(at: 50), 0, accuracy: 0.1)
        XCTAssertEqual(Biquad.highShelf(frequency: 3000, gain: -6).response(at: 16000), -6, accuracy: 0.3)
        XCTAssertEqual(Biquad.highShelf(frequency: 3000, gain: -6).response(at: 100), 0, accuracy: 0.05)
        XCTAssertEqual(Biquad.lowShelf(frequency: 200, gain: 4).response(at: 20), 4, accuracy: 0.1)
        XCTAssertEqual(Biquad.bandPass(frequency: 6700, q: 1).response(at: 6700), 0, accuracy: 0.01)
        // The 4th-order Butterworth high-pass: -3 dB at 80 Hz, steep below, flat above.
        let highPass = { (f: Double) in VoicePolish.highPass.reduce(0) { $0 + $1.response(at: f) } }
        XCTAssertEqual(highPass(80), -3.01, accuracy: 0.05)
        XCTAssertLessThan(highPass(40), -23)
        XCTAssertEqual(highPass(200), 0, accuracy: 0.05)
        // K-weighting: +0.69 dB at 1 kHz (which the -0.691 in the loudness formula undoes), +4 dB up high.
        let k = { (f: Double) in VoicePolish.kWeighting.reduce(0) { $0 + $1.response(at: f) } }
        XCTAssertEqual(k(997), 0.69, accuracy: 0.02)
        XCTAssertEqual(k(10000), 4, accuracy: 0.3)
    }

    func testFilteringASineMatchesTheResponse() {
        let filter = Biquad.peaking(frequency: 2000, q: 0.9, gain: 5)
        for frequency in [500.0, 2000, 5000] {
            var state = BiquadState()
            let input = sine(frequency, amplitude: 0.5, seconds: 0.5)
            let output = input.map { Float(state.process(Double($0), filter)) }
            // Steady-state RMS, after the filter has settled.
            let rms = { (x: ArraySlice<Float>) in sqrt(x.map { Double($0 * $0) }.reduce(0, +) / Double(x.count)) }
            let measured = 20 * log10(rms(output[12000...]) / rms(input[12000...]))
            XCTAssertEqual(measured, filter.response(at: frequency), accuracy: 0.05, "\(frequency) Hz")
        }
    }

    // MARK: - Meters

    func testFullScale997HzSineIsMinus3LUFS() {
        XCTAssertEqual(loudness(sine(997, seconds: 10)), -3.01, accuracy: 0.05)
        // 20 dB down reads 20 LU down.
        XCTAssertEqual(loudness(sine(997, amplitude: 0.1, seconds: 10)), -23.01, accuracy: 0.05)
    }

    func testLoudnessGatesSilenceOut() {
        let tone = sine(997, amplitude: 0.1, seconds: 5)
        let padded = [Float](repeating: 0, count: 48000 * 5) + tone + [Float](repeating: 0, count: 48000 * 5)
        // Only the blocks straddling the tone's ends (partly silent) still count.
        XCTAssertEqual(loudness(padded), loudness(tone), accuracy: 0.4)
        XCTAssertEqual(loudness([Float](repeating: 0, count: 48000 * 2)), -.infinity)
    }

    func testTruePeakFindsPeaksBetweenSamples() {
        // A quarter of the sample rate, 45° off: every sample is at 0.707, the wave peaks at 1.
        let samples = sine(12000, seconds: 0.1, phase: .pi / 4)
        XCTAssertEqual(20 * log10(Double(samples.map(abs).max()!)), -3.01, accuracy: 0.01)
        XCTAssertEqual(truePeak(samples), 0, accuracy: 0.6)
        XCTAssertEqual(truePeak(sine(1000, amplitude: 0.5, seconds: 0.1)), -6.02, accuracy: 0.05)
    }

    // MARK: - Planning

    func testCorrectionsAreClampedAndPointTheRightWay() {
        // Booming, honky and very harsh: far more than the EQ may correct.
        var bands = VoicePolish.target
        for (index, center) in VoicePolish.bandCenters.enumerated() {
            if center >= 100 && center <= 160 { bands[index] += 12 }
            if center >= 1000 && center <= 2500 { bands[index] += 5 }
            if center >= 3150 { bands[index] += 25 }
        }
        let gains = VoicePolish.correction(for: bands)
        XCTAssertEqual(gains.count, VoicePolish.Band.allCases.count)
        for gain in gains {
            XCTAssertLessThanOrEqual(abs(gain), VoicePolish.maxCorrection)
        }
        XCTAssertLessThan(gains[VoicePolish.Band.low.rawValue], -2)
        XCTAssertEqual(gains[VoicePolish.Band.high.rawValue], -VoicePolish.maxCorrection)
        XCTAssertGreaterThan(gains[VoicePolish.Band.body.rawValue], 0, "body brought up against the rest")
    }

    func testAVoiceThatMatchesTheTargetIsLeftAlone() {
        let gains = VoicePolish.correction(for: VoicePolish.target.map { $0 + 7 })
        for gain in gains {
            XCTAssertEqual(gain, 0, accuracy: 0.6)
        }
    }

    func testPlanLandsAtTheTargetLoudnessUnderTheCeiling() throws {
        let voice = speechLike(seconds: 12, level: 0.02)
        let plan = try XCTUnwrap(plan(voice))
        XCTAssertLessThan(plan.analysis.loudness, -25)
        let output = VoicePolish.process(voice, settings: plan.settings)
        XCTAssertEqual(output.count, voice.count)
        XCTAssertEqual(loudness(output), VoicePolish.targetLoudness, accuracy: 1)
        XCTAssertLessThanOrEqual(truePeak(output), VoicePolish.ceiling)
    }

    func testNoPlanWithoutSpeech() {
        XCTAssertNil(plan([Float](repeating: 0, count: 48000 * 3)))
    }

    func testPlanIsDeterministic() {
        let voice = speechLike(seconds: 12)
        let first = plan(voice), second = plan(voice)
        XCTAssertNotNil(first)
        XCTAssertEqual(first, second)
        let settings = first!.settings
        XCTAssertEqual(VoicePolish.process(voice, settings: settings), VoicePolish.process(voice, settings: settings))
    }

    // MARK: - Chain

    private var loudSettings: VoicePolishSettings {
        var settings = VoicePolishSettings()
        settings.eq = [-4, 3, 2, -6, -5]
        settings.inputGain = 6
        settings.outputGain = 12
        return settings
    }

    func testChunkBoundariesDontChangeTheResult() {
        let voice = speechLike(seconds: 4, level: 0.2)
        let whole = VoicePolish.process(voice, settings: loudSettings)

        let chain = VoicePolishChain(settings: loudSettings)
        var pieces: [Float] = []
        var start = 0
        var size = 1
        let padded = voice + [Float](repeating: 0, count: chain.latency)
        while start < padded.count {
            let end = min(padded.count, start + size)
            var piece = Array(padded[start..<end])
            chain.process(&piece)
            pieces += piece
            start = end
            size = size * 3 % 1999 + 1
        }
        XCTAssertEqual(Array(pieces.dropFirst(chain.latency)), whole)
    }

    func testLimiterHoldsTheTruePeakAtTheCeiling() {
        // Bursts far over full scale, some with peaks between samples.
        var signal = sine(12000, amplitude: 4, seconds: 0.3, phase: .pi / 4)
        signal += sine(3000, amplitude: 0.05, seconds: 1)
        signal += speechLike(seconds: 2, level: 2)
        var settings = VoicePolishSettings()
        settings.outputGain = 6
        let output = VoicePolish.process(signal, settings: settings)
        XCTAssertGreaterThan(truePeak(signal), 6)
        XCTAssertLessThanOrEqual(truePeak(output), settings.ceiling)
        // And the limiter lets go: by the end of the quiet 3 kHz stretch it's back to the
        // tone's own level, 0.05 raised 6 dB.
        let quiet = output[Int(1.1 * rate)..<Int(1.3 * rate)]
        XCTAssertEqual(Double(quiet.map(abs).max()!), 0.0998, accuracy: 0.005)
    }

    func testDeEsserOnlyActsOnSibilance() {
        var settings = VoicePolishSettings()
        settings.compressorThreshold = 0
        settings.limits = false
        // A voiced tone alone: untouched. With hiss dominating: the hiss comes down.
        let tone = sine(300, amplitude: 0.3, seconds: 1)
        let toneOut = VoicePolish.process(tone, settings: settings)
        let rms = { (x: ArraySlice<Float>) in sqrt(x.map { Double($0 * $0) }.reduce(0, +) / Double(x.count)) }
        XCTAssertEqual(rms(toneOut[24000...]), rms(tone[24000...]), accuracy: 0.003)

        let hiss = sine(7000, amplitude: 0.3, seconds: 1)
        let hissOut = VoicePolish.process(hiss, settings: settings)
        XCTAssertLessThan(20 * log10(rms(hissOut[24000...]) / rms(hiss[24000...])), -5)
    }

    func testStreamKeepsTheAudioOnItsTimeline() throws {
        let voice = speechLike(seconds: 2, level: 0.2)
        let settings = loudSettings
        let expected = VoicePolish.process(voice, settings: settings)

        var description = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
            mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        var format: CMFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &description, layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        let offset = 48_000 * 3
        func buffer(_ samples: ArraySlice<Float>, at position: Int) throws -> CMSampleBuffer {
            let block = try XCTUnwrap(ClickSoundAudio.makeBlock(length: samples.count * 4))
            _ = Array(samples).withUnsafeBytes {
                CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                              dataLength: samples.count * 4)
            }
            return try XCTUnwrap(ClickSoundAudio.makeSample(block: block, format: format!, frames: samples.count,
                                                            time: CMTime(value: CMTimeValue(position), timescale: 48_000)))
        }

        let stream = VoicePolishStream(settings: settings)
        var output: [Float] = []
        var next = offset
        var start = 0
        // The first buffer is shorter than the delay, so nothing comes out for it.
        for size in [100, 1024, 4096, 333] + Array(repeating: 1024, count: 200) where start < voice.count {
            let end = min(voice.count, start + size)
            if let out = stream.process(try buffer(voice[start..<end], at: offset + start)) {
                XCTAssertEqual(ClickSoundAudio.samplePosition(out.presentationTimeStamp), next)
                next += out.numSamples
                output += try XCTUnwrap(VoicePolishAudio.floats(in: out))
            }
            start = end
        }
        let tail = try XCTUnwrap(stream.finish())
        XCTAssertEqual(ClickSoundAudio.samplePosition(tail.presentationTimeStamp), next)
        output += try XCTUnwrap(VoicePolishAudio.floats(in: tail))
        XCTAssertNil(stream.finish())
        XCTAssertEqual(output, expected)
    }
}
