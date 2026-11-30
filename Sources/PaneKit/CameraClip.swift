import AVFoundation
import CoreVideo
import VideoToolbox

/// The camera clip for Final Cut. Pane records it as HEVC with premultiplied alpha and
/// no colour tags, and Final Cut doesn't see that alpha (it shows the clip as plain
/// "HEVC" and fills the transparent part with black). The clip is written again the way
/// Apple's own converter writes HEVC with alpha: straight alpha and Rec. 709 tags.
/// It stays the full frame, the same size as the screen: Final Cut sizes a clip from the
/// project's frame, so a clip cropped to the circle came in stretched. The empty part
/// costs next to nothing in HEVC; ProRes 4444 would take about 35 times the space.
public enum CameraClip {
    /// Writes `source` (camera over transparency, full frame) to `destination` as HEVC
    /// with straight alpha and Rec. 709 tags, at the same size.
    /// - Returns: false when no frame has anything drawn (nothing is written then).
    @discardableResult
    public static func makeFinalCutClip(from source: URL, to destination: URL,
                                        progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Bool {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return false }
        let duration = try await asset.load(.duration).seconds
        let size = try await track.load(.naturalSize)
        let width = Int(size.width), height = Int(size.height)
        return try await Task.detached(priority: .userInitiated) {
            guard try findDrawnArea(asset: asset, track: track, width: width, height: height) != nil else { return false }
            let frame = CGRect(x: 0, y: 0, width: width & ~1, height: height & ~1)
            try convert(asset: asset, track: track, crop: frame, duration: duration, to: destination, progress: progress)
            return true
        }.value
    }

    /// Alpha that counts as drawn. HEVC leaves faint alpha (1 to 15) scattered over the
    /// empty part of the frame.
    static let drawnAlpha: UInt8 = 16

