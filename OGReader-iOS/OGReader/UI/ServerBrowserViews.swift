import SwiftUI

struct ServerListView: View {
    private let settings = ServerSettings.shared
    @State private var editingServer: Server?
    @State private var isNew = false

    var body: some View {
        List {
            if settings.servers.isEmpty {
                ContentUnavailableView("연결된 서버가 없습니다", systemImage: "server.rack", description: Text("OPDS, Kavita, 오디오북, WebDAV·SMB·SFTP·FTP 서버를 추가하세요."))
            }
            ForEach(settings.servers) { srv in
                NavigationLink {
                    destination(for: srv)
                } label: {
                    HStack {
                        Image(systemName: iconName(for: srv))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(srv.name).font(.headline)
                            Text(kindLabel(for: srv) + " · " + srv.url)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) { settings.delete(srv.id) } label: { Label("삭제", systemImage: "trash") }
                    Button { editingServer = srv; isNew = false } label: { Label("편집", systemImage: "pencil") }
                        .tint(.blue)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppSettings.shared.themeMode.readerTheme?.bgColor ?? Color(.systemGroupedBackground))
        .navigationTitle("서버에서 찾기")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editingServer = Server(id: "", name: "", url: "", username: "", password: "", metaUrl: "", metaDb: "general", proto: "")
                    isNew = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(item: $editingServer) { srv in
            ServerEditSheet(server: srv, isNew: isNew) { saved in
                _ = settings.save(saved)
            }
        }
    }

    @ViewBuilder
    private func destination(for srv: Server) -> some View {
        if srv.isRemote {
            RemoteBrowseView(server: srv)
        } else if srv.isAudiobook {
            AudiobookCatalogScreen(server: srv)
        } else if srv.hasMeta {
            MetaCatalogView(server: srv)
        } else {
            OpdsBrowseView(server: srv, url: srv.catalogUrl, title: srv.name)
        }
    }

    private func iconName(for s: Server) -> String {
        if s.isRemote { return "folder.badge.gearshape" }
        if s.isAudiobook { return "headphones" }
        if s.isKavita { return "books.vertical.fill" }
        return "globe"
    }

    private func kindLabel(for s: Server) -> String {
        if s.isRemote { return s.proto.uppercased() }
        if s.isAudiobook { return "북오아시스 오디오북" }
        if s.isKavita { return "Kavita" }
        return s.metaDb == "adult" ? "OPDS (성인)" : "OPDS"
    }
}

struct ServerEditSheet: View {
    @State var server: Server
    let isNew: Bool
    let onSave: (Server) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var kind: String
    @State private var testing = false
    @State private var testResult: String?

    init(server: Server, isNew: Bool, onSave: @escaping (Server) -> Void) {
        self._server = State(initialValue: server)
        self.isNew = isNew
        self.onSave = onSave
        if server.isRemote {
            _kind = State(initialValue: server.proto)
        } else {
            _kind = State(initialValue: server.metaDb)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("종류") {
                    Picker("서버 종류", selection: $kind) {
                        Text("일반 OPDS (북오아시스 등)").tag("general")
                        Text("성인 OPDS").tag("adult")
                        Text("Kavita").tag("kavita")
                        Text("북오아시스 오디오북").tag("audiobook")
                        Text("WebDAV").tag("webdav")
                        Text("SMB (Windows/NAS 공유)").tag("smb")
                        Text("SFTP (SSH)").tag("sftp")
                        Text("FTPS").tag("ftps")
                        Text("FTP").tag("ftp")
                    }
                    .onChange(of: kind) { _, val in
                        if ["webdav", "smb", "sftp", "ftp", "ftps"].contains(val) {
                            server.proto = val
                            server.metaDb = "general"
                        } else {
                            server.proto = ""
                            server.metaDb = val
                        }
                    }
                }

                Section("접속 정보") {
                    TextField("표시 이름 (예: 내 서재)", text: $server.name)
                    TextField(urlPlaceholder, text: $server.url)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    if kind != "kavita" {
                        TextField("아이디", text: $server.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    SecureField(kind == "kavita" ? "Auth Key (API 키)" : "비밀번호", text: $server.password)
                }

                if kind == "general" || kind == "adult" {
                    Section("메타 API (선택: oasis-meta)") {
                        TextField("http://서버:포트 (없으면 비워 둠)", text: $server.metaUrl)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }

                Section {
                    Button {
                        Task { await testConnection() }
                    } label: {
                        HStack {
                            Text("연결 확인")
                            Spacer()
                            if testing { ProgressView() }
                        }
                    }
                    .disabled(testing || !server.isComplete)

                    if let testResult {
                        Text(testResult).font(.caption)
                    }
                }
            }
            .navigationTitle(isNew ? "서버 추가" : "서버 편집")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("저장") {
                        onSave(server)
                        dismiss()
                    }
                    .disabled(!server.isComplete)
                }
            }
        }
    }

    private var urlPlaceholder: String {
        switch kind {
        case "kavita": return "https://kavita.example.com"
        case "webdav": return "https://nas.example.com/webdav"
        case "smb": return "smb://192.168.0.10/공유폴더"
        case "sftp": return "sftp://192.168.0.10:22/home/books"
        case "ftp", "ftps": return "\(kind)://192.168.0.10:21/books"
        default: return "https://example.com/opds"
        }
    }

    private func testConnection() async {
        testing = true; testResult = nil
        defer { testing = false }
        do {
            if server.isRemote {
                let fs = try RemoteFactory.open(server: server)
                let items = try await fs.list(path: fs.root)
                await fs.close()
                testResult = "연결 성공 (항목 \(items.count)개)"
            } else if server.isAudiobook {
                let web = BookOasisWeb.of(server: server)
                let libs = try await web.libraries()
                testResult = "로그인 성공 (라이브러리 \(libs.count)개)"
            } else if server.isKavita {
                let ver = try await KavitaApiClient(server: server).version()
                testResult = "Kavita 연결 성공 (\(ver))"
            } else {
                let feed = try await OpdsClient(server: server).fetch(url: server.catalogUrl)
                testResult = "OPDS 연결 성공 (항목 \(feed.entries.count)개)"
            }
        } catch {
            testResult = "실패: \(error.localizedDescription)"
        }
    }
}

// MARK: - OPDS Browser

struct OpdsBrowseView: View {
    let server: Server
    let url: String
    let title: String
    var rootSearchHref: String? = nil

    @State private var feed: OpdsFeed?
    @State private var entries: [OpdsEntry] = []
    @State private var searchText = ""
    @State private var searchingServer = false
    @State private var lastSearchedQuery = ""
    @State private var loading = false
    @State private var error: String?
    @State private var selectedBook: OpdsEntry?
    @State private var selecting = false
    @State private var selectedEntryIds: Set<String> = []
    @State private var showRangeSheet = false
    @State private var rangeStart = 1
    @State private var rangeEnd = 10

    private var downloadableEntries: [OpdsEntry] {
        displayedEntries.filter { $0.readable != nil }
    }

    private var activeSearchHref: String? {
        feed?.searchHref ?? rootSearchHref
    }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayedEntries: [OpdsEntry] {
        let q = trimmedSearch
        if q.isEmpty || searchingServer { return entries }
        return entries.filter {
            ShelfSearch.matches($0.title, query: q) || ShelfSearch.matches($0.author, query: q)
        }
    }

    var body: some View {
        List {
            if let error {
                Text(error).foregroundStyle(.red)
            }
            if !trimmedSearch.isEmpty && (!searchingServer || trimmedSearch != lastSearchedQuery) {
                Section {
                    Button {
                        Task { await runServerSearch() }
                    } label: {
                        HStack {
                            Label("서버 전체에서 \"\(trimmedSearch)\" 검색", systemImage: "magnifyingglass")
                                .font(.headline)
                            Spacer()
                            if loading { ProgressView() }
                        }
                    }
                    .disabled(loading)
                }
            }
            if searchingServer {
                Section {
                    HStack {
                        Text("서버 검색 \"\(lastSearchedQuery)\" · \(entries.count)건")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("원래 목록") {
                            searchingServer = false
                            lastSearchedQuery = ""
                            searchText = ""
                            Task { await load(targetUrl: url, append: false) }
                        }
                        .font(.caption)
                    }
                    if entries.isEmpty && !loading && error == nil {
                        Text("\"\(lastSearchedQuery)\"에 대한 검색 결과가 없습니다.")
                            .foregroundStyle(.secondary)
                    }
                }
            } else if !trimmedSearch.isEmpty && displayedEntries.isEmpty && !loading && error == nil {
                Text("현재 폴더에 일치하는 항목이 없습니다. 위의 '서버 전체에서 검색'을 누르거나 키보드의 검색을 누르세요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(displayedEntries) { entry in
                if let nav = entry.navHref, !entry.isBook {
                    NavigationLink {
                        OpdsBrowseView(server: server, url: nav, title: entry.title, rootSearchHref: activeSearchHref)
                    } label: {
                        Label(entry.title, systemImage: "folder")
                    }
                } else {
                    Button {
                        if selecting {
                            if selectedEntryIds.contains(entry.id) { selectedEntryIds.remove(entry.id) }
                            else { selectedEntryIds.insert(entry.id) }
                        } else {
                            selectedBook = entry
                        }
                    } label: {
                        HStack {
                            if selecting && entry.readable != nil {
                                Image(systemName: selectedEntryIds.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedEntryIds.contains(entry.id) ? Color.accentColor : Color.secondary)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.title).font(.headline)
                                if let a = entry.author { Text(a).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            if !selecting && entry.readable != nil {
                                Image(systemName: "arrow.down.circle").foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            if let next = feed?.next, searchText.isEmpty || searchingServer {
                Button("다음 페이지 불러오기") {
                    Task { await load(targetUrl: next, append: true) }
                }
            }
        }
        .navigationTitle(title)
        .searchable(text: $searchText, prompt: "카탈로그 검색 (엔터 시 서버 검색)")
        .onSubmit(of: .search) {
            Task { await runServerSearch() }
        }
        .onChange(of: searchText) { _, newVal in
            if newVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && searchingServer {
                searchingServer = false
                lastSearchedQuery = ""
                Task { await load(targetUrl: url, append: false) }
            }
        }
        .overlay { if loading { ProgressView() } }
        .safeAreaInset(edge: .bottom) {
            if let job = DownloadManager.shared.jobs.first {
                HStack(spacing: 10) {
                    if let err = job.error {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        Text("\(job.title): \(err)").font(.caption).lineLimit(2)
                    } else if job.completedBookId != nil {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("\(job.title) · 서재에 담았습니다").font(.caption).lineLimit(1)
                    } else {
                        ProgressView().scaleEffect(0.8)
                        Text("\(job.title) · \(job.status)").font(.caption).lineLimit(1)
                    }
                    Spacer()
                    Button("닫기") { DownloadManager.shared.removeFinishedJobs() }
                        .font(.caption)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.regularMaterial)
                .overlay(alignment: .top) { Divider() }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if selecting {
                    Button("취소") {
                        selecting = false
                        selectedEntryIds.removeAll()
                    }
                    Button("담기(\(selectedEntryIds.count))") {
                        let picked = downloadableEntries.filter { selectedEntryIds.contains($0.id) }
                        enqueueAll(picked)
                        selecting = false
                        selectedEntryIds.removeAll()
                    }
                    .disabled(selectedEntryIds.isEmpty)
                } else {
                    Menu("담기") {
                        Button("모두 담기 (\(downloadableEntries.count)권)") {
                            enqueueAll(downloadableEntries)
                        }
                        .disabled(downloadableEntries.isEmpty)

                        Button("범위 담기...") {
                            let maxCount = max(1, downloadableEntries.count)
                            rangeStart = 1
                            rangeEnd = min(10, maxCount)
                            showRangeSheet = true
                        }
                        .disabled(downloadableEntries.isEmpty)

                        Button("선택해서 담기") {
                            selectedEntryIds.removeAll()
                            selecting = true
                        }
                        .disabled(downloadableEntries.isEmpty)
                    }
                }
            }
        }
        .sheet(isPresented: $showRangeSheet) {
            NavigationStack {
                let maxCount = max(1, downloadableEntries.count)
                Form {
                    Section("범위 지정 (총 \(downloadableEntries.count)권)") {
                        Stepper("시작: \(rangeStart)번째", value: $rangeStart, in: 1...maxCount)
                            .onChange(of: rangeStart) { _, val in
                                if rangeEnd < val { rangeEnd = val }
                            }
                        Stepper("끝: \(rangeEnd)번째", value: $rangeEnd, in: rangeStart...maxCount)
                    }
                    Section("빠른 선택") {
                        HStack {
                            Button("1~5권") { rangeStart = 1; rangeEnd = min(5, maxCount) }
                            Spacer()
                            Button("1~10권") { rangeStart = 1; rangeEnd = min(10, maxCount) }
                            Spacer()
                            Button("전체") { rangeStart = 1; rangeEnd = maxCount }
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .navigationTitle("범위 담기")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("취소") { showRangeSheet = false } }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("담기 (\(max(0, rangeEnd - rangeStart + 1))권)") {
                            let lo = max(0, rangeStart - 1)
                            let hi = min(downloadableEntries.count, rangeEnd)
                            if lo < hi {
                                enqueueAll(Array(downloadableEntries[lo..<hi]))
                            }
                            showRangeSheet = false
                        }
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .task { await load(targetUrl: url, append: false) }
        .confirmationDialog(selectedBook?.title ?? "", isPresented: Binding(get: { selectedBook != nil }, set: { if !$0 { selectedBook = nil } })) {
            if let e = selectedBook, let acq = e.readable {
                Button("바로 읽기 (임시)") {
                    DownloadManager.shared.enqueueBook(url: acq.href, title: e.title, author: e.author, opdsId: e.id, coverUrl: e.thumb, server: server, pinned: false, openWhenDone: true)
                }
                Button("서재에 담기") {
                    DownloadManager.shared.enqueueBook(url: acq.href, title: e.title, author: e.author, opdsId: e.id, coverUrl: e.thumb, server: server, pinned: true)
                }
            }
            Button("취소", role: .cancel) {}
        }
    }

    private func enqueueAll(_ list: [OpdsEntry]) {
        for e in list {
            if let acq = e.readable {
                DownloadManager.shared.enqueueBook(
                    url: acq.href, title: e.title, author: e.author,
                    opdsId: e.id, coverUrl: e.thumb, server: server, pinned: true
                )
            }
        }
    }

    private func load(targetUrl: String, append: Bool) async {
        loading = true; error = nil
        defer { loading = false }
        do {
            let res = try await OpdsClient(server: server).fetch(url: targetUrl)
            feed = res
            if append { entries.append(contentsOf: res.entries) } else { entries = res.entries }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func runServerSearch() async {
        let q = trimmedSearch
        guard !q.isEmpty else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            let client = OpdsClient(server: server)
            var href = activeSearchHref
            var baseFeedUrl = feed?.url ?? url
            if href == nil {
                let rootFeed = try await client.fetch(url: server.catalogUrl)
                href = rootFeed.searchHref
                baseFeedUrl = rootFeed.url
            }
            guard let resolvedSearchHref = href else {
                self.error = "이 OPDS 카탈로그에서 검색 주소(rel=\"search\")를 찾지 못했습니다."
                return
            }
            let dummyFeed = OpdsFeed(url: baseFeedUrl, title: title, entries: [], next: nil, searchHref: resolvedSearchHref, totalResults: nil)
            guard let su = try await client.searchURL(feed: dummyFeed, query: q) else {
                self.error = "검색 템플릿을 해석하지 못했습니다."
                return
            }
            let res = try await client.fetch(url: su)
            searchingServer = true
            lastSearchedQuery = q
            feed = res
            entries = res.entries
        } catch {
            self.error = "검색 실패: \(error.localizedDescription)"
        }
    }
}

// MARK: - Meta / Kavita Catalog

struct MetaCatalogView: View {
    let server: Server
    @State private var libraries: [MetaLibrary] = []
    @State private var selectedLibId: String?
    @State private var seriesList: [MetaSeries] = []
    @State private var query = ""
    @State private var sort = "mtime_desc"
    @State private var page = 1
    @State private var hasMore = false
    @State private var loading = false
    @State private var error: String?

    private var source: CatalogSource {
        server.isKavita ? KavitaApiClient(server: server) : MetaApiClient(server: server)
    }

    var body: some View {
        List {
            if !libraries.isEmpty {
                Picker("카테고리", selection: $selectedLibId) {
                    Text("전체").tag(String?.none)
                    ForEach(libraries) { lib in
                        Text(lib.name).tag(String?.some("\(lib.id)"))
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }

            if seriesList.isEmpty && !loading && error == nil {
                Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "항목이 없습니다." : "\"\(query)\" 검색 결과가 없습니다.")
                    .foregroundStyle(.secondary)
            }

            ForEach(seriesList) { s in
                NavigationLink {
                    MetaSeriesDetailView(server: server, series: s)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(s.seriesName).font(.headline)
                        if s.bookCount > 0 {
                            Text("\(s.bookCount)권").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if hasMore {
                Button("더 보기") { Task { await load(reset: false) } }
            }
        }
        .navigationTitle(server.name)
        .searchable(text: $query, prompt: "시리즈 검색")
        .onSubmit(of: .search) { Task { await load(reset: true) } }
        .onChange(of: selectedLibId) { _, _ in Task { await load(reset: true) } }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                NavigationLink {
                    OpdsBrowseView(server: server, url: server.catalogUrl, title: "OPDS 폴더")
                } label: {
                    Image(systemName: "folder")
                }
                Menu {
                    Button("최근 업데이트순") { sort = "mtime_desc"; Task { await load(reset: true) } }
                    Button("이름순") { sort = "name_asc"; Task { await load(reset: true) } }
                    Button("추가순") { sort = "added_desc"; Task { await load(reset: true) } }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
            }
        }
        .task {
            libraries = (try? await source.libraries()) ?? []
            await load(reset: true)
        }
    }

    private func load(reset: Bool) async {
        if reset { page = 1 }
        loading = true; error = nil
        defer { loading = false }
        do {
            let p = try await source.series(libraryId: selectedLibId, query: query.isEmpty ? nil : query, sort: sort, page: page, format: nil)
            if reset { seriesList = p.items } else { seriesList.append(contentsOf: p.items) }
            hasMore = p.hasMore
            page += 1
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct MetaSeriesDetailView: View {
    let server: Server
    let series: MetaSeries
    @State private var books: [MetaBook] = []
    @State private var loading = false
    @State private var error: String?

    private var source: CatalogSource {
        server.isKavita ? KavitaApiClient(server: server) : MetaApiClient(server: server)
    }

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if let summary = books.first?.summary, !summary.isEmpty {
                Section("줄거리") {
                    Text(summary).font(.subheadline)
                }
            }
            Section("권 / 회차 (\(books.count))") {
                ForEach(books) { b in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(b.name).font(.subheadline.weight(.medium))
                            Text((b.fileFormat ?? "").uppercased()).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("읽기") {
                            if let url = source.downloadURL(for: b) {
                                DownloadManager.shared.enqueueBook(
                                    url: url, title: b.name, author: b.author,
                                    fileNameHint: b.fileName, opdsId: "meta:\(server.id):\(b.id)",
                                    coverUrl: source.coverURL(for: b.coverUrl),
                                    server: server, pinned: false, openWhenDone: true
                                )
                            }
                        }
                        .buttonStyle(.bordered)
                        Button("담기") {
                            if let url = source.downloadURL(for: b) {
                                DownloadManager.shared.enqueueBook(
                                    url: url, title: b.name, author: b.author,
                                    fileNameHint: b.fileName, opdsId: "meta:\(server.id):\(b.id)",
                                    coverUrl: source.coverURL(for: b.coverUrl),
                                    server: server, pinned: true
                                )
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .navigationTitle(series.seriesName)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("모두 담기") {
                    for b in books {
                        if let url = source.downloadURL(for: b) {
                            DownloadManager.shared.enqueueBook(
                                url: url, title: b.name, author: b.author,
                                fileNameHint: b.fileName, opdsId: "meta:\(server.id):\(b.id)",
                                coverUrl: source.coverURL(for: b.coverUrl),
                                server: server, pinned: true
                            )
                        }
                    }
                }
            }
        }
        .overlay { if loading && books.isEmpty { ProgressView() } }
        .task {
            loading = true; error = nil
            defer { loading = false }
            do {
                books = try await source.seriesBooks(libraryId: "\(series.libraryId)", series: series.seriesName, seriesId: series.seriesId, format: nil)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

// MARK: - Remote File Server Browser (WebDAV / SMB / SFTP / FTP)

struct RemoteBrowseView: View {
    let server: Server
    var path: String?

    @State private var currentPath = "/"
    @State private var files: [RemoteFile] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(files) { f in
                if f.isDir {
                    NavigationLink {
                        RemoteBrowseView(server: server, path: f.path)
                    } label: {
                        Label(f.name, systemImage: "folder.fill")
                    }
                } else if f.isBook {
                    HStack {
                        Label(f.name, systemImage: "book")
                        Spacer()
                        Button("읽기") {
                            enqueue(f, pinned: false, open: true)
                        }
                        .buttonStyle(.bordered)
                        Button("담기") {
                            enqueue(f, pinned: true, open: false)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    Label(f.name, systemImage: "doc").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(path == nil ? server.name : (currentPath as NSString).lastPathComponent)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("폴더 작업") {
                    Button("이 폴더 책 모두 담기") {
                        for f in files where f.isBook {
                            enqueue(f, pinned: true, open: false)
                        }
                    }
                    Button("등록만 (열 때 받기)") {
                        Task {
                            for f in files where f.isBook {
                                let ext = (f.name as NSString).pathExtension.lowercased()
                                let fmt = (ext == "cbz" || ext == "zip") ? BookFormat.cbz : (ext == "pdf" ? BookFormat.pdf : (ext == "txt" ? BookFormat.txt : BookFormat.epub))
                                await DownloadManager.shared.registerOnly(
                                    url: RemoteFactory.remoteURL(serverId: server.id, path: f.path),
                                    title: (f.name as NSString).deletingPathExtension,
                                    format: fmt,
                                    server: server
                                )
                            }
                        }
                    }
                }
            }
        }
        .overlay { if loading && files.isEmpty { ProgressView() } }
        .task { await load() }
    }

    private func enqueue(_ f: RemoteFile, pinned: Bool, open: Bool) {
        let u = RemoteFactory.remoteURL(serverId: server.id, path: f.path)
        DownloadManager.shared.enqueueBook(
            url: u,
            title: (f.name as NSString).deletingPathExtension,
            fileNameHint: f.name,
            server: server,
            pinned: pinned,
            openWhenDone: open
        )
    }

    private func load() async {
        loading = true; error = nil
        defer { loading = false }
        do {
            let fs = try RemoteFactory.open(server: server)
            let target = path ?? fs.root
            currentPath = target
            let list = try await fs.list(path: target)
            await fs.close()
            files = list.sorted { a, b in
                if a.isDir != b.isDir { return a.isDir }
                return ShelfSearch.naturalCompare(a.name, b.name) == .orderedAscending
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
