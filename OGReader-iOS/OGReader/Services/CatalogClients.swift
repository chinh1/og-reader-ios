import Foundation

protocol CatalogSource {
    var server: Server { get }
    var filtersFormats: Bool { get }
    var searchesBooks: Bool { get }
    func libraries() async throws -> [MetaLibrary]
    func series(libraryId: String?, query: String?, sort: String, page: Int, format: String?) async throws -> MetaPage<MetaSeries>
    func books(libraryId: String?, query: String?, sort: String, page: Int, format: String?) async throws -> MetaPage<MetaBook>
    func seriesBooks(libraryId: String?, series: String, seriesId: Int64?, format: String?) async throws -> [MetaBook]
    func bookDetail(id: Int64) async throws -> MetaBook
    func downloadURL(for book: MetaBook) -> String?
    func coverURL(for path: String?) -> String?
    func coverData(for url: String) async throws -> Data
}

// MARK: - oasis-meta Sidecar Client

final class MetaApiClient: CatalogSource {
    let server: Server
    var filtersFormats: Bool { true }
    var searchesBooks: Bool { true }

    private let base: String
    private let db: String

    init(server: Server) {
        self.server = server
        self.base = server.metaUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.db = server.metaDb
    }

    private func makeURL(_ path: String, params: [String: String?] = [:]) throws -> URL {
        guard var comps = URLComponents(string: base + path) else {
            throw HttpError(statusCode: 0, message: "메타 API 주소가 올바르지 않습니다")
        }
        var items = [URLQueryItem(name: "db", value: db)]
        for (k, v) in params {
            if let v, !v.isEmpty {
                items.append(URLQueryItem(name: k, value: v))
            }
        }
        comps.queryItems = items
        guard let url = comps.url else {
            throw HttpError(statusCode: 0, message: "메타 API 주소 오류")
        }
        return url
    }

