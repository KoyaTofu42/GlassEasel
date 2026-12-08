// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import AppKit
#if canImport(GlassEaselMacCore)
import GlassEaselMacCore
#endif
import SwiftUI

@main
struct GlassEaselMacApp: App {
    @StateObject private var viewModel = HostViewModel()

    var body: some Scene {
        WindowGroup("GlassEasel Host") {
            ControlPanelView(viewModel: viewModel)
                .frame(minWidth: 680, minHeight: 540)
                .onAppear {
                    // Ensure executable launched via SwiftPM activates with standard menu bar & dock icon.
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                    viewModel.bootstrap()
                }
        }
        .defaultSize(width: 760, height: 600)

        MenuBarExtra {
            VStack(alignment: .leading, spacing: 6) {
                Text(viewModel.connectionSummaryText)
                    .font(.headline)

                if viewModel.stats.isStreaming {
                    Text(String(format: "%.0f FPS • %.1f Mbps • %d Hz pen",
                                viewModel.stats.encodedFPS,
                                viewModel.stats.bitrateMbps,
                                viewModel.stats.stylusEventsPerSec))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider()

                if viewModel.stats.isStreaming {
                    Button("Stop Streaming") {
                        Task { await viewModel.stopStreaming() }
                    }
                } else {
                    Button("Refresh Displays & Windows") {
                        Task { await viewModel.refreshShareableContent() }
                    }
                }

                if VirtualDisplayController.isSupported {
                    Button(viewModel.virtualDisplayActive ? "Destroy Virtual Display" : "Create Virtual Display") {
                        Task { await viewModel.toggleVirtualDisplay() }
                    }
                }

                Divider()

                Button("Quit GlassEasel") {
                    viewModel.shutdown()
                    NSApp.terminate(nil)
                }
                .keyboardShortcut("q")
            }
            .padding(6)
        } label: {
            Image(systemName: viewModel.stats.connectedClientName != nil ? "paintbrush.pointed.fill" : "paintbrush.pointed")
        }
    }
}
