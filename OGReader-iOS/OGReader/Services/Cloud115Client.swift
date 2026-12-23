import Foundation
import UIKit
import CoreImage.CIFilterBuiltins

struct Cloud115Item: Identifiable, Hashable {
    var id: String
    var name: String
    var isFolder: Bool
    var size: Int64
    var pickcode: String
    var cid: String
}

struct Cloud115QRSession {
    var uid: String
    var time: Int64
    var sign: String
    var qrcode: String
}

struct Cloud115Favorite: Identifiable, Codable, Hashable {
    var id: String { "\(serverId)_\(cid)" }
    var serverId: String
    var cid: String
    var name: String
}

enum Cloud115Error: LocalizedError {
    case invalidCookie
    case apiError(String)
    case missingDownloadURL

    var errorDescription: String? {
        switch self {
        case .invalidCookie: return "115 쿠키가 없거나 만료되었습니다."
        case .apiError(let msg): return msg
        case .missingDownloadURL: return "다운로드 주소를 가져오지 못했습니다."
        }
    }
}

final class Cloud115Client {
    static let shared = Cloud115Client()

    private let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36 115Browser/27.0.5.7"
    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        self.session = URLSession(configuration: cfg)
    }

    // MARK: - QR Code Login

    func fetchQRToken() async throws -> Cloud115QRSession {
        let url = URL(string: "https://qrcodeapi.115.com/api/1.0/web/1.0/token/")!
        var req = URLRequest(url: url)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: req)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let d = obj?["data"] as? [String: Any],
              let uid = d["uid"] as? String,
              let sign = d["sign"] as? String,
              let qrcode = d["qrcode"] as? String else {
            throw Cloud115Error.apiError("QR 토큰을 받지 못했습니다.")
        }
        let timeVal = (d["time"] as? NSNumber)?.int64Value ?? Int64(Date().timeIntervalSince1970)
        return Cloud115QRSession(uid: uid, time: timeVal, sign: sign, qrcode: qrcode)
    }

    /// 0 = 대기중, 1 = 스캔됨(확인 대기), 2 = 로그인 승인됨, -1/-2 = 만료/취소
    func pollQRStatus(session: Cloud115QRSession) async throws -> Int {
        var comps = URLComponents(string: "https://qrcodeapi.115.com/get/status/")!
        comps.queryItems = [
            URLQueryItem(name: "uid", value: session.uid),
            URLQueryItem(name: "time", value: "\(session.time)"),
            URLQueryItem(name: "sign", value: session.sign)
        ]
        var req = URLRequest(url: comps.url!)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: req)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let d = obj?["data"] as? [String: Any], let status = (d["status"] as? NSNumber)?.intValue {
            return status
        }
        if let code = (obj?["code"] as? NSNumber)?.intValue, code != 0 {
            return -1
        }
        return 0
    }

    func finishQRLogin(uid: String, app: String = "tv") async throws -> String {
        let url = URL(string: "https://passportapi.115.com/app/1.0/\(app)/1.0/login/qrcode")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents()
        body.queryItems = [
            URLQueryItem(name: "account", value: uid),
            URLQueryItem(name: "app", value: app)
        ]
        req.httpBody = body.query?.data(using: .utf8)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]

        var pairs: [String] = []
        if let d = obj?["data"] as? [String: Any],
           let cookieDict = d["cookie"] as? [String: Any] {
            for k in ["UID", "CID", "SEID", "KID"] {
                if let v = cookieDict[k] as? String, !v.isEmpty {
                    pairs.append("\(k)=\(v)")
                }
            }
        }
        if pairs.isEmpty, let http = resp as? HTTPURLResponse,
           let allHeaders = http.allHeaderFields as? [String: String],
           let urlResp = http.url {
            let cookies = HTTPCookie.cookies(withResponseHeaderFields: allHeaders, for: urlResp)
            for c in cookies where ["UID", "CID", "SEID", "KID"].contains(c.name) {
                pairs.append("\(c.name)=\(c.value)")
            }
        }
        guard !pairs.isEmpty else {
            let msg = (obj?["message"] as? String) ?? (obj?["error"] as? String) ?? "쿠키를 받지 못했습니다."
            throw Cloud115Error.apiError(msg)
        }
        return pairs.joined(separator: "; ")
    }

    static func generateQRImage(from text: String) -> UIImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    // MARK: - Files & Search

    private func authedRequest(url: URL, cookie: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue(cookie.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "Cookie")
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("https://115.com/", forHTTPHeaderField: "Referer")
        return req
    }

    func listFiles(cid: String = "0", cookie: String, offset: Int = 0, limit: Int = 200) async throws -> [Cloud115Item] {
        let cleanCookie = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCookie.isEmpty else { throw Cloud115Error.invalidCookie }

        var comps = URLComponents(string: "https://webapi.115.com/files")!
        comps.queryItems = [
            URLQueryItem(name: "aid", value: "1"),
            URLQueryItem(name: "cid", value: cid),
            URLQueryItem(name: "o", value: "user_ptime"),
            URLQueryItem(name: "asc", value: "0"),
            URLQueryItem(name: "offset", value: "\(offset)"),
            URLQueryItem(name: "show_dir", value: "1"),
            URLQueryItem(name: "limit", value: "\(limit)"),
            URLQueryItem(name: "natsort", value: "1"),
            URLQueryItem(name: "format", value: "json")
        ]
        let req = authedRequest(url: comps.url!, cookie: cleanCookie)
        let (data, _) = try await session.data(for: req)
        return try parseFileList(data: data)
    }

    func searchFiles(query: String, cid: String = "0", cookie: String) async throws -> [Cloud115Item] {
        let cleanCookie = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCookie.isEmpty else { throw Cloud115Error.invalidCookie }

        var comps = URLComponents(string: "https://webapi.115.com/files/search")!
        comps.queryItems = [
            URLQueryItem(name: "search_value", value: query),
            URLQueryItem(name: "cid", value: cid),
            URLQueryItem(name: "offset", value: "0"),
            URLQueryItem(name: "limit", value: "150"),
            URLQueryItem(name: "format", value: "json")
        ]
        let req = authedRequest(url: comps.url!, cookie: cleanCookie)
        let (data, _) = try await session.data(for: req)
        return try parseFileList(data: data)
    }

    private func parseFileList(data: Data) throws -> [Cloud115Item] {
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let state = obj?["state"] as? Bool, !state {
            let err = (obj?["error"] as? String) ?? (obj?["message"] as? String) ?? "115 API 오류 (쿠키 만료 여부 확인)"
            throw Cloud115Error.apiError(err)
        }
        guard let arr = obj?["data"] as? [[String: Any]] else { return [] }
        return arr.compactMap { row in
            let fid = (row["fid"] as? String) ?? (row["fid"] as? NSNumber)?.stringValue ?? ""
            let cid = (row["cid"] as? String) ?? (row["cid"] as? NSNumber)?.stringValue ?? ""
            let isFolder = fid.isEmpty
            let name = (row["n"] as? String) ?? (row["ns"] as? String) ?? ""
            guard !name.isEmpty else { return nil }
            let size = (row["s"] as? NSNumber)?.int64Value ?? Int64((row["s"] as? String) ?? "") ?? 0
            let pc = (row["pc"] as? String) ?? ""
            let itemId = isFolder ? "dir_\(cid)" : "file_\(fid)_\(pc)"
            return Cloud115Item(id: itemId, name: name, isFolder: isFolder, size: size, pickcode: pc, cid: cid)
        }
    }

    // MARK: - Download

    private final class RedirectHeaderDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            var r = request
            if let orig = task.originalRequest {
                if let ua = orig.value(forHTTPHeaderField: "User-Agent") { r.setValue(ua, forHTTPHeaderField: "User-Agent") }
                if let ck = orig.value(forHTTPHeaderField: "Cookie") { r.setValue(ck, forHTTPHeaderField: "Cookie") }
                if let rf = orig.value(forHTTPHeaderField: "Referer") { r.setValue(rf, forHTTPHeaderField: "Referer") }
            }
            return r
        }
    }

    private let redirectDelegate = RedirectHeaderDelegate()

    func fetchDownloadURL(pickcode: String, cookie: String) async throws -> (url: URL, extraCookies: String) {
        let ms = Int64(Date().timeIntervalSince1970 * 1000)
        var comps = URLComponents(string: "https://webapi.115.com/files/download")!
        comps.queryItems = [
            URLQueryItem(name: "pickcode", value: pickcode),
            URLQueryItem(name: "_", value: "\(ms)")
        ]
        let req = authedRequest(url: comps.url!, cookie: cookie)
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            throw Cloud115Error.apiError("링크 조회 HTTP \(http.statusCode)")
        }
        var extra = ""
        if let http = resp as? HTTPURLResponse,
           let fields = http.allHeaderFields as? [String: String],
           let respURL = http.url {
            let setCookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: respURL)
            if !setCookies.isEmpty {
                extra = setCookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            }
        }
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let state = obj?["state"] as? Bool, !state {
            let msg = (obj?["message"] as? String) ?? (obj?["error"] as? String) ?? "다운로드 URL 오류"
            throw Cloud115Error.apiError(msg)
        }
        guard let str = obj?["file_url"] as? String, let url = URL(string: str) else {
            throw Cloud115Error.missingDownloadURL
        }
        return (url, extra)
    }

    func downloadAndImport(
        item: Cloud115Item,
        cookie: String,
        serverId: String? = nil,
        cid: String? = nil,
        folderName: String? = nil,
        pinned: Bool = true
    ) async throws -> String {
        let tmp = try await downloadToTemp(item: item, cookie: cookie)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let ext = tmp.pathExtension.lowercased()
        if ["ttf", "otf", "woff", "woff2"].contains(ext) {
            let opt = try FontManager.shared.importFont(from: tmp)
            return "글꼴 추가됨: \(opt.label)"
        }
        if RemoteFileHelper.audioExts.contains(ext) {
            let title = (item.name as NSString).deletingPathExtension
            let entity = OwnAudioImporter.importFolder(urls: [tmp], title: title)
            return "오디오북 추가됨: \(entity.title)"
        }
        let effectiveCid = !item.cid.isEmpty ? item.cid : cid
        let origin: BookOrigin? = serverId.map {
            BookOrigin(type: "cloud115", serverId: $0, url: item.pickcode, title: folderName, folderPath: effectiveCid)
        }
        let oid = serverId.map { "cloud115:\($0):\(item.id)" }
        let book = try BookStore.shared.importBook(
            from: tmp,
            fileNameHint: item.name,
            titleHint: (item.name as NSString).deletingPathExtension,
            sourceUrl: "cloud115://\(item.pickcode)",
            opdsId: oid,
            pinned: pinned,
            origin: origin
        )
        return "서재에 추가됨: \(book.title)"
    }

    func downloadAndImportBook(
        item: Cloud115Item,
        cookie: String,
        serverId: String,
        cid: String,
        folderName: String? = nil,
        pinned: Bool = false
    ) async throws -> BookEntity {
        let tmp = try await downloadToTemp(item: item, cookie: cookie)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let effectiveCid = !item.cid.isEmpty ? item.cid : cid
        let origin = BookOrigin(type: "cloud115", serverId: serverId, url: item.pickcode, title: folderName, folderPath: effectiveCid)
        return try BookStore.shared.importBook(
            from: tmp,
            fileNameHint: item.name,
            titleHint: (item.name as NSString).deletingPathExtension,
            sourceUrl: "cloud115://\(item.pickcode)",
            opdsId: "cloud115:\(serverId):\(item.id)",
            pinned: pinned,
            origin: origin
        )
    }

    private func downloadToTemp(item: Cloud115Item, cookie: String) async throws -> URL {
        let dl = try await fetchDownloadURL(pickcode: item.pickcode, cookie: cookie)
        let fileURL = dl.url
        let baseCookie = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        let mergedCookie = dl.extraCookies.isEmpty ? baseCookie : "\(baseCookie); \(dl.extraCookies)"

        let candidates: [(sendCookie: Bool, sendReferer: Bool)] = [
            (true, true),
            (false, true),
            (false, false)
        ]

        var downloadedLocal: URL?
        var lastStatus = 0
        var lastSnippet = ""
        for c in candidates {
            var req = URLRequest(url: fileURL)
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
            if c.sendCookie { req.setValue(mergedCookie, forHTTPHeaderField: "Cookie") }
            if c.sendReferer { req.setValue("https://115.com/", forHTTPHeaderField: "Referer") }
            let (tmp, resp) = try await session.download(for: req, delegate: redirectDelegate)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 200
            if code < 400 {
                downloadedLocal = tmp
                break
            }
            if let errData = try? Data(contentsOf: tmp),
               let errStr = String(data: errData.prefix(220), encoding: .utf8),
               !errStr.isEmpty {
                lastSnippet = errStr
            }
            try? FileManager.default.removeItem(at: tmp)
            lastStatus = code
            if code != 403 { break }
        }

        guard let tmpLocal = downloadedLocal else {
            let detail = lastSnippet.isEmpty ? "" : "\n\(lastSnippet)"
            throw Cloud115Error.apiError("다운로드 HTTP \(lastStatus) (\(fileURL.host ?? ""))\(detail)")
        }
        let targetTmp = FileManager.default.temporaryDirectory.appendingPathComponent(item.name)
        try? FileManager.default.removeItem(at: targetTmp)
        try FileManager.default.moveItem(at: tmpLocal, to: targetTmp)
        return targetTmp
    }

    // MARK: - Favorite Folders

    private let favKey = "cloud115_favorite_folders_v1"

    private func loadAllFavorites() -> [Cloud115Favorite] {
        guard let data = UserDefaults.standard.data(forKey: favKey),
              let list = try? JSONDecoder().decode([Cloud115Favorite].self, from: data) else {
            return []
        }
        return list
    }

    private func saveAllFavorites(_ list: [Cloud115Favorite]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: favKey)
        }
    }

    func favorites(for serverId: String) -> [Cloud115Favorite] {
        loadAllFavorites().filter { $0.serverId == serverId }
    }

    func isFavorite(serverId: String, cid: String) -> Bool {
        loadAllFavorites().contains { $0.serverId == serverId && $0.cid == cid }
    }

    func toggleFavorite(serverId: String, cid: String, name: String) {
        var all = loadAllFavorites()
        if let idx = all.firstIndex(where: { $0.serverId == serverId && $0.cid == cid }) {
            all.remove(at: idx)
        } else {
            all.append(Cloud115Favorite(serverId: serverId, cid: cid, name: name))
        }
        saveAllFavorites(all)
    }

    func removeFavorite(serverId: String, cid: String) {
        var all = loadAllFavorites()
        all.removeAll { $0.serverId == serverId && $0.cid == cid }
        saveAllFavorites(all)
    }
}
