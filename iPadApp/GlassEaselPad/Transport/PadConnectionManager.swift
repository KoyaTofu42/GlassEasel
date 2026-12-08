// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import Foundation
import GlassEaselProtocol
import Network
import UIKit

struct DiscoveredMacHost: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let endpoint: NWEndpoint
}

/// Manages Wi-Fi Bonjour discovery, local USB tunnel listeners (`24860` control / `24861` video),
/// UDP Wi-Fi video reception, RTT pinging, and Express Keys / stylus streaming.
@MainActor
final class PadConnectionManager: ObservableObject {
    @Published var discoveredHosts: [DiscoveredMacHost] = []
    @Published var isConnected: Bool = false
    @Published var isUSBReady: Bool = false
    @Published var activeTransport: TransportKind = .wifi
    @Published var streamConfig: HostStreamConfig?
    @Published var expressKeyLayout: ExpressKeyLayout = .photoCraftDefault
    @Published var rttMilliseconds: Double = 0
    @Published var statusMessage: String = "Ready — plug in USB-C or select a Mac below"
    @Published var preferredCodec: VideoCodec = .hevc

    let videoDecoder = VideoDecoder()

    private let ioQueue = DispatchQueue(label: "com.glasseasel.pad.io", qos: .userInteractive)
    private var browser: NWBrowser?
    private var usbControlListener: NWListener?
    private var usbVideoListener: NWListener?
    private var udpVideoListener: NWListener?
    private var udpListenPort: UInt16 = 0

    private var controlConnection: NWConnection?
    private var usbVideoConnection: NWConnection?
    private var controlDecoder = FrameDecoder()
    private var usbVideoDecoder = FrameDecoder()
    private var udpReassembler = VideoUDPReassembler()
    private var pingTimer: Timer?
    private var pingSequence: UInt32 = 0
    private var lastKeyframeRequestTime: CFAbsoluteTime = 0

    func startDiscoveryAndUSBListeners() {
        startBonjourBrowser()
        startUSBListeners()
        startUDPVideoListener()
    }

    func connectToWiFiHost(_ host: DiscoveredMacHost) {
        disconnect()
        statusMessage = "Connecting to \(host.name)…"

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true
        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.includePeerToPeer = true

        let conn = NWConnection(to: host.endpoint, using: params)
        attachControlConnection(conn, transport: .wifi)
    }

