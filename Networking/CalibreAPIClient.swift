import Foundation
import Observation
import SwiftUI
import UIKit

enum CalibreAPIError: LocalizedError {
    case invalidServerURL
    case unauthorized
    case serverError(statusCode: Int)
    case missingEPUBFormat

    var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            "Invalid Calibre server address."
        case .unauthorized:
            "Authentication required. Check your Calibre username and password."
        case .serverError(let code):
            "Calibre server responded with status \(code)."
        case .missingEPUBFormat:
            "This title does not have an EPUB edition on the server."
        }
    }
}

@MainActor
@Observable
final class CalibreAPIClient {
    private(set) var configuration: ServerEndpointConfig
    private var session: URLSession
    private var authDelegate: CalibreAuthSessionDelegate

    init(configuration: ServerEndpointConfig) {
        self.configuration = configuration
        let delegate = CalibreAuthSessionDelegate(configuration: configuration)
        self.authDelegate = delegate

        let sessionConfig = URLSessionConfiguration.default
        sessionConfig.timeoutIntervalForRequest = 8
        sessionConfig.timeoutIntervalForResource = 300
        sessionConfig.waitsForConnectivity = false
        self.session = URLSession(configuration: sessionConfig, delegate: delegate, delegateQueue: nil)
    }

    @MainActor
    func updateConfiguration(_ newConfiguration: ServerEndpointConfig) {
        self.configuration = newConfiguration
        self.authDelegate.updateConfiguration(newConfiguration)
    }

    func fetchLibraryInfo() async throws -> CalibreLibraryInfo {
        let url = try endpoint(path: "/ajax/library-info")
        let (data, response) = try await session.data(for: authorizedRequest(url: url))
        try validateHTTPResponse(response)
        return try JSONDecoder().decode(CalibreLibraryInfo.self, from: data)
    }

    func fetchCatalog(libraryID: String, searchQuery: String = "") async throws -> [CalibreBookDTO] {
        var searchItems = [
            URLQueryItem(name: "library_id", value: libraryID),
            URLQueryItem(name: "num", value: "100"),
            URLQueryItem(name: "sort", value: "timestamp"),
            URLQueryItem(name: "sort_order", value: "desc")
        ]
        if !searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
            searchItems.append(URLQueryItem(name: "query", value: searchQuery))
        }

        let searchURL = try endpoint(path: "/ajax/search", queryItems: searchItems)
        let (searchData, searchResponse) = try await session.data(for: authorizedRequest(url: searchURL))
        try validateHTTPResponse(searchResponse)

        struct SearchIndexResponse: Decodable {
            let bookIDs: [Int]
            enum CodingKeys: String, CodingKey { case bookIDs = "book_ids" }
        }
        let index = try JSONDecoder().decode(SearchIndexResponse.self, from: searchData)
        guard !index.bookIDs.isEmpty else { return [] }

        let idsCSV = index.bookIDs.map(String.init).joined(separator: ",")
        let booksURL = try endpoint(
            path: "/ajax/books/\(libraryID)",
            queryItems: [URLQueryItem(name: "ids", value: idsCSV)]
        )
        let (booksData, booksResponse) = try await session.data(for: authorizedRequest(url: booksURL))
        try validateHTTPResponse(booksResponse)

