import Foundation

struct HttpError: LocalizedError {
    let statusCode: Int
    let message: String
    var errorDescription: String? { message }
}

final class OpdsClient {
    let server: Server
    private var kavitaToken: String?

    init(server: Server) {
        self.server = server
    }

    private func makeRequest(url urlStr: String) throws -> URLRequest {
        let actualUrl: String
        if server.isKavita {
            actualUrl = urlStr
        } else {
            actualUrl = urlStr
        }
        guard let url = URL(string: actualUrl) else {
            throw HttpError(statusCode: 0, message: "잘못된 주소: \(urlStr)")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        req.setValue(
            "application/atom+xml;profile=opds-catalog, application/opds+json, application/atom+xml, application/json;q=0.8, */*;q=0.5",
            forHTTPHeaderField: "Accept"
        )
        req.setValue("OGReader/3.5 (iOS)", forHTTPHeaderField: "User-Agent")

        if let homeHost = URL(string: server.url)?.host, let targetHost = url.host, homeHost == targetHost {
            if server.isKavita {
                req.setValue(server.password, forHTTPHeaderField: "x-api-key")
                if let tok = kavitaToken {
                    req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
                }
            } else if !server.username.isEmpty {
                let cred = Data("\(server.username):\(server.password)".utf8).base64EncodedString()
                req.setValue("Basic \(cred)", forHTTPHeaderField: "Authorization")
            }
        }
        return req
    }

    private func executeData(_ req: URLRequest) async throws -> (Data, HTTPURLResponse, URL) {
        var (data, resp) = try await URLSession.shared.data(for: req)
        guard var http = resp as? HTTPURLResponse else {
            throw HttpError(statusCode: 0, message: "서버 응답을 읽을 수 없습니다")
        }
        if http.statusCode == 401 && server.isKavita && kavitaToken == nil {
            if let tok = await authenticateKavita() {
                kavitaToken = tok
                var retry = req
                retry.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
                (data, resp) = try await URLSession.shared.data(for: retry)
                if let h2 = resp as? HTTPURLResponse { http = h2 }
            }
        }
        guard (200..<300).contains(http.statusCode) else {
            throw HttpError(statusCode: http.statusCode, message: errorMessage(http.statusCode))
        }
        return (data, http, http.url ?? req.url!)
    }

    private func authenticateKavita() async -> String? {
        let base = server.url.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var comps = URLComponents(string: "\(base)/api/Plugin/authenticate") else { return nil }
        comps.queryItems = [
            URLQueryItem(name: "apiKey", value: server.password),
            URLQueryItem(name: "pluginName", value: "OGReader")
        ]
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = obj["token"] as? String else { return nil }
        return token
    }

    private func errorMessage(_ code: Int) -> String {
        switch code {
        case 401: return server.isKavita ? "Kavita Auth Key가 맞지 않습니다 (401)" : "로그인 정보가 맞지 않습니다 (401)"
        case 403: return "접근이 거부되었습니다 (403)"
        case 404: return "주소를 찾을 수 없습니다 (404)"
        default: return "서버 오류 (\(code))"
        }
    }

    func fetch(url: String) async throws -> OpdsFeed {
        let req = try makeRequest(url: url)
        let (data, http, finalURL) = try await executeData(req)
        let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        let prefix = String(data: data.prefix(200), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if contentType.contains("json") || prefix.hasPrefix("{") {
            return parseJSON(baseURL: finalURL, data: data)
        } else {
            return try parseAtom(baseURL: finalURL, data: data)
        }
    }

    func searchURL(feed: OpdsFeed, query: String) async throws -> String? {
        guard let rawHref = feed.searchHref else { return nil }
        let href = Self.restoreTemplateBraces(rawHref)
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query
        if href.contains("{searchTerms}") || href.contains("{searchTerms?}") {
            return fillTemplate(href, q: encoded)
        }
        let req = try makeRequest(url: href)
        let (data, _, finalURL) = try await executeData(req)
        let delegate = OpenSearchParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        _ = parser.parse()
        if let tpl = delegate.bestTemplate {
            let resolved = resolve(base: finalURL, href: tpl)
            return fillTemplate(Self.restoreTemplateBraces(resolved), q: encoded)
        }
        if let body = String(data: data, encoding: .utf8),
           let range = body.range(of: #"template\s*=\s*["']([^"']+)["']"#, options: [.regularExpression, .caseInsensitive]) {
            let attr = String(body[range])
            if let q1 = attr.firstIndex(of: "\"") ?? attr.firstIndex(of: "'"),
               let q2 = attr.lastIndex(of: "\"") ?? attr.lastIndex(of: "'"), q1 < q2 {
                let tpl = String(attr[attr.index(after: q1)..<q2])
                let resolved = resolve(base: finalURL, href: tpl)
                return fillTemplate(Self.restoreTemplateBraces(resolved), q: encoded)
            }
        }
        if href.lowercased().contains("/search") && !href.contains("?") {
            return "\(href)?q=\(encoded)"
        }
        throw HttpError(statusCode: 0, message: "검색 템플릿을 해석하지 못했습니다 (\(href))")
    }

    private func fillTemplate(_ tpl: String, q: String) -> String {
        var s = tpl.replacingOccurrences(of: "{searchTerms}", with: q)
        s = s.replacingOccurrences(of: "{searchTerms?}", with: q)
        s = s.replacingOccurrences(of: "\\{[a-zA-Z:]+\\?\\}", with: "", options: .regularExpression)
        return s
    }

    func bytes(url: String) async throws -> Data {
        let req = try makeRequest(url: url)
        let (data, _, _) = try await executeData(req)
        return data
    }

    func downloadFile(url: String, to destURL: URL, onProgress: @escaping (Int64, Int64) -> Void) async throws -> String? {
        let req = try makeRequest(url: url)
        let (tempURL, resp) = try await OpdsDownloader.download(req, onProgress: onProgress)
        guard let http = resp as? HTTPURLResponse else {
            try? FileManager.default.removeItem(at: tempURL)
            throw HttpError(statusCode: 0, message: "서버 응답 오류")
        }
        guard (200..<300).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: tempURL)
            throw HttpError(statusCode: http.statusCode, message: errorMessage(http.statusCode))
        }
        let total = http.expectedContentLength
        onProgress(total > 0 ? total : 1, total)

        let fm = FileManager.default
        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }
        try fm.moveItem(at: tempURL, to: destURL)
        let cd = http.value(forHTTPHeaderField: "Content-Disposition")
        return cd.flatMap { Self.fileName(from: $0) }
    }

    static func fileName(from header: String) -> String? {
        if let range = header.range(of: #"filename\*\s*=\s*[^']*'[^']*'([^;\r\n]+)"#, options: [.regularExpression, .caseInsensitive]) {
            let sub = String(header[range])
            if let eq = sub.lastIndex(of: "'") {
                let raw = String(sub[sub.index(after: eq)...]).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                return raw.removingPercentEncoding ?? raw
            }
        }
        if let range = header.range(of: #"filename\s*=\s*"?([^";\r\n]+)"?"#, options: [.regularExpression, .caseInsensitive]) {
            let sub = String(header[range])
            if let eq = sub.firstIndex(of: "=") {
                return String(sub[sub.index(after: eq)...]).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            }
        }
        return nil
    }

    private func resolve(base: URL, href: String) -> String {
        Self.resolveTemplate(href, base: base)
    }

    static func restoreTemplateBraces(_ s: String) -> String {
        s.replacingOccurrences(of: "%7B", with: "{", options: .caseInsensitive)
         .replacingOccurrences(of: "%7D", with: "}", options: .caseInsensitive)
         .replacingOccurrences(of: "{searchTerms%3F}", with: "{searchTerms?}", options: .caseInsensitive)
    }

    static func resolveTemplate(_ href: String, base: URL) -> String {
        let normalized = restoreTemplateBraces(href)
        let safe = normalized
            .replacingOccurrences(of: "{", with: "__OG_LBRACE__")
            .replacingOccurrences(of: "}", with: "__OG_RBRACE__")
        if let u = URL(string: safe, relativeTo: base)?.absoluteURL.absoluteString {
            return u
                .replacingOccurrences(of: "__OG_LBRACE__", with: "{")
                .replacingOccurrences(of: "__OG_RBRACE__", with: "}")
        }
        if normalized.hasPrefix("/"), var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) {
            comps.path = ""
            comps.query = nil
            comps.fragment = nil
            let origin = (comps.string ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return origin + normalized
        }
        return normalized
    }

    // MARK: - OPDS 1.x Atom

    private func parseAtom(baseURL: URL, data: Data) throws -> OpdsFeed {
        let delegate = AtomOpdsParser(baseURL: baseURL)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        let ok = parser.parse()
        if !ok && delegate.entries.isEmpty, let err = parser.parserError {
            throw HttpError(statusCode: 0, message: "OPDS XML 파싱 실패: \(err.localizedDescription)")
        }
        return OpdsFeed(
            url: baseURL.absoluteString,
            title: delegate.feedTitle,
            entries: delegate.entries,
            next: delegate.next,
            searchHref: delegate.searchHref,
            totalResults: delegate.totalResults
        )
    }

    // MARK: - OPDS 2.0 JSON

    private func parseJSON(baseURL: URL, data: Data) -> OpdsFeed {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return OpdsFeed(url: baseURL.absoluteString, title: "", entries: [])
        }
        let meta = root["metadata"] as? [String: Any]
        let feedTitle = meta?["title"] as? String ?? ""
        let links = root["links"] as? [[String: Any]] ?? []
        let nextHref = links.first(where: { ($0["rel"] as? String) == "next" })?["href"] as? String
        let searchHref = links.first(where: { ($0["rel"] as? String) == "search" })?["href"] as? String
        let total = (meta?["numberOfItems"] as? NSNumber)?.intValue

        var entries: [OpdsEntry] = []

        if let nav = root["navigation"] as? [[String: Any]] {
            for item in nav {
                guard let href = item["href"] as? String else { continue }
                let title = item["title"] as? String ?? href
                let abs = resolve(base: baseURL, href: href)
                entries.append(OpdsEntry(id: abs, title: title, navHref: abs))
            }
        }

        if let pubs = root["publications"] as? [[String: Any]] {
            for pub in pubs {
                let pm = pub["metadata"] as? [String: Any] ?? [:]
                let title = pm["title"] as? String ?? "제목 없음"
                let id = pm["identifier"] as? String ?? UUID().uuidString
                var author: String?
                if let a = pm["author"] as? [String: Any] {
                    author = a["name"] as? String
                } else if let arr = pm["author"] as? [[String: Any]] {
                    author = arr.compactMap { $0["name"] as? String }.joined(separator: ", ")
                }
                let summary = pm["description"] as? String
                let updated = pm["modified"] as? String ?? pm["published"] as? String
                let images = pub["images"] as? [[String: Any]] ?? []
                let thumb = (images.first?["href"] as? String).map { resolve(base: baseURL, href: $0) }
                let pubLinks = pub["links"] as? [[String: Any]] ?? []
                let acqs: [Acquisition] = pubLinks.compactMap { l in
                    guard let rel = l["rel"] as? String, rel.contains("acquisition"),
                          let href = l["href"] as? String else { return nil }
                    return Acquisition(href: resolve(base: baseURL, href: href), type: l["type"] as? String ?? "")
                }
                entries.append(OpdsEntry(
                    id: id, title: title, author: author, summary: summary,
                    thumb: thumb, navHref: nil, acquisitions: acqs, updated: updated
                ))
            }
        }

        return OpdsFeed(
            url: baseURL.absoluteString,
            title: feedTitle,
            entries: entries,
            next: nextHref.map { resolve(base: baseURL, href: $0) },
            searchHref: searchHref.map { resolve(base: baseURL, href: $0) },
            totalResults: total
        )
    }
}

