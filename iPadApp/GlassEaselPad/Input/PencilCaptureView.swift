// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import GlassEaselProtocol
import SwiftUI
import UIKit

/// Transparent Apple Pencil capture overlay sitting directly above `CanvasDisplayView`.
/// Captures 240Hz coalesced Apple Pencil touches (strict palm rejection), Apple Pencil Hover,
/// pressure, tilt, and Apple Pencil Pro barrel roll, plus a zero-lag local hover ring.
struct PencilCaptureView: UIViewRepresentable {
    let videoSize: CGSize
    let fitMode: StreamFitMode
    let pointerType: StylusPointerType
    let allowFingerFallback: Bool
    let showHoverRing: Bool
    let onStylusBatch: ([StylusSample]) -> Void

    func makeUIView(context: Context) -> PencilTouchOverlayView {
        let view = PencilTouchOverlayView()
        view.updateConfiguration(
            videoSize: videoSize,
            fitMode: fitMode,
            pointerType: pointerType,
            allowFingerFallback: allowFingerFallback,
            showHoverRing: showHoverRing,
            onStylusBatch: onStylusBatch
        )
        return view
    }

    func updateUIView(_ uiView: PencilTouchOverlayView, context: Context) {
        uiView.updateConfiguration(
            videoSize: videoSize,
            fitMode: fitMode,
            pointerType: pointerType,
            allowFingerFallback: allowFingerFallback,
            showHoverRing: showHoverRing,
            onStylusBatch: onStylusBatch
        )
    }
}

final class PencilTouchOverlayView: UIView {
    private var videoSize: CGSize = CGSize(width: 1920, height: 1080)
    private var fitMode: StreamFitMode = .aspectFit
    private var pointerType: StylusPointerType = .pen
    private var allowFingerFallback: Bool = false
    private var showHoverRing: Bool = true
    private var onStylusBatch: (([StylusSample]) -> Void)?

    private let hoverRingLayer = CAShapeLayer()
    private weak var activeTouch: UITouch?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        isExclusiveTouch = false

