// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import Foundation
import GlassEaselProtocol
import Testing

@Suite("StylusStrokeStabilizer Pen-Lift & Hover Filtering")
struct StylusStrokeStabilizerTests {

    @Test("Trims random-direction lift-off hook and anchors ended event to intended stroke end")
    func trimsLiftOffHookAndDisplacedEnd() {
        var stabilizer = StylusStrokeStabilizer()
        var emitted: [StylusSample] = []

        // Smooth horizontal stroke from x = 0.20 -> 0.50 at steady pressure 0.45 (4ms spacing).
        let rawStroke: [StylusSample] = [
            StylusSample(normalizedX: 0.20, normalizedY: 0.50, pressure: 0.40, phase: .began, timestampUs: 100_000),
            StylusSample(normalizedX: 0.30, normalizedY: 0.50, pressure: 0.45, phase: .moved, timestampUs: 104_000),
            StylusSample(normalizedX: 0.40, normalizedY: 0.50, pressure: 0.45, phase: .moved, timestampUs: 108_000),
            StylusSample(normalizedX: 0.50, normalizedY: 0.50, pressure: 0.42, phase: .moved, timestampUs: 112_000),
            // Lift-off quirk 1: sharp sideways hook while pressure collapses
            StylusSample(normalizedX: 0.505, normalizedY: 0.56, pressure: 0.05, phase: .moved, timestampUs: 116_000),
            // Lift-off quirk 2: near-zero force peel-off jump
            StylusSample(normalizedX: 0.52, normalizedY: 0.43, pressure: 0.008, phase: .moved, timestampUs: 120_000),
            // Displaced touchesEnded coordinate
            StylusSample(normalizedX: 0.56, normalizedY: 0.39, pressure: 0.0, phase: .ended, timestampUs: 124_000)
        ]

        for sample in rawStroke {
            emitted.append(contentsOf: stabilizer.process(sample))
        }

        // No emitted sample should ever jump off y = 0.50.
        for sample in emitted {
            #expect(abs(sample.normalizedY - 0.50) < 0.0001)
        }

        // Last sample must be `.ended` anchored at exact intended end (0.50, 0.50) with pressure 0.
        let last = emitted.last
        #expect(last?.phase == .ended)
        #expect(abs((last?.normalizedX ?? 0) - 0.50) < 0.0001)
        #expect(abs((last?.normalizedY ?? 0) - 0.50) < 0.0001)
        #expect(last?.pressure == 0)
    }

    @Test("Suppresses mid-stroke hover and hoverExit(0, 0) transitions")
    func suppressesMidStrokeHover() {
        var stabilizer = StylusStrokeStabilizer()

        let began = stabilizer.process(
            StylusSample(normalizedX: 0.4, normalizedY: 0.6, pressure: 0.5, phase: .began, timestampUs: 200_000)
        )
        #expect(began.count == 1)
        #expect(began[0].phase == .began)

        // iPadOS fires hover `.ended` when tip touches down — must be completely ignored.
        let midHoverExit = stabilizer.process(
            StylusSample(normalizedX: 0.0, normalizedY: 0.0, pressure: 0.0, phase: .hoverExit, timestampUs: 201_000)
        )
        #expect(midHoverExit.isEmpty)

        let midHover = stabilizer.process(
            StylusSample(normalizedX: 0.45, normalizedY: 0.65, pressure: 0.0, phase: .hover, timestampUs: 202_000)
        )
        #expect(midHover.isEmpty)

        // Stroke continues cleanly and ends at (0.4, 0.6).
        let end = stabilizer.process(
            StylusSample(normalizedX: 0.9, normalizedY: 0.1, pressure: 0.0, phase: .ended, timestampUs: 208_000)
        )
        #expect(end.last?.phase == .ended)
        #expect(abs((end.last?.normalizedX ?? 0) - 0.4) < 0.0001)
        #expect(abs((end.last?.normalizedY ?? 0) - 0.6) < 0.0001)
    }

