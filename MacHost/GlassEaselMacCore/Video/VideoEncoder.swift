// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import CoreMedia
import CoreVideo
import Foundation
import GlassEaselProtocol
import VideoToolbox

public struct VideoEncoderConfiguration: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var codec: VideoCodec
    public var expectedFPS: Int
    public var averageBitrateBps: Int
    public var maxKeyframeInterval: Int

    public init(
        width: Int,
        height: Int,
        codec: VideoCodec = .hevc,
        expectedFPS: Int = 60,
        averageBitrateBps: Int = 18_000_000,
        maxKeyframeInterval: Int = 120
    ) {
        self.width = width
        self.height = height
        self.codec = codec
        self.expectedFPS = expectedFPS
        self.averageBitrateBps = averageBitrateBps
        self.maxKeyframeInterval = maxKeyframeInterval
    }
}

public enum VideoEncoderError: Error, LocalizedError, Sendable {
    case sessionCreationFailed(OSStatus)
    case encodingFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .sessionCreationFailed(let status):
            return "VideoToolbox compression session creation failed (OSStatus \(status))."
        case .encodingFailed(let status):
            return "VideoToolbox frame encode failed (OSStatus \(status))."
        }
    }
}

/// Hardware-accelerated low-latency H.264 / HEVC encoder using Apple VideoToolbox.
public final class VideoEncoder: @unchecked Sendable {
    private let lock = NSLock()
    private var session: VTCompressionSession?
    private var config: VideoEncoderConfiguration?
    private var frameCounter: UInt32 = 0
    private var pendingForceKeyframe: Bool = true
    private var lastEmittedConfig: VideoCodecConfig?

    public var onEncodedConfig: (@Sendable (VideoCodecConfig) -> Void)?
    public var onEncodedFrame: (@Sendable (VideoFramePacket) -> Void)?

    public init() {}

    deinit {
        invalidate()
    }

