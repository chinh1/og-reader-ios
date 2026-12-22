import Foundation
import ZIPFoundation

struct BackupManifest: Codable {
    var format: Int = 1
    var app: String = "OasisReader"
    var createdAt: Int64
    var books: Int
    var includesBookFiles: Bool
}

enum BackupService {
    static func exportBackup(includeBookFiles: Bool) throws -> URL {
        let fm = FileManager.default
        let db = AppDatabase.shared
        db.checkpointWAL()

        let tmpDir = fm.temporaryDirectory.appendingPathComponent("og_backup_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        let bookDirs = (try? fm.contentsOfDirectory(at: BookStore.shared.root, includingPropertiesForKeys: [.isDirectoryKey]))?
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true } ?? []

        let manifest = BackupManifest(
            createdAt: Int64(Date().timeIntervalSince1970 * 1000),
            books: bookDirs.count,
            includesBookFiles: includeBookFiles
        )
        let manifestData = try JSONEncoder().encode(manifest)
        try manifestData.write(to: tmpDir.appendingPathComponent("manifest.json"))

        let dbDestDir = tmpDir.appendingPathComponent("db", isDirectory: true)
        try fm.createDirectory(at: dbDestDir, withIntermediateDirectories: true)
        if fm.fileExists(atPath: db.dbURL.path) {
            try fm.copyItem(at: db.dbURL, to: dbDestDir.appendingPathComponent("oasis.db"))
        }

        // Export UserDefaults (without passwords)
        let prefsDestDir = tmpDir.appendingPathComponent("prefs", isDirectory: true)
        try fm.createDirectory(at: prefsDestDir, withIntermediateDirectories: true)
        let dict = UserDefaults.standard.dictionaryRepresentation().filter { k, _ in
            !k.hasPrefix("secure_fallback_") && !k.hasPrefix("Apple") && !k.hasPrefix("NS")
        }
        if let plist = try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0) {
            try plist.write(to: prefsDestDir.appendingPathComponent("ios_defaults.plist"))
        }

        // Fonts
        let fontsDest = tmpDir.appendingPathComponent("fonts", isDirectory: true)
        if fm.fileExists(atPath: FontManager.shared.fontsDir.path) {
            try? fm.copyItem(at: FontManager.shared.fontsDir, to: fontsDest)
        }

        // Books
        let booksDest = tmpDir.appendingPathComponent("books", isDirectory: true)
        try fm.createDirectory(at: booksDest, withIntermediateDirectories: true)
        let ownIds = Set(db.books.filter { $0.sourceUrl == nil && !$0.isAudiobook }.map(\.id))

        for dir in bookDirs {
            let bookId = dir.lastPathComponent
            let target = booksDest.appendingPathComponent(bookId, isDirectory: true)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            for name in ["book.json", "comic.json", "cover.jpg"] {
                let src = dir.appendingPathComponent(name)
                if fm.fileExists(atPath: src.path) {
                    try? fm.copyItem(at: src, to: target.appendingPathComponent(name))
                }
            }
            if includeBookFiles && ownIds.contains(bookId) {
                for orig in ["book.epub", "book.cbz", "book.zip", "book.pdf", "book.txt"] {
                    let src = dir.appendingPathComponent(orig)
                    if fm.fileExists(atPath: src.path) {
                        try? fm.copyItem(at: src, to: target.appendingPathComponent(orig))
                    }
                }
            }
        }

        let outZip = fm.temporaryDirectory.appendingPathComponent("OGReader-backup-\(Int(Date().timeIntervalSince1970)).zip")
        if fm.fileExists(atPath: outZip.path) { try fm.removeItem(at: outZip) }
        try fm.zipItem(at: tmpDir, to: outZip, shouldKeepParent: false)
        return outZip
    }

    static func restoreBackup(from zipURL: URL) throws {
        let access = zipURL.startAccessingSecurityScopedResource()
        defer { if access { zipURL.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("og_restore_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        try ZipHelper.unzip(zipURL: zipURL, to: work)
        let manifestURL = work.appendingPathComponent("manifest.json")
        guard fm.fileExists(atPath: manifestURL.path),
              let mData = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(BackupManifest.self, from: mData),
              manifest.app == "OasisReader" else {
            throw NSError(domain: "Backup", code: 1, userInfo: [NSLocalizedDescriptionKey: "OG Reader 백업 파일이 아닙니다"])
        }

        let newDb = work.appendingPathComponent("db/oasis.db")
        guard fm.fileExists(atPath: newDb.path) else {
            throw NSError(domain: "Backup", code: 2, userInfo: [NSLocalizedDescriptionKey: "백업에 데이터베이스가 없습니다"])
        }

        let db = AppDatabase.shared
        db.checkpointWAL()
        for suffix in ["", "-wal", "-shm", "-journal"] {
            try? fm.removeItem(atPath: db.dbURL.path + suffix)
        }
        try fm.copyItem(at: newDb, to: db.dbURL)
        db.closeAndReopen()

        let plistURL = work.appendingPathComponent("prefs/ios_defaults.plist")
        if fm.fileExists(atPath: plistURL.path),
           let pData = try? Data(contentsOf: plistURL),
           let dict = try? PropertyListSerialization.propertyList(from: pData, format: nil) as? [String: Any] {
            for (k, v) in dict {
                UserDefaults.standard.set(v, forKey: k)
            }
            ServerSettings.shared.reload()
            AppSettings.shared.reload()
            AiPrefs.shared.reload()
            ReadAloudEngine.shared.reload()
        }

        let fontsSrc = work.appendingPathComponent("fonts")
        if fm.fileExists(atPath: fontsSrc.path) {
            if fm.fileExists(atPath: FontManager.shared.fontsDir.path) {
                try? fm.removeItem(at: FontManager.shared.fontsDir)
            }
            try? fm.copyItem(at: fontsSrc, to: FontManager.shared.fontsDir)
            FontManager.shared.loadCustomFonts()
        }

        let booksSrc = work.appendingPathComponent("books")
        if fm.fileExists(atPath: booksSrc.path) {
            if fm.fileExists(atPath: BookStore.shared.root.path) {
                try? fm.removeItem(at: BookStore.shared.root)
            }
            try? fm.copyItem(at: booksSrc, to: BookStore.shared.root)
            let restoredDirs = (try? fm.contentsOfDirectory(at: BookStore.shared.root, includingPropertiesForKeys: nil)) ?? []
            for d in restoredDirs {
                let bid = d.lastPathComponent
                if let orig = BookStore.shared.originalURL(for: bid) {
                    let ext = orig.pathExtension.lowercased()
                    let content = BookStore.shared.contentDir(for: bid)
                    if ext == "epub" || ext == "cbz" || ext == "zip" {
                        try? ZipHelper.unzip(zipURL: orig, to: content)
                    } else if ext == "txt" {
                        let title = BookStore.shared.loadEpubPackage(bookId: bid)?.title ?? bid
                        try? TxtBookConverter.write(src: orig, into: content, title: title)
                    }
                }
            }
        }
    }
}
