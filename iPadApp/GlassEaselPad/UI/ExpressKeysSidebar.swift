// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import GlassEaselProtocol
import SwiftUI

struct ExpressKeysSidebar: View {
    let layout: ExpressKeyLayout
    @Binding var eraserTipActive: Bool
    let onKeyEvent: (ExpressKeyEvent) -> Void
    let onCollapse: () -> Void
    let onOpenSettings: () -> Void

    @State private var pressedKeys: Set<UUID> = []

    var body: some View {
        VStack(spacing: 8) {
            // Top bar: Collapse & Settings
            HStack(spacing: 6) {
                Button(action: onOpenSettings) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.callout.weight(.semibold))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.1))
                        .clipShape(Circle())
                }
                Button(action: onCollapse) {
                    Image(systemName: "sidebar.left")
                        .font(.callout.weight(.semibold))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.1))
                        .clipShape(Circle())
                }
            }
            .foregroundStyle(.white)
            .padding(.top, 4)

            Divider()
                .overlay(Color.white.opacity(0.15))

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 8) {
                    ForEach(layout.items) { item in
                        ExpressKeyButton(
                            item: item,
                            isActive: isItemActive(item),
                            onPressChanged: { pressed in
                                handlePress(item: item, isPressed: pressed)
                            }
                        )
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        .frame(width: 74)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
    }

    private func isItemActive(_ item: ExpressKeyItem) -> Bool {
        if item.action.behavior == .toggleEraser {
            return eraserTipActive
        }
        return pressedKeys.contains(item.id)
    }

    private func handlePress(item: ExpressKeyItem, isPressed: Bool) {
        if item.action.behavior == .toggleEraser {
            if isPressed {
                eraserTipActive.toggle()
            }
            return
        }

        if isPressed {
            guard !pressedKeys.contains(item.id) else { return }
            pressedKeys.insert(item.id)
            onKeyEvent(ExpressKeyEvent(keyID: item.id, isPressed: true, action: item.action))
        } else {
            guard pressedKeys.remove(item.id) != nil else { return }
            if item.action.behavior == .hold {
                onKeyEvent(ExpressKeyEvent(keyID: item.id, isPressed: false, action: item.action))
            }
        }
    }
}

private struct ExpressKeyButton: View {
    let item: ExpressKeyItem
    let isActive: Bool
    let onPressChanged: (Bool) -> Void

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: item.symbolName)
                .font(.system(size: 16, weight: .semibold))
            Text(item.label)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(1)
            Text(item.shortcutDescription)
                .font(.system(size: 9, weight: .regular, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .foregroundStyle(isActive ? Color.black : Color.white)
        .frame(width: 60, height: 54)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isActive ? Color.white : Color.white.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    item.action.behavior == .hold ? Color.accentColor.opacity(isActive ? 1.0 : 0.45) : Color.clear,
                    lineWidth: 1.2
                )
        )
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    onPressChanged(true)
                }
                .onEnded { _ in
                    onPressChanged(false)
                }
        )
    }
}
