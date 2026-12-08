// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import AppKit
import CoreGraphics
import GlassEaselMacCore
import GlassEaselProtocol
import Testing

@Suite("StylusInjector CGEvent -> NSEvent Translation")
struct StylusInjectorTests {

    @Test("Synthetic stroke populates AppKit NSEvent tabletProximity, pressure, tilt, rotation, and modifiers")
    func syntheticStrokeTranslatesToNSEvent() {
        let injector = StylusInjector()
        let startPoint = CGPoint(x: 420, y: 310)

        let downSample = StylusSample(
            normalizedX: 0.5,
            normalizedY: 0.5,
            pressure: 0.72,
            tiltX: 0.35,
            tiltY: -0.55,
            rotation: 45.0,
            phase: .began,
            pointerType: .pen
        )

        let events = injector.buildEvents(
            for: downSample,
            at: startPoint,
            modifierFlags: [.maskShift, .maskAlternate],
            now: 100.0
        )

        // Expect [tabletProximity enter, leftMouseDown with tabletPoint subtype].
        #expect(events.count == 2)

        guard let proximityNS = NSEvent(cgEvent: events[0]),
              let downNS = NSEvent(cgEvent: events[1]) else {
            Issue.record("Failed to convert synthetic CGEvent into NSEvent")
            return
        }

        #expect(proximityNS.subtype == .tabletProximity)
        #expect(proximityNS.isEnteringProximity == true)
        #expect(proximityNS.pointingDeviceType == .pen)
        #expect(proximityNS.deviceID == Int(StylusInjector.virtualDeviceID))
        #expect(proximityNS.capabilityMask == Int(StylusInjector.capabilityMask))

        #expect(downNS.type == .leftMouseDown)
        #expect(downNS.subtype == .tabletPoint)
        #expect(abs(Double(downNS.pressure) - 0.72) < 0.01)
        #expect(abs(Double(downNS.tilt.x) - 0.35) < 0.01)
        #expect(abs(Double(downNS.tilt.y) - (-0.55)) < 0.01)
        #expect(abs(Double(downNS.rotation) - 45.0) < 0.1)
        #expect(downNS.deviceID == Int(StylusInjector.virtualDeviceID))
        #expect(downNS.modifierFlags.contains(.shift))
        #expect(downNS.modifierFlags.contains(.option))

        // Drag sample should NOT re-emit proximity enter.
        let dragSample = StylusSample(
            normalizedX: 0.52,
            normalizedY: 0.51,
            pressure: 0.90,
            tiltX: 0.40,
            tiltY: -0.50,
            rotation: 60.0,
            phase: .moved,
            pointerType: .pen
        )
        let dragEvents = injector.buildEvents(for: dragSample, at: CGPoint(x: 440, y: 320), now: 100.01)
        #expect(dragEvents.count == 1)
        let dragNS = NSEvent(cgEvent: dragEvents[0])
        #expect(dragNS?.type == .leftMouseDragged)
        #expect(abs(Double(dragNS?.pressure ?? 0) - 0.90) < 0.01)

        // Lifting pen emits leftMouseUp with zero pressure.
        let upEvents = injector.buildEvents(
            for: StylusSample(normalizedX: 0.52, normalizedY: 0.51, pressure: 0, phase: .ended),
            at: CGPoint(x: 440, y: 320),
            now: 100.02
        )
        #expect(upEvents.count == 1)
        let upNS = NSEvent(cgEvent: upEvents[0])
        #expect(upNS?.type == .leftMouseUp)
        #expect(upNS?.pressure == 0)
    }

    @Test("Switching from Pen to Eraser emits proximity exit for Pen and enter for Eraser")
    func pointerTypeSwitchEmitsProximityTransition() {
        let injector = StylusInjector()
        let pt = CGPoint(x: 200, y: 200)

        _ = injector.buildEvents(
            for: StylusSample(normalizedX: 0.2, normalizedY: 0.2, pressure: 0, phase: .hover, pointerType: .pen),
            at: pt
        )

        let switchEvents = injector.buildEvents(
            for: StylusSample(normalizedX: 0.2, normalizedY: 0.2, pressure: 0.5, phase: .began, pointerType: .eraser),
            at: pt
        )

        // Expect: proximity exit (.pen), proximity enter (.eraser), leftMouseDown.
        #expect(switchEvents.count == 3)
        let exitNS = NSEvent(cgEvent: switchEvents[0])
        let enterNS = NSEvent(cgEvent: switchEvents[1])
        #expect(exitNS?.isEnteringProximity == false)
        #expect(exitNS?.pointingDeviceType == .pen)
        #expect(enterNS?.isEnteringProximity == true)
        #expect(enterNS?.pointingDeviceType == .eraser)
    }

    @Test("Anchors leftMouseUp to last stroke point, ignores mid-stroke hover, and prevents hoverExit(0, 0) warp")
    func anchorsLiftAndPreventsHoverWarp() {
        let injector = StylusInjector()
        let downPt = CGPoint(x: 300, y: 250)
        let dragPt = CGPoint(x: 340, y: 260)
        let noisyEndPt = CGPoint(x: 390, y: 180)

        _ = injector.buildEvents(
            for: StylusSample(normalizedX: 0.3, normalizedY: 0.3, pressure: 0.5, phase: .began),
            at: downPt
        )
        _ = injector.buildEvents(
            for: StylusSample(normalizedX: 0.34, normalizedY: 0.31, pressure: 0.6, phase: .moved),
            at: dragPt
        )

        // Hover while tip is down must emit zero events.
        let racedHover = injector.buildEvents(
            for: StylusSample(normalizedX: 0.5, normalizedY: 0.5, pressure: 0, phase: .hover),
            at: CGPoint(x: 500, y: 500)
        )
        #expect(racedHover.isEmpty)

        // Ended with displaced coordinate must still post leftMouseUp at last drag point (340, 260).
        let upEvents = injector.buildEvents(
            for: StylusSample(normalizedX: 0.39, normalizedY: 0.18, pressure: 0, phase: .ended),
            at: noisyEndPt
        )
        #expect(upEvents.count == 1)
        #expect(upEvents[0].location == dragPt)

        // Subsequent hoverExit with (0, 0) must anchor proximity exit to last valid point (340, 260), not (0, 0).
        let exitEvents = injector.buildEvents(
            for: StylusSample(normalizedX: 0, normalizedY: 0, pressure: 0, phase: .hoverExit),
            at: .zero
        )
        #expect(exitEvents.count == 1)
        #expect(exitEvents[0].location == dragPt)
    }
}
