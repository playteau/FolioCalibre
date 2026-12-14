import SwiftUI

struct BookMetadataView: View {
    let title: String
    let authors: [String]
    let seriesName: String?
    let seriesIndex: Double?
    let summary: String
    let tags: [String]
    let publishedYear: String
    let fileSizeBytes: Int64
    let calibreID: Int
    let libraryID: String
    let existingLocalBook: LocalBook?
    let downloadProgress: Double?
    let onDownload: (() -> Void)?
    let onRead: (LocalBook) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                // Centered Editorial Cover + Title Block
                VStack(spacing: 10) {
                    AuthenticatedCoverView(
                        bookID: calibreID,
                        libraryID: libraryID,
                        localCoverURL: existingLocalBook?.localCoverFileURL
                    )
                    .frame(width: 144, height: 216)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 12, y: 6)

                    if let seriesName, !seriesName.isEmpty {
                        Text("\(seriesName) · Book \(Int(seriesIndex ?? 1))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.blue)
                    }

                    Text(title)
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)

                    Text(authors.isEmpty ? "Unknown Author" : authors.joined(separator: ", "))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 8)

                // Progress Bar & Primary Action Card
                VStack(alignment: .leading, spacing: 14) {
                    if let local = existingLocalBook {
                        // A book that has never been opened has no progress to show yet.
                        let hasBeenOpened = local.lastReadAt != nil

                        if hasBeenOpened {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("Reading Progress")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("Page \(local.currentPageNumber) of \(max(1, local.totalEstimatedPages))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                ProgressView(value: local.readingProgress)
                                    .tint(.blue)
                            }
                        }

                        Button {
                            onRead(local)
                        } label: {
                            Label(
                                hasBeenOpened ? "Continue Reading" : "Start Reading",
                                systemImage: "book.fill"
                            )
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    } else if let progress = downloadProgress {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Downloading EPUB to iPhone…")
                                .font(.subheadline.weight(.medium))
                            ProgressView(value: progress)
                                .tint(.blue)
                        }
                    } else if let onDownload {
                        Button(action: onDownload) {
                            Label("Download to iPhone", systemImage: "arrow.down.circle.fill")
                                .fontWeight(.semibold)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                }
                .padding(16)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                // Synopsis
                if !summary.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("SYNOPSIS")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(summary)
                            .font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }

                // Structured Metadata Table
                VStack(alignment: .leading, spacing: 8) {
                    Text("BOOK METADATA")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    VStack(spacing: 0) {
                        metadataRow("Author", value: authors.joined(separator: ", "))
                        Divider().padding(.leading, 16)
                        metadataRow("Series", value: seriesName ?? "Standalone")
                        Divider().padding(.leading, 16)
                        metadataRow("Library", value: libraryID)
                        Divider().padding(.leading, 16)
                        metadataRow("Published", value: publishedYear.isEmpty ? "—" : publishedYear)
                        Divider().padding(.leading, 16)
                        metadataRow("Format", value: ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file) + " · EPUB")
                        Divider().padding(.leading, 16)
                        metadataRow("Device Status", value: existingLocalBook != nil ? "Saved on iPhone" : "On Calibre Server")
                    }
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                // Tags
                if !tags.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("SUBJECTS & TAGS")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(tags, id: \.self) { tag in
                                    Text(tag)
                                        .font(.caption.weight(.medium))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Book Info")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func metadataRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .fontWeight(.medium)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}
