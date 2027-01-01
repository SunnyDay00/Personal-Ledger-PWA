import Foundation

/// A confirmation belongs to one activated dataset and account. Never retain the token in the UI.
public struct SettingsScope: Equatable, Sendable {
    private let dataset: String
    private let user: String
    private let signedIn: Bool

    init(_ identity: SyncIdentity) {
        dataset = identity.dataset
        user = identity.user
        signedIn = !identity.token.isEmpty
    }
}

extension LedgerDatabase {
    public func settingsScope() throws -> SettingsScope { try SettingsScope(syncIdentity()) }

    /// The old switch writes settings and the local startup preference together.
    /// It must never advance a cloud revision or enqueue an upload.
    public func setDebugMode(_ enabled: Bool, matching scope: SettingsScope) throws {
        guard try settingsScope() == scope else { throw LedgerFailure.sourceChanged }
        let dataset = try activeID()
        try storage.transaction {
            try Task.checkCancellation()
            var settings = try rawSettings(dataset)
            settings["debugMode"] = .bool(enabled)
            try putSettings(settings, dataset: dataset)
            try storage.save(
                dataset, .preferences,
                SourceRecord(id: "debugMode", value: ["raw": .string(enabled ? "true" : "false")]))
        }
    }
}

/// One bundled copy is used for both the About page and the AppState JSON.
public struct LedgerRelease: Decodable, Sendable {
    public let version: String
    public let date: String
    public let content: [String]

    public static let history: [Self] = {
        guard let url = Bundle.module.url(forResource: "UpdateLogs", withExtension: "json"),
            let data = try? Data(contentsOf: url)
        else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }()

    var fields: Fields {
        ["version": .string(version), "date": .string(date), "content": .strings(content)]
    }
}
