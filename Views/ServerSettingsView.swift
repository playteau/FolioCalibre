import SwiftUI

struct ServerSettingsView: View {
    @Environment(ServerConnectionMonitor.self) private var serverMonitor
    @AppStorage("appAppearance") private var appAppearance: AppAppearanceMode = .system

    var body: some View {
        NavigationStack {
            List {
                Section("Calibre Connection") {
                    NavigationLink {
                        ServerEndpointSubView()
                    } label: {
                        HStack {
                            Label("Server Endpoint", systemImage: "server.rack")
                            Spacer()
                            statusText
                        }
                    }

                    NavigationLink {
                        BonjourDiscoverySubView()
                    } label: {
                        HStack {
                            Label("Local Network Discovery", systemImage: "wifi")
                            Spacer()
                            Text("\(serverMonitor.discoveredBonjourHosts.count) Found")
                                .foregroundStyle(.secondary)
                        }
                    }

                    NavigationLink {
                        LoginCredentialsSubView()
                    } label: {
                        HStack {
                            Label("Login Credentials", systemImage: "key.fill")
                            Spacer()
                            Text(serverMonitor.configuration.requiresAuthentication ? "Enabled" : "Off")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Reading Experience") {
                    NavigationLink {
                        AppearanceSettingsSubView(appAppearance: $appAppearance)
                    } label: {
                        HStack {
                            Label("Appearance & Reader", systemImage: "paintbrush.fill")
                            Spacer()
                            Text(appAppearance.label)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Settings")
        }
    }

    @ViewBuilder
    private var statusText: some View {
        switch serverMonitor.state {
        case .connected:
            Text("Connected").foregroundStyle(.green)
        case .probing, .idle:
            Text("Connecting…").foregroundStyle(.orange)
        case .authenticationRequired:
            Text("Login Needed").foregroundStyle(.yellow)
        case .unreachable:
            Text("Offline").foregroundStyle(.secondary)
        }
    }
}

private struct ServerEndpointSubView: View {
    @Environment(ServerConnectionMonitor.self) private var serverMonitor
    @State private var serverURL: String = ""
    @State private var autoConnect: Bool = true
    @State private var isSaving = false

    var body: some View {
        Form {
            Section("Calibre Server URL") {
                TextField("http://calibre.local:8080", text: $serverURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Toggle("Auto-Connect When Running", isOn: $autoConnect)
            }
            Section {
                Button {
                    Task { await saveEndpoint() }
                } label: {
                    HStack {
                        Spacer()
                        if isSaving { ProgressView() } else { Text("Save & Connect").fontWeight(.semibold) }
                        Spacer()
                    }
                }
            }
        }
        .navigationTitle("Server Endpoint")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            serverURL = serverMonitor.configuration.serverURLString
            autoConnect = serverMonitor.configuration.autoConnectEnabled
        }
    }

    private func saveEndpoint() async {
        isSaving = true
        var updated = serverMonitor.configuration
        updated.serverURLString = serverURL
        updated.autoConnectEnabled = autoConnect
        await serverMonitor.updateConfiguration(updated, password: nil)
        isSaving = false
    }
}

private struct BonjourDiscoverySubView: View {
    @Environment(ServerConnectionMonitor.self) private var serverMonitor

    var body: some View {
        List {
            Section("Discovered via Bonjour (_calibre._tcp)") {
                if serverMonitor.discoveredBonjourHosts.isEmpty {
                    Text("Scanning local network for Calibre Content Servers…")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(serverMonitor.discoveredBonjourHosts) { host in
                        Button {
                            Task {
                                var updated = serverMonitor.configuration
                                updated.serverURLString = host.endpointURL
                                await serverMonitor.updateConfiguration(updated, password: nil)
                            }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(host.name).foregroundStyle(.primary)
                                Text(host.endpointURL).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Network Discovery")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LoginCredentialsSubView: View {
    @Environment(ServerConnectionMonitor.self) private var serverMonitor
    @State private var requiresAuth = false
    @State private var username = ""
    @State private var password = ""

    var body: some View {
        Form {
            Section {
                Toggle("Require Login Credentials", isOn: $requiresAuth)
                if requiresAuth {
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                }
            } footer: {
                Text("Supports HTTP Digest and Basic authentication. Stored securely in the iOS Keychain.")
            }

            Section {
                Button("Save Credentials") {
                    Task {
                        var updated = serverMonitor.configuration
                        updated.requiresAuthentication = requiresAuth
                        updated.username = username
                        await serverMonitor.updateConfiguration(updated, password: password)
                    }
                }
            }
        }
        .navigationTitle("Login Credentials")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            requiresAuth = serverMonitor.configuration.requiresAuthentication
            username = serverMonitor.configuration.username
            password = KeychainCredentialsStore.readPassword(for: username) ?? ""
        }
    }
}

private struct AppearanceSettingsSubView: View {
    @Binding var appAppearance: AppAppearanceMode

    var body: some View {
        Form {
            Section("App Theme") {
                Picker("Appearance", selection: $appAppearance) {
                    ForEach(AppAppearanceMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        .navigationTitle("Appearance & Reader")
        .navigationBarTitleDisplayMode(.inline)
    }
}
