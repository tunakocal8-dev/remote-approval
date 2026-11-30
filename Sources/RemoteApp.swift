//
//  RemoteApp.swift
//  RemoteApp
//
//  Created by on 2026-11-30.
//  Copyright © 2026 . All rights reserved.
//

import SwiftUI

@main
struct RemoteApp: App {
    // User defaults keys
    @AppStorage("pcIPAddress") private var pcIPAddress = ""
    @AppStorage("pcPIN") private var pcPIN = ""

    // Connection state
    @State private var isConnected = false
    @State private var pendingApproval = false
    @State private var autoApprove = false
    @State private var lastPolled: Date = Date.distantPast

    // Haptic feedback generator
    private let haptic = UIImpactFeedbackGenerator(style: .medium)

    // URL session
    private var urlSession: URLSession

    init() {
        // Configure URLSession
        let config = URLSessionConfiguration.default
        config.waitForConnectivity = true
        urlSession = URLSession(configuration: config)
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 20) {
                // Connection status indicator
                ConnectionStatusIndicator(isConnected: $isConnected, pendingApproval: $pendingApproval)

                // Large circular approve button
                ApproveButton(isPending: $pendingApproval, isConnected: $isConnected, autoApprove: $autoApprove)

                Spacer()

                // Auto-approve toggle
                AutoApproveToggle(autoApprove: $autoApprove)

                // Settings button (hidden on small screens, accessible via navigation)
            }
            .padding()
            .navigationTitle("Remote App")
            .sheet(isPresented: .constant(pcIPAddress.isEmpty || pcPIN.isEmpty)) {
                SettingsSheet(pcIPAddress: $pcIPAddress, pcPIN: $pcPIN)
            }
            .onAppear {
                // Disable idle timer
                UIApplication.shared.isIdleTimerDisabled = true
            }
            .onDisappear {
                // Re-enable idle timer when view disappears
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }
}

// MARK: - Connection Status Indicator
struct ConnectionStatusIndicator: View {
    @Binding var isConnected: Bool
    @Binding var pendingApproval: Bool

    var body: some View {
        HStack {
            Image(systemName: "circle.inset.filled")
                .foregroundColor(isConnected ? .green : .red)
                .font(.system(size: 12))

            Text(isConnected ? "Connected" : "Disconnected")
                .font(.subheadline)
                .foregroundColor(isConnected ? .primary : .secondary)

            if pendingApproval && isConnected {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.yellow)
                    .font(.system(size: 12))
            }
        }
        .padding(8)
        .background(Color(.systemBackground).opacity(0.8))
        .cornerRadius(10)
    }
}

// MARK: - Approve Button
struct ApproveButton: View {
    @Binding var isPending: Bool
    @Binding var isConnected: Bool
    @Binding var autoApprove: Bool

    // Pulse animation state
    @State private var isPulsing = false

    var body: some View {
        Button(action: handleTap) {
            HStack {
                Image(systemName: isPending ? "checkmark.circle.fill" : "arrow.turn.up.circle.fill")
                    .font(.system(size: 28, weight: .bold))

                Text(isPending && isConnected ? "APPROVED" : (isConnected ? "APPROVE / Waiting" : "Disconnected"))
                    .font(.title2)
                    .fontWeight(.semibold)
            }
            .frame(width: 200, height: 200)
            .foregroundColor(buttonColor)
            .background(buttonBackground)
            .cornerRadius(100)
            .scaleEffect(isPulsing ? 1.05 : 1.0)
        }
        .buttonStyle(.plain)
        .onAppear {
            startPulseAnimation()
        }
        .onDisappear {
            stopPulseAnimation()
        }
    }

    private var buttonColor: Color {
        if isPending && isConnected { return .green }
        if !isConnected { return .gray }
        return .blue
    }

    private var buttonBackground: Color {
        if isPending && isConnected { return Color.green.opacity(0.2) }
        if !isConnected { return Color.gray.opacity(0.2) }
        return Color.blue.opacity(0.1)
    }

    private func handleTap() {
        guard isConnected else { return }

        // Send POST /approve request
        Task {
            await sendApproveRequest()
        }
    }

