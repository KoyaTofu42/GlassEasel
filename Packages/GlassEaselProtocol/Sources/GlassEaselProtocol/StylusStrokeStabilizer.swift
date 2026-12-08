// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import CoreGraphics
import Foundation

/// Eliminates Apple Pencil lift-off "fishhook / stray tail" artifacts and hover-to-touch race
/// conditions with minimal latency (at most 2 samples / ~8ms tail buffer at 240Hz).
///
/// Design:
/// - `.began` is emitted immediately (0ms touch-down latency for crisp taps and stroke starts).
/// - `.moved` uses a tiny 2-sample lookback queue (and flushes anything older than `maxBufferAgeUs`)
///   so steady strokes stay responsive while allowing the final 1-2 lift-off samples (~4-8ms)
///   to be inspected when `.ended`/`.cancelled` arrives.
/// - On `.ended`/`.cancelled`, trailing unloading samples that show collapsing near-zero force,
///   sharp sideways/reverse angle hooks, or sudden detachment jumps are trimmed, and the final
///   `.ended` event is anchored at the exact last committed stroke coordinate.
/// - Hover events are suppressed during an active stroke and for a brief cooldown (`hoverCooldownUs`)
///   after lift-off, and `.hoverExit` preserves the last valid normalized position instead of `(0, 0)`.
public struct StylusStrokeStabilizer: Sendable {
    public struct Configuration: Sendable, Equatable {
        /// Number of trailing `.moved` samples held for lift-off hook inspection (2 samples ≈ 8ms @ 240Hz).
        public var tailBufferSize: Int
        /// Maximum time a buffered `.moved` sample can wait before being flushed during slow strokes.
        public var maxBufferAgeUs: UInt64
        /// Suppress hover jitter immediately after pen lift while the 3D hover sensor re-acquires.
        public var hoverCooldownUs: UInt64
        /// Pressure below this threshold (after stroke achieved higher pressure) counts as tip unloading.
        public var liftOffPressureFloor: Float
        /// Minimum stroke peak pressure before applying lift-off pressure-collapse trimming.
        public var minPeakPressureForCollapseCheck: Float
        /// Cosine of maximum allowed tangent bend during unloading (`cos(55°) ≈ 0.573`).
        public var maxUnloadingBendCosine: Double
        /// Maximum normalized single-step jump allowed during unloading tail (`0.012` ≈ 12-18px).
        public var maxUnloadingJumpNormalized: Double

        public init(
            tailBufferSize: Int = 2,
            maxBufferAgeUs: UInt64 = 12_000,
            hoverCooldownUs: UInt64 = 60_000,
            liftOffPressureFloor: Float = 0.018,
            minPeakPressureForCollapseCheck: Float = 0.04,
            maxUnloadingBendCosine: Double = 0.57,
            maxUnloadingJumpNormalized: Double = 0.012
        ) {
            self.tailBufferSize = tailBufferSize
            self.maxBufferAgeUs = maxBufferAgeUs
            self.hoverCooldownUs = hoverCooldownUs
            self.liftOffPressureFloor = liftOffPressureFloor
            self.minPeakPressureForCollapseCheck = minPeakPressureForCollapseCheck
            self.maxUnloadingBendCosine = maxUnloadingBendCosine
            self.maxUnloadingJumpNormalized = maxUnloadingJumpNormalized
        }
    }

    public let config: Configuration

    private var isStrokeActive: Bool = false
    private var pendingTail: [StylusSample] = []
    private var lastEmittedPoint: CGPoint?
    private var previousEmittedPoint: CGPoint?
    private var lastEmittedSample: StylusSample?
    private var recentStepDistance: Double = 0
    private var strokePeakPressure: Float = 0
    private var lastLiftTimestampUs: UInt64 = 0
    private var lastHoverPoint: CGPoint?

    public init(config: Configuration = Configuration()) {
        self.config = config
    }

