// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import ScreenCaptureKit

public enum ScreenCaptureError: Error, LocalizedError, Sendable {
    case sourceNotFound(String)
    case emptyRegion

    public var errorDescription: String? {
        switch self {
        case .sourceNotFound(let desc):
            return "Capture source not found: \(desc)"
        case .emptyRegion:
            return "Selected capture region has zero area."
        }
    }
}

public struct CaptureStreamInfo: Sendable, Equatable {
    public let sourceName: String
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let initialScreenRect: CGRect

    public init(sourceName: String, pixelWidth: Int, pixelHeight: Int, initialScreenRect: CGRect) {
        self.sourceName = sourceName
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.initialScreenRect = initialScreenRect
    }
}

/// Manages `SCStream` capture for displays, individual app windows (such as PhotoCraft),
/// cropped screen regions, and optional virtual extended displays.
public final class ScreenCaptureEngine: NSObject, @unchecked Sendable {
    private let captureQueue = DispatchQueue(label: "com.glasseasel.capture", qos: .userInteractive)
    private let stateLock = NSLock()

    private var stream: SCStream?
    private var activeSelection: CaptureSourceSelection?
    private var cachedScreenRect: CGRect = .zero
    private var trackedWindowID: CGWindowID?
    private var trackedWindowPID: pid_t?
    private var lastBoundsPollTime: CFAbsoluteTime = 0

    public var onVideoSample: (@Sendable (CVPixelBuffer, CMTime) -> Void)?
    public var onStreamError: (@Sendable (Error) -> Void)?

    public override init() {
        super.init()
    }

    public static func fetchShareableContent(
        virtualDisplayID: CGDirectDisplayID? = nil
    ) async throws -> ShareableContentSnapshot {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)

