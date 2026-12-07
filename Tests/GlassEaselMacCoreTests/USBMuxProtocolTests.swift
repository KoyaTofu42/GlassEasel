// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import Foundation
import GlassEaselMacCore
import Testing

@Suite("USBMuxd Binary + Plist Protocol")
struct USBMuxProtocolTests {

    @Test("Connect packet encodes 16-byte LE header and big-endian htons PortNumber")
    func connectPacketEncoding() throws {
        let port: UInt16 = 24860 // 0x611C -> bigEndian swapped value = 0x1C61 = 7265
        let packet = try USBMuxCodec.encodeConnectPacket(deviceID: 7, port: port, tag: 99)

        let header = USBMuxCodec.decodeHeader(from: packet)
        #expect(header != nil)
        #expect(header?.length == UInt32(packet.count))
        #expect(header?.version == USBMuxCodec.protocolVersionPlist)
        #expect(header?.message == USBMuxCodec.messageTypePlist)
        #expect(header?.tag == 99)

        let payload = packet.subdata(in: USBMuxCodec.headerSize..<packet.count)
        let plist = try PropertyListSerialization.propertyList(from: payload, options: [], format: nil) as? [String: Any]
        #expect(plist?["MessageType"] as? String == "Connect")
        #expect(plist?["DeviceID"] as? Int == 7)
        #expect(plist?["PortNumber"] as? Int == Int(port.bigEndian))
    }

    @Test("Attached, Detached, and Result events decode accurately")
    func eventDecoding() throws {
        let attachedPlist: [String: Any] = [
            "MessageType": "Attached",
            "DeviceID": 12,
            "Properties": [
                "ConnectionType": "USB",
                "SerialNumber": "00008120-0011223344",
                "ProductID": 4778
            ]
        ]
        let attachedData = try PropertyListSerialization.data(fromPropertyList: attachedPlist, format: .xml, options: 0)
        let attachedEvent = try USBMuxCodec.decodeEvent(payload: attachedData, tag: 0)
        #expect(attachedEvent == .attached(USBMuxDevice(
            deviceID: 12,
            serialNumber: "00008120-0011223344",
            productID: 4778,
            connectionType: "USB"
        )))

        let detachedData = try PropertyListSerialization.data(
            fromPropertyList: ["MessageType": "Detached", "DeviceID": 12],
            format: .xml,
            options: 0
        )
        #expect(try USBMuxCodec.decodeEvent(payload: detachedData, tag: 0) == .detached(deviceID: 12))

        let resultData = try PropertyListSerialization.data(
            fromPropertyList: ["MessageType": "Result", "Number": 0],
            format: .xml,
            options: 0
        )
        #expect(try USBMuxCodec.decodeEvent(payload: resultData, tag: 42) == .result(number: 0, tag: 42))
    }
}
