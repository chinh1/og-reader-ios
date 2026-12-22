import AMSMB2
import Citadel
import Foundation
import Network
import NIO

protocol RemoteFileSystem {
    var root: String { get }
    func list(path: String) async throws -> [RemoteFile]
    func download(path: String, to destURL: URL, onProgress: @escaping (Int64, Int64) -> Void) async throws
    func readData(path: String, offset: UInt64, maxBytes: Int) async throws -> Data
    func close() async
}

enum RemoteFactory {
    static func open(server: Server) throws -> RemoteFileSystem {
        switch server.proto {
        case "webdav": return try WebDavFileSystem(server: server)
        case "smb": return try SmbFileSystem(server: server)
        case "sftp": return try SftpFileSystem(server: server)
        case "ftp": return try FtpFileSystem(server: server, tls: false)
        case "ftps": return try FtpFileSystem(server: server, tls: true)
        default: throw HttpError(statusCode: 0, message: "지원하지 않는 파일 서버 종류입니다: \(server.proto)")
        }
    }

    static func normalizePath(_ p: String) -> String {
        let trimmed = p.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = trimmed.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." }
        var resolved: [String] = []
        for s in parts {
            if s == ".." {
                if !resolved.isEmpty { resolved.removeLast() }
            } else {
                resolved.append(s)
            }
        }
        parts = resolved
        return "/" + parts.joined(separator: "/")
    }

    static func parentPath(_ p: String) -> String {
        let norm = normalizePath(p)
        guard norm != "/" else { return "/" }
        let parent = (norm as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }

    static func childPath(dir: String, name: String) -> String {
        normalizePath("\(dir)/\(name)")
    }

    static func remoteURL(serverId: String, path: String) -> String {
        "remote://\(serverId)\(normalizePath(path))"
    }

    static func parseRemoteURL(_ url: String) -> (serverId: String, path: String)? {
        guard url.hasPrefix("remote://") else { return nil }
        let rest = String(url.dropFirst("remote://".count))
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let sid = String(rest[..<slash])
        let path = String(rest[slash...])
        return (sid, normalizePath(path))
    }

    static func parseAddr(_ raw: String, defaultPort: Int) throws -> (scheme: String, host: String, port: Int, path: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let schemeEnd = s.range(of: "://")
        let scheme = schemeEnd.map { String(s[..<$0.lowerBound]).lowercased() } ?? ""
        let rest = schemeEnd.map { String(s[$0.upperBound...]) } ?? s
        let slash = rest.firstIndex(of: "/")
        let hostPort = slash.map { String(rest[..<$0]) } ?? rest
        let path = normalizePath(slash.map { String(rest[$0...]) } ?? "/")

        let host: String
        let port: Int
        if let colon = hostPort.lastIndex(of: ":"),
           let p = Int(hostPort[hostPort.index(after: colon)...]), colon != hostPort.startIndex {
            host = String(hostPort[..<colon])
            port = p
        } else {
            host = hostPort
            port = defaultPort
        }
        if host.isEmpty {
            throw HttpError(statusCode: 0, message: "서버 주소가 비어 있습니다")
        }
        return (scheme, host, port, path)
    }
}

// MARK: - WebDAV

final class WebDavFileSystem: RemoteFileSystem {
    private let server: Server
    private let baseURL: URL
    let root: String

