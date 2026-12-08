// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

#if canImport(GlassEaselMacCore)
import GlassEaselMacCore
#endif
import GlassEaselProtocol
import SwiftUI

struct ControlPanelView: View {
    @ObservedObject var viewModel: HostViewModel

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if !viewModel.permissions.allGranted {
                permissionBanner
                Divider()
            }

            if let error = viewModel.statusError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.callout)
                        .lineLimit(2)
                    Spacer()
                    Button("Dismiss") { viewModel.statusError = nil }
                        .buttonStyle(.borderless)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
                Divider()
            }

            Picker("", selection: $viewModel.activeTab) {
                ForEach(ControlTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Group {
                switch viewModel.activeTab {
                case .display:
                    displaySourceTab
                case .settings:
                    streamSettingsTab
                case .expressKeys:
                    ExpressKeyEditorView(viewModel: viewModel)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "paintbrush.pointed.fill")
                .font(.title2)
                .foregroundStyle(.tint)

            VStack(alignment: .leading, spacing: 2) {
                Text("GlassEasel")
                    .font(.headline)
                Text(viewModel.connectionSummaryText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let transport = viewModel.stats.activeTransport {
                Label(transport.displayName, systemImage: transport == .usb ? "cable.connector" : "wifi")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(transport == .usb ? Color.green.opacity(0.18) : Color.blue.opacity(0.18))
                    .clipShape(Capsule())
            }

            if viewModel.stats.isStreaming {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(String(format: "%.0f FPS • %.1f Mbps", viewModel.stats.encodedFPS, viewModel.stats.bitrateMbps))
                        .font(.caption.monospacedDigit())
                    Text("\(viewModel.stats.stylusEventsPerSec) Hz stylus")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Button("Stop") {
                    Task { await viewModel.stopStreaming() }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !viewModel.permissions.screenRecordingGranted {
                HStack {
                    Label("Screen Recording permission is required to capture PhotoCraft or displays.", systemImage: "rectangle.dashed.badge.record")
                        .font(.callout)
                    Spacer()
                    Button("Grant Screen Recording") {
                        PermissionChecker.requestScreenRecordingPrompt()
                        PermissionChecker.openScreenRecordingSettings()
                    }
                    .buttonStyle(.bordered)
                }
            }
            if !viewModel.permissions.accessibilityGranted {
                HStack {
                    Label("Accessibility permission is required to inject Apple Pencil pressure, tilt & shortcuts.", systemImage: "hand.point.up.left")
                        .font(.callout)
                    Spacer()
                    Button("Grant Accessibility") {
                        PermissionChecker.requestAccessibilityPrompt()
                        PermissionChecker.openAccessibilitySettings()
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.yellow.opacity(0.12))
    }

    private var displaySourceTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Virtual Extended Display Card
                GroupBox {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Virtual Extended Display (2nd Screen)")
                                .font(.headline)
                            Text("Creates an independent HiDPI monitor so you can drag PhotoCraft directly onto your iPad.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("Preset", selection: $viewModel.selectedVirtualPreset) {
                            ForEach(VirtualDisplayPreset.allPresets) { preset in
                                Text(preset.name).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 210)
                        .disabled(viewModel.virtualDisplayActive)

                        Button(viewModel.virtualDisplayActive ? "Destroy" : "Create & Stream") {
                            Task { await viewModel.toggleVirtualDisplay() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!VirtualDisplayController.isSupported)
                    }
                    .padding(6)
                }

                // Region Capture Card
                GroupBox {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Custom Canvas Region")
                                .font(.headline)
                            Text("Drag a rectangle over any part of your screen (e.g., just the PhotoCraft canvas area).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Select Region…") {
                            viewModel.beginInteractiveRegionSelection()
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(6)
                }

                // Windows Section (PhotoCraft & Creative Apps prioritized)
                HStack {
                    Text("App Windows")
                        .font(.headline)
                    Spacer()
                    Button {
                        Task { await viewModel.refreshShareableContent() }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                }

                if viewModel.windows.isEmpty {
                    Text("No capturable windows found. Open PhotoCraft or another app and click Refresh.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 6) {
                        ForEach(viewModel.windows) { window in
                            let isSelected = viewModel.selectedSource == .window(window.windowID)
                            HStack(spacing: 10) {
                                Image(systemName: window.isCreativePriorityApp ? "paintbrush.fill" : "macwindow")
                                    .foregroundStyle(window.isCreativePriorityApp ? Color.accentColor : Color.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(window.displayTitle)
                                        .font(.body.weight(window.isCreativePriorityApp ? .semibold : .regular))
                                        .lineLimit(1)
                                    Text("\(Int(window.frame.width)) × \(Int(window.frame.height))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(isSelected ? "Streaming" : "Stream Window") {
                                    Task { await viewModel.startStreaming(.window(window.windowID)) }
                                }
                                .buttonStyle(.bordered)
                                .tint(isSelected ? .green : .accentColor)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(Color.primary.opacity(isSelected ? 0.08 : 0.03))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }

                // Displays Section
                Text("Displays")
                    .font(.headline)

                VStack(spacing: 6) {
                    ForEach(viewModel.displays) { display in
                        let sel: CaptureSourceSelection = display.isVirtual
                            ? .virtualDisplay(display.displayID)
                            : .display(display.displayID)
                        let isSelected = viewModel.selectedSource == sel
                        HStack {
                            Image(systemName: display.isVirtual ? "ipad.landscape" : "display")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(display.name)
                                    .font(.body.weight(.medium))
                                Text("\(Int(display.bounds.width)) × \(Int(display.bounds.height))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(isSelected ? "Streaming" : "Mirror Display") {
                                Task { await viewModel.startStreaming(sel) }
                            }
                            .buttonStyle(.bordered)
                            .tint(isSelected ? .green : .accentColor)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.primary.opacity(isSelected ? 0.08 : 0.03))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .padding(16)
        }
    }

    private var streamSettingsTab: some View {
        Form {
            Section("Video Encoding (VideoToolbox)") {
                Picker("Codec", selection: $viewModel.settings.codec) {
                    ForEach(VideoCodec.allCases) { codec in
                        Text(codec.displayName).tag(codec)
                    }
                }
                Picker("Target Frame Rate", selection: $viewModel.settings.targetFPS) {
                    Text("60 FPS").tag(60)
                    Text("120 FPS (ProMotion)").tag(120)
                }
                Stepper("Wi-Fi Bitrate: \(viewModel.settings.wifiBitrateMbps) Mbps",
                        value: $viewModel.settings.wifiBitrateMbps, in: 6...45, step: 2)
                Stepper("USB Bitrate: \(viewModel.settings.usbBitrateMbps) Mbps",
                        value: $viewModel.settings.usbBitrateMbps, in: 15...80, step: 5)
            }

            Section("Canvas Mapping") {
                Picker("Aspect Scaling", selection: $viewModel.settings.fitMode) {
                    ForEach(StreamFitMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Toggle("Show macOS Cursor in Stream", isOn: $viewModel.settings.showsCursor)
            }

            HStack {
                Spacer()
                Button("Apply Settings") {
                    Task { await viewModel.applySettings() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .formStyle(.grouped)
    }
}
