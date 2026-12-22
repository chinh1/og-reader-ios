import AVFoundation
import Foundation

final class BookOasisWeb {
    let server: Server
    let base: String
    let session: URLSession
    let cookieStorage: HTTPCookieStorage

    private static var cache: [String: BookOasisWeb] = [:]
    private static let lock = NSLock()

    static func of(server: Server) -> BookOasisWeb {
        let key = "\(server.id)|\(server.url)|\(server.username)|\(server.password)"
        lock.lock(); defer { lock.unlock() }
        if let existing = cache[key] { return existing }
        let inst = BookOasisWeb(server: server)
        cache[key] = inst
        return inst
    }

    private var loggedIn = false

    private init(server: Server) {
        self.server = server
        let rawUrl = server.url.trimmingCharacters(in: .whitespacesAndNewlines)
        let withScheme = (rawUrl.contains("://") || rawUrl.isEmpty) ? rawUrl : "https://\(rawUrl)"
        if var comps = URLComponents(string: withScheme) {
            if let r = comps.path.range(of: "/opds") {
                comps.path = String(comps.path[..<r.lowerBound])
            }
            comps.query = nil
            comps.fragment = nil
            var s = comps.string ?? withScheme
            while s.hasSuffix("/") { s.removeLast() }
            self.base = s
        } else {
            self.base = withScheme.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }

        let cfg = URLSessionConfiguration.ephemeral
        let storage = cfg.httpCookieStorage ?? HTTPCookieStorage.shared
        storage.cookieAcceptPolicy = .always
        cfg.httpCookieStorage = storage
        cfg.httpCookieAcceptPolicy = .always
        cfg.httpShouldSetCookies = true
        self.cookieStorage = storage
        self.session = URLSession(configuration: cfg)
    }

    func absolute(_ path: String) -> String {
        if path.hasPrefix("http://") || path.hasPrefix("https://") { return path }
        return base + (path.hasPrefix("/") ? path : "/\(path)")
    }

    func ensureLogin() async throws {
        if loggedIn { return }
        try await login()
    }

    func relogin() async throws {
        loggedIn = false
        try await login()
    }

    func login() async throws {
        guard let url = URL(string: "\(base)/login") else {
            throw HttpError(statusCode: 0, message: "서버 주소가 올바르지 않습니다")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let body: [String: Any] = [
            "username": server.username,
            "password": server.password,
            "remember_me": true
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw HttpError(statusCode: 0, message: "북오아시스 로그인 응답 없음")
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        let ok = (200..<300).contains(http.statusCode) && !text.contains("\"success\":false") && !text.contains("\"success\": false")
        if !ok {
            throw HttpError(statusCode: http.statusCode, message: "북오아시스 로그인 실패: 아이디·비밀번호를 확인하세요")
        }
        if let headers = http.allHeaderFields as? [String: String], let respUrl = http.url ?? req.url {
            for c in HTTPCookie.cookies(withResponseHeaderFields: headers, for: respUrl) {
                cookieStorage.setCookie(c)
            }
        }
        loggedIn = true
    }

    func getJSON(_ path: String, params: [String: String?] = [:]) async throws -> [String: Any] {
        try await ensureLogin()
        guard var comps = URLComponents(string: "\(base)\(path)") else {
            throw HttpError(statusCode: 0, message: "잘못된 경로: \(path)")
        }
        let items = params.compactMap { k, v -> URLQueryItem? in
            guard let v, !v.isEmpty else { return nil }
            return URLQueryItem(name: k, value: v)
        }
        if !items.isEmpty { comps.queryItems = items }
        guard let url = comps.url else { throw URLError(.badURL) }

        for attempt in 0..<2 {
            var req = URLRequest(url: url)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw HttpError(statusCode: 0, message: "응답 없음") }
            if http.statusCode == 401 && attempt == 0 {
                loggedIn = false
                try await login()
                continue
            }
            guard (200..<300).contains(http.statusCode) else {
                throw HttpError(statusCode: http.statusCode, message: "북오아시스 오류 (\(http.statusCode))")
            }
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw HttpError(statusCode: 0, message: "JSON 형식 오류")
            }
            if let ok = obj["success"] as? Bool, !ok {
                throw HttpError(statusCode: 0, message: (obj["error"] as? String) ?? "북오아시스 오류")
            }
            return obj
        }
        throw HttpError(statusCode: 401, message: "북오아시스 로그인이 필요합니다")
    }

