import SwiftUI
import SwiftData

@main
struct FolioApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appAppearance") private var appAppearance: AppAppearanceMode = .system

    @State private var serverMonitor: ServerConnectionMonitor
    @State private var calibreClient: CalibreAPIClient
    @State private var readerPreferences = ReaderPreferences.load()

    init() {
        let config = ServerEndpointConfig.load()
        let client = CalibreAPIClient(configuration: config)
        _calibreClient = State(initialValue: client)
        _serverMonitor = State(initialValue: ServerConnectionMonitor(client: client, configuration: config))
    }

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environment(serverMonitor)
                .environment(calibreClient)
                .environment(readerPreferences)
                .preferredColorScheme(appAppearance.colorScheme)
                .task {
                    serverMonitor.startMonitoring()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        Task { await serverMonitor.probeImmediatelyIfEnabled() }
                    }
                }
        }
        .modelContainer(for: [LocalBook.self])
    }
}

enum AppAppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
