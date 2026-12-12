import Foundation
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

    private(set) var jobs: [Job] = []
    private(set) var activeBookIdToOpen: String?

    private init() {}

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
        let job = Job(title: title, url: url)
        let jobId = job.id
        jobs.insert(job, at: 0)

        Task {
            do {
                await MainActor.run {
                    self.updateJob(jobId) { $0.status = "받는 중..."; $0.progress = 0.05 }
                }
                let tmpFile = FileManager.default.temporaryDirectory
                    .appendingPathComponent("dl_\(jobId)_" + (fileNameHint ?? URL(string: url)?.lastPathComponent ?? "book.epub"))

                var coverData: Data?
                var serverFileName: String?
                let actualServer = server ?? ServerSettings.shared.forUrl(url)

                if let remoteParsed = RemoteFactory.parseRemoteURL(url), let srv = actualServer {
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
                    if let cd = coverUrl {
                        coverData = try? await client.bytes(url: cd)
                    }
                    serverFileName = try await client.downloadFile(url: url, to: tmpFile) { done, total in
                        Task { @MainActor in
                            if total > 0 {
                                self.updateJob(jobId) { $0.progress = Double(done) / Double(total) }
                            }
                        }
                    }
                } else {
                    let (tempURL, _) = try await URLSession.shared.download(from: URL(string: url)!)
                    try FileManager.default.moveItem(at: tempURL, to: tmpFile)
                }

                await MainActor.run {
                    self.updateJob(jobId) { $0.status = "책 정리 중..."; $0.progress = 0.9 }
                }
                let existing = AppDatabase.shared.findBookBySource(opdsId: opdsId, sourceUrl: url)
                let imported = try BookStore.shared.importBook(
                    from: tmpFile,
                    fileNameHint: fileNameHint ?? serverFileName ?? tmpFile.lastPathComponent,
                    titleHint: title,
                    authorHint: author,
                    sourceUrl: url,
                    opdsId: opdsId,
                    pinned: pinned,
                    origin: origin,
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
                    if openWhenDone {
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
        return jobId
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
