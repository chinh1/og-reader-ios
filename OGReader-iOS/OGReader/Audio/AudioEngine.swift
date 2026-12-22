import AVFoundation
import CommonCrypto
import Foundation
import MediaPlayer
import Observation
import Security
import UIKit
import UniformTypeIdentifiers

// MARK: - MediaCrypt (OGA1 AES-256-CTR)

enum MediaCrypt {
    static let magic = Data("OGA1".utf8)
    static let headerSize = 12
    private static let storeKey = "media_key_v1"

    static func deviceKey() -> Data {
        if let b64 = SecureStore.shared.get(storeKey), let d = Data(base64Encoded: b64), d.count == 32 {
            return d
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, 32, &bytes)
        let d = Data(bytes)
        SecureStore.shared.put(storeKey, d.base64EncodedString())
        return d
    }

    static func encryptData(_ plain: Data) -> Data {
        var nonce = [UInt8](repeating: 0, count: 8)
        _ = SecRandomCopyBytes(kSecRandomDefault, 8, &nonce)
        let key = deviceKey()
        let cipher = cryptCTR(data: plain, key: key, nonce: Data(nonce), offset: 0)
        var out = Data()
        out.append(magic)
        out.append(contentsOf: nonce)
        out.append(cipher)
        return out
    }

    static func decryptFileToTemp(_ url: URL) throws -> URL {
        let data = try Data(contentsOf: url)
        var plain: Data
        if data.count >= headerSize && data.prefix(4) == magic {
            let nonce = data.subdata(in: 4..<headerSize)
            let body = data.subdata(in: headerSize..<data.count)
            plain = cryptCTR(data: body, key: deviceKey(), nonce: nonce, offset: 0)
        } else {
            plain = data
        }
        Mp4Headers.dropProtectionHeaders(&plain)
        let ext = Mp4Headers.sniffExtension(plain)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dec_\(url.lastPathComponent).\(ext)")
        try plain.write(to: tmp)
        return tmp
    }

    private static func cryptCTR(data: Data, key: Data, nonce: Data, offset: UInt64) -> Data {
        var iv = [UInt8](repeating: 0, count: 16)
        for i in 0..<min(8, nonce.count) { iv[i] = nonce[i] }
        var block = offset / 16
        for i in stride(from: 15, through: 8, by: -1) {
            iv[i] = UInt8(block & 0xFF)
            block >>= 8
        }

        var cryptor: CCCryptorRef?
        let status = key.withUnsafeBytes { keyPtr in
            CCCryptorCreateWithMode(
                CCOperation(kCCEncrypt),
                CCMode(kCCModeCTR),
                CCAlgorithm(kCCAlgorithmAES),
                CCPadding(ccNoPadding),
                iv,
                keyPtr.baseAddress,
                key.count,
                nil, 0, 0,
                CCModeOptions(kCCModeOptionCTR_BE),
                &cryptor
            )
        }
        guard status == kCCSuccess, let cryptor else { return data }
        defer { CCCryptorRelease(cryptor) }

        var out = Data(count: data.count)
        var outMoved = 0
        let outCap = out.count
        _ = out.withUnsafeMutableBytes { outPtr in
            data.withUnsafeBytes { inPtr in
                CCCryptorUpdate(cryptor, inPtr.baseAddress, data.count, outPtr.baseAddress, outCap, &outMoved)
            }
        }
        return out.prefix(outMoved)
    }
}

// MARK: - MP4 Header Fix & Authenticated Stream Loader

enum Mp4Headers {
    static let headLimit = 64 * 1024

    private static func u32(_ b: Data, _ p: Int) -> Int {
        (Int(b[p]) << 24) | (Int(b[p + 1]) << 16) | (Int(b[p + 2]) << 8) | Int(b[p + 3])
    }

    private static func isType(_ b: Data, _ p: Int, _ t: String) -> Bool {
        let utf = Array(t.utf8)
        guard utf.count == 4, p + 4 <= b.count else { return false }
        return b[p] == utf[0] && b[p + 1] == utf[1] && b[p + 2] == utf[2] && b[p + 3] == utf[3]
    }

    static func dropProtectionHeaders(_ head: inout Data) {
        guard head.count >= 16, isType(head, 4, "ftyp") else { return }
        var p = 0
        while p + 8 <= head.count {
            let size = u32(head, p)
            if size < 8 { break }
            if isType(head, p + 4, "moof") || isType(head, p + 4, "mdat") { break }
            if isType(head, p + 4, "moov") {
                let end = min(p + size, head.count)
                var q = p + 8
                while q + 8 <= end {
                    let cs = u32(head, q)
                    if cs < 8 { break }
                    if isType(head, q + 4, "pssh") {
                        head[q + 4] = UInt8(ascii: "f")
                        head[q + 5] = UInt8(ascii: "r")
                        head[q + 6] = UInt8(ascii: "e")
                        head[q + 7] = UInt8(ascii: "e")
                    }
                    q += cs
                }
            }
            p += size
        }
    }

    static func dropProtectionHeaders(inFileAt url: URL) {
        guard let fh = try? FileHandle(forUpdating: url) else { return }
        defer { try? fh.close() }
        guard let fileSize = try? fh.seekToEnd(), fileSize >= 16 else { return }

        func readAt(_ offset: UInt64, count: Int) -> Data? {
            do {
                try fh.seek(toOffset: offset)
                return try fh.read(upToCount: count)
            } catch {
                return nil
            }
        }

        func readBoxHeader(at offset: UInt64, limit: UInt64) -> (size: UInt64, headerLen: UInt64, type: Data)? {
            guard offset + 8 <= limit, let h = readAt(offset, count: 8), h.count == 8 else { return nil }
            let size32 = UInt64(u32(h, 0))
            let typeData = h.subdata(in: 4..<8)
            if size32 == 1 {
                guard offset + 16 <= limit, let ext = readAt(offset + 8, count: 8), ext.count == 8 else { return nil }
                var size64: UInt64 = 0
                for b in ext { size64 = (size64 << 8) | UInt64(b) }
                guard size64 >= 16, offset + size64 <= limit else { return nil }
                return (size64, 16, typeData)
            } else if size32 == 0 {
                return (limit - offset, 8, typeData)
            } else {
                guard size32 >= 8, offset + size32 <= limit else { return nil }
                return (size32, 8, typeData)
            }
        }

        guard let head12 = readAt(0, count: 12), head12.count >= 12, isType(head12, 4, "ftyp") else { return }

        let freeBytes = Data("free".utf8)
        let moovBytes = Data("moov".utf8)
        let moofBytes = Data("moof".utf8)
        let psshBytes = Data("pssh".utf8)

        var pos: UInt64 = 0
        while let box = readBoxHeader(at: pos, limit: fileSize) {
            if box.type == moovBytes || box.type == moofBytes {
                var childPos = pos + box.headerLen
                let containerEnd = pos + box.size
                while let child = readBoxHeader(at: childPos, limit: containerEnd) {
                    if child.type == psshBytes {
                        try? fh.seek(toOffset: childPos + 4)
                        try? fh.write(contentsOf: freeBytes)
                    }
                    childPos += child.size
                }
            }
            pos += box.size
        }
    }

