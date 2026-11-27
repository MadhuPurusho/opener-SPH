import AVFoundation
import CoreVideo
import Foundation
import Metal
import QuartzCore

@MainActor
final class ViewportMovie {
    let destination: URL
    let followBody: UInt32?
    private let staging: URL
    private let onFailure: (ViewportMovie, LabFailure) -> Void
    private var writer: AVAssetWriter?
    private var receiver: AVAssetWriterInput.PixelBufferReceiver?
    private var cache: CVMetalTextureCache?
    private var width = 0
    private var height = 0
    private var inFlight = 0
    private var draining: CheckedContinuation<Void, Never>?
    private var accepting = true
    private var failure: LabFailure?
    private var firstCapture: CFTimeInterval?
    private var lastCapture: CFTimeInterval = -.infinity
    private var lastFrame: CMTime?
    private let frameInterval = CMTime(value: 1, timescale: 30)

    init(destination: URL, followBody: UInt32?, onFailure: @escaping (ViewportMovie, LabFailure) -> Void) {
        self.destination = destination
        self.followBody = followBody
        self.onFailure = onFailure
        staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".impact-movie-\(UUID().uuidString).mp4")
    }

    private func start(source: MTLTexture, device: MTLDevice) throws {
        let scale = min(1, 1920 / Double(source.width), 1080 / Double(source.height))
        width = max(2, (Int(Double(source.width) * scale) / 2) * 2)
        height = max(2, (Int(Double(source.height) * scale) / 2) * 2)
        var newCache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &newCache) == kCVReturnSuccess else {
            throw LabFailure("Could not start Metal video capture.")
        }
        cache = newCache

        let writer = try AVAssetWriter(outputURL: staging, fileType: .mp4)
        self.writer = writer
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw LabFailure("This Mac could not create an H.264 video encoder.") }
        var attributes = CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
            size: CVImageSize(width: width, height: height), compatibility: .metalTexture
        )
        attributes.backing = .ioSurface
        receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: attributes)
        guard writer.startWriting() else {
            throw writer.error ?? LabFailure("Could not start writing the MP4.")
        }
        writer.startSession(atSourceTime: .zero)
    }

    // Retain the Core Video texture wrapper until Metal has finished writing the pixel buffer.
    private struct CapturedFrame: @unchecked Sendable {
        let pixels: CVReadOnlyPixelBuffer
        let texture: CVMetalTexture
    }

    func capture(_ source: MTLTexture, command: MTLCommandBuffer, pipeline: MTLRenderPipelineState, device: MTLDevice) {
        let now = CACurrentMediaTime()
        guard accepting, inFlight < 2, now - lastCapture >= frameInterval.seconds else { return }
        do {
            if writer == nil { try start(source: source, device: device) }
            guard let pool = receiver?.pixelBufferPool, let cache else {
                throw LabFailure("Could not allocate the MP4 frame buffer pool.")
            }
            let buffer = try pool.makeMutablePixelBuffer()
            var mapped: CVMetalTexture?
            let usage = [kCVMetalTextureUsage as String: MTLTextureUsage.renderTarget.rawValue] as CFDictionary
            let result = buffer.withUnsafeBuffer { pixels in
                CVMetalTextureCacheCreateTextureFromImage(nil, cache, pixels, usage, .bgra8Unorm,
                                                         width, height, 0, &mapped)
            }
            guard result == kCVReturnSuccess, let mapped, let target = CVMetalTextureGetTexture(mapped) else {
                throw LabFailure("Could not share the video frame with Metal.")
            }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
                throw LabFailure("Could not render the video frame.")
            }

            let sourceAspect = Float(source.width) / Float(source.height)
            let videoAspect = Float(width) / Float(height)
            var fit = SIMD2(max(1, videoAspect / sourceAspect), max(1, sourceAspect / videoAspect))
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(source, index: 0)
            encoder.setFragmentBytes(&fit, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()

            inFlight += 1
            lastCapture = now
            if firstCapture == nil { firstCapture = now }
            let frame = CapturedFrame(pixels: CVReadOnlyPixelBuffer(consume buffer), texture: mapped)
            command.addCompletedHandler { [self, frame] result in
                let error = result.error?.localizedDescription
                Task { @MainActor in complete(frame, time: now, error: error) }
            }
        } catch {
            fail(error)
        }
    }

    private func complete(_ frame: CapturedFrame, time: CFTimeInterval, error: String?) {
        defer {
            inFlight -= 1
            if inFlight == 0 {
                draining?.resume()
                draining = nil
            }
        }
        guard failure == nil, let receiver, let firstCapture else { return }
        if let error { fail(LabFailure(error)); return }
        let time = lastFrame == nil ? .zero : CMTime(seconds: time - firstCapture, preferredTimescale: 60_000)
        if let lastFrame, time <= lastFrame { return }
        do {
            if try receiver.appendImmediately(frame.pixels, with: time) { lastFrame = time }
        } catch {
            fail(error)
        }
    }

    func finish() async throws {
        accepting = false
        let stop = CACurrentMediaTime()
        if inFlight > 0 { await withCheckedContinuation { draining = $0 } }
        do {
            if let failure { throw failure }
            guard let writer, let receiver, let firstCapture, let lastFrame else {
                throw LabFailure("No viewport frames were recorded.")
            }
            let elapsed = CMTime(seconds: stop - firstCapture, preferredTimescale: 60_000)
            writer.endSession(atSourceTime: max(elapsed, lastFrame + frameInterval))
            receiver.finish()
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? LabFailure("Could not finish the MP4.") }
            // The save panel authorizes replacement. Keep an existing file until the whole movie has been written.
            if rename(staging.path, destination.path) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } catch {
            discard()
            throw error
        }
    }

    private func fail(_ error: Error) {
        guard failure == nil else { return }
        let notify = accepting
        let message = LabFailure(error.localizedDescription)
        failure = message
        accepting = false
        discard()
        if notify { Task { @MainActor in onFailure(self, message) } }
    }

    private func discard() {
        if writer?.status == .writing { writer?.cancelWriting() }
        try? FileManager.default.removeItem(at: staging)
    }
}