    public mutating func reset() {
        isStrokeActive = false
        pendingTail.removeAll(keepingCapacity: true)
        lastEmittedPoint = nil
        previousEmittedPoint = nil
        lastEmittedSample = nil
        recentStepDistance = 0
        strokePeakPressure = 0
        lastLiftTimestampUs = 0
        lastHoverPoint = nil
    }

    /// Processes a raw incoming sample from UIKit touch or hover events and returns zero or more
    /// stabilized samples ready for transmission.
    public mutating func process(_ sample: StylusSample) -> [StylusSample] {
        switch sample.phase {
        case .began:
            return handleBegan(sample)

        case .moved:
            return handleMoved(sample)

        case .ended, .cancelled:
            return handleEnded(sample)

        case .hover:
            return handleHover(sample)

        case .hoverExit:
            return handleHoverExit(sample)
        }
    }

    // MARK: - Phase Handlers

    private mutating func handleBegan(_ sample: StylusSample) -> [StylusSample] {
        var output: [StylusSample] = []
        if isStrokeActive, let last = lastEmittedSample {
            var closeSample = last
            closeSample.pressure = 0
            closeSample.phase = .ended
            closeSample.timestampUs = sample.timestampUs
            output.append(closeSample)
        }

        isStrokeActive = true
        pendingTail.removeAll(keepingCapacity: true)
        let pt = CGPoint(x: Double(sample.normalizedX), y: Double(sample.normalizedY))
        previousEmittedPoint = nil
        lastEmittedPoint = pt
        lastEmittedSample = sample
        lastHoverPoint = pt
        recentStepDistance = 0
        strokePeakPressure = sample.pressure

        output.append(sample)
        return output
    }

    private mutating func handleMoved(_ sample: StylusSample) -> [StylusSample] {
        guard isStrokeActive else { return [] }

        if sample.pressure > strokePeakPressure {
            strokePeakPressure = sample.pressure
        }

        if let prev = pendingTail.last ?? lastEmittedSample,
           prev.normalizedX == sample.normalizedX,
           prev.normalizedY == sample.normalizedY,
           abs(prev.pressure - sample.pressure) < 0.002 {
            return []
        }

        pendingTail.append(sample)

        var emitted: [StylusSample] = []
        while pendingTail.count > config.tailBufferSize {
            let head = pendingTail.removeFirst()
            commitStrokeSample(head)
            emitted.append(head)
        }

        while let oldest = pendingTail.first,
              sample.timestampUs > oldest.timestampUs,
              (sample.timestampUs - oldest.timestampUs) >= config.maxBufferAgeUs {
            let head = pendingTail.removeFirst()
            commitStrokeSample(head)
            emitted.append(head)
        }

        return emitted
    }

    private mutating func handleEnded(_ sample: StylusSample) -> [StylusSample] {
        guard isStrokeActive else { return [] }

        trimLiftOffTailQuirks()

        var output: [StylusSample] = []
        for validSample in pendingTail {
            commitStrokeSample(validSample)
            output.append(validSample)
        }
        pendingTail.removeAll(keepingCapacity: true)

        let anchor = lastEmittedSample ?? sample
        let finalSample = StylusSample(
            normalizedX: anchor.normalizedX,
            normalizedY: anchor.normalizedY,
            pressure: 0,
            tiltX: anchor.tiltX,
            tiltY: anchor.tiltY,
            rotation: anchor.rotation,
            phase: sample.phase,
            pointerType: sample.pointerType,
            timestampUs: sample.timestampUs
        )
        output.append(finalSample)

        isStrokeActive = false
        lastLiftTimestampUs = sample.timestampUs
        lastHoverPoint = CGPoint(x: Double(anchor.normalizedX), y: Double(anchor.normalizedY))
        return output
    }