    func connectManualIP(_ hostAddress: String, port: UInt16 = 24860) {
        let trimmed = hostAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else { return }

        disconnect()
        statusMessage = "Connecting to \(trimmed)…"

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcpOptions)
        let conn = NWConnection(host: NWEndpoint.Host(trimmed), port: nwPort, using: params)
        attachControlConnection(conn, transport: .wifi)
    }

    func disconnect() {
        pingTimer?.invalidate()
        pingTimer = nil

        controlConnection?.cancel()
        controlConnection = nil
        usbVideoConnection?.cancel()
        usbVideoConnection = nil

        controlDecoder.reset()
        usbVideoDecoder.reset()
        udpReassembler.reset()
        videoDecoder.reset()

        isConnected = false
        streamConfig = nil
        rttMilliseconds = 0
        statusMessage = "Ready — plug in USB-C or select a Mac below"
    }

    func sendStylusBatch(_ samples: [StylusSample]) {
        guard isConnected, !samples.isEmpty, let conn = controlConnection else { return }
        let payload = StylusBatch(samples: samples).encodeBinary()
        let framed = WireFrame(type: .stylusBatch, payload: payload).encode()
        conn.send(content: framed, completion: .contentProcessed { _ in })
    }

    func sendExpressKeyEvent(_ event: ExpressKeyEvent) {
        guard isConnected, let conn = controlConnection else { return }
        if let framed = try? WireFrame.encodeJSON(event, type: .expressKeyEvent) {
            conn.send(content: framed, completion: .contentProcessed { _ in })
        }
    }

    func updateExpressKeyLayout(_ layout: ExpressKeyLayout) {
        expressKeyLayout = layout
        guard isConnected, let conn = controlConnection else { return }
        if let framed = try? WireFrame.encodeJSON(layout, type: .expressKeyLayout) {
            conn.send(content: framed, completion: .contentProcessed { _ in })
        }
    }

    func requestKeyframe(reason: String) {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastKeyframeRequestTime > 0.25 else { return }
        lastKeyframeRequestTime = now
        guard let conn = controlConnection else { return }
        if let framed = try? WireFrame.encodeJSON(KeyframeRequest(reason: reason), type: .requestKeyframe) {
            conn.send(content: framed, completion: .contentProcessed { _ in })
        }
    }

    // MARK: - Bonjour & Listeners

    private func startBonjourBrowser() {
        browser?.cancel()
        let params = NWParameters()
        params.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjour(
            type: GlassEaselConstants.bonjourServiceType,
            domain: GlassEaselConstants.bonjourDomain
        )
        let newBrowser = NWBrowser(for: descriptor, using: params)
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            let hosts: [DiscoveredMacHost] = results.compactMap { result in
                if case .service(let name, _, _, _) = result.endpoint {
                    return DiscoveredMacHost(id: name, name: name, endpoint: result.endpoint)
                }
                return nil
            }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

            Task { @MainActor [weak self] in
                self?.discoveredHosts = hosts
            }
        }
        newBrowser.start(queue: ioQueue)
        browser = newBrowser
    }

    private func startUSBListeners() {
        usbControlListener?.cancel()
        usbVideoListener?.cancel()

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcpOptions)

        if let controlPort = NWEndpoint.Port(rawValue: GlassEaselConstants.usbControlPort),
           let ctrlListener = try? NWListener(using: params, on: controlPort) {
            ctrlListener.stateUpdateHandler = { [weak self] state in
                if case .ready = state {
                    Task { @MainActor [weak self] in
                        self?.isUSBReady = true
                    }
                }
            }
            ctrlListener.newConnectionHandler = { [weak self] conn in
                Task { @MainActor [weak self] in
                    self?.attachControlConnection(conn, transport: .usb)
                }
            }
            ctrlListener.start(queue: ioQueue)
            usbControlListener = ctrlListener
        }

        if let videoPort = NWEndpoint.Port(rawValue: GlassEaselConstants.usbVideoPort),
           let vidListener = try? NWListener(using: params, on: videoPort) {
            vidListener.newConnectionHandler = { [weak self] conn in
                Task { @MainActor [weak self] in
                    self?.attachUSBVideoConnection(conn)
                }
            }
            vidListener.start(queue: ioQueue)
            usbVideoListener = vidListener
        }
    }

    private func startUDPVideoListener() {
        udpVideoListener?.cancel()
        let udpParams = NWParameters.udp
        udpParams.serviceClass = .interactiveVideo

        guard let listener = try? NWListener(using: udpParams) else { return }
        listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state, let assignedPort = listener.port?.rawValue {
                Task { @MainActor [weak self] in
                    self?.udpListenPort = assignedPort
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: self?.ioQueue ?? .global())
            self?.receiveUDPDatagrams(on: connection)
        }
        listener.start(queue: ioQueue)
        udpVideoListener = listener
    }

    nonisolated private func receiveUDPDatagrams(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                Task { @MainActor [weak self] in
                    self?.handleUDPDatagram(data)
                }
            }
            if error == nil {
                self.receiveUDPDatagrams(on: connection)
            }
        }
    }

    private func handleUDPDatagram(_ datagram: Data) {
        guard activeTransport == .wifi, isConnected else { return }
        guard let events = try? udpReassembler.ingest(datagram) else { return }
        for event in events {
            switch event {
            case .codecConfig(let config):
                videoDecoder.configure(config)
            case .frame(let packet):
                videoDecoder.decodeAndDisplay(packet)
            case .frameDroppedRequestKeyframe:
                requestKeyframe(reason: "udp-loss")
            }
        }
    }

    // MARK: - Connection Lifecycle

    private func attachControlConnection(_ conn: NWConnection, transport: TransportKind) {
        controlConnection?.cancel()
        controlConnection = conn
        controlDecoder.reset()
        activeTransport = transport

        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.controlConnection === conn else { return }
                switch state {
                case .ready:
                    self.isConnected = true
                    self.statusMessage = "Connected via \(transport.displayName)"
                    self.sendHello(transport: transport)
                    self.startPingTimer()
                    self.receiveControlLoop(on: conn)
                case .failed(let error):
                    self.disconnect()
                    self.statusMessage = "Connection failed: \(error.localizedDescription)"
                case .cancelled:
                    break
                default:
                    break
                }
            }
        }
        conn.start(queue: ioQueue)
    }

    private func attachUSBVideoConnection(_ conn: NWConnection) {
        usbVideoConnection?.cancel()
        usbVideoConnection = conn
        usbVideoDecoder.reset()

        conn.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.receiveUSBVideoLoop(on: conn)
            }
        }
        conn.start(queue: ioQueue)
    }

    nonisolated private func receiveControlLoop(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                Task { @MainActor [weak self] in
                    guard let self, self.controlConnection === conn else { return }
                    if let frames = try? self.controlDecoder.append(data) {
                        for frame in frames {
                            self.handleControlFrame(frame)
                        }
                    }
                }
            }
            if isComplete || error != nil {
                Task { @MainActor [weak self] in
                    if self?.controlConnection === conn {
                        self?.disconnect()
                    }
                }
            } else {
                self.receiveControlLoop(on: conn)
            }
        }
    }

    nonisolated private func receiveUSBVideoLoop(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                Task { @MainActor [weak self] in
                    guard let self, self.usbVideoConnection === conn else { return }
                    if let frames = try? self.usbVideoDecoder.append(data) {
                        for frame in frames {
                            self.handleUSBVideoFrame(frame)
                        }
                    }
                }
            }
            if !isComplete && error == nil {
                self.receiveUSBVideoLoop(on: conn)
            }
        }
    }

    private func handleControlFrame(_ frame: WireFrame) {
        switch frame.type {
        case .streamConfig:
            if let config = try? JSONDecoder().decode(HostStreamConfig.self, from: frame.payload) {
                streamConfig = config
                expressKeyLayout = config.expressKeyLayout
            }

        case .expressKeyLayout:
            if let layout = try? JSONDecoder().decode(ExpressKeyLayout.self, from: frame.payload) {
                expressKeyLayout = layout
            }

        case .videoConfig:
            if let config = try? VideoCodecConfig.decodeBinary(frame.payload) {
                videoDecoder.configure(config)
            }

        case .pong:
            if let pong = try? JSONDecoder().decode(PingPong.self, from: frame.payload) {
                let nowUs = UInt64(CFAbsoluteTimeGetCurrent() * 1_000_000.0)
                if nowUs >= pong.sentTimestampUs {
                    rttMilliseconds = Double(nowUs - pong.sentTimestampUs) / 1000.0
                }
            }

        default:
            break
        }
    }

    private func handleUSBVideoFrame(_ frame: WireFrame) {
        switch frame.type {
        case .videoConfig:
            if let config = try? VideoCodecConfig.decodeBinary(frame.payload) {
                videoDecoder.configure(config)
            }
        case .videoFrame:
            if let packet = try? VideoFramePacket.decodeBinary(frame.payload) {
                videoDecoder.decodeAndDisplay(packet)
            }
        default:
            break
        }
    }

    private func sendHello(transport: TransportKind) {
        let screen = UIScreen.main
        let bounds = screen.nativeBounds
        let landscapeW = Int(max(bounds.width, bounds.height))
        let landscapeH = Int(min(bounds.width, bounds.height))

        let hello = ClientHello(
            deviceName: UIDevice.current.name,
            screenPixelWidth: landscapeW,
            screenPixelHeight: landscapeH,
            screenScale: Double(screen.scale),
            preferredCodec: preferredCodec,
            udpVideoPort: (transport == .wifi) ? udpListenPort : 0
        )

        if let encoded = try? WireFrame.encodeJSON(hello, type: .hello), let conn = controlConnection {
            conn.send(content: encoded, completion: .contentProcessed { _ in })
        }
    }

    private func startPingTimer() {
        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isConnected, let conn = self.controlConnection else { return }
                self.pingSequence &+= 1
                let ping = PingPong(
                    sequence: self.pingSequence,
                    sentTimestampUs: UInt64(CFAbsoluteTimeGetCurrent() * 1_000_000.0)
                )
                if let encoded = try? WireFrame.encodeJSON(ping, type: .ping) {
                    conn.send(content: encoded, completion: .contentProcessed { _ in })
                }
            }
        }
    }
}
