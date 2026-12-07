// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import Foundation

/// Standard macOS ANSI virtual key codes (matching Carbon `HIToolbox/Events.h`),
/// kept platform-independent so both macOS and iPadOS share one catalog.
public enum MacVirtualKeyCode: UInt16, Sendable, CaseIterable, Identifiable, Codable {
    case a = 0x00
    case s = 0x01
    case d = 0x02
    case f = 0x03
    case h = 0x04
    case g = 0x05
    case z = 0x06
    case x = 0x07
    case c = 0x08
    case v = 0x09
    case b = 0x0B
    case q = 0x0C
    case w = 0x0D
    case e = 0x0E
    case r = 0x0F
    case y = 0x10
    case t = 0x11
    case num1 = 0x12
    case num2 = 0x13
    case num3 = 0x14
    case num4 = 0x15
    case num0 = 0x1D
    case rightBracket = 0x1E
    case o = 0x1F
    case u = 0x20
    case leftBracket = 0x21
    case i = 0x22
    case p = 0x23
    case l = 0x25
    case j = 0x26
    case k = 0x28
    case n = 0x2D
    case m = 0x2E
    case equal = 0x18
    case minus = 0x1B
    case tab = 0x30
    case space = 0x31
    case delete = 0x33
    case escape = 0x35

    public var id: UInt16 { rawValue }

    public var displayName: String {
        switch self {
        case .a: return "A"
        case .b: return "B"
        case .c: return "C"
        case .d: return "D"
        case .e: return "E"
        case .f: return "F"
        case .g: return "G"
        case .h: return "H"
        case .i: return "I"
        case .j: return "J"
        case .k: return "K"
        case .l: return "L"
        case .m: return "M"
        case .n: return "N"
        case .o: return "O"
        case .p: return "P"
        case .q: return "Q"
        case .r: return "R"
        case .s: return "S"
        case .t: return "T"
        case .u: return "U"
        case .v: return "V"
        case .w: return "W"
        case .x: return "X"
        case .y: return "Y"
        case .z: return "Z"
        case .num0: return "0"
        case .num1: return "1"
        case .num2: return "2"
        case .num3: return "3"
        case .num4: return "4"
        case .leftBracket: return "["
        case .rightBracket: return "]"
        case .minus: return "-"
        case .equal: return "+"
        case .tab: return "Tab"
        case .space: return "Space"
        case .delete: return "Delete"
        case .escape: return "Esc"
        }
    }
}

public struct ExpressKeyItem: Sendable, Equatable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var label: String
    public var symbolName: String
    public var action: ExpressKeyAction

    public init(
        id: UUID = UUID(),
        label: String,
        symbolName: String,
        action: ExpressKeyAction
    ) {
        self.id = id
        self.label = label
        self.symbolName = symbolName
        self.action = action
    }

    public var shortcutDescription: String {
        if action.behavior == .toggleEraser {
            return "Tip"
        }
        let mods = action.modifiers.symbolString
        if let code = action.keyCode, let vk = MacVirtualKeyCode(rawValue: code) {
            return mods + vk.displayName
        }
        return mods.isEmpty ? "Key" : mods
    }
}

public struct ExpressKeyLayout: Sendable, Equatable, Codable {
    public var presetName: String
    public var items: [ExpressKeyItem]

    public init(presetName: String, items: [ExpressKeyItem]) {
        self.presetName = presetName
        self.items = items
    }