    private func startPulseAnimation() {
        withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
            isPulsing = true
        }
    }

    private func stopPulseAnimation() {
        isPulsing = false
    }

    private func sendApproveRequest() async {
        guard let ip = pcIPAddress.isEmpty ? "127.0.0.1" : pcIPAddress.trimmingCharacters(in: .whitespacesAndNewlines) else { return }

        // Build URL
        let urlString = "http://\(ip):8765/approve"
        guard let url = URL(string: urlString) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(pcPIN, forHTTPHeaderField: "X-Token")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        do {
            let (_, response) = try await urlSession.data(for: request)

            // Haptic feedback on approval request
            haptic.impactOccurred()

            // Re-poll status after a short delay
            try? await Task.sleep(nanoseconds: 500000000) // 0.5 seconds

            // Poll status again
            await pollStatus()
        } catch {
            print("Error sending approve request: \(error)")
        }
    }

    private func pollStatus() async {
        guard let ip = pcIPAddress.isEmpty ? "127.0.0.1" : pcIPAddress.trimmingCharacters(in: .whitespacesAndNewlines) else { return }

        let urlString = "http://\(ip):8765/status"
        guard let url = URL(string: urlString) else { return }

        var request = URLRequest(url: url)
        request.setValue(pcPIN, forHTTPHeaderField: "X-Token")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        do {
            let (data, response) = try await urlSession.data(for: request)
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                isConnected = true
                pendingApproval = json["pendingApproval"] as? Bool ?? false
                autoApprove = json["autoApprove"] as? Bool ?? false
            }
        } catch {
            print("Error polling status: \(error)")
            isConnected = false
        }
    }
}

// MARK: - Auto-Approve Toggle
struct AutoApproveToggle: View {
    @Binding var autoApprove: Bool

    var body: some View {
        HStack {
            Text("Auto-approve on PC")
                .font(.headline)

            Spacer()

            Toggle("", isOn: $autoApprove)
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .padding(.horizontal, 4)
        .onChange(of: autoApprove) { newValue in
            // Toggle state - sync with PC via /auto/on or /auto/off when network available
            if newValue {
                // Try to enable auto-approve on PC
                Task {
                    await sendAutoApproveOn()
                }
            } else {
                // Try to disable auto-approve on PC
                Task {
                    await sendAutoApproveOff()
                }
            }
        }
    }

    private func sendAutoApproveOn() async {
        guard let ip = pcIPAddress.isEmpty ? "127.0.0.1" : pcIPAddress.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        guard let url = URL(string: "http://\(ip):8765/auto/on") else { return }

        var request = URLRequest(url: url)
        request.setValue(pcPIN, forHTTPHeaderField: "X-Token")

        do {
            let (_, response) = try await urlSession.data(for: request)
            // Update local state based on response
            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 {
                autoApprove = true
            }
        } catch {
            // If request fails, toggle back
            autoApprove = false
            print("Error enabling auto-approve: \(error)")
        }
    }

    private func sendAutoApproveOff() async {
        guard let ip = pcIPAddress.isEmpty ? "127.0.0.1" : pcIPAddress.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        guard let url = URL(string: "http://\(ip):8765/auto/off") else { return }

        var request = URLRequest(url: url)
        request.setValue(pcIPAddress, forHTTPHeaderField: "X-Token")

        do {
            let (_, response) = try await urlSession.data(for: request)
            // Update local state based on response
            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 {
                autoApprove = false
            }
        } catch {
            // If request fails, toggle back
            autoApprove = true
            print("Error disabling auto-approve: \(error)")
        }
    }
}

// MARK: - Settings Sheet
struct SettingsSheet: View {
    @Binding var pcIPAddress: String
    @Binding var pcPIN: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Form {
                // IP Address field
                Section(header: Text("PC IP Address")) {
                    TextField("Enter PC IP address", text: $pcIPAddress)
                        .keyboardType(.decimalPad)
                        .autocapitalization(.none)
                        .onChange(of: pcIPAddress) { newValue in
                            // Trim whitespace and newlines
                            pcIPAddress = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                        .textFieldStyle(.roundedRectangle)
                }

                // PIN field
                Section(header: Text("PIN")) {
                    SecureTextField("Enter PIN", text: $pcPIN)
                        .onChange(of: pcPIN) { newValue in
                            // Trim whitespace and newlines
                            pcPIN = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect") { dismiss() }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Custom Secure Text Field
struct SecureTextField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        ZStack(alignment: .trailing) {
            if text.isEmpty {
                Text(placeholder)
                    .foregroundColor(.secondary)
            }

            TextField("", text: $text)
                .foregroundColor(.primary)

            HStack {
                Spacer()
                if !text.isEmpty {
                    Button(action: { text = "" }) {
                        Image(systemName: "delete.left")
                            .foregroundColor(.secondary)
                            .padding(.trailing, 8)
                    }
                }
            }
        }
    }
}