    static func sniffExtension(_ data: Data, mimeType: String? = nil, contentDisposition: String? = nil) -> String {
        if data.count >= 12 && isType(data, 4, "ftyp") { return "m4a" }
        if data.count >= 4 && isType(data, 0, "fLaC") { return "flac" }
        if data.count >= 4 && isType(data, 0, "RIFF") { return "wav" }
        if data.count >= 4 && isType(data, 0, "OggS") { return "ogg" }
        if data.count >= 3 && (data[0] == 0x49 && data[1] == 0x44 && data[2] == 0x33) { return "mp3" }
        if let cd = contentDisposition?.lowercased() {
            for e in ["m4b", "m4a", "mp4", "aac", "flac", "wav", "ogg", "opus", "mp3"] {
                if cd.contains(".\(e)") { return e == "m4b" ? "m4a" : e }
            }
        }
        if let mime = mimeType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() {
            if mime.contains("mp4") || mime.contains("m4a") || mime.contains("aac") { return "m4a" }
            if mime.contains("flac") { return "flac" }
            if mime.contains("wav") { return "wav" }
            if mime.contains("ogg") || mime.contains("opus") { return "ogg" }
        }
        return "mp3"
    }

    static func sniffUTType(_ data: Data, mimeType: String?, contentDisposition: String? = nil) -> String {
        if data.count >= 12 && isType(data, 4, "ftyp") { return "com.apple.m4a-audio" }
        if data.count >= 4 && isType(data, 0, "fLaC") { return "org.xiph.flac" }
        if data.count >= 4 && isType(data, 0, "RIFF") { return UTType.wav.identifier }
        if data.count >= 3 && (data[0] == 0x49 && data[1] == 0x44 && data[2] == 0x33) { return UTType.mp3.identifier }
        if data.count >= 2 && (data[0] == 0xFF && (data[1] & 0xE0) == 0xE0) { return UTType.mp3.identifier }
        if let cd = contentDisposition?.lowercased() {
            if cd.contains(".m4a") || cd.contains(".m4b") || cd.contains(".mp4") || cd.contains(".aac") { return "com.apple.m4a-audio" }
            if cd.contains(".flac") { return "org.xiph.flac" }
            if cd.contains(".wav") { return UTType.wav.identifier }
            if cd.contains(".mp3") { return UTType.mp3.identifier }
        }
        if let mime = mimeType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() {
            if mime == "audio/mpeg" || mime == "audio/mp3" { return UTType.mp3.identifier }
            if mime == "audio/mp4" || mime == "audio/x-m4a" || mime == "audio/m4a" || mime == "audio/aac" { return "com.apple.m4a-audio" }
            if mime == "audio/flac" || mime == "audio/x-flac" { return "org.xiph.flac" }
            if mime == "audio/wav" || mime == "audio/x-wav" { return UTType.wav.identifier }
            if mime.hasPrefix("audio/"), let uti = UTType(mimeType: mime)?.identifier { return uti }
        }
        return UTType.mp3.identifier
    }
}

private final class AuthenticatedStreamResourceLoader: NSObject, AVAssetResourceLoaderDelegate {
    let streamURL: URL
    let web: BookOasisWeb
    private let lock = NSLock()
    private var active: [ObjectIdentifier: RequestRunner] = [:]

    init(streamURL: URL, web: BookOasisWeb) {
        self.streamURL = streamURL
        self.web = web
    }

    func cancelAll() {
        lock.lock()
        let all = Array(active.values)
        active.removeAll()
        lock.unlock()
        for r in all { r.cancel() }
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        let key = ObjectIdentifier(loadingRequest)
        let runner = RequestRunner(streamURL: streamURL, web: web, loadingRequest: loadingRequest) { [weak self] in
            self?.lock.lock()
            self?.active.removeValue(forKey: key)
            self?.lock.unlock()
        }
        lock.lock()
        active[key] = runner
        lock.unlock()
        runner.start()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        let key = ObjectIdentifier(loadingRequest)
        lock.lock()
        let runner = active.removeValue(forKey: key)
        lock.unlock()
        runner?.cancel()
    }

    private final class RequestRunner: NSObject, URLSessionDataDelegate {
        let streamURL: URL
        let web: BookOasisWeb
        let loadingRequest: AVAssetResourceLoadingRequest
        let onDone: () -> Void

        private let stateLock = NSLock()
        private var cancelled = false
        private var bootTask: Task<Void, Never>?
        private var ownSession: URLSession?
        private var dataTask: URLSessionDataTask?
        private var retryingAuth = false
        private var reloginTried = false
        private var finishedEarly = false

        private var mime: String?
        private var contentDisposition: String?
        private var supportsRange = false
        private var totalLength: Int64 = -1
        private var toSkip: Int64 = 0
        private var headTarget = 0
        private var headBuf = Data()
        private var headerResolved = false
        private var remaining: Int64 = 0

        init(streamURL: URL, web: BookOasisWeb, loadingRequest: AVAssetResourceLoadingRequest, onDone: @escaping () -> Void) {
            self.streamURL = streamURL
            self.web = web
            self.loadingRequest = loadingRequest
            self.onDone = onDone
        }

