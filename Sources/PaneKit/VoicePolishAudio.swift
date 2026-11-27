import AVFoundation

/// Voice polish on a recording's tracks: reading the voice to plan the polish, and polishing
/// decoded sample buffers on their way to the writer.
public enum VoicePolishAudio {
    /// The microphone is the recording's first audio track, and it's mono. (A recording
    /// without the microphone has system audio first, in stereo, and is left alone.)
    public static func voiceTrack(of asset: AVAsset) async throws -> AVAssetTrack? {
        guard let first = try await asset.loadTracks(withMediaType: .audio).first,
              isVoice(try await first.load(.formatDescriptions).first) else { return nil }
        return first
    }

    /// Whether a first audio track in this format is the microphone (mono).
    public static func isVoice(_ format: CMFormatDescription?) -> Bool {
        guard let format, let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
        else { return false }
        return description.mChannelsPerFrame == 1
    }

    /// Plans the polish for `track`, reading it twice (only `timeRange`, when given). Nil
    /// when there's no speech to go on.
    public static func plan(asset: AVAsset, track: AVAssetTrack, timeRange: CMTimeRange? = nil) throws -> VoicePolishPlan? {
        var failure: Error?
        let plan = VoicePolish.plan(channels: 1) {
            do {
                return try chunks(asset: asset, track: track, timeRange: timeRange)
            } catch {
                failure = error
                return AnyIterator { nil }
            }
        }
        if let failure { throw failure }
        return plan
    }

    /// The track decoded to Float at 48 kHz, a buffer at a time.
    public static func chunks(asset: AVAsset, track: AVAssetTrack, timeRange: CMTimeRange? = nil) throws -> AnyIterator<[Float]> {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: ClickSoundAudio.decodedSettings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        if let timeRange { reader.timeRange = timeRange }
        guard reader.startReading() else { throw ExportError.failed(reader.error) }
        return AnyIterator {
            while let sample = output.copyNextSampleBuffer() {
                if let floats = floats(in: sample), !floats.isEmpty { return floats }
            }
            return nil
        }
    }

    /// The interleaved Float samples in decoded audio, or nil if it isn't in that format.
    static func floats(in sample: CMSampleBuffer) -> [Float]? {
        guard let source = sample.dataBuffer else { return nil }
        let length = CMBlockBufferGetDataLength(source)
        let count = length / MemoryLayout<Float>.size
        var floats = [Float](repeating: 0, count: count)
        let status = floats.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(source, atOffset: 0, dataLength: count * MemoryLayout<Float>.size,
                                       destination: bytes.baseAddress!)
        }
        return status == noErr ? floats : nil
    }
}

/// Polishes decoded audio (see `ClickSoundAudio.decodedSettings`) a buffer at a time, keeping
/// it on its timeline: the chain runs `latency` samples behind, so the first buffer out is
/// that much shorter, every later one starts where the last ended, and `finish()` hands out
/// the rest. Use it from one queue.
public final class VoicePolishStream: @unchecked Sendable {
    private let chain: VoicePolishChain
    private let channels: Int
    private var format: CMFormatDescription?
    /// The next sample out, at 48 kHz on the source's timeline.
    private var position: Int?
    /// Samples of the chain's delay still to drop from the start.
    private var toDrop: Int
    private var finished = false

    public init(settings: VoicePolishSettings, channels: Int = 1) {
        chain = VoicePolishChain(settings: settings, channels: channels)
        self.channels = channels
        toDrop = chain.latency
    }

    /// The polished audio for `sample`, or nil when it's all still in the chain's delay (or
    /// isn't decoded audio with the stream's channels).
    public func process(_ sample: CMSampleBuffer) -> CMSampleBuffer? {
        guard let format = sample.formatDescription,
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              description.mFormatID == kAudioFormatLinearPCM, description.mBitsPerChannel == 32,
              description.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              Int(description.mChannelsPerFrame) == channels,
              Int(description.mSampleRate) == ClickSound.sampleRate,
              var floats = VoicePolishAudio.floats(in: sample)
        else { return nil }
        self.format = format
        if position == nil { position = ClickSoundAudio.samplePosition(sample.presentationTimeStamp) }
        floats.removeLast(floats.count % channels)
        chain.process(&floats)
        let drop = min(toDrop, floats.count / channels)
        toDrop -= drop
        return emit(floats[(drop * channels)...])
    }

    /// The last of the audio, still in the chain's delay; nil after the first call.
    public func finish() -> CMSampleBuffer? {
        guard !finished, position != nil else { return nil }
        finished = true
        let held = chain.latency - toDrop
        guard held > 0 else { return nil }
        var tail = [Float](repeating: 0, count: chain.latency * channels)
        chain.process(&tail)
        return emit(tail[(toDrop * channels)...])
    }

    private func emit(_ floats: ArraySlice<Float>) -> CMSampleBuffer? {
        let frames = floats.count / channels
        guard frames > 0, let format, let start = position,
              let block = ClickSoundAudio.makeBlock(length: frames * channels * MemoryLayout<Float>.size)
        else { return nil }
        let status = floats.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                          dataLength: frames * channels * MemoryLayout<Float>.size)
        }
        guard status == noErr else { return nil }
        position = start + frames
        let time = CMTime(value: CMTimeValue(start), timescale: CMTimeScale(ClickSound.sampleRate))
        return ClickSoundAudio.makeSample(block: block, format: format, frames: frames, time: time)
    }
}
