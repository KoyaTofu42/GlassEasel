// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import Foundation

public enum StylusPhase: UInt8, Sendable, Equatable, Codable {
    case hover = 0
    case began = 1
    case moved = 2
    case ended = 3
    case cancelled = 4
    case hoverExit = 5
}

/// Maps directly to macOS `NX_TABLET_POINTER_*` values (`1` = pen, `3` = eraser).
public enum StylusPointerType: UInt8, Sendable, Equatable, Codable {
    case pen = 1
    case eraser = 3
}

/// Compact 34-byte binary sample representing a single Apple Pencil point (240Hz coalesced).
public struct StylusSample: Sendable, Equatable {
    public static let binarySize: Int = 34

    /// Normalized horizontal coordinate in `[0, 1]` inside the streamed video frame.
    public var normalizedX: Float
    /// Normalized vertical coordinate in `[0, 1]` inside the streamed video frame (top = 0, bottom = 1).
    public var normalizedY: Float
    /// Normalized pen tip pressure in `[0, 1]`.
    public var pressure: Float
    /// Horizontal tilt in `[-1, 1]` (`+1` tilted right).
    public var tiltX: Float
    /// Vertical tilt in `[-1, 1]` (`+1` tilted toward top of tablet, AppKit convention).
    public var tiltY: Float
    /// Barrel rotation in `[0, 360)` degrees (Apple Pencil Pro roll).
    public var rotation: Float
    public var phase: StylusPhase
    public var pointerType: StylusPointerType
    /// Client monotonic timestamp in microseconds.
    public var timestampUs: UInt64

    public init(
        normalizedX: Float,
        normalizedY: Float,
        pressure: Float,
        tiltX: Float = 0,
        tiltY: Float = 0,
        rotation: Float = 0,
        phase: StylusPhase,
        pointerType: StylusPointerType = .pen,
        timestampUs: UInt64 = 0
    ) {
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
        self.pressure = pressure
        self.tiltX = tiltX
        self.tiltY = tiltY
        self.rotation = rotation
        self.phase = phase
        self.pointerType = pointerType
        self.timestampUs = timestampUs
    }

    public func appendBinary(to data: inout Data) {
        data.appendBigEndianFloat(normalizedX)
        data.appendBigEndianFloat(normalizedY)
        data.appendBigEndianFloat(pressure)
        data.appendBigEndianFloat(tiltX)
        data.appendBigEndianFloat(tiltY)
        data.appendBigEndianFloat(rotation)
        data.append(phase.rawValue)
        data.append(pointerType.rawValue)
        data.appendBigEndian(timestampUs)
    }

    public static func decodeBinary(from data: Data, at offset: Int) throws -> StylusSample {
        guard data.count - offset >= binarySize else {
            throw WireProtocolError.malformedPayload("Truncated StylusSample")
        }
        let x = data.readBigEndianFloat(at: offset)
        let y = data.readBigEndianFloat(at: offset + 4)
        let pressure = data.readBigEndianFloat(at: offset + 8)
        let tiltX = data.readBigEndianFloat(at: offset + 12)
        let tiltY = data.readBigEndianFloat(at: offset + 16)
        let rotation = data.readBigEndianFloat(at: offset + 20)
        let rawPhase = data[data.index(data.startIndex, offsetBy: offset + 24)]
        let rawPointer = data[data.index(data.startIndex, offsetBy: offset + 25)]
        let timestampUs = data.readBigEndianUInt64(at: offset + 26)

        guard let phase = StylusPhase(rawValue: rawPhase) else {
            throw WireProtocolError.malformedPayload("Invalid StylusPhase \(rawPhase)")
        }
        let pointerType = StylusPointerType(rawValue: rawPointer) ?? .pen

        return StylusSample(
            normalizedX: x,
            normalizedY: y,
            pressure: pressure,
            tiltX: tiltX,
            tiltY: tiltY,
            rotation: rotation,
            phase: phase,
            pointerType: pointerType,
            timestampUs: timestampUs
        )
    }
}

/// Zero-JSON binary batch of coalesced stylus samples sent inside one `WireFrame(.stylusBatch)`.
public struct StylusBatch: Sendable, Equatable {
    public var samples: [StylusSample]

    public init(samples: [StylusSample]) {
        self.samples = samples
    }

    public func encodeBinary() -> Data {
        let count = min(samples.count, Int(UInt16.max))
        var data = Data(capacity: 2 + count * StylusSample.binarySize)
        data.appendBigEndian(UInt16(count))
        for i in 0..<count {
            samples[i].appendBinary(to: &data)
        }
        return data
    }

    public static func decodeBinary(_ data: Data) throws -> StylusBatch {
        guard data.count >= 2 else {
            throw WireProtocolError.malformedPayload("StylusBatch missing sample count")
        }
        let count = Int(data.readBigEndianUInt16(at: 0))
        let expectedBytes = 2 + count * StylusSample.binarySize
        guard data.count >= expectedBytes else {
            throw WireProtocolError.malformedPayload("StylusBatch expected \(expectedBytes) bytes, got \(data.count)")
        }
        var samples: [StylusSample] = []
        samples.reserveCapacity(count)
        var offset = 2
        for _ in 0..<count {
            samples.append(try StylusSample.decodeBinary(from: data, at: offset))
            offset += StylusSample.binarySize
        }
        return StylusBatch(samples: samples)
    }
}
