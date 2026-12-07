// Copyright 2026 GlassEasel Contributors
// Licensed under the Apache License, Version 2.0

import GlassEaselProtocol
import SwiftUI

struct ConnectionView: View {
    @ObservedObject var connection: PadConnectionManager
    @State private var manualHost: String = ""
    @State private var manualPort: String = "24860"
    @State private var showManualSheet: Bool = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                VStack(spacing: 10) {
                    Image(systemName: "paintbrush.pointed.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(.tint)
                    Text("GlassEasel")
                        .font(.largeTitle.bold())
                    Text(connection.statusMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 28)

                // USB Auto-Connect Status Banner
                HStack(spacing: 12) {
                    Image(systemName: "cable.connector")
                        .font(.title3)
                        .foregroundStyle(connection.isUSBReady ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(connection.isUSBReady ? "USB-C Wired Mode Ready" : "Starting USB Listener…")
                            .font(.headline)
                        Text("Plug your iPad into your Mac running GlassEasel for lowest-latency wired streaming.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(16)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .frame(maxWidth: 560)

                // Discovered Wi-Fi Macs
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Macs on Local Wi-Fi")
                            .font(.headline)
                        Spacer()
                        Button("Manual IP…") {
                            showManualSheet = true
                        }
                        .font(.callout)
                    }

                    if connection.discoveredHosts.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Searching for GlassEasel on your Mac…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(Color.white.opacity(0.04))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else {
                        VStack(spacing: 8) {
                            ForEach(connection.discoveredHosts) { host in
                                Button {
                                    connection.connectToWiFiHost(host)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "desktopcomputer")
                                            .font(.title3)
                                        Text(host.name)
                                            .font(.body.weight(.medium))
                                        Spacer()
                                        Label("Connect", systemImage: "wifi")
                                            .font(.callout.weight(.semibold))
                                    }
                                    .padding(14)
                                    .background(Color.accentColor.opacity(0.16))
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .frame(maxWidth: 560)

                Spacer()
            }
            .padding(.horizontal, 24)
            .sheet(isPresented: $showManualSheet) {
                NavigationStack {
                    Form {
                        Section("Direct TCP Host") {
                            TextField("Mac IP or hostname (e.g. 192.168.1.25)", text: $manualHost)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            TextField("Port", text: $manualPort)
                                .keyboardType(.numberPad)
                        }
                    }
                    .navigationTitle("Manual Connect")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showManualSheet = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Connect") {
                                let port = UInt16(manualPort) ?? GlassEaselConstants.usbControlPort
                                connection.connectManualIP(manualHost, port: port)
                                showManualSheet = false
                            }
                            .disabled(manualHost.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }
                .presentationDetents([.medium])
            }
        }
    }
}
