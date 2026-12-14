import Foundation
import Compression

// MARK: - Types used by the web reader

/// One file of the book in reading order (cover, title page, chapter file...).
struct EPUBSection: Identifiable, Equatable, Sendable, Codable {
    let id: Int                 // position in reading order
    let relativePath: String    // path inside the extracted book folder
    let title: String
    let startsChapter: Bool     // listed in the table of contents
    let isFrontMatter: Bool
    let characterCount: Int     // amount of text, used to estimate progress and pages
}

/// One row of the Contents list.
struct ReaderChapterItem: Identifiable, Equatable, Sendable, Codable {
    let id: Int                 // index of the section where the chapter starts
    let title: String
}

/// What is saved next to an unpacked book so reopening it is instant.
private struct EPUBBookIndex: Codable {
    var sections: [EPUBSection]
    var chapters: [ReaderChapterItem]
    var totalCharacters: Int
    var firstBodySection: Int
}

/// A book unpacked on disk and ready for the web reader.
struct EPUBBook: Sendable {
    let rootURL: URL
    let sections: [EPUBSection]
    let chapters: [ReaderChapterItem]
    let totalCharacters: Int
    let firstBodySection: Int

    func charactersBefore(section index: Int) -> Int {
        sections.prefix(max(0, index)).reduce(0) { $0 + $1.characterCount }
    }

    /// Turns "how far through the whole book" (0...1) into a section and a position inside it.
    func location(forFraction fraction: Double) -> (section: Int, progression: Double) {
        guard !sections.isEmpty else { return (0, 0) }
        guard totalCharacters > 0 else { return (firstBodySection, 0) }
        let target = min(max(fraction, 0), 1) * Double(totalCharacters)
        var running = 0.0
        for section in sections {
            let end = running + Double(section.characterCount)
            if target < end, section.characterCount > 0 {
                let within = (target - running) / Double(section.characterCount)
                return (section.id, min(max(within, 0), 0.9999))
            }
            running = end
        }
        return (sections.count - 1, 0)
    }
}

/// Zero-dependency native iOS EPUB reader using Apple's Compression framework (RAW DEFLATE)
/// and Foundation XMLParser to read META-INF/container.xml, the OPF spine, the table of
/// contents (EPUB 3 nav or EPUB 2 NCX), and XHTML chapters.
enum EPUBArchiveReader {

    // MARK: Web reader entry point

    /// Unpacks the EPUB into the Caches folder (once) and describes its sections.
    /// The second time a book is opened, this only reads a small saved index, so it is almost instant.
    /// Safe to call off the main thread.
    static func openBook(from epubURL: URL?, cacheKey: String) -> EPUBBook? {
        guard let epubURL else { return nil }
        let fileManager = FileManager.default

        guard let caches = try? fileManager.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }

        let safeKey = String(cacheKey.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })
        let rootURL = caches
            .appendingPathComponent("EPUBReader", isDirectory: true)
            .appendingPathComponent(safeKey, isDirectory: true)
        let markerURL = rootURL.appendingPathComponent(".folio-extracted")
        let indexURL = rootURL.appendingPathComponent("book-index.json")

        // Fast path: already unpacked and indexed for this exact file.
        let fileSize = ((try? fileManager.attributesOfItem(atPath: epubURL.path))?[.size] as? NSNumber)?.stringValue ?? ""
        if !fileSize.isEmpty,
           (try? String(contentsOf: markerURL, encoding: .utf8)) == fileSize,
           let indexData = try? Data(contentsOf: indexURL),
           let index = try? JSONDecoder().decode(EPUBBookIndex.self, from: indexData),
           !index.sections.isEmpty {
            return EPUBBook(
                rootURL: rootURL,
                sections: index.sections,
                chapters: index.chapters,
                totalCharacters: index.totalCharacters,
                firstBodySection: index.firstBodySection
            )
        }

        // Slow path (first open): read the whole archive.
        guard
            let archiveData = try? Data(contentsOf: epubURL),
            let entries = try? MinimalZipReader.readEntries(from: archiveData),
            let containerBytes = entries["META-INF/container.xml"],
            let opfPath = ContainerXMLParser.parseOPFPath(from: containerBytes),
            let opfBytes = entries[opfPath]
        else {
            return nil
        }

        let opfDir = EPUBPathResolver.directory(of: opfPath)
        let opf = OPFPackageParser.parse(from: opfBytes, baseDirectory: opfDir)
        guard !opf.spinePaths.isEmpty else { return nil }

        // 1. Unpack to disk so the web view can load pages, images, CSS and fonts by path.
        let marker = fileSize.isEmpty ? "\(archiveData.count)" : fileSize
        let alreadyExtracted = (try? String(contentsOf: markerURL, encoding: .utf8)) == marker

        if !alreadyExtracted {
            try? fileManager.removeItem(at: rootURL)
            try? fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
            for (name, data) in entries {
                guard let relative = safeRelativePath(name) else { continue }
                let fileURL = rootURL.appendingPathComponent(relative)
                try? fileManager.createDirectory(
                    at: fileURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try? data.write(to: fileURL, options: .atomic)
            }
            try? marker.write(to: markerURL, atomically: true, encoding: .utf8)
        }

        // 2. Describe every file in reading order.
        let toc = loadTOC(opf: opf, entries: entries)
        let hasTOC = !toc.titles.isEmpty

        var drafts: [(path: String, title: String, startsChapter: Bool, characters: Int)] = []
        var currentTitle: String?
        var declaredStartIndex: Int?

        for path in opf.spinePaths {
            guard let data = entries[path], safeRelativePath(path) != nil else { continue }

            let extracted = XHTMLTextExtractor.extract(from: data, defaultTitle: "")
            let characters = extracted.body.trimmingCharacters(in: .whitespacesAndNewlines).count

            var startsChapter = false
            if let tocTitle = toc.titles[path] {
                currentTitle = tocTitle
                startsChapter = true
            } else if !hasTOC, !extracted.title.isEmpty {
                currentTitle = extracted.title
                startsChapter = true
            }

            if path == toc.bodyStartPath, declaredStartIndex == nil {
                declaredStartIndex = drafts.count
            }
            drafts.append((path, currentTitle ?? "Front Matter", startsChapter, characters))
        }

        guard !drafts.isEmpty else { return nil }

        // 3. Work out where real reading starts.
        let firstBody: Int
        if let declaredStartIndex {
            firstBody = declaredStartIndex
        } else if let guess = drafts.firstIndex(where: {
            $0.startsChapter && $0.characters >= 150 && !isFrontMatterTitle($0.title)
        }) {
            firstBody = guess
        } else {
            firstBody = 0
        }

        let sections = drafts.enumerated().map { index, draft in
            EPUBSection(
                id: index,
                relativePath: draft.path,
                title: draft.title,
                startsChapter: draft.startsChapter,
                isFrontMatter: index < firstBody,
                characterCount: draft.characters
            )
        }

        var chapters = sections
            .filter { $0.startsChapter }
            .map { ReaderChapterItem(id: $0.id, title: $0.title) }
        if chapters.isEmpty {
            chapters = [ReaderChapterItem(id: firstBody, title: "Start of Book")]
        }

        let totalCharacters = sections.reduce(0) { $0 + $1.characterCount }

        // 4. Save the index so the next open skips all of the above.
        let index = EPUBBookIndex(
            sections: sections,
            chapters: chapters,
            totalCharacters: totalCharacters,
            firstBodySection: firstBody
        )
        if let indexData = try? JSONEncoder().encode(index) {
            try? indexData.write(to: indexURL, options: .atomic)
        }

        return EPUBBook(
            rootURL: rootURL,
            sections: sections,
            chapters: chapters,
            totalCharacters: totalCharacters,
            firstBodySection: firstBody
        )
    }

    /// Keeps archive entry names inside the book folder ("../" tricks are refused).
    private static func safeRelativePath(_ name: String) -> String? {
        var parts: [String] = []
        for component in name.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." { continue }
            if component == ".." { return nil }
            parts.append(String(component))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    // MARK: Text-only chapters (older reader)

    static func loadChapters(from epubURL: URL?, fallbackTitle: String, fallbackSummary: String) -> [EPUBChapter] {
        guard
            let epubURL,
            let archiveData = try? Data(contentsOf: epubURL),
            let entries = try? MinimalZipReader.readEntries(from: archiveData)
        else {
            return fallbackChapters(title: fallbackTitle, summary: fallbackSummary)
        }

        guard
            let containerBytes = entries["META-INF/container.xml"],
            let opfPath = ContainerXMLParser.parseOPFPath(from: containerBytes),
            let opfBytes = entries[opfPath]
        else {
            return fallbackChapters(title: fallbackTitle, summary: fallbackSummary)
        }

        let opfDir = EPUBPathResolver.directory(of: opfPath)
        let opf = OPFPackageParser.parse(from: opfBytes, baseDirectory: opfDir)
        let toc = loadTOC(opf: opf, entries: entries)
        let hasTOC = !toc.titles.isEmpty

        var drafts: [ChapterDraft] = []
        var group = 0
        var currentTitle: String?
        var startReached = false
        var startDraftIndex: Int?

        for path in opf.spinePaths {
            // The book's declared start of body text (if the EPUB says where it is).
            if path == toc.bodyStartPath { startReached = true }

            guard let xhtmlData = entries[path] else { continue }

            let extracted = XHTMLTextExtractor.extract(from: xhtmlData, defaultTitle: "")
            let body = extracted.body.trimmingCharacters(in: .whitespacesAndNewlines)
            // Image-only pages (covers etc.) have no text and are skipped.
            guard body.count > 20 else { continue }

            // A file listed in the table of contents starts a new chapter.
            // Files not listed (split chapters) join the chapter before them.
            if let tocTitle = toc.titles[path] {
                group += 1
                currentTitle = tocTitle
            } else if !hasTOC, !extracted.title.isEmpty {
                group += 1
                currentTitle = extracted.title
            }

            if let last = drafts.last, last.group == group {
                drafts[drafts.count - 1].paragraphs.append(body)
            } else {
                drafts.append(
                    ChapterDraft(
                        title: currentTitle ?? "Front Matter",
                        group: group,
                        paragraphs: [body]
                    )
                )
            }

            if startReached, startDraftIndex == nil {
                startDraftIndex = drafts.count - 1
            }
        }

        guard !drafts.isEmpty else {
            return fallbackChapters(title: fallbackTitle, summary: fallbackSummary)
        }

        // Where real reading starts: the EPUB's own marker first, then a title-based guess.
        let firstBodyIndex = startDraftIndex
            ?? drafts.firstIndex(where: { !isFrontMatterTitle($0.title) })
            ?? 0

        return drafts.enumerated().map { index, draft in
            EPUBChapter(
                id: index,
                title: draft.title,
                plainText: draft.paragraphs.joined(separator: "\n"),
                isFrontMatter: index < firstBodyIndex
            )
        }
    }

    // MARK: - Table of contents

    private static func loadTOC(opf: OPFPackage, entries: [String: Data]) -> TOCInfo {
        var info = TOCInfo()

        if let navPath = opf.navPath, let data = entries[navPath] {
            let nav = NavDocumentParser.parse(from: data)
            let dir = EPUBPathResolver.directory(of: navPath)
            info.titles = resolveTitles(nav.tocEntries, directory: dir)
            if let href = nav.bodyMatterHref {
                let resolved = EPUBPathResolver.resolve(href: href, inDirectory: dir)
                if !resolved.isEmpty { info.bodyStartPath = resolved }
            }
        }

        if info.titles.isEmpty, let ncxPath = opf.ncxPath, let data = entries[ncxPath] {
            let dir = EPUBPathResolver.directory(of: ncxPath)
            info.titles = resolveTitles(NCXParser.parse(from: data), directory: dir)
        }

        if info.bodyStartPath == nil {
            info.bodyStartPath = opf.guideTextPath
        }
        return info
    }

    private static func resolveTitles(
        _ items: [(href: String, title: String)],
        directory: String
    ) -> [String: String] {
        var result: [String: String] = [:]
        for item in items {
            let key = EPUBPathResolver.resolve(href: item.href, inDirectory: directory)
            guard !key.isEmpty, result[key] == nil else { continue }
            result[key] = item.title
        }
        return result
    }

    // MARK: - Front matter guess

    private static let frontMatterPattern =
        "\\b(cover|title page|half title|halftitle|copyright|contents|table of contents|dedication|epigraph|praise|front matter|frontmatter|also by|books by|other books|about the author|newsletter|imprint|colophon)\\b"

    private static func isFrontMatterTitle(_ title: String) -> Bool {
        title.range(of: frontMatterPattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func fallbackChapters(title: String, summary: String) -> [EPUBChapter] {
        let body = summary.isEmpty ? "No readable text chapters were found in this EPUB archive." : summary
        return [EPUBChapter(id: 0, title: title, plainText: body)]
    }
}

// MARK: - Small shared types and helpers

private struct ChapterDraft {
    var title: String
    var group: Int
    var paragraphs: [String]
}

private struct TOCInfo {
    var titles: [String: String] = [:]
    var bodyStartPath: String?
}

private struct OPFPackage {
    var spinePaths: [String] = []
    var navPath: String?
    var ncxPath: String?
    var guideTextPath: String?
}

private struct NavResult {
    var tocEntries: [(href: String, title: String)] = []
    var bodyMatterHref: String?
}

private func collapseWhitespace(_ text: String) -> String {
    text
        .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

private enum EPUBPathResolver {
    /// Folder part of a path inside the archive ("OEBPS/content.opf" -> "OEBPS").
    static func directory(of path: String) -> String {
        (path as NSString).deletingLastPathComponent
    }

    /// Turns an href (relative, maybe percent-encoded, maybe with #fragment) into an archive path.
    static func resolve(href: String, inDirectory directory: String) -> String {
        let beforeFragment = href.components(separatedBy: "#").first ?? href
        guard !beforeFragment.isEmpty else { return "" }
        let joined = directory.isEmpty ? beforeFragment : "\(directory)/\(beforeFragment)"
        return normalize(joined)
    }

    /// Decodes %20 etc. and collapses "." and ".." segments.
    static func normalize(_ path: String) -> String {
        let decoded = path.removingPercentEncoding ?? path
        var parts: [String] = []
        for component in decoded.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." { continue }
            if component == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(String(component))
        }
        return parts.joined(separator: "/")
    }
}

// MARK: - Minimal Native ZIP Central Directory + DEFLATE Reader

private enum MinimalZipReader {
    static func readEntries(from data: Data) throws -> [String: Data] {
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else { return [:] }

        // Locate End of Central Directory (0x06054b50) scanning backward
        var eocdOffset: Int?
        let minOffset = max(0, bytes.count - 65_557)
        for idx in stride(from: bytes.count - 22, through: minOffset, by: -1) {
            if bytes[idx] == 0x50,
               bytes[idx + 1] == 0x4b,
               bytes[idx + 2] == 0x05,
               bytes[idx + 3] == 0x06 {
                eocdOffset = idx
                break
            }
        }

        guard let eocd = eocdOffset else { return [:] }
        let totalEntries = Int(readUInt16(bytes, at: eocd + 10))
        let centralDirOffset = Int(readUInt32(bytes, at: eocd + 16))

        var result: [String: Data] = [:]
        var cursor = centralDirOffset

        for _ in 0..<totalEntries {
            guard cursor + 46 <= bytes.count,
                  bytes[cursor] == 0x50,
                  bytes[cursor + 1] == 0x4b,
                  bytes[cursor + 2] == 0x01,
                  bytes[cursor + 3] == 0x02
            else { break }

            let compressionMethod = readUInt16(bytes, at: cursor + 10)
            let compressedSize = Int(readUInt32(bytes, at: cursor + 20))
            let uncompressedSize = Int(readUInt32(bytes, at: cursor + 24))
            let nameLen = Int(readUInt16(bytes, at: cursor + 28))
            let extraLen = Int(readUInt16(bytes, at: cursor + 30))
            let commentLen = Int(readUInt16(bytes, at: cursor + 32))
            let localHeaderOffset = Int(readUInt32(bytes, at: cursor + 42))

            let nameStart = cursor + 46
            guard nameStart + nameLen <= bytes.count else { break }
            let entryName = String(decoding: bytes[nameStart..<(nameStart + nameLen)], as: UTF8.self)
            cursor = nameStart + nameLen + extraLen + commentLen

            guard !entryName.hasSuffix("/"), localHeaderOffset + 30 <= bytes.count else { continue }
            let localNameLen = Int(readUInt16(bytes, at: localHeaderOffset + 26))
            let localExtraLen = Int(readUInt16(bytes, at: localHeaderOffset + 28))
            let payloadStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let payloadEnd = payloadStart + compressedSize
            guard payloadEnd <= bytes.count else { continue }

            let compressedSlice = Data(bytes[payloadStart..<payloadEnd])
            if compressionMethod == 0 {
                result[entryName] = compressedSlice
            } else if compressionMethod == 8, uncompressedSize > 0 {
                if let inflated = inflateRawDeflate(compressedSlice, expectedSize: uncompressedSize) {
                    result[entryName] = inflated
                }
            }
        }
        return result
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) -> Data? {
        let dstCapacity = max(expectedSize + 64, 1024)
        var destination = Data(count: dstCapacity)
        let decodedCount = destination.withUnsafeMutableBytes { dstPtr -> Int in
            compressed.withUnsafeBytes { srcPtr -> Int in
                guard
                    let dstBase = dstPtr.bindMemory(to: UInt8.self).baseAddress,
                    let srcBase = srcPtr.bindMemory(to: UInt8.self).baseAddress
                else { return 0 }
                return compression_decode_buffer(
                    dstBase,
                    dstCapacity,
                    srcBase,
                    compressed.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedCount > 0 else { return nil }
        destination.count = decodedCount
        return destination
    }

    private static func readUInt16(_ b: [UInt8], at offset: Int) -> UInt16 {
        UInt16(b[offset]) | (UInt16(b[offset + 1]) << 8)
    }

    private static func readUInt32(_ b: [UInt8], at offset: Int) -> UInt32 {
        UInt32(b[offset])
            | (UInt32(b[offset + 1]) << 8)
            | (UInt32(b[offset + 2]) << 16)
            | (UInt32(b[offset + 3]) << 24)
    }
}

// MARK: - Container, OPF, Table of Contents & XHTML Parsers

private final class ContainerXMLParser: NSObject, XMLParserDelegate {
    private var fullPath: String?

    static func parseOPFPath(from data: Data) -> String? {
        let delegate = ContainerXMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.fullPath
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if elementName.hasSuffix("rootfile"), let path = attributeDict["full-path"] {
            fullPath = path
        }
    }
}

private final class OPFPackageParser: NSObject, XMLParserDelegate {
    private struct ManifestItem {
        let href: String
        let mediaType: String
        let properties: String
    }

    private var manifest: [String: ManifestItem] = [:]
    private var spineIDRefs: [String] = []
    private var spineTOCID: String?
    private var guideTextHref: String?

    static func parse(from data: Data, baseDirectory: String) -> OPFPackage {
        let delegate = OPFPackageParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()

        func archivePath(for href: String) -> String {
            EPUBPathResolver.resolve(href: href, inDirectory: baseDirectory)
        }

        var result = OPFPackage()

        result.spinePaths = delegate.spineIDRefs
            .compactMap { idref in delegate.manifest[idref].map { archivePath(for: $0.href) } }
            .filter { !$0.isEmpty }

        // EPUB 3 navigation document
        if let navItem = delegate.manifest.values.first(where: {
            $0.properties.split(separator: " ").contains("nav")
        }) {
            result.navPath = archivePath(for: navItem.href)
        }

        // EPUB 2 NCX table of contents
        if let tocID = delegate.spineTOCID, let item = delegate.manifest[tocID] {
            result.ncxPath = archivePath(for: item.href)
        } else if let ncxItem = delegate.manifest.values.first(where: {
            $0.mediaType == "application/x-dtbncx+xml"
        }) {
            result.ncxPath = archivePath(for: ncxItem.href)
        }

        // EPUB 2 <guide> marker for the start of the text
        if let href = delegate.guideTextHref {
            let resolved = archivePath(for: href)
            if !resolved.isEmpty { result.guideTextPath = resolved }
        }
        return result
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if elementName.hasSuffix("item"),
           let id = attributeDict["id"],
           let href = attributeDict["href"] {
            manifest[id] = ManifestItem(
                href: href,
                mediaType: attributeDict["media-type"] ?? "",
                properties: attributeDict["properties"] ?? ""
            )
        } else if elementName.hasSuffix("itemref"),
                  attributeDict["linear"] != "no",
                  let idref = attributeDict["idref"] {
            spineIDRefs.append(idref)
        } else if elementName.hasSuffix("spine") {
            spineTOCID = attributeDict["toc"]
        } else if elementName.hasSuffix("reference"),
                  attributeDict["type"]?.lowercased() == "text",
                  let href = attributeDict["href"] {
            guideTextHref = href
        }
    }
}

/// EPUB 2 table of contents (toc.ncx).
private final class NCXParser: NSObject, XMLParserDelegate {
    private var items: [(href: String, title: String)] = []
    private var insideNavMap = false
    private var insideNavLabel = false
    private var insideText = false
    private var textBuffer = ""
    private var pendingLabel = ""

    static func parse(from data: Data) -> [(href: String, title: String)] {
        let delegate = NCXParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.items
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = elementName.lowercased()
        if name.hasSuffix("navmap") {
            insideNavMap = true
        } else if insideNavMap, name.hasSuffix("navlabel") {
            insideNavLabel = true
            pendingLabel = ""
        } else if insideNavLabel, name.hasSuffix("text") {
            insideText = true
            textBuffer = ""
        } else if insideNavMap, name.hasSuffix("content"), let src = attributeDict["src"] {
            let title = collapseWhitespace(pendingLabel)
            if !title.isEmpty {
                items.append((href: src, title: title))
            }
            pendingLabel = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideText { textBuffer += string }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = elementName.lowercased()
        if insideText, name.hasSuffix("text") {
            pendingLabel += textBuffer
            insideText = false
        } else if name.hasSuffix("navlabel") {
            insideNavLabel = false
        } else if name.hasSuffix("navmap") {
            insideNavMap = false
        }
    }
}

private enum NavKind {
    case toc
    case landmarks
    case other
}

/// EPUB 3 navigation document (nav.xhtml): table of contents plus the "landmarks" list.
private final class NavDocumentParser: NSObject, XMLParserDelegate {
    private var result = NavResult()
    private var navKind: NavKind = .other
    private var insideLink = false
    private var linkHref: String?
    private var linkType = ""
    private var textBuffer = ""

    static func parse(from data: Data) -> NavResult {
        let delegate = NavDocumentParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        parser.parse()
        return delegate.result
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = elementName.lowercased()
        if name == "nav" || name.hasSuffix(":nav") {
            let type = (attributeDict["epub:type"] ?? attributeDict["type"] ?? "").lowercased()
            let role = (attributeDict["role"] ?? "").lowercased()
            if type.contains("landmarks") {
                navKind = .landmarks
            } else if type.isEmpty || type.contains("toc") || role.contains("toc") {
                navKind = .toc
            } else {
                navKind = .other
            }
        } else if name == "a", navKind != .other {
            insideLink = true
            textBuffer = ""
            linkHref = attributeDict["href"]
            linkType = (attributeDict["epub:type"] ?? "").lowercased()
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideLink { textBuffer += string }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = elementName.lowercased()
        if name == "a", insideLink {
            insideLink = false
            guard let href = linkHref else { return }
            switch navKind {
            case .toc:
                let title = collapseWhitespace(textBuffer)
                if !title.isEmpty {
                    result.tocEntries.append((href: href, title: title))
                }
            case .landmarks:
                if linkType.contains("bodymatter"), result.bodyMatterHref == nil {
                    result.bodyMatterHref = href
                }
            case .other:
                break
            }
        } else if name == "nav" || name.hasSuffix(":nav") {
            navKind = .other
        }
    }
}

private final class XHTMLTextExtractor: NSObject, XMLParserDelegate {
    private var headingBuffer = ""
    private var bodyParagraphs: [String] = []
    private var currentText = ""
    private var insideIgnoredTag = 0
    private var insideHeading = false

    static func extract(from data: Data, defaultTitle: String) -> (title: String, body: String) {
        let extractor = XHTMLTextExtractor()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = extractor
        if parser.parse(), !extractor.bodyParagraphs.isEmpty {
            let resolvedTitle = extractor.headingBuffer.isEmpty ? defaultTitle : extractor.headingBuffer
            return (resolvedTitle, extractor.bodyParagraphs.joined(separator: "\n"))
        }
        // Fallback regex strip for non-strict HTML entities
        let raw = String(decoding: data, as: UTF8.self)
        let plain = raw
            .replacingOccurrences(of: "<style[^>]*>[\\s\\S]*?</style>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "<script[^>]*>[\\s\\S]*?</script>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "</(p|div|h1|h2|h3|li|blockquote)>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&mdash;", with: "—")
            .replacingOccurrences(of: "&rsquo;", with: "’")
            .replacingOccurrences(of: "&ldquo;", with: "“")
            .replacingOccurrences(of: "&rdquo;", with: "”")
        return (defaultTitle, plain)
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let lower = elementName.lowercased()
        if lower == "head" || lower == "style" || lower == "script" {
            insideIgnoredTag += 1
        } else if ["h1", "h2", "h3"].contains(lower) {
            insideHeading = true
            currentText = ""
        } else if ["p", "blockquote", "li"].contains(lower) {
            currentText = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard insideIgnoredTag == 0 else { return }
        currentText += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let lower = elementName.lowercased()
        if lower == "head" || lower == "style" || lower == "script" {
            insideIgnoredTag = max(0, insideIgnoredTag - 1)
            return
        }
        let collapsed = currentText
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if ["h1", "h2", "h3"].contains(lower) {
            insideHeading = false
            if headingBuffer.isEmpty, !collapsed.isEmpty {
                headingBuffer = collapsed
            }
            currentText = ""
        } else if ["p", "blockquote", "li"].contains(lower) {
            if !collapsed.isEmpty {
                bodyParagraphs.append(collapsed)
            }
            currentText = ""
        }
    }
}