    public func configure(_ config: VideoEncoderConfiguration) throws {
        invalidate()

        let codecType: CMVideoCodecType = (config.codec == .hevc)
            ? kCMVideoCodecType_HEVC
            : kCMVideoCodecType_H264

        var newSession: VTCompressionSession?
        let encoderSpec: CFDictionary = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true
        ] as CFDictionary

        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(config.width),
            height: Int32(config.height),
            codecType: codecType,
            encoderSpecification: encoderSpec,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &newSession
        )

        guard status == noErr, let created = newSession else {
            throw VideoEncoderError.sessionCreationFailed(status)
        }

        // Low-latency real-time tuning (zero B-frame reordering).
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: config.expectedFPS))
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: config.averageBitrateBps))
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: config.maxKeyframeInterval))
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 2.0))

        let profileLevel: CFString = (config.codec == .hevc)
            ? kVTProfileLevel_HEVC_Main_AutoLevel
            : kVTProfileLevel_H264_High_AutoLevel
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ProfileLevel, value: profileLevel)

        VTCompressionSessionPrepareToEncodeFrames(created)

        lock.lock()
        self.session = created
        self.config = config
        self.frameCounter = 0
        self.pendingForceKeyframe = true
        self.lastEmittedConfig = nil
        lock.unlock()
    }

    public func requestKeyframe() {
        lock.lock()
        pendingForceKeyframe = true
        lock.unlock()
    }

    public func encode(pixelBuffer: CVPixelBuffer, presentationTimeStamp: CMTime) throws {
        lock.lock()
        guard let activeSession = session, let activeConfig = config else {
            lock.unlock()
            return
        }
        let forceIDR = pendingForceKeyframe
        if forceIDR {
            pendingForceKeyframe = false
        }
        lock.unlock()

        var frameProps: CFDictionary?
        if forceIDR {
            frameProps = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
        }

        let status = VTCompressionSessionEncodeFrame(
            activeSession,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: presentationTimeStamp,
            duration: .invalid,
            frameProperties: frameProps,
            infoFlagsOut: nil
        ) { [weak self] encodeStatus, _, sampleBuffer in
            guard encodeStatus == noErr, let self, let sampleBuffer else { return }
            self.handleEncodedSampleBuffer(sampleBuffer, config: activeConfig)
        }

        if status != noErr {
            throw VideoEncoderError.encodingFailed(status)
        }
    }

    public func flush() {
        lock.lock()
        let active = session
        lock.unlock()
        if let active {
            VTCompressionSessionCompleteFrames(active, untilPresentationTimeStamp: .invalid)
        }
    }

    public func invalidate() {
        lock.lock()
        let active = session
        session = nil
        config = nil
        lastEmittedConfig = nil
        lock.unlock()
        if let active {
            VTCompressionSessionInvalidate(active)
        }
    }

    private func handleEncodedSampleBuffer(_ sampleBuffer: CMSampleBuffer, config: VideoEncoderConfiguration) {
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }

        let isKeyframe: Bool = {
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
                  let first = attachments.first else {
                return true
            }
            let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
            return !notSync
        }()

        // Emit codec parameter sets on every keyframe (essential for UDP recovery and fresh joins).
        if isKeyframe,
           let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
           let paramSets = Self.extractParameterSets(from: formatDesc, codec: config.codec),
           !paramSets.isEmpty {
            let codecConfig = VideoCodecConfig(
                codec: config.codec,
                width: UInt32(config.width),
                height: UInt32(config.height),
                parameterSets: paramSets
            )
            lock.lock()
            self.lastEmittedConfig = codecConfig
            let configCallback = self.onEncodedConfig
            lock.unlock()
            configCallback?(codecConfig)
        }

        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var totalLength = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        let copyStatus = CMBlockBufferGetDataPointer(
            blockBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        )
        guard copyStatus == kCMBlockBufferNoErr, let dataPointer, totalLength > 0 else { return }

        let payload = Data(bytes: dataPointer, count: totalLength)
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let ptsUs: UInt64 = pts.isValid && pts.timescale > 0
            ? UInt64(max(0.0, CMTimeGetSeconds(pts) * 1_000_000.0))
            : UInt64(Date().timeIntervalSince1970 * 1_000_000.0)

        lock.lock()
        frameCounter &+= 1
        let frameID = frameCounter
        let frameCallback = self.onEncodedFrame
        lock.unlock()

        let packet = VideoFramePacket(
            frameID: frameID,
            ptsUs: ptsUs,
            codec: config.codec,
            isKeyframe: isKeyframe,
            nalPayload: payload
        )
        frameCallback?(packet)
    }

    private static func extractParameterSets(
        from formatDescription: CMFormatDescription,
        codec: VideoCodec
    ) -> [Data]? {
        var count: Int = 0
        if codec == .hevc {
            guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                formatDescription,
                parameterSetIndex: 0,
                parameterSetPointerOut: nil,
                parameterSetSizeOut: nil,
                parameterSetCountOut: &count,
                nalUnitHeaderLengthOut: nil
            ) == noErr else { return nil }
        } else {
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                formatDescription,
                parameterSetIndex: 0,
                parameterSetPointerOut: nil,
                parameterSetSizeOut: nil,
                parameterSetCountOut: &count,
                nalUnitHeaderLengthOut: nil
            ) == noErr else { return nil }
        }

        var result: [Data] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            var ptr: UnsafePointer<UInt8>?
            var size: Int = 0
            let status: OSStatus
            if codec == .hevc {
                status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    formatDescription,
                    parameterSetIndex: index,
                    parameterSetPointerOut: &ptr,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: nil
                )
            } else {
                status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    formatDescription,
                    parameterSetIndex: index,
                    parameterSetPointerOut: &ptr,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: nil
                )
            }
            if status == noErr, let ptr, size > 0 {
                result.append(Data(bytes: ptr, count: size))
            }
        }
        return result
    }
}
