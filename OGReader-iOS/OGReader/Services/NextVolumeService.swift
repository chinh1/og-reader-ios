import Foundation

enum NextVolumeTarget {
    case local(BookEntity)
    case bookOasisStream(BookOasisStreamTarget)
}

enum NextVolumeCandidate {
    case local(BookEntity)
    case bookOasis(server: Server, dbType: String, book: BookOasisBook, preferStream: Bool)
    case remote(server: Server, file: RemoteFile)
    case cloud115(server: Server, item: Cloud115Item, cid: String, folderName: String?)
    case opds(server: Server, feedUrl: String, entry: OpdsEntry, acqUrl: String)
    case meta(server: Server, book: MetaBook, seriesName: String, libraryId: String, seriesId: Int64)

    var title: String {
        switch self {
        case .local(let b): return b.title
        case .bookOasis(_, _, let b, _): return b.displayTitle
        case .remote(_, let f): return (f.name as NSString).deletingPathExtension
        case .cloud115(_, let item, _, _): return (item.name as NSString).deletingPathExtension
        case .opds(_, _, let e, _): return e.title
        case .meta(_, let b, _, _, _): return b.name
        }
    }

    var isLocal: Bool {
        if case .local = self { return true }
        return false
    }

    var isStream: Bool {
        if case .bookOasis(_, _, let book, let preferStream) = self {
            return preferStream && BookOasisSyncHelper.canStreamDirectly(book)
        }
        return false
    }

    var sourceBadge: String {
        switch self {
        case .local: return "서재"
        case .bookOasis(_, _, let b, let preferStream):
            return (preferStream && BookOasisSyncHelper.canStreamDirectly(b)) ? "북오아시스 스트리밍" : "북오아시스"
        case .remote(let s, _): return s.name
        case .cloud115(let s, _, _, _): return s.name
        case .opds(let s, _, _, _): return s.name
        case .meta(let s, _, _, _, _): return s.name
        }
    }
}

enum NextVolumeError: LocalizedError {
    case unsupportedSource(String)
    case downloadFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedSource(let msg): return msg
        case .downloadFailed(let msg): return msg
        }
    }
}

final class NextVolumeService {
    static let shared = NextVolumeService()
    private init() {}

    // MARK: - Series Prefix Helper

