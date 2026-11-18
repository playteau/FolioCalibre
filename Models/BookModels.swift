import Foundation
import SwiftUI
import SwiftData

@Model
final class LocalBook {
    @Attribute(.unique) var calibreBookKey: String
    var calibreID: Int
    var libraryID: String
    var title: String
    var authors: [String]
    var seriesName: String?
    var seriesIndex: Double?
    var summary: String
    var tags: [String]
    var publishedYear: String
    var fileSizeBytes: Int64
    var localEPUBRelativePath: String
    var localCoverRelativePath: String?

    // Persistent reading state
    var readingProgress: Double
    var currentChapterIndex: Int
    var currentCharacterOffset: Int
    var totalEstimatedPages: Int
    var currentPageNumber: Int
    var bookmarksData: Data?
    var downloadedAt: Date
    var lastReadAt: Date?

    init(
        calibreID: Int,
        libraryID: String,
        title: String,
        authors: [String],
        seriesName: String? = nil,
        seriesIndex: Double? = nil,
        summary: String,
        tags: [String],
        publishedYear: String,
        fileSizeBytes: Int64,
        localEPUBRelativePath: String,
        localCoverRelativePath: String? = nil
    ) {
        self.calibreBookKey = "\(libraryID):\(calibreID)"
        self.calibreID = calibreID
        self.libraryID = libraryID
        self.title = title
        self.authors = authors
        self.seriesName = seriesName
        self.seriesIndex = seriesIndex
        self.summary = summary
        self.tags = tags
        self.publishedYear = publishedYear
        self.fileSizeBytes = fileSizeBytes
        self.localEPUBRelativePath = localEPUBRelativePath
        self.localCoverRelativePath = localCoverRelativePath
        self.readingProgress = 0
        self.currentChapterIndex = 0
        self.currentCharacterOffset = 0
        self.totalEstimatedPages = 1
        self.currentPageNumber = 1
        self.downloadedAt = .now
    }

    var bookmarks: [ReaderBookmark] {
        get {
            guard let bookmarksData else { return [] }
            return (try? JSONDecoder().decode([ReaderBookmark].self, from: bookmarksData)) ?? []
        }
        set {
            bookmarksData = try? JSONEncoder().encode(newValue)
        }
    }

    var formattedAuthors: String {
        authors.isEmpty ? "Unknown Author" : authors.joined(separator: ", ")
    }

    var localEPUBFileURL: URL? {
        guard let appSupport = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else { return nil }
        return appSupport.appendingPathComponent(localEPUBRelativePath)
    }

    var localCoverFileURL: URL? {
        guard
            let localCoverRelativePath,
            let appSupport = try? FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: false
            )
        else { return nil }
        return appSupport.appendingPathComponent(localCoverRelativePath)
    }
}

struct ReaderBookmark: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var chapterIndex: Int
    var characterOffset: Int
    var chapterTitle: String
    var excerpt: String
    var progress: Double
    var createdAt: Date = .now
}

struct CalibreBookDTO: Codable, Identifiable, Hashable {
    var id: Int
    let title: String
    let authors: [String]
    let comments: String?
    let tags: [String]
    let series: String?
    let seriesIndex: Double?
    let pubdate: String?
    let formats: [String]
    let mainFormatSizeBytes: Int64

    enum CodingKeys: String, CodingKey {
        case id = "application_id"
        case title
        case authors
        case comments
        case tags
        case series
        case seriesIndex = "series_index"
        case pubdate
        case formats
        case mainFormatSizeBytes = "size"
        case formatMetadata = "format_metadata"
    }

    private struct FormatMetaEntry: Decodable {
        let size: Int64?
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(Int.self, forKey: .id)) ?? 0
        self.title = (try? c.decode(String.self, forKey: .title)) ?? "Untitled"
        self.authors = (try? c.decode([String].self, forKey: .authors)) ?? []
        if let rawComments = try? c.decodeIfPresent(String.self, forKey: .comments) {
            self.comments = rawComments
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            self.comments = nil
        }
        self.tags = (try? c.decode([String].self, forKey: .tags)) ?? []
        self.series = try? c.decodeIfPresent(String.self, forKey: .series)
        self.seriesIndex = try? c.decodeIfPresent(Double.self, forKey: .seriesIndex)
        self.pubdate = try? c.decodeIfPresent(String.self, forKey: .pubdate)
        self.formats = (try? c.decode([String].self, forKey: .formats)) ?? []

