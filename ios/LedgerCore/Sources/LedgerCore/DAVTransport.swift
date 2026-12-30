import Foundation

/// Only take the leaf name from a DAV response. Requests are always built
/// against the configured host, never against an href supplied by the listing.
private final class DAVDirectory: NSObject, XMLParserDelegate {
    private var root = false
    private var href: String?
    private var files = Set<String>()
    func list(_ data: Data) throws -> [String] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), root else { throw TransferFailure("无法读取备份目录") }
        return files.sorted()
    }
    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        if elementName == "multistatus" { root = true }
        if elementName == "href" { href = "" }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { href?.append(string) }
    func parser(
        _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?
    ) {
        guard elementName == "href", let path = href?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return
        }
        href = nil
        guard !path.hasSuffix("/"), let raw = path.split(separator: "/").last,
            let name = String(raw).removingPercentEncoding, DAVTransport.allowed(name)
        else { return }
        files.insert(name)
    }
}

struct DAVTransport: Sendable {
    let directory: URL
    private let authorization: String
    private let transfer: LedgerTransfer
    init(_ form: DAVForm, transfer: @escaping LedgerTransfer) throws {
        var text = form.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard form.complete, !text.isEmpty else { throw TransferFailure("请完整填写 WebDAV 配置") }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), let host = url.host, !host.isEmpty,
            ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
            url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
        else {
            throw TransferFailure("服务器地址无效")
        }
        directory = url.appendingPathComponent("", isDirectory: true)
        authorization = "Basic " + Data((form.user + ":" + form.password).utf8).base64EncodedString()
        self.transfer = transfer
    }
    static func allowed(_ name: String) -> Bool {
        guard name.rangeOfCharacter(from: .controlCharacters) == nil,
            !name.contains("/"), !name.contains("\\"), !name.contains("%")
        else { return false }
        return name == "settings.json" || name == "ledgers.json"
            || (name.hasPrefix("ledger_") && name.hasSuffix(".csv") && name.count > 11)
    }
    func request(
        _ method: String, name: String? = nil, depth: Int? = nil, data: Data? = nil, prior: LedgerResponse? = nil
    ) async throws -> LedgerResponse {
        if let name, !Self.allowed(name) { throw LedgerFailure.invalidRecord }
        let target = name.map { directory.appendingPathComponent($0, isDirectory: false) } ?? directory
        var request = URLRequest(url: target, timeoutInterval: 45)
        request.httpMethod = method
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        if let depth { request.setValue(String(depth), forHTTPHeaderField: "Depth") }
        if let data, let name {
            request.httpBody = data
            request.setValue(
                name.hasSuffix(".csv") ? "text/csv; charset=utf-8" : "application/json; charset=utf-8",
                forHTTPHeaderField: "Content-Type")
            if let etag = prior?.etag, !etag.isEmpty {
                request.setValue(etag, forHTTPHeaderField: "If-Match")
            } else if prior == nil {
                request.setValue("*", forHTTPHeaderField: "If-None-Match")
            }
        }
        for attempt in 0...3 {
            try Task.checkCancellation()
            let response = try await transfer(request)
            try Task.checkCancellation()
            if response.status == 401 { throw TransferFailure("认证失败，请检查账号或密码", status: 401) }
            if response.status == 412 { throw TransferFailure("云端文件已更新，请稍后重试", status: 412) }
            if [429, 502, 503, 504].contains(response.status), attempt < 3 {
                try await Task.sleep(for: .seconds(1 << attempt))
                continue
            }
            return response
        }
        throw LedgerFailure.unavailable
    }
    func test() async throws {
        do {
            if try await request("PROPFIND", depth: 0).ok { return }
        } catch let error as TransferFailure { throw error } catch is URLError { try Task.checkCancellation() }
        let response = try await request("GET")
        guard response.ok || [403, 404, 405].contains(response.status) else {
            throw TransferFailure("连接响应异常（\(response.status)）")
        }
    }
    func download() async throws -> [String: LedgerResponse] {
        let listing = try await request("PROPFIND", depth: 1)
        guard listing.ok else { throw TransferFailure("备份目录访问失败（\(listing.status)）") }
        let names = try DAVDirectory().list(listing.data)
        var files = [String: LedgerResponse]()
        for name in names {
            let result = try await request("GET", name: name)
            guard result.ok else { throw TransferFailure("备份文件下载失败（\(result.status)）") }
            files[name] = result
        }
        return files
    }
    func upload(_ data: Data, name: String, prior: LedgerResponse?) async throws {
        if let prior {
            if data == prior.data { return }
            if name.hasSuffix(".json") {
                let decoder = JSONDecoder()
                if try decoder.decode(LedgerValue.self, from: prior.data)
                    == decoder.decode(LedgerValue.self, from: data)
                {
                    return
                }
            }
            if prior.etag?.isEmpty != false {
                // Some older DAV hosts omit ETag. Re-read before replacing.
                let latest = try await request("GET", name: name)
                guard latest.ok, latest.data == prior.data else { throw TransferFailure("云端文件有变化", status: 412) }
            }
        }
        let reply = try await request("PUT", name: name, data: data, prior: prior)
        guard reply.ok else { throw TransferFailure("备份上传失败（\(reply.status)）") }
    }
}
