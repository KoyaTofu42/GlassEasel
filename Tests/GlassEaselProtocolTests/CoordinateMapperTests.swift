// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import CoreGraphics
import GlassEaselProtocol
import Testing

@Suite("CoordinateMapper & Tilt Math")
struct CoordinateMapperTests {

    @Test("AspectFit letterboxes 16:9 stream cleanly on 4:3 iPad and rejects bezel touches")
    func aspectFitLetterboxing() {
        let videoRect = CoordinateMapper.renderedVideoRect(
            videoSize: CGSize(width: 1920, height: 1080),
            in: CGSize(width: 1024, height: 768),
            fitMode: .aspectFit
        )

        #expect(abs(videoRect.width - 1024.0) < 0.01)
        #expect(abs(videoRect.height - 576.0) < 0.01)
        #expect(abs(videoRect.minX - 0.0) < 0.01)
        #expect(abs(videoRect.minY - 96.0) < 0.01)

        // Touch in top letterbox bar (y = 20) should return nil when ignoring outside rect.
        #expect(CoordinateMapper.viewPointToNormalized(
            point: CGPoint(x: 512, y: 20),
            videoRect: videoRect,
            ignoreOutsideVideoRect: true
        ) == nil)

        // Touch at exact center of iPad maps to (0.5, 0.5).
        let center = CoordinateMapper.viewPointToNormalized(
            point: CGPoint(x: 512, y: 384),
            videoRect: videoRect,
            ignoreOutsideVideoRect: true
        )
        #expect(center != nil)
        #expect(abs((center?.x ?? 0) - 0.5) < 0.0001)
        #expect(abs((center?.y ?? 0) - 0.5) < 0.0001)
    }

    @Test("Normalized coordinates map accurately onto negative multi-monitor Quartz display bounds")
    func multiMonitorNegativeOriginMapping() {
        let secondaryDisplay = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
        let topLeft = CoordinateMapper.normalizedToScreenPoint(
            normalizedX: 0.0,
            normalizedY: 0.0,
            targetScreenRect: secondaryDisplay
        )
        let mid = CoordinateMapper.normalizedToScreenPoint(
            normalizedX: 0.5,
            normalizedY: 0.5,
            targetScreenRect: secondaryDisplay
        )

        #expect(topLeft == CGPoint(x: -1920, y: -200))
        #expect(mid == CGPoint(x: -960, y: 340))
    }

    @Test("Apple Pencil altitude/azimuth converts to AppKit NSEvent tilt convention")
    func pencilTiltConversion() {
        // Upright pen (altitude = pi/2) -> tilt (0, 0).
        let upright = CoordinateMapper.pencilTiltToMacTilt(
            altitudeAngle: .pi / 2.0,
            azimuthUnitVector: CGVector(dx: 1, dy: 0)
        )
        #expect(abs(upright.tiltX) < 0.0001)
        #expect(abs(upright.tiltY) < 0.0001)

        // Tilted 60 deg from vertical (altitude = pi/6, cos = sqrt(3)/2 ≈ 0.866) toward top of screen (UIKit dy = -1).
        let tiltedTop = CoordinateMapper.pencilTiltToMacTilt(
            altitudeAngle: .pi / 6.0,
            azimuthUnitVector: CGVector(dx: 0, dy: -1)
        )
        #expect(abs(tiltedTop.tiltX) < 0.0001)
        #expect(abs(Double(tiltedTop.tiltY) - sqrt(3.0) / 2.0) < 0.001)

        // Flat toward bottom-right (UIKit dx = 0.6, dy = 0.8) -> macOS (+0.6, -0.8).
        let flat = CoordinateMapper.pencilTiltToMacTilt(
            altitudeAngle: 0.0,
            azimuthUnitVector: CGVector(dx: 0.6, dy: 0.8)
        )
        #expect(abs(flat.tiltX - 0.6) < 0.0001)
        #expect(abs(flat.tiltY - (-0.8)) < 0.0001)
    }
}
