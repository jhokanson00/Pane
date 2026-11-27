import AVFoundation
import PaneKit

/// pane-tool polish <in> <out>: runs only the voice polish on a recording's microphone (its
/// first audio track) and writes the result as audio (.m4a is AAC, .wav or .caf is PCM),
/// then measures both: loudness, true peak, and the balance against a typical voice.
///
/// pane-tool polish-export <video> <out.mp4> [from to]: Export Video with only the voice
/// polished (optionally trimmed), then measures the copy and checks the voice still lines
/// up with the original.
enum PolishTool {
    static func run(_ args: [String]) async throws {
        if args.first == "polish-export" { return try await export(args) }
        guard args.count == 3 else { fail("usage: pane-tool polish <in> <out.m4a|out.wav>") }
        let source = URL(fileURLWithPath: args[1])
        let destination = URL(fileURLWithPath: args[2])
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { fail("No audio in \(args[1])") }
        let channels = try await channelCount(track)

        let start = Date()
        guard let plan = try VoicePolish.plan(channels: channels, chunks: {
            try VoicePolishAudio.chunks(asset: asset, track: track)
        }) else { fail("No speech found to polish") }
        let peakBefore = TruePeakMeter(channels: channels)
        for chunk in try VoicePolishAudio.chunks(asset: asset, track: track) { peakBefore.feed(chunk) }

        let settings = plan.settings
        print(String(format: "Plan: input gain %+.1f dB, output gain %+.1f dB", settings.inputGain, settings.outputGain))
        for band in VoicePolish.Band.allCases {
            print(String(format: "  EQ %-14@ %+.1f dB", band.name as NSString, settings.eq[band.rawValue]))
        }

        try write(asset: asset, track: track, channels: channels, settings: settings, to: destination)
        let elapsed = Date().timeIntervalSince(start)

        let outAsset = AVURLAsset(url: destination)
        guard let outTrack = try await outAsset.loadTracks(withMediaType: .audio).first else { fail("Wrote no audio") }
        let outChannels = try await channelCount(outTrack)
        let analyzer = VoiceAnalyzer(channels: outChannels)
        let peakAfter = TruePeakMeter(channels: outChannels)
        for chunk in try VoicePolishAudio.chunks(asset: outAsset, track: outTrack) {
            analyzer.feed(chunk)
            peakAfter.feed(chunk)
        }
        guard let after = analyzer.analysis else { fail("No speech in the output") }

        let before = plan.analysis
        print("")
        print(String(format: "Loudness   %7.1f LUFS -> %7.1f LUFS (target %.0f)", before.loudness, after.loudness,
                     VoicePolish.targetLoudness))
        print(String(format: "True peak  %7.1f dBTP -> %7.1f dBTP (ceiling %.0f)", peakBefore.truePeak, peakAfter.truePeak,
                     VoicePolish.ceiling))
        print("")
        print("Balance against a typical voice, dB. Smoothed: 2/3 octave, 0 = the average level 125 Hz-8 kHz.")
        print("Raw: third octaves, 0 = the 250 Hz band.")
        print("               smoothed          raw")
        print("     Hz   before   after   before   after")
        let beforeBalance = before.balance, afterBalance = after.balance
        let beforeRaw = before.balanceFrom250, afterRaw = after.balanceFrom250
        for index in VoicePolish.fitRange {
            print(String(format: "  %5.0f   %+6.1f  %+6.1f   %+6.1f  %+6.1f", VoicePolish.bandCenters[index],
                         beforeBalance[index], afterBalance[index], beforeRaw[index], afterRaw[index]))
        }
        let worst = { (balance: [Double]) in VoicePolish.fitRange.map { abs(balance[$0]) }.max() ?? 0 }
        print(String(format: "  largest:  %6.1f  %6.1f   %6.1f  %6.1f",
                     before.worstDeviation, after.worstDeviation, worst(beforeRaw), worst(afterRaw)))
        print(String(format: "\nWrote %@ in %.1fs", destination.path, elapsed))
    }

