import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

struct SettingsView: View {
    private let settings = AppSettings.shared
    private let aiPrefs = AiPrefs.shared

    @State private var showFontImporter = false
    @State private var showBackupExporter = false
    @State private var showBackupImporter = false
    @State private var backupURL: URL?
    @State private var backupIncludeBooks = false
    @State private var showBackupAlert = false
    @State private var statusMessage: String?

    var body: some View {
        Form {
            Section("화면 테마") {
                Picker("앱 테마", selection: Binding(
                    get: { settings.themeMode },
                    set: { settings.themeMode = $0 }
                )) {
                    ForEach(AppThemeMode.allCases) { m in
                        Text(m.label).tag(m)
                    }
                }
                Toggle("이모지 아이콘 사용", isOn: Binding(
                    get: { settings.useEmojiIcons },
                    set: { settings.useEmojiIcons = $0 }
                ))
            }

            Section("읽기 기본값") {
                Stepper("기본 글자 크기: \(settings.defaultFontPx)px", value: Binding(
                    get: { settings.defaultFontPx },
                    set: { settings.defaultFontPx = $0 }
                ), in: 12...34)

                Picker("기본 보기 방식", selection: Binding(
                    get: { settings.defaultMode },
                    set: { settings.defaultMode = $0 }
                )) {
                    ForEach(ReaderMode.allCases, id: \.self) { m in Text(m.label).tag(m) }
                }

                Picker("기본 넘김 효과", selection: Binding(
                    get: { settings.defaultTurnStyle },
                    set: { settings.defaultTurnStyle = $0 }
                )) {
                    ForEach(TurnStyle.allCases, id: \.self) { t in Text(t.label).tag(t) }
                }

                Toggle("상태바 숨기기 (전체 화면)", isOn: Binding(
                    get: { settings.hideStatusBar },
                    set: { settings.hideStatusBar = $0 }
                ))

                Toggle("상단 목차 제목 표시", isOn: Binding(
                    get: { settings.showHead },
                    set: { settings.showHead = $0 }
                ))

                Toggle("소리 읽다 닫은 책 다시 열 때 이어 읽기", isOn: Binding(
                    get: { settings.resumeAloudOnReopen },
                    set: { settings.resumeAloudOnReopen = $0 }
                ))

                Toggle("앱 실행 시 읽던 책 자동 열기", isOn: Binding(
                    get: { settings.autoResumeLastBook },
                    set: { settings.autoResumeLastBook = $0 }
                ))
            }

            Section("내 글꼴 (\(FontManager.shared.customFonts.count)개)") {
                Button("글꼴 파일 추가 (.ttf / .otf)") { showFontImporter = true }
                ForEach(FontManager.shared.customFonts) { f in
                    Text(f.label)
                }
                .onDelete { idx in
                    for i in idx {
                        FontManager.shared.deleteCustomFont(FontManager.shared.customFonts[i].id)
                    }
                }
            }

            Section("AI 연결 (요약 · 번역 · 대역 · 묻기)") {
                NavigationLink("AI API 설정") { AiSetupView() }
            }

            Section("동기화 (KOReader)") {
                NavigationLink("읽은 위치 동기화 (kosync)") { KoSyncSetupView() }
            }

            Section("저장공간 · 받기") {
                Toggle("와이파이에서만 받기", isOn: Binding(
                    get: { settings.wifiOnlyDownloads },
                    set: { settings.wifiOnlyDownloads = $0 }
                ))
                Stepper("바로 읽기 캐시 한도: \(settings.cacheLimitMB) MB", value: Binding(
                    get: { settings.cacheLimitMB },
                    set: { settings.cacheLimitMB = $0 }
                ), in: 128...4096, step: 128)
            }

            Section("독서 습관 알림") {
                Toggle("매일 정한 시각에 알림", isOn: Binding(
                    get: { settings.habitReminderEnabled },
                    set: { enabled in
                        settings.habitReminderEnabled = enabled
                        scheduleHabitNotification(enabled: enabled)
                    }
                ))
                if settings.habitReminderEnabled {
                    DatePicker("알림 시각", selection: Binding(
                        get: {
                            var comps = DateComponents()
                            comps.hour = settings.habitReminderHour
                            comps.minute = settings.habitReminderMinute
                            return Calendar.current.date(from: comps) ?? Date()
                        },
                        set: { d in
                            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                            settings.habitReminderHour = c.hour ?? 21
                            settings.habitReminderMinute = c.minute ?? 0
                            scheduleHabitNotification(enabled: true)
                        }
                    ), displayedComponents: .hourAndMinute)
                }
            }

            Section("백업 및 복원") {
                Button("백업 파일 만들기 (ZIP)") { showBackupAlert = true }
                Button("백업에서 복원하기") { showBackupImporter = true }
            }

            Section("사용 안내 및 정보") {
                NavigationLink("한눈에 보기") { MarkdownDocView(title: "한눈에 보기", filename: "features") }
                NavigationLink("자세한 사용법") { MarkdownDocView(title: "자세한 사용법", filename: "guide") }
                NavigationLink("메타 API (oasis-meta)") { MarkdownDocView(title: "메타 API", filename: "oasis-meta") }
                NavigationLink("릴리스 노트") { MarkdownDocView(title: "릴리스 노트", filename: "release-notes") }
                NavigationLink("OG Reader 정보") { MarkdownDocView(title: "OG Reader", filename: "about") }
                NavigationLink("오픈소스 라이선스") { MarkdownDocView(title: "라이선스", filename: "licenses") }
            }
        }
        .scrollContentBackground(.hidden)
        .background(settings.themeMode.readerTheme?.bgColor ?? Color(.systemGroupedBackground))
        .navigationTitle("설정")
        .sheet(isPresented: $showFontImporter) {
            FontDocumentPicker { urls in
                var names: [String] = []
                for u in urls {
                    if let opt = try? FontManager.shared.importFont(from: u) {
                        names.append(opt.label)
                    }
                }
                statusMessage = names.isEmpty ? "글꼴 파일을 가져오지 못했습니다 (.ttf/.otf만 지원)." : "글꼴 추가됨: \(names.joined(separator: ", "))"
            }
        }
        .alert("백업에 책 파일도 포함할까요?", isPresented: $showBackupAlert) {
            Button("설정·기록만 백업") { runExport(includeBooks: false) }
            Button("내 폰 책 파일 포함") { runExport(includeBooks: true) }
            Button("취소", role: .cancel) {}
        }
        .sheet(isPresented: $showBackupExporter) {
            if let backupURL {
                ShareLink(item: backupURL) {
                    Label("백업 ZIP 저장 / 공유", systemImage: "square.and.arrow.up")
                }
                .presentationDetents([.medium])
            }
        }
        .fileImporter(isPresented: $showBackupImporter, allowedContentTypes: [.zip]) { res in
            if case .success(let url) = res {
                do {
                    try BackupService.restoreBackup(from: url)
                    statusMessage = "백업에서 복원되었습니다."
                } catch {
                    statusMessage = "복원 실패: \(error.localizedDescription)"
                }
            }
        }
        .alert("알림", isPresented: Binding(get: { statusMessage != nil }, set: { if !$0 { statusMessage = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private func runExport(includeBooks: Bool) {
        do {
            backupURL = try BackupService.exportBackup(includeBookFiles: includeBooks)
            showBackupExporter = true
        } catch {
            statusMessage = "백업 실패: \(error.localizedDescription)"
        }
    }

    private func scheduleHabitNotification(enabled: Bool) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["og_habit"])
        guard enabled else { return }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "OG Reader"
            content.body = "오늘의 독서 시간입니다. 읽던 책을 이어서 펼쳐 보세요."
            content.sound = .default
            var comps = DateComponents()
            comps.hour = settings.habitReminderHour
            comps.minute = settings.habitReminderMinute
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
            let req = UNNotificationRequest(identifier: "og_habit", content: content, trigger: trigger)
            center.add(req)
        }
    }
}

struct AiSetupView: View {
    private let prefs = AiPrefs.shared
    @State private var apiKey = ""
    @State private var availableModels: [String] = []
    @State private var loading = false
    @State private var message: String?

    var body: some View {
        Form {
            Section("서비스 선택") {
                Picker("AI 제공자", selection: Binding(
                    get: { prefs.service },
                    set: { prefs.service = $0; apiKey = prefs.key(for: $0) }
                )) {
                    ForEach(AiService.allCases) { s in Text(s.label).tag(s) }
                }
                if prefs.service == .custom {
                    TextField("Base URL (예: https://api.groq.com/openai/v1)", text: Binding(
                        get: { prefs.customUrl },
                        set: { prefs.customUrl = $0 }
                    ))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }
                SecureField("API Key", text: $apiKey)
                    .onChange(of: apiKey) { _, val in
                        prefs.setKey(val, for: prefs.service)
                    }
            }

            Section("모델") {
                TextField("모델 ID (예: gpt-4o-mini, claude-haiku-4-5, gemini-2.5-flash-lite)", text: Binding(
                    get: { prefs.model },
                    set: { prefs.model = $0 }
                ))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                Button {
                    Task { await loadModels() }
                } label: {
                    HStack {
                        Text("연결 확인 및 모델 목록 불러오기")
                        Spacer()
                        if loading { ProgressView() }
                    }
                }
                .disabled(apiKey.isEmpty || loading)

                if let message {
                    Text(message).font(.caption)
                }

                if !availableModels.isEmpty {
                    Picker("불러온 모델", selection: Binding(
                        get: { prefs.model },
                        set: { prefs.model = $0 }
                    )) {
                        ForEach(availableModels, id: \.self) { m in Text(m).tag(m) }
                    }
                }
            }
        }
        .navigationTitle("AI 연결")
        .onAppear { apiKey = prefs.key(for: prefs.service) }
    }

    private func loadModels() async {
        loading = true; message = nil
        defer { loading = false }
        let cfg = AiConfig(service: prefs.service, key: apiKey, model: prefs.model, customUrl: prefs.customUrl)
        do {
            let list = try await AiProtocol.fetchModels(config: cfg)
            availableModels = list
            message = "연결 성공 (사용 가능 모델 \(list.count)개)"
        } catch {
            message = error.localizedDescription
        }
    }
}

struct KoSyncSetupView: View {
    private let kosync = KoSyncService.shared
    @State private var selectedServerId = ""
    @State private var username = ""
    @State private var password = ""
    @State private var enabled = false
    @State private var resultMsg: String?

    var body: some View {
        Form {
            Section {
                Toggle("읽은 위치 동기화 사용", isOn: $enabled)
                    .onChange(of: enabled) { _, val in
                        if !val { kosync.disable() }
                    }
            }
            Section("서버 및 계정") {
                Picker("서버", selection: $selectedServerId) {
                    ForEach(ServerSettings.shared.servers.filter { !$0.isRemote && !$0.isAudiobook }) { s in
                        Text(s.name).tag(s.id)
                    }
                }
                TextField("아이디", text: $username)
                    .textInputAutocapitalization(.never)
                SecureField("동기화 비밀번호", text: $password)
                Button("연결 테스트 및 저장") {
                    Task { await testAndSave() }
                }
                if let resultMsg {
                    Text(resultMsg).font(.caption)
                }
            }
        }
        .navigationTitle("KOReader 동기화")
        .onAppear {
            let info = kosync.savedInfo
            selectedServerId = info.serverId ?? ServerSettings.shared.servers.first?.id ?? ""
            username = info.username ?? ""
            enabled = kosync.isEnabled
        }
    }

    private func testAndSave() async {
        guard let srv = ServerSettings.shared.get(selectedServerId),
              let base = kosync.baseUrl(for: srv) else {
            resultMsg = "서버를 선택해 주세요."
            return
        }
        let key = password.isEmpty ? (SecureStore.shared.get("kosync_key") ?? "") : KoSyncService.md5(password)
        let acc = KoSyncService.Account(serverId: srv.id, baseUrl: base, username: username, key: key)
        do {
            try await kosync.checkAuth(acc)
            kosync.save(serverId: srv.id, username: username, key: key)
            enabled = true
            resultMsg = "연결 및 저장 완료!"
        } catch {
            resultMsg = error.localizedDescription
        }
    }
}

struct MarkdownDocView: View {
    let title: String
    let filename: String

    private var text: String {
        let url = Bundle.main.url(forResource: filename, withExtension: "md", subdirectory: "docs")
            ?? Bundle.main.url(forResource: filename, withExtension: "md")
        guard let url, let raw = try? String(contentsOf: url, encoding: .utf8) else {
            return "문서를 불러올 수 없습니다."
        }
        return raw
    }

    var body: some View {
        ScrollView {
            Text(text)
                .font(.body)
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .navigationTitle(title)
    }
}

struct FontDocumentPicker: UIViewControllerRepresentable {
    var onPick: ([URL]) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, dismiss: dismiss)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let types: [UTType] = [
            .font,
            UTType(filenameExtension: "ttf") ?? .font,
            UTType(filenameExtension: "otf") ?? .font,
            UTType(filenameExtension: "woff") ?? .font,
            UTType(filenameExtension: "woff2") ?? .font,
            .data
        ]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        let dismiss: DismissAction

        init(onPick: @escaping ([URL]) -> Void, dismiss: DismissAction) {
            self.onPick = onPick
            self.dismiss = dismiss
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            dismiss()
            onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            dismiss()
        }
    }
}