        let displays: [DisplayDescriptor] = content.displays.enumerated().map { idx, display in
            let isVirt = (virtualDisplayID != nil && display.displayID == virtualDisplayID)
            let screenName = NSScreen.screens
                .first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == display.displayID }?
                .localizedName
            let label = isVirt ? "GlassEasel Virtual Display" : (screenName ?? "Display \(idx + 1)")
            return DisplayDescriptor(
                displayID: display.displayID,
                name: label,
                bounds: CGDisplayBounds(display.displayID),
                isVirtual: isVirt
            )
        }

        let currentPID = ProcessInfo.processInfo.processIdentifier
        let rawWindows: [WindowDescriptor] = content.windows.compactMap { window in
            guard window.isOnScreen,
                  window.frame.width >= 120,
                  window.frame.height >= 120,
                  let app = window.owningApplication,
                  app.processID != currentPID,
                  !app.applicationName.isEmpty else {
                return nil
            }
            return WindowDescriptor(
                windowID: window.windowID,
                ownerPID: app.processID,
                appName: app.applicationName,
                title: window.title ?? "",
                frame: window.frame
            )
        }

        // Put PhotoCraft and other drawing apps at the top of the picker.
        let sortedWindows = rawWindows.sorted { lhs, rhs in
            if lhs.isCreativePriorityApp != rhs.isCreativePriorityApp {
                return lhs.isCreativePriorityApp
            }
            if lhs.appName != rhs.appName {
                return lhs.appName.localizedCaseInsensitiveCompare(rhs.appName) == .orderedAscending
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }

        return ShareableContentSnapshot(displays: displays, windows: sortedWindows)
    }

    public func startCapture(
        selection: CaptureSourceSelection,
        maxOutputWidth: Int = 2560,
        maxOutputHeight: Int = 1920,
        targetFPS: Int = 60,
        showsCursor: Bool = true
    ) async throws -> CaptureStreamInfo {
        await stopCapture()

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)

        let filter: SCContentFilter
        let sourceName: String
        let screenRect: CGRect
        var sourceCropRect: CGRect?
        var windowIDToTrack: CGWindowID?
        var windowPIDToTrack: pid_t?
        let scaleFactor: CGFloat

        switch selection {
        case .display(let displayID), .virtualDisplay(let displayID):
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw ScreenCaptureError.sourceNotFound("Display \(displayID)")
            }
            filter = SCContentFilter(display: display, excludingWindows: [])
            screenRect = CGDisplayBounds(displayID)
            scaleFactor = Self.backingScale(for: displayID)
            sourceName = (selection == .virtualDisplay(displayID)) ? "GlassEasel Virtual Display" : "Display \(displayID)"

        case .region(let displayID, let localRect):
            guard localRect.width >= 32, localRect.height >= 32 else {
                throw ScreenCaptureError.emptyRegion
            }
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw ScreenCaptureError.sourceNotFound("Display \(displayID)")
            }
            filter = SCContentFilter(display: display, excludingWindows: [])
            let displayBounds = CGDisplayBounds(displayID)
            sourceCropRect = localRect
            screenRect = CGRect(
                x: displayBounds.minX + localRect.minX,
                y: displayBounds.minY + localRect.minY,
                width: localRect.width,
                height: localRect.height
            )
            scaleFactor = Self.backingScale(for: displayID)
            sourceName = "Region (\(Int(localRect.width))×\(Int(localRect.height)))"

        case .window(let windowID):
            guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
                throw ScreenCaptureError.sourceNotFound("Window \(windowID)")
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            screenRect = window.frame
            windowIDToTrack = window.windowID
            windowPIDToTrack = window.owningApplication?.processID
            scaleFactor = Self.backingScale(forPoint: CGPoint(x: window.frame.midX, y: window.frame.midY))
            let appName = window.owningApplication?.applicationName ?? "Window"
            sourceName = window.title.flatMap { $0.isEmpty ? nil : "\(appName) — \($0)" } ?? appName
        }

        let desiredPixels = Self.clampedEvenDimensions(
            logicalSize: screenRect.size,
            scale: scaleFactor,
            maxWidth: maxOutputWidth,
            maxHeight: maxOutputHeight
        )

        let config = SCStreamConfiguration()
        config.width = desiredPixels.width
        config.height = desiredPixels.height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(15, targetFPS)))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        config.queueDepth = 2
        config.showsCursor = showsCursor
        if let crop = sourceCropRect {
            config.sourceRect = crop
        }

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
        try await newStream.startCapture()

        stateLock.withLock {
            self.stream = newStream
            self.activeSelection = selection
            self.cachedScreenRect = screenRect
            self.trackedWindowID = windowIDToTrack
            self.trackedWindowPID = windowPIDToTrack
            self.lastBoundsPollTime = CFAbsoluteTimeGetCurrent()
        }

        return CaptureStreamInfo(
            sourceName: sourceName,
            pixelWidth: desiredPixels.width,
            pixelHeight: desiredPixels.height,
            initialScreenRect: screenRect
        )
    }

    public func stopCapture() async {
        let active = stateLock.withLock { () -> SCStream? in
            let current = stream
            stream = nil
            activeSelection = nil
            trackedWindowID = nil
            trackedWindowPID = nil
            return current
        }

        if let active {
            try? await active.stopCapture()
        }
    }

    /// Returns the up-to-date global Quartz screen rect for mapping normalized stylus coords.
    /// For Window capture, refreshes bounds periodically via `CGWindowListCopyWindowInfo`.
    public func currentTargetScreenRect() -> CGRect {
        stateLock.lock()
        let winID = trackedWindowID
        let cached = cachedScreenRect
        let now = CFAbsoluteTimeGetCurrent()
        let shouldPoll = (winID != nil) && (now - lastBoundsPollTime > 0.15)
        if shouldPoll {
            lastBoundsPollTime = now
        }
        stateLock.unlock()

        if let winID, shouldPoll, let liveFrame = Self.queryWindowBounds(windowID: winID) {
            stateLock.lock()
            cachedScreenRect = liveFrame
            stateLock.unlock()
            return liveFrame
        }
        return cached
    }

    /// Brings the captured window's owning application to the front (helpful when starting a stroke in PhotoCraft).
    public func activateTrackedWindowAppIfNeeded() {
        stateLock.lock()
        let pid = trackedWindowPID
        stateLock.unlock()
        guard let pid else { return }
        DispatchQueue.main.async {
            if let app = NSRunningApplication(processIdentifier: pid), !app.isActive {
                app.activate(options: [])
            }
        }
    }

    private static func queryWindowBounds(windowID: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let entry = list.first,
              let boundsDict = entry[kCGWindowBounds as String] as? [String: Any] else {
            return nil
        }
        return CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
    }

    private static func backingScale(for displayID: CGDirectDisplayID) -> CGFloat {
        if let mode = CGDisplayCopyDisplayMode(displayID), mode.width > 0 {
            let ratio = CGFloat(mode.pixelWidth) / CGFloat(mode.width)
            if ratio >= 1.0 { return ratio }
        }
        return 2.0
    }

    private static func backingScale(forPoint point: CGPoint) -> CGFloat {
        var displayCount: UInt32 = 0
        var displayID: CGDirectDisplayID = CGMainDisplayID()
        let err = CGGetDisplaysWithPoint(point, 1, &displayID, &displayCount)
        if err == .success && displayCount > 0 {
            return backingScale(for: displayID)
        }
        return 2.0
    }

    /// Computes even pixel dimensions (required by H.264/HEVC NV12 encoders) preserving aspect ratio.
    public static func clampedEvenDimensions(
        logicalSize: CGSize,
        scale: CGFloat,
        maxWidth: Int,
        maxHeight: Int
    ) -> (width: Int, height: Int) {
        let rawW = max(2.0, logicalSize.width * scale)
        let rawH = max(2.0, logicalSize.height * scale)
        let downscale = min(1.0, min(CGFloat(maxWidth) / rawW, CGFloat(maxHeight) / rawH))
        let w = max(64, (Int(round(rawW * downscale)) / 2) * 2)
        let h = max(64, (Int(round(rawH * downscale)) / 2) * 2)
        return (w, h)
    }
}

extension ScreenCaptureEngine: SCStreamOutput, SCStreamDelegate {
    public func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .screen, sampleBuffer.isValid else { return }

        // Ignore idle/blank status frames emitted by ScreenCaptureKit.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let statusRaw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw),
           status != .complete {
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        onVideoSample?(pixelBuffer, pts)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStreamError?(error)
    }
}
