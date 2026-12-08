// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import AppKit
import Foundation
#if canImport(GlassEaselMacCore)
import GlassEaselMacCore
#endif
import GlassEaselProtocol

enum ControlTab: String, CaseIterable, Identifiable {
    case display = "Display Source"
    case settings = "Stream Settings"
    case expressKeys = "Express Keys"

    var id: String { rawValue }
}

@MainActor
final class HostViewModel: ObservableObject {
    private static let expressLayoutDefaultsKey = "com.glasseasel.mac.expressKeyLayout"

    @Published var activeTab: ControlTab = .display
    @Published var permissions = PermissionChecker.currentStatus()
    @Published var stats = HostSessionStats()
    @Published var displays: [DisplayDescriptor] = []
    @Published var windows: [WindowDescriptor] = []
    @Published var selectedSource: CaptureSourceSelection?
    @Published var settings = HostStreamSettings()
    @Published var expressKeyLayout: ExpressKeyLayout
    @Published var selectedVirtualPreset: VirtualDisplayPreset = .iPad11
    @Published var virtualDisplayActive: Bool = false
    @Published var statusError: String?

    private let coordinator = HostSessionCoordinator()
    private let virtualDisplayController = VirtualDisplayController()
    private var regionOverlay: RegionSelectionOverlayController?
    private var hasBootstrapped = false
    private var permissionTimer: Timer?

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.expressLayoutDefaultsKey),
           let decoded = try? JSONDecoder().decode(ExpressKeyLayout.self, from: data) {
            self.expressKeyLayout = decoded
        } else {
            self.expressKeyLayout = .photoCraftDefault
        }
    }

    var connectionSummaryText: String {
        if let client = stats.connectedClientName, let transport = stats.activeTransport {
            return "\(client) (\(transport.displayName))"
        }
        if let transport = stats.activeTransport {
            return "Connected via \(transport.displayName)"
        }
        return stats.isListening ? "Waiting for iPad (USB or Wi-Fi)" : "Server Stopped"
    }

    func bootstrap() {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true

        coordinator.onStatsUpdated = { [weak self] newStats in
            Task { @MainActor [weak self] in
                self?.stats = newStats
            }
        }
        coordinator.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.statusError = message
            }
        }

        coordinator.updateExpressKeyLayout(expressKeyLayout)

        do {
            try coordinator.startServer()
        } catch {
            statusError = "Failed to start host server: \(error.localizedDescription)"
        }

        permissions = PermissionChecker.currentStatus()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.permissions = PermissionChecker.currentStatus()
            }
        }

        Task {
            await refreshShareableContent()
        }
    }

    func shutdown() {
        permissionTimer?.invalidate()
        permissionTimer = nil
        coordinator.stopAllSync()
        virtualDisplayController.destroyDisplay()
        virtualDisplayActive = false
    }

    func refreshShareableContent() async {
        permissions = PermissionChecker.currentStatus()
        guard permissions.screenRecordingGranted else {
            displays = []
            windows = []
            return
        }
        do {
            let snapshot = try await ScreenCaptureEngine.fetchShareableContent(
                virtualDisplayID: virtualDisplayController.activeDisplayID
            )
            displays = snapshot.displays
            windows = snapshot.windows
            statusError = nil
        } catch {
            statusError = "Could not enumerate screens/windows: \(error.localizedDescription)"
        }
    }

    func startStreaming(_ selection: CaptureSourceSelection) async {
        selectedSource = selection
        statusError = nil
        do {
            try await coordinator.startStreaming(selection: selection)
        } catch {
            statusError = error.localizedDescription
        }
    }

    func stopStreaming() async {
        await coordinator.stopStreaming()
        selectedSource = nil
    }

    func applySettings() async {
        await coordinator.updateSettings(settings)
    }

    func toggleVirtualDisplay() async {
        if virtualDisplayActive {
            if case .virtualDisplay = selectedSource {
                await stopStreaming()
            }
            virtualDisplayController.destroyDisplay()
            virtualDisplayActive = false
            await refreshShareableContent()
            return
        }

        do {
            let displayID = try virtualDisplayController.createDisplay(
                preset: selectedVirtualPreset,
                name: "GlassEasel Display",
                onTerminated: { [weak self] in
                    self?.virtualDisplayActive = false
                }
            )
            virtualDisplayActive = true
            statusError = nil
            // Allow WindowServer a short moment to register the new virtual screen before SCShareableContent queries it.
            try? await Task.sleep(for: .milliseconds(350))
            await refreshShareableContent()
            await startStreaming(.virtualDisplay(displayID))
        } catch {
            statusError = error.localizedDescription
        }
    }

    func beginInteractiveRegionSelection() {
        let overlay = RegionSelectionOverlayController()
        regionOverlay = overlay
        overlay.beginSelection { [weak self] selection in
            Task { @MainActor [weak self] in
                self?.regionOverlay = nil
                if let selection {
                    await self?.startStreaming(selection)
                }
            }
        }
    }

    func updateExpressKeyLayout(_ layout: ExpressKeyLayout) {
        expressKeyLayout = layout
        if let encoded = try? JSONEncoder().encode(layout) {
            UserDefaults.standard.set(encoded, forKey: Self.expressLayoutDefaultsKey)
        }
        coordinator.updateExpressKeyLayout(layout)
    }
}
