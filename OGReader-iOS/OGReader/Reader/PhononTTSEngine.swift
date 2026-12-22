import CryptoKit
import Foundation
import Observation
import UIKit
import WebKit

enum PhononVoice: String, CaseIterable, Identifiable {
    case hyesun = "Hyesun"
    case yerin = "Yerin"
    case mijin = "Mijin"
    case hyunwoo = "Hyunwoo"
    case jinwoo = "Jinwoo"
    case kyungmin = "Kyungmin"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .yerin: return "Yerin (여)"
        case .mijin: return "Mijin (여)"
        case .hyesun: return "Hyesun (여)"
        case .hyunwoo: return "Hyunwoo (남)"
        case .jinwoo: return "Jinwoo (남)"
        case .kyungmin: return "Kyungmin (남)"
        }
    }

    var remoteFileName: String {
        switch self {
        case .yerin: return "m53CDWnTOObw46D8.safetensors"
        case .mijin: return "H0WjBRkRqKpzxPh5.safetensors"
        case .hyesun: return "HCTEsoihszkrGi2w.safetensors"
        case .hyunwoo: return "6IV9sp4Tw1mEQxLL.safetensors"
        case .jinwoo: return "aQtjZAz2UFAnBlsT.safetensors"
        case .kyungmin: return "QXVwBfAKlTCQJyrp.safetensors"
        }
    }
}

@Observable
@MainActor
final class PhononTTSEngine: NSObject {
    static let shared = PhononTTSEngine()

    private(set) var isDownloading = false
    private(set) var downloadProgress: Double = 0
    private(set) var statusText: String?
    private(set) var isReady = false

    private let mirrorBase = "https://github.com/leeyj/BookOasis_stable/releases/download/phonon-40m-ko-465cbb0"
    private let libBase = "https://raw.githubusercontent.com/leeyj/BookOasis_stable/main/static/lib/phonon-tts"
    private let voicesBase = "https://huggingface.co/gradium/phonon-voices/resolve/bedb08b99d9e5470eb17fc0005b0049c7e54f748/voices"

    private let modelHashes: [String: String] = [
        "config.json": "1828163e7db99f6f3ad287aa3c56296e6abcfe521a1031cd4bf974505c19163e",
        "tokenizer.json": "d3fe07052b5b7c798011e086a3e39a964689782adef4198aad783e30ef383ac8",
        "model.q8.gguf": "d873673cb6e17503d4f64e4ce42454075b8ff661954233c397894f0e976d6151",
    ]

    private let libFiles: [String] = [
        "index.js", "client.js", "device.js", "fetch.js",
        "gpu/codec.js", "gpu/dispatch.js", "gpu/engine.js", "gpu/gguf.js",
        "gpu/kernels.js", "gpu/lm.js", "gpu/support.js", "gpu/weights.js",
        "hub.js", "simd.js", "stt.js", "threads.js", "wav.js", "worker.js",
        "wasm/phonon_tts.js", "wasm/phonon_tts_simd_bg.wasm"
    ]

    private var webView: WKWebView?
    private var schemeHandler: PhononSchemeHandler?
    private var loadContinuation: CheckedContinuation<Void, Error>?
    private var synthContinuations: [String: CheckedContinuation<Data, Error>] = [:]
    private var voiceContinuations: [String: CheckedContinuation<Void, Error>] = [:]
    private var loadedVoiceNames: Set<String> = []
    private var prepareTask: Task<Void, Error>?

    private override init() {
        super.init()
    }