private final class AtomOpdsParser: NSObject, XMLParserDelegate {
    let baseURL: URL
    var feedTitle = ""
    var next: String?
    var searchHref: String?
    var totalResults: Int?
    var entries: [OpdsEntry] = []

    private var inEntry = false
    private var inAuthor = false
    private var currentTag = ""
    private var buffer = ""

    private var eId = ""
    private var eTitle = ""
    private var eAuthor: String?
    private var eSummary: String?
    private var eUpdated: String?
    private var ePublished: String?
    private var eThumb: String?
    private var eImage: String?
    private var eNav: String?
    private var eAcq: [Acquisition] = []

    init(baseURL: URL) {
        self.baseURL = baseURL
    }

    private func resolve(_ href: String) -> String {
        OpdsClient.resolveTemplate(href, base: baseURL)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let name = elementName.lowercased()
        currentTag = name
        buffer = ""

        if name == "entry" {
            inEntry = true
            eId = ""; eTitle = ""; eAuthor = nil; eSummary = nil
            eUpdated = nil; ePublished = nil; eThumb = nil; eImage = nil; eNav = nil; eAcq = []
        } else if name == "author" && inEntry {
            inAuthor = true
        } else if name == "link" {
            let rel = (attributeDict["rel"] ?? "").lowercased()
            let type = (attributeDict["type"] ?? "").lowercased()
            guard let href = attributeDict["href"], !href.isEmpty else { return }
            let abs = resolve(href)

            if !inEntry {
                let relTokens = rel.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                if rel == "next" || relTokens.contains("next") { next = abs }
                let isSearch = rel == "search" || relTokens.contains("search") || rel.hasSuffix("/search") || type.contains("opensearchdescription")
                if isSearch && (searchHref == nil || type.contains("atom")) { searchHref = abs }
            } else {
                if rel.contains("thumbnail") {
                    eThumb = abs
                } else if rel.contains("image") {
                    eImage = abs
                } else if rel.contains("acquisition") {
                    eAcq.append(Acquisition(href: abs, type: type))
                } else if rel == "subsection" || type.contains("opds-catalog") || type.contains("atom+xml") || type.contains("opds+json") {
                    if eNav == nil && !rel.contains("acquisition") { eNav = abs }
                }
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.lowercased()
        let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)

        if !inEntry {
            if name == "title" && feedTitle.isEmpty { feedTitle = text }
            if name == "totalresults" { totalResults = Int(text) }
        } else {
            if name == "author" {
                inAuthor = false
            } else if name == "name" && inAuthor && !text.isEmpty {
                eAuthor = eAuthor == nil ? text : "\(eAuthor!), \(text)"
            } else if name == "id" {
                eId = text
            } else if name == "title" && !text.isEmpty {
                eTitle = text
            } else if (name == "summary" || name == "content") && !text.isEmpty {
                if eSummary == nil { eSummary = text }
            } else if name == "updated" && !text.isEmpty {
                eUpdated = text
            } else if name == "published" && !text.isEmpty {
                ePublished = text
            } else if name == "entry" {
                let entryId = eId.isEmpty ? (eNav ?? eAcq.first?.href ?? UUID().uuidString) : eId
                entries.append(OpdsEntry(
                    id: entryId,
                    title: eTitle.isEmpty ? "제목 없음" : eTitle,
                    author: eAuthor,
                    summary: eSummary,
                    thumb: eThumb ?? eImage,
                    navHref: eNav,
                    acquisitions: eAcq,
                    updated: eUpdated ?? ePublished
                ))
                inEntry = false
            }
        }
        buffer = ""
    }
}

private final class OpenSearchParser: NSObject, XMLParserDelegate {
    var bestTemplate: String?
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName.lowercased() == "url",
           let tpl = attributeDict["template"] ?? attributeDict["Template"],
           !tpl.isEmpty {
            let type = (attributeDict["type"] ?? "").lowercased()
            if bestTemplate == nil || type.contains("atom") || type.contains("opds") {
                bestTemplate = tpl
            }
        }
    }
}

private final class OpdsDownloader: NSObject, URLSessionDownloadDelegate {
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var onProgress: ((Int64, Int64) -> Void)?
    private var downloadedTmp: URL?
    private var lastUpdate = Date.distantPast

    static func download(_ req: URLRequest, onProgress: @escaping (Int64, Int64) -> Void) async throws -> (URL, URLResponse) {
        let del = OpdsDownloader()
        del.onProgress = onProgress
        let session = URLSession(configuration: .default, delegate: del, delegateQueue: nil)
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
        let safeTmp = FileManager.default.temporaryDirectory.appendingPathComponent("opds_dl_\(UUID().uuidString)")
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
