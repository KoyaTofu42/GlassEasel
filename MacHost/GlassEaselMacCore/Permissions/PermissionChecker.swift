// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

public struct HostPermissionStatus: Sendable, Equatable {
    public let accessibilityGranted: Bool
    public let screenRecordingGranted: Bool

    public var allGranted: Bool {
        accessibilityGranted && screenRecordingGranted
    }

    public init(accessibilityGranted: Bool, screenRecordingGranted: Bool) {
        self.accessibilityGranted = accessibilityGranted
        self.screenRecordingGranted = screenRecordingGranted
    }
}

public enum PermissionChecker {
    public static func currentStatus() -> HostPermissionStatus {
        HostPermissionStatus(
            accessibilityGranted: AXIsProcessTrusted(),
            screenRecordingGranted: CGPreflightScreenCaptureAccess()
        )
    }

    @discardableResult
    public static func requestAccessibilityPrompt() -> Bool {
        // Avoid Swift 6 global-concurrency warning on C global kAXTrustedCheckOptionPrompt.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    @discardableResult
    public static func requestScreenRecordingPrompt() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