    func postJSON(_ path: String, body: [String: Any]) async throws -> [String: Any] {
        try await ensureLogin()
        guard let url = URL(string: "\(base)\(path)") else { throw URLError(.badURL) }
        for attempt in 0..<2 {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw HttpError(statusCode: 0, message: "응답 없음") }
            if http.statusCode == 401 && attempt == 0 {
                loggedIn = false
                try await login()
                continue
            }
            return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        }
        return [:]
    }

    func bytes(_ pathOrUrl: String) async throws -> Data {
        try await ensureLogin()
        let abs = absolute(pathOrUrl)
        let encoded = abs.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? abs
        guard let url = URL(string: abs) ?? URL(string: encoded) else { throw URLError(.badURL) }
        let (data, resp) = try await session.data(from: url)
        guard let http = resp as? HTTPURLResponse else {
            throw HttpError(statusCode: 0, message: "다운로드 실패")
        }
        if http.statusCode == 401 {
            try await relogin()
            let (d2, r2) = try await session.data(from: url)
            guard let h2 = r2 as? HTTPURLResponse, (200..<300).contains(h2.statusCode) else {
                throw HttpError(statusCode: (r2 as? HTTPURLResponse)?.statusCode ?? 0, message: "다운로드 실패")
            }
            return d2
        }
        guard (200..<300).contains(http.statusCode) else {
            throw HttpError(statusCode: http.statusCode, message: "다운로드 실패 (\(http.statusCode))")
        }
        return data
    }

    static func coverPath(_ raw: String?) -> String? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if s.hasPrefix("http://") || s.hasPrefix("https://") { return s }
        if !s.hasPrefix("/") {
            s = s.hasPrefix("covers/") ? "/\(s)" : "/covers/\(s)"
        }
        return s
    }

    func cookiesForStreaming(url: URL) -> [HTTPCookie] {
        let list = cookieStorage.cookies(for: url) ?? []
        if !list.isEmpty { return list }
        return HTTPCookieStorage.shared.cookies(for: url) ?? []
    }

    func makeDelegateSession(_ delegate: URLSessionDataDelegate) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = cookieStorage
        cfg.httpCookieAcceptPolicy = .always
        cfg.httpShouldSetCookies = true
        return URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
    }

    func downloadToTemp(_ pathOrUrl: String, trackId: Int) async throws -> URL {
        try await ensureLogin()
        guard let url = URL(string: absolute(pathOrUrl)) else { throw URLError(.badURL) }

        func fetchOnce() async throws -> (URL, HTTPURLResponse) {
            var req = URLRequest(url: url)
            req.timeoutInterval = 120
            let (tmp, resp) = try await session.download(for: req)
            guard let http = resp as? HTTPURLResponse else {
                try? FileManager.default.removeItem(at: tmp)
                throw HttpError(statusCode: 0, message: "오디오 다운로드 응답 없음")
            }
            return (tmp, http)
        }

        var (tmp, http) = try await fetchOnce()
        let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if http.statusCode == 401 || ct.contains("text/html") {
            try? FileManager.default.removeItem(at: tmp)
            try await relogin()
            (tmp, http) = try await fetchOnce()
        }
        guard (200..<300).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: tmp)
            throw HttpError(statusCode: http.statusCode, message: "오디오 받기 오류 (\(http.statusCode))")
        }

        let cd = http.value(forHTTPHeaderField: "Content-Disposition")
        Mp4Headers.dropProtectionHeaders(inFileAt: tmp)
        let fh = try FileHandle(forReadingFrom: tmp)
        let head = try fh.read(upToCount: 64) ?? Data()
        try? fh.close()

        let mime = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let ext = Mp4Headers.sniffExtension(head, mimeType: mime, contentDisposition: cd)
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("ogstream_\(trackId)_\(UUID().uuidString.prefix(6)).\(ext)")
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

    // MARK: - BookOasis Audiobook API

    func libraries() async throws -> [AudioLibrary] {
        let obj = try await getJSON("/api/media/libraries", params: ["type": "audiobook"])
        let arr = (obj["libraries"] as? [[String: Any]])
            ?? (obj.values.compactMap { $0 as? [[String: Any]] }.first)
            ?? []
        return arr.compactMap { l in
            guard let id = Self.str(l, "id") else { return nil }
            return AudioLibrary(id: id, name: Self.str(l, "name") ?? id)
        }
    }

    func list(libraryId: String, search: String?, sort: AudioSort, desc: Bool, page: Int) async throws -> (items: [AudioItem], hasMore: Bool, total: Int?) {
        let obj = try await getJSON("/api/media/list", params: [
            "type": "audiobook",
            "library_id": libraryId,
            "search": search,
            "sort": sort.api(desc: desc),
            "page": "\(page)",
            "limit": "40"
        ])
        let arr: [[String: Any]] = (["items", "series", "data", "list", "books", "audiobooks", "results", "records"].compactMap { obj[$0] as? [[String: Any]] }.first)
            ?? (obj.first(where: { k, v in
                k != "kinds" && k != "libraries" && (v is [[String: Any]])
            })?.value as? [[String: Any]])
            ?? []
        let items: [AudioItem] = arr.compactMap { o in
            guard let title = Self.str(o, "display_name", "series_alias", "series_name", "title", "name") else { return nil }
            return AudioItem(
                id: Self.int(o, "representative_book_id", "audiobook_id", "book_id", "id", "first_book_id"),
                title: title,
                author: Self.str(o, "author", "artist"),
                libraryId: Self.str(o, "library_id") ?? Self.str(o, "series_key")?.split(separator: ":").first.map(String.init),
                cover: Self.coverPath(Self.str(o, "cover_image", "cover", "cover_url", "thumbnail")),
                progress: Self.dbl(o, "total_progress_pct", "progress_pct", "progress"),
                completed: (Self.int(o, "is_completed") ?? 0) != 0,
                added: Self.str(o, "latest_added"),
                folder: Self.str(o, "anchor_dir")
            )
        }
        let hasMore = (obj["has_more"] as? Bool) ?? (items.count >= 40)
        let pg = obj["pagination"] as? [String: Any]
        let total = Self.int(obj, "total", "total_count", "totalCount", "count") ?? pg.flatMap { Self.int($0, "total", "total_count", "count") }
        return (items, hasMore, total)
    }

    func detail(aid: Int?, title: String, libraryId: String?) async throws -> (book: AudioBook, summary: String?, percent: Double, completed: Bool) {
        let obj = try await getJSON("/api/media/detail", params: [
            "type": "audiobook",
            "series": title,
            "library_id": libraryId ?? "all",
            "representative_book_id": aid.map { "\($0)" }
        ])
        let meta = (obj["meta"] as? [String: Any]) ?? [:]
        let booksArr = (obj["books"] as? [[String: Any]]) ?? []
        let tracks: [AudioTrack] = booksArr.compactMap { t in
            guard let tid = Self.int(t, "id") else { return nil }
            let rawTitle = Self.str(t, "title", "track_code") ?? "\(Self.int(t, "track_number") ?? tid)"
            let cleaned = rawTitle.replacingOccurrences(of: #"\.(mp3|m4b|m4a|flac|aac|wav|ogg|opus|wma)$"#, with: "", options: [.regularExpression, .caseInsensitive])
            return AudioTrack(id: tid, title: cleaned, durationSec: Self.dbl(t, "duration") ?? 0)
        }
        let resolvedId = Self.int(meta, "id") ?? aid ?? 0
        let cover = Self.coverPath(Self.str(meta, "cover_image")).map { absolute($0) }
        let book = AudioBook(
            id: resolvedId,
            title: Self.str(meta, "series_alias", "series_name") ?? title,
            author: Self.str(meta, "author"),
            coverUrl: cover,
            tracks: tracks,
            startTrackId: Self.int(meta, "current_track_id"),
            startSeconds: Self.dbl(meta, "current_time") ?? 0,
            serverId: server.id,
            libraryId: libraryId
        )
        let summary = Self.str(meta, "summary")
        let pct = Self.dbl(meta, "total_progress_pct") ?? 0
        let completed = (Self.int(meta, "is_completed") ?? 0) != 0
        return (book, summary == "등록된 설명이 없습니다." ? nil : summary, pct, completed)
    }

    func syncProgress(audiobookId: Int, trackId: Int, seconds: Double, rate: Double, percent: Double, completed: Bool) async {
        var payload: [String: Any] = [
            "current_track_id": trackId,
            "current_time": seconds,
            "playback_rate": rate,
            "total_progress_pct": completed ? 100.0 : percent
        ]
        if completed { payload["is_completed"] = 1 }
        _ = try? await postJSON("/api/media/audiobooks/\(audiobookId)/progress", body: payload)
    }

    private static func str(_ o: [String: Any], _ keys: String...) -> String? {
        for k in keys {
            if let s = o[k] as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty, s != "-" {
                return s
            }
            if let n = o[k] as? NSNumber {
                return n.stringValue
            }
        }
        return nil
    }

    private static func int(_ o: [String: Any], _ keys: String...) -> Int? {
        for k in keys {
            if let n = o[k] as? NSNumber { return n.intValue }
            if let s = o[k] as? String, let v = Int(s) { return v }
        }
        return nil
    }

    private static func dbl(_ o: [String: Any], _ keys: String...) -> Double? {
        for k in keys {
            if let n = o[k] as? NSNumber { return n.doubleValue }
            if let s = o[k] as? String, let v = Double(s) { return v }
        }
        return nil
    }

    private static func boolVal(_ o: [String: Any], _ keys: String...) -> Bool {
        for k in keys {
            if let b = o[k] as? Bool { return b }
            if let n = o[k] as? NSNumber { return n.intValue != 0 }
            if let s = o[k] as? String { return s == "1" || s.lowercased() == "true" }
        }
        return false
    }

    // MARK: - BookOasis Media Library API (Direct Web API)

    func mediaLibraries(dbType: String = "general") async throws -> [BookOasisLibrary] {
        let obj = try await getJSON("/api/media/libraries", params: ["type": dbType])
        let arr = (obj["libraries"] as? [[String: Any]]) ?? (obj["data"] as? [[String: Any]]) ?? []
        return arr.compactMap { o in
            guard let id = Self.int(o, "id") else { return nil }
            return BookOasisLibrary(
                id: id,
                name: (o["name"] as? String) ?? "라이브러리 \(id)",
                contentKind: (o["content_kind"] as? String) ?? "unspecified",
                contentKindName: (o["content_kind_name"] as? String) ?? ""
            )
        }
    }

    func mediaList(
        dbType: String = "general",
        libraryId: String = "home",
        search: String = "",
        page: Int = 1,
        limit: Int = 40,
        sort: String = "date_desc"
    ) async throws -> (series: [BookOasisSeries], hasMore: Bool) {
        let obj = try await getJSON("/api/media/list", params: [
            "type": dbType,
            "library_id": libraryId,
            "search": search.isEmpty ? nil : search,
            "page": String(page),
            "limit": String(limit),
            "sort": sort
        ])
        let arr = (obj["series"] as? [[String: Any]]) ?? []
        let items: [BookOasisSeries] = arr.compactMap { o in
            let name = (o["series_name"] as? String) ?? (o["name"] as? String) ?? ""
            guard !name.isEmpty else { return nil }
            let libId = Self.int(o, "library_id") ?? 0
            return BookOasisSeries(
                seriesName: name,
                libraryId: libId,
                author: (o["author"] as? String) ?? "",
                publisher: (o["publisher"] as? String) ?? "",
                booksCount: Self.int(o, "has_books_count", "book_count") ?? 1,
                isFavorite: Self.boolVal(o, "is_favorite"),
                coverImage: Self.coverPath(o["cover_image"] as? String),
                fileFormat: ((o["file_format"] as? String) ?? (o["format"] as? String) ?? "").lowercased()
            )
        }
        let hasMore = Self.boolVal(obj, "has_more")
        return (items, hasMore)
    }

    func mediaHistory(dbType: String = "general") async throws -> [BookOasisBook] {
        let obj = try await getJSON("/api/media/history", params: ["type": dbType])
        let arr = (obj["books"] as? [[String: Any]]) ?? []
        return arr.compactMap { Self.parseMediaBook($0) }
    }

    func mediaRecentlyAdded(dbType: String = "general") async throws -> [BookOasisBook] {
        let obj = try await getJSON("/api/media/recently-added", params: ["type": dbType])
        let arr = (obj["books"] as? [[String: Any]]) ?? (obj["series"] as? [[String: Any]]) ?? []
        return arr.compactMap { Self.parseMediaBook($0) }
    }

    func mediaDetail(dbType: String = "general", series: String, libraryId: String) async throws -> [BookOasisBook] {
        let obj = try await getJSON("/api/media/detail", params: [
            "type": dbType,
            "series": series,
            "library_id": libraryId
        ])
        let arr = (obj["books"] as? [[String: Any]]) ?? []
        return arr.compactMap { Self.parseMediaBook($0, fallbackSeries: series) }
    }

    func toggleBookFavorite(dbType: String = "general", bookId: Int) async throws -> Bool {
        let obj = try await postJSON("/api/media/books/\(bookId)/favorite", body: ["db_type": dbType, "type": dbType])
        return Self.boolVal(obj, "is_favorite", "favorite")
    }

    func toggleSeriesFavorite(dbType: String = "general", series: String, libraryId: Int) async throws -> Bool {
        let obj = try await postJSON("/api/media/series/favorite", body: [
            "db_type": dbType,
            "type": dbType,
            "series_name": series,
            "library_id": libraryId
        ])
        return Self.boolVal(obj, "is_favorite", "favorite")
    }

    func getProgressState(dbType: String = "general", bookId: Int) async throws -> BookOasisProgressState? {
        let obj = try await getJSON("/api/media/progress-state", params: [
            "db_type": dbType,
            "book_id": String(bookId)
        ])
        guard let st = obj["state"] as? [String: Any] else { return nil }
        let pageIdx = Self.int(st, "page_idx", "pages_read", "current_page") ?? 0
        let totalPages = Self.int(st, "total_pages") ?? 0
        let completed = Self.boolVal(st, "is_completed")
        let explicitProg = Self.dbl(st, "progress", "percentage").map { Float($0 > 1 ? $0 / 100.0 : $0) }
        let computed = totalPages > 0 ? min(1, max(0, Float(pageIdx) / Float(totalPages))) : 0
        return BookOasisProgressState(
            bookId: bookId,
            pageIdx: pageIdx,
            totalPages: totalPages,
            progress: completed ? 1.0 : (explicitProg ?? computed),
            isCompleted: completed,
            epubSession: st["epub_session"] as? String
        )
    }

    func saveProgress(
        dbType: String = "general",
        bookId: Int,
        pageIdx: Int,
        totalPages: Int,
        epubSession: String? = nil,
        flush: Bool = false
    ) async {
        var body: [String: Any] = [
            "db_type": dbType,
            "book_id": bookId,
            "page_idx": max(0, pageIdx),
            "total_pages": max(1, totalPages),
            "flush_immediately": flush
        ]
        if let epubSession, !epubSession.isEmpty {
            body["epub_session"] = epubSession
        }
        _ = try? await postJSON("/api/media/progress", body: body)
    }

    func readerInfo(dbType: String = "general", bookId: Int) async throws -> (totalPages: Int, pagesRead: Int) {
        let obj = try await getJSON("/api/media/books/\(bookId)/reader-info", params: ["type": dbType])
        let b = (obj["book"] as? [String: Any]) ?? obj
        let tot = Self.int(b, "total_pages") ?? 0
        let read = Self.int(b, "pages_read", "page_idx") ?? 0
        return (tot, read)
    }

    func streamComicPageData(dbType: String = "general", bookId: Int, page: Int) async throws -> Data {
        try await bytes("/api/media/stream?book_id=\(bookId)&page_idx=\(max(0, page))&db_type=\(dbType)")
    }

    func streamPdfToTemp(dbType: String = "general", bookId: Int, onProgress: ((Int64, Int64) -> Void)? = nil) async throws -> URL {
        try await ensureLogin()
        guard let url = URL(string: absolute("/api/media/pdf?book_id=\(bookId)&db_type=\(dbType)")) else {
            throw URLError(.badURL)
        }
        func fetchOnce() async throws -> (URL, HTTPURLResponse) {
            var req = URLRequest(url: url)
            req.timeoutInterval = 300
            let (tmp, resp) = try await BookOasisFileDownloader.download(req, cookieStorage: cookieStorage, onProgress: onProgress)
            guard let http = resp as? HTTPURLResponse else {
                try? FileManager.default.removeItem(at: tmp)
                throw HttpError(statusCode: 0, message: "PDF 응답 없음")
            }
            return (tmp, http)
        }
        var (tmp, http) = try await fetchOnce()
        let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if http.statusCode == 401 || ct.contains("text/html") {
            try? FileManager.default.removeItem(at: tmp)
            try await relogin()
            (tmp, http) = try await fetchOnce()
        }
        guard (200..<300).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: tmp)
            throw HttpError(statusCode: http.statusCode, message: "PDF 불러오기 오류 (\(http.statusCode))")
        }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("bo_pdf_\(bookId)_\(UUID().uuidString.prefix(6)).pdf")
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

    func downloadBookToTemp(dbType: String = "general", bookId: Int, format: String, title: String) async throws -> URL {
        try await ensureLogin()
        let fmt = format.lowercased()
        let path: String
        if ["epub", "pdf", "txt"].contains(fmt) {
            path = "/api/media/books/\(bookId)/download?type=\(dbType)"
        } else {
            path = "/opds/download/\(dbType)/\(bookId)"
        }
        guard let url = URL(string: absolute(path)) else { throw URLError(.badURL) }

        func fetchOnce() async throws -> (URL, HTTPURLResponse) {
            var req = URLRequest(url: url)
            req.timeoutInterval = 180
            let (tmp, resp) = try await session.download(for: req)
            guard let http = resp as? HTTPURLResponse else {
                try? FileManager.default.removeItem(at: tmp)
                throw HttpError(statusCode: 0, message: "서버 응답 없음")
            }
            return (tmp, http)
        }

        var (tmp, http) = try await fetchOnce()
        let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if http.statusCode == 401 || ct.contains("text/html") {
            try? FileManager.default.removeItem(at: tmp)
            try await relogin()
            (tmp, http) = try await fetchOnce()
        }
        guard (200..<300).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: tmp)
            throw HttpError(statusCode: http.statusCode, message: "다운로드 오류 (\(http.statusCode))")
        }

        let ext: String
        if fmt == "imgdir" || fmt == "cbz" || fmt == "zip" || fmt == "cbr" || fmt == "rar" {
            ext = (fmt == "imgdir") ? "zip" : fmt
        } else if !fmt.isEmpty {
            ext = fmt
        } else {
            ext = "epub"
        }
        let safeTitle = title
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("bo_\(bookId)_\(safeTitle).\(ext)")
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

    private static func parseMediaBook(_ o: [String: Any], fallbackSeries: String? = nil) -> BookOasisBook? {
        guard let id = Self.int(o, "id", "book_id") else { return nil }
        let title = (o["title"] as? String) ?? (o["series_name"] as? String) ?? "도서 \(id)"
        let fmt = ((o["file_format"] as? String) ?? (o["format"] as? String) ?? "epub").lowercased()
        return BookOasisBook(
            id: id,
            title: title,
            titleAlias: o["title_alias"] as? String,
            seriesName: (o["series_name"] as? String) ?? fallbackSeries,
            libraryId: Self.int(o, "library_id"),
            fileFormat: fmt,
            totalPages: Self.int(o, "total_pages") ?? 0,
            pagesRead: Self.int(o, "pages_read", "page_idx") ?? 0,
            isCompleted: Self.boolVal(o, "is_completed"),
            isFavorite: Self.boolVal(o, "is_favorite"),
            coverImage: Self.coverPath(o["cover_image"] as? String),
            lastReadAt: o["last_read_at"] as? String
        )
    }

    // MARK: - BookOasis Video Course API

    func videoLibraries() async throws -> [BookOasisLibrary] {
        try await mediaLibraries(dbType: "video")
    }

    func videos(libraryId: Int) async throws -> [BookOasisVideo] {
        let obj = try await getJSON("/api/media/videos", params: ["library_id": String(libraryId)])
        let arr = (obj["videos"] as? [[String: Any]]) ?? []
        return arr.compactMap { o in
            guard let id = Self.int(o, "id") else { return nil }
            return BookOasisVideo(
                id: id,
                title: (o["title"] as? String) ?? "강좌 \(id)",
                libraryId: Self.int(o, "library_id") ?? libraryId,
                episodeCount: Self.int(o, "episode_count", "episodes_count") ?? 0
            )
        }
    }

    func videoDetail(vid: Int) async throws -> [BookOasisVideoEpisode] {
        let obj = try await getJSON("/api/media/videos/\(vid)")
        let arr = (obj["episodes"] as? [[String: Any]]) ?? []
        return arr.compactMap { o in
            guard let id = Self.int(o, "id") else { return nil }
            return BookOasisVideoEpisode(
                id: id,
                title: (o["title"] as? String) ?? (o["filename"] as? String) ?? "에피소드 \(id)",
                duration: Self.dbl(o, "duration") ?? 0
            )
        }
    }

    func videoStreamAsset(vid: Int, episodeId: Int) async throws -> AVURLAsset {
        try await ensureLogin()
        guard let url = URL(string: absolute("/api/media/videos/\(vid)/episodes/\(episodeId)/stream")) else {
            throw URLError(.badURL)
        }
        let cookies = cookiesForStreaming(url: url)
        return AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: cookies])
    }

    func getVideoProgress(vid: Int) async -> (episodeId: Int?, currentTime: Double) {
        guard let obj = try? await getJSON("/api/media/videos/\(vid)/progress") else { return (nil, 0) }
        let p = (obj["progress"] as? [String: Any]) ?? obj
        return (Self.int(p, "current_episode_id", "episode_id"), Self.dbl(p, "current_time") ?? 0)
    }

    func saveVideoProgress(vid: Int, episodeId: Int, currentTime: Double, completed: Bool = false) async {
        _ = try? await postJSON("/api/media/videos/\(vid)/progress", body: [
            "current_episode_id": episodeId,
            "current_time": max(0, currentTime),
            "playback_rate": 1.0,
            "is_completed": completed
        ])
    }
}

