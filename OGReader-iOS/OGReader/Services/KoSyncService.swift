import CryptoKit
import Foundation
import UIKit

@Observable
final class KoSyncService {
    static let shared = KoSyncService()
    static let mediaType = "application/vnd.koreader.v1+json"
    private let defaults = UserDefaults.standard
    private let secretKey = "kosync_key"

    private(set) var aheadByBookId: [String: Float] = [:]
    private var lastLibraryCheck: Date?

    struct Account {
        let serverId: String
        let baseUrl: String
        let username: String
        let key: String
    }

    struct RemoteProgress {
        let progress: String?
        let percentage: Float?
        let device: String?
        let deviceId: String?
        let timestamp: Int64
    }

    private init() {}

    static func md5(_ text: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func baseUrl(for server: Server) -> String? {
        guard var comps = URLComponents(string: server.url) else { return nil }
        comps.path = "/kosync"
        comps.query = nil
        comps.fragment = nil
        return comps.string
    }

    var isEnabled: Bool {
        defaults.bool(forKey: "kosync_enabled")
    }

    var savedInfo: (serverId: String?, username: String?, hasKey: Bool) {
        (defaults.string(forKey: "kosync_server_id"),
         defaults.string(forKey: "kosync_username"),
         SecureStore.shared.get(secretKey) != nil)
    }

    func account() -> Account? {
        guard isEnabled,
              let sid = defaults.string(forKey: "kosync_server_id"),
              let server = ServerSettings.shared.get(sid),
              let base = baseUrl(for: server),
              let user = defaults.string(forKey: "kosync_username"), !user.isEmpty,
              let key = SecureStore.shared.get(secretKey), !key.isEmpty else {
            return nil
        }
        return Account(serverId: sid, baseUrl: base, username: user, key: key)
    }

    func save(serverId: String, username: String, key: String) {
        SecureStore.shared.put(secretKey, key)
        defaults.set(serverId, forKey: "kosync_server_id")
        defaults.set(username, forKey: "kosync_username")
        defaults.set(true, forKey: "kosync_enabled")
    }

    func disable() {
        defaults.set(false, forKey: "kosync_enabled")
    }

    var deviceId: String {
        if let existing = defaults.string(forKey: "kosync_device_id") { return existing }
        let id = "ogreader-" + UUID().uuidString
        defaults.set(id, forKey: "kosync_device_id")
        return id
    }

    var deviceName: String {
        "OG Reader (\(UIDevice.current.model))"
    }

    private func makeRequest(account: Account, path: String, method: String = "GET", body: Data? = nil) -> URLRequest? {
        guard let url = URL(string: account.baseUrl + path) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(account.username, forHTTPHeaderField: "x-auth-user")
        req.setValue(account.key, forHTTPHeaderField: "x-auth-key")
        req.setValue(Self.mediaType, forHTTPHeaderField: "Accept")
        req.setValue("OGReader/iOS", forHTTPHeaderField: "User-Agent")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    func checkAuth(_ account: Account) async throws {
        guard let req = makeRequest(account: account, path: "/users/auth") else {
            throw URLError(.badURL)
        }
        let (_, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if (200..<300).contains(http.statusCode) { return }
        switch http.statusCode {
        case 401: throw NSError(domain: "KoSync", code: 401, userInfo: [NSLocalizedDescriptionKey: "아이디 또는 동기화 비밀번호가 맞지 않습니다."])
        case 404: throw NSError(domain: "KoSync", code: 404, userInfo: [NSLocalizedDescriptionKey: "이 서버에는 진행 동기화 기능이 없습니다."])
        default: throw NSError(domain: "KoSync", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "서버 응답 \(http.statusCode)"])
        }
    }

    func pull(account: Account, document: String) async -> RemoteProgress? {
        guard let req = makeRequest(account: account, path: "/syncs/progress/\(document)") else { return nil }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              !obj.isEmpty else {
            return nil
        }
        let prog = obj["progress"] as? String
        let pct = (obj["percentage"] as? NSNumber)?.floatValue
        let dev = obj["device"] as? String
        let devId = obj["device_id"] as? String
        let ts = (obj["timestamp"] as? NSNumber)?.int64Value ?? 0
        return RemoteProgress(progress: prog, percentage: pct, device: dev, deviceId: devId, timestamp: ts)
    }

    func push(account: Account, document: String, progress: String, percentage: Float) async {
        let clamped = max(0, min(1, percentage))
        let rounded = Double(Int(clamped * 10000)) / 10000.0
        let payload: [String: Any] = [
            "document": document,
            "progress": progress,
            "percentage": rounded,
            "device": deviceName,
            "device_id": deviceId
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let req = makeRequest(account: account, path: "/syncs/progress", method: "PUT", body: body) else { return }
        _ = try? await URLSession.shared.data(for: req)
    }

    func pushInBackground(document: String?, progress: String, percentage: Float) {
        guard let document, !document.isEmpty, let acc = account() else { return }
        Task.detached {
            await self.push(account: acc, document: document, progress: progress, percentage: percentage)
        }
    }

    func isNewerElsewhere(_ remote: RemoteProgress, localLastReadAt: Int64?, differs: Bool) -> Bool {
        remote.deviceId != deviceId && remote.timestamp * 1000 > (localLastReadAt ?? 0) + 5_000 && differs
    }

    func clearAhead(bookId: String) {
        aheadByBookId.removeValue(forKey: bookId)
    }

    func refreshLibrary(books: [BookEntity]) async {
        guard let acc = account() else { return }
        if let last = lastLibraryCheck, Date().timeIntervalSince(last) < 3600 { return }
        lastLibraryCheck = Date()

        var found: [String: Float] = [:]
        let targets = books
            .filter { $0.kosyncDoc != nil }
            .sorted { ($0.lastReadAt ?? $0.addedAt) > ($1.lastReadAt ?? $1.addedAt) }
            .prefix(40)

        for b in targets {
            guard let doc = b.kosyncDoc, let r = await pull(account: acc, document: doc), let pct = r.percentage else { continue }
            if isNewerElsewhere(r, localLastReadAt: b.lastReadAt, differs: abs(pct - b.progress) > 0.005) {
                found[b.id] = pct
            }
        }
        await MainActor.run {
            self.aheadByBookId = found
        }
    }
}
