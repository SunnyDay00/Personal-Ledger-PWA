import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(FoundationXML)
import FoundationXML
#endif

struct User: Codable, Equatable { var id: String; var username: String }
struct Session: Codable, Equatable {
    var user: User
    var token: String
    var expiresAt: Stamp
    var logoutAfter: String?
    var expired: Bool { logoutAfter != nil && logoutAfter != "permanent" && expiresAt <= nowMS() }
}
struct Secrets: Codable {
    var session: Session?
    var webdavUrl = ""
    var webdavUser = ""
    var webdavPass = ""
    var aiKey = ""
    var model = "deepseek-v4-flash"
}
struct ServiceError: LocalizedError {
    let status: Int
    var errorDescription: String? {
        switch status {
        case 401,403: return "认证失败或登录已失效，请检查凭据（\(status)）"
        case 404: return "未找到远端文件（404）"
        default: return "服务器请求失败（HTTP \(status)）"
        }
    }
}
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
enum Network {
    static let base = "https://sync.sssr.edu.kg"
    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    static func request(_ path: String, method: String = "GET", auth: String = "", body: Data? = nil,
                        headers: [String:String] = [:]) async throws -> Data {
        guard let url = URL(string: path.hasPrefix("/") ? base + path : path),
              url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { throw LedgerError("请输入有效的 HTTPS 地址") }
        var req = URLRequest(url:url, timeoutInterval:60)
        req.httpMethod = method
        req.httpBody = body
        if !auth.isEmpty { req.setValue(auth, forHTTPHeaderField:"Authorization") }
        req.setValue("application/json", forHTTPHeaderField:"Content-Type")
        for (name, value) in headers { req.setValue(value, forHTTPHeaderField:name) }
        let (data,response) = try await session.data(for:req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw ServiceError(status:status) }
        return data
    }
    static func login(name: String, password: String, invite: String?) async throws -> Session {
        var body = ["username": name.trimmed,"password": password]
        body["inviteCode"] = invite
        let path = invite == nil ? "/auth/login" : "/auth/register"
        let data = try await request(path, method:"POST", body: JSONEncoder().encode(body))
        return try JSONDecoder().decode(Session.self, from: data)
    }
    static func policy(_ session: Session, value: String) async throws -> Session {
        struct Policy: Decodable { var expiresAt: Stamp; var logoutAfter: String }
        let data = try await request("/auth/session",method:"POST",auth:"Bearer " + session.token,body:JSONEncoder().encode(["logoutAfter":value]))
        let result = try JSONDecoder().decode(Policy.self, from:data)
        var updated = session
        updated.expiresAt = result.expiresAt
        updated.logoutAfter = result.logoutAfter
        return updated
    }
    static func rates() async throws -> Rates {
        let data = try await request("/exchange-rates/latest?base=CNY")
        struct Response: Decodable { var base_code: String; var provider: String; var rates: [String:Decimal]; var stale: Bool? }
        let raw = try JSONDecoder().decode(Response.self,from:data)
        guard raw.stale != true else { throw LedgerError("汇率数据已过期") }
        var rates = Rates(rates:raw.rates, fetchedAt:nowMS(), provider:raw.provider, baseCode:raw.base_code)
        guard rates.baseCode == "CNY", rates.rates.values.allSatisfy({ $0 > 0 }) else { throw LedgerError("无效的汇率数据") }
        rates.rates["CNY"] = 1
        return rates
    }
    static func image(_ key: String, token: String) async throws -> Data {
        guard validKey(key) else { throw LedgerError("无效的附件编号") }
        return try await request("/image/" + key, auth:"Bearer " + token)
    }
    static func validKey(_ key: String) -> Bool {
        key.range(of:#"^[a-zA-Z0-9_-]{1,150}(\.[a-zA-Z0-9]{1,6})?$"#, options:.regularExpression) != nil
    }
    static func changes<T:Record>(_ local:[T], _ remote:[T]) -> [T] {
        let dates = Dictionary(uniqueKeysWithValues:remote.map { ($0.id,$0.updatedAt ?? 0) })
        return local.filter { row in
            guard let other = dates[row.id] else { return row.active }
            return (row.updatedAt ?? 0) > other
        }
    }
    // Full reads recover superseded writes without relying on the client's clock as a server cursor.
    static func synchronize(_ snapshot: Snapshot, token: String, upload: Bool, pending: [String:Data]) async throws -> Snapshot {
        let auth = "Bearer " + token
        let data = try await request("/sync/pull?since=0",auth:auth)
        let remote = try Exchange.read(data,cloud:true)
        if !upload { return remote }
        var body = Exchange.Object()
        func add<T:Record>(_ name:String, _ local:[T], _ other:[T]) throws {
            let rows = changes(local, other)
            if !rows.isEmpty { body[name] = try rows.map { try Exchange.object($0) } }
        }
        try add("ledgers", snapshot.ledgers, remote.ledgers)
        try add("categories", snapshot.categories, remote.categories)
        try add("groups", snapshot.categoryGroups, remote.categoryGroups)
        try add("transactions", snapshot.transactions, remote.transactions)
        if let stamp = snapshot.settings.settingsUpdatedAt, stamp > (remote.settings.settingsUpdatedAt ?? 0) {
            let raw = try JSONSerialization.jsonObject(with:data) as? Exchange.Object
            let original = (raw?["settings"] as? Exchange.Object)?["data"]
            var current = original as? Exchange.Object ?? [:]
            if let json = original as? String {
                guard let dict = try JSONSerialization.jsonObject(with:Data(json.utf8)) as? Exchange.Object else { throw LedgerError("云端设置无法解析") }
                current = dict
            }
            var preferences = try Exchange.object(snapshot.settings)
            for key in ["searchHistory","settingsUpdatedAt","lastBackupTime"] { preferences[key] = nil }
            current.merge(preferences) { _, new in new }
            body["settings"] = ["data":current,"updatedAt":stamp] as Exchange.Object
        }
        for (key, bytes) in pending {
            guard validKey(key) else { throw LedgerError("无效的图片编号") }
            let type = bytes.first == 137 ? "image/png" : "image/jpeg"
            _ = try await request("/upload/image",method:"POST",auth:auth,body:bytes,headers:["X-Image-Key":key,"Content-Type":type])
        }
        if body.isEmpty { return remote }
        let response = try await request("/sync/push",method:"POST",auth:auth,body:JSONSerialization.data(withJSONObject:body))
        guard let result = try JSONSerialization.jsonObject(with:response) as? Exchange.Object,
              result["ok"] as? Bool == true || result["success"] as? Bool == true else { throw LedgerError("云端没有确认保存，请重新同步") }
        return try await Exchange.read(request("/sync/pull?since=0",auth:auth),cloud:true)
    }
}
private final class Listing: NSObject, XMLParserDelegate {
    var files = [String]()
    var href: String?
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String:String]) {
        if elementName.lowercased() == "href" { href = "" }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { href?.append(string) }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        if elementName.lowercased() == "href", let name = href?.trimmed.components(separatedBy:"/").last?.removingPercentEncoding {
            files.append(name)
            href = nil
        }
    }
}
struct WebDAV {
    var credentials: Secrets
    func file(_ name:String, _ method:String = "GET", _ body:Data? = nil) async throws -> Data {
        let c = credentials
        guard var base = URL(string:c.webdavUrl.trimmed), base.scheme == "https", base.host != nil,
              base.query == nil, base.fragment == nil else { throw LedgerError("请填写 HTTPS WebDAV 文件夹地址") }
        base.appendPathComponent(name, isDirectory:name.isEmpty)
        let auth = Data("\(c.webdavUser):\(c.webdavPass)".utf8).base64EncodedString()
        return try await Network.request(base.absoluteString,method:method,auth:"Basic " + auth,body:body,headers:["Depth":"1"])
    }
    func upload(_ snapshot:Snapshot) async throws {
        _ = try await file("personal-ledger-native.json","PUT",JSONEncoder().encode(snapshot))
    }
    func restore(legacy:Bool) async throws -> Snapshot {
        if !legacy { return try await Exchange.read(file("personal-ledger-native.json")) }
        let books = try await file("ledgers.json")
        let settings = try await file("settings.json")
        var raw = try JSONSerialization.jsonObject(with:settings) as? Exchange.Object ?? [:]
        raw["ledgers"] = try JSONSerialization.jsonObject(with:books)
        raw["transactions"] = [Exchange.Object]()
        var value = try Exchange.read(JSONSerialization.data(withJSONObject:raw))
        let listing = Listing()
        let parser = XMLParser(data: try await file("", "PROPFIND"))
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = listing
        guard parser.parse() else { throw LedgerError("无法读取 WebDAV 目录") }
        for name in listing.files.sorted().reversed() where name.range(of:#"^ledger_[a-zA-Z0-9_-]+\.csv$"#, options:.regularExpression) != nil {
            value = try await Exchange.importCSV(file(name),into:value,restore:true)
        }
        return value
    }
}
