import Foundation
import GRDB
import OSLog
import SwiftyH3

/// Debug messages about the database writes. They show in the Xcode console and in Console.app.
nonisolated private let cellStoreLogger = Logger(subsystem: "hexplorer", category: "CellStore")

struct VisitedCell: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "visitedCell"

    var h3Index: UInt64
    var firstVisitedAt: Date
    var lastVisitedAt: Date
    var visitCount: Int
    var visitedChildren: Int
    var visitedLeaves: Int

    // The visit times are stored as whole seconds since 1970 (an INTEGER), not as the GRDB default
    // text "yyyy-MM-dd HH:mm:ss.SSS": the table and its index are less than half the size.
    // Raw SQL does not use these strategies, so a raw query must bind `CellStore.unixSeconds(of:)`.
    nonisolated static func databaseDateEncodingStrategy(for column: String) -> DatabaseDateEncodingStrategy {
        .secondsSince1970
    }

    nonisolated static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy {
        .timeIntervalSince1970
    }
}

extension H3Cell.Resolution {
    /// The number of resolution steps from this resolution down to the leaf resolution:
    /// 0 for a leaf cell. A cell has 7^steps leaf cells.
    var stepsToLeafResolution: Int {
        Int(CellStore.leafResolution.rawValue - rawValue)
    }
}

/// One location to record as a visit: from the GPS while tracking, or from a Google Timeline export.
/// `visitedAt` is the time of the location, not the time of the write.
nonisolated struct LocationVisit: Sendable {
    let latitude: Double
    let longitude: Double
    let visitedAt: Date
}

/// The reason that a file cannot be imported as a Hexplorer database.
enum DatabaseImportError: LocalizedError {
    case missingTable(String)
    case missingColumn(table: String, column: String)
    case madeByNewerAppVersion

    var errorDescription: String? {
        switch self {
        case .missingTable(let tableName):
            "The file is not a Hexplorer database: the table \"\(tableName)\" is missing."
        case .missingColumn(let tableName, let columnName):
            "The file is not a Hexplorer database: the column \"\(columnName)\" of the table \"\(tableName)\" is missing."
        case .madeByNewerAppVersion:
            "The file comes from a newer version of Hexplorer. Update the app, then import the file again."
        }
    }
}

final class CellStore {
    static let shared = CellStore()

    /// The resolution of the leaf cells: each visit records the leaf cell of the location and its parents.
    /// It is also the finest resolution that the map and the cell panel show.
    nonisolated static let leafResolution: H3Cell.Resolution = .res13

    /// The SQL expression that gives the resolution of a cell: bits 52–55 of its H3 index.
    /// The index `visitedCell_resolution_lastVisitedAt` uses this expression, and SQLite uses
    /// that index only for queries with the same expression text. So all queries must use this constant.
    nonisolated private static let resolutionSQL = "((h3Index >> 52) & 15)"

    nonisolated let databasePool: DatabasePool

    let databaseURL: URL = FileManager.default
        .urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("visited.sqlite")

    private init() {
        do {
            databasePool = try DatabasePool(path: databaseURL.path)
            try Self.migrator.migrate(databasePool)
        } catch {
            fatalError("Failed to initialize CellStore: \(error)")
        }
    }

    // MARK: - Schema upgrades