        let dictionary = try JSONDecoder().decode([String: CalibreBookDTO].self, from: booksData)
        return index.bookIDs.compactMap { bookID in
            guard var dto = dictionary[String(bookID)] else { return nil }
            if dto.id == 0 { dto.id = bookID }
            return dto
        }
    }

    func coverURL(for bookID: Int, libraryID: String) -> URL? {
        try? endpoint(path: "/get/cover/\(bookID)/\(libraryID)")
    }

    func fetchCoverImageData(bookID: Int, libraryID: String) async -> Data? {
        guard let url = coverURL(for: bookID, libraryID: libraryID) else { return nil }
        guard let (data, response) = try? await session.data(for: authorizedRequest(url: url)),
              (try? validateHTTPResponse(response)) != nil
        else { return nil }
        return data
    }

    func cacheCoverLocally(bookID: Int, libraryID: String) async -> String? {
        guard let data = await fetchCoverImageData(bookID: bookID, libraryID: libraryID),
              let coversDir = try? Self.coversDirectory()
        else { return nil }
        let filename = "\(libraryID)-\(bookID).jpg"
        let fileURL = coversDir.appendingPathComponent(filename)
        try? data.write(to: fileURL, options: .atomic)
        return "Covers/\(filename)"
    }

    func downloadEPUB(
        book: CalibreBookDTO,
        libraryID: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> String {
        guard book.hasEPUB else { throw CalibreAPIError.missingEPUBFormat }
        let downloadURL = try endpoint(path: "/get/epub/\(book.id)/\(libraryID)")
        let (bytes, response) = try await session.bytes(for: authorizedRequest(url: downloadURL))
        try validateHTTPResponse(response)

        let expectedLength = max(response.expectedContentLength, book.mainFormatSizeBytes)
        let booksDir = try Self.booksDirectory()
        let filename = "\(libraryID)-\(book.id).epub"
        let destinationURL = booksDir.appendingPathComponent(filename)

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destinationURL)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(32_768)
        var received: Int64 = 0

        for try await byte in bytes {
            buffer.append(byte)
            received += 1
            if buffer.count >= 32_768 {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                if expectedLength > 0 {
                    onProgress(min(0.99, Double(received) / Double(expectedLength)))
                }
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
        }
        onProgress(1.0)
        return "Books/\(filename)"
    }

    nonisolated static func booksDirectory() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = appSupport.appendingPathComponent("Books", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    nonisolated static func coversDirectory() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = appSupport.appendingPathComponent("Covers", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func endpoint(path: String, queryItems: [URLQueryItem] = []) throws -> URL {
        guard let base = configuration.normalizedBaseURL else {
            throw CalibreAPIError.invalidServerURL
        }
        guard var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw CalibreAPIError.invalidServerURL
        }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let finalURL = components.url else {
            throw CalibreAPIError.invalidServerURL
        }
        return finalURL
    }

    private func authorizedRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Folio-iOS/1.0", forHTTPHeaderField: "User-Agent")
        return request
    }

    private func validateHTTPResponse(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw CalibreAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            throw CalibreAPIError.serverError(statusCode: http.statusCode)
        }
    }
}

/// Handles both HTTP Digest Authentication (Calibre Content Server default) and HTTP Basic Auth.
final class CalibreAuthSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var configuration: ServerEndpointConfig

    init(configuration: ServerEndpointConfig) {
        self.configuration = configuration
    }

    func updateConfiguration(_ config: ServerEndpointConfig) {
        lock.lock()
        self.configuration = config
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let method = challenge.protectionSpace.authenticationMethod
        guard
            method == NSURLAuthenticationMethodHTTPDigest ||
            method == NSURLAuthenticationMethodHTTPBasic
        else {
            return (.performDefaultHandling, nil)
        }

        if challenge.previousFailureCount > 1 {
            return (.cancelAuthenticationChallenge, nil)
        }

        let configSnapshot: ServerEndpointConfig = {
            lock.lock()
            defer { lock.unlock() }
            return configuration
        }()

        guard
            configSnapshot.requiresAuthentication,
            !configSnapshot.username.isEmpty,
            let password = KeychainCredentialsStore.readPassword(for: configSnapshot.username)
        else {
            return (.cancelAuthenticationChallenge, nil)
        }

        let credential = URLCredential(
            user: configSnapshot.username,
            password: password,
            persistence: .forSession
        )
        return (.useCredential, credential)
    }
}

/// Loads Calibre cover images through the authenticated URLSession (supporting Digest/Basic Auth)
/// or from a locally cached offline cover file.
struct AuthenticatedCoverView: View {
    @Environment(CalibreAPIClient.self) private var client
    let bookID: Int
    let libraryID: String
    var localCoverURL: URL? = nil

    @State private var uiImage: UIImage?

    var body: some View {
        Group {
            if let uiImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(.secondarySystemFill))
                    .overlay {
                        Image(systemName: "book.closed.fill")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .task(id: "\(libraryID):\(bookID)") {
            if let localCoverURL,
               let diskData = try? Data(contentsOf: localCoverURL),
               let img = UIImage(data: diskData) {
                uiImage = img
                return
            }
            if let remoteData = await client.fetchCoverImageData(bookID: bookID, libraryID: libraryID),
               let img = UIImage(data: remoteData) {
                uiImage = img
            }
        }
    }
}
