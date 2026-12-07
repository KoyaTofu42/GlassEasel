// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import Darwin
import Foundation
import GlassEaselProtocol

/// Unified macOS transport server managing both wired USB (`usbmuxd` dual-port tunnels)
/// and local Wi-Fi (Bonjour TCP control + UDP video), automatically preferring USB when connected.
public final class HostSessionServer: @unchecked Sendable {
    private let lock = NSLock()
    private let usbQueue = DispatchQueue(label: "com.glasseasel.usb.io", qos: .userInteractive)
    private let usbVideoSendQueue = DispatchQueue(label: "com.glasseasel.usb.video", qos: .userInteractive)

    private let bonjour = BonjourTransportServer()
    private let usbMux = USBMuxClient()

    private var activeTransport: TransportKind?
    private var usbControlFD: Int32 = -1
    private var usbVideoFD: Int32 = -1
    private var usbReadSource: DispatchSourceRead?
    private var usbFrameDecoder = FrameDecoder()
    private var usbPollTimer: DispatchSourceTimer?
    private var connectedUSBDeviceID: Int?
    private var isStarted: Bool = false

    public var onClientConnected: (@Sendable (TransportKind) -> Void)?
    public var onClientDisconnected: (@Sendable () -> Void)?
    public var onControlFrame: (@Sendable (WireFrame, TransportKind) -> Void)?

    public init() {
        wireCallbacks()
    }

    deinit {
        stop()
    }

    public var currentTransport: TransportKind? {
        lock.lock()
        defer { lock.unlock() }
        return activeTransport
    }

    public func start() throws {
        lock.lock()
        guard !isStarted else {
            lock.unlock()
            return
        }
        isStarted = true
        lock.unlock()

        try bonjour.start()
        usbMux.startMonitoring()
        startUSBPollTimer()
    }

    public func stop() {
        lock.lock()
        isStarted = false
        let timer = usbPollTimer
        usbPollTimer = nil
        lock.unlock()

        timer?.cancel()
        teardownUSBTunnels(notifyDisconnect: false)
        usbMux.stopMonitoring()
        bonjour.stop()
    }

    public func configureWiFiUDPVideoPort(_ port: UInt16) {
        lock.lock()
        let transport = activeTransport
        lock.unlock()
        if transport == .wifi {
            bonjour.configureUDPVideoTarget(port: port)
        }
    }

    public func sendControlFrame(_ encodedFrame: Data) {
        lock.lock()
        let transport = activeTransport
        let usbFD = usbControlFD
        lock.unlock()

        switch transport {
        case .usb where usbFD >= 0:
            usbQueue.async { [weak self] in
                if !Self.sendAll(fd: usbFD, data: encodedFrame) {
                    self?.teardownUSBTunnels(notifyDisconnect: true)
                }
            }
        case .wifi:
            bonjour.sendControlData(encodedFrame)
        default:
            break
        }
    }

    public func sendVideoCodecConfig(_ config: VideoCodecConfig) {
        lock.lock()
        let transport = activeTransport
        let usbFD = usbVideoFD
        lock.unlock()

        switch transport {
        case .usb where usbFD >= 0:
            let framed = WireFrame(type: .videoConfig, payload: config.encodeBinary()).encode()
            usbVideoSendQueue.async { [weak self] in
                if !Self.sendAll(fd: usbFD, data: framed) {
                    self?.teardownUSBTunnels(notifyDisconnect: true)
                }
            }
        case .wifi:
            // Send config reliably on TCP AND as a UDP config datagram for instant decoder sync.
            let framed = WireFrame(type: .videoConfig, payload: config.encodeBinary()).encode()
            bonjour.sendControlData(framed)
            let datagrams = VideoUDPChunker.fragment(
                frameID: 0,
                ptsUs: 0,
                codec: config.codec,
                isKeyframe: true,
                isCodecConfig: true,
                payload: config.encodeBinary()
            )
            bonjour.sendVideoDatagrams(datagrams)
        default:
            break
        }
    }

    public func sendVideoFrame(_ packet: VideoFramePacket) {
        lock.lock()
        let transport = activeTransport
        let usbFD = usbVideoFD
        lock.unlock()

        switch transport {
        case .usb where usbFD >= 0:
            let framed = WireFrame(type: .videoFrame, payload: packet.encodeBinary()).encode()
            usbVideoSendQueue.async { [weak self] in
                if !Self.sendAll(fd: usbFD, data: framed) {
                    self?.teardownUSBTunnels(notifyDisconnect: true)
                }
            }
        case .wifi:
            let datagrams = VideoUDPChunker.fragment(
                frameID: packet.frameID,
                ptsUs: packet.ptsUs,
                codec: packet.codec,
                isKeyframe: packet.isKeyframe,
                isCodecConfig: false,
                payload: packet.nalPayload
            )
            bonjour.sendVideoDatagrams(datagrams)
        default:
            break
        }
    }

    // MARK: - Internal Wiring

