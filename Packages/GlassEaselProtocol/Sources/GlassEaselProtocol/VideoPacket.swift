// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import Foundation

public enum VideoCodec: UInt8, Sendable, Equatable, Codable, CaseIterable, Identifiable {
    case h264 = 1
    case hevc = 2

    public var id: UInt8 { rawValue }

    public var displayName: String {
        switch self {
        case .h264: return "H.264"
        case .hevc: return "HEVC (H.265)"
        }
    }
}

/// Carries H.264 (SPS, PPS) or HEVC (VPS, SPS, PPS) parameter sets needed to construct `CMFormatDescription`.
public struct VideoCodecConfig: Sendable, Equatable {
    public let codec: VideoCodec
    public let width: UInt32
    public let height: UInt32
    public let parameterSets: [Data]

    public init(codec: VideoCodec, width: UInt32, height: UInt32, parameterSets: [Data]) {
        self.codec = codec
        self.width = width
        self.height = height
        self.parameterSets = parameterSets
    }

    public func encodeBinary() -> Data {
        let totalParamBytes = parameterSets.reduce(0) { $0 + 2 + $1.count }
        var data = Data(capacity: 10 + totalParamBytes)
        data.append(codec.rawValue)
        data.append(UInt8(min(parameterSets.count, Int(UInt8.max))))
        data.appendBigEndian(width)
        data.appendBigEndian(height)
        for set in parameterSets.prefix(Int(UInt8.max)) {
            data.appendBigEndian(UInt16(set.count))
            data.append(set)
        }
        return data
    }

    public static func decodeBinary(_ data: Data) throws -> VideoCodecConfig {
        guard data.count >= 10 else {
            throw WireProtocolError.malformedPayload("VideoCodecConfig truncated")
        }
        let rawCodec = data[data.startIndex]
        guard let codec = VideoCodec(rawValue: rawCodec) else {
            throw WireProtocolError.malformedPayload("Unknown VideoCodec \(rawCodec)")
        }
        let paramCount = Int(data[data.index(after: data.startIndex)])
        let width = data.readBigEndianUInt32(at: 2)
        let height = data.readBigEndianUInt32(at: 6)

        var offset = 10
        var sets: [Data] = []
        sets.reserveCapacity(paramCount)
        for _ in 0..<paramCount {
            guard data.count - offset >= 2 else {
                throw WireProtocolError.malformedPayload("VideoCodecConfig truncated parameter set length")
            }
            let len = Int(data.readBigEndianUInt16(at: offset))
            offset += 2
            guard data.count - offset >= len else {
                throw WireProtocolError.malformedPayload("VideoCodecConfig truncated parameter set body")
            }
            let start = data.index(data.startIndex, offsetBy: offset)
            let end = data.index(start, offsetBy: len)
            sets.append(Data(data[start..<end]))
            offset += len
        }
        return VideoCodecConfig(codec: codec, width: width, height: height, parameterSets: sets)
    }
}

/// Encoded H.264 / HEVC video access unit in AVCC/HVCC 4-byte length-prefixed NAL format.
public struct VideoFramePacket: Sendable, Equatable {
    public static let headerSize: Int = 14

    public let frameID: UInt32
    public let ptsUs: UInt64
    public let codec: VideoCodec
    public let isKeyframe: Bool
    public let nalPayload: Data

    public init(frameID: UInt32, ptsUs: UInt64, codec: VideoCodec, isKeyframe: Bool, nalPayload: Data) {
        self.frameID = frameID
        self.ptsUs = ptsUs
        self.codec = codec
        self.isKeyframe = isKeyframe
        self.nalPayload = nalPayload
    }

    public func encodeBinary() -> Data {
        var data = Data(capacity: Self.headerSize + nalPayload.count)
        data.appendBigEndian(frameID)
        data.appendBigEndian(ptsUs)
        data.append(codec.rawValue)
        data.append(isKeyframe ? 1 : 0)
        data.append(nalPayload)
        return data
    }

