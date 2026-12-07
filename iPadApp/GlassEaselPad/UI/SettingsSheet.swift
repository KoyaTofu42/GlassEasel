// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import GlassEaselProtocol
import SwiftUI

struct SettingsSheet: View {
    @ObservedObject var connection: PadConnectionManager
    @Binding var sidebarSideRaw: String
    @Binding var showHoverRing: Bool
    @Binding var showHUD: Bool
    @Binding var allowFingerFallback: Bool

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Connection") {
                    LabeledContent("Transport", value: connection.activeTransport.displayName)
                    if let config = connection.streamConfig {
                        LabeledContent("Host", value: config.hostName)
                        LabeledContent("Source", value: config.sourceName)
                        LabeledContent("Resolution", value: "\(config.videoWidth) × \(config.videoHeight) @ \(config.targetFPS) FPS")
                    }
                    LabeledContent("Latency (RTT)", value: String(format: "%.1f ms", connection.rttMilliseconds))

                    Button("Request Keyframe Refresh") {
                        connection.requestKeyframe(reason: "manual-refresh")
                    }
                }

                Section("Workspace & Stylus") {
                    Picker("Express Keys Dock Side", selection: $sidebarSideRaw) {
                        ForEach(SidebarDockSide.allCases) { side in
                            Text(side.rawValue).tag(side.rawValue)
                        }
                    }
                    Toggle("Show Local Hover Ring", isOn: $showHoverRing)
                    Toggle("Show Telemetry Pill", isOn: $showHUD)
                    Toggle("Allow Finger Touch (Disables Strict Palm Rejection)", isOn: $allowFingerFallback)
                }

                Section("Express Keys Preset") {
                    ForEach(ExpressKeyLayout.builtInPresets, id: \.presetName) { preset in
                        Button {
                            connection.updateExpressKeyLayout(preset)
                        } label: {
                            HStack {
                                Text(preset.presetName)
                                Spacer()
                                if connection.expressKeyLayout.presetName == preset.presetName {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                }

                Section {
                    Button(role: .destructive) {
                        connection.disconnect()
                        dismiss()
                    } label: {
                        Text("Disconnect Session")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .navigationTitle("GlassEasel Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