    static var cacheRoot: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("phonon_tts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var audioCacheDir: URL {
        let dir = cacheRoot.appendingPathComponent("audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var isModelCached: Bool {
        let fm = FileManager.default
        let modelDir = Self.cacheRoot.appendingPathComponent("model", isDirectory: true)
        for name in modelHashes.keys {
            if !fm.fileExists(atPath: modelDir.appendingPathComponent(name).path) { return false }
        }
        let libDir = Self.cacheRoot.appendingPathComponent("lib", isDirectory: true)
        for rel in libFiles {
            if !fm.fileExists(atPath: libDir.appendingPathComponent(rel).path) { return false }
        }
        return true
    }

    func clearCache() {
        isReady = false
        loadedVoiceNames.removeAll()
        webView?.removeFromSuperview()
        webView = nil
        schemeHandler = nil
        prepareTask?.cancel()
        prepareTask = nil
        try? FileManager.default.removeItem(at: Self.cacheRoot)
    }

    func synthesizeWAV(text: String, voice: PhononVoice) async throws -> URL? {
        let cleaned = Self.cleanTextForPhonon(text)
        guard cleaned.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else {
            return nil
        }
        let hashInput = "phonon-40m-ko|\(voice.rawValue)|\(cleaned)"
        let digest = SHA256.hash(data: Data(hashInput.utf8)).map { String(format: "%02x", $0) }.joined()
        let outURL = Self.audioCacheDir.appendingPathComponent("\(digest).wav")
        if FileManager.default.fileExists(atPath: outURL.path) {
            return outURL
        }

        try await ensureReady(voice: voice)

        let reqId = UUID().uuidString
        let wavData: Data?
        do {
            wavData = try await withCheckedThrowingContinuation { cont in
                synthContinuations[reqId] = cont
                let escapedText = Self.jsStringLiteral(cleaned)
                let escapedVoice = Self.jsStringLiteral(voice.rawValue)
                let escapedId = Self.jsStringLiteral(reqId)
                let js = "window.ogSynth(\(escapedId), \(escapedText), \(escapedVoice));"
                webView?.evaluateJavaScript(js) { [weak self] _, err in
                    if let err, let self, let pending = self.synthContinuations.removeValue(forKey: reqId) {
                        pending.resume(throwing: err)
                    }
                }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 45_000_000_000)
                    guard let self, let pending = self.synthContinuations.removeValue(forKey: reqId) else { return }
                    pending.resume(throwing: HttpError(statusCode: 0, message: "Phonon 합성 시간 초과"))
                }
            }
        } catch {
            let msg = error.localizedDescription.lowercased()
            if msg.contains("nothing to synthesize") || msg.contains("text is empty") {
                return nil
            }
            throw error
        }

