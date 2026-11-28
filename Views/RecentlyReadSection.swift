import SwiftUI

/// "Recently Read" card: one rounded card, one compact row per earlier book.
/// Sits below the full-width Current Read card.
///
/// - books: all local books, any order (sorted and filtered here)
/// - currentBook: the book already shown in the Current Read card (left out of this list)
/// - limit: how many rows to show
/// - onSelect: called when a row is tapped; open the reader the same way the Current Read card does
struct RecentlyReadSection: View {
    let books: [LocalBook]
    var currentBook: LocalBook? = nil
    var limit: Int = 5
    let onSelect: (LocalBook) -> Void

    private var recentBooks: [LocalBook] {
        let sorted = books
            .filter { $0.lastReadAt != nil && $0.calibreBookKey != currentBook?.calibreBookKey }
            .sorted { ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast) }
        return Array(sorted.prefix(limit))
    }

    var body: some View {
        let items = recentBooks
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Recently Read")
                    .font(.title3.bold())

                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.calibreBookKey) { index, book in
                        Button {
                            onSelect(book)
                        } label: {
                            RecentlyReadRow(book: book)
                        }
                        .buttonStyle(.plain)

                        if index < items.count - 1 {
                            // Starts after the cover: 16 padding + 40 cover + 12 gap
                            Divider().padding(.leading, 68)
                        }
                    }
                }
                // Match this to the background of the Current Read card if it differs.
                .background(
                    Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
            }
        }
    }
}

private struct RecentlyReadRow: View {
    let book: LocalBook

    private var progress: Double {
        min(max(book.readingProgress, 0), 1)
    }

    var body: some View {
        HStack(spacing: 12) {
            AuthenticatedCoverView(
                bookID: book.calibreID,
                libraryID: book.libraryID,
                localCoverURL: book.localCoverFileURL
            )
            .frame(width: 40, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(book.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                Text(book.formattedAuthors)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    ProgressView(value: progress)
                        .tint(.blue)
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