        if let metaMap = try? c.decode([String: FormatMetaEntry].self, forKey: .formatMetadata),
           let epubMeta = metaMap["EPUB"] ?? metaMap["epub"],
           let epubSize = epubMeta.size {
            self.mainFormatSizeBytes = epubSize
        } else {
            self.mainFormatSizeBytes = (try? c.decode(Int64.self, forKey: .mainFormatSizeBytes)) ?? 0
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(authors, forKey: .authors)
        try c.encodeIfPresent(comments, forKey: .comments)
        try c.encode(tags, forKey: .tags)
        try c.encodeIfPresent(series, forKey: .series)
        try c.encodeIfPresent(seriesIndex, forKey: .seriesIndex)
        try c.encodeIfPresent(pubdate, forKey: .pubdate)
        try c.encode(formats, forKey: .formats)
        try c.encode(mainFormatSizeBytes, forKey: .mainFormatSizeBytes)
    }

    var hasEPUB: Bool {
        formats.contains { $0.uppercased() == "EPUB" }
    }
}

struct CalibreLibraryInfo: Codable, Equatable {
    let libraryMap: [String: String]
    let defaultLibrary: String

    enum CodingKeys: String, CodingKey {
        case libraryMap = "library_map"
        case defaultLibrary = "default_library"
    }
}

struct ServerEndpointConfig: Codable, Equatable {
    var serverURLString: String
    var requiresAuthentication: Bool
    var username: String
    var autoConnectEnabled: Bool
    var preferredLibraryID: String?

    private static let storageKey = "folio.serverEndpointConfig"

    static let `default` = ServerEndpointConfig(
        serverURLString: "http://calibre.local:8080",
        requiresAuthentication: false,
        username: "",
        autoConnectEnabled: true,
        preferredLibraryID: nil
    )

    var normalizedBaseURL: URL? {
        var trimmed = serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") {
            trimmed = "http://\(trimmed)"
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return URL(string: trimmed)
    }

    func save() {
        if let encoded = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(encoded, forKey: Self.storageKey)
        }
    }

    static func load() -> ServerEndpointConfig {
        guard
            let data = UserDefaults.standard.data(forKey: storageKey),
            let decoded = try? JSONDecoder().decode(ServerEndpointConfig.self, from: data)
        else {
            return .default
        }
        return decoded
    }
}

enum ReaderTypeface: String, CaseIterable, Identifiable, Codable {
    case newYork = "New York"
    case sfPro = "San Francisco"
    case charter = "Charter"
    case athelas = "Athelas"
    case georgia = "Georgia"

    var id: String { rawValue }

    func uiFont(size: CGFloat) -> UIFont {
        switch self {
        case .newYork:
            let descriptor = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .body)
                .withDesign(.serif) ?? UIFontDescriptor(name: "Georgia", size: size)
            return UIFont(descriptor: descriptor, size: size)
        case .sfPro:
            return UIFont.systemFont(ofSize: size, weight: .regular)
        case .charter:
            return UIFont(name: "Charter-Roman", size: size) ?? UIFont.systemFont(ofSize: size)
        case .athelas:
            return UIFont(name: "Palatino-Roman", size: size) ?? UIFont.systemFont(ofSize: size)
        case .georgia:
            return UIFont(name: "Georgia", size: size) ?? UIFont.systemFont(ofSize: size)
        }
    }
}

enum ReaderThemePalette: String, CaseIterable, Identifiable, Codable {
    case paper
    case calm
    case sepia
    case quiet
    case midnight

    var id: String { rawValue }

    var title: String {
        switch self {
        case .paper: "Original"
        case .calm: "Calm"
        case .sepia: "Sepia"
        case .quiet: "Quiet"
        case .midnight: "Midnight"
        }
    }