    /// All schema changes, in order. The app database runs them at launch, and the copy of an
    /// imported file runs them before its rows are copied, so a file from an older version
    /// gets the same upgrade. GRDB stores the done migrations in the table `grdb_migrations`
    /// of each file and runs only the missing ones.
    ///
    /// Never change a migration that was released: add a new one at the end.
    nonisolated private static let migrator: DatabaseMigrator = {
        var migrator = DatabaseMigrator()

        // The tables of the first version. Databases from before the migrator already have them,
        // so `ifNotExists` makes this a no-op for them. The visit times are DATETIME columns:
        // that name is only a hint for SQLite, so they can hold the integers of the next migration.
        migrator.registerMigration("createTables") { db in
            try db.create(table: "visitedCell", ifNotExists: true) { visitedCellTable in
                visitedCellTable.primaryKey("h3Index", .integer)
                visitedCellTable.column("firstVisitedAt", .datetime).notNull()
                visitedCellTable.column("lastVisitedAt", .datetime).notNull()
                visitedCellTable.column("visitCount", .integer).notNull().defaults(to: 1)
                visitedCellTable.column("visitedChildren", .integer).notNull().defaults(to: 0)
                visitedCellTable.column("visitedLeaves", .integer).notNull().defaults(to: 0)
            }
            try db.create(table: "flag", ifNotExists: true) { flagTable in
                flagTable.column("id", .text).primaryKey()
                flagTable.column("latitude", .double).notNull()
                flagTable.column("longitude", .double).notNull()
                flagTable.column("label", .text).notNull().defaults(to: "")
                flagTable.column("color", .text).notNull().defaults(to: "red")
                flagTable.column("priority", .text).notNull().defaults(to: "high")
            }
        }

        // Converts the visit times from the GRDB text "yyyy-MM-dd HH:mm:ss.SSS" (UTC) to whole
        // seconds since 1970. Only text values are converted: `strftime` reads a number as a
        // Julian day, so it must not get a value that is already converted.
        migrator.registerMigration("storeVisitTimesAsUnixSeconds") { db in
            // A development build made this index on the text values. Without it, the update does not
            // also rewrite the index; the next migration makes the index again.
            try db.execute(sql: "DROP INDEX IF EXISTS visitedCell_resolution_lastVisitedAt")
            try db.execute(sql: """
                UPDATE visitedCell SET
                    firstVisitedAt = CASE WHEN typeof(firstVisitedAt) = 'text'
                        THEN CAST(strftime('%s', firstVisitedAt) AS INTEGER) ELSE firstVisitedAt END,
                    lastVisitedAt = CASE WHEN typeof(lastVisitedAt) = 'text'
                        THEN CAST(strftime('%s', lastVisitedAt) AS INTEGER) ELSE lastVisitedAt END
                WHERE typeof(firstVisitedAt) = 'text' OR typeof(lastVisitedAt) = 'text'
                """)
        }

        // For the queries on the cells of one resolution in visit order (the trail and the
        // flash pattern of the selected cell). Without it, each query reads the full table.
        // The index rows end with the rowid, which is h3Index, so the order by
        // `lastVisitedAt, h3Index` comes directly from the index.
        migrator.registerMigration("createResolutionLastVisitedAtIndex") { db in
            try db.execute(sql: """
                CREATE INDEX visitedCell_resolution_lastVisitedAt
                ON visitedCell(\(resolutionSQL), lastVisitedAt)
                """)
        }

        return migrator
    }()

    /// The value that the database stores for a visit time. It is the same as the encoding strategy
    /// of `VisitedCell`, for raw SQL that compares with the stored visit times.
    nonisolated private static func unixSeconds(of date: Date) -> Int64 {
        Int64(floor(date.timeIntervalSince1970))
    }

    // MARK: - Public API


