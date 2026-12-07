// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import CoreGraphics
import Foundation

public struct DisplayDescriptor: Sendable, Equatable, Identifiable, Hashable {
    public let displayID: CGDirectDisplayID
    public let name: String
    public let bounds: CGRect
    public let isVirtual: Bool

    public var id: CGDirectDisplayID { displayID }

    public init(displayID: CGDirectDisplayID, name: String, bounds: CGRect, isVirtual: Bool = false) {
        self.displayID = displayID
        self.name = name
        self.bounds = bounds
        self.isVirtual = isVirtual
    }
}

public struct WindowDescriptor: Sendable, Equatable, Identifiable, Hashable {
    public let windowID: CGWindowID
    public let ownerPID: pid_t
    public let appName: String
    public let title: String
    public let frame: CGRect

    public var id: CGWindowID { windowID }

    public var displayTitle: String {
        title.isEmpty ? appName : "\(appName) — \(title)"
    }

    public var isCreativePriorityApp: Bool {
        let lower = appName.lowercased()
        return lower.contains("photocraft")
            || lower.contains("photoshop")
            || lower.contains("krita")
            || lower.contains("clip studio")
            || lower.contains("affinity")
            || lower.contains("pixelmator")
            || lower.contains("blender")
            || lower.contains("gimp")
    }

    public init(windowID: CGWindowID, ownerPID: pid_t, appName: String, title: String, frame: CGRect) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.appName = appName
        self.title = title
        self.frame = frame
    }
}

public enum CaptureSourceSelection: Sendable, Equatable, Hashable {
    case display(CGDirectDisplayID)
    case window(CGWindowID)
    /// Region is expressed in display-local coordinates relative to `displayID`'s origin.
    case region(displayID: CGDirectDisplayID, localRect: CGRect)
    case virtualDisplay(CGDirectDisplayID)
}

public struct ShareableContentSnapshot: Sendable {
    public let displays: [DisplayDescriptor]
    public let windows: [WindowDescriptor]

    public init(displays: [DisplayDescriptor], windows: [WindowDescriptor]) {
        self.displays = displays
        self.windows = windows
    }
}