        setupHoverRing()
        let hoverGesture = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hoverGesture)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateConfiguration(
        videoSize: CGSize,
        fitMode: StreamFitMode,
        pointerType: StylusPointerType,
        allowFingerFallback: Bool,
        showHoverRing: Bool,
        onStylusBatch: @escaping ([StylusSample]) -> Void
    ) {
        self.videoSize = videoSize
        self.fitMode = fitMode
        self.pointerType = pointerType
        self.allowFingerFallback = allowFingerFallback
        self.showHoverRing = showHoverRing
        self.onStylusBatch = onStylusBatch
        if !showHoverRing {
            hoverRingLayer.isHidden = true
        }
    }

    // MARK: - Touch Handling (Strict Palm Rejection + 240Hz Coalesced Touches)

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = selectStylusTouch(from: touches) else { return }
        activeTouch = touch
        emitCoalesced(for: touch, event: event, phase: .began)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        emitCoalesced(for: touch, event: event, phase: .moved)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        emitCoalesced(for: touch, event: event, phase: .ended)
        activeTouch = nil
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        emitCoalesced(for: touch, event: event, phase: .cancelled)
        activeTouch = nil
    }

    // MARK: - Apple Pencil Hover (M2+ iPad Pro & iPad Air)

    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
        let point = gesture.location(in: self)
        let videoRect = currentVideoRect()

        switch gesture.state {
        case .began, .changed:
            updateHoverRing(at: point, visible: showHoverRing && videoRect.contains(point))
            guard let norm = CoordinateMapper.viewPointToNormalized(
                point: point,
                videoRect: videoRect,
                ignoreOutsideVideoRect: true
            ) else { return }

            let tilt = CoordinateMapper.pencilTiltToMacTilt(
                altitudeAngle: Double(gesture.altitudeAngle),
                azimuthUnitVector: gesture.azimuthUnitVector(in: self)
            )
            var rotationDeg: Float = 0
            if #available(iOS 17.5, *) {
                rotationDeg = Float(gesture.rollAngle * 180.0 / .pi)
            }

            let sample = StylusSample(
                normalizedX: Float(norm.x),
                normalizedY: Float(norm.y),
                pressure: 0,
                tiltX: tilt.tiltX,
                tiltY: tilt.tiltY,
                rotation: rotationDeg,
                phase: .hover,
                pointerType: pointerType,
                timestampUs: monotonicTimestampUs()
            )
            onStylusBatch?([sample])

        case .ended, .cancelled:
            updateHoverRing(at: point, visible: false)
            let exitSample = StylusSample(
                normalizedX: 0,
                normalizedY: 0,
                pressure: 0,
                phase: .hoverExit,
                pointerType: pointerType,
                timestampUs: monotonicTimestampUs()
            )
            onStylusBatch?([exitSample])

        default:
            break
        }
    }

    // MARK: - Helpers

    private func selectStylusTouch(from touches: Set<UITouch>) -> UITouch? {
        if let pencil = touches.first(where: { $0.type == .pencil }) {
            return pencil
        }
        if allowFingerFallback {
            return touches.first
        }
        return nil
    }

    private func emitCoalesced(for touch: UITouch, event: UIEvent?, phase: StylusPhase) {
        let coalesced = event?.coalescedTouches(for: touch) ?? [touch]
        let videoRect = currentVideoRect()

        var samples: [StylusSample] = []
        samples.reserveCapacity(coalesced.count)

        let ignoreOutside = (phase == .began)
        for (index, item) in coalesced.enumerated() {
            let loc = item.preciseLocation(in: self)
            if index == coalesced.count - 1 {
                updateHoverRing(at: loc, visible: showHoverRing && phase != .ended && phase != .cancelled)
            }

            guard let norm = CoordinateMapper.viewPointToNormalized(
                point: loc,
                videoRect: videoRect,
                ignoreOutsideVideoRect: ignoreOutside
            ) else {
                continue
            }

            let pressure: Float
            if phase == .ended || phase == .cancelled {
                pressure = 0
            } else if item.maximumPossibleForce > 0 {
                pressure = Float(min(max(item.force / item.maximumPossibleForce, 0.0), 1.0))
            } else {
                pressure = 0.5
            }

            let tilt = CoordinateMapper.pencilTiltToMacTilt(
                altitudeAngle: Double(item.altitudeAngle),
                azimuthUnitVector: item.azimuthUnitVector(in: self)
            )

            var rotationDeg: Float = 0
            if #available(iOS 17.5, *) {
                rotationDeg = Float(item.rollAngle * 180.0 / .pi)
            }

            let samplePhase: StylusPhase
            if phase == .began && index > 0 {
                samplePhase = .moved
            } else if (phase == .ended || phase == .cancelled) && index < coalesced.count - 1 {
                samplePhase = .moved
            } else {
                samplePhase = phase
            }

            samples.append(StylusSample(
                normalizedX: Float(norm.x),
                normalizedY: Float(norm.y),
                pressure: pressure,
                tiltX: tilt.tiltX,
                tiltY: tilt.tiltY,
                rotation: rotationDeg,
                phase: samplePhase,
                pointerType: pointerType,
                timestampUs: UInt64(item.timestamp * 1_000_000.0)
            ))
        }

        if !samples.isEmpty {
            onStylusBatch?(samples)
        }
    }

    private func currentVideoRect() -> CGRect {
        CoordinateMapper.renderedVideoRect(
            videoSize: videoSize,
            in: bounds.size,
            fitMode: fitMode
        )
    }

    private func setupHoverRing() {
        let radius: CGFloat = 10
        hoverRingLayer.path = UIBezierPath(
            ovalIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
        ).cgPath
        hoverRingLayer.fillColor = UIColor.clear.cgColor
        hoverRingLayer.strokeColor = UIColor.white.withAlphaComponent(0.75).cgColor
        hoverRingLayer.lineWidth = 1.5
        hoverRingLayer.shadowColor = UIColor.black.cgColor
        hoverRingLayer.shadowOpacity = 0.7
        hoverRingLayer.shadowRadius = 2
        hoverRingLayer.shadowOffset = .zero
        hoverRingLayer.isHidden = true
        layer.addSublayer(hoverRingLayer)
    }

    private func updateHoverRing(at point: CGPoint, visible: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverRingLayer.isHidden = !visible
        hoverRingLayer.position = point
        CATransaction.commit()
    }

    private func monotonicTimestampUs() -> UInt64 {
        UInt64(ProcessInfo.processInfo.systemUptime * 1_000_000.0)
    }
}