    var backgroundColor: Color {
        switch self {
        case .paper: Color(red: 1.0, green: 1.0, blue: 1.0)
        case .calm: Color(red: 0.973, green: 0.953, blue: 0.910)
        case .sepia: Color(red: 0.937, green: 0.890, blue: 0.808)
        case .quiet: Color(red: 0.118, green: 0.118, blue: 0.133)
        case .midnight: Color(red: 0.0, green: 0.0, blue: 0.0)
        }
    }

    var textColor: Color {
        switch self {
        case .paper: Color(red: 0.07, green: 0.07, blue: 0.08)
        case .calm: Color(red: 0.15, green: 0.13, blue: 0.11)
        case .sepia: Color(red: 0.23, green: 0.17, blue: 0.12)
        case .quiet: Color(red: 0.85, green: 0.85, blue: 0.88)
        case .midnight: Color(red: 0.74, green: 0.74, blue: 0.78)
        }
    }

    var isDark: Bool {
        self == .quiet || self == .midnight
    }
}

@Observable
final class ReaderPreferences {
    var typeface: ReaderTypeface { didSet { persist() } }
    var fontSize: Double { didSet { persist() } }
    var lineSpacingMultiplier: Double { didSet { persist() } }
    var horizontalMargin: Double { didSet { persist() } }
    var theme: ReaderThemePalette { didSet { persist() } }
    var matchSystemDarkMode: Bool { didSet { persist() } }
    var softwareBrightness: Double { didSet { persist() } }
    var fullJustification: Bool { didSet { persist() } }

    private static let key = "folio.readerPreferences"

    init(
        typeface: ReaderTypeface = .newYork,
        fontSize: Double = 18,
        lineSpacingMultiplier: Double = 1.55,
        horizontalMargin: Double = 24,
        theme: ReaderThemePalette = .calm,
        matchSystemDarkMode: Bool = true,
        softwareBrightness: Double = 1.0,
        fullJustification: Bool = true
    ) {
        self.typeface = typeface
        self.fontSize = fontSize
        self.lineSpacingMultiplier = lineSpacingMultiplier
        self.horizontalMargin = horizontalMargin
        self.theme = theme
        self.matchSystemDarkMode = matchSystemDarkMode
        self.softwareBrightness = softwareBrightness
        self.fullJustification = fullJustification
    }

    func effectiveTheme(for systemScheme: ColorScheme) -> ReaderThemePalette {
        guard matchSystemDarkMode else { return theme }
        if systemScheme == .dark && !theme.isDark {
            return .quiet
        } else if systemScheme == .light && theme.isDark {
            return .calm
        }
        return theme
    }

    private struct Snapshot: Codable {
        var typeface: ReaderTypeface
        var fontSize: Double
        var lineSpacingMultiplier: Double
        var horizontalMargin: Double
        var theme: ReaderThemePalette
        var matchSystemDarkMode: Bool
        var softwareBrightness: Double
        var fullJustification: Bool
    }

    private func persist() {
        let snap = Snapshot(
            typeface: typeface,
            fontSize: fontSize,
            lineSpacingMultiplier: lineSpacingMultiplier,
            horizontalMargin: horizontalMargin,
            theme: theme,
            matchSystemDarkMode: matchSystemDarkMode,
            softwareBrightness: softwareBrightness,
            fullJustification: fullJustification
        )
        if let data = try? JSONEncoder().encode(snap) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    static func load() -> ReaderPreferences {
        guard
            let data = UserDefaults.standard.data(forKey: key),
            let snap = try? JSONDecoder().decode(Snapshot.self, from: data)
        else {
            return ReaderPreferences()
        }
        return ReaderPreferences(
            typeface: snap.typeface,
            fontSize: snap.fontSize,
            lineSpacingMultiplier: snap.lineSpacingMultiplier,
            horizontalMargin: snap.horizontalMargin,
            theme: snap.theme,
            matchSystemDarkMode: snap.matchSystemDarkMode,
            softwareBrightness: snap.softwareBrightness,
            fullJustification: snap.fullJustification
        )
    }
}
