import Foundation
import WebKit

public enum LedgerFailure: Error, Equatable, Sendable {
    case unavailable, reauthenticationRequired, resetPending, sourceChanged, ambiguousSource, unsupportedFormat
    case noConfirmedSource, incomplete, corrupt, insufficientSpace, notActive, busy
    case database(Int32)
    case keychain(Int32)
    case invalidRecord, incompleteInventory
}

struct Inventory: Codable, Equatable, Sendable {
    struct Source: Codable, Equatable, Sendable {
        let name: String
        let version: Int
        let counts: [String: Int]
    }
    let sources: [Source]
    let preferences: [String: String]
    var emptyOrigin: Bool? = nil

    var confirmsEmptyOrigin: Bool {
        emptyOrigin == true && sources.isEmpty && preferences.isEmpty
    }

    func select() throws -> Source {
        let populated = sources.filter { $0.counts.values.contains { $0 > 0 } }
        guard let selected = populated.first else { throw LedgerFailure.noConfirmedSource }
        // A newer database containing only images or settings is not proof the
        // user's ledgers in an older store have been superseded.
        if populated.count > 1 && (selected.counts["ledgers"] ?? 0) == 0 {
            throw LedgerFailure.ambiguousSource
        }
        guard (selected.counts["ledgers"] ?? 0) > 0 else { throw LedgerFailure.noConfirmedSource }
        return selected
    }
}

struct SourceRecord: Codable, Sendable, Equatable {
    let id: String
    var value: Fields
    var bytes: Int?
    var mime: String?
}

@MainActor protocol LegacySource: AnyObject, Sendable {
    func inventory() async throws -> Inventory
    func page(source: String, table: String, after: String?) async throws -> [SourceRecord]
    func chunk(source: String, table: String, id: String, offset: Int) async throws -> Data
}

@MainActor final class LegacyReader: NSObject, LegacySource, WKNavigationDelegate {
    // The handler has no reference to the web view. Only one in-memory HTML
    // response exists; no files, legacy application bundle, or remote pages.
    private final class Origin: NSObject, WKURLSchemeHandler {
        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            guard let url = task.request.url, url.absoluteString == LegacyReader.address else {
                task.didFailWithError(URLError(.unsupportedURL))
                return
            }
            let body = Data(
                """
                <!doctype html><meta http-equiv="Content-Security-Policy"
                  content="default-src 'none'; connect-src 'none'; base-uri 'none'; form-action 'none'">
                """.utf8)
            task.didReceive(
                URLResponse(
                    url: url, mimeType: "text/html", expectedContentLength: body.count,
                    textEncodingName: "utf-8"))
            task.didReceive(body)
            task.didFinish()
        }
        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
    }

    nonisolated static let address = "capacitor://localhost/"
    private let view: WKWebView
    private let script: String
    private let world = WKContentWorld.world(name: "ledger.migration")
    private var load: CheckedContinuation<Void, Error>?

    init(resources: Bundle) throws {
        guard let url = resources.url(forResource: "LegacyReader", withExtension: "js") else {
            throw LedgerFailure.unavailable
        }
        script =
            try String(contentsOf: url, encoding: .utf8) + """

                try { return await readLegacy(request); }
                catch (e) {
                    if (e.message === 'resetPending') return '!reset';
                    if (['unknownDatabase','unknownVersion','unknownTable','unknownKey'].includes(e.message)) return '!format';
                    throw new Error('unavailable');
                }
                """
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.setURLSchemeHandler(Origin(), forURLScheme: "capacitor")
        view = WKWebView(frame: .zero, configuration: config)
        super.init()
        view.navigationDelegate = self
    }

    func start() async throws {
        guard let url = URL(string: Self.address) else { throw LedgerFailure.unavailable }
        let timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            self?.finish(.failure(LedgerFailure.unavailable))
        }
        defer { timeout.cancel() }
        try await withCheckedThrowingContinuation { continuation in
            load = continuation
            if view.load(URLRequest(url: url)) == nil { finish(.failure(LedgerFailure.unavailable)) }
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        let pending = load
        load = nil
        pending?.resume(with: result)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let local = action.request.url?.absoluteString == Self.address && action.targetFrame?.isMainFrame == true
        decisionHandler(local ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(.success(()))
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(LedgerFailure.unavailable))
    }
    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
    ) {
        finish(.failure(LedgerFailure.unavailable))
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(.failure(LedgerFailure.unavailable))
    }

    private func read(_ args: [String: Any]) async throws -> String {
        try Task.checkCancellation()
        guard view.url?.absoluteString == Self.address else { throw LedgerFailure.unavailable }
        // Do not forward WebKit errors containing script fragments or user data.
        return try await withCheckedThrowingContinuation { continuation in
            view.callAsyncJavaScript(script, arguments: ["request": args], in: nil, in: world) { result in
                switch result {
                case .success(let value):
                    if let string = value as? String, string.utf8.count <= 16 * 1024 * 1024 {
                        switch string {
                        case "!reset": continuation.resume(throwing: LedgerFailure.resetPending)
                        case "!format": continuation.resume(throwing: LedgerFailure.unsupportedFormat)
                        default: continuation.resume(returning: string)
                        }
                    } else {
                        continuation.resume(throwing: LedgerFailure.unsupportedFormat)
                    }
                case .failure:
                    continuation.resume(throwing: LedgerFailure.unavailable)
                }
            }
        }
    }
    func inventory() async throws -> Inventory {
        let string = try await read(["op": "manifest"])
        return try JSONDecoder().decode(Inventory.self, from: Data(string.utf8))
    }
    func page(source: String, table: String, after: String?) async throws -> [SourceRecord] {
        let string = try await read([
            "op": "page", "source": source, "table": table, "after": after as Any? ?? NSNull(),
        ])
        return try JSONDecoder().decode([SourceRecord].self, from: Data(string.utf8))
    }
    func chunk(source: String, table: String, id: String, offset: Int) async throws -> Data {
        let string = try await read(["op": "chunk", "source": source, "table": table, "id": id, "offset": offset])
        guard let data = Data(base64Encoded: string), !data.isEmpty, data.count <= 196608 else {
            throw LedgerFailure.incomplete
        }
        return data
    }
}
