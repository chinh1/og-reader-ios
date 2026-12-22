import Foundation
import Observation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

@Observable
final class AppDatabase {
    static let shared = AppDatabase()

    private(set) var books: [BookEntity] = []
    private(set) var highlights: [HighlightEntity] = []
    private(set) var bookmarks: [BookmarkEntity] = []
    private(set) var readingTimes: [ReadingTimeEntity] = []
    private(set) var collections: [CollectionEntity] = []
    private(set) var bookCollections: [BookCollectionEntity] = []
    private(set) var removedBooks: [RemovedBookEntity] = []
    private(set) var reviews: [ReviewEntity] = []
    private(set) var audioMarks: [AudioMarkEntity] = []
    private(set) var pronEntries: [PronEntity] = []

    private let queue = DispatchQueue(label: "com.oasisreader.db", qos: .userInitiated)
    private var db: OpaquePointer?

    var dbURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("db", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("oasis.db")
    }

    private init() {
        open()
        reloadAllSync()
    }

    func open() {
        queue.sync {
            if db != nil { return }
            var handle: OpaquePointer?
            if sqlite3_open(dbURL.path, &handle) == SQLITE_OK, let handle {
                db = handle
                exec(handle, "PRAGMA journal_mode=WAL;")
                createSchema(handle)
            }
        }
    }

    func closeAndReopen() {
        queue.sync {
            if let handle = db {
                sqlite3_close(handle)
                db = nil
            }
        }
        open()
        reloadAllSync()
    }

    func checkpointWAL() {
        queue.sync {
            guard let db else { return }
            exec(db, "PRAGMA wal_checkpoint(TRUNCATE);")
        }
    }

    private func createSchema(_ db: OpaquePointer) {
        let statements = [
            """
            CREATE TABLE IF NOT EXISTS books (
                id TEXT NOT NULL PRIMARY KEY,
                title TEXT NOT NULL,
                author TEXT,
                language TEXT,
                identifier TEXT,
                addedAt INTEGER NOT NULL,
                lastReadAt INTEGER,
                finishedAt INTEGER,
                spineIndex INTEGER NOT NULL DEFAULT 0,
                chapterFraction REAL NOT NULL DEFAULT 0,
                progress REAL NOT NULL DEFAULT 0,
                sourceUrl TEXT,
                opdsId TEXT,
                fileBytes INTEGER NOT NULL DEFAULT 0,
                hasCover INTEGER NOT NULL DEFAULT 0,
                format TEXT NOT NULL DEFAULT 'epub',
                pinned INTEGER NOT NULL DEFAULT 1,
                kosyncDoc TEXT,
                origin TEXT
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS highlights (
                id TEXT NOT NULL PRIMARY KEY,
                bookId TEXT NOT NULL,
                spineIndex INTEGER NOT NULL,
                text TEXT NOT NULL,
                color TEXT NOT NULL,
                anchor TEXT,
                note TEXT,
                createdAt INTEGER NOT NULL
            );
            """,
            "CREATE INDEX IF NOT EXISTS index_highlights_bookId ON highlights (bookId);",
            """
            CREATE TABLE IF NOT EXISTS bookmarks (
                id TEXT NOT NULL PRIMARY KEY,
                bookId TEXT NOT NULL,
                spineIndex INTEGER NOT NULL,
                fraction REAL NOT NULL,
                snippet TEXT NOT NULL,
                createdAt INTEGER NOT NULL
            );
            """,
            "CREATE INDEX IF NOT EXISTS index_bookmarks_bookId ON bookmarks (bookId);",
            """
            CREATE TABLE IF NOT EXISTS reading_time (
                day TEXT NOT NULL,
                bookId TEXT NOT NULL,
                seconds INTEGER NOT NULL,
                PRIMARY KEY (day, bookId)
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS removed_books (
                id TEXT NOT NULL PRIMARY KEY,
                title TEXT NOT NULL,
                author TEXT,
                format TEXT NOT NULL,
                chapters TEXT NOT NULL,
                opdsId TEXT,
                sourceUrl TEXT,
                identifier TEXT,
                removedAt INTEGER NOT NULL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS reviews (
                bookId TEXT NOT NULL PRIMARY KEY,
                text TEXT NOT NULL,
                rating INTEGER NOT NULL,
                createdAt INTEGER NOT NULL,
                updatedAt INTEGER NOT NULL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS pron_dict (
                word TEXT NOT NULL PRIMARY KEY,
                reading TEXT NOT NULL,
                updatedAt INTEGER NOT NULL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS audio_marks (
                id TEXT NOT NULL PRIMARY KEY,
                bookId TEXT NOT NULL,
                track INTEGER NOT NULL,
                startSec REAL NOT NULL,
                lengthSec REAL NOT NULL,
                trackTitle TEXT NOT NULL,
                note TEXT,
                text TEXT,
                createdAt INTEGER NOT NULL
            );
            """,
            "CREATE INDEX IF NOT EXISTS index_audio_marks_bookId ON audio_marks (bookId);",
            """
            CREATE TABLE IF NOT EXISTS collections (
                id TEXT NOT NULL PRIMARY KEY,
                name TEXT NOT NULL,
                createdAt INTEGER NOT NULL,
                sort INTEGER NOT NULL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS book_collections (
                collectionId TEXT NOT NULL,
                bookId TEXT NOT NULL,
                addedAt INTEGER NOT NULL,
                PRIMARY KEY (collectionId, bookId)
            );
            """,
            "CREATE INDEX IF NOT EXISTS index_book_collections_bookId ON book_collections (bookId);",
            "PRAGMA user_version = 10;"
        ]
        for sql in statements {
            exec(db, sql)
        }
    }

