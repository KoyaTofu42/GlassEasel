// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import Foundation
import GlassEaselProtocol
import Network

/// Advertises GlassEasel over Bonjour (`_glasseasel._tcp`) for local Wi-Fi discovery,
/// serves reliable low-latency `TCP_NODELAY` control/stylus streams, and sends fragmented UDP video.
public final class BonjourTransportServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.glasseasel.bonjour", qos: .userInteractive)
    private let lock = NSLock()

    private var listener: NWListener?
    private var activeControlConnection: NWConnection?
    private var activeUDPConnection: NWConnection?
    private var frameDecoder = FrameDecoder()

    public var onClientConnected: (@Sendable () -> Void)?
    public var onClientDisconnected: (@Sendable () -> Void)?
    public var onControlFrame: (@Sendable (WireFrame) -> Void)?

    public init() {}

    public func start(serviceName: String? = nil) throws {
        stop()

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 5

        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.includePeerToPeer = true

        let newListener = try NWListener(using: params)
        newListener.service = NWListener.Service(
            name: serviceName ?? Host.current().localizedName ?? "GlassEasel Mac",
            type: GlassEaselConstants.bonjourServiceType,
            domain: GlassEaselConstants.bonjourDomain
        )

        newListener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }

        newListener.start(queue: queue)

        lock.lock()
        self.listener = newListener
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        let oldListener = listener
        let oldControl = activeControlConnection
        let oldUDP = activeUDPConnection
        listener = nil
        activeControlConnection = nil
        activeUDPConnection = nil
        frameDecoder.reset()
        lock.unlock()

        oldListener?.cancel()
        oldControl?.cancel()
        oldUDP?.cancel()
    }

    public func configureUDPVideoTarget(port: UInt16) {
        guard port > 0 else { return }

        lock.lock()
        let control = activeControlConnection
        let previousUDP = activeUDPConnection
        activeUDPConnection = nil
        lock.unlock()

        previousUDP?.cancel()

        guard let control,
              case .hostPort(let host, _) = control.endpoint,
              let nwPort = NWEndpoint.Port(rawValue: port) else {
            return
        }

        let udpParams = NWParameters.udp
        udpParams.serviceClass = .interactiveVideo
        let udpConn = NWConnection(host: host, port: nwPort, using: udpParams)
        udpConn.start(queue: queue)

        lock.lock()
        activeUDPConnection = udpConn
        lock.unlock()
    }

    public func sendControlData(_ data: Data) {
        lock.lock()
        let conn = activeControlConnection
        lock.unlock()
        conn?.send(content: data, completion: .contentProcessed { _ in })
    }

    public func sendVideoDatagrams(_ datagrams: [Data]) {
        lock.lock()
        let udp = activeUDPConnection
        lock.unlock()
        guard let udp else { return }
        for datagram in datagrams {
            udp.send(content: datagram, completion: .contentProcessed { _ in })
        }
    }

    public func disconnectClient() {
        lock.lock()
        let oldControl = activeControlConnection
        let oldUDP = activeUDPConnection
        activeControlConnection = nil
        activeUDPConnection = nil
        frameDecoder.reset()
        lock.unlock()

        oldControl?.cancel()
        oldUDP?.cancel()
    }

    // MARK: - Connection Handling

    private func accept(_ connection: NWConnection) {
        lock.lock()
        let previousControl = activeControlConnection
        let previousUDP = activeUDPConnection
        activeControlConnection = connection
        activeUDPConnection = nil
        frameDecoder.reset()
        lock.unlock()

        previousControl?.cancel()
        previousUDP?.cancel()

        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.onClientConnected?()
                self.receiveLoop(on: connection)
            case .failed, .cancelled:
                self.handleClosed(connection)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receiveLoop(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.lock.lock()
                let parsed = try? self.frameDecoder.append(data)
                let cb = self.onControlFrame
                self.lock.unlock()
                if let parsed {
                    for frame in parsed {
                        cb?(frame)
                    }
                }
            }

            if isComplete || error != nil {
                self.handleClosed(connection)
            } else {
                self.receiveLoop(on: connection)
            }
        }
    }

    private func handleClosed(_ connection: NWConnection) {
        lock.lock()
        let wasActive = (activeControlConnection === connection)
        if wasActive {
            activeControlConnection = nil
            activeUDPConnection?.cancel()
            activeUDPConnection = nil
            frameDecoder.reset()
        }
        let cb = onClientDisconnected
        lock.unlock()

        if wasActive {
            cb?()
        }
    }
}
