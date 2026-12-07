// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import CoreGraphics
import Foundation

#if ENABLE_VIRTUAL_DISPLAY && canImport(CGVirtualDisplayBridge)
import CGVirtualDisplayBridge
#endif

public struct VirtualDisplayPreset: Sendable, Equatable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let logicalWidth: UInt32
    public let logicalHeight: UInt32
    public let hiDPI: Bool
    public let refreshRate: Double
    public let sizeInMillimeters: CGSize

    public init(
        id: String,
        name: String,
        logicalWidth: UInt32,
        logicalHeight: UInt32,
        hiDPI: Bool = true,
        refreshRate: Double = 60.0,
        sizeInMillimeters: CGSize
    ) {
        self.id = id
        self.name = name
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.hiDPI = hiDPI
        self.refreshRate = refreshRate
        self.sizeInMillimeters = sizeInMillimeters
    }

    public static let iPad11 = VirtualDisplayPreset(
        id: "ipad-11",
        name: "iPad 11\" (1194 × 834 HiDPI)",
        logicalWidth: 1194,
        logicalHeight: 834,
        hiDPI: true,
        refreshRate: 60.0,
        sizeInMillimeters: CGSize(width: 229, height: 160)
    )

    public static let iPad13 = VirtualDisplayPreset(
        id: "ipad-13",
        name: "iPad 13\" (1366 × 1024 HiDPI)",
        logicalWidth: 1366,
        logicalHeight: 1024,
        hiDPI: true,
        refreshRate: 60.0,
        sizeInMillimeters: CGSize(width: 263, height: 197)
    )

    public static let classic4x3 = VirtualDisplayPreset(
        id: "ipad-4x3",
        name: "Classic 4:3 (1024 × 768 HiDPI)",
        logicalWidth: 1024,
        logicalHeight: 768,
        hiDPI: true,
        refreshRate: 60.0,
        sizeInMillimeters: CGSize(width: 215, height: 161)
    )

    public static let widescreen16x10 = VirtualDisplayPreset(
        id: "wide-16x10",
        name: "16:10 Studio (1440 × 900 HiDPI)",
        logicalWidth: 1440,
        logicalHeight: 900,
        hiDPI: true,
        refreshRate: 60.0,
        sizeInMillimeters: CGSize(width: 280, height: 175)
    )

    public static let allPresets: [VirtualDisplayPreset] = [
        .iPad11,
        .iPad13,
        .classic4x3,
        .widescreen16x10
    ]
}

public enum VirtualDisplayError: Error, LocalizedError, Sendable {
    case disabledAtCompileTime
    case runtimeUnavailable
    case creationFailed

    public var errorDescription: String? {
        switch self {
        case .disabledAtCompileTime:
            return "Virtual display support was disabled in this build (ENABLE_VIRTUAL_DISPLAY is off)."
        case .runtimeUnavailable:
            return "CoreGraphics virtual display runtime classes are unavailable on this macOS version."
        case .creationFailed:
            return "Failed to initialize the virtual extended display."
        }
    }
}

@MainActor
public final class VirtualDisplayController {
    #if ENABLE_VIRTUAL_DISPLAY
    private var handle: GEVirtualDisplayHandle?
    #endif

    public private(set) var activeDisplayID: CGDirectDisplayID?
    public private(set) var activePreset: VirtualDisplayPreset?

    public init() {}

    public static var isSupported: Bool {
        #if ENABLE_VIRTUAL_DISPLAY
        return GEVirtualDisplayHandle.isRuntimeAvailable()
        #else
        return false
        #endif
    }

    @discardableResult
    public func createDisplay(
        preset: VirtualDisplayPreset,
        name: String = "GlassEasel Display",
        onTerminated: (@MainActor @Sendable () -> Void)? = nil
    ) throws -> CGDirectDisplayID {
        #if ENABLE_VIRTUAL_DISPLAY
        guard GEVirtualDisplayHandle.isRuntimeAvailable() else {
            throw VirtualDisplayError.runtimeUnavailable
        }

        destroyDisplay()

        guard let created = GEVirtualDisplayHandle(
            name: name,
            logicalWidth: preset.logicalWidth,
            logicalHeight: preset.logicalHeight,
            hiDPI: preset.hiDPI,
            refreshRate: preset.refreshRate,
            sizeInMillimeters: preset.sizeInMillimeters,
            terminationHandler: {
                Task { @MainActor in
                    onTerminated?()
                }
            }
        ) else {
            throw VirtualDisplayError.creationFailed
        }

        self.handle = created
        self.activeDisplayID = created.displayID
        self.activePreset = preset
        return created.displayID
        #else
        throw VirtualDisplayError.disabledAtCompileTime
        #endif
    }

    public func destroyDisplay() {
        #if ENABLE_VIRTUAL_DISPLAY
        handle?.invalidate()
        handle = nil
        #endif
        activeDisplayID = nil
        activePreset = nil
    }
}
