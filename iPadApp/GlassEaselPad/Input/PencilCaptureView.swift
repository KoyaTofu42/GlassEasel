// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import GlassEaselProtocol
import SwiftUI
import UIKit

/// Transparent Apple Pencil capture overlay sitting directly above `CanvasDisplayView`.
/// Captures 240Hz coalesced Apple Pencil touches (strict palm rejection), Apple Pencil Hover,
/// pressure, tilt, and Apple Pencil Pro barrel roll, with lift-off tail stabilization
/// and a zero-lag local hover ring.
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
    private var stabilizer = StylusStrokeStabilizer()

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

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            activeTouch = nil
            stabilizer.reset()
        }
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
        if let existing = activeTouch, existing.phase == .ended || existing.phase == .cancelled {
            emitStrokeEnd(for: existing, phase: .cancelled)
            activeTouch = nil
        }
        guard activeTouch == nil, let touch = selectStylusTouch(from: touches) else { return }
        activeTouch = touch
        emitStrokeTouches(for: touch, event: event, phase: .began)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        emitStrokeTouches(for: touch, event: event, phase: .moved)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        emitStrokeEnd(for: touch, phase: .ended)
        activeTouch = nil
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        emitStrokeEnd(for: touch, phase: .cancelled)
        activeTouch = nil
    }

    // MARK: - Apple Pencil Hover (M2+ iPad Pro & iPad Air)

    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
        // Strictly ignore hover transitions while the Apple Pencil tip is touching the glass.
        guard activeTouch == nil else { return }

        let point = gesture.location(in: self)
        let videoRect = currentVideoRect()
        let nowUs = monotonicTimestampUs()

        switch gesture.state {
        case .began, .changed:
            guard let norm = CoordinateMapper.viewPointToNormalized(
                point: point,
                videoRect: videoRect,
                ignoreOutsideVideoRect: true
            ) else {
                updateHoverRing(at: point, visible: false)
                return
            }

            let tilt = CoordinateMapper.pencilTiltToMacTilt(
                altitudeAngle: Double(gesture.altitudeAngle),
                azimuthUnitVector: gesture.azimuthUnitVector(in: self)
            )
            var rotationDeg: Float = 0
            if #available(iOS 17.5, *) {
                rotationDeg = Float(gesture.rollAngle * 180.0 / .pi)
            }

            let rawHover = StylusSample(
                normalizedX: Float(norm.x),
                normalizedY: Float(norm.y),
                pressure: 0,
                tiltX: tilt.tiltX,
                tiltY: tilt.tiltY,
                rotation: rotationDeg,
                phase: .hover,
                pointerType: pointerType,
                timestampUs: nowUs
            )
            let filtered = stabilizer.process(rawHover)
            if !filtered.isEmpty {
                updateHoverRing(at: point, visible: showHoverRing)
                onStylusBatch?(filtered)
            }

        case .ended, .cancelled:
            updateHoverRing(at: point, visible: false)
            let rawExit = StylusSample(
                normalizedX: 0,
                normalizedY: 0,
                pressure: 0,
                phase: .hoverExit,
                pointerType: pointerType,
                timestampUs: nowUs
            )
            let filtered = stabilizer.process(rawExit)
            if !filtered.isEmpty {
                onStylusBatch?(filtered)
            }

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

    private func emitStrokeTouches(for touch: UITouch, event: UIEvent?, phase: StylusPhase) {
        let coalesced = event?.coalescedTouches(for: touch) ?? [touch]
        let videoRect = currentVideoRect()

        var outgoing: [StylusSample] = []
        outgoing.reserveCapacity(coalesced.count)

        let ignoreOutside = (phase == .began)
        for (index, item) in coalesced.enumerated() {
            let loc = item.preciseLocation(in: self)
            if index == coalesced.count - 1 {
                updateHoverRing(at: loc, visible: showHoverRing)
            }

            guard let norm = CoordinateMapper.viewPointToNormalized(
                point: loc,
                videoRect: videoRect,
                ignoreOutsideVideoRect: ignoreOutside
            ) else {
                continue
            }

            let pressure: Float
            if item.maximumPossibleForce > 0 {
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

            let samplePhase: StylusPhase = (phase == .began && index > 0) ? .moved : phase
            let raw = StylusSample(
                normalizedX: Float(norm.x),
                normalizedY: Float(norm.y),
                pressure: pressure,
                tiltX: tilt.tiltX,
                tiltY: tilt.tiltY,
                rotation: rotationDeg,
                phase: samplePhase,
                pointerType: pointerType,
                timestampUs: UInt64(item.timestamp * 1_000_000.0)
            )
            outgoing.append(contentsOf: stabilizer.process(raw))
        }

        if !outgoing.isEmpty {
            onStylusBatch?(outgoing)
        }
    }

    /// Finalizes a stroke on `touchesEnded` / `touchesCancelled` WITHOUT turning break-contact
    /// coalesced peel-off samples into extra `.moved` drags. The stabilizer trims any final lift-off
    /// jitter and anchors the `.ended` event at the exact last valid committed stroke coordinate.
    private func emitStrokeEnd(for touch: UITouch, phase: StylusPhase) {
        let loc = touch.preciseLocation(in: self)
        updateHoverRing(at: loc, visible: false)

        let videoRect = currentVideoRect()
        let fallbackNorm = CoordinateMapper.viewPointToNormalized(
            point: loc,
            videoRect: videoRect,
            ignoreOutsideVideoRect: false
        ) ?? CGPoint(x: 0.5, y: 0.5)

        let rawEnd = StylusSample(
            normalizedX: Float(fallbackNorm.x),
            normalizedY: Float(fallbackNorm.y),
            pressure: 0,
            phase: phase,
            pointerType: pointerType,
            timestampUs: UInt64(touch.timestamp * 1_000_000.0)
        )

        let outgoing = stabilizer.process(rawEnd)
        if !outgoing.isEmpty {
            onStylusBatch?(outgoing)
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