        func start() {
            bootTask = Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.web.ensureLogin()
                    if !self.isCancelled {
                        self.launchTask(reloginFirst: false)
                    }
                } catch {
                    self.completeWithError(error)
                }
            }
        }

        func cancel() {
            stateLock.lock()
            cancelled = true
            let bt = bootTask
            let dt = dataTask
            let s = ownSession
            bootTask = nil
            dataTask = nil
            ownSession = nil
            stateLock.unlock()
            bt?.cancel()
            dt?.cancel()
            s?.invalidateAndCancel()
        }

        private var isCancelled: Bool {
            stateLock.lock()
            defer { stateLock.unlock() }
            return cancelled
        }

        private func launchTask(reloginFirst: Bool) {
            if isCancelled { return }
            let dataReq = loadingRequest.dataRequest
            let infoReq = loadingRequest.contentInformationRequest
            let startOffset = dataReq?.currentOffset ?? 0
            let wantsAll = dataReq?.requestsAllDataToEndOfResource ?? false
            let requestedLength = dataReq?.requestedLength ?? 0

            stateLock.lock()
            retryingAuth = false
            finishedEarly = false
            mime = nil
            contentDisposition = nil
            supportsRange = false
            totalLength = -1
            toSkip = 0
            headBuf = Data()
            headerResolved = false
            if let dataReq {
                remaining = wantsAll ? Int64.max : Int64(max(0, requestedLength))
                let sniffMin = (infoReq != nil) ? 1024 : 0
                headTarget = (startOffset == 0) ? (wantsAll ? Mp4Headers.headLimit : max(sniffMin, min(Mp4Headers.headLimit, max(1, requestedLength)))) : 0
            } else {
                remaining = 0
                headTarget = 1024
            }
            stateLock.unlock()

            var req = URLRequest(url: streamURL)
            req.timeoutInterval = 60
            if dataReq != nil {
                if wantsAll {
                    if startOffset > 0 {
                        req.setValue("bytes=\(startOffset)-", forHTTPHeaderField: "Range")
                    }
                } else {
                    let fetchCount = max(Int64(max(1, requestedLength)), Int64(headTarget))
                    let end = startOffset + fetchCount - 1
                    req.setValue("bytes=\(startOffset)-\(end)", forHTTPHeaderField: "Range")
                }
            } else {
                req.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
            }

            if reloginFirst {
                bootTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        try await self.web.relogin()
                        if !self.isCancelled {
                            self.beginURLTask(req)
                        }
                    } catch {
                        self.completeWithError(error)
                    }
                }
            } else {
                beginURLTask(req)
            }
        }

        private func beginURLTask(_ req: URLRequest) {
            let s = web.makeDelegateSession(self)
            let task = s.dataTask(with: req)
            stateLock.lock()
            if cancelled {
                stateLock.unlock()
                s.invalidateAndCancel()
                return
            }
            ownSession?.invalidateAndCancel()
            ownSession = s
            dataTask = task
            stateLock.unlock()
            task.resume()
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let http = response as? HTTPURLResponse else {
                completionHandler(.cancel)
                completeWithError(HttpError(statusCode: 0, message: "오디오 스트림 응답 없음"))
                return
            }
            let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            if (http.statusCode == 401 || ct.contains("text/html")) && !reloginTried {
                reloginTried = true
                retryingAuth = true
                completionHandler(.cancel)
                launchTask(reloginFirst: true)
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                completionHandler(.cancel)
                completeWithError(HttpError(statusCode: http.statusCode, message: "오디오 스트림 오류 (\(http.statusCode))"))
                return
            }

            let startOffset = loadingRequest.dataRequest?.currentOffset ?? 0
            mime = http.value(forHTTPHeaderField: "Content-Type")
            contentDisposition = http.value(forHTTPHeaderField: "Content-Disposition")
            supportsRange = http.statusCode == 206 || (http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased().contains("bytes") == true)
            if let cr = http.value(forHTTPHeaderField: "Content-Range"),
               let slash = cr.lastIndex(of: "/"),
               let parsed = Int64(cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)) {
                totalLength = parsed
            } else if http.statusCode == 200 && http.expectedContentLength > 0 {
                totalLength = http.expectedContentLength
            }
            toSkip = (http.statusCode == 200 && startOffset > 0) ? startOffset : 0
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            if isCancelled || retryingAuth || finishedEarly { return }
            var slice = data
            if toSkip > 0 {
                if Int64(slice.count) <= toSkip {
                    toSkip -= Int64(slice.count)
                    return
                }
                slice = slice.subdata(in: Int(toSkip)..<slice.count)
                toSkip = 0
            }

            if !headerResolved && headTarget > 0 {
                headBuf.append(slice)
                if headBuf.count < headTarget {
                    return
                }
                let exactHead = headBuf.prefix(headTarget)
                let tail = headBuf.dropFirst(headTarget)
                var fixed = Data(exactHead)
                if (loadingRequest.dataRequest?.currentOffset ?? 0) == 0 {
                    Mp4Headers.dropProtectionHeaders(&fixed)
                }
                headBuf.removeAll(keepingCapacity: false)
                resolveInfoAndRespond(fixed)
                if !tail.isEmpty {
                    forwardBody(Data(tail))
                }
                return
            }

            if !headerResolved {
                resolveInfoAndRespond(Data())
            }
            forwardBody(slice)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if retryingAuth { return }
            if finishedEarly {
                completeSuccess()
                return
            }
            if isCancelled {
                onDone()
                return
            }
            if let error {
                if (error as NSError).code == NSURLErrorCancelled && isCancelled {
                    onDone()
                    return
                }
                completeWithError(error)
                return
            }
            if !headerResolved {
                if (loadingRequest.dataRequest?.currentOffset ?? 0) == 0 && !headBuf.isEmpty {
                    Mp4Headers.dropProtectionHeaders(&headBuf)
                }
                let pending = headBuf
                headBuf.removeAll(keepingCapacity: false)
                resolveInfoAndRespond(pending)
            }
            completeSuccess()
        }

        private func resolveInfoAndRespond(_ chunk: Data) {
            headerResolved = true
            if let infoReq = loadingRequest.contentInformationRequest {
                infoReq.contentType = Mp4Headers.sniffUTType(chunk, mimeType: mime, contentDisposition: contentDisposition)
                infoReq.isByteRangeAccessSupported = supportsRange
                if totalLength > 0 {
                    infoReq.contentLength = totalLength
                }
            }
            if !chunk.isEmpty {
                forwardBody(chunk)
            }
        }

        private func forwardBody(_ data: Data) {
            guard let dataReq = loadingRequest.dataRequest, remaining > 0, !data.isEmpty else {
                if loadingRequest.dataRequest == nil && headerResolved {
                    finishedEarly = true
                    dataTask?.cancel()
                }
                return
            }
            let take = Int(min(Int64(data.count), remaining))
            dataReq.respond(with: data.prefix(take))
            remaining -= Int64(take)
            if remaining == 0 {
                finishedEarly = true
                dataTask?.cancel()
            }
        }

        private func completeSuccess() {
            stateLock.lock()
            let wasCancelled = cancelled
            cancelled = true
            let s = ownSession
            dataTask = nil
            bootTask = nil
            ownSession = nil
            stateLock.unlock()
            s?.finishTasksAndInvalidate()
            if !wasCancelled {
                loadingRequest.finishLoading()
            }
            onDone()
        }

        private func completeWithError(_ err: Error) {
            stateLock.lock()
            let wasCancelled = cancelled
            cancelled = true
            let dt = dataTask
            let s = ownSession
            dataTask = nil
            bootTask = nil
            ownSession = nil
            stateLock.unlock()
            dt?.cancel()
            s?.invalidateAndCancel()
            if !wasCancelled {
                loadingRequest.finishLoading(with: err)
            }
            onDone()
        }
    }
}

