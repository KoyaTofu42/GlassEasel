// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import GlassEaselProtocol

public struct HostStreamSettings: Sendable, Equatable {
    public var codec: VideoCodec
    public var targetFPS: Int
    public var wifiBitrateMbps: Int
    public var usbBitrateMbps: Int
    public var fitMode: StreamFitMode
    public var showsCursor: Bool

    public init(
        codec: VideoCodec = .hevc,
        targetFPS: Int = 60,
        wifiBitrateMbps: Int = 18,
        usbBitrateMbps: Int = 38,
        fitMode: StreamFitMode = .aspectFit,
        showsCursor: Bool = true
    ) {
        self.codec = codec
        self.targetFPS = targetFPS
        self.wifiBitrateMbps = wifiBitrateMbps
        self.usbBitrateMbps = usbBitrateMbps
        self.fitMode = fitMode
        self.showsCursor = showsCursor
    }
}

public struct HostSessionStats: Sendable, Equatable {
    public var isListening: Bool
    public var isStreaming: Bool
    public var connectedClientName: String?
    public var activeTransport: TransportKind?
    public var sourceName: String
    public var encodedFPS: Double
    public var bitrateMbps: Double
    public var stylusEventsPerSec: Int

    public init(
        isListening: Bool = false,
        isStreaming: Bool = false,
        connectedClientName: String? = nil,
        activeTransport: TransportKind? = nil,
        sourceName: String = "",
        encodedFPS: Double = 0,
        bitrateMbps: Double = 0,
        stylusEventsPerSec: Int = 0
    ) {
        self.isListening = isListening
        self.isStreaming = isStreaming
        self.connectedClientName = connectedClientName
        self.activeTransport = activeTransport
        self.sourceName = sourceName
        self.encodedFPS = encodedFPS
        self.bitrateMbps = bitrateMbps
        self.stylusEventsPerSec = stylusEventsPerSec
    }
}

