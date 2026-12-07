// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import GlassEaselProtocol
import SwiftUI

struct ExpressKeyEditorView: View {
    @ObservedObject var viewModel: HostViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Menu("Load Preset: \(viewModel.expressKeyLayout.presetName)") {
                    ForEach(ExpressKeyLayout.builtInPresets, id: \.presetName) { preset in
                        Button(preset.presetName) {
                            viewModel.updateExpressKeyLayout(preset)
                        }
                    }
                }
                .frame(width: 220)

                Spacer()

                Button {
                    var updated = viewModel.expressKeyLayout
                    updated.items.append(ExpressKeyItem(
                        label: "Shortcut",
                        symbolName: "command",
                        action: ExpressKeyAction(keyCode: MacVirtualKeyCode.b.rawValue, modifiers: [], behavior: .tap)
                    ))
                    viewModel.updateExpressKeyLayout(updated)
                } label: {
                    Label("Add Key", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(16)

            Divider()

            List {
                ForEach(viewModel.expressKeyLayout.items) { item in
                    ExpressKeyRowEditor(
                        item: bindingForItem(item.id),
                        onDelete: {
                            var updated = viewModel.expressKeyLayout
                            updated.items.removeAll { $0.id == item.id }
                            viewModel.updateExpressKeyLayout(updated)
                        }
                    )
                }
                .onMove { from, to in
                    var updated = viewModel.expressKeyLayout
                    updated.items.move(fromOffsets: from, toOffset: to)
                    viewModel.updateExpressKeyLayout(updated)
                }
            }
        }
    }

    private func bindingForItem(_ id: UUID) -> Binding<ExpressKeyItem> {
        Binding(
            get: {
                viewModel.expressKeyLayout.items.first { $0.id == id }
                    ?? ExpressKeyItem(id: id, label: "", symbolName: "command", action: ExpressKeyAction())
            },
            set: { newValue in
                var updated = viewModel.expressKeyLayout
                if let idx = updated.items.firstIndex(where: { $0.id == id }) {
                    updated.items[idx] = newValue
                    viewModel.updateExpressKeyLayout(updated)
                }
            }
        )
    }
}

private struct ExpressKeyRowEditor: View {
    @Binding var item: ExpressKeyItem
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.symbolName)
                .frame(width: 22)
                .foregroundStyle(.secondary)

            TextField("Label", text: $item.label)
                .textFieldStyle(.roundedBorder)
                .frame(width: 95)

            Picker("Mode", selection: $item.action.behavior) {
                ForEach(ExpressKeyBehavior.allCases) { behavior in
                    Text(behavior.displayName).tag(behavior)
                }
            }
            .labelsHidden()
            .frame(width: 135)

            if item.action.behavior != .toggleEraser {
                Picker("Key", selection: keySelectionBinding) {
                    Text("Modifier Only").tag(Optional<MacVirtualKeyCode>.none)
                    ForEach(MacVirtualKeyCode.allCases) { vk in
                        Text(vk.displayName).tag(Optional(vk))
                    }
                }
                .labelsHidden()
                .frame(width: 110)

                HStack(spacing: 4) {
                    modifierToggle("⌘", flag: .command)
                    modifierToggle("⇧", flag: .shift)
                    modifierToggle("⌥", flag: .option)
                    modifierToggle("⌃", flag: .control)
                }
            }

            Spacer()

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }

    private var keySelectionBinding: Binding<MacVirtualKeyCode?> {
        Binding<MacVirtualKeyCode?>(
            get: { item.action.keyCode.flatMap(MacVirtualKeyCode.init(rawValue:)) },
            set: { newCode in
                item.action.keyCode = newCode?.rawValue
            }
        )
    }

    private func modifierToggle(_ symbol: String, flag: ExpressKeyModifiers) -> some View {
        let active = item.action.modifiers.contains(flag)
        return Button(symbol) {
            if active {
                item.action.modifiers.remove(flag)
            } else {
                item.action.modifiers.insert(flag)
            }
        }
        .buttonStyle(.bordered)
        .tint(active ? .accentColor : .secondary)
        .controlSize(.small)
    }
}
