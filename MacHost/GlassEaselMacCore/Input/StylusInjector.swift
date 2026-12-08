// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import AppKit
import CoreGraphics
import Foundation
import GlassEaselProtocol

/// Synthesizes native macOS CoreGraphics tablet proximity & point events (`CGEvent`)
/// that AppKit translates into full `NSEvent` stylus events (pressure, tilt, rotation, eraser).
public final class StylusInjector: @unchecked Sendable {
    public static let virtualDeviceID: Int64 = 0x4745 // "GE"
    public static let virtualVendorID: Int64 = 0x4745
    public static let virtualTabletID: Int64 = 0x0001
    public static let virtualPointerID: Int64 = 0x0001

    /// Matches `NX_TABLET_CAPABILITY_*` bitmask in `<IOKit/hidsystem/IOLLEvent.h>`:
    /// deviceID | absX | absY | buttons | tiltX | tiltY | pressure | rotation.
    public static let capabilityMask: Int64 = 0x0001 | 0x0002 | 0x0004 | 0x0040 | 0x0080 | 0x0100 | 0x0400 | 0x2000

    private let lock = NSLock()
    private let eventSource: CGEventSource?
    private var inProximity: Bool = false
    private var activePointerType: StylusPointerType = .pen
    private var isTipDown: Bool = false
    private var lastScreenPoint: CGPoint?
    private var lastStrokeScreenPoint: CGPoint?
    private var lastClickPoint: CGPoint = .zero
    private var lastClickTimestamp: TimeInterval = 0
    private var clickCount: Int64 = 1
    private var proximityExitWorkItem: DispatchWorkItem?
    private let proximityQueue = DispatchQueue(label: "com.glasseasel.stylus.proximity", qos: .userInteractive)

    public init() {
        self.eventSource = CGEventSource(stateID: .hidSystemState)
    }

    /// Pure event builder (does not post to the OS) — used both for live dispatch and deterministic `NSEvent(cgEvent:)` unit tests.
    public func buildEvents(
        for sample: StylusSample,
        at screenPoint: CGPoint,
        modifierFlags: CGEventFlags = [],
        now: TimeInterval = CFAbsoluteTimeGetCurrent()
    ) -> [CGEvent] {
        lock.lock()
        defer { lock.unlock() }

        var events: [CGEvent] = []

        switch sample.phase {
        case .hoverExit:
            let anchorPoint = lastStrokeScreenPoint ?? lastScreenPoint ?? screenPoint
            if isTipDown {
                if let up = makeTabletMouseEvent(
                    type: .leftMouseUp,
                    point: anchorPoint,
                    sample: sample,
                    buttons: 0,
                    clickState: clickCount,
                    modifierFlags: modifierFlags
                ) {
                    events.append(up)
                }
                isTipDown = false
                lastStrokeScreenPoint = nil
            }
            if inProximity {
                if let exit = makeProximityEvent(entering: false, pointerType: activePointerType, at: anchorPoint) {
                    events.append(exit)
                }
                inProximity = false
            }
            return events

        case .hover:
            guard !isTipDown else { return [] }
            lastScreenPoint = screenPoint
            appendProximityTransitionIfNeeded(for: sample.pointerType, at: screenPoint, into: &events)
            var hoverSample = sample
            hoverSample.pressure = 0
            if let move = makeTabletMouseEvent(
                type: .mouseMoved,
                point: screenPoint,
                sample: hoverSample,
                buttons: 0,
                clickState: 0,
                modifierFlags: modifierFlags
            ) {
                events.append(move)
            }

        case .began:
            lastScreenPoint = screenPoint
            lastStrokeScreenPoint = screenPoint
            appendProximityTransitionIfNeeded(for: sample.pointerType, at: screenPoint, into: &events)
            updateClickCount(at: screenPoint, now: now)
            isTipDown = true
            if let down = makeTabletMouseEvent(
                type: .leftMouseDown,
                point: screenPoint,
                sample: sample,
                buttons: 1,
                clickState: clickCount,
                modifierFlags: modifierFlags
            ) {
                events.append(down)
            }

        case .moved:
            lastScreenPoint = screenPoint
            if isTipDown {
                lastStrokeScreenPoint = screenPoint
            }
            appendProximityTransitionIfNeeded(for: sample.pointerType, at: screenPoint, into: &events)
            let eventType: CGEventType = isTipDown ? .leftMouseDragged : .mouseMoved
            let buttons: Int64 = isTipDown ? 1 : 0
            if let drag = makeTabletMouseEvent(
                type: eventType,
                point: screenPoint,
                sample: sample,
                buttons: buttons,
                clickState: isTipDown ? clickCount : 0,
                modifierFlags: modifierFlags
            ) {
                events.append(drag)
            }

        case .ended, .cancelled:
            if isTipDown {
                let liftPoint = lastStrokeScreenPoint ?? screenPoint
                lastScreenPoint = liftPoint
                var upSample = sample
                upSample.pressure = 0
                if let up = makeTabletMouseEvent(
                    type: .leftMouseUp,
                    point: liftPoint,
                    sample: upSample,
                    buttons: 0,
                    clickState: clickCount,
                    modifierFlags: modifierFlags
                ) {
                    events.append(up)
                }
                isTipDown = false
                lastStrokeScreenPoint = nil
            }
        }

        return events
    }

