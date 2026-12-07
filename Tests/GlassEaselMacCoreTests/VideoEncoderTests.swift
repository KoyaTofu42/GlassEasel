// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import CoreMedia
import CoreVideo
import Foundation
import GlassEaselMacCore
import GlassEaselProtocol
import Testing

private final class EncodeCollector: @unchecked Sendable {
    private let lock = NSLock()
    var configs: [VideoCodecConfig] = []
    var frames: [VideoFramePacket] = []

    func addConfig(_ config: VideoCodecConfig) {
        lock.lock()
        configs.append(config)
        lock.unlock()
    }

    func addFrame(_ frame: VideoFramePacket) {
        lock.lock()
        frames.append(frame)
        lock.unlock()
    }
}

@Suite("VideoToolbox Hardware Encoder")
struct VideoEncoderTests {

    @Test("H.264 hardware encoder emits SPS/PPS config and valid keyframe NAL payload")
    func h264HardwareEncode() throws {
        try runEncodeSmokeTest(codec: .h264, expectedMinParamSets: 2)
    }

    @Test("HEVC hardware encoder emits VPS/SPS/PPS config and valid keyframe NAL payload")
    func hevcHardwareEncode() throws {
        try runEncodeSmokeTest(codec: .hevc, expectedMinParamSets: 3)
    }

    private func runEncodeSmokeTest(codec: VideoCodec, expectedMinParamSets: Int) throws {
        let width = 640
        let height = 480

        let encoder = VideoEncoder()
        let collector = EncodeCollector()
        encoder.onEncodedConfig = { collector.addConfig($0) }
        encoder.onEncodedFrame = { collector.addFrame($0) }

        try encoder.configure(VideoEncoderConfiguration(
            width: width,
            height: height,
            codec: codec,
            expectedFPS: 60,
            averageBitrateBps: 4_000_000,
            maxKeyframeInterval: 60
        ))

        let pixelBuffer = try makeSyntheticNV12Buffer(width: width, height: height)
        for i in 0..<3 {
            let pts = CMTime(value: CMTimeValue(i), timescale: 60)
            try encoder.encode(pixelBuffer: pixelBuffer, presentationTimeStamp: pts)
        }
        encoder.flush()
        encoder.invalidate()

        #expect(!collector.configs.isEmpty)
        #expect(collector.configs[0].codec == codec)
        #expect(collector.configs[0].parameterSets.count >= expectedMinParamSets)
        #expect(collector.frames.count >= 1)
        #expect(collector.frames[0].isKeyframe)
        #expect(!collector.frames[0].nalPayload.isEmpty)
    }

    private func makeSyntheticNV12Buffer(width: Int, height: Int) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: CFDictionary = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ] as CFDictionary
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            attrs,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            throw VideoEncoderError.encodingFailed(status)
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
            memset(luma, 0x80, CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) * height)
        }
        if let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
            memset(chroma, 0x80, CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * (height / 2))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }
}