    private static let readSettings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]

    /// The area that anything is drawn in (camera, border and shadow), from the first
    /// frames that show the camera. Its place doesn't change during a recording.
    /// Padded a little, with even sides, in pixels with a top-left origin.
    static func findDrawnArea(asset: AVAsset, track: AVAssetTrack, width: Int, height: Int) throws -> CGRect? {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: readSettings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? ExportError.noVideoTrack }
        defer { reader.cancelReading() }
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        var framesWithCamera = 0
        while framesWithCamera < 20, let sample = output.copyNextSampleBuffer() {
            guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self) else { continue }
            let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
            let w = CVPixelBufferGetWidth(pixels), h = CVPixelBufferGetHeight(pixels)
            var found = false
            for y in stride(from: 0, to: h, by: 2) {
                let row = base + y * rowBytes
                for x in stride(from: 0, to: w, by: 2) where row[x * 4 + 3] >= drawnAlpha {
                    found = true
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
            if found { framesWithCamera += 1 }
        }
        guard maxX >= 0 else { return nil }
        let pad = 16
        let x0 = max(0, minX - pad) & ~1, y0 = max(0, minY - pad) & ~1
        let x1 = min(width, maxX + pad + 1), y1 = min(height, maxY + pad + 1)
        let w = (x1 - x0) & ~1, h = (y1 - y0) & ~1
        guard w > 0, h > 0 else { return nil }
        return CGRect(x: x0, y: y0, width: w, height: h)
    }

    static func convert(asset: AVAsset, track: AVAssetTrack, crop: CGRect, duration: Double, to destination: URL,
                        progress: @escaping @Sendable (Double) -> Void) throws {
        try? FileManager.default.removeItem(at: destination)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: readSettings)
        output.alwaysCopiesSampleData = false
        reader.add(output)

        let cropX = Int(crop.minX), cropY = Int(crop.minY), cropW = Int(crop.width), cropH = Int(crop.height)
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)
        // Tagged like Apple's own HEVC with alpha (avconvert): straight alpha and Rec. 709
        // colour. Final Cut ignores the alpha of Pane's recorded clip, which has neither.
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevcWithAlpha,
            AVVideoWidthKey: cropW,
            AVVideoHeightKey: cropH,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                // Mostly empty, so a low rate keeps the circle sharp: about 3 Mbit/s at 2560 x 1352.
                AVVideoAverageBitRateKey: max(1_500_000, cropW * cropH),
                kVTCompressionPropertyKey_AlphaChannelMode as String: kVTAlphaChannelMode_StraightAlpha,
                kVTCompressionPropertyKey_TargetQualityForAlpha as String: 0.9,
            ] as [String: Any],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: cropW,
            kCVPixelBufferHeightKey as String: cropH,
        ])
        writer.add(input)
        guard reader.startReading() else { throw reader.error ?? ExportError.noVideoTrack }
        guard writer.startWriting() else { reader.cancelReading(); throw writer.error ?? ExportError.noVideoTrack }

        var started = false
        var failure: Error?
        while let sample = output.copyNextSampleBuffer() {
            guard let source = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = sample.presentationTimeStamp
            if !started { writer.startSession(atSourceTime: time); started = true }
            guard let pool = adaptor.pixelBufferPool else { failure = writer.error; break }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            guard let target = made else { failure = writer.error; break }
            copyStraight(from: source, x: cropX, y: cropY, into: target)
            CVBufferSetAttachment(target, kCVImageBufferAlphaChannelModeKey,
                                  kCVImageBufferAlphaChannelMode_StraightAlpha, .shouldPropagate)
            while !input.isReadyForMoreMediaData {
                if writer.status != .writing { break }
                usleep(2_000)
            }
            guard writer.status == .writing, adaptor.append(target, withPresentationTime: time) else {
                failure = writer.error
                break
            }
            if duration > 0 { progress(min(1, time.seconds / duration)) }
        }
        reader.cancelReading()
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        if failure == nil, started {
            writer.finishWriting { done.signal() }
            done.wait()
        } else {
            writer.cancelWriting()
        }
        if let failure { throw failure }
        if writer.status == .failed { throw writer.error ?? ExportError.noVideoTrack }
    }

    /// Copies the crop from `source` into `target`, turning premultiplied colour (how
    /// the clip was drawn) into straight colour.
    static func copyStraight(from source: CVPixelBuffer, x: Int, y: Int, into target: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(target, [])
        defer {
            CVPixelBufferUnlockBaseAddress(target, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        guard let from = CVPixelBufferGetBaseAddress(source)?.assumingMemoryBound(to: UInt8.self),
              let to = CVPixelBufferGetBaseAddress(target)?.assumingMemoryBound(to: UInt8.self) else { return }
        let fromRow = CVPixelBufferGetBytesPerRow(source), toRow = CVPixelBufferGetBytesPerRow(target)
        let w = CVPixelBufferGetWidth(target), h = CVPixelBufferGetHeight(target)
        let sourceW = CVPixelBufferGetWidth(source), sourceH = CVPixelBufferGetHeight(source)
        for row in 0..<h {
            let out = to + row * toRow
            let sy = y + row
            guard sy < sourceH else { memset(out, 0, w * 4); continue }
            let inRow = from + sy * fromRow + x * 4
            let count = min(w, sourceW - x)
            for i in 0..<count {
                let p = inRow + i * 4, q = out + i * 4
                let a = Int(p[3])
                if a == 0 {
                    q[0] = 0; q[1] = 0; q[2] = 0; q[3] = 0
                } else if a == 255 {
                    q[0] = p[0]; q[1] = p[1]; q[2] = p[2]; q[3] = 255
                } else {
                    q[0] = UInt8(min(255, (Int(p[0]) * 255 + a / 2) / a))
                    q[1] = UInt8(min(255, (Int(p[1]) * 255 + a / 2) / a))
                    q[2] = UInt8(min(255, (Int(p[2]) * 255 + a / 2) / a))
                    q[3] = UInt8(a)
                }
            }
            if count < w { memset(out + count * 4, 0, (w - count) * 4) }
        }
    }
}
