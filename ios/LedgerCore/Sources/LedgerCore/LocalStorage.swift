import CryptoKit
import Foundation
import SQLite3
import Security

/// Each file uses its own non-synchronizing key. A missing key for an existing
/// store must never be silently replaced (locked device or different signer).
private enum KeyStore {
    static func key(id: String, create: Bool) throws -> SymmetricKey {
        let identity: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "personal-ledger.ios.local.v1",
            kSecAttrAccount as String: id,
        ]
        var query = identity
        if create {
            let key = SymmetricKey(size: .bits256)
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            query[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
            let status = SecItemAdd(query as CFDictionary, nil)
            guard status == errSecSuccess else { throw LedgerFailure.keychain(status) }
            return key
        }
        query[kSecReturnData as String] = true
        var output: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &output)
        guard status == errSecSuccess, let data = output as? Data, data.count == 32 else {
            throw LedgerFailure.keychain(status)
        }
        return SymmetricKey(data: data)
    }
}

/// Synchronous connection, owned exclusively by a LedgerDatabase actor.
/// SQLite holds encrypted payloads, including credential fields. The key and
/// payload format never travel with a sync request.
final class LocalStorage {
    enum Param {
        case text(String)
        case blob(Data)
        case integer(Int64)
    }
    private let connection: OpaquePointer
    private var key: SymmetricKey?
    private static var copyValue: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }

    init(directory: URL, testKey: SymmetricKey? = nil) throws {
        let manager = FileManager.default
        try manager.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        let file = directory.appendingPathComponent("ledger.sqlite")
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(
            file.path, &handle,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard result == SQLITE_OK, let handle else {
            sqlite3_close_v2(handle)
            throw LedgerFailure.database(result)
        }
        connection = handle
        sqlite3_busy_timeout(handle, 3000)
        try manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
        try exec("PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;")
        guard let url = Bundle.module.url(forResource: "Schema", withExtension: "sql") else {
            throw LedgerFailure.unavailable
        }
        let schema = try String(contentsOf: url, encoding: .utf8)
        try transaction {
            let version = try scalar("PRAGMA user_version")
            guard version == "0" || version == "1" else { throw LedgerFailure.unsupportedFormat }
            if version == "0" { try exec(schema) }
            if let id = try scalar("SELECT key_id FROM identity WHERE singleton=1") {
                key = try (testKey ?? KeyStore.key(id: id, create: false))
            } else {
                guard version == "0" else { throw LedgerFailure.corrupt }
                let id = UUID().uuidString
                key = try (testKey ?? KeyStore.key(id: id, create: true))
                try run("INSERT INTO identity(singleton,key_id) VALUES(1,?)", [.text(id)])
            }
        }
    }

    deinit { sqlite3_close_v2(connection) }

    private func exec(_ sql: String) throws {
        let status = sqlite3_exec(connection, sql, nil, nil, nil)
        if status == SQLITE_FULL { throw LedgerFailure.insufficientSpace }
        if status != SQLITE_OK { throw LedgerFailure.database(status) }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try exec("COMMIT")
            return value
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    func run(_ sql: String, _ args: [Param] = [], row: (OpaquePointer) throws -> Void = { _ in }) throws {
        var prepared: OpaquePointer?
        let rc = sqlite3_prepare_v2(connection, sql, -1, &prepared, nil)
        guard rc == SQLITE_OK, let statement = prepared else { throw LedgerFailure.database(rc) }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_parameter_count(statement) == Int32(args.count) else { throw LedgerFailure.corrupt }
        for (index, arg) in args.enumerated() {
            let i = Int32(index + 1)
            let result: Int32
            switch arg {
            case .text(let string):
                guard !string.utf8.contains(0) else { throw LedgerFailure.invalidRecord }
                result = sqlite3_bind_text(statement, i, string, -1, Self.copyValue)
            case .integer(let number):
                result = sqlite3_bind_int64(statement, i, number)
            case .blob(let bytes):
                result = bytes.withUnsafeBytes {
                    sqlite3_bind_blob64(statement, i, $0.baseAddress, UInt64($0.count), Self.copyValue)
                }
            }
            guard result == SQLITE_OK else { throw LedgerFailure.database(result) }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return
            case SQLITE_ROW: try row(statement)
            case SQLITE_FULL: throw LedgerFailure.insufficientSpace
            default: throw LedgerFailure.database(sqlite3_extended_errcode(connection))
            }
        }
    }

    func scalar(_ sql: String, _ args: [Param] = []) throws -> String? {
        var value: String?
        try run(sql, args) { stmt in
            if let p = sqlite3_column_text(stmt, 0) { value = String(cString: p) }
        }
        return value
    }

    private func encrypted(_ data: Data, _ address: [String]) throws -> Data {
        guard let key else { throw LedgerFailure.unavailable }
        let box = try AES.GCM.seal(data, using: key, authenticating: canonical(address))
        guard let combined = box.combined else { throw LedgerFailure.corrupt }
        return combined
    }

    private func decrypted(_ stmt: OpaquePointer, _ address: [String]) throws -> Data {
        guard let key, let ptr = sqlite3_column_blob(stmt, 0) else { throw LedgerFailure.corrupt }
        let data = Data(bytes: ptr, count: Int(sqlite3_column_bytes(stmt, 0)))
        return try AES.GCM.open(
            AES.GCM.SealedBox(combined: data), using: key,
            authenticating: canonical(address))
    }

    func save(_ dataset: String, _ table: LocalTable, _ record: SourceRecord) throws {
        guard !record.id.isEmpty else { throw LedgerFailure.invalidRecord }
        let bytes = try encrypted(canonical(record), [dataset, table.rawValue, record.id])
        try run(
            """
            INSERT INTO records(dataset, collection, record_id, sealed) VALUES(?,?,?,?)
            ON CONFLICT(dataset, collection, record_id) DO UPDATE SET sealed=excluded.sealed
            """, [.text(dataset), .text(table.rawValue), .text(record.id), .blob(bytes)])
    }

    func records(_ dataset: String, _ table: LocalTable, id: String? = nil) throws -> [SourceRecord] {
        var args: [Param] = [.text(dataset), .text(table.rawValue)]
        var sql = "SELECT sealed,record_id FROM records WHERE dataset=? AND collection=?"
        if let id {
            args.append(.text(id))
            sql += " AND record_id=?"
        }
        var result = [SourceRecord]()
        try run(sql + " ORDER BY record_id", args) { stmt in
            guard let text = sqlite3_column_text(stmt, 1) else { throw LedgerFailure.corrupt }
            let key = String(cString: text)
            let data = try decrypted(stmt, [dataset, table.rawValue, key])
            let record = try JSONDecoder().decode(SourceRecord.self, from: data)
            guard record.id == key else { throw LedgerFailure.corrupt }
            result.append(record)
        }
        return result
    }

    func part(
        _ dataset: String, _ table: LocalTable, _ id: String, offset: Int,
        storing data: Data? = nil
    ) throws -> Data? {
        let identity = [dataset, table.rawValue, id, String(offset)]
        let args: [Param] = [.text(dataset), .text(table.rawValue), .text(id), .integer(Int64(offset))]
        if let data {
            let sealed = try encrypted(data, identity)
            try run("INSERT INTO attachment_parts VALUES(?,?,?,?,?)", args + [.blob(sealed)])
        }
        var value: Data?
        try run(
            """
            SELECT sealed FROM attachment_parts
            WHERE dataset=? AND collection=? AND record_id=? AND part_offset=?
            """, args
        ) { value = try decrypted($0, identity) }
        return value
    }
}
