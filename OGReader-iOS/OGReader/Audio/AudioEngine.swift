import AVFoundation
import CommonCrypto
import Foundation
import MediaPlayer
import Observation
import Security
import UIKit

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
        let plain: Data
        if data.count >= headerSize && data.prefix(4) == magic {
            let nonce = data.subdata(in: 4..<headerSize)
            let body = data.subdata(in: headerSize..<data.count)
            plain = cryptCTR(data: body, key: deviceKey(), nonce: nonce, offset: 0)
        } else {
            plain = data
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dec_\(url.lastPathComponent).mp3")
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
    private(set) var sleepAt: Date?
    private(set) var sleepAtTrackEnd = false

    var rate: Float {
        didSet {
            let clamped = max(0.5, min(2.0, rate))
            if rate != clamped { rate = clamped; return }
            UserDefaults.standard.set(clamped, forKey: "audio_speed")
            if playing { player?.rate = clamped }
        }
    }

    private var player: AVPlayer?
    private var web: BookOasisWeb?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var sleepTimer: Timer?
    private var tempDecryptedURL: URL?
    private var lastSavedAt = Date.distantPast
    private var listenedAccum: Double = 0
    private var lastTickDate = Date()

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
        let target = CMTime(seconds: max(0, sec), preferredTimescale: 600)
        player?.seek(to: target)
        positionSec = max(0, sec)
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
        player?.pause()
        player = nil
        book = nil
        playing = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func loadAndPlay(track index: Int, atSeconds sec: Double, autoPlay: Bool) {
        guard let book, index < book.tracks.count else { return }
        cleanupObservers()
        if let tmp = tempDecryptedURL { try? FileManager.default.removeItem(at: tmp); tempDecryptedURL = nil }

        trackIndex = index
        let track = book.tracks[index]
        positionSec = sec
        durationSec = track.durationSec

        Task {
            do {
                let item: AVPlayerItem
                let keptURL = AudioDownloadManager.shared.localFileURL(bookRowId: book.rowId, trackId: track.id)
                if let keptURL, FileManager.default.fileExists(atPath: keptURL.path) {
                    let dec = try MediaCrypt.decryptFileToTemp(keptURL)
                    await MainActor.run { self.tempDecryptedURL = dec }
                    item = AVPlayerItem(url: dec)
                } else if let localPath = track.localPath, FileManager.default.fileExists(atPath: localPath) {
                    item = AVPlayerItem(url: URL(fileURLWithPath: localPath))
                } else if let uriStr = track.uri, let u = URL(string: uriStr) {
                    item = AVPlayerItem(url: u)
                } else if let web {
                    try await web.ensureLogin()
                    let streamStr = web.absolute("/api/media/audiobooks/\(book.id)/tracks/\(track.id)/stream")
                    guard let streamURL = URL(string: streamStr) else { throw URLError(.badURL) }
                    let cookies = web.cookiesForStreaming(url: streamURL)
                    let asset = AVURLAsset(url: streamURL, options: [AVURLAssetHTTPCookiesKey: cookies])
                    item = AVPlayerItem(asset: asset)
                } else {
                    throw HttpError(statusCode: 0, message: "재생할 수 있는 오디오 주소가 없습니다")
                }

                await MainActor.run {
                    let p = AVPlayer(playerItem: item)
                    self.player = p
                    self.attachObservers(to: p, item: item)
                    if sec > 0 {
                        p.seek(to: CMTime(seconds: sec, preferredTimescale: 600))
                    }
                    if autoPlay {
                        p.play()
                        p.rate = self.rate
                        self.playing = true
                    }
                    self.updateNowPlaying()
                }
            } catch {
                await MainActor.run {
                    self.error = error.localizedDescription
                    self.playing = false
                }
            }
        }
    }

    private func attachObservers(to p: AVPlayer, item: AVPlayerItem) {
        lastTickDate = Date()
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = p.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self else { return }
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

        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            guard let self, let book = self.book else { return }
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
            if self?.playing == false { self?.togglePlayPause() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            if self?.playing == true { self?.togglePlayPause() }
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            self?.seekBy(deltaSec: -15)
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [30]
        center.skipForwardCommand.addTarget { [weak self] _ in
            self?.seekBy(deltaSec: 30)
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            self?.nextTrack()
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            self?.prevTrack()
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
        let coverFile = BookStore.shared.coverURL(for: book.rowId)
        if let img = UIImage(contentsOfFile: coverFile.path) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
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

        for track in book.tracks {
            let dest = dir.appendingPathComponent("\(track.id).ogr")
            if FileManager.default.fileExists(atPath: dest.path) { continue }
            let jobId = "\(rowId)_\(track.id)"
            jobs.append(TrackJob(id: jobId, bookTitle: book.title, trackTitle: track.title))
            Task {
                do {
                    let bytes = try await web.bytes("/api/media/audiobooks/\(book.id)/tracks/\(track.id)/stream")
                    let encrypted = MediaCrypt.encryptData(bytes)
                    try encrypted.write(to: dest)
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