// MARK: - Audio Playback Manager

@Observable
final class AudioPlaybackManager {
    static let shared = AudioPlaybackManager()

    private(set) var book: AudioBook?
    private(set) var playing = false
    private(set) var trackIndex = 0
    private(set) var positionSec: Double = 0
    private(set) var durationSec: Double = 0
    private(set) var error: String?
    private(set) var statusNote: String?
    private(set) var sleepAt: Date?
    private(set) var sleepAtTrackEnd = false

    var rate: Float {
        didSet {
            let clamped = max(0.5, min(2.0, rate))
            if rate != clamped { rate = clamped; return }
            UserDefaults.standard.set(clamped, forKey: "audio_speed")
            if playing {
                player?.rate = clamped
                audioPlayer?.rate = clamped
            }
        }
    }

    private var player: AVPlayer?
    private var audioPlayer: AVAudioPlayer?
    private var web: BookOasisWeb?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var failedObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var positionTimer: Timer?
    private var resourceLoader: AuthenticatedStreamResourceLoader?
    private let loaderQueue = DispatchQueue(label: "og.audio.loader")
    private var playGeneration = 0
    private var sleepTimer: Timer?
    private var tempDecryptedURL: URL?
    private var lastSavedAt = Date.distantPast
    private var listenedAccum: Double = 0
    private var lastTickDate = Date()
    private var cachedArtworkBookId: String?
    private var cachedArtwork: MPMediaItemArtwork?

    private init() {
        let saved = UserDefaults.standard.object(forKey: "audio_speed") as? Float ?? 1.0
        self.rate = max(0.5, min(2.0, saved))
        setupRemoteCommands()
    }

    func open(book: AudioBook, web: BookOasisWeb? = nil, startTrack: Int? = nil, startSec: Double? = nil) {
        self.book = book
        self.web = web
        self.error = nil

        let idx = startTrack ?? book.tracks.firstIndex(where: { $0.id == book.startTrackId }) ?? 0
        let sec = startSec ?? (startTrack == nil && idx < book.tracks.count && book.tracks[idx].id == book.startTrackId ? book.startSeconds : 0)

        configureSession()
        loadAndPlay(track: max(0, min(idx, max(0, book.tracks.count - 1))), atSeconds: sec, autoPlay: true)
        addOrUpdateLibraryRow(book: book)
    }

    func togglePlayPause() {
        if let ap = audioPlayer {
            if playing {
                ap.pause()
                playing = false
                saveNow(completed: false)
            } else {
                ap.rate = rate
                ap.play()
                playing = true
            }
            updateNowPlaying()
            return
        }
        guard let player else { return }
        if playing {
            player.pause()
            playing = false
            saveNow(completed: false)
        } else {
            player.play()
            player.rate = rate
            playing = true
        }
        updateNowPlaying()
    }

    func seek(toSeconds sec: Double) {
        let clamped = max(0, sec)
        if let ap = audioPlayer {
            ap.currentTime = min(clamped, max(0, ap.duration > 0 ? ap.duration - 0.1 : clamped))
            positionSec = ap.currentTime
            updateNowPlaying()
            return
        }
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player?.seek(to: target)
        positionSec = clamped
        updateNowPlaying()
    }

    func seekBy(deltaSec: Double) {
        let target = max(0, min(durationSec > 0 ? durationSec : positionSec + deltaSec, positionSec + deltaSec))
        seek(toSeconds: target)
    }

    func selectTrack(_ index: Int) {
        guard let book, index >= 0, index < book.tracks.count else { return }
        loadAndPlay(track: index, atSeconds: 0, autoPlay: true)
    }

    func nextTrack() {
        guard let book else { return }
        if trackIndex + 1 < book.tracks.count {
            selectTrack(trackIndex + 1)
        }
    }

    func prevTrack() {
        if positionSec > 5 || trackIndex == 0 {
            seek(toSeconds: 0)
        } else {
            selectTrack(trackIndex - 1)
        }
    }

    func goToChapter(_ chapter: AudioChapter) {
        guard let book, chapter.track >= 0, chapter.track < book.tracks.count else { return }
        loadAndPlay(track: chapter.track, atSeconds: chapter.startSec, autoPlay: true)
    }

