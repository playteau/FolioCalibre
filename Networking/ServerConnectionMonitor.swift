import Foundation
import Network
import Observation

@Observable
@MainActor
final class ServerConnectionMonitor {
    enum ConnectionState: Equatable {
        case idle
        case probing
        case connected(libraryInfo: CalibreLibraryInfo, latencyMs: Int)
        case authenticationRequired
        case unreachable(reason: String)

        var isConnected: Bool {
            if case .connected = self { return true }
            return false
        }
    }

    struct DiscoveredHost: Identifiable, Hashable {
        let id: String
        let name: String
        let endpointURL: String
    }

    private(set) var state: ConnectionState = .idle
    private(set) var discoveredBonjourHosts: [DiscoveredHost] = []
    private(set) var isNetworkAvailable: Bool = true
    var configuration: ServerEndpointConfig

    private let client: CalibreAPIClient
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.folio.network-monitor")
    private var bonjourBrowser: NWBrowser?
    private var heartbeatTask: Task<Void, Never>?

    init(client: CalibreAPIClient, configuration: ServerEndpointConfig) {
        self.client = client
        self.configuration = configuration
    }

    func startMonitoring() {
        startNetworkPathObserver()
        startBonjourDiscovery()
        restartHeartbeatLoop()
    }

    func updateConfiguration(_ newConfig: ServerEndpointConfig, password: String?) async {
        configuration = newConfig
        configuration.save()

        if newConfig.requiresAuthentication, let password {
            try? KeychainCredentialsStore.savePassword(password, for: newConfig.username)
        }
        await client.updateConfiguration(newConfig)
        await probeServer()
        restartHeartbeatLoop()
    }

    func probeImmediatelyIfEnabled() async {
        guard configuration.autoConnectEnabled else { return }
        await probeServer()
    }

    func probeServer() async {
        guard configuration.normalizedBaseURL != nil else {
            state = .unreachable(reason: "Enter a valid Calibre server address.")
            return
        }

        if !state.isConnected {
            state = .probing
        }

        let start = ContinuousClock.now
        do {
            let info = try await client.fetchLibraryInfo()
            let elapsed = start.duration(to: .now)
            let ms = max(1, Int(elapsed.components.attoseconds / 1_000_000_000_000_000))
            state = .connected(libraryInfo: info, latencyMs: ms)
        } catch CalibreAPIError.unauthorized {
            state = .authenticationRequired
        } catch {
            state = .unreachable(reason: error.localizedDescription)
        }
    }

    private func startNetworkPathObserver() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let online = path.status == .satisfied
                let transitionedOnline = !self.isNetworkAvailable && online
                self.isNetworkAvailable = online

                if !online {
                    self.state = .unreachable(reason: "No local network connection.")
                } else if transitionedOnline && self.configuration.autoConnectEnabled {
                    await self.probeServer()
                }
            }
        }
        pathMonitor.start(queue: monitorQueue)
    }

    private func startBonjourDiscovery() {
        let descriptor = NWBrowser.Descriptor.bonjour(type: "_calibre._tcp", domain: "local.")
        let browser = NWBrowser(for: descriptor, using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let hosts: [DiscoveredHost] = results.compactMap { result in
                guard case let .service(name, _, domain, _) = result.endpoint else { return nil }
                let hostSlug = name.lowercased().replacingOccurrences(of: " ", with: "-")
                return DiscoveredHost(
                    id: "\(name).\(domain)",
                    name: name,
                    endpointURL: "http://\(hostSlug).local:8080"
                )
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.discoveredBonjourHosts = hosts
                // Auto-adopt discovered server if user has default unconfigured host
                if !self.state.isConnected,
                   self.configuration.autoConnectEnabled,
                   let first = hosts.first,
                   self.configuration.serverURLString == ServerEndpointConfig.default.serverURLString {
                    self.configuration.serverURLString = first.endpointURL
                    await self.client.updateConfiguration(self.configuration)
                    await self.probeServer()
                }
            }
        }
        browser.start(queue: monitorQueue)
        bonjourBrowser = browser
    }

    private func restartHeartbeatLoop() {
        heartbeatTask?.cancel()
        guard configuration.autoConnectEnabled else { return }

        heartbeatTask = Task { [weak self] in
            guard let self else { return }
            await self.probeServer()

            while !Task.isCancelled {
                // Poll more frequently while offline so server startup is detected promptly
                let intervalSeconds: UInt64 = self.state.isConnected ? 20 : 6
                try? await Task.sleep(nanoseconds: intervalSeconds * 1_000_000_000)
                guard !Task.isCancelled, self.isNetworkAvailable else { continue }
                await self.probeServer()
            }
        }
    }
}
