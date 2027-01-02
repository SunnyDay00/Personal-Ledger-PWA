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

    static func initialSettings(version: String) -> Fields {
        [
            "themeMode": .string("auto"), "customThemeColor": .string("#007AFF"), "enableAnimations": .bool(false),
            "enableSound": .bool(true), "enableHaptics": .bool(true), "hapticStrength": .number(2),
            "fontContrast": .string("normal"), "webdavUrl": .string(""), "webdavUser": .string(""),
            "webdavPass": .string(""), "enableCloudSync": .bool(false), "backupReminderDays": .number(7),
            "backupAutoEnabled": .bool(false), "backupIntervalDays": .number(7), "syncDebounceSeconds": .number(3),
            "versionCheckIntervalFg": .number(10), "versionCheckIntervalBg": .number(20),
            "budget": .object(LedgerBudget(nil).fields), "keypadHeight": .number(40), "categoryRows": .number(5),
            "categoryGroupVisibility": .object([:]), "categoryNotes": .object([:]), "searchHistory": .array([]),
            "lastSyncVersion": .number(0), "settingsUpdatedAt": .number(0), "lastAutoBackupTime": .number(0),
            "exportStartDate": .string(""), "exportEndDate": .string(""), "isFirstRun": .bool(true),
            "authMode": .string("guest"),
            "version": .string(version), "defaultLedgerId": .string(""),
            "homeQuickActions": .array([]), "autoRecords": .array([]),
        ]
    }
}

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

}