    private func wireCallbacks() {
        bonjour.onClientConnected = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            // Do not override an active wired USB connection with Wi-Fi.
            if self.activeTransport == .usb {
                self.lock.unlock()
                self.bonjour.disconnectClient()
                return
            }
            self.activeTransport = .wifi
            let cb = self.onClientConnected
            self.lock.unlock()
            cb?(.wifi)
        }

        bonjour.onClientDisconnected = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let wasWiFi = (self.activeTransport == .wifi)
            if wasWiFi {
                self.activeTransport = nil
            }
            let cb = self.onClientDisconnected
            self.lock.unlock()
            if wasWiFi {
                cb?()
            }
        }

        bonjour.onControlFrame = { [weak self] frame in
            guard let self else { return }
            self.lock.lock()
            let isWiFi = (self.activeTransport == .wifi)
            let cb = self.onControlFrame
            self.lock.unlock()
            if isWiFi {
                cb?(frame, .wifi)
            }
        }

        usbMux.onDeviceAttached = { [weak self] device in
            self?.attemptUSBConnect(deviceID: device.deviceID)
        }

        usbMux.onDeviceDetached = { [weak self] deviceID in
            guard let self else { return }
            self.lock.lock()
            let matches = (self.connectedUSBDeviceID == deviceID)
            self.lock.unlock()
            if matches {
                self.teardownUSBTunnels(notifyDisconnect: true)
            }
        }
    }

    private func startUSBPollTimer() {
        let timer = DispatchSource.makeTimerSource(queue: usbQueue)
        timer.schedule(deadline: .now() + 1.0, repeating: 2.0)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let alreadyUSB = (self.activeTransport == .usb)
            self.lock.unlock()
            guard !alreadyUSB else { return }

            for device in self.usbMux.currentDevices {
                self.attemptUSBConnect(deviceID: device.deviceID)
                if self.currentTransport == .usb {
                    break
                }
            }
        }
        lock.lock()
        usbPollTimer = timer
        lock.unlock()
        timer.resume()
    }

    private func attemptUSBConnect(deviceID: Int) {
        usbQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let alreadyUSB = (self.activeTransport == .usb)
            self.lock.unlock()
            guard !alreadyUSB else { return }

            guard let controlFD = try? USBMuxClient.connectTunnel(
                deviceID: deviceID,
                port: GlassEaselConstants.usbControlPort
            ) else {
                return
            }

            guard let videoFD = try? USBMuxClient.connectTunnel(
                deviceID: deviceID,
                port: GlassEaselConstants.usbVideoPort
            ) else {
                Darwin.close(controlFD)
                return
            }

            // Prefer USB immediately; cleanly drop any Wi-Fi client if upgrading.
            self.bonjour.disconnectClient()

            let readSource = DispatchSource.makeReadSource(fileDescriptor: controlFD, queue: self.usbQueue)
            readSource.setEventHandler { [weak self] in
                self?.readUSBControlSocket(fd: controlFD)
            }
            readSource.setCancelHandler {
                Darwin.close(controlFD)
            }

            self.lock.lock()
            self.usbControlFD = controlFD
            self.usbVideoFD = videoFD
            self.usbReadSource = readSource
            self.connectedUSBDeviceID = deviceID
            self.usbFrameDecoder.reset()
            self.activeTransport = .usb
            let cb = self.onClientConnected
            self.lock.unlock()

            readSource.resume()
            cb?(.usb)
        }
    }

    private func readUSBControlSocket(fd: Int32) {
        var chunk = [UInt8](repeating: 0, count: 65_536)
        let n = Darwin.recv(fd, &chunk, chunk.count, 0)
        if n <= 0 {
            teardownUSBTunnels(notifyDisconnect: true)
            return
        }

        let data = Data(chunk[0..<n])
        lock.lock()
        let frames = try? usbFrameDecoder.append(data)
        let cb = onControlFrame
        lock.unlock()

        if let frames {
            for frame in frames {
                cb?(frame, .usb)
            }
        }
    }

    private func teardownUSBTunnels(notifyDisconnect: Bool) {
        lock.lock()
        let wasUSB = (activeTransport == .usb)
        let readSource = usbReadSource
        let videoFD = usbVideoFD
        usbReadSource = nil
        usbControlFD = -1
        usbVideoFD = -1
        connectedUSBDeviceID = nil
        usbFrameDecoder.reset()
        if wasUSB {
            activeTransport = nil
        }
        let cb = onClientDisconnected
        lock.unlock()

        readSource?.cancel()
        if videoFD >= 0 {
            Darwin.shutdown(videoFD, SHUT_RDWR)
            Darwin.close(videoFD)
        }
        if notifyDisconnect && wasUSB {
            cb?()
        }
    }

    private static func sendAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return true }
            var sent = 0
            while sent < data.count {
                let n = Darwin.send(fd, base.advanced(by: sent), data.count - sent, 0)
                if n <= 0 {
                    return false
                }
                sent += n
            }
            return true
        }
    }
}