    private func fetchJSON<T: Decodable>(_ type: T.Type, path: String, params: [String: String?] = [:]) async throws -> T {
        let url = try makeURL(path, params: params)
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if !server.username.isEmpty {
            let cred = Data("\(server.username):\(server.password)".utf8).base64EncodedString()
            req.setValue("Basic \(cred)", forHTTPHeaderField: "Authorization")
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw HttpError(statusCode: 0, message: "메타 API 응답 없음")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw HttpError(statusCode: http.statusCode, message: "메타 API 오류 (\(http.statusCode))")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private struct LibrariesResp: Codable { var items: [MetaLibrary] = [] }

    func libraries() async throws -> [MetaLibrary] {
        let r: LibrariesResp = try await fetchJSON(LibrariesResp.self, path: "/libraries")
        return r.items
    }

    func series(libraryId: String?, query: String?, sort: String, page: Int, format: String?) async throws -> MetaPage<MetaSeries> {
        try await fetchJSON(
            MetaPage<MetaSeries>.self,
            path: "/series",
            params: ["library_id": libraryId, "format": format, "q": query, "sort": sort, "page": "\(page)", "limit": "36"]
        )
    }

    func books(libraryId: String?, query: String?, sort: String, page: Int, format: String?) async throws -> MetaPage<MetaBook> {
        try await fetchJSON(
            MetaPage<MetaBook>.self,
            path: "/books",
            params: ["library_id": libraryId, "format": format, "q": query, "sort": sort, "page": "\(page)", "limit": "60"]
        )
    }

    func seriesBooks(libraryId: String?, series: String, seriesId: Int64?, format: String?) async throws -> [MetaBook] {
        let p: MetaPage<MetaBook> = try await fetchJSON(
            MetaPage<MetaBook>.self,
            path: "/books",
            params: ["library_id": libraryId, "series": series, "format": format, "sort": "name_asc", "page": "1", "limit": "500"]
        )
        return p.items
    }

    func bookDetail(id: Int64) async throws -> MetaBook {
        try await fetchJSON(MetaBook.self, path: "/books/\(id)")
    }

    func downloadURL(for book: MetaBook) -> String? {
        guard let p = book.downloadPath, let baseURL = URL(string: server.url) else { return nil }
        return URL(string: p, relativeTo: baseURL)?.absoluteURL.absoluteString
    }

    func coverURL(for path: String?) -> String? {
        guard let path, !path.isEmpty, let baseURL = URL(string: server.url) else { return nil }
        return URL(string: path, relativeTo: baseURL)?.absoluteURL.absoluteString
    }

    func coverData(for url: String) async throws -> Data {
        try await OpdsClient(server: server).bytes(url: url)
    }
}

// MARK: - Kavita REST Client

final class KavitaApiClient: CatalogSource {
    let server: Server
    var filtersFormats: Bool { false }
    var searchesBooks: Bool { false }

    private let base: String
    private var jwtToken: String?

    init(server: Server) {
        self.server = server
        self.base = server.url.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func makeReq(path: String, params: [String: String] = [:], method: String = "GET", body: Data? = nil) throws -> URLRequest {
        guard var comps = URLComponents(string: base + path) else {
            throw HttpError(statusCode: 0, message: "Kavita 주소가 올바르지 않습니다")
        }
        if !params.isEmpty {
            comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = comps.url else { throw HttpError(statusCode: 0, message: "Kavita URL 오류") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 25
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(server.password, forHTTPHeaderField: "x-api-key")
        if let tok = jwtToken {
            req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.httpBody = body
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    private func perform(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var (data, resp) = try await URLSession.shared.data(for: req)
        guard var http = resp as? HTTPURLResponse else { throw HttpError(statusCode: 0, message: "응답 오류") }
        if http.statusCode == 401 && jwtToken == nil {
            if let tok = await authenticate() {
                jwtToken = tok
                var retry = req
                retry.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
                (data, resp) = try await URLSession.shared.data(for: retry)
                if let h2 = resp as? HTTPURLResponse { http = h2 }
            }
        }
        guard (200..<300).contains(http.statusCode) else {
            let msg: String
            switch http.statusCode {
            case 401: msg = "Kavita Auth Key가 맞지 않습니다 (401)"
            case 403: msg = "Kavita 다운로드 권한이 없습니다 (403)"
            case 404: msg = "찾을 수 없습니다 (404)"
            default: msg = "Kavita 오류 (\(http.statusCode))"
            }
            throw HttpError(statusCode: http.statusCode, message: msg)
        }
        return (data, http)
    }

    private func authenticate() async -> String? {
        guard let req = try? makeReq(path: "/api/Plugin/authenticate", params: ["apiKey": server.password, "pluginName": "OGReader"], method: "POST"),
              let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["token"] as? String
    }

    func version() async throws -> String {
        let req = try makeReq(path: "/api/Plugin/version", params: ["apiKey": server.password])
        let (data, _) = try await perform(req)
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\" \n\r")) ?? ""
    }

    private struct KLib: Codable { var id: Int; var name: String? }
    private struct KSeries: Codable {
        var id: Int64
        var name: String?
        var libraryId: Int?
        var created: String?
        var lastChapterAdded: String?
        var lastChapterAddedUtc: String?
        var hasCoverImage: Bool?
        var coverImage: String?
    }
    private struct KFile: Codable { var filePath: String?; var bytes: Int64?; var format: Int?; var extensionName: String?
        enum CodingKeys: String, CodingKey { case filePath, bytes, format; case extensionName = "extension" }
    }
    private struct KPerson: Codable { var name: String? }
    private struct KTag: Codable { var title: String? }
    private struct KChapter: Codable {
        var id: Int64; var range: String?; var minNumber: Double?; var maxNumber: Double?
        var sortOrder: Double?; var pages: Int?; var isSpecial: Bool?
        var title: String?; var titleName: String?; var summary: String?; var isbn: String?
        var releaseDate: String?; var createdUtc: String?; var files: [KFile]?
        var writers: [KPerson]?; var publishers: [KPerson]?; var genres: [KTag]?; var tags: [KTag]?
        var hasCoverImage: Bool?; var coverImage: String?
    }
    private struct KVolume: Codable {
        var id: Int64; var name: String?; var minNumber: Double?; var maxNumber: Double?
        var chapters: [KChapter]?; var hasCoverImage: Bool?; var coverImage: String?
    }
    private struct KSeriesMeta: Codable {
        var summary: String?; var genres: [KTag]?; var tags: [KTag]?; var writers: [KPerson]?; var publishers: [KPerson]?; var releaseYear: Int?
    }
    private struct KPaging: Codable {
        var currentPage: Int?; var totalItems: Int?; var totalPages: Int?
    }

    func libraries() async throws -> [MetaLibrary] {
        let req = try makeReq(path: "/api/Library/libraries")
        let (data, _) = try await perform(req)
        let libs = try JSONDecoder().decode([KLib].self, from: data)
        return libs.map { MetaLibrary(id: $0.id, name: ($0.name?.isEmpty == false ? $0.name! : "#\($0.id)")) }
    }

    func series(libraryId: String?, query: String?, sort: String, page: Int, format: String?) async throws -> MetaPage<MetaSeries> {
        var statements: [[String: Any]] = []
        if let lib = libraryId, !lib.isEmpty {
            statements.append(["comparison": 5, "field": 19, "value": lib])
        }
        if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            statements.append(["comparison": 5, "field": 1, "value": q])
        }
        let field = sort.hasPrefix("added") ? 2 : (sort.hasPrefix("mtime") ? 4 : 1)
        let asc = (field == 1) ? !sort.hasSuffix("_desc") : sort.hasSuffix("_asc")
        let filterObj: [String: Any] = [
            "statements": statements,
            "combination": 1,
            "sortOptions": ["sortField": field, "isAscending": asc],
            "limitTo": 0
        ]
        let body = try JSONSerialization.data(withJSONObject: filterObj)
        let req = try makeReq(path: "/api/Series/all-v2", params: ["PageNumber": "\(page)", "PageSize": "50"], method: "POST", body: body)
        let (data, http) = try await perform(req)
        let list = try JSONDecoder().decode([KSeries].self, from: data)
        let pagingHeader = http.value(forHTTPHeaderField: "Pagination")?.data(using: .utf8)
        let paging = pagingHeader.flatMap { try? JSONDecoder().decode(KPaging.self, from: $0) }

        let items = list.map { s in
            MetaSeries(
                libraryId: s.libraryId ?? 0,
                seriesName: (s.name?.isEmpty == false ? s.name! : "#\(s.id)"),
                bookCount: -1,
                latestMtime: s.lastChapterAddedUtc ?? s.lastChapterAdded,
                firstMtime: s.created,
                firstBookId: nil,
                coverUrl: "\(base)/api/Image/series-cover?seriesId=\(s.id)",
                seriesId: s.id
            )
        }
        let hasMore = paging.map { ($0.currentPage ?? 1) < ($0.totalPages ?? 1) } ?? (items.count >= 50)
        return MetaPage(items: items, page: page, limit: 50, hasMore: hasMore, total: paging?.totalItems)
    }

    func books(libraryId: String?, query: String?, sort: String, page: Int, format: String?) async throws -> MetaPage<MetaBook> {
        MetaPage()
    }

    func seriesBooks(libraryId: String?, series: String, seriesId: Int64?, format: String?) async throws -> [MetaBook] {
        guard let sid = seriesId else { throw HttpError(statusCode: 0, message: "시리즈 ID 없음") }
        let volReq = try makeReq(path: "/api/Series/volumes", params: ["seriesId": "\(sid)"])
        let (volData, _) = try await perform(volReq)
        let volumes = try JSONDecoder().decode([KVolume].self, from: volData)

        let metaReq = try makeReq(path: "/api/Series/metadata", params: ["seriesId": "\(sid)"])
        let meta = (try? await perform(metaReq)).flatMap { try? JSONDecoder().decode(KSeriesMeta.self, from: $0.0) }

        let noneVal = -100_000.0
        var out: [MetaBook] = []
        for v in volumes {
            for c in (v.chapters ?? []) {
                let files = c.files ?? []
                let fmt: String?
                if files.allSatisfy({ $0.format == 0 }) && !files.isEmpty {
                    fmt = "zip"
                } else if let first = files.first {
                    switch first.format {
                    case 3: fmt = "epub"
                    case 4: fmt = "pdf"
                    case 1: fmt = first.extensionName?.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() ?? "cbz"
                    default: fmt = first.extensionName?.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                    }
                } else {
                    fmt = nil
                }

                let own = c.titleName?.trimmingCharacters(in: .whitespacesAndNewlines)
                let vMin = v.minNumber ?? noneVal
                let cMin = c.minNumber ?? noneVal
                let volStr = (vMin == noneVal) ? nil : "\(Int(vMin))권"
                let chStr = (cMin == noneVal) ? nil : "\(Int(cMin))화"
                let disp: String
                if c.isSpecial == true {
                    disp = own ?? c.title ?? series
                } else if chStr == nil, let own, !own.isEmpty, fmt == "epub" || fmt == "pdf" {
                    disp = own
                } else {
                    let parts = [series, volStr, chStr].compactMap { $0 }.joined(separator: " ")
                    disp = (own?.isEmpty == false) ? "\(parts) · \(own!)" : parts
                }

                let writers = (c.writers ?? []).compactMap(\.name)
                let metaWriters = (meta?.writers ?? []).compactMap(\.name)
                let author = (writers.isEmpty ? metaWriters : writers).joined(separator: ", ")

                out.append(MetaBook(
                    id: c.id,
                    title: disp,
                    displayTitle: disp,
                    seriesName: series,
                    author: author.isEmpty ? nil : author,
                    libraryId: libraryId.flatMap(Int.init),
                    fileName: (files.first?.filePath as NSString?)?.lastPathComponent,
                    fileFormat: fmt,
                    fileSize: files.reduce(0) { $0 + ($1.bytes ?? 0) },
                    totalPages: c.pages ?? 0,
                    fileMtime: c.createdUtc,
                    downloadPath: "/api/Download/chapter?chapterId=\(c.id)",
                    coverUrl: "\(base)/api/Image/chapter-cover?chapterId=\(c.id)",
                    summary: c.summary ?? meta?.summary,
                    publisher: (c.publishers ?? meta?.publishers ?? []).compactMap(\.name).joined(separator: ", "),
                    isbn: c.isbn,
                    tags: (c.tags ?? meta?.tags ?? []).compactMap(\.title),
                    categories: (c.genres ?? meta?.genres ?? []).compactMap(\.title),
                    publishedDate: c.releaseDate.map { String($0.prefix(10)) },
                    seriesId: sid
                ))
            }
        }
        return out
    }

    func bookDetail(id: Int64) async throws -> MetaBook {
        let req = try makeReq(path: "/api/Search/series-for-chapter", params: ["chapterId": "\(id)"])
        let (data, _) = try await perform(req)
        let s = try JSONDecoder().decode(KSeries.self, from: data)
        let list = try await seriesBooks(libraryId: "\(s.libraryId ?? 0)", series: s.name ?? "#\(s.id)", seriesId: s.id, format: nil)
        guard let found = list.first(where: { $0.id == id }) else {
            throw HttpError(statusCode: 404, message: "책을 찾을 수 없습니다")
        }
        return found
    }

    func downloadURL(for book: MetaBook) -> String? {
        book.downloadPath.map { base + $0 }
    }

    func coverURL(for path: String?) -> String? { path }

    func coverData(for url: String) async throws -> Data {
        guard let u = URL(string: url) else { throw URLError(.badURL) }
        var req = URLRequest(url: u)
        req.setValue(server.password, forHTTPHeaderField: "x-api-key")
        if let tok = jwtToken { req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization") }
        let (data, _) = try await perform(req)
        return data
    }
}
