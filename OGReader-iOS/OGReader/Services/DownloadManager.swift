import Foundation
import Network
import Observation

@Observable
final class DownloadManager {
    static let shared = DownloadManager()

    struct Job: Identifiable {
        let id = UUID().uuidString
        let title: String
        let url: String
        var progress: Double = 0
        var status: String = "대기 중"
        var error: String?
        var completedBookId: String?
    }

    private struct QueuedRequest {
        let jobId: String
        let url: String
        let title: String
        let author: String?
        let fileNameHint: String?
        let opdsId: String?
        let coverUrl: String?
        let server: Server?
        let pinned: Bool
        let openWhenDone: Bool
        let origin: BookOrigin?
    }

    private(set) var jobs: [Job] = []
    private(set) var activeBookIdToOpen: String?

    private let maxConcurrent = 3
    private let queueLock = NSLock()
    private var activeCount = 0
    private var pendingQueue: [QueuedRequest] = []
    private let monitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "og.download.netmon")
    private var isCellular = false

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let cellular = path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.wifi) && !path.usesInterfaceType(.wiredEthernet)
            DispatchQueue.main.async {
                self?.isCellular = cellular
            }
        }
        monitor.start(queue: monitorQueue)
    }

    func clearOpenSignal() {
        activeBookIdToOpen = nil
    }

    func signalOpenBook(_ bookId: String) {
        activeBookIdToOpen = bookId
    }

    @discardableResult
    func enqueueBook(
        url: String,
        title: String,
        author: String? = nil,
        fileNameHint: String? = nil,
        opdsId: String? = nil,
        coverUrl: String? = nil,
        server: Server? = nil,
        pinned: Bool = true,
        openWhenDone: Bool = false,
        origin: BookOrigin? = nil
    ) -> String {
        var job = Job(title: title, url: url)
        let jobId = job.id

        if AppSettings.shared.wifiOnlyDownloads && isCellular {
            job.status = "대기 중 (와이파이 전용)"
            job.error = "와이파이에서만 받기 설정이 켜져 있습니다."
            jobs.insert(job, at: 0)
            return jobId
        }

        jobs.insert(job, at: 0)
        queueLock.lock()
        pendingQueue.append(QueuedRequest(
            jobId: jobId,
            url: url,
            title: title,
            author: author,
            fileNameHint: fileNameHint,
            opdsId: opdsId,
            coverUrl: coverUrl,
            server: server,
            pinned: pinned,
            openWhenDone: openWhenDone,
            origin: origin
        ))
        queueLock.unlock()
        pumpQueue()
        return jobId
    }

    private func pumpQueue() {
        var toStart: [QueuedRequest] = []
        queueLock.lock()
        while activeCount < maxConcurrent, !pendingQueue.isEmpty {
            let req = pendingQueue.removeFirst()
            activeCount += 1
            toStart.append(req)
        }
        queueLock.unlock()
        for req in toStart {
            startDownload(req)
        }
    }

    private func startDownload(_ req: QueuedRequest) {
        let jobId = req.jobId
        Task {
            defer {
                self.queueLock.lock()
                self.activeCount = max(0, self.activeCount - 1)
                self.queueLock.unlock()
                self.pumpQueue()
            }
            do {
                await MainActor.run {
                    self.updateJob(jobId) { $0.status = "받는 중..."; $0.progress = 0.05 }
                }
                let tmpFile = FileManager.default.temporaryDirectory
                    .appendingPathComponent("dl_\(jobId)_" + (req.fileNameHint ?? URL(string: req.url)?.lastPathComponent ?? "book.epub"))

                var coverData: Data?
                var serverFileName: String?
                let actualServer = req.server ?? ServerSettings.shared.forUrl(req.url)

                if let remoteParsed = RemoteFactory.parseRemoteURL(req.url), let srv = actualServer {
                    let fs = try RemoteFactory.open(server: srv)
                    try await fs.download(path: remoteParsed.path, to: tmpFile) { done, total in
                        Task { @MainActor in
                            if total > 0 {
                                self.updateJob(jobId) { $0.progress = Double(done) / Double(total) }
                            }
                        }
                    }
                    await fs.close()
                } else if let srv = actualServer {
                    let client = OpdsClient(server: srv)
                    if let cd = req.coverUrl {
                        coverData = try? await client.bytes(url: cd)
                    }
                    serverFileName = try await client.downloadFile(url: req.url, to: tmpFile) { done, total in
                        Task { @MainActor in
                            if total > 0 {
                                self.updateJob(jobId) { $0.progress = Double(done) / Double(total) }
                            }
                        }
                    }
                } else {
                    guard let downloadURL = URL(string: req.url) else {
                        throw URLError(.badURL)
                    }
                    let (tempURL, _) = try await URLSession.shared.download(from: downloadURL)
                    try FileManager.default.moveItem(at: tempURL, to: tmpFile)
                }

                await MainActor.run {
                    self.updateJob(jobId) { $0.status = "책 정리 중..."; $0.progress = 0.9 }
                }
                let existing = AppDatabase.shared.findBookBySource(opdsId: req.opdsId, sourceUrl: req.url)
                let imported = try BookStore.shared.importBook(
                    from: tmpFile,
                    fileNameHint: req.fileNameHint ?? serverFileName ?? tmpFile.lastPathComponent,
                    titleHint: req.title,
                    authorHint: req.author,
                    sourceUrl: req.url,
                    opdsId: req.opdsId,
                    pinned: req.pinned,
                    origin: req.origin,
                    coverData: coverData,
                    existingId: existing?.id
                )
                try? FileManager.default.removeItem(at: tmpFile)

                await MainActor.run {
                    self.updateJob(jobId) {
                        $0.progress = 1.0
                        $0.status = "완료"
                        $0.completedBookId = imported.id
                    }
                    if req.openWhenDone {
                        self.activeBookIdToOpen = imported.id
                    }
                }
            } catch {
                await MainActor.run {
                    self.updateJob(jobId) {
                        $0.status = "실패"
                        $0.error = error.localizedDescription
                    }
                }
            }
        }
    }

    func registerOnly(
        url: String,
        title: String,
        author: String? = nil,
        format: String,
        opdsId: String? = nil,
        coverUrl: String? = nil,
        server: Server? = nil,
        origin: BookOrigin? = nil
    ) async {
        if AppDatabase.shared.findBookBySource(opdsId: opdsId, sourceUrl: url) != nil { return }
        let bookId = "b_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)
        var hasCover = false
        if let coverUrl, let srv = server ?? ServerSettings.shared.forUrl(url) {
            if let data = try? await OpdsClient(server: srv).bytes(url: coverUrl) {
                let dest = BookStore.shared.coverURL(for: bookId)
                try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: dest)
                hasCover = true
            }
        }
        let originJson: String? = origin.flatMap {
            guard let d = try? JSONEncoder().encode($0) else { return nil }
            return String(data: d, encoding: .utf8)
        }
        let entity = BookEntity(
            id: bookId, title: title, author: author, language: nil, identifier: nil,
            addedAt: Int64(Date().timeIntervalSince1970 * 1000),
            lastReadAt: nil, finishedAt: nil, spineIndex: 0, chapterFraction: 0, progress: 0,
            sourceUrl: url, opdsId: opdsId, fileBytes: 0, hasCover: hasCover,
            format: format, pinned: false, kosyncDoc: nil, origin: originJson
        )
        AppDatabase.shared.upsertBook(entity)
    }

    func removeFinishedJobs() {
        jobs.removeAll { $0.completedBookId != nil || $0.error != nil }
    }

    @MainActor
    private func updateJob(_ id: String, _ mutate: (inout Job) -> Void) {
        if let idx = jobs.firstIndex(where: { $0.id == id }) {
            mutate(&jobs[idx])
        }
    }
}