    public static func decodeBinary(_ data: Data) throws -> VideoFramePacket {
        guard data.count >= Self.headerSize else {
            throw WireProtocolError.malformedPayload("VideoFramePacket truncated")
        }
        let frameID = data.readBigEndianUInt32(at: 0)
        let ptsUs = data.readBigEndianUInt64(at: 4)
        let rawCodec = data[data.index(data.startIndex, offsetBy: 12)]
        guard let codec = VideoCodec(rawValue: rawCodec) else {
            throw WireProtocolError.malformedPayload("Unknown VideoCodec \(rawCodec)")
        }
        let isKeyframe = data[data.index(data.startIndex, offsetBy: 13)] != 0
        let payloadStart = data.index(data.startIndex, offsetBy: Self.headerSize)
        let nalPayload = Data(data[payloadStart...])
        return VideoFramePacket(
            frameID: frameID,
            ptsUs: ptsUs,
            codec: codec,
            isKeyframe: isKeyframe,
            nalPayload: nalPayload
        )
    }
}

// MARK: - Low-Latency UDP Video Fragmentation & Reassembly

public struct VideoUDPChunkHeader: Sendable, Equatable {
    public static let binarySize: Int = 20

    public static let flagKeyframe: UInt8 = 1 << 0
    public static let flagCodecConfig: UInt8 = 1 << 1

    public let frameID: UInt32
    public let chunkIndex: UInt16
    public let chunkCount: UInt16
    public let codec: VideoCodec
    public let flags: UInt8
    public let reserved: UInt16
    public let ptsUs: UInt64
}

public enum VideoUDPChunker {
    /// Splits an encoded video frame (or codec config) into MTU-safe UDP datagrams.
    public static func fragment(
        frameID: UInt32,
        ptsUs: UInt64,
        codec: VideoCodec,
        isKeyframe: Bool,
        isCodecConfig: Bool = false,
        payload: Data,
        maxPayloadPerChunk: Int = GlassEaselConstants.udpMaxChunkPayloadBytes
    ) -> [Data] {
        let chunkLimit = max(64, maxPayloadPerChunk)
        let totalChunks = max(1, (payload.count + chunkLimit - 1) / chunkLimit)
        guard totalChunks <= Int(UInt16.max) else { return [] }

        var flags: UInt8 = 0
        if isKeyframe { flags |= VideoUDPChunkHeader.flagKeyframe }
        if isCodecConfig { flags |= VideoUDPChunkHeader.flagCodecConfig }

        var datagrams: [Data] = []
        datagrams.reserveCapacity(totalChunks)

        for idx in 0..<totalChunks {
            let startOffset = idx * chunkLimit
            let endOffset = min(payload.count, startOffset + chunkLimit)
            let sliceStart = payload.index(payload.startIndex, offsetBy: startOffset)
            let sliceEnd = payload.index(payload.startIndex, offsetBy: endOffset)

            var datagram = Data(capacity: VideoUDPChunkHeader.binarySize + (endOffset - startOffset))
            datagram.appendBigEndian(frameID)
            datagram.appendBigEndian(UInt16(idx))
            datagram.appendBigEndian(UInt16(totalChunks))
            datagram.append(codec.rawValue)
            datagram.append(flags)
            datagram.appendBigEndian(UInt16(0))
            datagram.appendBigEndian(ptsUs)
            datagram.append(payload[sliceStart..<sliceEnd])
            datagrams.append(datagram)
        }
        return datagrams
    }
}

public enum VideoUDPReassemblyEvent: Sendable, Equatable {
    case codecConfig(VideoCodecConfig)
    case frame(VideoFramePacket)
    case frameDroppedRequestKeyframe(droppedFrameID: UInt32)
}

/// Low-latency reassembler that drops stale incomplete frames immediately rather than stalling.
public struct VideoUDPReassembler: Sendable {
    private struct AssemblyState: Sendable {
        let frameID: UInt32
        let ptsUs: UInt64
        let codec: VideoCodec
        let flags: UInt8
        let chunkCount: Int
        var chunks: [Data?]
        var receivedCount: Int
    }

