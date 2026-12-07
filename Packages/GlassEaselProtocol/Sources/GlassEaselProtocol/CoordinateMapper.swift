// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import CoreGraphics
import Foundation

/// Pure, platform-independent geometry mapper between iPad canvas views,
/// normalized `[0, 1]` stream coordinates, and macOS global Quartz display coordinates.
public enum CoordinateMapper {

    /// Computes the exact rectangle where a video of `videoSize` renders inside `containerSize`
    /// under `aspectFit` or `aspectFill` (origin at top-left, matching UIKit and Quartz).
    public static func renderedVideoRect(
        videoSize: CGSize,
        in containerSize: CGSize,
        fitMode: StreamFitMode
    ) -> CGRect {
        guard videoSize.width > 0, videoSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }

        let scaleX = containerSize.width / videoSize.width
        let scaleY = containerSize.height / videoSize.height
        let scale: CGFloat = (fitMode == .aspectFit) ? min(scaleX, scaleY) : max(scaleX, scaleY)

        let renderedWidth = videoSize.width * scale
        let renderedHeight = videoSize.height * scale
        let originX = (containerSize.width - renderedWidth) * 0.5
        let originY = (containerSize.height - renderedHeight) * 0.5
        return CGRect(x: originX, y: originY, width: renderedWidth, height: renderedHeight)
    }

    /// Maps a point in the iPad capture view into normalized `[0, 1] x [0, 1]` video coordinates.
    /// When `ignoreOutsideVideoRect` is `true`, touches on letterbox bars return `nil` so circles
    /// are never distorted and stray touches near the bezel are ignored.
    public static func viewPointToNormalized(
        point: CGPoint,
        videoRect: CGRect,
        ignoreOutsideVideoRect: Bool = true
    ) -> CGPoint? {
        guard videoRect.width > 0, videoRect.height > 0 else { return nil }

        let u = (point.x - videoRect.minX) / videoRect.width
        let v = (point.y - videoRect.minY) / videoRect.height

        if ignoreOutsideVideoRect {
            guard u >= 0, u <= 1, v >= 0, v <= 1 else { return nil }
            return CGPoint(x: u, y: v)
        }

        return CGPoint(
            x: min(max(u, 0), 1),
            y: min(max(v, 0), 1)
        )
    }

    /// Maps normalized `[0, 1] x [0, 1]` coordinates into global macOS Quartz screen coordinates
    /// for a target capture rect (display bounds, window frame, or cropped screen region).
    /// Supports multi-monitor negative X/Y display origins natively.
    public static func normalizedToScreenPoint(
        normalizedX: Double,
        normalizedY: Double,
        targetScreenRect: CGRect
    ) -> CGPoint {
        let clampedX = min(max(normalizedX, 0.0), 1.0)
        let clampedY = min(max(normalizedY, 0.0), 1.0)
        return CGPoint(
            x: targetScreenRect.minX + clampedX * targetScreenRect.width,
            y: targetScreenRect.minY + clampedY * targetScreenRect.height
        )
    }

    /// Maps an iPad Apple Pencil `altitudeAngle` (radians from glass: `0` = flat, `π/2` = upright)
    /// and `azimuthUnitVector` (UIKit coords: `+x` right, `+y` down) into macOS `NSEvent.tilt`
    /// normalized values (`[-1, 1]` with `+x` right and `+y` up toward top of screen).
    public static func pencilTiltToMacTilt(
        altitudeAngle: Double,
        azimuthUnitVector: CGVector
    ) -> (tiltX: Float, tiltY: Float) {
        let clampedAltitude = min(max(altitudeAngle, 0.0), .pi / 2.0)
        let magnitude = cos(clampedAltitude)
        let tiltX = min(max(magnitude * Double(azimuthUnitVector.dx), -1.0), 1.0)
        // Negate dy: UIKit +y points down, macOS NSEvent.tilt.y +1 points toward top of tablet.
        let tiltY = min(max(-magnitude * Double(azimuthUnitVector.dy), -1.0), 1.0)
        return (Float(tiltX), Float(tiltY))
    }
}