        guard let wavData else { return nil }
        try wavData.write(to: outURL, options: .atomic)
        pruneAudioCacheIfNeeded(keeping: outURL)
        return outURL
    }

    func ensureReady(voice: PhononVoice) async throws {
        if let existing = prepareTask {
            try await existing.value
            try await ensureVoiceDownloadedAndLoaded(voice)
            return
        }
        if isReady {
            try await ensureVoiceDownloadedAndLoaded(voice)
            return
        }

        let task = Task { @MainActor in
            defer {
                self.prepareTask = nil
                if !self.isReady { self.statusText = nil }
            }
            try await self.downloadAllAssets(initialVoice: voice)
            try await self.bootWebView(initialVoice: voice)
            self.loadedVoiceNames.insert(voice.rawValue)
            self.isReady = true
            self.statusText = nil
        }
        prepareTask = task
        try await task.value
    }

    private func ensureVoiceDownloadedAndLoaded(_ voice: PhononVoice) async throws {
        let voiceDir = Self.cacheRoot.appendingPathComponent("voice", isDirectory: true)
        try? FileManager.default.createDirectory(at: voiceDir, withIntermediateDirectories: true)
        let dest = voiceDir.appendingPathComponent("\(voice.rawValue).safetensors")
        if !FileManager.default.fileExists(atPath: dest.path) {
            statusText = "음성(\(voice.displayName)) 다운로드 중..."
            try await downloadFile(from: "\(voicesBase)/\(voice.remoteFileName)", to: dest, expectedSha256: nil)
            statusText = nil
        }
        if !loadedVoiceNames.contains(voice.rawValue), isReady {
            let reqId = UUID().uuidString
            let vId = Self.jsStringLiteral(reqId)
            let vName = Self.jsStringLiteral(voice.rawValue)
            let vUrl = Self.jsStringLiteral("phonon://app/voice/\(voice.rawValue).safetensors")
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                voiceContinuations[reqId] = cont
                webView?.evaluateJavaScript("window.ogAddVoice(\(vId), \(vName), \(vUrl));") { [weak self] _, err in
                    if let err, let self, let pending = self.voiceContinuations.removeValue(forKey: reqId) {
                        pending.resume(throwing: err)
                    }
                }
            }
            loadedVoiceNames.insert(voice.rawValue)
        }
    }

    private func downloadAllAssets(initialVoice: PhononVoice) async throws {
        let fm = FileManager.default
        let libDir = Self.cacheRoot.appendingPathComponent("lib", isDirectory: true)
        let modelDir = Self.cacheRoot.appendingPathComponent("model", isDirectory: true)
        let voiceDir = Self.cacheRoot.appendingPathComponent("voice", isDirectory: true)
        try? fm.createDirectory(at: libDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: modelDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: voiceDir, withIntermediateDirectories: true)

        var jobs: [(url: String, dest: URL, sha256: String?, weight: Double)] = []
        for rel in libFiles {
            let dest = libDir.appendingPathComponent(rel)
            if !fm.fileExists(atPath: dest.path) {
                try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                jobs.append(("\(libBase)/\(rel)", dest, nil, rel.hasSuffix(".wasm") ? 5.0 : 0.2))
            }
        }
        for (name, sha) in modelHashes {
            let dest = modelDir.appendingPathComponent(name)
            if !fm.fileExists(atPath: dest.path) {
                jobs.append(("\(mirrorBase)/\(name)", dest, sha, name == "model.q8.gguf" ? 75.0 : 2.0))
            }
        }
        let voiceDest = voiceDir.appendingPathComponent("\(initialVoice.rawValue).safetensors")
        if !fm.fileExists(atPath: voiceDest.path) {
            jobs.append(("\(voicesBase)/\(initialVoice.remoteFileName)", voiceDest, nil, 1.0))
        }

        guard !jobs.isEmpty else { return }

        isDownloading = true
        downloadProgress = 0
        defer {
            isDownloading = false
            downloadProgress = 1
        }

        let totalWeight = max(1, jobs.reduce(0) { $0 + $1.weight })
        var doneWeight: Double = 0

        for job in jobs {
            try Task.checkCancellation()
            let baseWeight = doneWeight
            statusText = "Phonon 40M 다운로드 중... (\(Int(baseWeight / totalWeight * 100))%)"
            try await downloadFile(from: job.url, to: job.dest, expectedSha256: job.sha256) { [weak self] frac in
                guard let self else { return }
                let overall = min(1, (baseWeight + job.weight * frac) / totalWeight)
                self.downloadProgress = overall
                let pct = Int(overall * 100)
                let mbDone = Int(overall * totalWeight)
                let mbTot = Int(totalWeight)
                self.statusText = "Phonon 40M 다운로드 중... \(pct)% (\(mbDone)/\(mbTot)MB)"
            }
            doneWeight += job.weight
            downloadProgress = min(1, doneWeight / totalWeight)
        }
    }

    private func downloadFile(
        from urlString: String,
        to dest: URL,
        expectedSha256: String?,
        onProgress: ((Double) -> Void)? = nil
    ) async throws {
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 180
        let (tmp, resp) = try await PhononDownloader.download(req) { frac in
            Task { @MainActor in onProgress?(frac) }
        }
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            throw HttpError(statusCode: code, message: "Phonon 다운로드 실패 (\(url.lastPathComponent): \(code))")
        }
        if let expectedSha256 {
            let data = try Data(contentsOf: tmp, options: .mappedIfSafe)
            let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            if actual != expectedSha256.lowercased() {
                throw HttpError(statusCode: 0, message: "Phonon 모델 무결성 검증 실패")
            }
        }
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
    }

    private func bootWebView(initialVoice: PhononVoice) async throws {
        statusText = "Phonon 40M 음성 엔진 초기화 중..."
        if webView == nil {
            let handler = PhononSchemeHandler()
            let config = WKWebViewConfiguration()
            config.setURLSchemeHandler(handler, forURLScheme: "phonon")
            config.userContentController.add(self, name: "phonon")
            let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
            wv.alpha = 0.01
            wv.isUserInteractionEnabled = false
            wv.navigationDelegate = self
            if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
               let win = scene.windows.first {
                win.addSubview(wv)
            }
            self.schemeHandler = handler
            self.webView = wv
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.loadContinuation = cont
            let html = Self.bootstrapHTML(defaultVoice: initialVoice.rawValue)
            self.schemeHandler?.indexHTML = Data(html.utf8)
            self.webView?.load(URLRequest(url: URL(string: "phonon://app/index.html")!))
        }
    }

    private static func bootstrapHTML(defaultVoice: String) -> String {
        """
        <!doctype html>
        <html>
        <head><meta charset="utf-8"></head>
        <body>
        <script type="module">
        import { PhononTTS } from 'phonon://app/lib/index.js';
        const post = (obj) => window.webkit.messageHandlers.phonon.postMessage(obj);
        let tts = null;
        let queue = Promise.resolve();

        function bytesToBase64(bytes) {
            let bin = '';
            const chunk = 0x8000;
            for (let i = 0; i < bytes.length; i += chunk) {
                bin += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
            }
            return btoa(bin);
        }

        window.ogAddVoice = (reqId, name, url) => {
            queue = queue.then(async () => {
                try {
                    if (!tts) throw new Error('PhononTTS not loaded');
                    await tts.addVoice(name, url);
                    post({ type: 'voice_ok', reqId });
                } catch (e) {
                    post({ type: 'voice_err', reqId, message: String(e && e.message ? e.message : e) });
                }
            });
        };

        window.ogSynth = (reqId, text, voice) => {
            queue = queue.then(async () => {
                try {
                    if (!tts) throw new Error('PhononTTS not loaded');
                    const blob = await tts.synthWav(text, { voice });
                    const buf = await blob.arrayBuffer();
                    const b64 = bytesToBase64(new Uint8Array(buf));
                    post({ type: 'wav', reqId, b64 });
                } catch (e) {
                    post({ type: 'err', reqId, message: String(e && e.message ? e.message : e) });
                }
            });
        };

        (async () => {
            try {
                tts = await PhononTTS.load({
                    lang: 'ko',
                    quant: 'q8',
                    device: 'cpu',
                    cache: false,
                    model: {
                        weights: { q8: 'phonon://app/model/model.q8.gguf' },
                        tokenizer: 'phonon://app/model/tokenizer.json',
                        config: 'phonon://app/model/config.json',
                        voices: {
                            Yerin: 'phonon://app/voice/Yerin.safetensors',
                            Mijin: 'phonon://app/voice/Mijin.safetensors',
                            Hyesun: 'phonon://app/voice/Hyesun.safetensors',
                            Hyunwoo: 'phonon://app/voice/Hyunwoo.safetensors',
                            Jinwoo: 'phonon://app/voice/Jinwoo.safetensors',
                            Kyungmin: 'phonon://app/voice/Kyungmin.safetensors'
                        },
                        defaultVoice: \(jsStringLiteral(defaultVoice))
                    },
                    voices: [\(jsStringLiteral(defaultVoice))],
                    workerUrl: 'phonon://app/lib/worker.js',
                    wasmUrl: 'phonon://app/lib/wasm/phonon_tts_simd_bg.wasm',
                    simdWasmUrl: 'phonon://app/lib/wasm/phonon_tts_simd_bg.wasm'
                });
                post({ type: 'ready' });
            } catch (e) {
                post({ type: 'load_err', message: String(e && e.message ? e.message : e) });
            }
        })();
        </script>
        </body>
        </html>
        """
    }

    private static func cleanTextForPhonon(_ s: String) -> String {
        var out = s
        // Phonon reads parentheses literally; strip parenthetical annotations
        if let rx = try? NSRegularExpression(pattern: "\\([^)]{1,40}\\)|\\[[^\\]]{1,40}\\]") {
            out = rx.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: " ")
        }
        return out.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func jsStringLiteral(_ s: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [s], options: [])
        if let data, let str = String(data: data, encoding: .utf8), str.count >= 2 {
            return String(str.dropFirst().dropLast())
        }
        return "\"\""
    }

    private func pruneAudioCacheIfNeeded(keeping: URL) {
        let dir = Self.audioCacheDir
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        var total: Int64 = 0
        var entries: [(url: URL, size: Int64, date: Date)] = []
        for u in items {
            let rv = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let sz = Int64(rv?.fileSize ?? 0)
            total += sz
            entries.append((u, sz, rv?.contentModificationDate ?? .distantPast))
        }
        if total > 150 * 1024 * 1024 {
            for e in entries.sorted(by: { $0.date < $1.date }) {
                if total <= 100 * 1024 * 1024 { break }
                if e.url.lastPathComponent != keeping.lastPathComponent {
                    try? FileManager.default.removeItem(at: e.url)
                    total -= e.size
                }
            }
        }
    }
}