    func setSleepTimer(minutes: Int) {
        sleepTimer?.invalidate()
        sleepAtTrackEnd = false
        if minutes <= 0 {
            sleepAt = nil
            return
        }
        sleepAt = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(minutes * 60), repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.player?.pause()
                self?.audioPlayer?.pause()
                self?.playing = false
                self?.sleepAt = nil
                self?.saveNow(completed: false)
            }
        }
    }

    func setSleepAtTrackEnd() {
        sleepTimer?.invalidate()
        sleepAt = nil
        sleepAtTrackEnd = true
    }

    func close() {
        saveNow(completed: false)
        cleanupObservers()
        audioPlayer?.stop()
        audioPlayer = nil
        if let tmp = tempDecryptedURL { try? FileManager.default.removeItem(at: tmp); tempDecryptedURL = nil }
        player?.pause()
        player = nil
        audioPlayer?.stop()
        audioPlayer = nil
        book = nil
        playing = false
        cachedArtworkBookId = nil
        cachedArtwork = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func loadAndPlay(track index: Int, atSeconds sec: Double, autoPlay: Bool, forceTempFile: Bool = false) {
        guard let book, index < book.tracks.count else { return }
        let useTemp = forceTempFile || Self.needsTempFallback(bookId: book.id)
        cleanupObservers()
        audioPlayer?.stop()
        audioPlayer = nil
        if let tmp = tempDecryptedURL { try? FileManager.default.removeItem(at: tmp); tempDecryptedURL = nil }

        playGeneration += 1
        let gen = playGeneration
        trackIndex = index
        let track = book.tracks[index]
        positionSec = sec
        durationSec = track.durationSec
        error = nil

        Task {
            do {
                let item: AVPlayerItem
                var localFileURL: URL? = nil
                var createdLoader: AuthenticatedStreamResourceLoader?
                let keptURL = AudioDownloadManager.shared.localFileURL(bookRowId: book.rowId, trackId: track.id)
                if let keptURL, FileManager.default.fileExists(atPath: keptURL.path) {
                    let dec = try MediaCrypt.decryptFileToTemp(keptURL)
                    await MainActor.run { self.tempDecryptedURL = dec }
                    localFileURL = dec
                    item = AVPlayerItem(url: dec)
                } else if let localPath = track.localPath, FileManager.default.fileExists(atPath: localPath) {
                    let u = URL(fileURLWithPath: localPath)
                    localFileURL = u
                    item = AVPlayerItem(url: u)
                } else if let uriStr = track.uri, let u = URL(string: uriStr) {
                    if u.isFileURL { localFileURL = u }
                    item = AVPlayerItem(url: u)
                } else if !forceTempFile, let cached = Self.cachedTrackURL(bookId: book.id, trackId: track.id) {
                    Mp4Headers.dropProtectionHeaders(inFileAt: cached)
                    await MainActor.run { self.statusNote = nil }
                    localFileURL = cached
                    item = AVPlayerItem(url: cached)
                } else if let web {
                    let streamPath = "/api/media/audiobooks/\(book.id)/tracks/\(track.id)/stream"
                    if useTemp {
                        if let stale = Self.cachedTrackURL(bookId: book.id, trackId: track.id) {
                            try? FileManager.default.removeItem(at: stale)
                        }
                        await MainActor.run {
                            self.statusNote = "오디오 파일 다운로드 중..."
                        }
                        let tmpFile = try await web.downloadToTemp(streamPath, trackId: track.id)
                        let cached = Self.storeTrackCache(from: tmpFile, bookId: book.id, trackId: track.id) ?? tmpFile
                        await MainActor.run {
                            if cached == tmpFile { self.tempDecryptedURL = tmpFile }
                            self.statusNote = nil
                        }
                        localFileURL = cached
                        item = AVPlayerItem(url: cached)
                    } else {
                        await MainActor.run { self.statusNote = "스트리밍 연결 중..." }
                        try await web.ensureLogin()
                        let streamStr = web.absolute(streamPath)
                        guard let streamURL = URL(string: streamStr) else {
                            throw URLError(.badURL)
                        }
                        let cookies = web.cookiesForStreaming(url: streamURL)
                        let asset = AVURLAsset(url: streamURL, options: [
                            AVURLAssetHTTPCookiesKey: cookies,
                            AVURLAssetPreferPreciseDurationAndTimingKey: false
                        ])
                        item = AVPlayerItem(asset: asset)
                    }
                } else {
                    throw HttpError(statusCode: 0, message: "재생할 수 있는 오디오 주소가 없습니다")
                }

                await MainActor.run {
                    guard self.playGeneration == gen else {
                        createdLoader?.cancelAll()
                        return
                    }
                    self.resourceLoader = createdLoader
                    item.preferredForwardBufferDuration = 5
                    let p = AVPlayer(playerItem: item)
                    p.automaticallyWaitsToMinimizeStalling = false
                    self.player = p
                    self.attachObservers(to: p, item: item, trackIndex: index, seekSec: sec, autoPlay: autoPlay, canFallbackToTemp: !useTemp, localURL: localFileURL)
                    if sec > 0 {
                        let tol = CMTime(seconds: 0.25, preferredTimescale: 600)
                        p.seek(to: CMTime(seconds: sec, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol)
                    }
                    if autoPlay {
                        p.playImmediately(atRate: self.rate)
                        self.playing = true
                    }
                    self.updateNowPlaying()
                    if !useTemp && self.web != nil {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self, weak item] in
                            guard let self, let item, self.playGeneration == gen else { return }
                            if item.status != .readyToPlay {
                                self.statusNote = "빠른 파일 수신으로 전환 중..."
                                self.loadAndPlay(track: index, atSeconds: sec, autoPlay: autoPlay, forceTempFile: true)
                            }
                        }
                    }
                }
            } catch {
                await MainActor.run {
                    guard self.playGeneration == gen else { return }
                    self.statusNote = nil
                    self.error = Self.describeError(error)
                    self.playing = false
                }
            }
        }
    }

    private static let tempFallbackKey = "audio_force_temp_books"

    private static func needsTempFallback(bookId: Int) -> Bool {
        let arr = UserDefaults.standard.array(forKey: tempFallbackKey) as? [Int] ?? []
        return arr.contains(bookId)
    }

    private static func markNeedsTempFallback(bookId: Int?) {
        guard let bookId else { return }
        var arr = UserDefaults.standard.array(forKey: tempFallbackKey) as? [Int] ?? []
        if !arr.contains(bookId) {
            arr.append(bookId)
            if arr.count > 100 { arr.removeFirst(arr.count - 100) }
            UserDefaults.standard.set(arr, forKey: tempFallbackKey)
        }
    }

    private static func cacheDir() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("og_audio_cache", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private static func cachedTrackURL(bookId: Int, trackId: Int) -> URL? {
        let prefix = "track_\(bookId)_\(trackId)."
        let dir = cacheDir()
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return nil }
        return files.first { $0.lastPathComponent.hasPrefix(prefix) }
    }

    private static func storeTrackCache(from tmp: URL, bookId: Int, trackId: Int) -> URL? {
        let dir = cacheDir()
        let ext = tmp.pathExtension.isEmpty ? "mp3" : tmp.pathExtension
        let dest = dir.appendingPathComponent("track_\(bookId)_\(trackId).\(ext)")
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.moveItem(at: tmp, to: dest)
        } catch {
            return nil
        }
        if let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) {
            var total: Int64 = 0
            var entries: [(url: URL, size: Int64, date: Date)] = []
            for u in items {
                let rv = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let sz = Int64(rv?.fileSize ?? 0)
                total += sz
                entries.append((u, sz, rv?.contentModificationDate ?? .distantPast))
            }
            if total > 500 * 1024 * 1024 {
                for e in entries.sorted(by: { $0.date < $1.date }) {
                    if total <= 350 * 1024 * 1024 { break }
                    if e.url.lastPathComponent != dest.lastPathComponent {
                        try? FileManager.default.removeItem(at: e.url)
                        total -= e.size
                    }
                }
            }
        }
        return dest
    }

    private static func describeError(_ err: Error?) -> String {
        guard let err else { return "오디오 스트림을 열 수 없습니다" }
        let ns = err as NSError
        var msg = "\(err.localizedDescription) [\(ns.domain):\(ns.code)]"
        if let under = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            msg += " (\(under.domain):\(under.code))"
        }
        return msg
    }

    private func attachObservers(to p: AVPlayer, item: AVPlayerItem, trackIndex: Int, seekSec: Double, autoPlay: Bool, canFallbackToTemp: Bool, localURL: URL? = nil) {
        lastTickDate = Date()
        statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self, weak p] it, _ in
            Task { @MainActor in
                guard let self, let p, self.player === p else { return }
                switch it.status {
                case .failed:
                    if canFallbackToTemp && self.book != nil && self.web != nil {
                        Self.markNeedsTempFallback(bookId: self.book?.id)
                        self.statusNote = "임시 파일로 받아서 재생 중... (\(Self.describeError(it.error)))"
                        self.loadAndPlay(track: trackIndex, atSeconds: seekSec, autoPlay: autoPlay, forceTempFile: true)
                        return
                    }
                    if let localURL {
                        _ = self.tryFallbackAudioPlayer(url: localURL, atSeconds: seekSec, autoPlay: autoPlay, originalError: it.error)
                        return
                    }
                    self.statusNote = nil
                    self.error = Self.describeError(it.error)
                    self.playing = false
                case .readyToPlay:
                    self.statusNote = nil
                    let d = it.duration.seconds
                    if d.isFinite && d > 0 {
                        self.durationSec = d
                    }
                    if self.playing, p.rate == 0 {
                        p.play()
                        if self.rate != 1.0 { p.rate = self.rate }
                    }
                default:
                    break
                }
            }
        }

        failedObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self, weak p] note in
            guard let self, let p, self.player === p else { return }
            let err = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            if canFallbackToTemp && self.book != nil && self.web != nil {
                Self.markNeedsTempFallback(bookId: self.book?.id)
                self.statusNote = "보호 헤더 정리 후 재생 중... (\(Self.describeError(err)))"
                self.loadAndPlay(track: trackIndex, atSeconds: max(seekSec, self.positionSec), autoPlay: autoPlay, forceTempFile: true)
            } else if let localURL {
                _ = self.tryFallbackAudioPlayer(url: localURL, atSeconds: max(seekSec, self.positionSec), autoPlay: autoPlay, originalError: err)
            } else {
                self.statusNote = nil
                self.error = Self.describeError(err)
                self.playing = false
            }
        }

        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = p.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self, weak p] time in
            guard let self, let p, self.player === p else { return }
            self.positionSec = max(0, time.seconds)
            if let dur = p.currentItem?.duration.seconds, dur.isFinite, dur > 0 {
                self.durationSec = dur
            }
            let now = Date()
            if self.playing {
                let dt = now.timeIntervalSince(self.lastTickDate)
                if dt > 0 && dt < 2.0 {
                    self.listenedAccum += dt
                }
            }
            self.lastTickDate = now
            if self.playing && now.timeIntervalSince(self.lastSavedAt) >= 15 {
                self.saveNow(completed: false)
            }
            self.updateNowPlaying()
        }

        positionTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self, weak p] _ in
            Task { @MainActor in
                guard let self, let p, self.player === p, self.playing else { return }
                let cur = p.currentTime().seconds
                if cur.isFinite && cur >= 0 {
                    self.positionSec = cur
                }
                if let dur = p.currentItem?.duration.seconds, dur.isFinite, dur > 0 {
                    self.durationSec = dur
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self, weak p] _ in
            guard let self, let p, self.player === p, let book = self.book else { return }
            if self.sleepAtTrackEnd {
                self.sleepAtTrackEnd = false
                self.playing = false
                self.saveNow(completed: false)
                return
            }
            if self.trackIndex + 1 < book.tracks.count {
                self.selectTrack(self.trackIndex + 1)
            } else {
                self.playing = false
                self.saveNow(completed: true)
            }
        }
    }

    private func cleanupObservers() {
        if let obs = timeObserver {
            player?.removeTimeObserver(obs)
            timeObserver = nil
        }
        if let endObs = endObserver {
            NotificationCenter.default.removeObserver(endObs)
            endObserver = nil
        }
        if let failObs = failedObserver {
            NotificationCenter.default.removeObserver(failObs)
            failedObserver = nil
        }
        statusObserver?.invalidate()
        statusObserver = nil
        positionTimer?.invalidate()
        positionTimer = nil
        resourceLoader?.cancelAll()
        resourceLoader = nil
    }

    private func tryFallbackAudioPlayer(url: URL, atSeconds sec: Double, autoPlay: Bool, originalError: Error?) -> Bool {
        do {
            let ap = try AVAudioPlayer(contentsOf: url)
            ap.enableRate = true
            ap.rate = self.rate
            ap.currentTime = max(0, min(sec, max(0, ap.duration - 0.1)))
            guard ap.prepareToPlay() else {
                self.statusNote = nil
                self.error = "\(Self.describeError(originalError)) / AP:prepareToPlay=false | \(Self.fileDiagnostic(url: url))"
                self.playing = false
                return false
            }

            cleanupObservers()
            player?.pause()
            player = nil
            audioPlayer = ap
            statusNote = nil
            error = nil
            if ap.duration > 0 { durationSec = ap.duration }
            positionSec = ap.currentTime
            if autoPlay {
                ap.play()
                playing = true
            }
            lastTickDate = Date()
            updateNowPlaying()

            positionTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self, weak ap] _ in
                Task { @MainActor in
                    guard let self, let ap, self.audioPlayer === ap else { return }
                    if ap.duration > 0 { self.durationSec = ap.duration }
                    self.positionSec = max(0, ap.currentTime)
                    let now = Date()
                    if self.playing && ap.isPlaying {
                        let dt = now.timeIntervalSince(self.lastTickDate)
                        if dt > 0 && dt < 2.0 { self.listenedAccum += dt }
                    }
                    self.lastTickDate = now
                    if self.playing && now.timeIntervalSince(self.lastSavedAt) >= 15 {
                        self.saveNow(completed: false)
                    }
                    self.updateNowPlaying()
                    if self.playing && !ap.isPlaying && ap.duration > 0 && ap.currentTime >= ap.duration - 0.6 {
                        if self.sleepAtTrackEnd {
                            self.sleepAtTrackEnd = false
                            self.playing = false
                            self.saveNow(completed: false)
                        } else if let book = self.book, self.trackIndex + 1 < book.tracks.count {
                            self.selectTrack(self.trackIndex + 1)
                        } else {
                            self.playing = false
                            self.saveNow(completed: true)
                        }
                    }
                }
            }
            return true
        } catch {
            self.statusNote = nil
            self.error = "\(Self.describeError(originalError)) / AP:\(Self.describeError(error)) | \(Self.fileDiagnostic(url: url))"
            self.playing = false
            return false
        }
    }

    private static func fileDiagnostic(url: URL) -> String {
        let exists = FileManager.default.fileExists(atPath: url.path)
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let sz = (attrs?[.size] as? NSNumber)?.int64Value ?? -1
        let mb = sz >= 0 ? String(format: "%.1fMB", Double(sz) / (1024 * 1024)) : "?"
        var headHex = ""
        if let fh = try? FileHandle(forReadingFrom: url), let d = try? fh.read(upToCount: 16) {
            try? fh.close()
            headHex = d.map { String(format: "%02x", $0) }.joined()
        }
        return "[\(url.pathExtension) ex:\(exists ? 1 : 0) \(mb) \(headHex)]"
    }

    private func saveNow(completed: Bool) {
        guard let book else { return }
        lastSavedAt = Date()
        let rowId = book.rowId
        let sec = positionSec

        if listenedAccum >= 5 {
            let add = Int64(listenedAccum)
            listenedAccum = 0
            let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
            if !rowId.isEmpty {
                AppDatabase.shared.addReadingSeconds(day: df.string(from: Date()), bookId: rowId, add: add)
            }
        }

        let durs = book.tracks.enumerated().map { i, t -> Double in
            if t.durationSec <= 0 && i == trackIndex && durationSec > 0 { return durationSec }
            return t.durationSec
        }
        let known = durs.filter { $0 > 0 }
        let avg = known.isEmpty ? 0 : known.reduce(0, +) / Double(known.count)
        let filled = durs.map { $0 > 0 ? $0 : avg }
        let total = filled.reduce(0, +)
        let before = filled.prefix(trackIndex).reduce(0, +)
        let overall: Float = completed ? 1.0 : (total > 0 ? Float(min(1, (before + sec) / total)) : 0)

        if !rowId.isEmpty {
            AppDatabase.shared.savePosition(bookId: rowId, spineIndex: trackIndex, fraction: Float(sec), progress: overall)
            if completed {
                AppDatabase.shared.setFinished(bookId: rowId, finishedAt: Int64(Date().timeIntervalSince1970 * 1000))
            }
        }

        if !book.own, let web, trackIndex < book.tracks.count {
            let tid = book.tracks[trackIndex].id
            let r = Double(rate)
            let pct = Double(overall * 100)
            Task.detached {
                await web.syncProgress(audiobookId: book.id, trackId: tid, seconds: sec, rate: r, percent: pct, completed: completed)
            }
        }
    }

    private func addOrUpdateLibraryRow(book: AudioBook) {
        guard !book.rowId.isEmpty else { return }
        let rowId = book.rowId
        let old = AppDatabase.shared.getBook(rowId)
        let kept = AudioDownloadManager.shared.isBookKept(rowId: rowId)
        let row = BookEntity(
            id: rowId,
            title: old?.title ?? book.title,
            author: book.author ?? old?.author,
            language: nil, identifier: nil,
            addedAt: old?.addedAt ?? Int64(Date().timeIntervalSince1970 * 1000),
            lastReadAt: Int64(Date().timeIntervalSince1970 * 1000),
            finishedAt: old?.finishedAt,
            spineIndex: old?.spineIndex ?? 0,
            chapterFraction: old?.chapterFraction ?? 0,
            progress: old?.progress ?? 0,
            sourceUrl: old?.sourceUrl,
            opdsId: old?.opdsId ?? "audiobook:\(book.serverId):\(book.id)",
            fileBytes: old?.fileBytes ?? 0,
            hasCover: old?.hasCover ?? false,
            format: BookFormat.audiobook,
            pinned: kept,
            kosyncDoc: nil, origin: old?.origin
        )
        AppDatabase.shared.upsertBook(row)

        if let coverUrl = book.coverUrl, !row.hasCover, let web {
            Task {
                if let data = try? await web.bytes(coverUrl) {
                    let dest = BookStore.shared.coverURL(for: rowId)
                    try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? data.write(to: dest)
                    var updated = row; updated.hasCover = true
                    AppDatabase.shared.upsertBook(updated)
                    await MainActor.run {
                        if self.cachedArtworkBookId == rowId {
                            self.cachedArtworkBookId = nil
                            self.cachedArtwork = nil
                        }
                    }
                }
            }
        }
    }

    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.allowBluetooth, .allowBluetoothA2DP])
        try? session.setActive(true)
    }

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            guard let self, self.book != nil else { return .commandFailed }
            if !self.playing { self.togglePlayPause() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            guard let self, self.book != nil else { return .commandFailed }
            if self.playing { self.togglePlayPause() }
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            guard let self, self.book != nil else { return .commandFailed }
            self.seekBy(deltaSec: -15)
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [30]
        center.skipForwardCommand.addTarget { [weak self] _ in
            guard let self, self.book != nil else { return .commandFailed }
            self.seekBy(deltaSec: 30)
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            guard let self, self.book != nil else { return .commandFailed }
            self.nextTrack()
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            guard let self, self.book != nil else { return .commandFailed }
            self.prevTrack()
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let book else { return }
        let trackTitle = (trackIndex < book.tracks.count) ? book.tracks[trackIndex].title : book.title
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: trackTitle,
            MPMediaItemPropertyAlbumTitle: book.title,
            MPMediaItemPropertyArtist: book.author ?? "",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: positionSec,
            MPMediaItemPropertyPlaybackDuration: durationSec,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? rate : 0
        ]
        if cachedArtworkBookId != book.rowId {
            cachedArtworkBookId = book.rowId
            let coverFile = BookStore.shared.coverURL(for: book.rowId)
            if let img = UIImage(contentsOfFile: coverFile.path) {
                cachedArtwork = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            } else {
                cachedArtwork = nil
            }
        }
        if let art = cachedArtwork {
            info[MPMediaItemPropertyArtwork] = art
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

// MARK: - Audiobook Downloads

@Observable
final class AudioDownloadManager {
    static let shared = AudioDownloadManager()

    struct TrackJob: Identifiable {
        let id: String
        let bookTitle: String
        let trackTitle: String
        var progress: Double = 0
        var done = false
        var error: String?
    }

    private(set) var jobs: [TrackJob] = []

    var rootDir: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("audiobooks", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private init() {}

    func localFileURL(bookRowId: String, trackId: Int) -> URL? {
        guard !bookRowId.isEmpty else { return nil }
        return rootDir.appendingPathComponent(bookRowId).appendingPathComponent("\(trackId).ogr")
    }

    func isBookKept(rowId: String) -> Bool {
        let dir = rootDir.appendingPathComponent(rowId)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return files.contains { $0.hasSuffix(".ogr") }
    }

    func downloadBook(_ book: AudioBook, web: BookOasisWeb) {
        let rowId = book.rowId
        guard !rowId.isEmpty else { return }
        let dir = rootDir.appendingPathComponent(rowId, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(book) {
            try? data.write(to: dir.appendingPathComponent("book.json"))
        }

        var pending: [(AudioTrack, String, URL)] = []
        for track in book.tracks {
            let dest = dir.appendingPathComponent("\(track.id).ogr")
            if FileManager.default.fileExists(atPath: dest.path) { continue }
            let jobId = "\(rowId)_\(track.id)"
            jobs.append(TrackJob(id: jobId, bookTitle: book.title, trackTitle: track.title))
            pending.append((track, jobId, dest))
        }
        guard !pending.isEmpty else { return }
        Task {
            for (track, jobId, dest) in pending {
                do {
                    let bytes = try await web.bytes("/api/media/audiobooks/\(book.id)/tracks/\(track.id)/stream")
                    try autoreleasepool {
                        let encrypted = MediaCrypt.encryptData(bytes)
                        try encrypted.write(to: dest, options: .atomic)
                    }
                    await MainActor.run {
                        if let i = self.jobs.firstIndex(where: { $0.id == jobId }) {
                            self.jobs[i].progress = 1
                            self.jobs[i].done = true
                        }
                        AppDatabase.shared.setPinned(bookId: rowId, pinned: true)
                    }
                } catch {
                    await MainActor.run {
                        if let i = self.jobs.firstIndex(where: { $0.id == jobId }) {
                            self.jobs[i].error = error.localizedDescription
                        }
                    }
                }
            }
        }
    }

    func deleteDownloadedAudio(rowId: String) {
        try? FileManager.default.removeItem(at: rootDir.appendingPathComponent(rowId))
        AppDatabase.shared.setPinned(bookId: rowId, pinned: false)
    }
}

// MARK: - Own Local Audio Folder Importer

enum OwnAudioImporter {
    static func importFolder(urls: [URL], title: String) -> BookEntity {
        let id = "ao_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)
        let dir = AudioDownloadManager.shared.rootDir.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var tracks: [AudioTrack] = []
        var totalSize: Int64 = 0
        let sorted = urls.sorted { ShelfSearch.naturalCompare($0.lastPathComponent, $1.lastPathComponent) == .orderedAscending }
        for (i, url) in sorted.enumerated() {
            let acc = url.startAccessingSecurityScopedResource()
            defer { if acc { url.stopAccessingSecurityScopedResource() } }
            let dest = dir.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.copyItem(at: url, to: dest)
            let sz = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int64) ?? 0
            totalSize += sz
            let name = url.deletingPathExtension().lastPathComponent
            tracks.append(AudioTrack(id: i + 1, title: name, durationSec: 0, localPath: dest.path))
        }

        let book = AudioBook(id: abs(id.hashValue), title: title, author: nil, coverUrl: nil, tracks: tracks, own: true, shelfId: id)
        if let data = try? JSONEncoder().encode(book) {
            try? data.write(to: dir.appendingPathComponent("book.json"))
        }

        let entity = BookEntity(
            id: id, title: title, author: nil, language: nil, identifier: nil,
            addedAt: Int64(Date().timeIntervalSince1970 * 1000),
            lastReadAt: nil, finishedAt: nil, spineIndex: 0, chapterFraction: 0, progress: 0,
            sourceUrl: nil, opdsId: nil, fileBytes: totalSize, hasCover: false,
            format: BookFormat.audiobook, pinned: true, kosyncDoc: nil, origin: nil
        )
        AppDatabase.shared.upsertBook(entity)
        return entity
    }

    static func loadOwnBook(rowId: String) -> AudioBook? {
        let url = AudioDownloadManager.shared.rootDir.appendingPathComponent(rowId).appendingPathComponent("book.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(AudioBook.self, from: data)
    }
}
