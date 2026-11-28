import SwiftUI
import SwiftData

struct MainTabView: View {
    @Environment(ServerConnectionMonitor.self) private var serverMonitor
    @Query(sort: \LocalBook.lastReadAt, order: .reverse) private var localBooks: [LocalBook]

    @State private var selectedTab: AppTab = .readingNow
    @State private var activeReadingBook: LocalBook?

    enum AppTab: Hashable {
        case readingNow
        case calibre
        case downloaded
        case settings
    }
    
// App Tab Navigation
    var body: some View {
        TabView(selection: $selectedTab) {
            ReadingNowView(
                localBooks: localBooks,
                onOpenBook: { activeReadingBook = $0 },
                onBrowseServer: { selectedTab = .calibre },
                onOpenSettings: { selectedTab = .settings }
            )
            .tabItem {
                Label("Home", systemImage: "house.fill")
            }
            .tag(AppTab.readingNow)

            CalibreBrowserView(
                localBooks: localBooks,
                onOpenBook: { activeReadingBook = $0 },
                onConfigureServer: { selectedTab = .settings }
            )
            .tabItem {
                Label("Server", systemImage: "books.vertical.fill")
            }
            .tag(AppTab.calibre)

            DownloadedLibraryView(
                localBooks: localBooks,
                onOpenBook: { activeReadingBook = $0 }
            )
            .tabItem {
                Label("Downloaded", systemImage: "arrow.down.circle.fill")
            }
            .tag(AppTab.downloaded)

            ServerSettingsView()
                .tabItem {
                    Label("Settings", systemImage: "gearshape.fill")
                }
                .tag(AppTab.settings)
        }
        .fullScreenCover(item: $activeReadingBook) { book in
            BookReaderView(book: book)
        }
    }
}

struct ReadingNowView: View {
    @Environment(ServerConnectionMonitor.self) private var serverMonitor
    let localBooks: [LocalBook]
    let onOpenBook: (LocalBook) -> Void
    let onBrowseServer: () -> Void
    let onOpenSettings: () -> Void

    private var currentBook: LocalBook? {
        localBooks.first(where: { $0.readingProgress > 0 && $0.readingProgress < 0.99 }) ?? localBooks.first
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("THE BOOKSHELF")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    if let book = currentBook {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Currently Reading")
                                .font(.headline)
                                .foregroundStyle(.secondary)

                            NavigationLink {
                                BookMetadataView(
                                    title: book.title,
                                    authors: book.authors,
                                    seriesName: book.seriesName,
                                    seriesIndex: book.seriesIndex,
                                    summary: book.summary,
                                    tags: book.tags,
                                    publishedYear: book.publishedYear,
                                    fileSizeBytes: book.fileSizeBytes,
                                    calibreID: book.calibreID,
                                    libraryID: book.libraryID,
                                    existingLocalBook: book,
                                    downloadProgress: nil,
                                    onDownload: nil,
                                    onRead: onOpenBook
                                )
                            } label: {
                                HStack(spacing: 16) {
                                    AuthenticatedCoverView(
                                        bookID: book.calibreID,
                                        libraryID: book.libraryID,
                                        localCoverURL: book.localCoverFileURL
                                    )
                                    .frame(width: 78, height: 116)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(book.title)
                                            .font(.title3.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)

                                        Text(book.formattedAuthors)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)

                                        Spacer(minLength: 4)

                                        ProgressView(value: book.readingProgress)
                                            .tint(.blue)

                                        Text("Page \(book.currentPageNumber) of \(max(1, book.totalEstimatedPages))")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(16)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }

                        RecentlyReadSection(
                            books: localBooks,
                            currentBook: book,
                            onSelect: onOpenBook
                        )
                    } else {
                        ContentUnavailableView(
                            "Your Shelf Is Ready",
                            systemImage: "books.vertical",
                            description: Text("Browse your Calibre server to download EPUB books directly to your iPhone.")
                        )
                        Button("Browse Calibre Library", action: onBrowseServer)
                            .buttonStyle(.borderedProminent)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Reading Now")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    ServerStatusPill(state: serverMonitor.state, action: onOpenSettings)
                }
            }
        }
    }
}

struct DownloadedLibraryView: View {
    let localBooks: [LocalBook]
    let onOpenBook: (LocalBook) -> Void

    var body: some View {
        NavigationStack {
            List {
                ForEach(localBooks) { book in
                    NavigationLink {
                        BookMetadataView(
                            title: book.title,
                            authors: book.authors,
                            seriesName: book.seriesName,
                            seriesIndex: book.seriesIndex,
                            summary: book.summary,
                            tags: book.tags,
                            publishedYear: book.publishedYear,
                            fileSizeBytes: book.fileSizeBytes,
                            calibreID: book.calibreID,
                            libraryID: book.libraryID,
                            existingLocalBook: book,
                            downloadProgress: nil,
                            onDownload: nil,
                            onRead: onOpenBook
                        )
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(book.title)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(book.formattedAuthors)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            ProgressView(value: book.readingProgress)
                                .tint(.blue)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("On iPhone")
            .overlay {
                if localBooks.isEmpty {
                    ContentUnavailableView(
                        "No Downloaded Books",
                        systemImage: "arrow.down.circle",
                        description: Text("Downloaded titles stay available offline with full reading progress.")
                    )
                }
            }
        }
    }
}

struct ServerStatusPill: View {
    let state: ServerConnectionMonitor.ConnectionState
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle()
                    .fill(indicatorColor)
                    .frame(width: 7, height: 7)
                Text(label)
                    .font(.caption.weight(.medium))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
        }
        .buttonStyle(.plain)
    }

    private var indicatorColor: Color {
        switch state {
        case .connected: .green
        case .probing, .idle: .orange
        case .authenticationRequired: .yellow
        case .unreachable: .secondary
        }
    }

    private var label: String {
        switch state {
        case .connected(_, let ms): "Calibre · \(ms)ms"
        case .probing, .idle: "Connecting…"
        case .authenticationRequired: "Login Needed"
        case .unreachable: "Offline"
        }
    }
}
