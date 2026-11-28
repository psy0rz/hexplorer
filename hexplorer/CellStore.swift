import Foundation
import MapKit
import GRDB
import SwiftyH3

struct VisitedCell: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "visitedCell"

    var h3Index: UInt64
    var firstVisitedAt: Date
    var lastVisitedAt: Date
    var visitCount: Int
    var visitedChildren: Int
    var visitedLeaves: Int
}

final class CellStore {
    static let shared = CellStore()

    nonisolated private static let leafResolution = H3Cell.Resolution(rawValue: Int32(maxResolution))!
    nonisolated static let maxResolution = 13

    nonisolated let db: DatabasePool

    let databaseURL: URL = FileManager.default
        .urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("visited.sqlite")

    private init() {
        let path = databaseURL.path

        do {
            db = try DatabasePool(path: path)
            try db.write { db in
                try db.create(table: "visitedCell", ifNotExists: true) { t in
                    t.primaryKey("h3Index", .integer)
                    t.column("firstVisitedAt", .datetime).notNull()
                    t.column("lastVisitedAt", .datetime).notNull()
                    t.column("visitCount", .integer).notNull().defaults(to: 1)
                    t.column("visitedChildren", .integer).notNull().defaults(to: 0)
                    t.column("visitedLeaves", .integer).notNull().defaults(to: 0)
                }
                if try db.columns(in: "visitedCell").map(\.name).contains("visitedChildren") == false {
                    try db.alter(table: "visitedCell") { t in
                        t.add(column: "visitedChildren", .integer).notNull().defaults(to: 0)
                        t.add(column: "visitedLeaves", .integer).notNull().defaults(to: 0)
                    }
                }
                try db.create(table: "flag", ifNotExists: true) { t in
                    t.column("id", .text).primaryKey()
                    t.column("latitude", .double).notNull()
                    t.column("longitude", .double).notNull()
                    t.column("label", .text).notNull().defaults(to: "")
                    t.column("color", .text).notNull().defaults(to: "red")
                    t.column("priority", .text).notNull().defaults(to: "high")
                }
            }
        } catch {
            fatalError("Failed to initialize CellStore: \(error)")
        }
    }

    // MARK: - Public API


    /// Records the visits and returns the res-13 leaf cells that were not visited before.
    /// `visitedAt` is the time of the GPS fix, not the time of the write.
    /// Nonisolated, so a large import can run off the main thread.
    @discardableResult
    nonisolated func recordVisits(locations: [(latitude: Double, longitude: Double, visitedAt: Date)]) throws -> [UInt64] {
        let recordStartTime = ContinuousClock.now
        var newLeafCellIDs: [UInt64] = []
        var insertedRowCount = 0
        var updatedRowCount = 0
        var unchangedLocationCount = 0
        try db.write { [leafResolution = Self.leafResolution] db in
            for location in locations {
                let latLng = H3LatLng(
                    latitudeDegs: location.latitude,
                    longitudeDegs: location.longitude
                )
                let rowChanges = try Self.recordVisit(in: db, latLng: latLng, visitedAt: location.visitedAt, leafResolution: leafResolution)
                insertedRowCount += rowChanges.insertedRowCount
                updatedRowCount += rowChanges.updatedRowCount
                // The leaf is the first cell of the chain, and a known leaf has known parents:
                // so inserted rows mean that the leaf is new.
                if rowChanges.insertedRowCount > 0, let leafCell = try? latLng.cell(at: leafResolution) {
                    newLeafCellIDs.append(leafCell.id)
                }
                if rowChanges.insertedRowCount == 0 && rowChanges.updatedRowCount == 0 {
                    unchangedLocationCount += 1
                }
            }
        }
        print("recordVisits: locations=\(locations.count), inserted=\(insertedRowCount), updated=\(updatedRowCount), unchangedLocations=\(unchangedLocationCount), took \(recordStartTime.duration(to: .now))")
        return newLeafCellIDs
    }

    func generateTestVisits(centerLatitude: Double, centerLongitude: Double, latDelta: Double, lngDelta: Double, count: Int = 10_000) throws {
        var locations: [(latitude: Double, longitude: Double, visitedAt: Date)] = []
        let visitedAt = Date()
        for _ in 0..<count {
            let lat = centerLatitude + Double.random(in: -latDelta/2...latDelta/2)
            let lng = centerLongitude + Double.random(in: -lngDelta/2...lngDelta/2)
            locations.append((latitude: lat, longitude: lng, visitedAt: visitedAt))
        }
        try recordVisits(locations: locations)
    }