    /// Records the visits and returns the res-13 leaf cells that were not visited before.
    /// Nonisolated, so a large import can run off the main thread.
    @discardableResult
    nonisolated func recordVisits(_ visits: [LocationVisit]) throws -> [UInt64] {
        let recordStartTime = ContinuousClock.now
        var newLeafCellIDs: [UInt64] = []
        var insertedRowCount = 0
        var updatedRowCount = 0
        var unchangedLocationCount = 0
        try databasePool.write { [leafResolution = Self.leafResolution] db in
            for visit in visits {
                let latLng = H3LatLng(
                    latitudeDegs: visit.latitude,
                    longitudeDegs: visit.longitude
                )
                // Whole seconds, the same as the stored times. Otherwise a fix in the same second as
                // the stored last visit is "after" it, and writes the full parent chain for nothing.
                let visitedAt = Date(timeIntervalSince1970: TimeInterval(Self.unixSeconds(of: visit.visitedAt)))
                let rowChanges = try Self.recordVisit(in: db, latLng: latLng, visitedAt: visitedAt, leafResolution: leafResolution)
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
        cellStoreLogger.debug("recordVisits: locations=\(visits.count), inserted=\(insertedRowCount), updated=\(updatedRowCount), unchangedLocations=\(unchangedLocationCount), took \(recordStartTime.duration(to: .now))")
        return newLeafCellIDs
    }

    /// Deletes all visited cells and all flags.
    func deleteAllCellsAndFlags() throws {
        try databasePool.write { db in
            try db.execute(sql: "DELETE FROM visitedCell")
            try db.execute(sql: "DELETE FROM flag")
        }
    }

    /// Deletes all res-13 leaf descendants of the given cell index, then cleans up ancestors.
    func deleteLeavesInCell(h3Index: UInt64) throws {
        let cell = H3Cell(h3Index)
        // The leaf descendants of a cell have one continuous range of H3 indexes: the same
        // resolution, base cell and digits of the cell, and any digits below it. The first child
        // has the lowest index of the range and the last child the highest. `children(at:)` does not
        // make all children, so this does not make the (possibly millions of) leaf descendants.
        let leafIDRange: ClosedRange<UInt64>
        if try cell.resolution == Self.leafResolution {
            // `children(at:)` throws for the resolution of the cell itself: it needs a finer one.
            // A leaf cell is the only leaf in its range.
            leafIDRange = cell.id...cell.id
        } else {
            let leafDescendants = try cell.children(at: Self.leafResolution)
            // A valid cell above the leaf resolution always has leaf descendants.
            guard let firstLeafDescendant = leafDescendants.first,
                  let lastLeafDescendant = leafDescendants.last else { return }
            leafIDRange = firstLeafDescendant.id...lastLeafDescendant.id
        }

        try databasePool.write { db in
            // H3 indexes have the highest bit 0, so their Int64 values have the same order.
            let visitedLeafIDs = try UInt64.fetchAll(
                db,
                sql: "SELECT h3Index FROM visitedCell WHERE h3Index BETWEEN ? AND ?",
                arguments: [Int64(bitPattern: leafIDRange.lowerBound), Int64(bitPattern: leafIDRange.upperBound)]
            )
            for visitedLeafID in visitedLeafIDs {
                try Self.deleteLeaf(H3Cell(visitedLeafID), in: db)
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
        var nextAncestor: H3Cell? = try? leafCell.parent()

        while let ancestor = nextAncestor {
            let ancestorKey = ["h3Index": Int64(bitPattern: ancestor.id)]
            guard var ancestorRow = try VisitedCell.fetchOne(db, key: ancestorKey) else { break }

            if childWasDeleted {
                ancestorRow.visitedChildren -= 1
            }
            ancestorRow.visitedLeaves -= 1

            if ancestorRow.visitedChildren <= 0 {
                try VisitedCell.deleteOne(db, key: ancestorKey)
                childWasDeleted = true
            } else {
                try ancestorRow.update(db)
                childWasDeleted = false
            }

            nextAncestor = try? ancestor.parent()
        }
    }

    /// Creates a temporary copy of the database suitable for sharing.
    func exportDatabase() throws -> URL {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("hexplorer.sqlite")
        try? FileManager.default.removeItem(at: tempURL)
        _ = try databasePool.backup(to: DatabaseQueue(path: tempURL.path))
        return tempURL
    }

    /// Replaces all visited cells and flags with the rows of the imported file.
    /// The file must have the `visitedCell` and `flag` tables. A file from an older app version first
    /// gets the same migrations as the app database at launch (see `migrator`); after that, it must
    /// have all the columns of this app.
    /// The rows are copied in one transaction: if the file is not valid, the current data stays.
    /// Returns the number of res-13 leaf cells in the imported database.
    /// Nonisolated, so a large import can run off the main thread.
    @discardableResult
    nonisolated func importDatabase(from sourceURL: URL) throws -> Int {
        // Copy the file into the app's temp sandbox first. SQLite's C-level file
        // operations cannot use a security-scoped URL directly, even after
        // startAccessingSecurityScopedResource() is called.
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("hexplorer-import-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try FileManager.default.copyItem(at: sourceURL, to: tempURL)
        try Self.upgradeImportedFile(at: tempURL)

        // ATTACH is not possible inside a transaction.
        try databasePool.barrierWriteWithoutTransaction { db in
            try db.execute(sql: "ATTACH DATABASE ? AS importSource", arguments: [tempURL.path])
            defer { try? db.execute(sql: "DETACH DATABASE importSource") }

            // Check the source before anything is deleted. This also fails for a file that is not SQLite.
            let importedTableNames = ["visitedCell", "flag"]
            for tableName in importedTableNames {
                try Self.checkImportSourceHasColumns(ofTable: tableName, db: db)
            }

            try db.inTransaction {
                for tableName in importedTableNames {
                    try Self.replaceRows(ofTable: tableName, db: db)
                }
                return .commit
            }
        }
        return try databasePool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM visitedCell WHERE \(Self.resolutionSQL) = ?",
                             arguments: [Self.leafResolution.rawValue]) ?? 0
        }
    }

    /// Runs the migrations of the app database on the copy of an imported file.
    /// It first checks that the file is a Hexplorer database. Otherwise the first migration would
    /// make empty tables in any SQLite file, and the import would then delete all data.
    nonisolated private static func upgradeImportedFile(at importFileURL: URL) throws {
        let importQueue = try DatabaseQueue(path: importFileURL.path)
        defer { try? importQueue.close() }
        // This read also fails for a file that is not SQLite.
        try importQueue.read { db in
            for tableName in ["visitedCell", "flag"] {
                guard try db.tableExists(tableName) else { throw DatabaseImportError.missingTable(tableName) }
            }
            // The newer version can have changed the schema in a way that this version does not know.
            if try migrator.hasBeenSuperseded(db) { throw DatabaseImportError.madeByNewerAppVersion }
        }
        try migrator.migrate(importQueue)
    }

    /// Returns the column names of a table in an attached schema, or an empty set when the table does not exist.
    nonisolated private static func columnNames(ofTable tableName: String, inSchema schemaName: String, db: Database) throws -> Set<String> {
        let columnRows = try Row.fetchAll(db, sql: "PRAGMA \(schemaName).table_info(\(tableName.quotedDatabaseIdentifier))")
        return Set(columnRows.map { $0["name"] as String })
    }

    /// Throws when the table in the attached `importSource` schema is missing or lacks a column of the main schema.
    nonisolated private static func checkImportSourceHasColumns(ofTable tableName: String, db: Database) throws {
        let sourceColumns = try columnNames(ofTable: tableName, inSchema: "importSource", db: db)
        guard !sourceColumns.isEmpty else { throw DatabaseImportError.missingTable(tableName) }
        let destinationColumns = try columnNames(ofTable: tableName, inSchema: "main", db: db)
        if let missingColumn = destinationColumns.subtracting(sourceColumns).sorted().first {
            throw DatabaseImportError.missingColumn(table: tableName, column: missingColumn)
        }
    }

    /// Deletes all rows of a table in the main schema, then copies all rows of the same table
    /// from the attached `importSource` schema. Only the columns of the main schema are copied.
    nonisolated private static func replaceRows(ofTable tableName: String, db: Database) throws {
        let destinationColumnList = try columnNames(ofTable: tableName, inSchema: "main", db: db)
            .map(\.quotedDatabaseIdentifier)
            .joined(separator: ", ")
        let quotedTableName = tableName.quotedDatabaseIdentifier
        try db.execute(sql: "DELETE FROM main.\(quotedTableName)")
        try db.execute(sql: """
            INSERT INTO main.\(quotedTableName) (\(destinationColumnList))
            SELECT \(destinationColumnList) FROM importSource.\(quotedTableName)
            """)
    }

    func visitedCells(among ids: Set<UInt64>) -> [UInt64: VisitedCell] {
        guard !ids.isEmpty else { return [:] }
        do {
            return try databasePool.read { db in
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

    /// Returns the number of visited res-13 leaf cells. Each res-0 row has the number of visited
    /// leaves below it, so the query adds at most 122 rows and does not count the leaf rows.
    func visitedLeafCellCount() -> Int {
        do {
            return try databasePool.read { db in
                try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(visitedLeaves), 0) FROM visitedCell WHERE \(Self.resolutionSQL) = 0") ?? 0
            }
        } catch {
            print("CellStore query error: \(error)")
            return 0
        }
    }

    /// Returns the stored row of one cell, or nil when the cell is not visited.
    func visitedCell(h3Index: UInt64) -> VisitedCell? {
        visitedCells(among: [h3Index])[h3Index]
    }

    /// Returns the `count` cells at the resolution that were last visited most recently. The list is in time order, oldest first.
    func cellsVisitedLast(atResolution resolution: H3Cell.Resolution, count: Int) -> [VisitedCell] {
        do {
            return try databasePool.read { db in
                let sql = """
                    SELECT * FROM visitedCell
                    WHERE \(Self.resolutionSQL) = ?
                    ORDER BY lastVisitedAt DESC, h3Index DESC
                    LIMIT ?
                    """
                // The query gives the most recent cell first, so reverse it into time order.
                return try VisitedCell.fetchAll(db, sql: sql, arguments: [resolution.rawValue, count]).reversed()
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
            return try databasePool.read { db in
                // A row-value comparison, so SQLite can use the index for the range.
                let beforeSQL = """
                    SELECT * FROM visitedCell
                    WHERE \(Self.resolutionSQL) = ?
                      AND (lastVisitedAt, h3Index) < (?, ?)
                    ORDER BY lastVisitedAt DESC, h3Index DESC
                    LIMIT ?
                    """
                let afterSQL = """
                    SELECT * FROM visitedCell
                    WHERE \(Self.resolutionSQL) = ?
                      AND (lastVisitedAt, h3Index) > (?, ?)
                    ORDER BY lastVisitedAt ASC, h3Index ASC
                    LIMIT ?
                    """
                let arguments: StatementArguments = [
                    resolutionNumber, Self.unixSeconds(of: centerCell.lastVisitedAt), centerH3Index, count,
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
        var parentChain: [H3Cell] = []
        var nextChainCell: H3Cell? = leafCell
        while let chainCell = nextChainCell {
            parentChain.append(chainCell)
            nextChainCell = try? chainCell.parent()
        }

        // 2. Single SELECT to fetch all stored rows of the chain.
        let chainH3Indexes = parentChain.map { Int64(bitPattern: $0.id) }
        let placeholders = databaseQuestionMarks(count: chainH3Indexes.count)
        let sql = "SELECT * FROM visitedCell WHERE h3Index IN (\(placeholders))"
        let storedRows = try VisitedCell.fetchAll(db, sql: sql, arguments: StatementArguments(chainH3Indexes))
        let storedRowsByH3Index = Dictionary(uniqueKeysWithValues: storedRows.map { ($0.h3Index, $0) })

        // 3. Walk the chain and upsert using in-memory lookup.
        var leafIsNew = false
        var childIsNew = false

        // The chain goes from the leaf up to res 0, so each cell is the parent of the cell before it.
        for chainCell in parentChain {
            let isLeaf = chainCell == leafCell
            if var storedRow = storedRowsByH3Index[chainCell.id] {
                // The cell is known: update its row.

                // An import can give visits that are older than the stored visits,
                // so the visit can be before the first visit or after the last visit.
                let isBeforeFirstVisit = visitedAt < storedRow.firstVisitedAt
                let isAfterLastVisit = visitedAt > storedRow.lastVisitedAt
                // The visit times always change, but a visit counts as a new visit only when it is
                // more than 5 minutes after the last visit or more than 5 minutes before the first visit.
                let countsAsNewVisit = visitedAt.timeIntervalSince(storedRow.lastVisitedAt) > 300
                    || storedRow.firstVisitedAt.timeIntervalSince(visitedAt) > 300
                // Nothing changes for this cell, so nothing changes for its parents:
                // a parent covers the visit times of its child. Stop here to save the writes.
                if !isBeforeFirstVisit && !isAfterLastVisit && !childIsNew && !leafIsNew {
                    return (insertedRowCount, updatedRowCount)
                }
                if countsAsNewVisit { storedRow.visitCount += 1 }
                storedRow.firstVisitedAt = min(storedRow.firstVisitedAt, visitedAt)
                storedRow.lastVisitedAt = max(storedRow.lastVisitedAt, visitedAt)
                if isLeaf {
                    // A leaf has no children in the database. It counts as fully visited:
                    // 7 is the number of children of an H3 cell.
                    storedRow.visitedChildren = 7
                } else if childIsNew {
                    // The child below was inserted just now, so this cell has one more visited child.
                    storedRow.visitedChildren += 1
                }
                // A new leaf is one more visited leaf for each ancestor.
                if leafIsNew { storedRow.visitedLeaves += 1 }
                try storedRow.update(db)
                updatedRowCount += 1
                // This cell was known, so for its parent it is not a new child.
                childIsNew = false
            } else {
                // The cell is not known: insert a row. The first row inserted is the leaf,
                // and each parent above a new cell gets one visited child.
                try VisitedCell(
                    h3Index: chainCell.id,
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