/// Top-level macOS session engine wiring capture -> encode -> transport and transport -> map -> stylus/shortcut injection.
public final class HostSessionCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private let captureEngine = ScreenCaptureEngine()
    private let videoEncoder = VideoEncoder()
    private let stylusInjector = StylusInjector()
    private let shortcutInjector = ShortcutInjector()
    private let server = HostSessionServer()

    private var settings = HostStreamSettings()
    private var expressKeyLayout: ExpressKeyLayout = .photoCraftDefault
    private var activeSelection: CaptureSourceSelection?
    private var activeStreamInfo: CaptureStreamInfo?
    private var clientHello: ClientHello?
    private var lastStylusScreenPoint: CGPoint = .zero

    // Telemetry counters (sampled every 1s)
    private var framesEncodedInWindow: Int = 0
    private var bytesSentInWindow: Int = 0
    private var stylusSamplesInWindow: Int = 0
    private var statsTimer: DispatchSourceTimer?

    public var onStatsUpdated: (@Sendable (HostSessionStats) -> Void)?
    public var onError: (@Sendable (String) -> Void)?

    public init() {
        wirePipeline()
    }

    deinit {
        stopAllSync()
    }

    public func startServer() throws {
        try server.start()
        startStatsTimer()
        emitStats(fps: 0, mbps: 0, stylusRate: 0)
    }

    public func updateSettings(_ newSettings: HostStreamSettings) async {
        let selection = lock.withLock { () -> CaptureSourceSelection? in
            settings = newSettings
            return activeSelection
        }

        if let selection {
            try? await startStreaming(selection: selection)
        } else {
            pushStreamConfigToClient()
        }
    }

    public func updateExpressKeyLayout(_ layout: ExpressKeyLayout) {
        lock.lock()
        expressKeyLayout = layout
        lock.unlock()

        if let encoded = try? WireFrame.encodeJSON(layout, type: .expressKeyLayout) {
            server.sendControlFrame(encoded)
        }
    }

    public func startStreaming(selection: CaptureSourceSelection) async throws {
        let (currentSettings, hello, transport) = lock.withLock {
            (settings, clientHello, server.currentTransport)
        }

        let maxW = hello.map { max(1280, min($0.screenPixelWidth, 2880)) } ?? 2388
        let maxH = hello.map { max(960, min($0.screenPixelHeight, 2160)) } ?? 1668
        let codec = hello?.preferredCodec ?? currentSettings.codec

        let streamInfo = try await captureEngine.startCapture(
            selection: selection,
            maxOutputWidth: maxW,
            maxOutputHeight: maxH,
            targetFPS: currentSettings.targetFPS,
            showsCursor: currentSettings.showsCursor
        )

        let bitrateBps = ((transport == .usb) ? currentSettings.usbBitrateMbps : currentSettings.wifiBitrateMbps) * 1_000_000
        try videoEncoder.configure(VideoEncoderConfiguration(
            width: streamInfo.pixelWidth,
            height: streamInfo.pixelHeight,
            codec: codec,
            expectedFPS: currentSettings.targetFPS,
            averageBitrateBps: bitrateBps,
            maxKeyframeInterval: currentSettings.targetFPS * 2
        ))

        lock.withLock {
            activeSelection = selection
            activeStreamInfo = streamInfo
        }

        pushStreamConfigToClient()
        videoEncoder.requestKeyframe()
    }

    public func stopStreaming() async {
        await captureEngine.stopCapture()
        videoEncoder.invalidate()
        shortcutInjector.releaseAllHeldKeys()
        stylusInjector.resetState(at: lastStylusScreenPoint)

        lock.withLock {
            activeSelection = nil
            activeStreamInfo = nil
        }

        emitStats(fps: 0, mbps: 0, stylusRate: 0)
    }

    public func stopAllSync() {
        statsTimer?.cancel()
        statsTimer = nil
        videoEncoder.invalidate()
        shortcutInjector.releaseAllHeldKeys()
        stylusInjector.resetState(at: lastStylusScreenPoint)
        server.stop()
    }

    // MARK: - Pipeline Wiring

    private func wirePipeline() {
        captureEngine.onVideoSample = { [weak self] pixelBuffer, pts in
            guard let self else { return }
            try? self.videoEncoder.encode(pixelBuffer: pixelBuffer, presentationTimeStamp: pts)
        }

        captureEngine.onStreamError = { [weak self] error in
            self?.onError?("Capture error: \(error.localizedDescription)")
        }

        videoEncoder.onEncodedConfig = { [weak self] config in
            self?.server.sendVideoCodecConfig(config)
        }

        videoEncoder.onEncodedFrame = { [weak self] packet in
            guard let self else { return }
            self.server.sendVideoFrame(packet)
            self.lock.lock()
            self.framesEncodedInWindow += 1
            self.bytesSentInWindow += packet.nalPayload.count
            self.lock.unlock()
        }

        server.onClientConnected = { [weak self] transport in
            guard let self else { return }
            self.videoEncoder.requestKeyframe()
            self.emitStats(fps: 0, mbps: 0, stylusRate: 0)
            _ = transport
        }

        server.onClientDisconnected = { [weak self] in
            guard let self else { return }
            self.shortcutInjector.releaseAllHeldKeys()
            self.stylusInjector.resetState(at: self.lastStylusScreenPoint)
            self.lock.lock()
            self.clientHello = nil
            self.lock.unlock()
            self.emitStats(fps: 0, mbps: 0, stylusRate: 0)
        }

        server.onControlFrame = { [weak self] frame, transport in
            self?.handleIncomingFrame(frame, transport: transport)
        }
    }

    private func handleIncomingFrame(_ frame: WireFrame, transport: TransportKind) {
        switch frame.type {
        case .hello:
            guard let hello = try? JSONDecoder().decode(ClientHello.self, from: frame.payload) else { return }
            lock.lock()
            clientHello = hello
            let selection = activeSelection
            lock.unlock()

            if transport == .wifi && hello.udpVideoPort > 0 {
                server.configureWiFiUDPVideoPort(hello.udpVideoPort)
            }

            if let selection {
                Task { [weak self] in
                    try? await self?.startStreaming(selection: selection)
                }
            } else {
                pushStreamConfigToClient()
            }

        case .stylusBatch:
            guard let batch = try? StylusBatch.decodeBinary(frame.payload) else { return }
            let targetRect = captureEngine.currentTargetScreenRect()
            guard targetRect.width > 0, targetRect.height > 0 else { return }

            let activeModifiers = shortcutInjector.activeModifierFlags
            for sample in batch.samples {
                if sample.phase == .began {
                    captureEngine.activateTrackedWindowAppIfNeeded()
                }
                let point = CoordinateMapper.normalizedToScreenPoint(
                    normalizedX: Double(sample.normalizedX),
                    normalizedY: Double(sample.normalizedY),
                    targetScreenRect: targetRect
                )
                if sample.phase != .hoverExit {
                    lastStylusScreenPoint = point
                }
                stylusInjector.inject(sample: sample, at: point, modifierFlags: activeModifiers)
            }

            lock.lock()
            stylusSamplesInWindow += batch.samples.count
            lock.unlock()

        case .expressKeyEvent:
            guard let keyEvent = try? JSONDecoder().decode(ExpressKeyEvent.self, from: frame.payload) else { return }
            shortcutInjector.handle(keyEvent)

        case .expressKeyLayout:
            // Allow iPad to sync custom Express Key edits back to the Mac host.
            if let layout = try? JSONDecoder().decode(ExpressKeyLayout.self, from: frame.payload) {
                lock.lock()
                expressKeyLayout = layout
                lock.unlock()
            }

        case .requestKeyframe:
            videoEncoder.requestKeyframe()

        case .ping:
            let pong = WireFrame(type: .pong, payload: frame.payload).encode()
            server.sendControlFrame(pong)

        default:
            break
        }
    }

    private func pushStreamConfigToClient() {
        lock.lock()
        let currentSettings = settings
        let info = activeStreamInfo
        let layout = expressKeyLayout
        let transport = server.currentTransport ?? .wifi
        lock.unlock()

        let config = HostStreamConfig(
            hostName: Host.current().localizedName ?? "Mac",
            sourceName: info?.sourceName ?? "No Source Selected",
            videoWidth: info?.pixelWidth ?? 1920,
            videoHeight: info?.pixelHeight ?? 1080,
            codec: currentSettings.codec,
            targetFPS: currentSettings.targetFPS,
            fitMode: currentSettings.fitMode,
            transport: transport,
            expressKeyLayout: layout
        )
        if let encoded = try? WireFrame.encodeJSON(config, type: .streamConfig) {
            server.sendControlFrame(encoded)
        }
    }

    private func startStatsTimer() {
        statsTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let fps = Double(self.framesEncodedInWindow)
            let mbps = Double(self.bytesSentInWindow * 8) / 1_000_000.0
            let stylusRate = self.stylusSamplesInWindow
            self.framesEncodedInWindow = 0
            self.bytesSentInWindow = 0
            self.stylusSamplesInWindow = 0
            self.lock.unlock()
            self.emitStats(fps: fps, mbps: mbps, stylusRate: stylusRate)
        }
        statsTimer = timer
        timer.resume()
    }

    private func emitStats(fps: Double, mbps: Double, stylusRate: Int) {
        lock.lock()
        let stats = HostSessionStats(
            isListening: true,
            isStreaming: activeStreamInfo != nil,
            connectedClientName: clientHello?.deviceName,
            activeTransport: server.currentTransport,
            sourceName: activeStreamInfo?.sourceName ?? "",
            encodedFPS: fps,
            bitrateMbps: mbps,
            stylusEventsPerSec: stylusRate
        )
        let cb = onStatsUpdated
        lock.unlock()
        cb?(stats)
    }
}
