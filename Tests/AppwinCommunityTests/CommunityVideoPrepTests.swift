import AVFoundation
import XCTest
@testable import AppwinCommunity

/// A picked video is re-encoded to H.264 720p / 30 fps before upload, keeping
/// its orientation and its sound.
final class CommunityVideoPrepTests: XCTestCase {
    private var files: [URL] = []

    override func tearDown() {
        files.forEach { try? FileManager.default.removeItem(at: $0) }
        files = []
        super.tearDown()
    }

    func testOutputSizeFitsTheLongestSideAndStaysEven() {
        XCTAssertEqual(
            CommunityVideoPrep.outputSize(for: CGSize(width: 3840, height: 2160), maxSide: 1280),
            CGSize(width: 1280, height: 720)
        )
        XCTAssertEqual(
            CommunityVideoPrep.outputSize(for: CGSize(width: 1080, height: 1920), maxSide: 1280),
            CGSize(width: 720, height: 1280)
        )
        XCTAssertEqual(
            CommunityVideoPrep.outputSize(for: CGSize(width: 641, height: 359), maxSide: 1280),
            CGSize(width: 642, height: 360)
        )
    }

    func testSmallVideoGoesUpUntouched() async throws {
        let source = try await makeVideo(width: 320, height: 240, frameRate: 30, seconds: 1)
        let prepared = try await CommunityVideoPrep.prepare(source, mimeType: "video/quicktime")
        XCTAssertEqual(prepared.url, source)
        XCTAssertEqual(prepared.mimeType, "video/quicktime")
        XCTAssertFalse(prepared.isTemporary)
    }

    func testPortraitCameraVideoBecomes720pAt30fpsWithItsSound() async throws {
        // Stored landscape and rotated by its transform, like an iPhone portrait video.
        let source = try await makeVideo(
            width: 1920, height: 1080, frameRate: 60, seconds: 2,
            transform: CGAffineTransform(rotationAngle: .pi / 2),
            bitrate: 40_000_000
        )
        var options = CommunityVideoPrep.Options()
        options.minBytesToCompress = 0

        let prepared = try await CommunityVideoPrep.prepare(source, mimeType: "video/quicktime", options: options)
        files.append(prepared.url)

        XCTAssertTrue(prepared.isTemporary)
        XCTAssertEqual(prepared.mimeType, "video/mp4")
        XCTAssertLessThan(CommunityVideoPrep.fileSize(prepared.url), CommunityVideoPrep.fileSize(source))

        let asset = AVURLAsset(url: prepared.url)
        let video = try await XCTUnwrapAsync(try await asset.loadTracks(withMediaType: .video).first)
        let (size, transform, fps, formats) = try await video.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions
        )
        let shown = size.applying(transform)
        XCTAssertEqual(abs(shown.width), 720)
        XCTAssertEqual(abs(shown.height), 1280)
        XCTAssertLessThanOrEqual(fps, 30.5)
        XCTAssertEqual(formats.first.map(CMFormatDescriptionGetMediaSubType), kCMVideoCodecType_H264)

        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 2, accuracy: 0.2)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audio.count, 1)
    }

    // MARK: - Fixture

    private func makeVideo(
        width: Int,
        height: Int,
        frameRate: Int32,
        seconds: Int,
        transform: CGAffineTransform = .identity,
        bitrate: Int = 2_000_000
    ) async throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("appwin-test-\(UUID().uuidString).mov")
        files.append(url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)

        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitrate],
        ])
        video.transform = transform
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(video)

        let sampleRate = 44_100.0
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: sampleRate,
        ])
        audio.expectsMediaDataInRealTime = false
        writer.add(audio)

        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        // Both tracks fed at once, each at its own pace: the writer interleaves
        // them and stops taking one until the other catches up.
        let frames = Int(frameRate) * seconds
        let totalSamples = Int(sampleRate) * seconds
        let feeder = Feeder(video: video, adaptor: adaptor, audio: audio)
        async let videoDone: Void = feeder.feedVideo(frames: frames, frameRate: frameRate)
        async let audioDone: Void = feeder.feedAudio(samples: totalSamples, sampleRate: sampleRate)
        _ = try await (videoDone, audioDone)

        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
        return url
    }

    /// Random 16 px blocks drifting each frame: detail the encoder has to
    /// spend bits on, like a real scene, without being incompressible noise.
    static func pixelBuffer(adaptor: AVAssetWriterInputPixelBufferAdaptor, frame: Int) -> CVPixelBuffer? {
        guard let pool = adaptor.pixelBufferPool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt32.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer) / 4
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        for y in 0..<height {
            let row = base + y * stride
            let blockY = UInt32(truncatingIfNeeded: (y + frame * 2) / 16)
            for x in 0..<width {
                var h = UInt32(truncatingIfNeeded: (x + frame * 3) / 16) &* 73_856_093 ^ blockY &* 19_349_663
                h ^= h >> 13
                row[x] = h &* 0x0101_0101 | 0xFF00_0000
            }
        }
        return buffer
    }

    static func toneBuffer(start: Int, count: Int, sampleRate: Double) -> CMSampleBuffer? {
        var format = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
            mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
        )
        var description: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &format, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description
        )
        let samples = (0..<count).map { i in
            Int16(sin(Double(start + i) * 2 * .pi * 440 / sampleRate) * 8_000)
        }
        var block: CMBlockBuffer?
        let bytes = count * 2
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block
        )
        samples.withUnsafeBytes { raw in
            _ = CMBlockBufferReplaceDataBytes(
                with: raw.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes
            )
        }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block!, formatDescription: description!, sampleCount: count,
            presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: CMTimeScale(sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &sample
        )
        return sample
    }
}

private func XCTUnwrapAsync<T>(_ value: @autoclosure () async throws -> T?) async throws -> T {
    let resolved = try await value()
    return try XCTUnwrap(resolved)
}

/// The writer inputs of the fixture, each fed from its own task. Each input is
/// only touched by one of them.
private final class Feeder: @unchecked Sendable {
    let video: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    let audio: AVAssetWriterInput

    init(video: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor, audio: AVAssetWriterInput) {
        self.video = video
        self.adaptor = adaptor
        self.audio = audio
    }

    func feedVideo(frames: Int, frameRate: Int32) async throws {
        for frame in 0..<frames {
            while !video.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            guard let buffer = CommunityVideoPrepTests.pixelBuffer(adaptor: adaptor, frame: frame) else { break }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: frameRate))
        }
        video.markAsFinished()
    }

    func feedAudio(samples: Int, sampleRate: Double) async throws {
        let chunk = 1_024
        var written = 0
        while written < samples {
            while !audio.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            let count = min(chunk, samples - written)
            guard let sample = CommunityVideoPrepTests.toneBuffer(start: written, count: count, sampleRate: sampleRate)
            else { break }
            audio.append(sample)
            written += count
        }
        audio.markAsFinished()
    }
}
