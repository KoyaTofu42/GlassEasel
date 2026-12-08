// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import AppKit
import CoreGraphics
#if canImport(GlassEaselMacCore)
import GlassEaselMacCore
#endif

/// Launches a translucent fullscreen overlay on the active display so the user can drag a custom capture region.
@MainActor
final class RegionSelectionOverlayController {
    private var windows: [NSWindow] = []
    private var completion: ((CaptureSourceSelection?) -> Void)?

    func beginSelection(completion: @escaping (CaptureSourceSelection?) -> Void) {
        self.completion = completion
        NSCursor.crosshair.push()

        for screen in NSScreen.screens {
            let window = NSWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = NSColor.black.withAlphaComponent(0.25)
            window.ignoresMouseEvents = false
            window.hasShadow = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

            let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID)
                ?? CGMainDisplayID()
            let view = RegionDragView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.onComplete = { [weak self] appKitLocalRect in
                guard let self else { return }
                if let appKitLocalRect, appKitLocalRect.width >= 32, appKitLocalRect.height >= 32 {
                    // Convert AppKit bottom-left view coordinates into top-left display-local Quartz coordinates.
                    let topLeftY = screen.frame.height - appKitLocalRect.maxY
                    let quartzLocalRect = CGRect(
                        x: appKitLocalRect.minX,
                        y: topLeftY,
                        width: appKitLocalRect.width,
                        height: appKitLocalRect.height
                    )
                    self.finish(with: .region(displayID: displayID, localRect: quartzLocalRect))
                } else {
                    self.finish(with: nil)
                }
            }
            window.contentView = view
            window.makeKeyAndOrderFront(nil)
            windows.append(window)
        }
    }

    private func finish(with selection: CaptureSourceSelection?) {
        NSCursor.pop()
        for window in windows {
            window.orderOut(nil)
        }
        windows.removeAll()
        let cb = completion
        completion = nil
        cb?(selection)
    }
}

private final class RegionDragView: NSView {
    var onComplete: ((CGRect?) -> Void)?
    private var startPoint: CGPoint?
    private var currentPoint: CGPoint?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onComplete?(nil)
        }
    }

    override func mouseDown(with event: NSEvent) {
        startPoint = convert(event.locationInWindow, from: nil)
        currentPoint = startPoint
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        currentPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        currentPoint = convert(event.locationInWindow, from: nil)
        let rect = selectionRect()
        onComplete?(rect)
    }

    private func selectionRect() -> CGRect? {
        guard let start = startPoint, let current = currentPoint else { return nil }
        return CGRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let rect = selectionRect() else { return }

        NSColor.clear.setFill()
        rect.fill(using: .copy)

        let path = NSBezierPath(rect: rect)
        path.lineWidth = 2.0
        NSColor.systemBlue.setStroke()
        path.stroke()
    }
}