    /// Deletes all visited cells and all flags.
    func deleteAllCellsAndFlags() throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM visitedCell")
            try db.execute(sql: "DELETE FROM flag")
        }
    }

    /// Deletes all res-13 leaf descendants of the given cell index, then cleans up ancestors.
    func deleteLeavesInCell(h3Index: UInt64) throws {
        let cell = H3Cell(h3Index)
        guard let resolution = try? cell.resolution else { return }
        guard let leafResolution = H3Cell.Resolution(rawValue: Int32(Self.maxResolution)) else { return }

        if Int(resolution.rawValue) >= Self.maxResolution {
            // The selected cell is itself a leaf — delete it directly.
            try db.write { db in
                try Self.deleteLeaf(cell, in: db)
            }
            return
        }

        // For higher-level cells, enumerate only the *visited* leaf rows in the
        // DB, then filter to those that are actually descendants of `cell`.
        // This avoids materialising the (potentially millions of) H3 leaf
        // descendants when only a small fraction have been visited.
        let ancestorResolution = resolution

        try db.write { [leafResolution] db in
            let sql = "SELECT * FROM visitedCell WHERE (h3Index >> 52) & 0xF = ?"
            let leafRes = Int64(leafResolution.rawValue)
            let visitedLeaves = try VisitedCell.fetchAll(db, sql: sql, arguments: [leafRes])

            for row in visitedLeaves {
                let leafCell = H3Cell(row.h3Index)
                // Check if this leaf's ancestor at the target resolution matches.
                guard let ancestor = try? leafCell.parent(at: ancestorResolution),
                      ancestor.id == cell.id else { continue }
                try Self.deleteLeaf(leafCell, in: db)
            }
        }
    }

    /// Deletes all res-13 leaf cells within the visible region, then walks each
    /// leaf's parent chain: decrements visitedChildren/visitedLeaves and deletes
    /// the ancestor row as soon as visitedChildren reaches 0.
    func deleteVisible(in region: MKCoordinateRegion) throws {
        let lat  = region.center.latitude
        let lng  = region.center.longitude
        let dLat = region.span.latitudeDelta  / 2
        let dLng = region.span.longitudeDelta / 2

        // 1. Find all res-13 leaf cells in the visible area.
        let polygon = H3Polygon([
            H3LatLng(latitudeDegs: lat + dLat, longitudeDegs: lng - dLng),
            H3LatLng(latitudeDegs: lat + dLat, longitudeDegs: lng + dLng),
            H3LatLng(latitudeDegs: lat - dLat, longitudeDegs: lng + dLng),
            H3LatLng(latitudeDegs: lat - dLat, longitudeDegs: lng - dLng),
        ])
        guard let leafResolution = H3Cell.Resolution(rawValue: Int32(Self.maxResolution)),
              let leafCells = try? polygon.cells(at: leafResolution),
              !leafCells.isEmpty else { return }

        try db.write { db in
            for leafCell in leafCells {
                try Self.deleteLeaf(leafCell, in: db)
            }
        }
    }

    /// Deletes a single res-13 leaf row, then walks up the parent chain:
    /// decrements visitedChildren and visitedLeaves on each ancestor, deleting
    /// the ancestor row when its visitedChildren count reaches 0.
    private static func deleteLeaf(_ leafCell: H3Cell, in db: Database) throws {
        let leafKey = ["h3Index": Int64(bitPattern: leafCell.id)]

        // If this leaf isn't in the DB, nothing to do.
        guard try VisitedCell.fetchOne(db, key: leafKey) != nil else { return }
        try VisitedCell.deleteOne(db, key: leafKey)

        var childWasDeleted = true
        var cell: H3Cell? = try? leafCell.parent()

        while let current = cell {
            let key = ["h3Index": Int64(bitPattern: current.id)]
            guard var row = try VisitedCell.fetchOne(db, key: key) else { break }

            if childWasDeleted {
                row.visitedChildren -= 1
            }
            row.visitedLeaves -= 1

            if row.visitedChildren <= 0 {
                try VisitedCell.deleteOne(db, key: key)
                childWasDeleted = true
            } else {
                try row.update(db)
                childWasDeleted = false
            }

            cell = try? current.parent()
        }
    }

    /// Creates a temporary copy of the database suitable for sharing.
    func exportDatabase() throws -> URL {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("visited-export.sqlite")
        try? FileManager.default.removeItem(at: tempURL)
        _ = try db.backup(to: DatabaseQueue(path: tempURL.path))
        return tempURL
    }

    /// Replaces the current database contents with the contents of the imported file.
    func importDatabase(from sourceURL: URL) throws {
        print("importing db")
        // Copy the file into the app's temp sandbox first. SQLite's C-level file
        // operations cannot use a security-scoped URL directly, even after
        // startAccessingSecurityScopedResource() is called.
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("hexplorer-import-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try FileManager.default.copyItem(at: sourceURL, to: tempURL)

        let sourceDB = try DatabaseQueue(path: tempURL.path)
        try db.barrierWriteWithoutTransaction { db in
            try db.execute(sql: "DELETE FROM visitedCell")
            try db.execute(sql: "DELETE FROM flag")
        }
        try sourceDB.backup(to: db)
        print("import db done")
    }

    func visitedCells(among ids: Set<UInt64>) -> [UInt64: VisitedCell] {
        guard !ids.isEmpty else { return [:] }
        do {
            return try db.read { db in
                let placeholders = databaseQuestionMarks(count: ids.count)
                let sql = "SELECT * FROM visitedCell WHERE h3Index IN (\(placeholders))"
                let arguments = StatementArguments(ids.map { DatabaseValue(value: Int64(bitPattern: $0)) })
                let rows = try VisitedCell.fetchAll(db, sql: sql, arguments: arguments)
                return Dictionary(uniqueKeysWithValues: rows.map { ($0.h3Index, $0) })
            }
        } catch {
            print("CellStore query error: \(error)")
            return [:]
        }
    }

    /// Returns the `count` cells at the resolution that were last visited most recently. The list is in time order, oldest first.
    func cellsVisitedLast(atResolution resolution: Int, count: Int) -> [VisitedCell] {
        do {
            return try db.read { db in
                let sql = """
                    SELECT * FROM visitedCell
                    WHERE (h3Index >> 52) & 0xF = ?
                    ORDER BY lastVisitedAt DESC, h3Index DESC
                    LIMIT ?
                    """
                // The query gives the most recent cell first, so reverse it into time order.
                return try VisitedCell.fetchAll(db, sql: sql, arguments: [resolution, count]).reversed()
            }
        } catch {
            print("CellStore query error: \(error)")
            return []
        }
    }

    /// Returns the given cell, with at most `count` cells at the same resolution that were last visited
    /// just before it and at most `count` that were last visited just after it. The list is in time order, oldest first.
    /// Cells with the same `lastVisitedAt` are ordered by `h3Index`, so the order is always the same.
    func cellsVisitedAround(_ centerCell: VisitedCell, count: Int) -> [VisitedCell] {
        guard let resolution = try? H3Cell(centerCell.h3Index).resolution else { return [centerCell] }
        let resolutionNumber = Int64(resolution.rawValue)
        let centerH3Index = Int64(bitPattern: centerCell.h3Index)
        do {
            return try db.read { db in
                let beforeSQL = """
                    SELECT * FROM visitedCell
                    WHERE (h3Index >> 52) & 0xF = ?
                      AND (lastVisitedAt < ? OR (lastVisitedAt = ? AND h3Index < ?))
                    ORDER BY lastVisitedAt DESC, h3Index DESC
                    LIMIT ?
                    """
                let afterSQL = """
                    SELECT * FROM visitedCell
                    WHERE (h3Index >> 52) & 0xF = ?
                      AND (lastVisitedAt > ? OR (lastVisitedAt = ? AND h3Index > ?))
                    ORDER BY lastVisitedAt ASC, h3Index ASC
                    LIMIT ?
                    """
                let arguments: StatementArguments = [
                    resolutionNumber, centerCell.lastVisitedAt, centerCell.lastVisitedAt, centerH3Index, count,
                ]
                // The before query gives the nearest cell first, so reverse it into time order.
                let cellsBefore = try VisitedCell.fetchAll(db, sql: beforeSQL, arguments: arguments).reversed()
                let cellsAfter = try VisitedCell.fetchAll(db, sql: afterSQL, arguments: arguments)
                return cellsBefore + [centerCell] + cellsAfter
            }
        } catch {
            print("CellStore query error: \(error)")
            return [centerCell]
        }
    }

    // MARK: - Private

    /// Records one visit and returns how many rows of the parent chain it inserted and updated.
    nonisolated private static func recordVisit(
        in db: Database,
        latLng: H3LatLng,
        visitedAt: Date,
        leafResolution: H3Cell.Resolution
    ) throws -> (insertedRowCount: Int, updatedRowCount: Int) {
        var insertedRowCount = 0
        var updatedRowCount = 0
        guard let leafCell = try? latLng.cell(at: leafResolution) else { return (insertedRowCount, updatedRowCount) }

        // 1. Walk the parent chain to collect all cell IDs.
        var chain: [H3Cell] = []
        var cell: H3Cell? = leafCell
        while let current = cell {
            chain.append(current)
            cell = try? current.parent()
        }

        // 2. Single SELECT to fetch all existing rows.
        let ids = chain.map { Int64(bitPattern: $0.id) }
        let placeholders = databaseQuestionMarks(count: ids.count)
        let sql = "SELECT * FROM visitedCell WHERE h3Index IN (\(placeholders))"
        let rows = try VisitedCell.fetchAll(db, sql: sql, arguments: StatementArguments(ids))
        let existingMap = Dictionary(uniqueKeysWithValues: rows.map { ($0.h3Index, $0) })

        // 3. Walk the chain and upsert using in-memory lookup.
        var leafIsNew = false
        var childIsNew = false

        // The chain goes from the leaf up to res 0, so each cell is the parent of the cell before it.
        for current in chain {
            let isLeaf = current == leafCell
            if var existing = existingMap[current.id] {
                // The cell is known: update its row.

                // An import can give visits that are older than the stored visits,
                // so the visit can be before the first visit or after the last visit.
                let isBeforeFirstVisit = visitedAt < existing.firstVisitedAt
                // A visit counts as a new visit only when it is more than 5 minutes
                // after the last visit or more than 5 minutes before the first visit.
                let countVisit = visitedAt.timeIntervalSince(existing.lastVisitedAt) > 300
                    || existing.firstVisitedAt.timeIntervalSince(visitedAt) > 300
                // Nothing changes for this cell, so nothing changes for its parents:
                // a parent covers the visit times of its child. Stop here to save the writes.
                if !countVisit && !isBeforeFirstVisit && !childIsNew && !leafIsNew { return (insertedRowCount, updatedRowCount) }
                if countVisit { existing.visitCount += 1 }
                existing.firstVisitedAt = min(existing.firstVisitedAt, visitedAt)
                existing.lastVisitedAt = max(existing.lastVisitedAt, visitedAt)
                if isLeaf {
                    // A leaf has no children in the database. It counts as fully visited:
                    // 7 is the number of children of an H3 cell.
                    existing.visitedChildren = 7
                } else if childIsNew {
                    // The child below was inserted just now, so this cell has one more visited child.
                    existing.visitedChildren += 1
                }
                // A new leaf is one more visited leaf for each ancestor.
                if leafIsNew { existing.visitedLeaves += 1 }
                try existing.update(db)
                updatedRowCount += 1
                // This cell was known, so for its parent it is not a new child.
                childIsNew = false
            } else {
                // The cell is not known: insert a row. The first row inserted is the leaf,
                // and each parent above a new cell gets one visited child.
                try VisitedCell(
                    h3Index: current.id,
                    firstVisitedAt: visitedAt,
                    lastVisitedAt: visitedAt,
                    visitCount: 1,
                    visitedChildren: childIsNew ? 1 : 0,
                    visitedLeaves: leafIsNew ? 1 : 0
                ).insert(db)
                insertedRowCount += 1
                // This cell is new, so its parent has one more visited child.
                childIsNew = true
                // Only the leaf makes leafIsNew true, so each ancestor adds 1 to visitedLeaves.
                if isLeaf { leafIsNew = true }
            }
        }
        return (insertedRowCount, updatedRowCount)
    }
}
