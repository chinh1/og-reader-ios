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
    var phononSplitDialogue: Bool {
        didSet {
            defaults.set(phononSplitDialogue, forKey: "tts_phonon_split_dialogue")
            if oldValue != phononSplitDialogue && isActive && isPlaying && usePhonon {
                speakCurrent()
            }
        }
    }
    var phononDialogueVoice: String {
        didSet {
            defaults.set(phononDialogueVoice, forKey: "tts_phonon_dialogue_voice")
            if oldValue != phononDialogueVoice && isActive && isPlaying && usePhonon && phononSplitDialogue {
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
    var dialogueProsody: Bool {
        didSet { defaults.set(dialogueProsody, forKey: "tts_dialogue_prosody") }
    }

    var onFinishChapter: (() -> Void)?
    var onHighlightSentence: ((Int) -> Void)?
    var onStop: (() -> Void)?

    private var sentences: [String] = []
    private var sentenceIsDialogue: [Bool] = []
    private var sleepTimer: Timer?
    private var stepTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var remoteTargets: [(MPRemoteCommand, Any)] = []

    private override init() {
        self.rate = 1.0
        self.pitch = 1.0
        self.selectedVoiceId = ""
        self.useAzure = false
        self.usePhonon = true
        self.phononVoice = PhononVoice.hyesun.rawValue
        self.phononSplitDialogue = true
        self.phononDialogueVoice = PhononVoice.yerin.rawValue
        self.azureRegion = "koreacentral"
        self.azureVoice = "ko-KR-SunHiNeural"
        self.scrollWhileAloud = true
        self.pauseLevel = 2
        self.dialogueProsody = true
        super.init()
        reload()
        synthesizer.delegate = self
    }

    func reload() {
        self.rate = defaults.object(forKey: "tts_rate") as? Float ?? 1.0
        self.pitch = defaults.object(forKey: "tts_pitch") as? Float ?? 1.0
        self.selectedVoiceId = defaults.string(forKey: "tts_voice_id") ?? ""
        self.useAzure = defaults.bool(forKey: "tts_azure_on")
        self.usePhonon = defaults.object(forKey: "tts_phonon_on") as? Bool ?? true
        self.phononVoice = defaults.string(forKey: "tts_phonon_voice") ?? PhononVoice.hyesun.rawValue
        self.phononSplitDialogue = defaults.object(forKey: "tts_phonon_split_dialogue") as? Bool ?? true
        self.phononDialogueVoice = defaults.string(forKey: "tts_phonon_dialogue_voice") ?? PhononVoice.yerin.rawValue
        self.azureRegion = defaults.string(forKey: "tts_azure_region") ?? "koreacentral"
        self.azureVoice = defaults.string(forKey: "tts_azure_voice") ?? "ko-KR-SunHiNeural"
        self.scrollWhileAloud = defaults.object(forKey: "tts_scroll_while") as? Bool ?? true
        self.pauseLevel = defaults.object(forKey: "tts_pause_level") as? Int ?? 2
        self.dialogueProsody = defaults.object(forKey: "tts_dialogue_prosody") as? Bool ?? true
    }

    var azureKey: String {
        get { SecureStore.shared.get("azure_tts_key") ?? "" }
        set { SecureStore.shared.put("azure_tts_key", newValue.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    var hasAzureKey: Bool { !azureKey.isEmpty }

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
        let extracted = extractSentences(fromHtml: html)
        self.sentences = extracted.map(\.text)
        self.sentenceIsDialogue = extracted.map(\.isDialogue)
        self.totalSentences = sentences.count
        self.currentSentenceIndex = max(0, min(startIndex, max(0, sentences.count - 1)))
        self.isActive = true
        self.isPlaying = true
        self.statusError = nil
        configureAudioSession()
        installRemoteCommands()
        updateNowPlaying()
        speakCurrent()
    }

    func start(bookTitle: String, chapterTitle: String, html: String, startFraction: Float) {
        let extracted = extractSentences(fromHtml: html).map(\.text)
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
        removeRemoteCommands()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        onStop?()
    }

    private func installRemoteCommands() {
        removeRemoteCommands()
        let center = MPRemoteCommandCenter.shared()
        let playTarget = center.playCommand.addTarget { [weak self] _ in
            guard let self, self.isActive, !self.isPlaying else { return .commandFailed }
            self.togglePlayPause()
            return .success
        }
        let pauseTarget = center.pauseCommand.addTarget { [weak self] _ in
            guard let self, self.isActive, self.isPlaying else { return .commandFailed }
            self.togglePlayPause()
            return .success
        }
        let nextTarget = center.nextTrackCommand.addTarget { [weak self] _ in
            guard let self, self.isActive else { return .commandFailed }
            self.nextSentence()
            return .success
        }
        let prevTarget = center.previousTrackCommand.addTarget { [weak self] _ in
            guard let self, self.isActive else { return .commandFailed }
            self.prevSentence()
            return .success
        }
        remoteTargets = [
            (center.playCommand, playTarget),
            (center.pauseCommand, pauseTarget),
            (center.nextTrackCommand, nextTarget),
            (center.previousTrackCommand, prevTarget)
        ]
    }

    private func removeRemoteCommands() {
        for (cmd, target) in remoteTargets {
            cmd.removeTarget(target)
        }
        remoteTargets.removeAll()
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

        if useAzure && hasAzureKey {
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
        } else if usePhonon {
            let narrator = PhononVoice(rawValue: phononVoice) ?? .hyesun
            let dialogue = PhononVoice(rawValue: phononDialogueVoice) ?? .yerin
            let idx = currentSentenceIndex
            let isDlg = idx < sentenceIsDialogue.count ? sentenceIsDialogue[idx] : false
            let voice = (phononSplitDialogue && isDlg) ? dialogue : narrator
            stepTask = Task {
                do {
                    let wavURL = try await PhononTTSEngine.shared.synthesizeWAV(text: text, voice: voice)
                    if Task.isCancelled { return }
                    await MainActor.run {
                        self.statusError = nil
                        if let wavURL {
                            self.playAzureFile(wavURL)
                            self.prefetchNextPhonon(after: idx)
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

    private func prefetchNextPhonon(after idx: Int) {
        prefetchTask?.cancel()
        let nextIdx = idx + 1
        guard nextIdx < sentences.count else { return }
        let nextRaw = sentences[nextIdx]
        let nextText = normalizeForSpeech(nextRaw)
        guard !nextText.isEmpty else { return }
        let narrator = PhononVoice(rawValue: phononVoice) ?? .hyesun
        let dialogue = PhononVoice(rawValue: phononDialogueVoice) ?? .yerin
        let isDlg = nextIdx < sentenceIsDialogue.count ? sentenceIsDialogue[nextIdx] : false
        let voice = (phononSplitDialogue && isDlg) ? dialogue : narrator
        prefetchTask = Task {
            _ = try? await PhononTTSEngine.shared.synthesizeWAV(text: nextText, voice: voice)
        }
    }

    private func prosodyAdjustments(for rawText: String, isDialogue: Bool) -> (rateMul: Float, pitchOffset: Float) {
        guard dialogueProsody else { return (1.0, 0.0) }
        var rateMul: Float = isDialogue ? 1.03 : 1.0
        var pitchOffset: Float = isDialogue ? 0.08 : 0.0
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"“”「」『』‘’"))
        if trimmed.hasSuffix("…") || trimmed.hasSuffix("...") || trimmed.hasSuffix("..") {
            rateMul *= 0.91
            pitchOffset -= 0.03
        } else if trimmed.hasSuffix("!") || trimmed.hasSuffix("！") {
            rateMul *= 1.05
            pitchOffset += 0.06
        } else if trimmed.hasSuffix("?") || trimmed.hasSuffix("？") {
            rateMul *= 0.97
            pitchOffset += 0.05
        }
        return (rateMul, pitchOffset)
    }

    private func speakSystem(_ text: String) {
        let idx = currentSentenceIndex
        let isDlg = idx < sentenceIsDialogue.count ? sentenceIsDialogue[idx] : false
        let adj = prosodyAdjustments(for: text, isDialogue: isDlg)
        let utt = AVSpeechUtterance(string: text)
        if !selectedVoiceId.isEmpty, let v = AVSpeechSynthesisVoice(identifier: selectedVoiceId) {
            utt.voice = v
        } else {
            utt.voice = AVSpeechSynthesisVoice(language: "ko-KR")
        }
        // Map 0.5..2.0 multiplier to AVSpeechUtterance rate (0.5 is default normal rate)
        let effectiveRate = max(0.5, min(2.0, rate * adj.rateMul))
        let mappedRate = AVSpeechUtteranceDefaultSpeechRate * pow(effectiveRate, 0.75)
        utt.rate = max(AVSpeechUtteranceMinimumSpeechRate, min(AVSpeechUtteranceMaximumSpeechRate, mappedRate))
        utt.pitchMultiplier = max(0.5, min(2.0, pitch + adj.pitchOffset))
        synthesizer.speak(utt)
    }

    private func playAzureFile(_ url: URL) {
        do {
            let idx = currentSentenceIndex
            let isDlg = idx < sentenceIsDialogue.count ? sentenceIsDialogue[idx] : false
            let raw = idx < sentences.count ? sentences[idx] : ""
            let adj = prosodyAdjustments(for: raw, isDialogue: isDlg)
            let player = try AVAudioPlayer(contentsOf: url)
            player.enableRate = true
            player.rate = max(0.5, min(2.0, rate * adj.rateMul))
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
        var gap = Double(gapsMs[max(0, min(pauseLevel, 3))]) / 1000.0
        let curIdx = currentSentenceIndex
        let nextIdx = curIdx + 1
        if dialogueProsody && pauseLevel > 0 && nextIdx < sentences.count {
            let curDlg = curIdx < sentenceIsDialogue.count ? sentenceIsDialogue[curIdx] : false
            let nextDlg = nextIdx < sentenceIsDialogue.count ? sentenceIsDialogue[nextIdx] : false
            if curDlg != nextDlg {
                gap += 0.20
            }
            let curRaw = sentences[curIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"“”「」『』‘’"))
            if curRaw.hasSuffix("…") || curRaw.hasSuffix("...") {
                gap += 0.16
            } else if curRaw.hasSuffix("!") || curRaw.hasSuffix("?") || curRaw.hasSuffix("！") || curRaw.hasSuffix("？") {
                gap += 0.08
            }
        }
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

    // MARK: - Text Normalization & Sentence Splitting

    private func extractSentences(fromHtml html: String) -> [(text: String, isDialogue: Bool)] {
        let plain = ChapterText.extract(fromHtml: html)
        var out: [(text: String, isDialogue: Bool)] = []
        for para in plain.components(separatedBy: "\n") {
            let trimmed = para.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            for chunk in Self.splitDialogueQuotes(trimmed) {
                var current = ""
                for ch in chunk.text {
                    current.append(ch)
                    if ".!?。！？…".contains(ch) && current.count >= 25 {
                        let s = current.trimmingCharacters(in: .whitespaces)
                        if !s.isEmpty { out.append((s, chunk.isDialogue)) }
                        current = ""
                    } else if current.count >= 240 && ",，、".contains(ch) {
                        let s = current.trimmingCharacters(in: .whitespaces)
                        if !s.isEmpty { out.append((s, chunk.isDialogue)) }
                        current = ""
                    } else if current.count >= 380 && ch == " " {
                        let s = current.trimmingCharacters(in: .whitespaces)
                        if !s.isEmpty { out.append((s, chunk.isDialogue)) }
                        current = ""
                    }
                }
                let rem = current.trimmingCharacters(in: .whitespaces)
                if !rem.isEmpty { out.append((rem, chunk.isDialogue)) }
            }
        }
        return out
    }

    private static func splitDialogueQuotes(_ text: String) -> [(text: String, isDialogue: Bool)] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        // Match closed quotes: “...”, "...", 「...」, 『...』, ‘...’
        let pattern = #"[“"「『‘][^”"」』’]+[”"」』’]"#
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return [(trimmed, false)] }
        let ns = trimmed as NSString
        let matches = rx.matches(in: trimmed, range: NSRange(location: 0, length: ns.length))
        if matches.isEmpty {
            // Unclosed single-paragraph dialogue line (common in Korean webnovels)
            if let first = trimmed.first, "“\"「『".contains(first) {
                return [(trimmed, true)]
            }
            return [(trimmed, false)]
        }

        var parts: [(text: String, isDialogue: Bool)] = []
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                let before = ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !before.isEmpty { parts.append((before, false)) }
            }
            let quote = ns.substring(with: m.range).trimmingCharacters(in: .whitespacesAndNewlines)
            if !quote.isEmpty { parts.append((quote, true)) }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            let after = ns.substring(from: cursor).trimmingCharacters(in: .whitespacesAndNewlines)
            if !after.isEmpty { parts.append((after, false)) }
        }
        return parts.isEmpty ? [(trimmed, false)] : parts
    }

    private func normalizeForSpeech(_ raw: String) -> String {
        var s = raw
        // Apply pronunciation dictionary
        for entry in AppDatabase.shared.pronEntries where !entry.word.isEmpty {
            s = s.replacingOccurrences(of: entry.word, with: entry.reading)
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if dialogueProsody {
            s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”「」『』‘’"))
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
