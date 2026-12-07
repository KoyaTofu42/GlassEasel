// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import Foundation
import GlassEaselProtocol
import Testing

@Suite("WireProtocol & UDP Chunking")
struct WireProtocolTests {

    @Test("FrameDecoder reassembles fragmented and coalesced TCP chunks")
    func frameDecoderStreaming() throws {
        let frame1 = WireFrame(type: .ping, flags: 3, payload: Data([1, 2, 3, 4]))
        let frame2 = WireFrame(type: .requestKeyframe, flags: 0, payload: Data("recover".utf8))

        var combined = frame1.encode()
        combined.append(frame2.encode())

        var decoder = FrameDecoder()
        var decoded: [WireFrame] = []

        // Feed 3 bytes at a time to stress header & payload splits.
        var idx = 0
        while idx < combined.count {
            let end = min(combined.count, idx + 3)
            let chunk = Data(combined[idx..<end])
            decoded.append(contentsOf: try decoder.append(chunk))
            idx = end
        }

        #expect(decoded == [frame1, frame2])
    }

    @Test("FrameDecoder rejects invalid magic bytes")
    func frameDecoderInvalidMagic() {
        var decoder = FrameDecoder()
        let bad = Data([0xDE, 0xAD, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00])
        #expect(throws: WireProtocolError.invalidMagic(0xDEAD)) {
            _ = try decoder.append(bad)
        }
    }

    @Test("StylusBatch binary round-trip preserves pressure, tilt, rotation, and eraser tip")
    func stylusBatchBinaryRoundTrip() throws {
        let samples: [StylusSample] = [
            StylusSample(
                normalizedX: 0.25,
                normalizedY: 0.75,
                pressure: 0.625,
                tiltX: -0.45,
                tiltY: 0.82,
                rotation: 135.5,
                phase: .began,
                pointerType: .pen,
                timestampUs: 123_456_789_012
            ),
            StylusSample(
                normalizedX: 0.5,
                normalizedY: 0.5,
                pressure: 0.9,
                tiltX: 0.3,
                tiltY: -0.2,
                rotation: 270.0,
                phase: .moved,
                pointerType: .eraser,
                timestampUs: 123_456_793_178
            )
        ]

        let encoded = StylusBatch(samples: samples).encodeBinary()
        #expect(encoded.count == 2 + samples.count * StylusSample.binarySize)

        let decoded = try StylusBatch.decodeBinary(encoded)
        #expect(decoded.samples == samples)
    }

    @Test("VideoCodecConfig and VideoFramePacket binary round-trip")
    func videoPacketsRoundTrip() throws {
        let sps = Data([0x67, 0x64, 0x00, 0x28, 0xAC])
        let pps = Data([0x68, 0xEE, 0x3C, 0x80])
        let config = VideoCodecConfig(codec: .h264, width: 2388, height: 1668, parameterSets: [sps, pps])
        let decodedConfig = try VideoCodecConfig.decodeBinary(config.encodeBinary())
        #expect(decodedConfig == config)

        let payload = Data(repeating: 0xAB, count: 2048)
        let frame = VideoFramePacket(frameID: 42, ptsUs: 999_000, codec: .hevc, isKeyframe: true, nalPayload: payload)
        let decodedFrame = try VideoFramePacket.decodeBinary(frame.encodeBinary())
        #expect(decodedFrame == frame)
    }

    @Test("VideoUDPChunker and Reassembler handle out-of-order chunks and packet loss")
    func udpFragmentationAndLoss() throws {
        let payload = Data((0..<3000).map { UInt8($0 & 0xFF) })
        let chunks = VideoUDPChunker.fragment(
            frameID: 10,
            ptsUs: 1_000_000,
            codec: .hevc,
            isKeyframe: true,
            payload: payload,
            maxPayloadPerChunk: 1000
        )
        #expect(chunks.count == 3)

        var reassembler = VideoUDPReassembler()
        // Deliver out of order: chunk 2, chunk 0, chunk 1
        #expect(try reassembler.ingest(chunks[2]).isEmpty)
        #expect(try reassembler.ingest(chunks[0]).isEmpty)
        let events = try reassembler.ingest(chunks[1])
        #expect(events.count == 1)
        if case .frame(let pkt) = events[0] {
            #expect(pkt.frameID == 10)
            #expect(pkt.isKeyframe)
            #expect(pkt.nalPayload == payload)
        } else {
            Issue.record("Expected assembled video frame")
        }

        // Simulate incomplete frame 11 followed immediately by frame 12 -> must request keyframe.
        let frame11 = VideoUDPChunker.fragment(
            frameID: 11, ptsUs: 1_016_666, codec: .hevc, isKeyframe: false,
            payload: Data(repeating: 1, count: 2500), maxPayloadPerChunk: 1000
        )
        let frame12 = VideoUDPChunker.fragment(
            frameID: 12, ptsUs: 1_033_333, codec: .hevc, isKeyframe: false,
            payload: Data(repeating: 2, count: 500), maxPayloadPerChunk: 1000
        )

        #expect(try reassembler.ingest(frame11[0]).isEmpty)
        let lossEvents = try reassembler.ingest(frame12[0])
        #expect(lossEvents.contains(.frameDroppedRequestKeyframe(droppedFrameID: 11)))
        #expect(lossEvents.contains(where: {
            if case .frame(let p) = $0 { return p.frameID == 12 }
            return false
        }))
    }

    @Test("PhotoCraft Express Key preset encodes and decodes cleanly")
    func expressKeyPresetCodable() throws {
        let layout = ExpressKeyLayout.photoCraftDefault
        let data = try JSONEncoder().encode(layout)
        let decoded = try JSONDecoder().decode(ExpressKeyLayout.self, from: data)
        #expect(decoded == layout)
        #expect(decoded.presetName == "PhotoCraft")
        #expect(decoded.items.contains { $0.label == "Pan" && $0.action.behavior == .hold })
    }
}