extension PhononTTSEngine: WKScriptMessageHandler {
    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        Task { @MainActor in
            switch type {
            case "ready":
                self.loadContinuation?.resume(returning: ())
                self.loadContinuation = nil
            case "load_err":
                let msg = body["message"] as? String ?? "Phonon 초기화 실패"
                self.loadContinuation?.resume(throwing: HttpError(statusCode: 0, message: msg))
                self.loadContinuation = nil
            case "wav":
                guard let reqId = body["reqId"] as? String,
                      let b64 = body["b64"] as? String,
                      let data = Data(base64Encoded: b64) else { return }
                self.synthContinuations.removeValue(forKey: reqId)?.resume(returning: data)
            case "err":
                guard let reqId = body["reqId"] as? String else { return }
                let msg = body["message"] as? String ?? "Phonon 합성 실패"
                self.synthContinuations.removeValue(forKey: reqId)?.resume(throwing: HttpError(statusCode: 0, message: msg))
            case "voice_ok":
                guard let reqId = body["reqId"] as? String else { return }
                self.voiceContinuations.removeValue(forKey: reqId)?.resume(returning: ())
            case "voice_err":
                guard let reqId = body["reqId"] as? String else { return }
                let msg = body["message"] as? String ?? "Phonon 목소리 로드 실패"
                self.voiceContinuations.removeValue(forKey: reqId)?.resume(throwing: HttpError(statusCode: 0, message: msg))
            default:
                break
            }
        }
    }
}

