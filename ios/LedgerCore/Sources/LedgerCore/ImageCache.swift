import Foundation

public enum ImageCacheLimit: Int64, CaseIterable, Sendable {
    case mb50 = 52_428_800
    case mb100 = 104_857_600
    case mb200 = 209_715_200
    case mb500 = 524_288_000
    case gb1 = 1_073_741_824

    static func read(_ settings: Fields) -> Self {
        let field = settings["imageCacheLimit"]
        let bytes = field?.millis ?? field?.string.flatMap { Int64($0) }
        return bytes.flatMap(Self.init(rawValue:)) ?? .mb200
    }
}

public struct ImageCacheStatus: Equatable, Sendable {
    public let count: Int
    public let bytes: Int64
    public let limit: ImageCacheLimit
    fileprivate let dataset: String
    fileprivate let owner: String?
}

private struct CachedImage {
    let key: String
    let size: Int64
    let accessed: Int64

    init(_ record: SourceRecord) throws {
        guard let bytes = record.bytes, bytes > 0 else { throw LedgerFailure.corrupt }
        key = record.id
        // Migrated rows can lack the old size field. Use the verified blob length.
        size = Int64(bytes)
        accessed = record.value["lastAccess"]?.millis ?? 0
    }
}

extension LedgerDatabase {
    // Read metadata only. The display cache and the pending originals are separate collections.
    private func cacheInventory(_ dataset: String) throws -> (ImageCacheStatus, [CachedImage]) {
        let settings = try rawSettings(dataset)
        let limit = ImageCacheLimit.read(settings)
        let owner = settings.sessionFields?["user"]?.object?["id"]?.string
        let images = try storage.records(dataset, .images).map(CachedImage.init)
        var total: Int64 = 0
        for image in images {
            guard total <= Int64.max - image.size else { throw LedgerFailure.corrupt }
            total += image.size
        }
        return (
            ImageCacheStatus(count: images.count, bytes: total, limit: limit, dataset: dataset, owner: owner),
            images
        )
    }

    public func imageCacheStatus() throws -> ImageCacheStatus {
        try cacheInventory(activeID()).0
    }

    // Matching the original settings page, choosing a limit does not immediately evict images.
    @discardableResult
    public func setImageCacheLimit(
        _ limit: ImageCacheLimit, from snapshot: ImageCacheStatus, at time: Int64
    ) throws -> Bool {
        let dataset = try activeID()
        return try storage.transaction {
            try Task.checkCancellation()
            let settings = try rawSettings(dataset)
            guard dataset == snapshot.dataset,
                settings.sessionFields?["user"]?.object?["id"]?.string == snapshot.owner,
                ImageCacheLimit.read(settings) == snapshot.limit
            else { throw LedgerFailure.sourceChanged }
            guard limit != snapshot.limit else { return false }
            let edit = LocalEdit(
                .settings, id: "main", changes: ["imageCacheLimit": .number(Decimal(limit.rawValue))])
            try writeValidated([edit], dataset: dataset, time: time, logOperations: false)
            return true
        }
    }

    /// Requires the status shown at confirmation. A previous session cannot clear the new dataset.
    public func clearImageCache(confirmed snapshot: ImageCacheStatus) throws -> ImageCacheStatus {
        let status = try reduceImageCache(confirmed: snapshot)
        // Ignore cache writes from GETs started before the user cleared the cache.
        imageCacheGeneration = UUID()
        return status
    }

    @discardableResult
    public func enforceImageCacheLimit() throws -> ImageCacheStatus {
        try reduceImageCache(confirmed: nil)
    }

    private func reduceImageCache(confirmed: ImageCacheStatus?) throws -> ImageCacheStatus {
        guard !transferring else { throw LedgerFailure.busy }
        let dataset = try activeID()
        return try storage.transaction {
            try Task.checkCancellation()
            let (status, images) = try cacheInventory(dataset)
            if let confirmed, confirmed != status { throw LedgerFailure.sourceChanged }
            let target: Int64 = confirmed == nil ? status.limit.rawValue : 0
            guard status.bytes > target else { return status }

            // A legacy local-only ledger can reference an image without a separate pending copy.
            // Keep that only copy until an authenticated session can fetch images again.
            var reserved = Set<String>()
            if try imageSession(dataset) == nil {
                let originals = try storage.records(dataset, .pendingUploads)
                let sizes = Dictionary(uniqueKeysWithValues: originals.map { ($0.id, $0.bytes ?? 0) })
                let soleCopies = Set(images.filter { sizes[$0.key] != Int($0.size) }.map(\.key))
                if !soleCopies.isEmpty {
                    for row in try rows(.transactions) {
                        try Task.checkCancellation()
                        for key in row["attachments"]?.array?.compactMap(\.string) ?? []
                        where soleCopies.contains(key) {
                            reserved.insert(key)
                        }
                    }
                }
            }

            var remaining = status.bytes
            var count = status.count
            let candidates =
                confirmed == nil
                ? images.sorted { ($0.accessed, $0.key) < ($1.accessed, $1.key) } : images
            for image in candidates {
                guard remaining > target else { break }
                guard !reserved.contains(image.key) else { continue }
                try Task.checkCancellation()
                // The composite foreign key cascades only to this display copy's encrypted chunks.
                try storage.run(
                    "DELETE FROM records WHERE dataset=? AND collection='images' AND record_id=?",
                    [.text(dataset), .text(image.key)])
                remaining -= image.size
                count -= 1
            }
            try Task.checkCancellation()
            return ImageCacheStatus(
                count: count, bytes: remaining, limit: status.limit, dataset: dataset, owner: status.owner)
        }
    }
}
