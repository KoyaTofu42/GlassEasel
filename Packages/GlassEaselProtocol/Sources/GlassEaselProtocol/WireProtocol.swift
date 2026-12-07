// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import Foundation

public enum GlassEaselConstants {
    public static let protocolVersion: UInt16 = 1
    public static let frameMagic: UInt16 = 0x4745 // "GE"
    public static let frameHeaderSize: Int = 8
    public static let maxFramePayloadBytes: Int = 16 * 1024 * 1024 // 16 MiB safety cap

    public static let bonjourServiceType: String = "_glasseasel._tcp"
    public static let bonjourDomain: String = "local."

    /// Local TCP port opened on iPad for USB-tunneled control & stylus traffic (via usbmuxd).
    public static let usbControlPort: UInt16 = 24860
    /// Local TCP port opened on iPad for USB-tunneled H.264/HEVC video frames (via usbmuxd).
    public static let usbVideoPort: UInt16 = 24861

    /// Default UDP payload chunk limit to avoid IP fragmentation on Wi-Fi networks.
    public static let udpMaxChunkPayloadBytes: Int = 1200
}

public enum WireMessageType: UInt8, Sendable, Equatable {
    case hello = 1
    case streamConfig = 2
    case stylusBatch = 3
    case expressKeyEvent = 4
    case expressKeyLayout = 5
    case videoConfig = 6
    case videoFrame = 7
    case requestKeyframe = 8
    case ping = 9
    case pong = 10
}

public struct WireFrame: Sendable, Equatable {
    public let type: WireMessageType
    public let flags: UInt8
    public let payload: Data

    public init(type: WireMessageType, flags: UInt8 = 0, payload: Data) {
        self.type = type
        self.flags = flags
        self.payload = payload
    }

    public func encode() -> Data {
        var data = Data(capacity: GlassEaselConstants.frameHeaderSize + payload.count)
        data.appendBigEndian(GlassEaselConstants.frameMagic)
        data.append(type.rawValue)
        data.append(flags)
        data.appendBigEndian(UInt32(payload.count))
        data.append(payload)
        return data
    }

    public static func encodeJSON<T: Encodable>(_ value: T, type: WireMessageType, flags: UInt8 = 0) throws -> Data {
        let json = try JSONEncoder().encode(value)
        return WireFrame(type: type, flags: flags, payload: json).encode()
    }
}

public enum WireProtocolError: Error, Sendable, Equatable {
    case invalidMagic(UInt16)
    case unknownMessageType(UInt8)
    case payloadTooLarge(UInt32)
    case malformedPayload(String)
}

/// Incremental streaming parser for length-prefixed `WireFrame` packets over TCP / USB sockets.
public struct FrameDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
    }

    public mutating func append(_ chunk: Data) throws -> [WireFrame] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)

        var frames: [WireFrame] = []
        var offset = 0

        while buffer.count - offset >= GlassEaselConstants.frameHeaderSize {
            let magic = buffer.readBigEndianUInt16(at: offset)
            guard magic == GlassEaselConstants.frameMagic else {
                buffer.removeAll(keepingCapacity: false)
                throw WireProtocolError.invalidMagic(magic)
            }

            let rawType = buffer[buffer.index(buffer.startIndex, offsetBy: offset + 2)]
            let flags = buffer[buffer.index(buffer.startIndex, offsetBy: offset + 3)]
            let payloadLength = buffer.readBigEndianUInt32(at: offset + 4)

            guard payloadLength <= UInt32(GlassEaselConstants.maxFramePayloadBytes) else {
                buffer.removeAll(keepingCapacity: false)
                throw WireProtocolError.payloadTooLarge(payloadLength)
            }

            let totalSize = GlassEaselConstants.frameHeaderSize + Int(payloadLength)
            guard buffer.count - offset >= totalSize else {
                break
            }

            guard let msgType = WireMessageType(rawValue: rawType) else {
                offset += totalSize
                throw WireProtocolError.unknownMessageType(rawType)
            }

            let payloadStart = buffer.index(buffer.startIndex, offsetBy: offset + GlassEaselConstants.frameHeaderSize)
            let payloadEnd = buffer.index(payloadStart, offsetBy: Int(payloadLength))
            let payload = Data(buffer[payloadStart..<payloadEnd])
            frames.append(WireFrame(type: msgType, flags: flags, payload: payload))
            offset += totalSize
        }

        if offset > 0 {
            if offset == buffer.count {
                buffer.removeAll(keepingCapacity: true)
            } else {
                buffer.removeSubrange(0..<offset)
            }
        }

        return frames
    }
}

// MARK: - Big-Endian Data Helpers

extension Data {
    mutating func appendBigEndian(_ value: UInt16) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    mutating func appendBigEndian(_ value: UInt32) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    mutating func appendBigEndian(_ value: UInt64) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    mutating func appendBigEndianFloat(_ value: Float) {
        appendBigEndian(value.bitPattern)
    }

    func readBigEndianUInt16(at offset: Int) -> UInt16 {
        let base = index(startIndex, offsetBy: offset)
        return (UInt16(self[base]) << 8) | UInt16(self[index(after: base)])
    }

    func readBigEndianUInt32(at offset: Int) -> UInt32 {
        let base = index(startIndex, offsetBy: offset)
        let b0 = UInt32(self[base]) << 24
        let b1 = UInt32(self[index(base, offsetBy: 1)]) << 16
        let b2 = UInt32(self[index(base, offsetBy: 2)]) << 8
        let b3 = UInt32(self[index(base, offsetBy: 3)])
        return b0 | b1 | b2 | b3
    }

    func readBigEndianUInt64(at offset: Int) -> UInt64 {
        let hi = UInt64(readBigEndianUInt32(at: offset)) << 32
        let lo = UInt64(readBigEndianUInt32(at: offset + 4))
        return hi | lo
    }

    func readBigEndianFloat(at offset: Int) -> Float {
        Float(bitPattern: readBigEndianUInt32(at: offset))
    }
}