extension PhononTTSEngine: WKNavigationDelegate {
    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { @MainActor in
            self.isReady = false
            self.loadedVoiceNames.removeAll()
            let err = HttpError(statusCode: 0, message: "Phonon 음성 엔진 프로세스가 종료되었습니다")
            if let cont = self.loadContinuation {
                self.loadContinuation = nil
                cont.resume(throwing: err)
            }
            let pendingSynth = self.synthContinuations
            self.synthContinuations.removeAll()
            for (_, cont) in pendingSynth {
                cont.resume(throwing: err)
            }
            let pendingVoice = self.voiceContinuations
            self.voiceContinuations.removeAll()
            for (_, cont) in pendingVoice {
                cont.resume(throwing: err)
            }
        }
    }
}

private final class PhononSchemeHandler: NSObject, WKURLSchemeHandler {
    var indexHTML: Data = Data()
    private let lock = NSLock()
    private var stopped: Set<ObjectIdentifier> = []

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let key = ObjectIdentifier(urlSchemeTask)
        let path = url.path

        if path == "/index.html" {
            send(data: indexHTML, mime: "text/html; charset=utf-8", url: url, task: urlSchemeTask, key: key)
            return
        }

        let rel = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let fileURL = PhononTTSEngine.cacheRoot.appendingPathComponent(rel)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let isStopped = self.stopped.contains(key)
            self.lock.unlock()
            if isStopped { return }

            guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else {
                urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            self.send(data: data, mime: Self.mimeType(for: rel), url: url, task: urlSchemeTask, key: key)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask)
        lock.lock()
        stopped.insert(key)
        lock.unlock()
    }

    private func send(data: Data, mime: String, url: URL, task: WKURLSchemeTask, key: ObjectIdentifier) {
        lock.lock()
        let isStopped = stopped.contains(key)
        if isStopped { stopped.remove(key) }
        lock.unlock()
        if isStopped { return }

        let headers: [String: String] = [
            "Content-Type": mime,
            "Content-Length": "\(data.count)",
            "Access-Control-Allow-Origin": "*",
            "Cache-Control": "no-store"
        ]
        if let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) {
            task.didReceive(resp)
            task.didReceive(data)
            task.didFinish()
        } else {
            task.didFailWithError(URLError(.cannotLoadFromNetwork))
        }
    }

    private static func mimeType(for path: String) -> String {
        if path.hasSuffix(".js") || path.hasSuffix(".mjs") { return "application/javascript; charset=utf-8" }
        if path.hasSuffix(".wasm") { return "application/wasm" }
        if path.hasSuffix(".json") { return "application/json; charset=utf-8" }
        return "application/octet-stream"
    }
}

private final class PhononDownloader: NSObject, URLSessionDownloadDelegate {
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var onProgress: ((Double) -> Void)?
    private var downloadedTmp: URL?
    private var lastUpdate = Date.distantPast

    static func download(_ req: URLRequest, onProgress: @escaping (Double) -> Void) async throws -> (URL, URLResponse) {
        let del = PhononDownloader()
        del.onProgress = onProgress
        let session = URLSession(configuration: .default, delegate: del, delegateQueue: nil)
        return try await withCheckedThrowingContinuation { cont in
            del.continuation = cont
            let task = session.downloadTask(with: req)
            task.resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let now = Date()
        if now.timeIntervalSince(lastUpdate) >= 0.25 {
            lastUpdate = now
            let frac = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            onProgress?(min(1, max(0, frac)))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let safeTmp = FileManager.default.temporaryDirectory.appendingPathComponent("phonon_dl_\(UUID().uuidString)")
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
