import AVFoundation
import CryptoKit
import Foundation
import MediaPlayer
import Observation

@Observable
final class ReadAloudEngine: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    static let shared = ReadAloudEngine()

    private let defaults = UserDefaults.standard
    private let synthesizer = AVSpeechSynthesizer()
    private var azurePlayer: AVAudioPlayer?

    private(set) var isActive = false
    private(set) var isPlaying = false
    private(set) var bookTitle = ""
    private(set) var chapterTitle = ""
    private(set) var currentSentenceIndex = 0
    private(set) var totalSentences = 0
    private(set) var statusError: String?
    private(set) var sleepAt: Date?

    var rate: Float {
        didSet {
            let clamped = max(0.5, min(2.0, rate))
            if rate != clamped { rate = clamped; return }
            defaults.set(clamped, forKey: "tts_rate")
            azurePlayer?.rate = clamped
        }
    }
    var pitch: Float {
        didSet { defaults.set(pitch, forKey: "tts_pitch") }
    }
    var selectedVoiceId: String {
        didSet { defaults.set(selectedVoiceId, forKey: "tts_voice_id") }
    }
    var useAzure: Bool {
        didSet { defaults.set(useAzure, forKey: "tts_azure_on") }
    }
    var useGemini: Bool {
        didSet { defaults.set(useGemini, forKey: "tts_gemini_on") }
    }
    var geminiNarratorVoice: String {
        didSet { defaults.set(geminiNarratorVoice, forKey: "tts_gemini_narrator") }
    }
    var geminiDialogueVoice: String {
        didSet { defaults.set(geminiDialogueVoice, forKey: "tts_gemini_dialogue") }
    }
    var usePhonon: Bool {
        didSet { defaults.set(usePhonon, forKey: "tts_phonon_on") }
    }
    var phononVoice: String {
        didSet {
            defaults.set(phononVoice, forKey: "tts_phonon_voice")
            if oldValue != phononVoice && isActive && isPlaying && usePhonon {
                speakCurrent()
            }
        }
    }
    var azureRegion: String {
        didSet { defaults.set(azureRegion, forKey: "tts_azure_region") }
    }
    var azureVoice: String {
        didSet { defaults.set(azureVoice, forKey: "tts_azure_voice") }
    }
    var scrollWhileAloud: Bool {
        didSet { defaults.set(scrollWhileAloud, forKey: "tts_scroll_while") }
    }
    var pauseLevel: Int {
        didSet { defaults.set(pauseLevel, forKey: "tts_pause_level") }
    }

    var onFinishChapter: (() -> Void)?
    var onHighlightSentence: ((Int) -> Void)?
    var onStop: (() -> Void)?

    private var sentences: [String] = []
    private var sleepTimer: Timer?
    private var stepTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?

    private override init() {
        self.rate = defaults.object(forKey: "tts_rate") as? Float ?? 1.0
        self.pitch = defaults.object(forKey: "tts_pitch") as? Float ?? 1.0
        self.selectedVoiceId = defaults.string(forKey: "tts_voice_id") ?? ""
        self.useAzure = defaults.bool(forKey: "tts_azure_on")
        self.useGemini = defaults.bool(forKey: "tts_gemini_on")
        self.geminiNarratorVoice = defaults.string(forKey: "tts_gemini_narrator") ?? "Kore"
        self.geminiDialogueVoice = defaults.string(forKey: "tts_gemini_dialogue") ?? "Puck"
        self.usePhonon = defaults.object(forKey: "tts_phonon_on") as? Bool ?? true
        self.phononVoice = defaults.string(forKey: "tts_phonon_voice") ?? PhononVoice.hyesun.rawValue
        self.azureRegion = defaults.string(forKey: "tts_azure_region") ?? "koreacentral"
        self.azureVoice = defaults.string(forKey: "tts_azure_voice") ?? "ko-KR-SunHiNeural"
        self.scrollWhileAloud = defaults.object(forKey: "tts_scroll_while") as? Bool ?? true
        self.pauseLevel = defaults.object(forKey: "tts_pause_level") as? Int ?? 2
        super.init()
        synthesizer.delegate = self
    }

    var azureKey: String {
        get { SecureStore.shared.get("azure_tts_key") ?? "" }
        set { SecureStore.shared.put("azure_tts_key", newValue.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    var hasAzureKey: Bool { !azureKey.isEmpty }

    var geminiKey: String {
        get {
            let own = (SecureStore.shared.get("gemini_tts_key") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !own.isEmpty { return own }
            return AiPrefs.shared.key(for: .gemini).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        set { SecureStore.shared.put("gemini_tts_key", newValue.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    var hasGeminiKey: Bool { !geminiKey.isEmpty }

    static let geminiVoices = ["Kore", "Aoede", "Charon", "Fenrir", "Puck", "Zephyr"]

    func availableSystemVoices() -> [AVSpeechSynthesisVoice] {
        let all = AVSpeechSynthesisVoice.speechVoices()
        let ko = all.filter { $0.language.hasPrefix("ko") }
        let others = all.filter { !$0.language.hasPrefix("ko") && ($0.language.hasPrefix("en") || $0.language.hasPrefix("ja")) }
        return ko + others
    }

    func start(bookTitle: String, chapterTitle: String, html: String, startIndex: Int = 0) {
        stopSpeakingOnly()
        self.bookTitle = bookTitle
        self.chapterTitle = chapterTitle
        self.sentences = extractSentences(fromHtml: html)
        self.totalSentences = sentences.count
        self.currentSentenceIndex = max(0, min(startIndex, max(0, sentences.count - 1)))
        self.isActive = true
        self.isPlaying = true
        self.statusError = nil
        configureAudioSession()
        updateNowPlaying()
        speakCurrent()
    }

    func start(bookTitle: String, chapterTitle: String, html: String, startFraction: Float) {
        let extracted = extractSentences(fromHtml: html)
        let idx = Self.sentenceIndex(in: extracted, forFraction: startFraction)
        start(bookTitle: bookTitle, chapterTitle: chapterTitle, html: html, startIndex: idx)
    }

    func sentenceText(at index: Int) -> String? {
        guard index >= 0 && index < sentences.count else { return nil }
        return sentences[index]
    }

    func fraction(forSentenceIndex index: Int) -> Float {
        guard !sentences.isEmpty else { return 0 }
        let clamped = max(0, min(index, sentences.count - 1))
        let totalChars = max(1, sentences.reduce(0) { $0 + $1.count })
        let prefixChars = sentences.prefix(clamped).reduce(0) { $0 + $1.count }
        return Float(prefixChars) / Float(totalChars)
    }

    private static func sentenceIndex(in sentences: [String], forFraction fraction: Float) -> Int {
        guard !sentences.isEmpty else { return 0 }
        let f = max(0, min(1, fraction))
        if f <= 0.005 { return 0 }
        let totalChars = max(1, sentences.reduce(0) { $0 + $1.count })
        let target = Int(Float(totalChars) * f)
        var acc = 0
        for (i, s) in sentences.enumerated() {
            acc += s.count
            if acc >= target { return i }
        }
        return max(0, sentences.count - 1)
    }

    func togglePlayPause() {
        guard isActive else { return }
        if isPlaying {
            isPlaying = false
            stopSpeakingOnly()
        } else {
            isPlaying = true
            speakCurrent()
        }
        updateNowPlaying()
    }

    func nextSentence() {
        guard isActive, currentSentenceIndex + 1 < sentences.count else { return }
        currentSentenceIndex += 1
        if isPlaying { speakCurrent() }
    }

    func prevSentence() {
        guard isActive, currentSentenceIndex > 0 else { return }
        currentSentenceIndex -= 1
        if isPlaying { speakCurrent() }
    }

    func stop() {
        isActive = false
        isPlaying = false
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepAt = nil
        stopSpeakingOnly()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        onStop?()
    }

    func setSleepTimer(minutes: Int) {
        sleepTimer?.invalidate()
        if minutes <= 0 {
            sleepAt = nil
            return
        }
        let target = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepAt = target
        sleepTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(minutes * 60), repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.isPlaying = false
                self?.stopSpeakingOnly()
                self?.sleepAt = nil
            }
        }
    }

    private func stopSpeakingOnly() {
        stepTask?.cancel()
        stepTask = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        azurePlayer?.stop()
        azurePlayer = nil
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.allowBluetooth, .allowBluetoothA2DP])
        try? session.setActive(true)
    }

    private func speakCurrent() {
        stopSpeakingOnly()
        guard isPlaying, currentSentenceIndex < sentences.count else {
            if isPlaying && currentSentenceIndex >= sentences.count {
                onFinishChapter?()
            }
            return
        }

        let raw = sentences[currentSentenceIndex]
        let text = normalizeForSpeech(raw)
        onHighlightSentence?(currentSentenceIndex)
        updateNowPlaying()

        if text.isEmpty {
            advanceAfterPause()
            return
        }

        if useGemini && hasGeminiKey {
            let idx = currentSentenceIndex
            stepTask = Task {
                do {
                    let wavURL = try await fetchGeminiWAV(text: text)
                    if Task.isCancelled { return }
                    await MainActor.run {
                        self.statusError = nil
                        if let wavURL {
                            self.playAzureFile(wavURL)
                            self.prefetchNextGemini(after: idx)
                        } else {
                            self.advanceAfterPause()
                        }
                    }
                } catch {
                    if Task.isCancelled { return }
                    await MainActor.run {
                        self.statusError = "Gemini 한도/오류(\(error.localizedDescription)): 대체 음성 전환"
                        self.speakWithPhononOrSystem(text, at: idx)
                    }
                }
            }
        } else if useAzure && hasAzureKey {
            stepTask = Task {
                do {
                    let mp3URL = try await fetchAzureMP3(text: text)
                    if Task.isCancelled { return }
                    await MainActor.run {
                        self.playAzureFile(mp3URL)
                    }
                } catch {
                    await MainActor.run {
                        self.statusError = "Azure 음성 오류: 시스템 음성으로 전환합니다"
                        self.speakSystem(text)
                    }
                }
            }
        } else {
            speakWithPhononOrSystem(text, at: currentSentenceIndex)
        }
    }

    private func speakWithPhononOrSystem(_ text: String, at idx: Int) {
        if usePhonon {
            let voice = PhononVoice(rawValue: phononVoice) ?? .hyesun
            stepTask = Task {
                do {
                    let wavURL = try await PhononTTSEngine.shared.synthesizeWAV(text: text, voice: voice)
                    if Task.isCancelled { return }
                    await MainActor.run {
                        self.statusError = nil
                        if let wavURL {
                            self.playAzureFile(wavURL)
                            self.prefetchNextPhonon(after: idx, voice: voice)
                        } else {
                            self.advanceAfterPause()
                        }
                    }
                } catch {
                    if Task.isCancelled { return }
                    await MainActor.run {
                        self.statusError = "Phonon 오류(\(error.localizedDescription)): 시스템 음성으로 전환"
                        self.speakSystem(text)
                    }
                }
            }
        } else {
            speakSystem(text)
        }
    }

    private func prefetchNextGemini(after idx: Int) {
        prefetchTask?.cancel()
        let nextIdx = idx + 1
        guard nextIdx < sentences.count else { return }
        let nextText = normalizeForSpeech(sentences[nextIdx])
        guard !nextText.isEmpty else { return }
        prefetchTask = Task {
            _ = try? await fetchGeminiWAV(text: nextText)
        }
    }

    private func prefetchNextPhonon(after idx: Int, voice: PhononVoice) {
        prefetchTask?.cancel()
        let nextIdx = idx + 1
        guard nextIdx < sentences.count else { return }
        let nextText = normalizeForSpeech(sentences[nextIdx])
        guard !nextText.isEmpty else { return }
        prefetchTask = Task {
            _ = try? await PhononTTSEngine.shared.synthesizeWAV(text: nextText, voice: voice)
        }
    }

    private func speakSystem(_ text: String) {
        let utt = AVSpeechUtterance(string: text)
        if !selectedVoiceId.isEmpty, let v = AVSpeechSynthesisVoice(identifier: selectedVoiceId) {
            utt.voice = v
        } else {
            utt.voice = AVSpeechSynthesisVoice(language: "ko-KR")
        }
        // Map 0.5..2.0 multiplier to AVSpeechUtterance rate (0.5 is default normal rate)
        let mappedRate = AVSpeechUtteranceDefaultSpeechRate * pow(rate, 0.75)
        utt.rate = max(AVSpeechUtteranceMinimumSpeechRate, min(AVSpeechUtteranceMaximumSpeechRate, mappedRate))
        utt.pitchMultiplier = pitch
        synthesizer.speak(utt)
    }

    private func playAzureFile(_ url: URL) {
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.enableRate = true
            player.rate = rate
            player.delegate = self
            player.prepareToPlay()
            player.play()
            azurePlayer = player
        } catch {
            speakSystem(normalizeForSpeech(sentences[currentSentenceIndex]))
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        guard isPlaying else { return }
        advanceAfterPause()
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard isPlaying else { return }
        advanceAfterPause()
    }

    private func advanceAfterPause() {
        let gapsMs = [0, 150, 350, 600]
        let gap = Double(gapsMs[max(0, min(pauseLevel, 3))]) / 1000.0
        stepTask = Task {
            if gap > 0 {
                try? await Task.sleep(nanoseconds: UInt64(gap * 1_000_000_000))
            }
            if Task.isCancelled { return }
            await MainActor.run {
                if self.currentSentenceIndex + 1 < self.sentences.count {
                    self.currentSentenceIndex += 1
                    self.speakCurrent()
                } else {
                    self.onFinishChapter?()
                }
            }
        }
    }

    // MARK: - Azure Speech API

    private func fetchAzureMP3(text: String) async throws -> URL {
        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("azure_tts", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let hashInput = "\(azureVoice)\n\(text)"
        let digest = SHA256.hash(data: Data(hashInput.utf8)).map { String(format: "%02x", $0) }.joined()
        let fileURL = cacheDir.appendingPathComponent("\(digest).mp3")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            return fileURL
        }

        let endpoint = "https://\(azureRegion).tts.speech.microsoft.com/cognitiveservices/v1"
        guard let url = URL(string: endpoint) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(azureKey, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
        req.setValue("application/ssml+xml", forHTTPHeaderField: "Content-Type")
        req.setValue("audio-24khz-48kbitrate-mono-mp3", forHTTPHeaderField: "X-Microsoft-OutputFormat")
        req.setValue("OGReader", forHTTPHeaderField: "User-Agent")

        let escaped = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let ssml = "<speak version='1.0' xml:lang='ko-KR'><voice name='\(azureVoice)'>\(escaped)</voice></speak>"
        req.httpBody = Data(ssml.utf8)

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty else {
            throw HttpError(statusCode: (resp as? HTTPURLResponse)?.statusCode ?? 0, message: "Azure TTS 오류")
        }
        try data.write(to: fileURL)
        return fileURL
    }

    // MARK: - Gemini AI TTS (Multi-speaker Narration & Dialogue)

    private func fetchGeminiWAV(text: String) async throws -> URL? {
        guard text.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else {
            return nil
        }
        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("gemini_tts", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let hashInput = "\(geminiNarratorVoice)|\(geminiDialogueVoice)\n\(text)"
        let digest = SHA256.hash(data: Data(hashInput.utf8)).map { String(format: "%02x", $0) }.joined()
        let fileURL = cacheDir.appendingPathComponent("\(digest).wav")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            return fileURL
        }

        let (prompt, hasDialogue) = Self.formatGeminiScript(text)
        let speechConfig: [String: Any]
        if hasDialogue {
            speechConfig = [
                "multiSpeakerVoiceConfig": [
                    "speakerVoiceConfigs": [
                        ["speaker": "Narrator", "voiceConfig": ["prebuiltVoiceConfig": ["voiceName": geminiNarratorVoice]]],
                        ["speaker": "Character", "voiceConfig": ["prebuiltVoiceConfig": ["voiceName": geminiDialogueVoice]]]
                    ]
                ]
            ]
        } else {
            speechConfig = [
                "voiceConfig": [
                    "prebuiltVoiceConfig": ["voiceName": geminiNarratorVoice]
                ]
            ]
        }

        let body: [String: Any] = [
            "contents": [["role": "user", "parts": [["text": prompt]]]],
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": speechConfig
            ]
        ]

        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash-preview-tts:generateContent") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 45
        req.setValue(geminiKey, forHTTPHeaderField: "x-goog-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw HttpError(statusCode: status, message: status == 429 ? "무료 한도 초과(429)" : "Gemini 오류(\(status))")
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cands = json["candidates"] as? [[String: Any]],
              let content = cands.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let inline = parts.first(where: { $0["inlineData"] != nil })?["inlineData"] as? [String: Any],
              let b64 = inline["data"] as? String,
              let rawAudio = Data(base64Encoded: b64), !rawAudio.isEmpty else {
            throw HttpError(statusCode: status, message: "Gemini 오디오 응답 파싱 실패")
        }

        let wavData = Self.wrapPCMAsWAVIfNeeded(rawAudio, sampleRate: 24000)
        try wavData.write(to: fileURL, options: .atomic)
        return fileURL
    }

    private static func formatGeminiScript(_ text: String) -> (String, Bool) {
        let pattern = #"[“"「『]([^”"」』]+)[”"」』]"#
        guard let rx = try? NSRegularExpression(pattern: pattern) else {
            return ("한국어 소설을 자연스럽고 차분한 내레이션 톤으로 읽어주세요:\n\(text)", false)
        }
        let ns = text as NSString
        let matches = rx.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            return ("한국어 소설을 자연스럽고 차분한 내레이션 톤으로 읽어주세요:\n\(text)", false)
        }

        var lines: [String] = []
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                let nar = ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !nar.isEmpty { lines.append("Narrator: \(nar)") }
            }
            let dlg = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !dlg.isEmpty { lines.append("Character: \(dlg)") }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            let tail = ns.substring(from: cursor).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { lines.append("Narrator: \(tail)") }
        }
        let script = lines.joined(separator: "\n")
        return ("다음 한국어 소설의 지문(Narrator)은 차분하게, 대사(Character)는 장면에 맞는 감정과 억양으로 자연스럽게 연기해 읽어주세요:\n\(script)", true)
    }

    private static func wrapPCMAsWAVIfNeeded(_ data: Data, sampleRate: UInt32) -> Data {
        if data.count >= 4 && data.prefix(4) == Data("RIFF".utf8) {
            return data
        }
        var out = Data(capacity: 44 + data.count)
        let dataSize = UInt32(data.count)
        let chunkSize = 36 + dataSize
        let byteRate = sampleRate * 2 // 16-bit mono
        func appendLE<T: FixedWidthInteger>(_ v: T) {
            var le = v.littleEndian
            out.append(Data(bytes: &le, count: MemoryLayout<T>.size))
        }
        out.append(Data("RIFF".utf8))
        appendLE(chunkSize)
        out.append(Data("WAVEfmt ".utf8))
        appendLE(UInt32(16))
        appendLE(UInt16(1)) // PCM
        appendLE(UInt16(1)) // mono
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(UInt16(2)) // block align
        appendLE(UInt16(16)) // bits per sample
        out.append(Data("data".utf8))
        appendLE(dataSize)
        out.append(data)
        return out
    }

    // MARK: - Text Normalization & Sentence Splitting

    private func extractSentences(fromHtml html: String) -> [String] {
        let plain = ChapterText.extract(fromHtml: html)
        var out: [String] = []
        for para in plain.components(separatedBy: "\n") {
            let trimmed = para.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            var current = ""
            for ch in trimmed {
                current.append(ch)
                if ".!?。！？…".contains(ch) && current.count >= 25 {
                    out.append(current.trimmingCharacters(in: .whitespaces))
                    current = ""
                } else if current.count >= 240 && ",，、".contains(ch) {
                    out.append(current.trimmingCharacters(in: .whitespaces))
                    current = ""
                } else if current.count >= 380 && ch == " " {
                    out.append(current.trimmingCharacters(in: .whitespaces))
                    current = ""
                }
            }
            let rem = current.trimmingCharacters(in: .whitespaces)
            if !rem.isEmpty { out.append(rem) }
        }
        return out
    }

    private func normalizeForSpeech(_ raw: String) -> String {
        var s = raw
        // Apply pronunciation dictionary
        for entry in AppDatabase.shared.pronEntries where !entry.word.isEmpty {
            s = s.replacingOccurrences(of: entry.word, with: entry.reading)
        }
        s = s.replacingOccurrences(of: "※", with: "")
        s = s.replacingOccurrences(of: "○○", with: "모모")
        s = s.replacingOccurrences(of: "·", with: ", ")
        s = s.replacingOccurrences(of: "+", with: " 플러스 ")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func updateNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: chapterTitle.isEmpty ? bookTitle : chapterTitle,
            MPMediaItemPropertyArtist: bookTitle,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0
        ]
    }
}
