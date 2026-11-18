import Foundation
import Compression

/// Zero-dependency native iOS EPUB reader using Apple's Compression framework (RAW DEFLATE)
/// and Foundation XMLParser to read META-INF/container.xml, OPF spine, and XHTML chapters.
enum EPUBArchiveReader {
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

        let opfDir = (opfPath as NSString).deletingLastPathComponent
        let spinePaths = OPFPackageParser.parseOrderedSpinePaths(from: opfBytes, baseDirectory: opfDir)

        var parsedChapters: [EPUBChapter] = []
        for (idx, relativeHref) in spinePaths.enumerated() {
            let normalized = relativeHref.removingPercentEncoding ?? relativeHref
            guard let xhtmlData = entries[normalized] ?? entries[relativeHref] else { continue }

            let extracted = XHTMLTextExtractor.extract(from: xhtmlData, defaultTitle: "Chapter \(idx + 1)")
            let trimmedBody = extracted.body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmedBody.count > 20 else { continue }

            parsedChapters.append(
                EPUBChapter(
                    id: parsedChapters.count,
                    title: extracted.title,
                    plainText: trimmedBody
                )
            )
        }

        return parsedChapters.isEmpty
            ? fallbackChapters(title: fallbackTitle, summary: fallbackSummary)
            : parsedChapters
    }

    private static func fallbackChapters(title: String, summary: String) -> [EPUBChapter] {
        let body = summary.isEmpty ? "No readable text chapters were found in this EPUB archive." : summary
        return [EPUBChapter(id: 0, title: title, plainText: body)]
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

// MARK: - Container, OPF Spine & XHTML Parsers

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
    private var manifestHrefByID: [String: String] = [:]
    private var spineIDRefs: [String] = []

    static func parseOrderedSpinePaths(from data: Data, baseDirectory: String) -> [String] {
        let delegate = OPFPackageParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()

        return delegate.spineIDRefs.compactMap { idref in
            guard let href = delegate.manifestHrefByID[idref] else { return nil }
            if baseDirectory.isEmpty { return href }
            return "\(baseDirectory)/\(href)"
        }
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
            manifestHrefByID[id] = href
        } else if elementName.hasSuffix("itemref"),
                  attributeDict["linear"] != "no",
                  let idref = attributeDict["idref"] {
            spineIDRefs.append(idref)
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