    init(server: Server) throws {
        self.server = server
        guard let url = URL(string: server.url.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "http" || url.scheme == "https" else {
            throw HttpError(statusCode: 0, message: "WebDAV 주소는 https:// 또는 http:// 로 시작해야 합니다")
        }
        self.baseURL = url
        self.root = RemoteFactory.normalizePath(url.path)
    }

    private func buildURL(path: String, isDir: Bool) throws -> URL {
        guard var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        let norm = RemoteFactory.normalizePath(path)
        comps.path = isDir && norm != "/" ? norm + "/" : norm
        guard let u = comps.url else { throw URLError(.badURL) }
        return u
    }

    private func addAuth(_ req: inout URLRequest) {
        if !server.username.isEmpty {
            let cred = Data("\(server.username):\(server.password)".utf8).base64EncodedString()
            req.setValue("Basic \(cred)", forHTTPHeaderField: "Authorization")
        }
    }

    func list(path: String) async throws -> [RemoteFile] {
        let dir = RemoteFactory.normalizePath(path)
        var req = URLRequest(url: try buildURL(path: dir, isDir: true))
        req.httpMethod = "PROPFIND"
        req.setValue("1", forHTTPHeaderField: "Depth")
        req.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/><d:getlastmodified/></d:prop></d:propfind>
        """.utf8)
        addAuth(&req)

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw HttpError(statusCode: 0, message: "응답 오류") }
        if http.statusCode == 401 { throw HttpError(statusCode: 401, message: "WebDAV 로그인 실패") }
        if http.statusCode == 404 { throw HttpError(statusCode: 404, message: "폴더를 찾을 수 없습니다") }
        guard http.statusCode == 207 || (200..<300).contains(http.statusCode) else {
            throw HttpError(statusCode: http.statusCode, message: "WebDAV 오류 (\(http.statusCode))")
        }

        let delegate = WebDavXMLParser(baseURL: baseURL)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        parser.parse()
        return delegate.items.filter { RemoteFactory.normalizePath($0.path) != dir }
    }

    func download(path: String, to destURL: URL, onProgress: @escaping (Int64, Int64) -> Void) async throws {
        var req = URLRequest(url: try buildURL(path: path, isDir: false))
        addAuth(&req)
        let (tmp, resp) = try await URLSession.shared.download(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw HttpError(statusCode: (resp as? HTTPURLResponse)?.statusCode ?? 0, message: "WebDAV 다운로드 실패")
        }
        onProgress(http.expectedContentLength, http.expectedContentLength)
        let fm = FileManager.default
        if fm.fileExists(atPath: destURL.path) { try fm.removeItem(at: destURL) }
        try fm.moveItem(at: tmp, to: destURL)
    }

    func readData(path: String, offset: UInt64, maxBytes: Int) async throws -> Data {
        var req = URLRequest(url: try buildURL(path: path, isDir: false))
        if maxBytes > 0 {
            req.setValue("bytes=\(offset)-\(offset + UInt64(maxBytes) - 1)", forHTTPHeaderField: "Range")
        }
        addAuth(&req)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw HttpError(statusCode: 0, message: "WebDAV 읽기 실패")
        }
        return data
    }

    func close() async {}
}

private final class WebDavXMLParser: NSObject, XMLParserDelegate {
    let baseURL: URL
    var items: [RemoteFile] = []

    private var href: String?
    private var isDir = false
    private var size: Int64 = -1
    private var mtime: Int64 = 0
    private var buffer = ""

    private let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return df
    }()

    init(baseURL: URL) { self.baseURL = baseURL }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        buffer = ""
        let name = elementName.lowercased()
        if name == "response" {
            href = nil; isDir = false; size = -1; mtime = 0
        } else if name == "collection" {
            isDir = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.lowercased()
        let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "href": href = text
        case "getcontentlength": size = Int64(text) ?? -1
        case "getlastmodified": mtime = Int64((dateFormatter.date(from: text)?.timeIntervalSince1970 ?? 0) * 1000)
        case "response":
            if let href, let resolved = URL(string: href, relativeTo: baseURL)?.absoluteURL {
                let p = RemoteFactory.normalizePath(resolved.path)
                let fileName = (p as NSString).lastPathComponent
                items.append(RemoteFile(name: fileName, path: p, isDir: isDir, size: size, mtime: mtime))
            }
        default: break
        }
        buffer = ""
    }
}

// MARK: - SMB (AMSMB2)

final class SmbFileSystem: RemoteFileSystem {
    private let manager: SMB2Manager
    private let shareName: String
    let root: String
    private var connected = false

    init(server: Server) throws {
        let addr = try RemoteFactory.parseAddr(server.url, defaultPort: 445)
        let segs = addr.path.split(separator: "/").map(String.init)
        guard let share = segs.first, !share.isEmpty else {
            throw HttpError(statusCode: 0, message: "SMB 주소에 공유 폴더 이름이 필요합니다 (예: smb://192.168.0.10/공유폴더)")
        }
        self.shareName = share
        let subPath = segs.dropFirst().joined(separator: "/")
        self.root = subPath.isEmpty ? "/" : "/\(subPath)"

        guard let hostURL = URL(string: "smb://\(addr.host):\(addr.port)") else {
            throw HttpError(statusCode: 0, message: "잘못된 SMB 주소")
        }
        let user = server.username.isEmpty ? "guest" : server.username
        let cred = URLCredential(user: user, password: server.password, persistence: .forSession)
        guard let mgr = SMB2Manager(url: hostURL, credential: cred) else {
            throw HttpError(statusCode: 0, message: "SMB 클라이언트를 초기화할 수 없습니다")
        }
        self.manager = mgr
    }

    private func ensureConnected() async throws {
        if !connected {
            try await manager.connectShare(name: shareName)
            connected = true
        }
    }

    private func smbPath(_ path: String) -> String {
        let p = RemoteFactory.normalizePath(path)
        return p == "/" ? "" : String(p.dropFirst())
    }

    func list(path: String) async throws -> [RemoteFile] {
        try await ensureConnected()
        let entries = try await manager.contentsOfDirectory(atPath: smbPath(path), recursive: false)
        var out: [RemoteFile] = []
        for entry in entries {
            guard let name = entry[.nameKey] as? String, name != ".", name != ".." else { continue }
            let type = entry[.fileResourceTypeKey] as? URLFileResourceType
            let isDir = (type == .directory)
            let size = (entry[.fileSizeKey] as? Int64) ?? -1
            let mdate = entry[.contentModificationDateKey] as? Date
            let mtime = Int64((mdate?.timeIntervalSince1970 ?? 0) * 1000)
            out.append(RemoteFile(
                name: name,
                path: RemoteFactory.childPath(dir: path, name: name),
                isDir: isDir,
                size: size,
                mtime: mtime
            ))
        }
        return out
    }

    func download(path: String, to destURL: URL, onProgress: @escaping (Int64, Int64) -> Void) async throws {
        try await ensureConnected()
        try await manager.downloadItem(atPath: smbPath(path), to: destURL) { bytes, total in
            onProgress(bytes, total)
            return true
        }
    }

    func readData(path: String, offset: UInt64, maxBytes: Int) async throws -> Data {
        try await ensureConnected()
        let range: Range<UInt64>? = maxBytes > 0 ? offset..<(offset + UInt64(maxBytes)) : nil
        return try await manager.contents(atPath: smbPath(path), range: range, progress: nil)
    }

    func close() async {
        if connected {
            try? await manager.disconnectShare()
            connected = false
        }
    }
}

// MARK: - SFTP (Citadel)

final class SftpFileSystem: RemoteFileSystem {
    private let host: String
    private let port: Int
    private let username: String
    private let password: String
    let root: String

    private var ssh: SSHClient?
    private var sftp: SFTPClient?

    init(server: Server) throws {
        let addr = try RemoteFactory.parseAddr(server.url, defaultPort: 22)
        self.host = addr.host
        self.port = addr.port
        self.username = server.username
        self.password = server.password
        self.root = addr.path
    }

    private func ensureSFTP() async throws -> SFTPClient {
        if let sftp, sftp.isActive { return sftp }
        let client = try await SSHClient.connect(
            host: host,
            port: port,
            authenticationMethod: .passwordBased(username: username, password: password),
            hostKeyValidator: .acceptAnything(),
            reconnect: .never
        )
        let channel = try await client.openSFTP()
        self.ssh = client
        self.sftp = channel
        return channel
    }

    func list(path: String) async throws -> [RemoteFile] {
        let client = try await ensureSFTP()
        let dir = RemoteFactory.normalizePath(path)
        let messages = try await client.listDirectory(atPath: dir)
        var out: [RemoteFile] = []
        for msg in messages {
            for comp in msg.components {
                let name = comp.filename
                if name == "." || name == ".." { continue }
                let isDir = comp.longname.hasPrefix("d") || ((comp.attributes.permissions ?? 0) & 0o40000 != 0)
                let size = comp.attributes.size.map { Int64($0) } ?? -1
                let mtime = comp.attributes.accessModificationTime.map { Int64($0.modificationTime.timeIntervalSince1970 * 1000) } ?? 0
                out.append(RemoteFile(
                    name: name,
                    path: RemoteFactory.childPath(dir: dir, name: name),
                    isDir: isDir,
                    size: size,
                    mtime: mtime
                ))
            }
        }
        return out
    }

    func download(path: String, to destURL: URL, onProgress: @escaping (Int64, Int64) -> Void) async throws {
        let client = try await ensureSFTP()
        let file = try await client.openFile(filePath: RemoteFactory.normalizePath(path), flags: .read)
        defer { Task { try? await file.close() } }
        let attrs = try? await file.readAttributes()
        let total = attrs?.size.map { Int64($0) } ?? -1

        FileManager.default.createFile(atPath: destURL.path, contents: nil)
        let fh = try FileHandle(forWritingTo: destURL)
        defer { try? fh.close() }

        var offset: UInt64 = 0
        let chunkSize: UInt32 = 128 * 1024
        while true {
            var buf = try await file.read(from: offset, length: chunkSize)
            let count = buf.readableBytes
            if count == 0 { break }
            if let bytes = buf.readBytes(length: count) {
                fh.write(Data(bytes))
                offset += UInt64(count)
                onProgress(Int64(offset), total)
            }
            if count < Int(chunkSize) { break }
        }
    }

    func readData(path: String, offset: UInt64, maxBytes: Int) async throws -> Data {
        let client = try await ensureSFTP()
        let file = try await client.openFile(filePath: RemoteFactory.normalizePath(path), flags: .read)
        defer { Task { try? await file.close() } }
        var buf = try await file.read(from: offset, length: UInt32(maxBytes > 0 ? maxBytes : 1_048_576))
        let bytes = buf.readBytes(length: buf.readableBytes) ?? []
        return Data(bytes)
    }

    func close() async {
        try? await sftp?.close()
        try? await ssh?.close()
        sftp = nil
        ssh = nil
    }
}

// MARK: - FTP / FTPS (Network.framework)

final class FtpFileSystem: RemoteFileSystem {
    private let host: String
    private let port: UInt16
    private let username: String
    private let password: String
    private let useTLS: Bool
    let root: String

    init(server: Server, tls: Bool) throws {
        let addr = try RemoteFactory.parseAddr(server.url, defaultPort: 21)
        self.host = addr.host
        self.port = UInt16(addr.port)
        self.username = server.username.isEmpty ? "anonymous" : server.username
        self.password = server.password
        self.useTLS = tls
        self.root = addr.path
    }

    func list(path: String) async throws -> [RemoteFile] {
        let dir = RemoteFactory.normalizePath(path)
        let conn = try await openControlConnection()
        defer { conn.cancel() }

        let (pasvHost, pasvPort) = try await enterPassive(conn)
        try await sendLine(conn, "LIST \(dir)")
        let dataConn = try await openDataConnection(host: pasvHost, port: pasvPort)
        let resp1 = try await readResponse(conn)
        if resp1.code >= 400 { throw HttpError(statusCode: resp1.code, message: "FTP LIST 실패: \(resp1.text)") }
        let rawData = try await readAllData(dataConn)
        dataConn.cancel()
        _ = try? await readResponse(conn)

        let text = String(data: rawData, encoding: .utf8) ?? String(data: rawData, encoding: .isoLatin1) ?? ""
        return parseUnixList(text, dir: dir)
    }

    func download(path: String, to destURL: URL, onProgress: @escaping (Int64, Int64) -> Void) async throws {
        let conn = try await openControlConnection()
        defer { conn.cancel() }

        let (pasvHost, pasvPort) = try await enterPassive(conn)
        try await sendLine(conn, "RETR \(RemoteFactory.normalizePath(path))")
        let dataConn = try await openDataConnection(host: pasvHost, port: pasvPort)
        let resp1 = try await readResponse(conn)
        if resp1.code >= 400 { throw HttpError(statusCode: resp1.code, message: "FTP 받기 실패: \(resp1.text)") }

        let fm = FileManager.default
        if fm.fileExists(atPath: destURL.path) { try? fm.removeItem(at: destURL) }
        fm.createFile(atPath: destURL.path, contents: nil)
        let fh = try FileHandle(forWritingTo: destURL)
        defer { try? fh.close() }

        var written: Int64 = 0
        var lastReport = Date.distantPast
        while true {
            let (chunk, complete): (Data?, Bool) = try await withCheckedThrowingContinuation { cont in
                dataConn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, err in
                    if let err { cont.resume(throwing: err); return }
                    cont.resume(returning: (data, isComplete))
                }
            }
            if let chunk, !chunk.isEmpty {
                try fh.write(contentsOf: chunk)
                written += Int64(chunk.count)
                let now = Date()
                if now.timeIntervalSince(lastReport) >= 0.25 {
                    lastReport = now
                    onProgress(written, -1)
                }
            }
            if complete || chunk == nil || chunk?.isEmpty == true { break }
        }
        dataConn.cancel()
        _ = try? await readResponse(conn)
        onProgress(written, written)
    }

    func readData(path: String, offset: UInt64, maxBytes: Int) async throws -> Data {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try await download(path: path, to: tmp) { _, _ in }
        let fh = try FileHandle(forReadingFrom: tmp)
        defer { try? fh.close() }
        try fh.seek(toOffset: offset)
        if maxBytes > 0 {
            return try fh.read(upToCount: maxBytes) ?? Data()
        }
        return try fh.readToEnd() ?? Data()
    }

    func close() async {}

    private func openControlConnection() async throws -> NWConnection {
        if useTLS && port != 990 {
            throw HttpError(
                statusCode: 0,
                message: "명시적 FTPS(AUTH TLS / STARTTLS)는 현재 지원되지 않습니다. 보안을 위해 평문 전송을 중단했습니다. 포트 990(암시적 FTPS) 또는 SFTP/WebDAV를 사용해 주세요."
            )
        }
        let params: NWParameters = useTLS ? .tls : .tcp
        let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: params)
        try await startConnection(conn)
        _ = try await readResponse(conn) // 220 banner

        try await sendLine(conn, "USER \(username)")
        let uResp = try await readResponse(conn)
        if uResp.code == 331 {
            try await sendLine(conn, "PASS \(password)")
            let pResp = try await readResponse(conn)
            if pResp.code >= 400 { throw HttpError(statusCode: pResp.code, message: "FTP 로그인 실패") }
        }
        if useTLS {
            try await sendLine(conn, "PBSZ 0")
            _ = try? await readResponse(conn)
            try await sendLine(conn, "PROT P")
            _ = try? await readResponse(conn)
        }
        try await sendLine(conn, "OPTS UTF8 ON")
        _ = try? await readResponse(conn)
        try await sendLine(conn, "TYPE I")
        _ = try await readResponse(conn)
        return conn
    }

    private func enterPassive(_ conn: NWConnection) async throws -> (String, UInt16) {
        try await sendLine(conn, "PASV")
        let resp = try await readResponse(conn)
        guard let start = resp.text.firstIndex(of: "("), let end = resp.text.firstIndex(of: ")") else {
            throw HttpError(statusCode: 0, message: "FTP PASV 응답 파싱 실패: \(resp.text)")
        }
        let nums = resp.text[resp.text.index(after: start)..<end].split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard nums.count == 6 else { throw HttpError(statusCode: 0, message: "FTP PASV 형식 오류") }
        let ip = "\(nums[0]).\(nums[1]).\(nums[2]).\(nums[3])"
        let p = UInt16((nums[4] << 8) | nums[5])
        return (ip, p)
    }

    private func openDataConnection(host: String, port: UInt16) async throws -> NWConnection {
        let params: NWParameters = useTLS ? .tls : .tcp
        let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: params)
        try await startConnection(conn)
        return conn
    }

    private func startConnection(_ conn: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let resumed = LockedFlag()
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.setIfFalse() { cont.resume() }
                case .failed(let err):
                    if resumed.setIfFalse() { cont.resume(throwing: err) }
                case .cancelled:
                    if resumed.setIfFalse() { cont.resume(throwing: CancellationError()) }
                default: break
                }
            }
            conn.start(queue: .global())
        }
    }

    private func sendLine(_ conn: NWConnection, _ line: String) async throws {
        let data = Data("\(line)\r\n".utf8)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            })
        }
    }

    private func readResponse(_ conn: NWConnection) async throws -> (code: Int, text: String) {
        var buffer = ""
        while true {
            let chunk: Data = try await withCheckedThrowingContinuation { cont in
                conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, err in
                    if let err { cont.resume(throwing: err); return }
                    cont.resume(returning: data ?? Data())
                }
            }
            if chunk.isEmpty { break }
            buffer += String(data: chunk, encoding: .utf8) ?? ""
            let lines = buffer.components(separatedBy: "\r\n").filter { !$0.isEmpty }
            if let last = lines.last, last.count >= 4, let code = Int(last.prefix(3)), last[last.index(last.startIndex, offsetBy: 3)] == " " {
                return (code, buffer)
            }
        }
        return (0, buffer)
    }

    private func readAllData(_ conn: NWConnection) async throws -> Data {
        var result = Data()
        while true {
            let (chunk, complete): (Data?, Bool) = try await withCheckedThrowingContinuation { cont in
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, err in
                    if let err { cont.resume(throwing: err); return }
                    cont.resume(returning: (data, isComplete))
                }
            }
            if let chunk { result.append(chunk) }
            if complete || chunk == nil || chunk?.isEmpty == true { break }
        }
        return result
    }

    private func parseUnixList(_ raw: String, dir: String) -> [RemoteFile] {
        var out: [RemoteFile] = []
        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: true)
            guard parts.count == 9 else { continue }
            let perms = String(parts[0])
            let size = Int64(parts[4]) ?? -1
            let name = String(parts[8])
            if name == "." || name == ".." { continue }
            out.append(RemoteFile(
                name: name,
                path: RemoteFactory.childPath(dir: dir, name: name),
                isDir: perms.hasPrefix("d"),
                size: size
            ))
        }
        return out
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func setIfFalse() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if flag { return false }
        flag = true
        return true
    }
}
