import CryptoKit
import Foundation
import UIKit

final class BookStore {
    static let shared = BookStore()

    let root: URL

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        root = docs.appendingPathComponent("books", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func dir(for bookId: String) -> URL {
        root.appendingPathComponent(bookId, isDirectory: true)
    }

    func contentDir(for bookId: String) -> URL {
        dir(for: bookId).appendingPathComponent("content", isDirectory: true)
    }

    func coverURL(for bookId: String) -> URL {
        dir(for: bookId).appendingPathComponent("cover.jpg")
    }

    func bookJsonURL(for bookId: String) -> URL {
        dir(for: bookId).appendingPathComponent("book.json")
    }

    func comicJsonURL(for bookId: String) -> URL {
        dir(for: bookId).appendingPathComponent("comic.json")
    }

    func originalURL(for bookId: String) -> URL? {
        let d = dir(for: bookId)
        for name in ["book.epub", "book.cbz", "book.zip", "book.pdf", "book.txt"] {
            let u = d.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    func hasBookFiles(_ bookId: String) -> Bool {
        if originalURL(for: bookId) != nil { return true }
        return FileManager.default.fileExists(atPath: contentDir(for: bookId).path)
    }

    func contentURL(bookId: String, path: String) -> String {
        let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let encoded = clean.split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
        }.joined(separator: "/")
        return "ogreader://local/books/\(bookId)/content/\(encoded)"
    }

    func loadEpubPackage(bookId: String) -> EpubPackage? {
        let url = bookJsonURL(for: bookId)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(EpubPackage.self, from: data)
    }

    func loadComicPackage(bookId: String) -> ComicPackage? {
        let url = comicJsonURL(for: bookId)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ComicPackage.self, from: data)
    }

    // MARK: - Import

    @discardableResult
    func importBook(
        from fileURL: URL,
        fileNameHint: String? = nil,
        titleHint: String? = nil,
        authorHint: String? = nil,
        sourceUrl: String? = nil,
        opdsId: String? = nil,
        pinned: Bool = true,
        origin: BookOrigin? = nil,
        coverData: Data? = nil,
        existingId: String? = nil
    ) throws -> BookEntity {
        let access = fileURL.startAccessingSecurityScopedResource()
        defer { if access { fileURL.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        let actualName = fileNameHint ?? fileURL.lastPathComponent
        let format = Self.detectFormat(at: fileURL, fileName: actualName)

        let bookId = existingId ?? ("b_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12))
        let bookDir = dir(for: bookId)
        try fm.createDirectory(at: bookDir, withIntermediateDirectories: true)

        let origName = "book.\(format == BookFormat.cbz ? "cbz" : format)"
        let destOriginal = bookDir.appendingPathComponent(origName)
        if fm.fileExists(atPath: destOriginal.path) {
            try fm.removeItem(at: destOriginal)
        }
        try fm.copyItem(at: fileURL, to: destOriginal)

        let fileSize = (try? fm.attributesOfItem(atPath: destOriginal.path)[.size] as? Int64) ?? 0
        let kosyncDoc = Self.partialMD5(url: destOriginal)

        let content = contentDir(for: bookId)
        if fm.fileExists(atPath: content.path) {
            try? fm.removeItem(at: content)
        }

        var title = titleHint?.trimmingCharacters(in: .whitespacesAndNewlines)
        if title?.isEmpty == true { title = nil }
        let fallbackTitle = (actualName as NSString).deletingPathExtension
        var author = authorHint
        var language: String?
        var identifier: String?
        var hasCover = false
        var actualFormat = format

        switch format {
        case BookFormat.epub:
            try ZipHelper.unzip(zipURL: destOriginal, to: content)
            if fm.fileExists(atPath: content.appendingPathComponent("META-INF/container.xml").path) {
                let pkg = try EpubParser.parse(root: content)
                title = title ?? pkg.title
                author = author ?? pkg.author
                language = pkg.language
                identifier = pkg.identifier
                let data = try JSONEncoder().encode(pkg)
                try data.write(to: bookJsonURL(for: bookId))
                if let cp = pkg.coverPath {
                    let srcCover = content.appendingPathComponent(cp)
                    if fm.fileExists(atPath: srcCover.path) {
                        try? fm.copyItem(at: srcCover, to: coverURL(for: bookId))
                        hasCover = true
                    }
                }
            } else {
                // ZIP without container.xml -> treat as Comic (CBZ)
                actualFormat = BookFormat.cbz
                let cbzDest = bookDir.appendingPathComponent("book.cbz")
                try? fm.moveItem(at: destOriginal, to: cbzDest)
                let pkg = try ComicParser.parse(root: content, titleHint: title, fallbackTitle: fallbackTitle)
                title = pkg.title
                author = author ?? pkg.author
                let data = try JSONEncoder().encode(pkg)
                try data.write(to: comicJsonURL(for: bookId))
                if let first = pkg.pages.first {
                    let srcCover = content.appendingPathComponent(first.path)
                    if let img = UIImage(contentsOfFile: srcCover.path),
                       let jpg = img.jpegData(compressionQuality: 0.8) {
                        try? jpg.write(to: coverURL(for: bookId))
                        hasCover = true
                    }
                }
            }

        case BookFormat.txt:
            let resolvedTitle = title ?? fallbackTitle
            try TxtBookConverter.write(src: destOriginal, into: content, title: resolvedTitle)
            let pkg = try EpubParser.parse(root: content)
            title = resolvedTitle
            language = pkg.language ?? "ko"
            identifier = pkg.identifier
            let data = try JSONEncoder().encode(pkg)
            try data.write(to: bookJsonURL(for: bookId))

        case BookFormat.cbz:
            try ZipHelper.unzip(zipURL: destOriginal, to: content)
            let pkg = try ComicParser.parse(root: content, titleHint: title, fallbackTitle: fallbackTitle)
            title = pkg.title
            author = author ?? pkg.author
            let data = try JSONEncoder().encode(pkg)
            try data.write(to: comicJsonURL(for: bookId))
            if let first = pkg.pages.first {
                let srcCover = content.appendingPathComponent(first.path)
                if let img = UIImage(contentsOfFile: srcCover.path),
                   let jpg = img.jpegData(compressionQuality: 0.8) {
                    try? jpg.write(to: coverURL(for: bookId))
                    hasCover = true
                }
            }

        case BookFormat.pdf:
            title = title ?? fallbackTitle
            hasCover = PdfHelper.renderCover(pdfURL: destOriginal, to: coverURL(for: bookId))

        default:
            break
        }

        if let coverData, !hasCover {
            try? coverData.write(to: coverURL(for: bookId))
            hasCover = fm.fileExists(atPath: coverURL(for: bookId).path)
        }

        let originJson: String? = origin.flatMap {
            guard let d = try? JSONEncoder().encode($0) else { return nil }
            return String(data: d, encoding: .utf8)
        }

        let old = AppDatabase.shared.getBook(bookId)
        let entity = BookEntity(
            id: bookId,
            title: title ?? fallbackTitle,
            author: author ?? old?.author,
            language: language ?? old?.language,
            identifier: identifier ?? old?.identifier,
            addedAt: old?.addedAt ?? Int64(Date().timeIntervalSince1970 * 1000),
            lastReadAt: old?.lastReadAt,
            finishedAt: old?.finishedAt,
            spineIndex: old?.spineIndex ?? 0,
            chapterFraction: old?.chapterFraction ?? 0,
            progress: old?.progress ?? 0,
            sourceUrl: sourceUrl ?? old?.sourceUrl,
            opdsId: opdsId ?? old?.opdsId,
            fileBytes: fileSize,
            hasCover: hasCover || old?.hasCover == true,
            format: actualFormat,
            pinned: pinned,
            kosyncDoc: kosyncDoc ?? old?.kosyncDoc,
            origin: originJson ?? old?.origin
        )
        AppDatabase.shared.upsertBook(entity)
        evictUnpinnedIfNeeded()
        return entity
    }

    // MARK: - Delete & Cache Eviction

    func deleteFilesOnly(bookId: String) {
        let fm = FileManager.default
        if let orig = originalURL(for: bookId) { try? fm.removeItem(at: orig) }
        try? fm.removeItem(at: contentDir(for: bookId))
        if var b = AppDatabase.shared.getBook(bookId) {
            b.fileBytes = 0
            b.pinned = false
            AppDatabase.shared.upsertBook(b)
        }
    }

    func removeFromLibrary(bookId: String, keepAnnotations: Bool = true) {
        let db = AppDatabase.shared
        if let b = db.getBook(bookId), keepAnnotations {
            let hlCount = db.highlights(for: bookId).count
            let rev = db.reviews.first { $0.bookId == bookId }
            let marksCount = db.audioMarks.filter { $0.bookId == bookId }.count
            if hlCount > 0 || rev != nil || marksCount > 0 {
                var chapMap: [String: String] = [:]
                if let pkg = loadEpubPackage(bookId: bookId) {
                    for (i, sp) in pkg.spine.enumerated() {
                        if let t = pkg.toc.first(where: { $0.path == sp.path })?.title {
                            chapMap["\(i)"] = t
                        }
                    }
                }
                let chapJson = (try? JSONEncoder().encode(chapMap)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                db.upsertRemovedBook(RemovedBookEntity(
                    id: b.id, title: b.title, author: b.author, format: b.format,
                    chapters: chapJson, opdsId: b.opdsId, sourceUrl: b.sourceUrl,
                    identifier: b.identifier, removedAt: Int64(Date().timeIntervalSince1970 * 1000)
                ))
            }
        } else {
            db.deleteHighlights(for: bookId)
            db.deleteReview(bookId: bookId)
        }
        db.deleteBookmarks(for: bookId)
        db.deleteBook(id: bookId)
        try? FileManager.default.removeItem(at: dir(for: bookId))
    }

    func evictUnpinnedIfNeeded() {
        let limitBytes = Int64(AppSettings.shared.cacheLimitMB) * 1024 * 1024
        guard limitBytes > 0 else { return }
        let unpinned = AppDatabase.shared.books
            .filter { !$0.pinned && !$0.isAudiobook && hasBookFiles($0.id) }
            .sorted { ($0.lastReadAt ?? $0.addedAt) < ($1.lastReadAt ?? $1.addedAt) }

        var total: Int64 = unpinned.reduce(0) { $0 + directorySize(dir(for: $1.id)) }
        for b in unpinned {
            if total <= limitBytes { break }
            let sz = directorySize(dir(for: b.id))
            deleteFilesOnly(bookId: b.id)
            total -= sz
        }
    }

    func directorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var sum: Int64 = 0
        for case let f as URL in en {
            if let sz = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                sum += Int64(sz)
            }
        }
        return sum
    }

    func totalBooksStorageBytes() -> Int64 {
        directorySize(root)
    }

    // MARK: - KOReader Partial MD5

    static func partialMD5(url: URL) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? 0
        guard fileSize > 0 else { return nil }

        var hasher = Insecure.MD5()
        for i in -1...10 {
            let offset: UInt64 = i < 0 ? 0 : (1024 << (2 * i))
            if offset >= fileSize { break }
            try? fh.seek(toOffset: offset)
            let chunk = fh.readData(ofLength: 1024)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func detectFormat(at url: URL, fileName: String) -> String {
        if let fh = try? FileHandle(forReadingFrom: url) {
            let head = fh.readData(ofLength: 8192)
            try? fh.close()
            if head.count >= 4 && head.prefix(4) == Data("%PDF".utf8) {
                return BookFormat.pdf
            }
            let isZip = head.count >= 2 && head[0] == 0x50 && head[1] == 0x4B
            if !isZip && looksLikeText(head) {
                return BookFormat.txt
            }
        }
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "cbz", "zip": return BookFormat.cbz
        case "pdf": return BookFormat.pdf
        case "txt": return BookFormat.txt
        default: return BookFormat.epub
        }
    }

    private static func looksLikeText(_ head: Data) -> Bool {
        if head.isEmpty { return false }
        if head.count >= 2 && ((head[0] == 0xFF && head[1] == 0xFE) || (head[0] == 0xFE && head[1] == 0xFF)) { return true }
        var controls = 0
        for b in head {
            if b < 0x09 || (b >= 0x0E && b <= 0x1F && b != 0x1B) { controls += 1 }
        }
        return controls * 100 < head.count
    }
}