enum AudioSort: String, CaseIterable, Identifiable {
    case name = "이름"
    case folder = "폴더 이름"
    case added = "추가한 날짜"

    var id: String { rawValue }

    func api(desc: Bool) -> String {
        switch self {
        case .name: return desc ? "desc" : "asc"
        case .folder: return desc ? "folder_desc" : "folder_asc"
        case .added: return desc ? "date_desc" : "date_asc"
        }
    }
}

private final class BookOasisFileDownloader: NSObject, URLSessionDownloadDelegate {
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var onProgress: ((Int64, Int64) -> Void)?
    private var downloadedTmp: URL?
    private var lastUpdate = Date.distantPast

    static func download(_ req: URLRequest, cookieStorage: HTTPCookieStorage, onProgress: ((Int64, Int64) -> Void)?) async throws -> (URL, URLResponse) {
        let del = BookOasisFileDownloader()
        del.onProgress = onProgress
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = cookieStorage
        cfg.httpCookieAcceptPolicy = .always
        cfg.httpShouldSetCookies = true
        let session = URLSession(configuration: cfg, delegate: del, delegateQueue: nil)
        return try await withCheckedThrowingContinuation { cont in
            del.continuation = cont
            session.downloadTask(with: req).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let now = Date()
        if now.timeIntervalSince(lastUpdate) >= 0.2 {
            lastUpdate = now
            onProgress?(totalBytesWritten, totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let safeTmp = FileManager.default.temporaryDirectory.appendingPathComponent("bo_dl_\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: safeTmp)
            downloadedTmp = safeTmp
        } catch {
            downloadedTmp = nil
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        guard let cont = continuation else { return }
        continuation = nil
        if let error {
            if let tmp = downloadedTmp { try? FileManager.default.removeItem(at: tmp) }
            cont.resume(throwing: error)
        } else if let tmp = downloadedTmp, let resp = task.response {
            cont.resume(returning: (tmp, resp))
        } else {
            cont.resume(throwing: URLError(.unknown))
        }
    }
}
