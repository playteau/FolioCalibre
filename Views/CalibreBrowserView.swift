import SwiftUI
import SwiftData

struct CalibreBrowserView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(ServerConnectionMonitor.self) private var serverMonitor
    @Environment(CalibreAPIClient.self) private var calibreClient

    let localBooks: [LocalBook]
    let onOpenBook: (LocalBook) -> Void
    let onConfigureServer: () -> Void

    @State private var books: [CalibreBookDTO] = []
    @State private var selectedLibraryID: String = ""
    @State private var searchText: String = ""
    @State private var isLoadingCatalog = false
    @State private var downloadProgressByID: [Int: Double] = [:]

    private let gridColumns = [
        GridItem(.adaptive(minimum: 152), spacing: 16)
    ]

    var body: some View {
        NavigationStack {
            Group {
                switch serverMonitor.state {
                case .connected(let libraryInfo, _):
                    catalogGrid(libraryInfo: libraryInfo)
                case .probing, .idle:
                    ProgressView("Connecting to Calibre Server…")
                case .authenticationRequired:
                    ContentUnavailableView {
                        Label("Authentication Required", systemImage: "lock.fill")
                    } description: {
                        Text("This Calibre server requires a username and password.")
                    } actions: {
                        Button("Enter Credentials", action: onConfigureServer)
                            .buttonStyle(.borderedProminent)
                    }
                case .unreachable(let reason):
                    ContentUnavailableView {
                        Label("Server Unreachable", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text("\(reason)\nFolio will reconnect automatically as soon as the server responds.")
                    } actions: {
                        Button("Server Settings", action: onConfigureServer)
                            .buttonStyle(.bordered)
                    }
                }
            }
            .navigationTitle("Calibre")
            .searchable(text: $searchText, prompt: "Title, author, series, or tag")
            .onSubmit(of: .search) {
                Task { await reloadCatalog() }
            }
            .task(id: serverMonitor.state) {
                if case .connected(let info, _) = serverMonitor.state {
                    if selectedLibraryID.isEmpty {
                        selectedLibraryID = serverMonitor.configuration.preferredLibraryID ?? info.defaultLibrary
                    }
                    await reloadCatalog()
                }
            }
        }
    }

    @ViewBuilder
    private func catalogGrid(libraryInfo: CalibreLibraryInfo) -> some View {
        ScrollView {
            LazyVGrid(columns: gridColumns, spacing: 20) {
                ForEach(books) { dto in
                    let local = localMatch(for: dto)
                    NavigationLink {
                        BookMetadataView(
                            title: dto.title,
                            authors: dto.authors,
                            seriesName: dto.series,
                            seriesIndex: dto.seriesIndex,
                            summary: dto.comments ?? "",
                            tags: dto.tags,
                            publishedYear: String((dto.pubdate ?? "").prefix(4)),
                            fileSizeBytes: dto.mainFormatSizeBytes,
                            calibreID: dto.id,
                            libraryID: selectedLibraryID,
                            existingLocalBook: local,
                            downloadProgress: downloadProgressByID[dto.id],
                            onDownload: { Task { await downloadBook(dto) } },
                            onRead: onOpenBook
                        )
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            AuthenticatedCoverView(
                                bookID: dto.id,
                                libraryID: selectedLibraryID,
                                localCoverURL: local?.localCoverFileURL
                            )
                            .frame(height: 216)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .shadow(color: .black.opacity(0.14), radius: 8, y: 4)

                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(dto.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(dto.authors.joined(separator: ", "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                downloadBadge(for: dto, local: local)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
        }
        .refreshable {
            await reloadCatalog()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ForEach(libraryInfo.libraryMap.keys.sorted(), id: \.self) { libID in
                        Button(libraryInfo.libraryMap[libID] ?? libID) {
                            selectedLibraryID = libID
                            Task { await reloadCatalog() }
                        }
                    }
                } label: {
                    Label(libraryInfo.libraryMap[selectedLibraryID] ?? "Library", systemImage: "books.vertical")
                }
            }
        }
    }

    @ViewBuilder
    private func downloadBadge(for dto: CalibreBookDTO, local: LocalBook?) -> some View {
        if local != nil {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        } else if let progress = downloadProgressByID[dto.id] {
            ProgressView(value: progress)
                .progressViewStyle(.circular)
                .controlSize(.small)
        } else {
            Button {
                Task { await downloadBook(dto) }
            } label: {
                Image(systemName: "icloud.and.arrow.down")
                    .foregroundStyle(.blue)
            }
        }
    }

    private func localMatch(for dto: CalibreBookDTO) -> LocalBook? {
        let key = "\(selectedLibraryID):\(dto.id)"
        return localBooks.first { $0.calibreBookKey == key }
    }

    private func reloadCatalog() async {
        guard !selectedLibraryID.isEmpty else { return }
        isLoadingCatalog = true
        defer { isLoadingCatalog = false }
        if let fetched = try? await calibreClient.fetchCatalog(libraryID: selectedLibraryID, searchQuery: searchText) {
            books = fetched
        }
    }

    private func downloadBook(_ dto: CalibreBookDTO) async {
        guard downloadProgressByID[dto.id] == nil else { return }
        downloadProgressByID[dto.id] = 0.02
        do {
            let relativePath = try await calibreClient.downloadEPUB(book: dto, libraryID: selectedLibraryID) { progress in
                Task { @MainActor in
                    downloadProgressByID[dto.id] = progress
                }
            }
            let coverPath = await calibreClient.cacheCoverLocally(bookID: dto.id, libraryID: selectedLibraryID)
            let record = LocalBook(
                calibreID: dto.id,
                libraryID: selectedLibraryID,
                title: dto.title,
                authors: dto.authors,
                seriesName: dto.series,
                seriesIndex: dto.seriesIndex,
                summary: dto.comments ?? "",
                tags: dto.tags,
                publishedYear: String((dto.pubdate ?? "").prefix(4)),
                fileSizeBytes: dto.mainFormatSizeBytes,
                localEPUBRelativePath: relativePath,
                localCoverRelativePath: coverPath
            )
            modelContext.insert(record)
            try? modelContext.save()
        } catch {
            // Surface error banner if needed
        }
        downloadProgressByID.removeValue(forKey: dto.id)
    }
}