    static func seriesPrefix(from title: String) -> String {
        var s = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip file extension if present
        let lower = s.lowercased()
        for ext in [".epub", ".cbz", ".cbr", ".zip", ".rar", ".pdf", ".txt"] {
            if lower.hasSuffix(ext) {
                s = String(s.dropLast(ext.count))
                break
            }
        }
        // Iteratively strip trailing volume/chapter tokens like "1권", "Vol.01", "(2)", "[03]", "ch.4", "#5", trailing numbers
        let patterns = [
            #"\s*(?:\[[^\]]*\]|\([^\)]*\))\s*$"#,
            #"\s*(?:vol(?:ume)?\.?|ch(?:apter)?\.?|part|ep(?:isode)?\.?|book|no\.?|#|제)\s*\d+(?:\.\d+)?\s*(?:권|화|장|편|부|회)?\s*$"#,
            #"\s*\d+(?:\.\d+)?\s*(?:권|화|장|편|부|회|완|상|하|중)?\s*$"#,
            #"\s*[-_–—]\s*\d+(?:\.\d+)?\s*$"#,
        ]
        var changed = true
        var guardCount = 0
        while changed && guardCount < 4 {
            changed = false
            guardCount += 1
            for p in patterns {
                if let r = s.range(of: p, options: [.regularExpression, .caseInsensitive]), r.lowerBound > s.startIndex {
                    let candidate = String(s[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if candidate.count >= 2 {
                        s = candidate
                        changed = true
                        break
                    }
                }
            }
        }
        return s.lowercased()
    }

    // MARK: - Resolution (Local + All Cloud Sources)

    func findNext(for book: BookEntity) async -> NextVolumeCandidate? {
        // 1. Local library first (same collection, then same author/series prefix)
        if let localNext = findNextLocal(for: book) {
            return .local(localNext)
        }

        // 2. Cloud origin fallback
        if let origin = book.parsedOrigin {
            switch origin.type {
            case "bookoasis":
                if let cand = await findNextBookOasis(for: book, origin: origin) { return cand }
            case "remote", "folder":
                if let cand = await findNextRemote(for: book, origin: origin) { return cand }
            case "cloud115":
                if let cand = await findNextCloud115(for: book, origin: origin) { return cand }
            case "opds":
                if let cand = await findNextOpds(for: book, origin: origin) { return cand }
            case "meta":
                if let cand = await findNextMeta(for: book, origin: origin) { return cand }
            default:
                break
            }
        }

        // 3. Fallback parsing from opdsId / sourceUrl when origin JSON was missing on older imports
        if let bo = BookOasisSyncHelper.parse(book.opdsId),
           let srv = ServerSettings.shared.get(bo.serverId) {
            let preferStream = book.sourceUrl?.hasPrefix("bookoasis-stream://") == true || AppSettings.shared.bookOasisStreamMode
            if let cand = await findNextBookOasis(
                server: srv,
                dbType: bo.dbType,
                currentBookId: bo.bookId,
                seriesName: book.author ?? book.title,
                libraryId: nil,
                preferStream: preferStream
            ) {
                return cand
            }
        }

        if let src = book.sourceUrl, src.hasPrefix("remote://") {
            let rest = String(src.dropFirst("remote://".count))
            if let slash = rest.firstIndex(of: "/") {
                let serverId = String(rest[..<slash])
                let fullPath = String(rest[slash...])
                let parent = (fullPath as NSString).deletingLastPathComponent
                let origin = BookOrigin(type: "remote", serverId: serverId, url: src, folderPath: parent)
                if let cand = await findNextRemote(for: book, origin: origin) { return cand }
            }
        }

        return nil
    }

    func findNext(for target: BookOasisStreamTarget) async -> NextVolumeCandidate? {
        let seriesName = target.book.seriesName ?? Self.seriesPrefix(from: target.book.displayTitle)
        return await findNextBookOasis(
            server: target.server,
            dbType: target.dbType,
            currentBookId: target.book.id,
            seriesName: seriesName,
            libraryId: target.book.libraryId.map(String.init),
            preferStream: true
        )
    }

    // MARK: - Local Resolver

    private func findNextLocal(for book: BookEntity) -> BookEntity? {
        let allBooks = AppDatabase.shared.books.filter { !$0.isAudiobook }

        // A. Same collection(s)
        let cols = AppDatabase.shared.collections(for: book.id)
        for col in cols {
            let ids = AppDatabase.shared.bookIds(in: col.id)
            let group = allBooks
                .filter { ids.contains($0.id) }
                .sorted { ShelfSearch.naturalCompare($0.title, $1.title) == .orderedAscending }
            if let idx = group.firstIndex(where: { $0.id == book.id }), idx + 1 < group.count {
                return group[idx + 1]
            }
        }

        // B. Same BookOasis series/author or same series prefix
        let prefix = Self.seriesPrefix(from: book.title)
        let authorNorm = (book.author ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if !prefix.isEmpty && prefix.count >= 2 {
            let sameSeries = allBooks
                .filter { candidate in
                    let p = Self.seriesPrefix(from: candidate.title)
                    if p != prefix { return false }
                    if !authorNorm.isEmpty {
                        let ca = (candidate.author ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        return ca.isEmpty || ca == authorNorm
                    }
                    return true
                }
                .sorted { ShelfSearch.naturalCompare($0.title, $1.title) == .orderedAscending }
            if let idx = sameSeries.firstIndex(where: { $0.id == book.id }), idx + 1 < sameSeries.count {
                return sameSeries[idx + 1]
            }
        }

        // C. Same origin folder/series if already imported locally
        if let origin = book.parsedOrigin,
           let sid = origin.serverId,
           !sid.isEmpty {
            let sameOrigin = allBooks
                .filter { b in
                    guard let o = b.parsedOrigin, o.type == origin.type, o.serverId == sid else { return false }
                    if let fp = origin.folderPath, !fp.isEmpty, o.folderPath == fp { return true }
                    if let sr = origin.seriesId, o.seriesId == sr { return true }
                    return false
                }
                .sorted { ShelfSearch.naturalCompare($0.title, $1.title) == .orderedAscending }
            if let idx = sameOrigin.firstIndex(where: { $0.id == book.id }), idx + 1 < sameOrigin.count {
                return sameOrigin[idx + 1]
            }
        }

        return nil
    }

    // MARK: - BookOasis Resolver

    private func findNextBookOasis(for book: BookEntity, origin: BookOrigin) async -> NextVolumeCandidate? {
        guard let bo = BookOasisSyncHelper.parse(book.opdsId),
              let srv = ServerSettings.shared.get(bo.serverId) else {
            return nil
        }
        let preferStream = book.sourceUrl?.hasPrefix("bookoasis-stream://") == true || AppSettings.shared.bookOasisStreamMode
        let seriesName = book.author ?? origin.title ?? Self.seriesPrefix(from: book.title)
        return await findNextBookOasis(
            server: srv,
            dbType: bo.dbType,
            currentBookId: bo.bookId,
            seriesName: seriesName,
            libraryId: origin.libraryId,
            preferStream: preferStream
        )
    }

    private func findNextBookOasis(
        server: Server,
        dbType: String,
        currentBookId: Int,
        seriesName: String,
        libraryId: String?,
        preferStream: Bool
    ) async -> NextVolumeCandidate? {
        let web = BookOasisWeb.of(server: server)
        do {
            var books: [BookOasisBook] = []
            if let libId = libraryId, !libId.isEmpty, !seriesName.isEmpty {
                books = try await web.mediaDetail(dbType: dbType, series: seriesName, libraryId: libId)
            }
            if books.isEmpty && !seriesName.isEmpty {
                let res = try await web.mediaList(dbType: dbType, libraryId: (libraryId?.isEmpty == false ? libraryId! : "home"), search: seriesName, page: 1)
                if let match = res.series.first(where: { $0.seriesName.caseInsensitiveCompare(seriesName) == .orderedSame }) ?? res.series.first {
                    books = try await web.mediaDetail(dbType: dbType, series: match.seriesName, libraryId: "\(match.libraryId)")
                }
            }
            let sorted = books.sorted { a, b in
                let cmp = ShelfSearch.naturalCompare(a.displayTitle, b.displayTitle)
                return cmp == .orderedSame ? a.id < b.id : cmp == .orderedAscending
            }
            guard let idx = sorted.firstIndex(where: { $0.id == currentBookId }), idx + 1 < sorted.count else {
                return nil
            }
            let next = sorted[idx + 1]
            let oid = BookOasisSyncHelper.opdsId(serverId: server.id, dbType: dbType, bookId: next.id)
            if let existing = AppDatabase.shared.findBookBySource(opdsId: oid, sourceUrl: nil),
               BookStore.shared.hasBookFiles(existing.id) {
                return .local(existing)
            }
            return .bookOasis(server: server, dbType: dbType, book: next, preferStream: preferStream)
        } catch {
            return nil
        }
    }

    // MARK: - Remote File Server Resolver (WebDAV / SFTP / SMB / FTPS / FTP)

    private func findNextRemote(for book: BookEntity, origin: BookOrigin) async -> NextVolumeCandidate? {
        guard let serverId = origin.serverId,
              let srv = ServerSettings.shared.get(serverId) else {
            return nil
        }
        let remoteFullPath: String? = {
            if let src = book.sourceUrl, src.hasPrefix("remote://") {
                let rest = String(src.dropFirst("remote://".count))
                if let slash = rest.firstIndex(of: "/") {
                    return String(rest[slash...])
                }
            }
            if let u = origin.url, u.hasPrefix("remote://") {
                let rest = String(u.dropFirst("remote://".count))
                if let slash = rest.firstIndex(of: "/") {
                    return String(rest[slash...])
                }
            }
            return nil
        }()
        let folder = origin.folderPath ?? remoteFullPath.map { ($0 as NSString).deletingLastPathComponent } ?? ""
        guard !folder.isEmpty else { return nil }

        do {
            let fs = try RemoteFactory.open(server: srv)
            let list = try await fs.list(path: folder)
            await fs.close()
            let books = list.filter { !$0.isDir && $0.isBook }
                .sorted { ShelfSearch.naturalCompare($0.name, $1.name) == .orderedAscending }
            let idx = books.firstIndex { f in
                if let rp = remoteFullPath, f.path == rp { return true }
                let stem = (f.name as NSString).deletingPathExtension
                return stem.caseInsensitiveCompare(book.title) == .orderedSame
            }
            guard let i = idx, i + 1 < books.count else { return nil }
            let next = books[i + 1]
            let nextUrl = RemoteFactory.remoteURL(serverId: srv.id, path: next.path)
            if let existing = AppDatabase.shared.findBookBySource(opdsId: nil, sourceUrl: nextUrl),
               BookStore.shared.hasBookFiles(existing.id) {
                return .local(existing)
            }
            return .remote(server: srv, file: next)
        } catch {
            return nil
        }
    }

    // MARK: - 115 Cloud Resolver

    private func findNextCloud115(for book: BookEntity, origin: BookOrigin) async -> NextVolumeCandidate? {
        guard let serverId = origin.serverId,
              let srv = ServerSettings.shared.get(serverId) else {
            return nil
        }
        let savedCid = (origin.folderPath?.isEmpty == false ? origin.folderPath! : "0")
        let pickcode = origin.url ?? ""
        let prefix = Self.seriesPrefix(from: book.title)

        func matchIndex(in books: [Cloud115Item]) -> Int? {
            if let i = books.firstIndex(where: { item in
                if !pickcode.isEmpty && item.pickcode == pickcode { return true }
                if let oid = book.opdsId, oid == "cloud115:\(srv.id):\(item.id)" { return true }
                return false
            }) { return i }

            if let i = books.firstIndex(where: { item in
                let stem = (item.name as NSString).deletingPathExtension
                return stem.caseInsensitiveCompare(book.title) == .orderedSame
            }) { return i }

            // Handle padding mismatch like "학사신공 1권" vs "학사신공 01권.epub"
            let curNum = Self.volumeNumber(from: book.title)
            if !prefix.isEmpty, let curNum {
                return books.firstIndex(where: { item in
                    Self.seriesPrefix(from: item.name) == prefix && Self.volumeNumber(from: item.name) == curNum
                })
            }
            return nil
        }

        var candidateBooks: [Cloud115Item] = []
        var matchedIdx: Int?

        // 1. Try saved folder cid first (unless it's root "0")
        if savedCid != "0" {
            if let list = try? await Cloud115Client.shared.listFiles(cid: savedCid, cookie: srv.password) {
                let books = list.filter { !$0.isFolder && RemoteFileHelper.isBookName($0.name) }
                    .sorted { ShelfSearch.naturalCompare($0.name, $1.name) == .orderedAscending }
                if let idx = matchIndex(in: books) {
                    candidateBooks = books
                    matchedIdx = idx
                }
            }
        }

        // 2. Fallback: search by series prefix across 115 (fixes downloads started from search or folders > 200 items)
        if matchedIdx == nil && !prefix.isEmpty && prefix.count >= 2 {
            if let list = try? await Cloud115Client.shared.searchFiles(query: prefix, cid: "0", cookie: srv.password) {
                let books = list.filter { !$0.isFolder && RemoteFileHelper.isBookName($0.name) }
                    .sorted { ShelfSearch.naturalCompare($0.name, $1.name) == .orderedAscending }
                if let idx = matchIndex(in: books) {
                    let cur = books[idx]
                    // If we learned the real parent folder cid from search, list that folder first for exact siblings
                    if !cur.cid.isEmpty && cur.cid != "0",
                       let siblingList = try? await Cloud115Client.shared.listFiles(cid: cur.cid, cookie: srv.password) {
                        let siblings = siblingList.filter { !$0.isFolder && RemoteFileHelper.isBookName($0.name) }
                            .sorted { ShelfSearch.naturalCompare($0.name, $1.name) == .orderedAscending }
                        if let sIdx = matchIndex(in: siblings) {
                            candidateBooks = siblings
                            matchedIdx = sIdx
                        }
                    }
                    if matchedIdx == nil {
                        // Filter search results to the same series prefix so we never jump to unrelated files
                        let sameSeries = books.filter { Self.seriesPrefix(from: $0.name) == prefix }
                        if let sIdx = matchIndex(in: sameSeries) {
                            candidateBooks = sameSeries
                            matchedIdx = sIdx
                        }
                    }
                }
            }
        }

        guard let i = matchedIdx, i + 1 < candidateBooks.count else { return nil }
        let next = candidateBooks[i + 1]
        let nextCid = !next.cid.isEmpty ? next.cid : savedCid
        let oid = "cloud115:\(srv.id):\(next.id)"
        if let existing = AppDatabase.shared.findBookBySource(opdsId: oid, sourceUrl: nil),
           BookStore.shared.hasBookFiles(existing.id) {
            return .local(existing)
        }
        return .cloud115(server: srv, item: next, cid: nextCid, folderName: origin.title)
    }

    static func volumeNumber(from title: String) -> Int? {
        var s = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = s.lowercased()
        for ext in [".epub", ".cbz", ".cbr", ".zip", ".rar", ".pdf", ".txt"] {
            if lower.hasSuffix(ext) {
                s = String(s.dropLast(ext.count))
                break
            }
        }
        let pattern = #"(\d+)\s*(?:권|화|장|편|부|회)?\s*$"#
        guard let r = s.range(of: pattern, options: .regularExpression) else { return nil }
        let digits = s[r].filter { $0.isNumber }
        return Int(digits)
    }

    // MARK: - OPDS Resolver

    private func findNextOpds(for book: BookEntity, origin: BookOrigin) async -> NextVolumeCandidate? {
        guard let serverId = origin.serverId,
              let srv = ServerSettings.shared.get(serverId),
              let feedUrl = origin.url, !feedUrl.isEmpty else {
            return nil
        }
        do {
            let feed = try await OpdsClient(server: srv).fetch(url: feedUrl)
            let readable = feed.entries.filter { $0.readable != nil }
                .sorted { ShelfSearch.naturalCompare($0.title, $1.title) == .orderedAscending }
            let idx = readable.firstIndex { e in
                if let oid = book.opdsId, !oid.isEmpty, e.id == oid { return true }
                if let src = book.sourceUrl, !src.isEmpty, e.readable?.href == src { return true }
                return e.title.caseInsensitiveCompare(book.title) == .orderedSame
            }
            guard let i = idx, i + 1 < readable.count, let acq = readable[i + 1].readable else { return nil }
            let next = readable[i + 1]
            if let existing = AppDatabase.shared.findBookBySource(opdsId: next.id, sourceUrl: acq.href),
               BookStore.shared.hasBookFiles(existing.id) {
                return .local(existing)
            }
            return .opds(server: srv, feedUrl: feedUrl, entry: next, acqUrl: acq.href)
        } catch {
            return nil
        }
    }

    // MARK: - Meta Catalog Resolver

    private func findNextMeta(for book: BookEntity, origin: BookOrigin) async -> NextVolumeCandidate? {
        guard let serverId = origin.serverId,
              let srv = ServerSettings.shared.get(serverId),
              let libId = origin.libraryId,
              let seriesId = origin.seriesId,
              let seriesName = origin.title else {
            return nil
        }
        do {
            let client = MetaApiClient(server: srv)
            let list = try await client.seriesBooks(libraryId: libId, series: seriesName, seriesId: seriesId, format: nil)
                .sorted { ShelfSearch.naturalCompare($0.name, $1.name) == .orderedAscending }
            let idx = list.firstIndex { b in
                let oid = "meta:\(srv.id):\(b.id)"
                return oid == book.opdsId || b.name.caseInsensitiveCompare(book.title) == .orderedSame
            }
            guard let i = idx, i + 1 < list.count else { return nil }
            let next = list[i + 1]
            let oid = "meta:\(srv.id):\(next.id)"
            if let existing = AppDatabase.shared.findBookBySource(opdsId: oid, sourceUrl: nil),
               BookStore.shared.hasBookFiles(existing.id) {
                return .local(existing)
            }
            return .meta(server: srv, book: next, seriesName: seriesName, libraryId: libId, seriesId: seriesId)
        } catch {
            return nil
        }
    }

    // MARK: - Download / Open Candidate

    func prepare(_ candidate: NextVolumeCandidate, pinDownloaded: Bool = false) async throws -> NextVolumeTarget {
        switch candidate {
        case .local(let b):
            return .local(b)

        case .bookOasis(let server, let dbType, let book, let preferStream):
            let oid = BookOasisSyncHelper.opdsId(serverId: server.id, dbType: dbType, bookId: book.id)
            if let existing = AppDatabase.shared.findBookBySource(opdsId: oid, sourceUrl: nil),
               BookStore.shared.hasBookFiles(existing.id) {
                return .local(existing)
            }
            if preferStream && BookOasisSyncHelper.canStreamDirectly(book) {
                await MainActor.run {
                    BookOasisSyncHelper.registerStreamBook(server: server, dbType: dbType, book: book)
                }
                return .bookOasisStream(BookOasisStreamTarget(server: server, dbType: dbType, book: book))
            }
            let web = BookOasisWeb.of(server: server)
            let tmpURL = try await web.downloadBookToTemp(
                dbType: dbType,
                bookId: book.id,
                format: book.fileFormat,
                title: book.displayTitle
            )
            defer { try? FileManager.default.removeItem(at: tmpURL) }
            var coverData: Data?
            if let cov = book.coverImage, !cov.isEmpty {
                coverData = try? await web.bytes(cov)
            }
            let imported = try BookStore.shared.importBook(
                from: tmpURL,
                fileNameHint: tmpURL.lastPathComponent,
                titleHint: book.displayTitle,
                authorHint: book.seriesName ?? "",
                sourceUrl: web.absolute("/api/media/books/\(book.id)/download?type=\(dbType)"),
                opdsId: oid,
                pinned: pinDownloaded || !AppSettings.shared.bookOasisStreamMode,
                origin: BookOrigin(
                    type: "bookoasis",
                    serverId: server.id,
                    title: book.seriesName ?? server.name,
                    libraryId: book.libraryId.map(String.init),
                    folderPath: dbType
                ),
                coverData: coverData
            )
            return .local(imported)

        case .remote(let server, let file):
            let nextUrl = RemoteFactory.remoteURL(serverId: server.id, path: file.path)
            if let existing = AppDatabase.shared.findBookBySource(opdsId: nil, sourceUrl: nextUrl),
               BookStore.shared.hasBookFiles(existing.id) {
                return .local(existing)
            }
            let ext = (file.name as NSString).pathExtension.isEmpty ? "epub" : (file.name as NSString).pathExtension
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("nextvol_\(UUID().uuidString).\(ext)")
            defer { try? FileManager.default.removeItem(at: tmp) }
            let fs = try RemoteFactory.open(server: server)
            try await fs.download(path: file.path, to: tmp) { _, _ in }
            await fs.close()
            let folder = (file.path as NSString).deletingLastPathComponent
            let imported = try BookStore.shared.importBook(
                from: tmp,
                fileNameHint: file.name,
                titleHint: (file.name as NSString).deletingPathExtension,
                sourceUrl: nextUrl,
                pinned: pinDownloaded,
                origin: BookOrigin(
                    type: "remote",
                    serverId: server.id,
                    url: nextUrl,
                    title: (folder as NSString).lastPathComponent,
                    folderPath: folder
                )
            )
            return .local(imported)

        case .cloud115(let server, let item, let cid, let folderName):
            let oid = "cloud115:\(server.id):\(item.id)"
            if let existing = AppDatabase.shared.findBookBySource(opdsId: oid, sourceUrl: nil),
               BookStore.shared.hasBookFiles(existing.id) {
                return .local(existing)
            }
            let imported = try await Cloud115Client.shared.downloadAndImportBook(
                item: item,
                cookie: server.password,
                serverId: server.id,
                cid: cid,
                folderName: folderName,
                pinned: pinDownloaded
            )
            return .local(imported)

        case .opds(let server, let feedUrl, let entry, let acqUrl):
            if let existing = AppDatabase.shared.findBookBySource(opdsId: entry.id, sourceUrl: acqUrl),
               BookStore.shared.hasBookFiles(existing.id) {
                return .local(existing)
            }
            let ext = URL(string: acqUrl)?.pathExtension ?? ""
            let safeExt = ext.isEmpty ? "epub" : ext
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("nextopds_\(UUID().uuidString).\(safeExt)")
            defer { try? FileManager.default.removeItem(at: tmp) }
            _ = try await OpdsClient(server: server).downloadFile(url: acqUrl, to: tmp) { _, _ in }
            var coverData: Data?
            if let cov = entry.thumb {
                coverData = try? await OpdsClient(server: server).bytes(url: cov)
            }
            let imported = try BookStore.shared.importBook(
                from: tmp,
                fileNameHint: "\(entry.title).\(safeExt)",
                titleHint: entry.title,
                authorHint: entry.author ?? "",
                sourceUrl: acqUrl,
                opdsId: entry.id,
                pinned: pinDownloaded,
                origin: BookOrigin(type: "opds", serverId: server.id, url: feedUrl, title: entry.author ?? server.name),
                coverData: coverData
            )
            return .local(imported)

        case .meta(let server, let book, let seriesName, let libraryId, let seriesId):
            let oid = "meta:\(server.id):\(book.id)"
            if let existing = AppDatabase.shared.findBookBySource(opdsId: oid, sourceUrl: nil),
               BookStore.shared.hasBookFiles(existing.id) {
                return .local(existing)
            }
            let client = MetaApiClient(server: server)
            guard let dlUrl = client.downloadURL(for: book) else {
                throw NextVolumeError.downloadFailed("다운로드 URL을 찾을 수 없습니다.")
            }
            let ext = (book.fileFormat?.isEmpty == false ? book.fileFormat! : "epub").lowercased()
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("nextmeta_\(UUID().uuidString).\(ext)")
            defer { try? FileManager.default.removeItem(at: tmp) }
            _ = try await OpdsClient(server: server).downloadFile(url: dlUrl, to: tmp) { _, _ in }
            var coverData: Data?
            if let cov = client.coverURL(for: book.coverUrl) {
                coverData = try? await OpdsClient(server: server).bytes(url: cov)
            }
            let imported = try BookStore.shared.importBook(
                from: tmp,
                fileNameHint: book.fileName ?? "\(book.name).\(ext)",
                titleHint: book.name,
                authorHint: book.author ?? "",
                sourceUrl: dlUrl,
                opdsId: oid,
                pinned: pinDownloaded,
                origin: BookOrigin(
                    type: "meta",
                    serverId: server.id,
                    title: seriesName,
                    libraryId: libraryId,
                    seriesId: seriesId
                ),
                coverData: coverData
            )
            return .local(imported)
        }
    }

    func prefetchIfNeeded(_ candidate: NextVolumeCandidate?) {
        guard AppSettings.shared.prefetchNextVolume,
              let candidate,
              !candidate.isLocal,
              !candidate.isStream else {
            return
        }
        Task.detached(priority: .utility) {
            _ = try? await self.prepare(candidate, pinDownloaded: false)
        }
    }
}
