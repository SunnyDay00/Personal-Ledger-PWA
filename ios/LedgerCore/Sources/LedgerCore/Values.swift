import Foundation

/// Old stores and API extensions must survive a local edit, including unknown
/// properties and the distinction between missing fields, explicit null and 0.
public typealias Fields = [String: LedgerValue]

public enum LedgerValue: Codable, Sendable, Equatable {
    case null
    case number(Decimal)
    case bool(Bool)
    case string(String)
    case array([LedgerValue])
    case object(Fields)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Decimal.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([Self].self) {
            self = .array(a)
        } else {
            self = .object(try c.decode(Fields.self))
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let f): try c.encode(f)
        }
    }
    public var string: String? {
        if case .string(let x) = self { return x }
        return nil
    }
    public var object: Fields? {
        if case .object(let x) = self { return x }
        return nil
    }
    public var array: [Self]? {
        if case .array(let x) = self { return x }
        return nil
    }
    public var number: Decimal? {
        if case .number(let x) = self { return x }
        return nil
    }
    public var flag: Bool { self == .bool(true) || self == .number(1) }
    public var millis: Int64? {
        guard let n = number else { return nil }
        let value = NSDecimalNumber(decimal: n).int64Value
        return Decimal(value) == n ? value : nil
    }
}

public enum LocalTable: String, CaseIterable, Codable, Sendable {
    case transactions, ledgers, categories, categoryGroups, settings, operationLogs, backupLogs
    case images
    case pendingUploads = "pending_uploads"
    case syncQueue, aiConfig, aiConversations, aiMessages
    case preferences = "devicePreferences"

    var attachment: Bool { self == .images || self == .pendingUploads }
    var primaryKey: String { self == .settings || attachment ? "key" : "id" }
}

extension Dictionary where Key == String, Value == LedgerValue {
    func required(_ name: String) throws -> String {
        guard let s = self[name]?.string, !s.isEmpty else { throw LedgerFailure.invalidRecord }
        return s
    }
    var deleted: Bool { self["isDeleted"]?.flag == true }
    var updated: Int64 { self["updatedAt"]?.millis ?? 0 }
}

func canonical<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(value)
}

public enum LedgerFailure: Error, Equatable, Sendable {
    case unavailable, reauthenticationRequired, sourceChanged, unsupportedFormat
    case noConfirmedSource, incomplete, corrupt, insufficientSpace, notActive, busy
    case database(Int32)
    case keychain(Int32)
    case invalidRecord, incompleteInventory
}

struct SourceRecord: Codable, Sendable, Equatable {
    let id: String
    var value: Fields
    var bytes: Int?
    var mime: String?
}