    private func exec(_ db: OpaquePointer, _ sql: String) {
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    func reloadAllSync() {
        var bList: [BookEntity] = []
        var hList: [HighlightEntity] = []
        var bmList: [BookmarkEntity] = []
        var rtList: [ReadingTimeEntity] = []
        var colList: [CollectionEntity] = []
        var bcList: [BookCollectionEntity] = []
        var rbList: [RemovedBookEntity] = []
        var rvList: [ReviewEntity] = []
        var amList: [AudioMarkEntity] = []
        var prList: [PronEntity] = []

        queue.sync {
            guard let db else { return }
            bList = queryBooks(db)
            hList = queryHighlights(db)
            bmList = queryBookmarks(db)
            rtList = queryReadingTime(db)
            colList = queryCollections(db)
            bcList = queryBookCollections(db)
            rbList = queryRemovedBooks(db)
            rvList = queryReviews(db)
            amList = queryAudioMarks(db)
            prList = queryPron(db)
        }

        let apply = {
            self.books = bList
            self.highlights = hList
            self.bookmarks = bmList
            self.readingTimes = rtList
            self.collections = colList
            self.bookCollections = bcList
            self.removedBooks = rbList
            self.reviews = rvList
            self.audioMarks = amList
            self.pronEntries = prList
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    private func publishChanges() {
        reloadAllSync()
    }

    private func reloadBooks() {
        var list: [BookEntity] = []
        queue.sync {
            guard let db else { return }
            list = queryBooks(db)
        }
        if Thread.isMainThread { books = list }
        else { DispatchQueue.main.async { self.books = list } }
    }

    private func reloadHighlights() {
        var list: [HighlightEntity] = []
        queue.sync {
            guard let db else { return }
            list = queryHighlights(db)
        }
        if Thread.isMainThread { highlights = list }
        else { DispatchQueue.main.async { self.highlights = list } }
    }

    private func reloadBookmarks() {
        var list: [BookmarkEntity] = []
        queue.sync {
            guard let db else { return }
            list = queryBookmarks(db)
        }
        if Thread.isMainThread { bookmarks = list }
        else { DispatchQueue.main.async { self.bookmarks = list } }
    }

    private func reloadReadingTimes() {
        var list: [ReadingTimeEntity] = []
        queue.sync {
            guard let db else { return }
            list = queryReadingTime(db)
        }
        if Thread.isMainThread { readingTimes = list }
        else { DispatchQueue.main.async { self.readingTimes = list } }
    }

    private func reloadCollections() {
        var cols: [CollectionEntity] = []
        var links: [BookCollectionEntity] = []
        queue.sync {
            guard let db else { return }
            cols = queryCollections(db)
            links = queryBookCollections(db)
        }
        let apply = {
            self.collections = cols
            self.bookCollections = links
        }
        if Thread.isMainThread { apply() }
        else { DispatchQueue.main.async(execute: apply) }
    }

    private func reloadRemovedBooks() {
        var list: [RemovedBookEntity] = []
        queue.sync {
            guard let db else { return }
            list = queryRemovedBooks(db)
        }
        if Thread.isMainThread { removedBooks = list }
        else { DispatchQueue.main.async { self.removedBooks = list } }
    }

    private func reloadReviews() {
        var list: [ReviewEntity] = []
        queue.sync {
            guard let db else { return }
            list = queryReviews(db)
        }
        if Thread.isMainThread { reviews = list }
        else { DispatchQueue.main.async { self.reviews = list } }
    }

    private func reloadAudioMarks() {
        var list: [AudioMarkEntity] = []
        queue.sync {
            guard let db else { return }
            list = queryAudioMarks(db)
        }
        if Thread.isMainThread { audioMarks = list }
        else { DispatchQueue.main.async { self.audioMarks = list } }
    }

    private func reloadPron() {
        var list: [PronEntity] = []
        queue.sync {
            guard let db else { return }
            list = queryPron(db)
        }
        if Thread.isMainThread { pronEntries = list }
        else { DispatchQueue.main.async { self.pronEntries = list } }
    }

    // MARK: - Books CRUD

    func getBook(_ id: String) -> BookEntity? {
        books.first { $0.id == id }
    }

    func findBookBySource(opdsId: String?, sourceUrl: String?) -> BookEntity? {
        books.first { b in
            (opdsId != nil && b.opdsId == opdsId) || (sourceUrl != nil && b.sourceUrl == sourceUrl)
        }
    }

    func upsertBook(_ b: BookEntity) {
        queue.sync {
            guard let db else { return }
            let sql = """
            INSERT OR REPLACE INTO books
            (id, title, author, language, identifier, addedAt, lastReadAt, finishedAt, spineIndex, chapterFraction, progress, sourceUrl, opdsId, fileBytes, hasCover, format, pinned, kosyncDoc, origin)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?);
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, b.id)
                bindText(stmt, 2, b.title)
                bindOptText(stmt, 3, b.author)
                bindOptText(stmt, 4, b.language)
                bindOptText(stmt, 5, b.identifier)
                sqlite3_bind_int64(stmt, 6, b.addedAt)
                bindOptInt64(stmt, 7, b.lastReadAt)
                bindOptInt64(stmt, 8, b.finishedAt)
                sqlite3_bind_int(stmt, 9, Int32(b.spineIndex))
                sqlite3_bind_double(stmt, 10, Double(b.chapterFraction))
                sqlite3_bind_double(stmt, 11, Double(b.progress))
                bindOptText(stmt, 12, b.sourceUrl)
                bindOptText(stmt, 13, b.opdsId)
                sqlite3_bind_int64(stmt, 14, b.fileBytes)
                sqlite3_bind_int(stmt, 15, b.hasCover ? 1 : 0)
                bindText(stmt, 16, b.format)
                sqlite3_bind_int(stmt, 17, b.pinned ? 1 : 0)
                bindOptText(stmt, 18, b.kosyncDoc)
                bindOptText(stmt, 19, b.origin)
                sqlite3_step(stmt)
            }
        }
        reloadBooks()
    }

    func savePosition(bookId: String, spineIndex: Int, fraction: Float, progress: Float, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        queue.sync {
            guard let db else { return }
            let sql = "UPDATE books SET spineIndex = ?, chapterFraction = ?, progress = ?, lastReadAt = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int(stmt, 1, Int32(spineIndex))
                sqlite3_bind_double(stmt, 2, Double(fraction))
                sqlite3_bind_double(stmt, 3, Double(progress))
                sqlite3_bind_int64(stmt, 4, now)
                bindText(stmt, 5, bookId)
                sqlite3_step(stmt)
            }
        }
        reloadBooks()
    }

    func setPinned(bookId: String, pinned: Bool) {
        queue.sync {
            guard let db else { return }
            let sql = "UPDATE books SET pinned = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int(stmt, 1, pinned ? 1 : 0)
                bindText(stmt, 2, bookId)
                sqlite3_step(stmt)
            }
        }
        reloadBooks()
    }

    func setFinished(bookId: String, finishedAt: Int64?) {
        queue.sync {
            guard let db else { return }
            let sql = "UPDATE books SET finishedAt = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindOptInt64(stmt, 1, finishedAt)
                bindText(stmt, 2, bookId)
                sqlite3_step(stmt)
            }
        }
        reloadBooks()
    }

    func renameBook(bookId: String, title: String) {
        queue.sync {
            guard let db else { return }
            let sql = "UPDATE books SET title = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, title)
                bindText(stmt, 2, bookId)
                sqlite3_step(stmt)
            }
        }
        reloadBooks()
    }

    func setKosyncDoc(bookId: String, doc: String?) {
        queue.sync {
            guard let db else { return }
            let sql = "UPDATE books SET kosyncDoc = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindOptText(stmt, 1, doc)
                bindText(stmt, 2, bookId)
                sqlite3_step(stmt)
            }
        }
        reloadBooks()
    }

    func deleteBook(id: String) {
        queue.sync {
            guard let db else { return }
            for sql in [
                "DELETE FROM books WHERE id = ?;",
                "DELETE FROM book_collections WHERE bookId = ?;"
            ] {
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                    defer { sqlite3_finalize(stmt) }
                    bindText(stmt, 1, id)
                    sqlite3_step(stmt)
                }
            }
        }
        reloadBooks(); reloadCollections()
    }

    // MARK: - Highlights & Bookmarks

    func highlights(for bookId: String, spineIndex: Int? = nil) -> [HighlightEntity] {
        highlights.filter { $0.bookId == bookId && (spineIndex == nil || $0.spineIndex == spineIndex) }
    }

    func upsertHighlight(_ h: HighlightEntity) {
        queue.sync {
            guard let db else { return }
            let sql = "INSERT OR REPLACE INTO highlights (id, bookId, spineIndex, text, color, anchor, note, createdAt) VALUES (?,?,?,?,?,?,?,?);"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, h.id)
                bindText(stmt, 2, h.bookId)
                sqlite3_bind_int(stmt, 3, Int32(h.spineIndex))
                bindText(stmt, 4, h.text)
                bindText(stmt, 5, h.color)
                bindOptText(stmt, 6, h.anchor)
                bindOptText(stmt, 7, h.note)
                sqlite3_bind_int64(stmt, 8, h.createdAt)
                sqlite3_step(stmt)
            }
        }
        reloadHighlights()
    }

    func deleteHighlight(id: String) {
        queue.sync {
            guard let db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM highlights WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, id)
                sqlite3_step(stmt)
            }
        }
        reloadHighlights()
    }

    func deleteHighlights(for bookId: String) {
        queue.sync {
            guard let db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM highlights WHERE bookId = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, bookId)
                sqlite3_step(stmt)
            }
        }
        reloadHighlights()
    }

    func moveHighlights(from: String, to: String) {
        queue.sync {
            guard let db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "UPDATE highlights SET bookId = ? WHERE bookId = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, to)
                bindText(stmt, 2, from)
                sqlite3_step(stmt)
            }
        }
        reloadHighlights()
    }

    func bookmarks(for bookId: String) -> [BookmarkEntity] {
        bookmarks.filter { $0.bookId == bookId }
    }

    func upsertBookmark(_ b: BookmarkEntity) {
        queue.sync {
            guard let db else { return }
            let sql = "INSERT OR REPLACE INTO bookmarks (id, bookId, spineIndex, fraction, snippet, createdAt) VALUES (?,?,?,?,?,?);"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, b.id)
                bindText(stmt, 2, b.bookId)
                sqlite3_bind_int(stmt, 3, Int32(b.spineIndex))
                sqlite3_bind_double(stmt, 4, Double(b.fraction))
                bindText(stmt, 5, b.snippet)
                sqlite3_bind_int64(stmt, 6, b.createdAt)
                sqlite3_step(stmt)
            }
        }
        reloadBookmarks()
    }

    func deleteBookmark(id: String) {
        queue.sync {
            guard let db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM bookmarks WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, id)
                sqlite3_step(stmt)
            }
        }
        reloadBookmarks()
    }

    func deleteBookmarks(for bookId: String) {
        queue.sync {
            guard let db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM bookmarks WHERE bookId = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, bookId)
                sqlite3_step(stmt)
            }
        }
        reloadBookmarks()
    }

    // MARK: - Reading Time

    func addReadingSeconds(day: String, bookId: String, add: Int64) {
        guard add > 0 else { return }
        queue.sync {
            guard let db else { return }
            let sql = """
            INSERT INTO reading_time (day, bookId, seconds) VALUES (?,?,?)
            ON CONFLICT(day, bookId) DO UPDATE SET seconds = seconds + excluded.seconds;
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, day)
                bindText(stmt, 2, bookId)
                sqlite3_bind_int64(stmt, 3, add)
                sqlite3_step(stmt)
            }
        }
        reloadReadingTimes()
    }

    // MARK: - Collections

    func createCollection(name: String) -> CollectionEntity {
        let nextSort = (collections.map(\.sort).max() ?? 0) + 1
        let c = CollectionEntity(
            id: "col_" + UUID().uuidString.prefix(12),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: Int64(Date().timeIntervalSince1970 * 1000),
            sort: nextSort
        )
        upsertCollection(c)
        return c
    }

    func upsertCollection(_ c: CollectionEntity) {
        queue.sync {
            guard let db else { return }
            let sql = "INSERT OR REPLACE INTO collections (id, name, createdAt, sort) VALUES (?,?,?,?);"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, c.id)
                bindText(stmt, 2, c.name)
                sqlite3_bind_int64(stmt, 3, c.createdAt)
                sqlite3_bind_int(stmt, 4, Int32(c.sort))
                sqlite3_step(stmt)
            }
        }
        reloadCollections()
    }

    func renameCollection(id: String, name: String) {
        queue.sync {
            guard let db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "UPDATE collections SET name = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, name)
                bindText(stmt, 2, id)
                sqlite3_step(stmt)
            }
        }
        reloadCollections()
    }

    func deleteCollection(id: String) {
        queue.sync {
            guard let db else { return }
            for sql in ["DELETE FROM collections WHERE id = ?;", "DELETE FROM book_collections WHERE collectionId = ?;"] {
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                    defer { sqlite3_finalize(stmt) }
                    bindText(stmt, 1, id)
                    sqlite3_step(stmt)
                }
            }
        }
        reloadCollections()
    }

    func linkBook(_ bookId: String, to collectionId: String) {
        queue.sync {
            guard let db else { return }
            let sql = "INSERT OR REPLACE INTO book_collections (collectionId, bookId, addedAt) VALUES (?,?,?);"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, collectionId)
                bindText(stmt, 2, bookId)
                sqlite3_bind_int64(stmt, 3, Int64(Date().timeIntervalSince1970 * 1000))
                sqlite3_step(stmt)
            }
        }
        reloadCollections()
    }

    func unlinkBook(_ bookId: String, from collectionId: String) {
        queue.sync {
            guard let db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM book_collections WHERE collectionId = ? AND bookId = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, collectionId)
                bindText(stmt, 2, bookId)
                sqlite3_step(stmt)
            }
        }
        reloadCollections()
    }

    func collections(for bookId: String) -> [CollectionEntity] {
        let ids = Set(bookCollections.filter { $0.bookId == bookId }.map(\.collectionId))
        return collections.filter { ids.contains($0.id) }
    }

    func bookIds(in collectionId: String) -> Set<String> {
        Set(bookCollections.filter { $0.collectionId == collectionId }.map(\.bookId))
    }

    // MARK: - Removed Books, Reviews, Audio Marks, Pron Dict

    func upsertRemovedBook(_ r: RemovedBookEntity) {
        queue.sync {
            guard let db else { return }
            let sql = "INSERT OR REPLACE INTO removed_books (id, title, author, format, chapters, opdsId, sourceUrl, identifier, removedAt) VALUES (?,?,?,?,?,?,?,?,?);"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, r.id)
                bindText(stmt, 2, r.title)
                bindOptText(stmt, 3, r.author)
                bindText(stmt, 4, r.format)
                bindText(stmt, 5, r.chapters)
                bindOptText(stmt, 6, r.opdsId)
                bindOptText(stmt, 7, r.sourceUrl)
                bindOptText(stmt, 8, r.identifier)
                sqlite3_bind_int64(stmt, 9, r.removedAt)
                sqlite3_step(stmt)
            }
        }
        reloadRemovedBooks()
    }

    func deleteRemovedBook(id: String) {
        queue.sync {
            guard let db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM removed_books WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, id)
                sqlite3_step(stmt)
            }
        }
        reloadRemovedBooks()
    }

    func upsertReview(_ r: ReviewEntity) {
        queue.sync {
            guard let db else { return }
            let sql = "INSERT OR REPLACE INTO reviews (bookId, text, rating, createdAt, updatedAt) VALUES (?,?,?,?,?);"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, r.bookId)
                bindText(stmt, 2, r.text)
                sqlite3_bind_int(stmt, 3, Int32(r.rating))
                sqlite3_bind_int64(stmt, 4, r.createdAt)
                sqlite3_bind_int64(stmt, 5, r.updatedAt)
                sqlite3_step(stmt)
            }
        }
        reloadReviews()
    }

    func deleteReview(bookId: String) {
        queue.sync {
            guard let db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM reviews WHERE bookId = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, bookId)
                sqlite3_step(stmt)
            }
        }
        reloadReviews()
    }

    func upsertAudioMark(_ m: AudioMarkEntity) {
        queue.sync {
            guard let db else { return }
            let sql = "INSERT OR REPLACE INTO audio_marks (id, bookId, track, startSec, lengthSec, trackTitle, note, text, createdAt) VALUES (?,?,?,?,?,?,?,?,?);"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, m.id)
                bindText(stmt, 2, m.bookId)
                sqlite3_bind_int(stmt, 3, Int32(m.track))
                sqlite3_bind_double(stmt, 4, m.startSec)
                sqlite3_bind_double(stmt, 5, m.lengthSec)
                bindText(stmt, 6, m.trackTitle)
                bindOptText(stmt, 7, m.note)
                bindOptText(stmt, 8, m.text)
                sqlite3_bind_int64(stmt, 9, m.createdAt)
                sqlite3_step(stmt)
            }
        }
        reloadAudioMarks()
    }

    func deleteAudioMark(id: String) {
        queue.sync {
            guard let db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM audio_marks WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, id)
                sqlite3_step(stmt)
            }
        }
        reloadAudioMarks()
    }

    func upsertPron(_ p: PronEntity) {
        queue.sync {
            guard let db else { return }
            let sql = "INSERT OR REPLACE INTO pron_dict (word, reading, updatedAt) VALUES (?,?,?);"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, p.word)
                bindText(stmt, 2, p.reading)
                sqlite3_bind_int64(stmt, 3, p.updatedAt)
                sqlite3_step(stmt)
            }
        }
        reloadPron()
    }

    func deletePron(word: String) {
        queue.sync {
            guard let db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM pron_dict WHERE word = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, word)
                sqlite3_step(stmt)
            }
        }
        reloadPron()
    }

    // MARK: - Private Queries

    private func queryBooks(_ db: OpaquePointer) -> [BookEntity] {
        var out: [BookEntity] = []
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id, title, author, language, identifier, addedAt, lastReadAt, finishedAt, spineIndex, chapterFraction, progress, sourceUrl, opdsId, fileBytes, hasCover, format, pinned, kosyncDoc, origin FROM books ORDER BY COALESCE(lastReadAt, addedAt) DESC;", -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(BookEntity(
                    id: colText(stmt, 0),
                    title: colText(stmt, 1),
                    author: colOptText(stmt, 2),
                    language: colOptText(stmt, 3),
                    identifier: colOptText(stmt, 4),
                    addedAt: sqlite3_column_int64(stmt, 5),
                    lastReadAt: colOptInt64(stmt, 6),
                    finishedAt: colOptInt64(stmt, 7),
                    spineIndex: Int(sqlite3_column_int(stmt, 8)),
                    chapterFraction: Float(sqlite3_column_double(stmt, 9)),
                    progress: Float(sqlite3_column_double(stmt, 10)),
                    sourceUrl: colOptText(stmt, 11),
                    opdsId: colOptText(stmt, 12),
                    fileBytes: sqlite3_column_int64(stmt, 13),
                    hasCover: sqlite3_column_int(stmt, 14) != 0,
                    format: colText(stmt, 15),
                    pinned: sqlite3_column_int(stmt, 16) != 0,
                    kosyncDoc: colOptText(stmt, 17),
                    origin: colOptText(stmt, 18)
                ))
            }
        }
        return out
    }

    private func queryHighlights(_ db: OpaquePointer) -> [HighlightEntity] {
        var out: [HighlightEntity] = []
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id, bookId, spineIndex, text, color, anchor, note, createdAt FROM highlights ORDER BY createdAt DESC;", -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(HighlightEntity(
                    id: colText(stmt, 0), bookId: colText(stmt, 1), spineIndex: Int(sqlite3_column_int(stmt, 2)),
                    text: colText(stmt, 3), color: colText(stmt, 4), anchor: colOptText(stmt, 5),
                    note: colOptText(stmt, 6), createdAt: sqlite3_column_int64(stmt, 7)
                ))
            }
        }
        return out
    }

    private func queryBookmarks(_ db: OpaquePointer) -> [BookmarkEntity] {
        var out: [BookmarkEntity] = []
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id, bookId, spineIndex, fraction, snippet, createdAt FROM bookmarks ORDER BY spineIndex, fraction;", -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(BookmarkEntity(
                    id: colText(stmt, 0), bookId: colText(stmt, 1), spineIndex: Int(sqlite3_column_int(stmt, 2)),
                    fraction: Float(sqlite3_column_double(stmt, 3)), snippet: colText(stmt, 4), createdAt: sqlite3_column_int64(stmt, 5)
                ))
            }
        }
        return out
    }

    private func queryReadingTime(_ db: OpaquePointer) -> [ReadingTimeEntity] {
        var out: [ReadingTimeEntity] = []
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT day, bookId, seconds FROM reading_time;", -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(ReadingTimeEntity(day: colText(stmt, 0), bookId: colText(stmt, 1), seconds: sqlite3_column_int64(stmt, 2)))
            }
        }
        return out
    }

    private func queryCollections(_ db: OpaquePointer) -> [CollectionEntity] {
        var out: [CollectionEntity] = []
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id, name, createdAt, sort FROM collections ORDER BY sort, createdAt;", -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(CollectionEntity(id: colText(stmt, 0), name: colText(stmt, 1), createdAt: sqlite3_column_int64(stmt, 2), sort: Int(sqlite3_column_int(stmt, 3))))
            }
        }
        return out
    }

    private func queryBookCollections(_ db: OpaquePointer) -> [BookCollectionEntity] {
        var out: [BookCollectionEntity] = []
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT collectionId, bookId, addedAt FROM book_collections;", -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(BookCollectionEntity(collectionId: colText(stmt, 0), bookId: colText(stmt, 1), addedAt: sqlite3_column_int64(stmt, 2)))
            }
        }
        return out
    }

    private func queryRemovedBooks(_ db: OpaquePointer) -> [RemovedBookEntity] {
        var out: [RemovedBookEntity] = []
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id, title, author, format, chapters, opdsId, sourceUrl, identifier, removedAt FROM removed_books;", -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(RemovedBookEntity(
                    id: colText(stmt, 0), title: colText(stmt, 1), author: colOptText(stmt, 2), format: colText(stmt, 3),
                    chapters: colText(stmt, 4), opdsId: colOptText(stmt, 5), sourceUrl: colOptText(stmt, 6),
                    identifier: colOptText(stmt, 7), removedAt: sqlite3_column_int64(stmt, 8)
                ))
            }
        }
        return out
    }

    private func queryReviews(_ db: OpaquePointer) -> [ReviewEntity] {
        var out: [ReviewEntity] = []
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT bookId, text, rating, createdAt, updatedAt FROM reviews ORDER BY updatedAt DESC;", -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(ReviewEntity(
                    bookId: colText(stmt, 0), text: colText(stmt, 1), rating: Int(sqlite3_column_int(stmt, 2)),
                    createdAt: sqlite3_column_int64(stmt, 3), updatedAt: sqlite3_column_int64(stmt, 4)
                ))
            }
        }
        return out
    }

    private func queryAudioMarks(_ db: OpaquePointer) -> [AudioMarkEntity] {
        var out: [AudioMarkEntity] = []
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id, bookId, track, startSec, lengthSec, trackTitle, note, text, createdAt FROM audio_marks ORDER BY track, startSec;", -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(AudioMarkEntity(
                    id: colText(stmt, 0), bookId: colText(stmt, 1), track: Int(sqlite3_column_int(stmt, 2)),
                    startSec: sqlite3_column_double(stmt, 3), lengthSec: sqlite3_column_double(stmt, 4),
                    trackTitle: colText(stmt, 5), note: colOptText(stmt, 6), text: colOptText(stmt, 7),
                    createdAt: sqlite3_column_int64(stmt, 8)
                ))
            }
        }
        return out
    }

    private func queryPron(_ db: OpaquePointer) -> [PronEntity] {
        var out: [PronEntity] = []
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT word, reading, updatedAt FROM pron_dict ORDER BY word;", -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(PronEntity(word: colText(stmt, 0), reading: colText(stmt, 1), updatedAt: sqlite3_column_int64(stmt, 2)))
            }
        }
        return out
    }

    // MARK: - SQLite Helpers

    private func bindText(_ stmt: OpaquePointer, _ idx: Int32, _ val: String) {
        sqlite3_bind_text(stmt, idx, val, -1, SQLITE_TRANSIENT)
    }

    private func bindOptText(_ stmt: OpaquePointer, _ idx: Int32, _ val: String?) {
        if let val {
            sqlite3_bind_text(stmt, idx, val, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, idx)
        }
    }

    private func bindOptInt64(_ stmt: OpaquePointer, _ idx: Int32, _ val: Int64?) {
        if let val {
            sqlite3_bind_int64(stmt, idx, val)
        } else {
            sqlite3_bind_null(stmt, idx)
        }
    }

    private func colText(_ stmt: OpaquePointer, _ idx: Int32) -> String {
        sqlite3_column_text(stmt, idx).map { String(cString: $0) } ?? ""
    }

    private func colOptText(_ stmt: OpaquePointer, _ idx: Int32) -> String? {
        guard sqlite3_column_type(stmt, idx) != SQLITE_NULL, let ptr = sqlite3_column_text(stmt, idx) else { return nil }
        return String(cString: ptr)
    }

    private func colOptInt64(_ stmt: OpaquePointer, _ idx: Int32) -> Int64? {
        sqlite3_column_type(stmt, idx) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, idx)
    }
}
