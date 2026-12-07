// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import Darwin
import Foundation

public struct USBMuxDevice: Sendable, Equatable, Identifiable {
    public let deviceID: Int
    public let serialNumber: String
    public let productID: Int
    public let connectionType: String

    public var id: Int { deviceID }

    public init(deviceID: Int, serialNumber: String, productID: Int, connectionType: String) {
        self.deviceID = deviceID
        self.serialNumber = serialNumber
        self.productID = productID
        self.connectionType = connectionType
    }
}

public enum USBMuxEvent: Sendable, Equatable {
    case attached(USBMuxDevice)
    case detached(deviceID: Int)
    case result(number: Int, tag: UInt32)
}

public enum USBMuxError: Error, LocalizedError, Sendable {
    case socketCreationFailed(Int32)
    case socketConnectFailed(Int32)
    case sendFailed
    case receiveFailed
    case malformedPacket
    case connectRejected(resultCode: Int)

    public var errorDescription: String? {
        switch self {
        case .socketCreationFailed(let code): return "Failed to create Unix socket (errno \(code))."
        case .socketConnectFailed(let code): return "Failed to connect to /var/run/usbmuxd (errno \(code))."
        case .sendFailed: return "Failed to write packet to usbmuxd."
        case .receiveFailed: return "Failed to read response from usbmuxd."
        case .malformedPacket: return "Received malformed plist packet from usbmuxd."
        case .connectRejected(let code): return "usbmuxd rejected USB port connection (result \(code))."
        }
    }
}

/// Pure, unit-testable encoder/decoder for the macOS `/var/run/usbmuxd` binary-header + XML-plist protocol.
public enum USBMuxCodec {
    public static let headerSize: Int = 16
    public static let protocolVersionPlist: UInt32 = 1
    public static let messageTypePlist: UInt32 = 8

    public static func encodePlistPacket(_ dictionary: [String: Any], tag: UInt32) throws -> Data {
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: dictionary,
            format: .xml,
            options: 0
        )
        let totalLength = UInt32(headerSize + plistData.count)

        var packet = Data(capacity: Int(totalLength))
        appendLittleEndian(totalLength, to: &packet)
        appendLittleEndian(protocolVersionPlist, to: &packet)
        appendLittleEndian(messageTypePlist, to: &packet)
        appendLittleEndian(tag, to: &packet)
        packet.append(plistData)
        return packet
    }

    public static func encodeListenPacket(tag: UInt32, progName: String = "GlassEasel") throws -> Data {
        let dict: [String: Any] = [
            "MessageType": "Listen",
            "ClientVersionString": "1.0",
            "ProgName": progName,
            "kLibUSBMuxVersion": 3
        ]
        return try encodePlistPacket(dict, tag: tag)
    }

    public static func encodeConnectPacket(
        deviceID: Int,
        port: UInt16,
        tag: UInt32,
        progName: String = "GlassEasel"
    ) throws -> Data {
        // usbmuxd requires PortNumber in network byte order (big-endian / htons).
        let networkPort = Int(port.bigEndian)
        let dict: [String: Any] = [
            "MessageType": "Connect",
            "ClientVersionString": "1.0",
            "ProgName": progName,
            "DeviceID": deviceID,
            "PortNumber": networkPort
        ]
        return try encodePlistPacket(dict, tag: tag)
    }

    public static func decodeHeader(from data: Data) -> (length: UInt32, version: UInt32, message: UInt32, tag: UInt32)? {
        guard data.count >= headerSize else { return nil }
        let length = readLittleEndianUInt32(from: data, at: 0)
        let version = readLittleEndianUInt32(from: data, at: 4)
        let message = readLittleEndianUInt32(from: data, at: 8)
        let tag = readLittleEndianUInt32(from: data, at: 12)
        return (length, version, message, tag)
    }

    public static func decodeEvent(payload: Data, tag: UInt32) throws -> USBMuxEvent? {
        guard let plist = try PropertyListSerialization.propertyList(
            from: payload,
            options: [],
            format: nil
        ) as? [String: Any],
              let messageType = plist["MessageType"] as? String else {
            throw USBMuxError.malformedPacket
        }

        switch messageType {
        case "Attached":
            guard let deviceID = plist["DeviceID"] as? Int,
                  let props = plist["Properties"] as? [String: Any] else {
                return nil
            }
            let connType = (props["ConnectionType"] as? String) ?? "USB"
            let serial = (props["SerialNumber"] as? String) ?? ""
            let productID = (props["ProductID"] as? Int) ?? 0
            return .attached(USBMuxDevice(
                deviceID: deviceID,
                serialNumber: serial,
                productID: productID,
                connectionType: connType
            ))

        case "Detached":
            guard let deviceID = plist["DeviceID"] as? Int else { return nil }
            return .detached(deviceID: deviceID)

        case "Result":
            let number = (plist["Number"] as? Int) ?? -1
            return .result(number: number, tag: tag)

        default:
            return nil
        }
    }

    private static func appendLittleEndian(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func readLittleEndianUInt32(from data: Data, at offset: Int) -> UInt32 {
        let base = data.index(data.startIndex, offsetBy: offset)
        let b0 = UInt32(data[base])
        let b1 = UInt32(data[data.index(base, offsetBy: 1)]) << 8
        let b2 = UInt32(data[data.index(base, offsetBy: 2)]) << 16
        let b3 = UInt32(data[data.index(base, offsetBy: 3)]) << 24
        return b0 | b1 | b2 | b3
    }
}

/// Monitors USB-attached iOS/iPadOS devices via `/var/run/usbmuxd` and opens direct TCP tunnels
/// to local listening ports inside GlassEaselPad.
public final class USBMuxClient: @unchecked Sendable {
    public static let socketPath = "/var/run/usbmuxd"

