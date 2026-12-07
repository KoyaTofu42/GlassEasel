// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import Foundation

public enum StreamFitMode: String, Sendable, Equatable, Codable, CaseIterable, Identifiable {
    case aspectFit
    case aspectFill

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .aspectFit: return "Aspect Fit (No Distortion)"
        case .aspectFill: return "Aspect Fill (Crop Edges)"
        }
    }
}

public enum TransportKind: String, Sendable, Equatable, Codable {
    case usb
    case wifi

    public var displayName: String {
        switch self {
        case .usb: return "USB Wired"
        case .wifi: return "Wi-Fi"
        }
    }
}

public struct ClientHello: Sendable, Equatable, Codable {
    public var protocolVersion: UInt16
    public var deviceName: String
    public var screenPixelWidth: Int
    public var screenPixelHeight: Int
    public var screenScale: Double
    public var preferredCodec: VideoCodec
    /// Ephemeral UDP port on the iPad for receiving Wi-Fi video datagrams (0 when using USB video tunnel).
    public var udpVideoPort: UInt16

    public init(
        protocolVersion: UInt16 = GlassEaselConstants.protocolVersion,
        deviceName: String,
        screenPixelWidth: Int,
        screenPixelHeight: Int,
        screenScale: Double,
        preferredCodec: VideoCodec = .hevc,
        udpVideoPort: UInt16 = 0
    ) {
        self.protocolVersion = protocolVersion
        self.deviceName = deviceName
        self.screenPixelWidth = screenPixelWidth
        self.screenPixelHeight = screenPixelHeight
        self.screenScale = screenScale
        self.preferredCodec = preferredCodec
        self.udpVideoPort = udpVideoPort
    }
}

public struct HostStreamConfig: Sendable, Equatable, Codable {
    public var hostName: String
    public var sourceName: String
    public var videoWidth: Int
    public var videoHeight: Int
    public var codec: VideoCodec
    public var targetFPS: Int
    public var fitMode: StreamFitMode
    public var transport: TransportKind
    public var expressKeyLayout: ExpressKeyLayout

    public init(
        hostName: String,
        sourceName: String,
        videoWidth: Int,
        videoHeight: Int,
        codec: VideoCodec,
        targetFPS: Int,
        fitMode: StreamFitMode,
        transport: TransportKind,
        expressKeyLayout: ExpressKeyLayout
    ) {
        self.hostName = hostName
        self.sourceName = sourceName
        self.videoWidth = videoWidth
        self.videoHeight = videoHeight
        self.codec = codec
        self.targetFPS = targetFPS
        self.fitMode = fitMode
        self.transport = transport
        self.expressKeyLayout = expressKeyLayout
    }
}

public struct ExpressKeyModifiers: OptionSet, Sendable, Equatable, Hashable, Codable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let command = ExpressKeyModifiers(rawValue: 1 << 0)
    public static let shift   = ExpressKeyModifiers(rawValue: 1 << 1)
    public static let option  = ExpressKeyModifiers(rawValue: 1 << 2)
    public static let control = ExpressKeyModifiers(rawValue: 1 << 3)

    public var symbolString: String {
        var result = ""
        if contains(.control) { result += "⌃" }
        if contains(.option)  { result += "⌥" }
        if contains(.shift)   { result += "⇧" }
        if contains(.command) { result += "⌘" }
        return result
    }
}

public enum ExpressKeyBehavior: String, Sendable, Equatable, Codable, CaseIterable, Identifiable {
    /// Sends keyDown + keyUp when pressed.
    case tap
    /// Holds key/modifiers down while finger rests on the sidebar button, releases on lift.
    case hold
    /// Toggles the Apple Pencil pointer type between Pen and Eraser locally on the iPad.
    case toggleEraser

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tap: return "Tap Shortcut"
        case .hold: return "Hold (Momentary)"
        case .toggleEraser: return "Toggle Eraser Tip"
        }
    }
}

public struct ExpressKeyAction: Sendable, Equatable, Hashable, Codable {
    /// macOS Carbon/Quartz virtual key code (`nil` for pure modifier-only holds like `⌥` or `⇧`).
    public var keyCode: UInt16?
    public var modifiers: ExpressKeyModifiers
    public var behavior: ExpressKeyBehavior

    public init(
        keyCode: UInt16? = nil,
        modifiers: ExpressKeyModifiers = [],
        behavior: ExpressKeyBehavior = .tap
    ) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.behavior = behavior
    }
}

public struct ExpressKeyEvent: Sendable, Equatable, Codable {
    public var keyID: UUID
    public var isPressed: Bool
    public var action: ExpressKeyAction

    public init(keyID: UUID, isPressed: Bool, action: ExpressKeyAction) {
        self.keyID = keyID
        self.isPressed = isPressed
        self.action = action
    }
}

public struct KeyframeRequest: Sendable, Equatable, Codable {
    public var reason: String

    public init(reason: String) {
        self.reason = reason
    }
}

public struct PingPong: Sendable, Equatable, Codable {
    public var sequence: UInt32
    public var sentTimestampUs: UInt64

    public init(sequence: UInt32, sentTimestampUs: UInt64) {
        self.sequence = sequence
        self.sentTimestampUs = sentTimestampUs
    }
}
