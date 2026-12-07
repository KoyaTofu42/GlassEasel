// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import GlassEaselProtocol
import SwiftUI

enum SidebarDockSide: String, CaseIterable, Identifiable {
    case left = "Left"
    case right = "Right"

    var id: String { rawValue }
}

struct GlassEaselWorkspaceView: View {
    @ObservedObject var connection: PadConnectionManager
    @ObservedObject var decoder: VideoDecoder

    @AppStorage("glasseasel.sidebarSide") private var sidebarSideRaw: String = SidebarDockSide.left.rawValue
    @AppStorage("glasseasel.showHoverRing") private var showHoverRing: Bool = true
    @AppStorage("glasseasel.showHUD") private var showHUD: Bool = true
    @AppStorage("glasseasel.allowFingerFallback") private var allowFingerFallback: Bool = false

    @State private var sidebarCollapsed: Bool = false
    @State private var eraserTipActive: Bool = false
    @State private var showSettings: Bool = false

    init(connection: PadConnectionManager) {
        self.connection = connection
        self.decoder = connection.videoDecoder
    }

    private var sidebarSide: SidebarDockSide {
        SidebarDockSide(rawValue: sidebarSideRaw) ?? .left
    }

    private var effectiveFitMode: StreamFitMode {
        connection.streamConfig?.fitMode ?? .aspectFit
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Edge-to-edge VideoToolbox display + 240Hz Apple Pencil capture layer
            ZStack {
                CanvasDisplayView(decoder: decoder, fitMode: effectiveFitMode)
                PencilCaptureView(
                    videoSize: decoder.videoSize,
                    fitMode: effectiveFitMode,
                    pointerType: eraserTipActive ? .eraser : .pen,
                    allowFingerFallback: allowFingerFallback,
                    showHoverRing: showHoverRing,
                    onStylusBatch: { samples in
                        connection.sendStylusBatch(samples)
                    }
                )
            }
            .ignoresSafeArea()

            // Minimal top telemetry pill
            if showHUD {
                VStack {
                    HStack {
                        Spacer()
                        telemetryPill
                            .padding(.top, 10)
                            .padding(.trailing, 14)
                    }
                    Spacer()
                }
            }

            // Docked collapsible Express Keys Sidebar
            HStack(spacing: 0) {
                if sidebarSide == .right {
                    Spacer()
                }

                if sidebarCollapsed {
                    Button {
                        withAnimation(.spring(response: 0.25)) {
                            sidebarCollapsed = false
                        }
                    } label: {
                        Image(systemName: sidebarSide == .left ? "chevron.right" : "chevron.left")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 64)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .padding(8)
                } else {
                    ExpressKeysSidebar(
                        layout: connection.expressKeyLayout,
                        eraserTipActive: $eraserTipActive,
                        onKeyEvent: { event in
                            connection.sendExpressKeyEvent(event)
                        },
                        onCollapse: {
                            withAnimation(.spring(response: 0.25)) {
                                sidebarCollapsed = true
                            }
                        },
                        onOpenSettings: {
                            showSettings = true
                        }
                    )
                    .padding(.vertical, 12)
                    .padding(.horizontal, 8)
                }

                if sidebarSide == .left {
                    Spacer()
                }
            }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $showSettings) {
            SettingsSheet(
                connection: connection,
                sidebarSideRaw: $sidebarSideRaw,
                showHoverRing: $showHoverRing,
                showHUD: $showHUD,
                allowFingerFallback: $allowFingerFallback
            )
        }
    }

    private var telemetryPill: some View {
        HStack(spacing: 8) {
            Image(systemName: connection.activeTransport == .usb ? "cable.connector" : "wifi")
                .foregroundStyle(connection.activeTransport == .usb ? .green : .blue)
            if let source = connection.streamConfig?.sourceName {
                Text(source)
                    .lineLimit(1)
            }
            if connection.rttMilliseconds > 0 {
                Text(String(format: "%.1f ms", connection.rttMilliseconds))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if eraserTipActive {
                Text("ERASER")
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.pink.opacity(0.35))
                    .clipShape(Capsule())
            }
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .onTapGesture {
            showSettings = true
        }
    }
}
