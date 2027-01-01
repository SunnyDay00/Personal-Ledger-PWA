import Foundation
import ImageIO

final class NoImageRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct ImageDownload: Sendable {
    let bytes: Data
    let mime: String?

    static func get(_ request: URLRequest) async throws -> Self {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let client = URLSession(configuration: configuration, delegate: NoImageRedirect(), delegateQueue: nil)
        defer { client.finishTasksAndInvalidate() }
        let (bytes, response) = try await client.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw LedgerFailure.unavailable
        }
        return Self(bytes: bytes, mime: response.mimeType)
    }
}

extension LedgerDatabase {
    /// No I/O during migration. A user opening an attachment in an active book can read a
    /// missing image through the original authenticated GET, without running account sync.
    public func attachment(key: String) async throws -> Data? {
        try await attachment(key: key, load: ImageDownload.get)
    }

    func attachment(key: String, load: @Sendable (URLRequest) async throws -> ImageDownload) async throws -> Data?
    {
        try Task.checkCancellation()
        let dataset = try activeID()
        if let local = try image(key: key), !local.isEmpty {
            if var cached = try? storage.records(dataset, .images, id: key).first {
                cached.value["lastAccess"] = .number(Decimal(Int64(Date.now.timeIntervalSince1970 * 1000)))
                try? storage.save(dataset, .images, cached)
            }
            return local
        }
        guard let session = try imageSession(dataset) else { return nil }
        let request = try Self.imageRequest(key: key, token: session.token)
        let generation = imageCacheGeneration
        let download = try await load(request)
        try Task.checkCancellation()
        guard try activeID() == dataset, let current = try imageSession(dataset), current == session else {
            throw LedgerFailure.sourceChanged
        }
        // A concurrent local save or pending original always wins.
        if let local = try image(key: key), !local.isEmpty { return local }
        guard let source = CGImageSourceCreateWithData(download.bytes as CFData, nil),
            CGImageSourceGetCount(source) > 0
        else { throw LedgerFailure.corrupt }
        // A full disk should not prevent displaying a successful download.
        if generation == imageCacheGeneration {
            try? cacheDownloadedImage(download, key: key, dataset: dataset)
        }
        return download.bytes
    }

    func imageSession(_ dataset: String) throws -> (user: String, token: String)? {
        let settings = try storage.records(dataset, .settings, id: "main").first?.value["value"]?.object
        guard settings?["authMode"] == .string("authenticated"),
            let session = settings?["authSession"]?.object,
            let id = session["user"]?.object?["id"]?.string, !id.isEmpty,
            let token = session["token"]?.string, !token.isEmpty,
            let expires = session["expiresAt"]?.millis, expires > Int64(Date.now.timeIntervalSince1970 * 1000)
        else { return nil }
        return (id, token)
    }

    static func imageRequest(key: String, token: String) throws -> URLRequest {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard !key.isEmpty, !key.contains(".."), !key.hasPrefix("/"),
            let encoded = key.addingPercentEncoding(withAllowedCharacters: allowed),
            let url = URL(string: "https://sync.sssr.edu.kg/image/" + encoded),
            token.rangeOfCharacter(from: .newlines) == nil
        else { throw LedgerFailure.invalidRecord }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }

    private func cacheDownloadedImage(_ image: ImageDownload, key: String, dataset: String) throws {
        let data = image.bytes
        let row: Fields = [
            "key": .string(key), "size": .number(Decimal(data.count)),
            "lastAccess": .number(Decimal(Int64(Date.now.timeIntervalSince1970 * 1000))),
        ]
        try storage.transaction {
            guard try storage.records(dataset, .images, id: key).isEmpty else { return }
            try storage.save(
                dataset, .images, SourceRecord(id: key, value: row, bytes: data.count, mime: image.mime))
            for offset in stride(from: 0, to: data.count, by: 196608) {
                let part = data.subdata(in: offset..<min(offset + 196608, data.count))
                guard try storage.part(dataset, .images, key, offset: offset, storing: part) == part else {
                    throw LedgerFailure.corrupt
                }
            }
        }
    }
}
