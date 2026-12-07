// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import SwiftUI
import UIKit

@main
struct GlassEaselPadApp: App {
    @StateObject private var connectionManager = PadConnectionManager()

    var body: some Scene {
        WindowGroup {
            RootPadView(connection: connectionManager)
                .preferredColorScheme(.dark)
                .onAppear {
                    UIApplication.shared.isIdleTimerDisabled = true
                    connectionManager.startDiscoveryAndUSBListeners()
                }
                .onDisappear {
                    UIApplication.shared.isIdleTimerDisabled = false
                }
        }
    }
}

private struct RootPadView: View {
    @ObservedObject var connection: PadConnectionManager

    var body: some View {
        Group {
            if connection.isConnected {
                GlassEaselWorkspaceView(connection: connection)
            } else {
                ConnectionView(connection: connection)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: connection.isConnected)
    }
}