    private var current: AssemblyState?
    private var lastCompletedFrameID: UInt32?

    public init() {}

    public mutating func reset() {
        current = nil
        lastCompletedFrameID = nil
    }

    public mutating func ingest(_ datagram: Data) throws -> [VideoUDPReassemblyEvent] {
        guard datagram.count >= VideoUDPChunkHeader.binarySize else {
            return []
        }

        let frameID = datagram.readBigEndianUInt32(at: 0)
        let chunkIndex = Int(datagram.readBigEndianUInt16(at: 4))
        let chunkCount = Int(datagram.readBigEndianUInt16(at: 6))
        let rawCodec = datagram[datagram.index(datagram.startIndex, offsetBy: 8)]
        let flags = datagram[datagram.index(datagram.startIndex, offsetBy: 9)]
        let ptsUs = datagram.readBigEndianUInt64(at: 12)

        guard let codec = VideoCodec(rawValue: rawCodec),
              chunkCount > 0,
              chunkIndex < chunkCount else {
            return []
        }

        let isConfig = (flags & VideoUDPChunkHeader.flagCodecConfig) != 0
        let bodyStart = datagram.index(datagram.startIndex, offsetBy: VideoUDPChunkHeader.binarySize)
        let body = Data(datagram[bodyStart...])

        // Codec config packets are small and independent of video frame ordering.
        if isConfig && chunkCount == 1 {
            let config = try VideoCodecConfig.decodeBinary(body)
            return [.codecConfig(config)]
        }

        var events: [VideoUDPReassemblyEvent] = []

        // Drop outdated packets for already completed or older frames.
        if let lastDone = lastCompletedFrameID, !isNewerFrame(frameID, than: lastDone) {
            return []
        }

        if let existing = current {
            if existing.frameID != frameID {
                if isNewerFrame(frameID, than: existing.frameID) {
                    // Previous frame never finished — drop it immediately and ask for a keyframe.
                    events.append(.frameDroppedRequestKeyframe(droppedFrameID: existing.frameID))
                    current = AssemblyState(
                        frameID: frameID,
                        ptsUs: ptsUs,
                        codec: codec,
                        flags: flags,
                        chunkCount: chunkCount,
                        chunks: Array(repeating: nil, count: chunkCount),
                        receivedCount: 0
                    )
                } else {
                    return []
                }
            }
        } else {
            if let lastDone = lastCompletedFrameID, frameID > lastDone &+ 1 {
                events.append(.frameDroppedRequestKeyframe(droppedFrameID: lastDone &+ 1))
            }
            current = AssemblyState(
                frameID: frameID,
                ptsUs: ptsUs,
                codec: codec,
                flags: flags,
                chunkCount: chunkCount,
                chunks: Array(repeating: nil, count: chunkCount),
                receivedCount: 0
            )
        }

        guard var state = current, chunkIndex < state.chunks.count else {
            return events
        }

        if state.chunks[chunkIndex] == nil {
            state.chunks[chunkIndex] = body
            state.receivedCount += 1
        }

        if state.receivedCount == state.chunkCount {
            let totalSize = state.chunks.reduce(0) { $0 + ($1?.count ?? 0) }
            var assembled = Data(capacity: totalSize)
            for part in state.chunks {
                if let part { assembled.append(part) }
            }
            current = nil
            lastCompletedFrameID = state.frameID

            if isConfig {
                let config = try VideoCodecConfig.decodeBinary(assembled)
                events.append(.codecConfig(config))
            } else {
                let packet = VideoFramePacket(
                    frameID: state.frameID,
                    ptsUs: state.ptsUs,
                    codec: state.codec,
                    isKeyframe: (state.flags & VideoUDPChunkHeader.flagKeyframe) != 0,
                    nalPayload: assembled
                )
                events.append(.frame(packet))
            }
        } else {
            current = state
        }

        return events
    }

    private func isNewerFrame(_ candidate: UInt32, than reference: UInt32) -> Bool {
        let diff = candidate &- reference
        return diff > 0 && diff < 0x8000_0000
    }
}