    @Test("Enforces post-lift hover cooldown and preserves last valid coordinates on hoverExit")
    func postLiftHoverCooldownAndCleanExit() {
        var stabilizer = StylusStrokeStabilizer()

        _ = stabilizer.process(StylusSample(normalizedX: 0.5, normalizedY: 0.5, pressure: 0.5, phase: .began, timestampUs: 300_000))
        _ = stabilizer.process(StylusSample(normalizedX: 0.5, normalizedY: 0.5, pressure: 0.0, phase: .ended, timestampUs: 310_000))

        // Hover 20ms after lift (< 60ms cooldown) should be suppressed.
        let tooSoon = stabilizer.process(
            StylusSample(normalizedX: 0.55, normalizedY: 0.55, pressure: 0.0, phase: .hover, timestampUs: 330_000)
        )
        #expect(tooSoon.isEmpty)

        // Hover 80ms after lift (> 60ms cooldown) should pass through cleanly.
        let afterCooldown = stabilizer.process(
            StylusSample(normalizedX: 0.62, normalizedY: 0.48, pressure: 0.0, phase: .hover, timestampUs: 390_000)
        )
        #expect(afterCooldown.count == 1)
        #expect(afterCooldown[0].phase == .hover)
        #expect(abs(afterCooldown[0].normalizedX - 0.62) < 0.0001)

        // Subsequent hoverExit with (0, 0) must preserve last hover position (0.62, 0.48).
        let exit = stabilizer.process(
            StylusSample(normalizedX: 0.0, normalizedY: 0.0, pressure: 0.0, phase: .hoverExit, timestampUs: 420_000)
        )
        #expect(exit.count == 1)
        #expect(exit[0].phase == .hoverExit)
        #expect(abs(exit[0].normalizedX - 0.62) < 0.0001)
        #expect(abs(exit[0].normalizedY - 0.48) < 0.0001)
    }

    @Test("Preserves smooth tapered strokes and zero-latency single taps")
    func preservesSmoothTaperAndQuickTap() {
        var stabilizer = StylusStrokeStabilizer()

        // Single tap: began -> ended emits immediately at tap coordinate.
        let tapDown = stabilizer.process(
            StylusSample(normalizedX: 0.33, normalizedY: 0.44, pressure: 0.6, phase: .began, timestampUs: 10_000)
        )
        let tapUp = stabilizer.process(
            StylusSample(normalizedX: 0.33, normalizedY: 0.44, pressure: 0.0, phase: .ended, timestampUs: 25_000)
        )
        #expect(tapDown.count == 1)
        #expect(tapUp.count == 1)
        #expect(abs(tapUp[0].normalizedX - 0.33) < 0.0001)
        #expect(abs(tapUp[0].normalizedY - 0.44) < 0.0001)

        // Smooth straight taper along +x: all valid tapered points should remain intact.
        var tapered: [StylusSample] = []
        let points: [(Float, Float, UInt64)] = [
            (0.10, 0.50, 100_000),
            (0.14, 0.50, 104_000),
            (0.18, 0.50, 108_000),
            (0.22, 0.50, 112_000),
            (0.26, 0.50, 116_000)
        ]
        tapered.append(contentsOf: stabilizer.process(
            StylusSample(normalizedX: points[0].0, normalizedY: 0.50, pressure: 0.50, phase: .began, timestampUs: points[0].2)
        ))
        let pressures: [Float] = [0.40, 0.30, 0.18, 0.08]
        for i in 1..<points.count {
            tapered.append(contentsOf: stabilizer.process(
                StylusSample(normalizedX: points[i].0, normalizedY: 0.50, pressure: pressures[i - 1], phase: .moved, timestampUs: points[i].2)
            ))
        }
        tapered.append(contentsOf: stabilizer.process(
            StylusSample(normalizedX: 0.26, normalizedY: 0.50, pressure: 0.0, phase: .ended, timestampUs: 120_000)
        ))

        // Final point should reach x = 0.26 smoothly.
        #expect(abs((tapered.last?.normalizedX ?? 0) - 0.26) < 0.0001)
        #expect(tapered.last?.phase == .ended)
    }
}
