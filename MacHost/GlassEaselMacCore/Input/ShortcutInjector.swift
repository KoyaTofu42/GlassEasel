// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import CoreGraphics
import Foundation
import GlassEaselProtocol

/// Executes Express Key tap shortcuts and momentary held modifiers/keys via CoreGraphics.
/// Maintains live modifier state so concurrent Apple Pencil strokes inherit held flags (`⇧`, `⌥`, `⌘`, `⌃`).
public final class ShortcutInjector: @unchecked Sendable {
    private let lock = NSLock()
    private let eventSource: CGEventSource?
    private var heldItems: [UUID: ExpressKeyAction] = [:]

    public init() {
        self.eventSource = CGEventSource(stateID: .hidSystemState)
    }

    /// Current combined modifier flags from all held Express Keys (queried by `StylusInjector`).
    public var activeModifierFlags: CGEventFlags {
        lock.lock()
        defer { lock.unlock() }
        var combined: ExpressKeyModifiers = []
        for action in heldItems.values {
            combined.formUnion(action.modifiers)
        }
        return Self.cgEventFlags(for: combined)
    }

    public func handle(_ event: ExpressKeyEvent) {
        switch event.action.behavior {
        case .toggleEraser:
            // Handled locally by the iPad stylus stream; no macOS key synthesis needed.
            return

        case .tap:
            guard event.isPressed, let keyCode = event.action.keyCode else { return }
            postKeyTap(keyCode: keyCode, modifiers: event.action.modifiers)

        case .hold:
            if event.isPressed {
                lock.lock()
                let alreadyHeld = heldItems[event.keyID] != nil
                heldItems[event.keyID] = event.action
                lock.unlock()
                guard !alreadyHeld else { return }

                let flags = activeModifierFlags
                if let keyCode = event.action.keyCode {
                    postKey(keyCode: keyCode, keyDown: true, flags: flags)
                } else {
                    postFlagsChanged(flags: flags)
                }
            } else {
                lock.lock()
                let removed = heldItems.removeValue(forKey: event.keyID)
                lock.unlock()
                guard let removed else { return }

                let flags = activeModifierFlags
                if let keyCode = removed.keyCode {
                    postKey(keyCode: keyCode, keyDown: false, flags: flags)
                } else {
                    postFlagsChanged(flags: flags)
                }
            }
        }
    }

    /// Releases every currently held key and clears modifier flags (called on disconnect or quit).
    public func releaseAllHeldKeys() {
        lock.lock()
        let items = heldItems
        heldItems.removeAll()
        lock.unlock()

        guard !items.isEmpty else { return }

        for action in items.values {
            if let keyCode = action.keyCode {
                postKey(keyCode: keyCode, keyDown: false, flags: [])
            }
        }
        postFlagsChanged(flags: [])
    }

    public static func cgEventFlags(for modifiers: ExpressKeyModifiers) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.shift)   { flags.insert(.maskShift) }
        if modifiers.contains(.option)  { flags.insert(.maskAlternate) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        return flags
    }

    private func postKeyTap(keyCode: UInt16, modifiers: ExpressKeyModifiers) {
        let flags = Self.cgEventFlags(for: modifiers).union(activeModifierFlags)
        postKey(keyCode: keyCode, keyDown: true, flags: flags)
        postKey(keyCode: keyCode, keyDown: false, flags: flags)
    }

    private func postKey(keyCode: UInt16, keyDown: Bool, flags: CGEventFlags) {
        guard let event = CGEvent(
            keyboardEventSource: eventSource,
            virtualKey: CGKeyCode(keyCode),
            keyDown: keyDown
        ) else { return }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }

    private func postFlagsChanged(flags: CGEventFlags) {
        // Virtual key 0x37 (Left Command) / 0x38 (Left Shift) flagsChanged notification updates system modifier state.
        guard let event = CGEvent(keyboardEventSource: eventSource, virtualKey: 0x37, keyDown: false) else {
            return
        }
        event.type = .flagsChanged
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }
}