    /// Synthesizes and posts `CGEvent`s to `.cghidEventTap`, scheduling a debounced proximity exit after pen lift
    /// to avoid per-stroke proximity churn in `winit`/PhotoCraft.
    public func inject(
        sample: StylusSample,
        at screenPoint: CGPoint,
        modifierFlags: CGEventFlags = []
    ) {
        cancelScheduledProximityExit()
        let events = buildEvents(for: sample, at: screenPoint, modifierFlags: modifierFlags)
        for event in events {
            event.post(tap: .cghidEventTap)
        }

        if sample.phase == .ended || sample.phase == .cancelled {
            scheduleProximityExit(at: screenPoint)
        }
    }

    /// Safely lifts any active stroke and exits proximity on client disconnect.
    public func resetState(at lastPoint: CGPoint = .zero) {
        cancelScheduledProximityExit()
        let cancelSample = StylusSample(
            normalizedX: 0,
            normalizedY: 0,
            pressure: 0,
            phase: .hoverExit
        )
        let events = buildEvents(for: cancelSample, at: lastPoint)
        for event in events {
            event.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Private Builders

    private func appendProximityTransitionIfNeeded(
        for pointerType: StylusPointerType,
        at point: CGPoint,
        into events: inout [CGEvent]
    ) {
        if inProximity && activePointerType != pointerType {
            if let exit = makeProximityEvent(entering: false, pointerType: activePointerType, at: point) {
                events.append(exit)
            }
            inProximity = false
        }
        if !inProximity {
            activePointerType = pointerType
            inProximity = true
            if let enter = makeProximityEvent(entering: true, pointerType: pointerType, at: point) {
                events.append(enter)
            }
        }
    }

    private func updateClickCount(at point: CGPoint, now: TimeInterval) {
        let doubleClickInterval = max(0.25, NSEvent.doubleClickInterval)
        let dx = point.x - lastClickPoint.x
        let dy = point.y - lastClickPoint.y
        let distance = hypot(dx, dy)

        if (now - lastClickTimestamp) <= doubleClickInterval && distance <= 8.0 {
            clickCount = min(clickCount + 1, 3)
        } else {
            clickCount = 1
        }
        lastClickPoint = point
        lastClickTimestamp = now
    }

    private func makeProximityEvent(
        entering: Bool,
        pointerType: StylusPointerType,
        at point: CGPoint
    ) -> CGEvent? {
        // Mouse-moved event with `.tabletProximity` subtype reliably translates via `NSEvent(cgEvent:)`
        // and macOS WindowServer without losing proximity fields.
        guard let event = CGEvent(
            mouseEventSource: eventSource,
            mouseType: .mouseMoved,
            mouseCursorPosition: point,
            mouseButton: .left
        ) else {
            return nil
        }

        event.setIntegerValueField(.mouseEventSubtype, value: Int64(CGEventMouseSubtype.tabletProximity.rawValue))
        event.setIntegerValueField(.tabletProximityEventVendorID, value: Self.virtualVendorID)
        event.setIntegerValueField(.tabletProximityEventTabletID, value: Self.virtualTabletID)
        event.setIntegerValueField(.tabletProximityEventPointerID, value: Self.virtualPointerID)
        event.setIntegerValueField(.tabletProximityEventDeviceID, value: Self.virtualDeviceID)
        event.setIntegerValueField(.tabletProximityEventSystemTabletID, value: 1)
        event.setIntegerValueField(.tabletProximityEventVendorPointerType, value: Int64(pointerType.rawValue))
        event.setIntegerValueField(.tabletProximityEventCapabilityMask, value: Self.capabilityMask)
        event.setIntegerValueField(.tabletProximityEventPointerType, value: Int64(pointerType.rawValue))
        event.setIntegerValueField(.tabletProximityEventEnterProximity, value: entering ? 1 : 0)
        return event
    }

    private func makeTabletMouseEvent(
        type: CGEventType,
        point: CGPoint,
        sample: StylusSample,
        buttons: Int64,
        clickState: Int64,
        modifierFlags: CGEventFlags
    ) -> CGEvent? {
        guard let event = CGEvent(
            mouseEventSource: eventSource,
            mouseType: type,
            mouseCursorPosition: point,
            mouseButton: .left
        ) else {
            return nil
        }

        let pressure = Double(min(max(sample.pressure, 0.0), 1.0))
        let tiltX = Double(min(max(sample.tiltX, -1.0), 1.0))
        let tiltY = Double(min(max(sample.tiltY, -1.0), 1.0))
        let rotation = Double(sample.rotation)

        event.flags = modifierFlags
        event.setIntegerValueField(.mouseEventSubtype, value: Int64(CGEventMouseSubtype.tabletPoint.rawValue))
        if clickState > 0 {
            event.setIntegerValueField(.mouseEventClickState, value: clickState)
        }

        // Set both tablet pressure and mouse pressure for broad compatibility across Cocoa, AppKit, and winit.
        event.setDoubleValueField(.mouseEventPressure, value: pressure)
        event.setDoubleValueField(.tabletEventPointPressure, value: pressure)
        event.setDoubleValueField(.tabletEventTiltX, value: tiltX)
        event.setDoubleValueField(.tabletEventTiltY, value: tiltY)
        event.setDoubleValueField(.tabletEventRotation, value: rotation)
        event.setIntegerValueField(.tabletEventPointButtons, value: buttons)
        event.setIntegerValueField(.tabletEventDeviceID, value: Self.virtualDeviceID)
        event.setIntegerValueField(.tabletEventPointX, value: Int64(point.x * 100.0))
        event.setIntegerValueField(.tabletEventPointY, value: Int64(point.y * 100.0))

        return event
    }

    private func cancelScheduledProximityExit() {
        lock.lock()
        let work = proximityExitWorkItem
        proximityExitWorkItem = nil
        lock.unlock()
        work?.cancel()
    }

    private func scheduleProximityExit(at point: CGPoint) {
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let shouldExit = self.inProximity && !self.isTipDown
            let pointer = self.activePointerType
            if shouldExit {
                self.inProximity = false
            }
            self.lock.unlock()

            if shouldExit {
                let livePoint = CGEvent(source: nil)?.location ?? point
                if let event = self.makeProximityEvent(entering: false, pointerType: pointer, at: livePoint) {
                    event.post(tap: .cghidEventTap)
                }
            }
        }
        lock.lock()
        proximityExitWorkItem?.cancel()
        proximityExitWorkItem = item
        lock.unlock()
        proximityQueue.asyncAfter(deadline: .now() + 0.5, execute: item)
    }
}
