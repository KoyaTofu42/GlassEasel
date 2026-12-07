// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import AVFoundation
import CoreMedia
import Foundation
import GlassEaselProtocol

/// Hardware-accelerated zero-copy H.264 / HEVC video presenter feeding `AVSampleBufferDisplayLayer`.
@MainActor
final class VideoDecoder: ObservableObject {
    @Published private(set) var videoSize: CGSize = CGSize(width: 1920, height: 1080)

    private weak var displayLayer: AVSampleBufferDisplayLayer?
    private var formatDescription: CMVideoFormatDescription?
    private var activeCodec: VideoCodec?
    private var awaitingKeyframe: Bool = true

    func attach(layer: AVSampleBufferDisplayLayer) {
        displayLayer = layer
        layer.sampleBufferRenderer.flush()
    }

    func reset() {
        formatDescription = nil
        activeCodec = nil
        awaitingKeyframe = true
        displayLayer?.sampleBufferRenderer.flush(removingDisplayedImage: true)
    }

    func configure(_ config: VideoCodecConfig) {
        guard !config.parameterSets.isEmpty else { return }

        if let desc = Self.createFormatDescription(from: config) {
            formatDescription = desc
            activeCodec = config.codec
            videoSize = CGSize(width: CGFloat(config.width), height: CGFloat(config.height))
            awaitingKeyframe = true
            displayLayer?.sampleBufferRenderer.flush()
        }
    }

    func decodeAndDisplay(_ packet: VideoFramePacket) {
        guard let displayLayer, let formatDesc = formatDescription else { return }
        if awaitingKeyframe {
            guard packet.isKeyframe else { return }
            awaitingKeyframe = false
        }

        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed {
            renderer.flush()
            awaitingKeyframe = true
            return
        }

        guard let sampleBuffer = Self.makeSampleBuffer(
            payload: packet.nalPayload,
            formatDescription: formatDesc,
            ptsUs: packet.ptsUs,
            isKeyframe: packet.isKeyframe
        ) else {
            return
        }

        renderer.enqueue(sampleBuffer)
    }

    // MARK: - CoreMedia Builders

    private static func createFormatDescription(from config: VideoCodecConfig) -> CMVideoFormatDescription? {
        let count = config.parameterSets.count
        var sizes: [Int] = config.parameterSets.map { $0.count }
        var unmanagedBuffers: [UnsafeMutablePointer<UInt8>] = []
        unmanagedBuffers.reserveCapacity(count)

        for set in config.parameterSets {
            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: set.count)
            set.copyBytes(to: buf, count: set.count)
            unmanagedBuffers.append(buf)
        }
        defer {
            for buf in unmanagedBuffers {
                buf.deallocate()
            }
        }

        let pointers: [UnsafePointer<UInt8>] = unmanagedBuffers.map { UnsafePointer($0) }
        var formatDesc: CMVideoFormatDescription?

        let status: OSStatus = pointers.withUnsafeBufferPointer { ptrBuf in
            sizes.withUnsafeBufferPointer { sizeBuf in
                guard let basePtr = ptrBuf.baseAddress, let baseSizes = sizeBuf.baseAddress else {
                    return -1
                }
                if config.codec == .hevc {
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: count,
                        parameterSetPointers: basePtr,
                        parameterSetSizes: baseSizes,
                        nalUnitHeaderLength: 4,
                        extensions: nil,
                        formatDescriptionOut: &formatDesc
                    )
                } else {
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: count,
                        parameterSetPointers: basePtr,
                        parameterSetSizes: baseSizes,
                        nalUnitHeaderLength: 4,
                        extensions: nil,
                        formatDescriptionOut: &formatDesc
                    )
                }
            }
        }

        return (status == noErr) ? formatDesc : nil
    }

    private static func makeSampleBuffer(
        payload: Data,
        formatDescription: CMVideoFormatDescription,
        ptsUs: UInt64,
        isKeyframe: Bool
    ) -> CMSampleBuffer? {
        let length = payload.count
        guard length > 0 else { return nil }

        var blockBuffer: CMBlockBuffer?
        let allocStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: length,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: length,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard allocStatus == kCMBlockBufferNoErr, let blockBuffer else { return nil }

        let copyStatus = payload.withUnsafeBytes { rawBuf -> OSStatus in
            guard let base = rawBuf.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: length
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(ptsUs), timescale: 1_000_000),
            decodeTimeStamp: .invalid
        )
        var sampleSize = length
        var sampleBuffer: CMSampleBuffer?

        let createStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard createStatus == noErr, let sampleBuffer else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
            if !isKeyframe {
                CFDictionarySetValue(
                    dict,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
                )
            }
        }

        return sampleBuffer
    }
}