    private mutating func handleHover(_ sample: StylusSample) -> [StylusSample] {
        guard !isStrokeActive else { return [] }

        if lastLiftTimestampUs > 0,
           sample.timestampUs >= lastLiftTimestampUs,
           (sample.timestampUs - lastLiftTimestampUs) < config.hoverCooldownUs {
            return []
        }

        var cleanHover = sample
        cleanHover.pressure = 0
        lastHoverPoint = CGPoint(x: Double(cleanHover.normalizedX), y: Double(cleanHover.normalizedY))
        return [cleanHover]
    }

    private mutating func handleHoverExit(_ sample: StylusSample) -> [StylusSample] {
        guard !isStrokeActive else { return [] }

        let anchor = lastHoverPoint ?? lastEmittedPoint ?? CGPoint(x: 0.5, y: 0.5)
        var cleanExit = sample
        cleanExit.normalizedX = Float(anchor.x)
        cleanExit.normalizedY = Float(anchor.y)
        cleanExit.pressure = 0
        return [cleanExit]
    }

    // MARK: - Lift-Off Quirk Filtering

    private mutating func trimLiftOffTailQuirks() {
        while let candidate = pendingTail.last {
            let previousSample = (pendingTail.count >= 2) ? pendingTail[pendingTail.count - 2] : lastEmittedSample
            guard let prev = previousSample else { break }

            let prevPt = CGPoint(x: Double(prev.normalizedX), y: Double(prev.normalizedY))
            let candPt = CGPoint(x: Double(candidate.normalizedX), y: Double(candidate.normalizedY))
            let dx = candPt.x - prevPt.x
            let dy = candPt.y - prevPt.y
            let stepDist = hypot(dx, dy)

            // 1. Collapsing near-zero pressure right before break-contact (capacitive peel-off).
            let pressureCollapsed = strokePeakPressure >= config.minPeakPressureForCollapseCheck
                && candidate.pressure < config.liftOffPressureFloor
            if pressureCollapsed {
                pendingTail.removeLast()
                continue
            }

            // 2. Rapidly unloading pressure coupled with either a jump or sharp random-direction bend.
            let isUnloading = prev.pressure > 0.02
                && candidate.pressure < (prev.pressure * 0.65)
                && candidate.pressure < 0.15

            if isUnloading {
                let jumpLimit = (recentStepDistance > 0.0005)
                    ? max(config.maxUnloadingJumpNormalized, recentStepDistance * 2.2)
                    : config.maxUnloadingJumpNormalized
                if stepDist > jumpLimit {
                    pendingTail.removeLast()
                    continue
                }
            }

            // 3. Sharp direction hook / reversal right at the end of the stroke.
            let priorPt: CGPoint? = {
                if pendingTail.count >= 3 {
                    let p = pendingTail[pendingTail.count - 3]
                    return CGPoint(x: Double(p.normalizedX), y: Double(p.normalizedY))
                } else if pendingTail.count == 2 {
                    return lastEmittedPoint
                } else {
                    return previousEmittedPoint
                }
            }()

            if let prior = priorPt, stepDist > 0.0012 {
                let prevDx = prevPt.x - prior.x
                let prevDy = prevPt.y - prior.y
                let prevDist = hypot(prevDx, prevDy)

                if prevDist > 0.0012 {
                    let cosAngle = ((prevDx * dx) + (prevDy * dy)) / (prevDist * stepDist)
                    if (isUnloading && cosAngle < config.maxUnloadingBendCosine) || cosAngle < -0.17 {
                        pendingTail.removeLast()
                        continue
                    }
                }
            }

            break
        }
    }

    private mutating func commitStrokeSample(_ sample: StylusSample) {
        let newPt = CGPoint(x: Double(sample.normalizedX), y: Double(sample.normalizedY))
        if let prev = lastEmittedPoint {
            let d = hypot(newPt.x - prev.x, newPt.y - prev.y)
            if d > 0.0003 {
                previousEmittedPoint = prev
                recentStepDistance = (recentStepDistance == 0) ? d : (recentStepDistance * 0.6 + d * 0.4)
            }
        }
        lastEmittedPoint = newPt
        lastEmittedSample = sample
        lastHoverPoint = newPt
    }
}