    private let queue = DispatchQueue(label: "com.glasseasel.usbmux", qos: .utility)
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var isRunning: Bool = false
    private var attachedDevices: [Int: USBMuxDevice] = [:]

    public var onDeviceAttached: (@Sendable (USBMuxDevice) -> Void)?
    public var onDeviceDetached: (@Sendable (Int) -> Void)?

    public init() {}

    deinit {
        stopMonitoring()
    }

    public var currentDevices: [USBMuxDevice] {
        lock.lock()
        defer { lock.unlock() }
        return Array(attachedDevices.values)
    }

    public func startMonitoring() {
        lock.lock()
        guard !isRunning else {
            lock.unlock()
            return
        }
        isRunning = true
        lock.unlock()

        queue.async { [weak self] in
            self?.runListenLoop()
        }
    }

    public func stopMonitoring() {
        lock.lock()
        isRunning = false
        let fd = listenFD
        listenFD = -1
        attachedDevices.removeAll()
        lock.unlock()
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    /// Opens a direct raw socket tunneled over USB to `port` on `deviceID`.
    /// Caller owns the returned file descriptor and must close it when finished.
    public static func connectTunnel(deviceID: Int, port: UInt16) throws -> Int32 {
        let fd = try openUnixSocket()
        do {
            let packet = try USBMuxCodec.encodeConnectPacket(deviceID: deviceID, port: port, tag: 2)
            try writeAll(fd: fd, data: packet)

            guard let (payload, tag) = readNextPacket(fd: fd),
                  let event = try USBMuxCodec.decodeEvent(payload: payload, tag: tag) else {
                throw USBMuxError.receiveFailed
            }

            guard case .result(let number, _) = event, number == 0 else {
                if case .result(let code, _) = event {
                    throw USBMuxError.connectRejected(resultCode: code)
                }
                throw USBMuxError.malformedPacket
            }

            // Disable SIGPIPE on socket writes.
            var noSigPipe: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            return fd
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    // MARK: - Private Socket Helpers

    private func runListenLoop() {
        while isStillRunning() {
            do {
                let fd = try Self.openUnixSocket()
                lock.lock()
                listenFD = fd
                lock.unlock()

                let listenPacket = try USBMuxCodec.encodeListenPacket(tag: 1)
                try Self.writeAll(fd: fd, data: listenPacket)

                while isStillRunning() {
                    guard let (payload, tag) = Self.readNextPacket(fd: fd) else {
                        break
                    }
                    if let event = try? USBMuxCodec.decodeEvent(payload: payload, tag: tag) {
                        handleListenEvent(event)
                    }
                }

                lock.lock()
                if listenFD == fd { listenFD = -1 }
                let staleIDs = Array(attachedDevices.keys)
                attachedDevices.removeAll()
                let detachCb = onDeviceDetached
                lock.unlock()

                Darwin.close(fd)
                for id in staleIDs {
                    detachCb?(id)
                }
            } catch {
                // Retry calmly if usbmuxd restarts or is temporarily busy.
                Thread.sleep(forTimeInterval: 1.5)
            }
        }
    }

    private func handleListenEvent(_ event: USBMuxEvent) {
        switch event {
        case .attached(let device):
            // Only treat physical USB connections as wired USB devices.
            guard device.connectionType.caseInsensitiveCompare("USB") == .orderedSame else { return }
            lock.lock()
            attachedDevices[device.deviceID] = device
            let cb = onDeviceAttached
            lock.unlock()
            cb?(device)

        case .detached(let deviceID):
            lock.lock()
            let existed = attachedDevices.removeValue(forKey: deviceID) != nil
            let cb = onDeviceDetached
            lock.unlock()
            if existed {
                cb?(deviceID)
            }

        case .result:
            break
        }
    }

    private func isStillRunning() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isRunning
    }

    private static func openUnixSocket() throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw USBMuxError.socketCreationFailed(errno)
        }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let sunPathCapacity = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: sunPathCapacity) { dst in
                for i in 0..<min(pathBytes.count, sunPathCapacity - 1) {
                    dst[i] = CChar(bitPattern: pathBytes[i])
                }
                dst[min(pathBytes.count, sunPathCapacity - 1)] = 0
            }
        }

        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, len)
            }
        }
        guard rc == 0 else {
            let err = errno
            Darwin.close(fd)
            throw USBMuxError.socketConnectFailed(err)
        }
        return fd
    }

    private static func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = Darwin.send(fd, base.advanced(by: sent), data.count - sent, 0)
                if n <= 0 {
                    throw USBMuxError.sendFailed
                }
                sent += n
            }
        }
    }

    private static func readExact(fd: Int32, count: Int) -> Data? {
        var buffer = Data(count: count)
        let ok = buffer.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return false }
            var received = 0
            while received < count {
                let n = Darwin.recv(fd, base.advanced(by: received), count - received, 0)
                if n <= 0 {
                    return false
                }
                received += n
            }
            return true
        }
        return ok ? buffer : nil
    }

    private static func readNextPacket(fd: Int32) -> (Data, UInt32)? {
        guard let headerData = readExact(fd: fd, count: USBMuxCodec.headerSize),
              let header = USBMuxCodec.decodeHeader(from: headerData),
              header.length >= UInt32(USBMuxCodec.headerSize) else {
            return nil
        }
        let bodyLen = Int(header.length) - USBMuxCodec.headerSize
        guard let body = readExact(fd: fd, count: bodyLen) else {
            return nil
        }
        return (body, header.tag)
    }
}