    private static func export(_ args: [String]) async throws {
        guard args.count == 3 || args.count == 5 else { fail("usage: pane-tool polish-export <video> <out.mp4> [from to]") }
        let source = URL(fileURLWithPath: args[1])
        let destination = URL(fileURLWithPath: args[2])
        let range = args.count == 5 ? Double(args[3]).flatMap { from in Double(args[4]).map { from...$0 } } : nil
        let start = Date()
        try await RedactionExporter.export(source: source, to: destination, findings: [], timeRange: range, polishVoice: true)
        print(String(format: "Exported in %.1fs", Date().timeIntervalSince(start)))

        let original = AVURLAsset(url: source), copy = AVURLAsset(url: destination)
        guard let originalTrack = try await original.loadTracks(withMediaType: .audio).first,
              let copyTrack = try await copy.loadTracks(withMediaType: .audio).first else { fail("No audio") }
        let copyTracks = try await copy.loadTracks(withMediaType: .audio).count
        let originalTracks = try await original.loadTracks(withMediaType: .audio).count
        print("Audio tracks: \(originalTracks) -> \(copyTracks)")
        let timeRange = range.map { CMTimeRange(start: CMTime(seconds: $0.lowerBound, preferredTimescale: 48_000),
                                                end: CMTime(seconds: $0.upperBound, preferredTimescale: 48_000)) }
        let before = Array(try VoicePolishAudio.chunks(asset: original, track: originalTrack, timeRange: timeRange).joined())
        let analyzer = VoiceAnalyzer()
        let peak = TruePeakMeter()
        var after: [Float] = []
        for chunk in try VoicePolishAudio.chunks(asset: copy, track: copyTrack) {
            analyzer.feed(chunk)
            peak.feed(chunk)
            after += chunk
        }
        print(String(format: "Samples: %d -> %d", before.count, after.count))
        if let analysis = analyzer.analysis {
            print(String(format: "Loudness %.1f LUFS, true peak %.1f dBTP, balance within %.1f dB",
                         analysis.loudness, peak.truePeak, analysis.worstDeviation))
        }
        // Where the copy lines up best with the same polish done in one go, in memory:
        // normalized cross-correlation over ±20 ms, on 5 s from the middle.
        guard let plan = VoicePolish.plan(channels: 1, chunks: { AnyIterator([before].makeIterator()) }) else { return }
        let offline = VoicePolish.process(before, settings: plan.settings)
        let length = min(offline.count, after.count)
        let window = min(240_000, length / 2)
        let middle = length / 2 - window / 2
        var best = (lag: 0, score: -1.0)
        for lag in -960...960 {
            var dot = 0.0, a = 0.0, b = 0.0
            for i in stride(from: middle, to: middle + window, by: 2) where i + lag >= 0 && i + lag < after.count {
                let x = Double(offline[i]), y = Double(after[i + lag])
                dot += x * y; a += x * x; b += y * y
            }
            let score = dot / max(sqrt(a * b), 1e-12)
            if score > best.score { best = (lag, score) }
        }
        print(String(format: "Lines up with the polish done in memory at %+d samples (correlation %.3f)", best.lag, best.score))
    }

    private static func channelCount(_ track: AVAssetTrack) async throws -> Int {
        guard let format = try await track.load(.formatDescriptions).first,
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format) else { return 1 }
        return max(1, Int(description.pointee.mChannelsPerFrame))
    }

    private static func write(asset: AVAsset, track: AVAssetTrack, channels: Int, settings: VoicePolishSettings,
                              to destination: URL) throws {
        try? FileManager.default.removeItem(at: destination)
        let fileSettings: [String: Any]
        switch destination.pathExtension.lowercased() {
        case "m4a", "mp4", "aac":
            fileSettings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                            AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: min(128_000 * channels, 320_000)]
        default:
            fileSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: channels,
                            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
                            AVLinearPCMIsNonInterleaved: false]
        }
        let file = try AVAudioFile(forWriting: destination, settings: fileSettings, commonFormat: .pcmFormatFloat32,
                                   interleaved: true)
        let format = file.processingFormat
        let chain = VoicePolishChain(settings: settings, channels: channels)
        var toDrop = chain.latency
        func append(_ samples: ArraySlice<Float>) throws {
            let frames = samples.count / channels
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
            else { return }
            buffer.frameLength = AVAudioFrameCount(frames)
            samples.withUnsafeBufferPointer { source in
                let target = buffer.floatChannelData![0]
                target.update(from: source.baseAddress!, count: frames * channels)
            }
            try file.write(from: buffer)
        }
        for var chunk in try VoicePolishAudio.chunks(asset: asset, track: track) {
            chain.process(&chunk)
            let drop = min(toDrop, chunk.count / channels)
            toDrop -= drop
            try append(chunk[(drop * channels)...])
        }
        var tail = [Float](repeating: 0, count: chain.latency * channels)
        chain.process(&tail)
        try append(tail[(toDrop * channels)...])
    }
}