    /// Default preset tuned for PhotoCraft workflows.
    public static let photoCraftDefault = ExpressKeyLayout(
        presetName: "PhotoCraft",
        items: [
            ExpressKeyItem(
                id: UUID(uuidString: "10000000-0000-0000-0000-000000000001")!,
                label: "Undo",
                symbolName: "arrow.uturn.backward",
                action: ExpressKeyAction(keyCode: MacVirtualKeyCode.z.rawValue, modifiers: [.command], behavior: .tap)
            ),
            ExpressKeyItem(
                id: UUID(uuidString: "10000000-0000-0000-0000-000000000002")!,
                label: "Redo",
                symbolName: "arrow.uturn.forward",
                action: ExpressKeyAction(keyCode: MacVirtualKeyCode.z.rawValue, modifiers: [.command, .shift], behavior: .tap)
            ),
            ExpressKeyItem(
                id: UUID(uuidString: "10000000-0000-0000-0000-000000000003")!,
                label: "Brush",
                symbolName: "paintbrush.pointed",
                action: ExpressKeyAction(keyCode: MacVirtualKeyCode.b.rawValue, modifiers: [], behavior: .tap)
            ),
            ExpressKeyItem(
                id: UUID(uuidString: "10000000-0000-0000-0000-000000000004")!,
                label: "Eraser",
                symbolName: "eraser",
                action: ExpressKeyAction(keyCode: MacVirtualKeyCode.e.rawValue, modifiers: [], behavior: .tap)
            ),
            ExpressKeyItem(
                id: UUID(uuidString: "10000000-0000-0000-0000-000000000005")!,
                label: "Pan",
                symbolName: "hand.raised",
                action: ExpressKeyAction(keyCode: MacVirtualKeyCode.space.rawValue, modifiers: [], behavior: .hold)
            ),
            ExpressKeyItem(
                id: UUID(uuidString: "10000000-0000-0000-0000-000000000006")!,
                label: "Pick",
                symbolName: "eyedropper",
                action: ExpressKeyAction(keyCode: nil, modifiers: [.option], behavior: .hold)
            ),
            ExpressKeyItem(
                id: UUID(uuidString: "10000000-0000-0000-0000-000000000007")!,
                label: "Shift",
                symbolName: "shift",
                action: ExpressKeyAction(keyCode: nil, modifiers: [.shift], behavior: .hold)
            ),
            ExpressKeyItem(
                id: UUID(uuidString: "10000000-0000-0000-0000-000000000008")!,
                label: "Cmd",
                symbolName: "command",
                action: ExpressKeyAction(keyCode: nil, modifiers: [.command], behavior: .hold)
            ),
            ExpressKeyItem(
                id: UUID(uuidString: "10000000-0000-0000-0000-000000000009")!,
                label: "Size -",
                symbolName: "minus.circle",
                action: ExpressKeyAction(keyCode: MacVirtualKeyCode.leftBracket.rawValue, modifiers: [], behavior: .tap)
            ),
            ExpressKeyItem(
                id: UUID(uuidString: "10000000-0000-0000-0000-00000000000A")!,
                label: "Size +",
                symbolName: "plus.circle",
                action: ExpressKeyAction(keyCode: MacVirtualKeyCode.rightBracket.rawValue, modifiers: [], behavior: .tap)
            )
        ]
    )

    /// General preset for Photoshop / Krita / Clip Studio Paint / Affinity.
    public static let generalDrawingDefault = ExpressKeyLayout(
        presetName: "General Drawing",
        items: [
            ExpressKeyItem(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000001")!,
                label: "Undo",
                symbolName: "arrow.uturn.backward",
                action: ExpressKeyAction(keyCode: MacVirtualKeyCode.z.rawValue, modifiers: [.command], behavior: .tap)
            ),
            ExpressKeyItem(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000002")!,
                label: "Redo",
                symbolName: "arrow.uturn.forward",
                action: ExpressKeyAction(keyCode: MacVirtualKeyCode.z.rawValue, modifiers: [.command, .shift], behavior: .tap)
            ),
            ExpressKeyItem(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000003")!,
                label: "Eraser Tip",
                symbolName: "eraser.line.dashed",
                action: ExpressKeyAction(keyCode: nil, modifiers: [], behavior: .toggleEraser)
            ),
            ExpressKeyItem(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000004")!,
                label: "Pan",
                symbolName: "hand.raised",
                action: ExpressKeyAction(keyCode: MacVirtualKeyCode.space.rawValue, modifiers: [], behavior: .hold)
            ),
            ExpressKeyItem(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000005")!,
                label: "Opt",
                symbolName: "option",
                action: ExpressKeyAction(keyCode: nil, modifiers: [.option], behavior: .hold)
            ),
            ExpressKeyItem(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000006")!,
                label: "Shift",
                symbolName: "shift",
                action: ExpressKeyAction(keyCode: nil, modifiers: [.shift], behavior: .hold)
            ),
            ExpressKeyItem(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000007")!,
                label: "Fit",
                symbolName: "arrow.up.left.and.arrow.down.right",
                action: ExpressKeyAction(keyCode: MacVirtualKeyCode.num0.rawValue, modifiers: [.command], behavior: .tap)
            ),
            ExpressKeyItem(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000008")!,
                label: "Deselect",
                symbolName: "selection.pin.in.out",
                action: ExpressKeyAction(keyCode: MacVirtualKeyCode.d.rawValue, modifiers: [.command], behavior: .tap)
            )
        ]
    )

    public static let builtInPresets: [ExpressKeyLayout] = [
        .photoCraftDefault,
        .generalDrawingDefault
    ]
}
