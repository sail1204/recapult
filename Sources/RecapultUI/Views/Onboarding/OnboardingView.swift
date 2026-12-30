import AppKit
import SwiftUI

// MARK: - OnboardingView

public struct OnboardingView: View {
    @Bindable var appModel: AppModel
    @State private var step: OnboardingStep
    @State private var recordings: [RecordingItem] = []
    @State private var allRecordingsCache: [RecordingItem] = []
    @State private var loadedCount: Int = 6
    @State private var selectedRecordingID: UUID? = nil
    @State private var activeRecordingID: UUID? = nil
    @State private var transcriptCopied = false
    @State private var activeTab: TranscriptTab = .transcript
    @State private var summarizingID: UUID? = nil
    @State private var chatHistories: [UUID: [ChatMessage]] = [:]
    @State private var chatInput: String = ""
    @State private var askingID: UUID? = nil
    @State private var micErrorMessage: String? = nil
    @State private var recordingToDelete: RecordingItem? = nil
    @State private var searchQuery: String = ""
    @State private var summaryErrors: [UUID: String] = [:]
    private var isDemo = false

    private var svc: TranscriptionService { appModel.transcriptionService }
    private var assistant: AssistantService {
        isDemo ? DemoAssistantService() : appModel.activeAssistantService ?? AssistantService()
    }
    @Environment(\.openSettings) private var openSettings

    private var isRecording: Bool { svc.state == .recording }
    private var isPaused: Bool { svc.state == .paused }
    private var isActive: Bool { isRecording || isPaused }
    private var liveTranscript: String { svc.transcript }

    private var transcribeButtonColor: Color {
        switch svc.state {
        case .loadingModel: return DS.textMuted
        case .error:        return DS.error
        default:            return DS.accent
        }
    }

    @ViewBuilder private var transcribeButtonLabel: some View {
        switch svc.state {
        case .loadingModel:
            HStack(spacing: 8) {
                ProgressView().scaleEffect(0.7).frame(width: 14, height: 14).tint(.white)
                Text(svc.downloadStatusMessage.isEmpty ? "Loading model…" : svc.downloadStatusMessage)
                    .font(.subheadline.weight(.bold)).lineLimit(1)
            }
        case .error:
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").font(.subheadline.weight(.semibold))
                Text("Retry").font(.subheadline.weight(.bold))
            }
        default:
            HStack(spacing: 8) {
                Image(systemName: "mic.fill").font(.subheadline.weight(.semibold))
                Text("Transcribe Now").font(.subheadline.weight(.bold))
            }
        }
    }

    private func transcribeButtonTapped() {
        switch svc.state {
        case .ready:
            toggleRecording()
        case .error:
            Task { await svc.downloadAndLoad(modelID: appModel.selectedTranscriptionModelID) }
        default:
            break
        }
    }

    private var downloadPhase: DownloadPhase {
        switch svc.state {
        case .idle:         return .ready
        case .loadingModel: return .downloading
        case .ready:        return .complete
        case .recording:    return .complete
        case .paused:       return .complete
        case .error:        return .ready
        }
    }

    private var isTranscriptionModelInstalled: Bool {
        TranscriptionService.isModelDownloaded(appModel.selectedTranscriptionModelID)
    }

    public init(appModel: AppModel, previewStep: OnboardingStep = .welcome) {
        self.appModel = appModel
        let done = UserDefaults.standard.bool(forKey: "hasCompletedOnboarding")
        _step = State(initialValue: done ? .landing : previewStep)
    }

    /// The main screen filled with made-up content, for screenshots.
    public init(appModel: AppModel, demoTab: DemoTab) {
        self.init(appModel: appModel, previewStep: .landing)
        let demo = DemoContent.recordings
        isDemo = true
        _step = State(initialValue: .landing)
        _recordings = State(initialValue: demo)
        _selectedRecordingID = State(initialValue: demo[0].id)
        _activeTab = State(initialValue: demoTab == .summary ? .summary : demoTab == .ask ? .ask : .transcript)
        _chatHistories = State(initialValue: [demo[0].id: [
            ChatMessage(role: .user, text: DemoContent.question),
            ChatMessage(role: .alex, text: DemoContent.answer),
        ]])
    }

    public var body: some View {
        ZStack {
            DS.bgPage
                .ignoresSafeArea()

            VStack(spacing: 0) {
                if step != .landing {
                    progressHeader
                }

                ZStack {
                    switch step {
                    case .welcome:
                        welcomePage
                    case .whisperDownload:
                        whisperDownloadPage
                    case .aiDownload:
                        aiDownloadPage
                    case .landing:
                        landingPage
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, step == .landing ? 20 : 36)
                .padding(.top, step == .landing ? 20 : 0)
                .padding(.bottom, step == .landing ? 20 : 28)
            }
        }
        .frame(minWidth: 880, minHeight: 680)
    }

    // MARK: - Progress Header

    private var progressHeader: some View {
        let progressSteps = OnboardingStep.allCases.filter { $0 != .landing }
        let index = (progressSteps.firstIndex(of: step) ?? 0) + 1
        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                ForEach(progressSteps, id: \.self) { item in
                    Capsule()
                        .fill(
                            item == step
                                ? DS.accent
                                : item.rawValue < step.rawValue
                                    ? DS.accent.opacity(0.4)
                                    : DS.bgOverlay
                        )
                        .frame(width: item == step ? 38 : 12, height: 8)
                        .animation(.easeInOut(duration: 0.2), value: step)
                }
            }

            HStack {
                Text(step.title)
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(index) of \(progressSteps.count)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 36)
        .padding(.top, 28)
        .padding(.bottom, 18)
    }

    // MARK: - Welcome Page

    private var welcomePage: some View {
        OnboardingCard {
            VStack(spacing: 0) {
                Spacer()

                VStack(spacing: 20) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .fill(DS.accent.opacity(0.10))
                            .frame(width: 100, height: 100)
                        Image(systemName: "waveform.and.mic")
                            .font(.system(size: 44, weight: .medium))
                            .foregroundStyle(DS.accent)
                    }
                    VStack(spacing: 8) {
                        Text("Recapult")
                            .font(.system(size: 52, weight: .bold, design: .rounded))
                        Text("Free. Private. Runs entirely on your Mac.")
                            .font(.title3.weight(.medium))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.bottom, 36)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    welcomeFeatureCard("mic.fill",         "Real-time transcription", "Live on-device with Whisper",          DS.accent)
                    welcomeFeatureCard("lock.shield.fill", "Private by default",      "Stays on your Mac unless you add a cloud key",         .green)
                    welcomeFeatureCard("sparkles",         "Free AI features",        "Summaries, chat & cleanup with Qwen3", .purple)
                    welcomeFeatureCard("doc.plaintext",    "Open Markdown files",     "Readable in any app, forever",         .orange)
                }
                .padding(.horizontal, 4)

                Spacer()

                Button("Get Started →") { step = .whisperDownload }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(DS.accent)
                    .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func welcomeFeatureCard(_ icon: String, _ title: String, _ subtitle: String, _ color: Color) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(color.opacity(0.12))
                    .frame(width: 38, height: 38)
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(color)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background(DS.bgPage, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(DS.borderDefault, lineWidth: 1))
    }

    // MARK: - Whisper Download Page

    private var whisperDownloadPage: some View {
        OnboardingCard {
            VStack(alignment: .leading, spacing: 24) {
                pageHeader(
                    title: downloadPhase == .complete ? "Transcription ready." : "One download required",
                    subtitle: downloadPhase == .complete
                        ? "Whisper is loaded and ready. Your voice is transcribed entirely on this Mac."
                        : "Recapult needs Whisper to transcribe your voice. It's a one-time 464 MB download that runs fully offline — nothing is sent to any server."
                )

                downloadModelRow(
                    name: "Whisper Small",
                    detail: "464 MB · One-time · Works offline · Private",
                    icon: "waveform",
                    progress: svc.downloadProgress,
                    alreadyInstalled: isTranscriptionModelInstalled && downloadPhase == .ready
                )

                if case .error(let msg) = svc.state {
                    Label(msg, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(DS.error)
                        .padding(14)
                        .background(DS.errorLight, in: RoundedRectangle(cornerRadius: 12))
                }

                if downloadPhase == .downloading || downloadPhase == .complete {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            if downloadPhase == .complete {
                                Label("Ready", systemImage: "checkmark.circle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.green)
                            } else {
                                HStack(spacing: 8) {
                                    ProgressView().scaleEffect(0.7).frame(width: 14, height: 14)
                                    Text(svc.downloadStatusMessage.isEmpty ? "Working…" : svc.downloadStatusMessage)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(downloadPhase == .complete ? "Done" : "\(Int(svc.downloadProgress * 100))%")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(DS.bgOverlay).frame(height: 8)
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(downloadPhase == .complete ? DS.success : DS.accent)
                                    .frame(width: geo.size.width * svc.downloadProgress, height: 8)
                                    .animation(.easeInOut(duration: 0.3), value: svc.downloadProgress)
                            }
                        }
                        .frame(height: 8)
                    }
                }

                Spacer()

                if downloadPhase == .complete {
                    Button("Continue →") { step = .aiDownload }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .tint(DS.accent)
                        .frame(maxWidth: .infinity)
                } else if downloadPhase == .downloading {
                    Button("Downloading…") {}
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .tint(DS.accent)
                        .disabled(true)
                        .frame(maxWidth: .infinity)
                } else {
                    Button("Download Whisper — 464 MB") {
                        Task { await svc.downloadAndLoad(modelID: "whisper-small") }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(DS.accent)
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    // MARK: - AI Download Page

    private var aiDownloadPage: some View {
        let qwen = appModel.assistantOptions.first(where: { $0.id == "qwen3-4b" })
        let isQwenInstalled = qwen.map { appModel.isInstalled($0) } ?? false

        return OnboardingCard {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Transcription ready")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.green)
                }

                pageHeader(
                    title: isQwenInstalled ? "AI features ready." : "Want AI features?",
                    subtitle: isQwenInstalled
                        ? "Qwen3 is already on this Mac. All AI features are available."
                        : "Optional — download a 2.3 GB local AI model to unlock:"
                )

                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        aiFeatureCard("doc.text.fill",                          "Meeting summaries",    "Auto-summarise any recording")
                        aiFeatureCard("bubble.left.and.bubble.right.fill",      "Chat with transcript", "Ask questions about what was said")
                    }
                    HStack(spacing: 12) {
                        aiFeatureCard("wand.and.stars",                         "Smart cleanup",        "Fix filler words & punctuation")
                        aiFeatureCard("globe",                                  "Translation",          "Translate to any language")
                    }
                }

                Spacer()

                VStack(spacing: 10) {
                    if !isQwenInstalled, let qwen = qwen {
                        Button {
                            appModel.downloadLocalModel(qwen)   // starts background download
                            UserDefaults.standard.set(true, forKey: "hasCompletedOnboarding")
                            step = .landing                     // navigate immediately
                        } label: {
                            HStack {
                                Text("Download Qwen3").font(.subheadline.weight(.bold))
                                Spacer()
                                Text("\(AppModel.formattedGigabytes(qwen.downloadSizeGB)) · Local · Private")
                                    .font(.caption).opacity(0.8)
                            }
                            .padding(.horizontal, 4)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .tint(DS.accent)
                        .frame(maxWidth: .infinity)
                    }

                    if isQwenInstalled {
                        Button("Open Recapult") {
                            UserDefaults.standard.set(true, forKey: "hasCompletedOnboarding")
                            step = .landing
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .tint(DS.accent)
                        .frame(maxWidth: .infinity)
                    } else {
                        Button("Skip for now — I'll add AI later") {
                            appModel.selectAssistantModel(nil)
                            UserDefaults.standard.set(true, forKey: "hasCompletedOnboarding")
                            step = .landing
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    private func aiFeatureCard(_ icon: String, _ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(DS.accent.opacity(0.1))
                    .frame(width: 36, height: 36)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DS.accent)
            }
            Text(title).font(.subheadline.weight(.semibold))
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(DS.bgSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(DS.borderDefault, lineWidth: 1))
    }

    private func downloadModelRow(name: String, detail: String, icon: String, progress: Double, alreadyInstalled: Bool) -> some View {
        HStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(DS.bgOverlay)
                    .frame(width: 46, height: 46)
                Image(systemName: (downloadPhase == .complete || alreadyInstalled) ? "checkmark" : icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle((downloadPhase == .complete || alreadyInstalled) ? DS.success : DS.textSecondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if alreadyInstalled {
                Text("Installed")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DS.success)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(DS.successLight, in: Capsule())
            } else if downloadPhase == .ready {
                Text("Queued")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(DS.bgOverlay, in: Capsule())
            } else {
                ZStack {
                    Circle().stroke(DS.bgOverlay, lineWidth: 3).frame(width: 34, height: 34)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(progress >= 1 ? DS.success : DS.accent, lineWidth: 3)
                        .frame(width: 34, height: 34)
                        .rotationEffect(.degrees(-90))
                        .animation(.easeInOut(duration: 0.15), value: progress)
                }
            }
        }
        .padding(20)
        .background(DS.bgSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(DS.borderDefault, lineWidth: 1))
    }

    // MARK: - Landing Page

    private var landingPage: some View {
        VStack(spacing: 14) {
            landingTopBar


            if let err = micErrorMessage {
                HStack(spacing: 10) {
                    Image(systemName: "mic.slash.fill").foregroundStyle(DS.error)
                    Text("Couldn't access microphone — \(err)")
                        .font(.subheadline)
                        .foregroundStyle(DS.error)
                        .lineLimit(2)
                    Spacer()
                    Button { micErrorMessage = nil } label: {
                        Image(systemName: "xmark").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(DS.errorLight, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(DS.error.opacity(0.3), lineWidth: 1))
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            HStack(spacing: 14) {
                recordingsListPanel
                transcriptContentPanel
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if recordings.isEmpty {
                let all = RecordingItem.loadAll()
                loadedCount = min(6, all.count)
                recordings = Array(all.prefix(loadedCount))
                allRecordingsCache = all
                selectedRecordingID = recordings.first?.id
            }
            guard !isDemo, svc.state == .idle else { return }
            Task { await svc.downloadAndLoad(modelID: appModel.selectedTranscriptionModelID) }
        }
        .onChange(of: svc.recordingError) { _, error in
            guard let error, !error.isEmpty else { return }
            if let activeID = activeRecordingID,
               let idx = recordings.firstIndex(where: { $0.id == activeID }) {
                recordings.remove(at: idx)
            }
            activeRecordingID = nil
            selectedRecordingID = recordings.first?.id
            micErrorMessage = error
            svc.recordingError = nil
        }
        .alert("Delete Recording?", isPresented: Binding(
            get: { recordingToDelete != nil },
            set: { if !$0 { recordingToDelete = nil } }
        )) {
            Button("Delete", role: .destructive) {
                if let item = recordingToDelete {
                    item.delete()
                    recordings.removeAll { $0.id == item.id }
                    allRecordingsCache.removeAll { $0.id == item.id }
                    loadedCount = max(0, loadedCount - 1)
                    if selectedRecordingID == item.id {
                        selectedRecordingID = recordings.first?.id
                    }
                    recordingToDelete = nil
                }
            }
            Button("Cancel", role: .cancel) { recordingToDelete = nil }
        } message: {
            Text("\"\(recordingToDelete?.title ?? "")\" will be permanently deleted.")
        }
    }

    // MARK: - Landing Top Bar

    private var landingTopBar: some View {
        HStack(spacing: 0) {
            // App name — left, takes equal share so center is truly centered
            VStack(alignment: .leading, spacing: 2) {
                Text("Recapult")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                HStack(spacing: 6) {
                    Text(appModel.selectedTranscriptionModel.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Label("On device", systemImage: "lock.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.green.opacity(0.10), in: Capsule())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Recording controls — always dead-center
            HStack(spacing: 10) {
                if isActive {
                    // Pause / Resume
                    Button {
                        Task {
                            if isPaused { await svc.resumeRecording() }
                            else { await svc.pauseRecording() }
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: isPaused ? "play.fill" : "pause.fill")
                                .font(.subheadline.weight(.semibold))
                            Text(isPaused ? "Resume" : "Pause")
                                .font(.subheadline.weight(.bold))
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(DS.accent, in: Capsule())
                        .foregroundStyle(.white)
                        .shadow(color: DS.accent.opacity(0.28), radius: 6, y: 3)
                    }
                    .buttonStyle(.plain)
                    .transition(.scale.combined(with: .opacity))

                    // Stop
                    Button { stopActiveRecording() } label: {
                        HStack(spacing: 7) {
                            Circle()
                                .fill(.white.opacity(0.9))
                                .frame(width: 8, height: 8)
                            Text("Stop")
                                .font(.subheadline.weight(.bold))
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(Color.red, in: Capsule())
                        .foregroundStyle(.white)
                        .shadow(color: Color.red.opacity(0.28), radius: 6, y: 3)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button { transcribeButtonTapped() } label: {
                        transcribeButtonLabel
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                            .background(transcribeButtonColor, in: Capsule())
                            .foregroundStyle(.white)
                        .shadow(color: Color.black.opacity(0.22), radius: 8, y: 3)
                    }
                    .buttonStyle(.plain)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: isActive)
            .animation(.easeInOut(duration: 0.2), value: isPaused)

            // Settings gear — right, same maxWidth as left so controls stay centered
            Button {
                openSettings()
            } label: {
                Image(systemName: "gear")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 36, height: 36)
                    .background(DS.bgPage, in: Circle())
                    .overlay(Circle().stroke(DS.borderDefault, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("Settings")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(DS.bgSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(DS.borderDefault, lineWidth: 1)
        )
    }

    // MARK: - Recordings List Panel

    private var recordingsListPanel: some View {
        let displayedRecordings: [RecordingItem] = searchQuery.isEmpty
            ? recordings
            : allRecordingsCache.filter {
                $0.title.localizedCaseInsensitiveContains(searchQuery) ||
                $0.preview.localizedCaseInsensitiveContains(searchQuery)
            }

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Recordings")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(recordings.count)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                Button {
                    if let folder = RecordingItem.storageFolder {
                        NSWorkspace.shared.open(folder)
                    }
                } label: {
                    Image(systemName: "folder")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Open recordings folder · saved as Markdown files, readable anywhere")
            }
            .padding(.horizontal, 4)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("Search recordings…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                if !searchQuery.isEmpty {
                    Button { searchQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(DS.bgPage, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(DS.borderDefault, lineWidth: 1))

            if displayedRecordings.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: searchQuery.isEmpty ? "waveform.circle" : "magnifyingglass")
                        .font(.system(size: 36))
                        .foregroundStyle(.tertiary)
                    Text(searchQuery.isEmpty ? "No recordings yet" : "No results")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(searchQuery.isEmpty ? "Tap \"Transcribe Now\" to start." : "Try a different search term.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 8) {
                        ForEach(displayedRecordings) { item in
                            Button {
                                selectedRecordingID = item.id
                            } label: {
                                RecordingRow(
                                    recording: item,
                                    isSelected: selectedRecordingID == item.id
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) {
                                    recordingToDelete = item
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }

                        if searchQuery.isEmpty && loadedCount < allRecordingsCache.count {
                            Button {
                                let next = min(loadedCount + 6, allRecordingsCache.count)
                                let newItems = Array(allRecordingsCache[loadedCount..<next])
                                recordings.append(contentsOf: newItems)
                                loadedCount = next
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                                    let remaining = allRecordingsCache.count - loadedCount
                                    Text(remaining > 6 ? "Load 6 more" : "Load \(remaining) more")
                                        .font(.subheadline.weight(.medium))
                                }
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(DS.bgSurface, in: RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(DS.borderDefault, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(width: 290, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(DS.bgSurface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(DS.borderDefault, lineWidth: 1)
        )
    }

    // MARK: - Transcript Content Panel

    private var transcriptContentPanel: some View {
        let selectedIndex = recordings.firstIndex(where: { $0.id == selectedRecordingID })
        let isLive = selectedIndex != nil && recordings[selectedIndex!].isActive == true
        let displayText = isLive ? liveTranscript : (selectedIndex != nil ? recordings[selectedIndex!].preview : "")

        return VStack(alignment: .leading, spacing: 16) {
            if let idx = selectedIndex {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        if recordings[idx].isActive {
                            Circle()
                                .fill(svc.state == .paused ? Color.orange : Color.red)
                                .frame(width: 8, height: 8)
                        }
                        TextField("Title", text: $recordings[idx].title)
                            .font(.title2.weight(.bold))
                            .textFieldStyle(.plain)
                    }
                    if recordings[idx].isActive {
                        if svc.state == .paused {
                            Text("Paused")
                                .font(.subheadline)
                                .foregroundStyle(.orange)
                        } else {
                            Label("On device · recording now", systemImage: "lock.fill")
                                .font(.subheadline)
                                .foregroundStyle(.green)
                        }
                    } else {
                        Text("\(recordings[idx].date) · \(recordings[idx].duration)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Label("Transcribed on this Mac · 0 data sent", systemImage: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    if !isLive && !displayText.isEmpty {
                        HStack(spacing: 8) {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(displayText, forType: .string)
                                transcriptCopied = true
                                Task {
                                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                                    await MainActor.run { transcriptCopied = false }
                                }
                            } label: {
                                Label(transcriptCopied ? "Copied" : "Copy",
                                      systemImage: transcriptCopied ? "checkmark" : "doc.on.doc")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(transcriptCopied ? .green : .primary)

                            ShareLink(
                                item: recordings[idx].markdownContent,
                                subject: Text(recordings[idx].title),
                                message: Text(recordings[idx].title)
                            ) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }

                Divider()
                    .padding(.vertical, 2)

                // Tab bar — hidden while live
                if !isLive {
                    HStack(spacing: 0) {
                        ForEach(TranscriptTab.allCases, id: \.self) { tab in
                            Button {
                                if tab == .summary && activeTab != .summary {
                                    // Switch to summary: regenerate if transcript changed
                                    let current = recordings[idx].preview
                                    if current != recordings[idx].lastSummarizedTranscript {
                                        triggerSummary(for: idx)
                                    }
                                }
                                activeTab = tab
                            } label: {
                                HStack(spacing: 5) {
                                    if tab == .summary && summarizingID == recordings[idx].id {
                                        ProgressView().scaleEffect(0.6).frame(width: 10, height: 10)
                                    }
                                    Text(tab.label)
                                        .font(.subheadline.weight(.semibold))
                                }
                                .padding(.vertical, 6)
                                .padding(.horizontal, 14)
                                .background(
                                    activeTab == tab ? DS.accent : Color.clear,
                                    in: Capsule()
                                )
                                .foregroundStyle(activeTab == tab ? .white : .secondary)
                            }
                            .buttonStyle(.plain)
                            .animation(.easeInOut(duration: 0.15), value: activeTab)
                        }
                    }
                    .padding(4)
                    .background(DS.bgOverlay, in: Capsule())
                }

                // Content
                // Ask Alex manages its own inner scroll; bypass outer ScrollView for it.
                if !isLive && activeTab == .ask {
                    askTabContent(for: idx)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.top, 4)
                } else {
                    ScrollView {
                        Group {
                            if isLive {
                                Text(displayText.isEmpty ? "Listening for speech…" : displayText)
                                    .textSelection(.disabled)
                                    .font(.title3)
                            } else if activeTab == .transcript {
                                TextEditor(text: $recordings[idx].preview)
                                    .font(.title3)
                                    .textSelection(.enabled)
                                    .scrollContentBackground(.hidden)
                                    .frame(minHeight: 300)
                            } else {
                                summaryTabContent(for: idx)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(isLive && displayText.isEmpty ? .tertiary : .primary)
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack {
                    Spacer()
                    Image(systemName: "doc.text")
                        .font(.system(size: 48))
                        .foregroundStyle(.tertiary)
                    Text("Select a recording")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DS.bgSurface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(DS.borderDefault, lineWidth: 1)
        )
    }

    // MARK: - Shared Helpers

    @ViewBuilder
    private func modelDownloadingPlaceholder(_ dlSvc: LocalModelDownloadService) -> some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .stroke(DS.bgOverlay, lineWidth: 4)
                    .frame(width: 52, height: 52)
                Circle()
                    .trim(from: 0, to: dlSvc.progress)
                    .stroke(DS.accent, lineWidth: 4)
                    .frame(width: 52, height: 52)
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.2), value: dlSvc.progress)
                Text("\(Int(dlSvc.progress * 100))%")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DS.accent)
            }
            Text("Downloading AI model…")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(dlSvc.statusMessage.isEmpty
                 ? "Qwen3 is downloading in the background. AI features will be ready shortly."
                 : dlSvc.statusMessage)
                .font(.subheadline)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 200)
    }

    // MARK: - Summary

    @ViewBuilder
    private func summaryTabContent(for idx: Int) -> some View {
        let recording = recordings[idx]
        let isThisOne = summarizingID == recording.id

        if let dlID = appModel.downloadingModelID,
           dlID == appModel.selectedAssistantModelID,
           let dlSvc = appModel.assistantDownload {
            modelDownloadingPlaceholder(dlSvc)
        } else if assistant.state == .unavailable {
            VStack(spacing: 12) {
                Image(systemName: "sparkles.slash")
                    .font(.system(size: 32))
                    .foregroundStyle(.tertiary)
                Text("No AI model configured")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("Download Qwen3 (free, runs locally) or add an API key in Settings.")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                Button("Open Settings") { openSettings() }
                    .buttonStyle(.borderedProminent)
                    .tint(DS.accent)
            }
            .frame(maxWidth: .infinity, minHeight: 200)
        } else if isThisOne && assistant.state == .starting {
            VStack(spacing: 12) {
                ProgressView()
                Text("Loading model — this takes ~30–60 s on first use")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 200)
        } else if isThisOne && assistant.state == .generating {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.8)
                    Text("Generating summary…")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                if !recording.summary.isEmpty {
                    MarkdownText(text: recording.summary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if isThisOne, case .error(let msg) = assistant.state {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.orange)
                Text(msg)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Retry") { triggerSummary(for: idx) }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, minHeight: 200)
        } else if let errMsg = summaryErrors[recording.id], recording.summary.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.orange)
                Text(errMsg)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Retry") {
                    summaryErrors[recording.id] = nil
                    triggerSummary(for: idx)
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, minHeight: 200)
        } else if recording.summary.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 32))
                    .foregroundStyle(.tertiary)
                Text("No summary yet")
                    .font(.title3)
                    .foregroundStyle(.tertiary)
                Button("Generate Summary") { triggerSummary(for: idx) }
                    .buttonStyle(.borderedProminent)
                    .tint(DS.accent)
            }
            .frame(maxWidth: .infinity, minHeight: 200)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                MarkdownText(text: recording.summary)
                poweredByFooter
            }
        }
    }

    private func triggerSummary(for idx: Int) {
        let transcript = recordings[idx].preview
        guard !transcript.isEmpty else { return }
        guard recordings[idx].summary.isEmpty || transcript != recordings[idx].lastSummarizedTranscript else { return }
        recordings[idx].lastSummarizedTranscript = transcript
        recordings[idx].summary = ""
        let recordingID = recordings[idx].id
        summaryErrors[recordingID] = nil
        summarizingID = recordingID
        Task {
            await assistant.analyzeStreaming(transcript: transcript) { token in
                if let i = recordings.firstIndex(where: { $0.id == recordingID }) {
                    recordings[i].summary += token
                }
            }
            if let i = recordings.firstIndex(where: { $0.id == recordingID }) {
                // Extract AI-generated title from the first `# …` line
                let text = recordings[i].summary.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.hasPrefix("# "), let nl = text.firstIndex(of: "\n") {
                    let extracted = String(text[text.index(text.startIndex, offsetBy: 2)..<nl])
                        .trimmingCharacters(in: .whitespaces)
                    if !extracted.isEmpty {
                        recordings[i].title = extracted
                        recordings[i].summary = String(text[text.index(after: nl)...])
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                recordings[i].save()
                // Persist any error so the UI can show it after summarizingID clears
                if recordings[i].summary.isEmpty {
                    if case .error(let msg) = assistant.state {
                        summaryErrors[recordingID] = msg
                    } else {
                        summaryErrors[recordingID] = "Generation returned no content — tap Retry."
                    }
                }
            }
            summarizingID = nil
        }
    }

    // MARK: - Ask Alex

    @ViewBuilder
    private func askTabContent(for idx: Int) -> some View {
        let recording = recordings[idx]
        let messages = chatHistories[recording.id] ?? []
        let isWaiting = askingID == recording.id

        if let dlID = appModel.downloadingModelID,
           dlID == appModel.selectedAssistantModelID,
           let dlSvc = appModel.assistantDownload {
            modelDownloadingPlaceholder(dlSvc)
        } else if assistant.state == .unavailable {
            VStack(spacing: 12) {
                Image(systemName: "sparkles.slash")
                    .font(.system(size: 32))
                    .foregroundStyle(.tertiary)
                Text("No AI model configured")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("Download Qwen3 (free, runs locally) or add an API key in Settings.")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                Button("Open Settings") { openSettings() }
                    .buttonStyle(.borderedProminent)
                    .tint(DS.accent)
            }
            .frame(maxWidth: .infinity, minHeight: 200)
        } else if recording.preview.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 32))
                    .foregroundStyle(.tertiary)
                Text("No transcript yet")
                    .font(.title3)
                    .foregroundStyle(.tertiary)
                Text("Record something first, then ask Alex about it.")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 200)
        } else {
            VStack(spacing: 0) {
                // Message list
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            // Greeting
                            if messages.isEmpty && !isWaiting {
                                HStack(alignment: .top, spacing: 10) {
                                    alexAvatar
                                    Text("Hi! I'm Alex. I've read your transcript — ask me anything about it.")
                                        .font(.subheadline)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 10)
                                        .background(DS.bgPage, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(DS.borderDefault, lineWidth: 1))
                                    Spacer()
                                }
                            }

                            ForEach(messages) { msg in
                                if msg.role == .user {
                                    HStack {
                                        Spacer(minLength: 60)
                                        Text(msg.text)
                                            .font(.subheadline)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 10)
                                            .background(DS.textPrimary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                            .foregroundStyle(.white)
                                    }
                                } else {
                                    AlexBubble(text: msg.text)
                                }
                            }

                            // Streaming / typing indicator
                            if isWaiting {
                                HStack(alignment: .top, spacing: 10) {
                                    alexAvatar
                                    if assistant.streamingText.isEmpty {
                                        TypingIndicator()
                                    } else {
                                        Text(assistant.streamingText)
                                            .font(.subheadline)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 10)
                                            .background(DS.bgPage, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(DS.borderDefault, lineWidth: 1))
                                    }
                                    Spacer(minLength: 60)
                                }
                            }

                            Color.clear.frame(height: 1).id("bottom")
                        }
                        .padding(.vertical, 12)
                    }
                    .onChange(of: messages.count) { _, _ in
                        withAnimation { proxy.scrollTo("bottom") }
                    }
                    .onChange(of: isWaiting) { _, _ in
                        withAnimation { proxy.scrollTo("bottom") }
                    }
                    .onChange(of: assistant.streamingText) { _, _ in
                        proxy.scrollTo("bottom")
                    }
                }

                poweredByFooter
                    .padding(.horizontal, 4)

                Divider().padding(.top, 4)

                // Input bar
                HStack(spacing: 10) {
                    TextField("Ask Alex about this recording…", text: $chatInput)
                        .textFieldStyle(.plain)
                        .font(.subheadline)
                        .onSubmit { sendMessage(for: idx) }

                    Button {
                        sendMessage(for: idx)
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(chatInput.trimmingCharacters(in: .whitespaces).isEmpty || isWaiting ? Color.secondary : DS.accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(chatInput.trimmingCharacters(in: .whitespaces).isEmpty || isWaiting)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(DS.bgPage, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(DS.borderDefault, lineWidth: 1))
                .padding(.top, 8)
            }
        }
    }

    // MARK: - Powered-by footer

    private var poweredByLabel: String? {
        guard let model = appModel.selectedAssistantModel else { return nil }
        switch model.kind {
        case .cloud(let provider, _):
            return "Powered by \(model.name) · sent to \(provider.displayName)"
        case .local:
            return "Powered by \(model.name) · runs on this Mac"
        }
    }

    private var poweredByIcon: String {
        guard let model = appModel.selectedAssistantModel else { return "lock.fill" }
        if case .cloud = model.kind { return "cloud" }
        return "lock.fill"
    }

    @ViewBuilder private var poweredByFooter: some View {
        if let label = poweredByLabel {
            Label(label, systemImage: poweredByIcon)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
        }
    }

    private var alexAvatar: some View {
        ZStack {
            Circle()
                .fill(DS.accent)
                .frame(width: 28, height: 28)
            Text("A")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
        }
    }

    private func sendMessage(for idx: Int) {
        let text = chatInput.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, askingID == nil else { return }
        chatInput = ""

        let recordingID = recordings[idx].id
        let userMsg = ChatMessage(role: .user, text: text)
        chatHistories[recordingID, default: []].append(userMsg)

        let transcript = recordings[idx].preview
        let allMessages = chatHistories[recordingID, default: []]
        var history: [AssistantService.ChatTurn] = []
        var i = 0
        while i + 1 < allMessages.count {
            if allMessages[i].role == .user && allMessages[i + 1].role == .alex {
                history.append(AssistantService.ChatTurn(question: allMessages[i].text, answer: allMessages[i + 1].text))
                i += 2
            } else {
                i += 1
            }
        }

        askingID = recordingID
        Task {
            let answer = await assistant.ask(transcript: transcript, history: history, question: text)
            let fallback = appModel.downloadingModelID != nil
                ? "The AI model is still downloading — please wait a moment and try again."
                : "Sorry, I couldn't generate a response."
            let alexMsg = ChatMessage(role: .alex, text: answer ?? fallback)
            chatHistories[recordingID, default: []].append(alexMsg)
            askingID = nil
        }
    }

    private func toggleRecording() {
        guard svc.state == .ready else { return }
        Task {
            let newID = UUID()
            let fmt = DateFormatter()
            fmt.dateFormat = "MMM d · h:mm a"
            let now = Date()
            let newItem = RecordingItem(
                id: newID,
                title: fmt.string(from: now),
                date: "Now",
                duration: "0:00",
                preview: "",
                colorName: "red",
                isActive: true,
                startDate: now,
                createdAt: now
            )
            recordings.insert(newItem, at: 0)
            allRecordingsCache.insert(newItem, at: 0)
            loadedCount += 1
            activeRecordingID = newID
            selectedRecordingID = newID
            await svc.startRecording()
        }
    }

    private func stopActiveRecording() {
        Task {
            await svc.stopRecording()
            guard let activeID = activeRecordingID,
                  let idx = recordings.firstIndex(where: { $0.id == activeID }) else {
                activeRecordingID = nil
                return
            }
            let finalText = TranscriptionService.cleanTranscript(svc.transcript)
            recordings[idx].isActive = false
            let palette = ["blue", "orange", "purple", "green"]
            recordings[idx].colorName = palette[idx % palette.count]
            if recordings[idx].preview.isEmpty {
                recordings[idx].preview = finalText.isEmpty ? "(no speech detected)" : finalText
            }
            // Derive a readable title from the first ~6 words of transcript
            if !finalText.isEmpty && finalText != "(no speech detected)" {
                let words = finalText
                    .components(separatedBy: .whitespacesAndNewlines)
                    .filter { !$0.isEmpty }
                    .prefix(6)
                    .joined(separator: " ")
                let stripped = words.trimmingCharacters(in: .punctuationCharacters)
                if !stripped.isEmpty {
                    recordings[idx].title = stripped
                }
            }
            recordings[idx].date = "Just now"
            if let startDate = recordings[idx].startDate {
                let elapsed = max(1, Int(Date().timeIntervalSince(startDate)))
                let mins = elapsed / 60
                let secs = elapsed % 60
                recordings[idx].duration = mins > 0 ? "\(mins) min" : "\(secs) sec"
            }
            recordings[idx].save()
            let savedIdx = idx
            activeRecordingID = nil
            triggerSummary(for: savedIdx)
        }
    }

    private func splashPill(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(DS.bgOverlay, in: Capsule())
    }

    private func pageHeader(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text(subtitle)
                .font(.title3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func navigationRow(nextTitle: String, canContinue: Bool, nextAction: @escaping () -> Void) -> some View {
        HStack {
            if step != .welcome {
                Button("Back") {
                    step = step.previous ?? step
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            Spacer()
            Button(nextTitle, action: nextAction)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(DS.accent)
                .disabled(!canContinue)
                .opacity(canContinue ? 1 : 0.5)
        }
    }

    private func simpleChoiceRow(
        title: String,
        subtitle: String,
        detail: String,
        isSelected: Bool,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title3.weight(.bold))
                Text(subtitle).font(.headline)
                Text(detail).foregroundStyle(.secondary)
            }
            Spacer()
            Button(buttonTitle, action: action)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(DS.accent)
        }
        .padding(22)
        .background(
            isSelected ? DS.bgPage : DS.bgSurface,
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(
                    isSelected ? DS.accent : DS.borderDefault,
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
    }

    private var backgroundColors: [Color] {
        [DS.bgPage, DS.bgSurface]
    }
}

// MARK: - OnboardingStep

public enum OnboardingStep: Int, CaseIterable, Sendable {
    case welcome = 0
    case whisperDownload = 1
    case aiDownload = 2
    case landing = 3

    public var title: String {
        switch self {
        case .welcome:         return "Welcome"
        case .whisperDownload: return "Transcription"
        case .aiDownload:      return "AI Features"
        case .landing:         return "App"
        }
    }

    public var previous: OnboardingStep? {
        OnboardingStep(rawValue: rawValue - 1)
    }
}

// MARK: - Download Phase

private enum DownloadPhase {
    case ready, downloading, complete
}

// MARK: - Transcript Tab

private enum TranscriptTab: CaseIterable {
    case transcript, summary, ask

    var label: String {
        switch self {
        case .transcript: return "Transcript"
        case .summary:    return "Summary"
        case .ask:        return "Ask Alex"
        }
    }
}

// MARK: - Recording Item

public struct RecordingItem: Identifiable, Sendable {
    public let id: UUID
    var title: String
    var date: String
    var duration: String
    var preview: String
    var colorName: String
    var isActive: Bool
    var startDate: Date?
    var createdAt: Date       // persisted — used for stable filename
    var summary: String = ""
    var lastSummarizedTranscript: String = ""

    var color: Color {
        switch colorName {
        case "blue":   return .blue
        case "green":  return .green
        case "orange": return .orange
        case "purple": return .purple
        default:       return .red
        }
    }

    // MARK: Markdown content (used for Share)

    var markdownContent: String {
        var md = """
        ---
        id: \(id.uuidString)
        created: \(Int(createdAt.timeIntervalSince1970))
        title: \(title)
        date: \(date)
        duration: \(duration)
        color: \(colorName)
        ---

        ## Transcript

        \(preview)
        """
        if !summary.isEmpty {
            md += "\n\n## Summary\n\n\(summary)"
        }
        return md
    }

    // MARK: Persistence

    static var storageFolder: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Recapult", isDirectory: true)
    }

    var fileName: String {
        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "yyyy-MM-dd-HHmm"
        let shortID = id.uuidString.prefix(6).lowercased()
        return "\(dateFmt.string(from: createdAt))-\(shortID).md"
    }

    func save() {
        guard let folder = Self.storageFolder else { return }
        do {
            if !FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try markdownContent.write(
                to: folder.appendingPathComponent(fileName),
                atomically: true, encoding: .utf8
            )
        } catch {
            print("RecordingItem.save failed: \(error)")
        }
    }

    func delete() {
        guard let folder = Self.storageFolder else { return }
        let url = folder.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: url)
    }

    static func loadAll() -> [RecordingItem] {
        guard let folder = storageFolder,
              let urls = try? FileManager.default.contentsOfDirectory(
                  at: folder, includingPropertiesForKeys: [.creationDateKey],
                  options: .skipsHiddenFiles) else { return [] }

        let sorted = urls
            .filter { $0.pathExtension == "md" || $0.pathExtension == "json" }
            .sorted {
                let a = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return a > b
            }

        return sorted.compactMap { url -> RecordingItem? in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            if url.pathExtension == "md" {
                return parseMarkdown(text)
            } else {
                // Backward compat: legacy JSON
                struct Legacy: Codable {
                    let id: String; let title: String; let date: String
                    let duration: String; let content: String; let colorName: String
                    let summary: String?
                }
                guard let data = text.data(using: .utf8),
                      let r = try? JSONDecoder().decode(Legacy.self, from: data) else { return nil }
                let legacySummary = r.summary ?? ""
                var legacyItem = RecordingItem(id: UUID(uuidString: r.id) ?? UUID(),
                                     title: r.title, date: r.date, duration: r.duration,
                                     preview: r.content, colorName: r.colorName,
                                     isActive: false, startDate: nil,
                                     createdAt: Date(),
                                     summary: legacySummary)
                if !legacySummary.isEmpty { legacyItem.lastSummarizedTranscript = r.content }
                return legacyItem
            }
        }
    }

    private static func parseMarkdown(_ text: String) -> RecordingItem? {
        // Split frontmatter from body
        guard text.hasPrefix("---\n") else { return nil }
        let afterOpen = String(text.dropFirst(4))
        guard let closeRange = afterOpen.range(of: "\n---\n") else { return nil }
        let frontmatter = String(afterOpen[afterOpen.startIndex..<closeRange.lowerBound])
        let body = String(afterOpen[closeRange.upperBound...])

        // Parse key: value pairs
        var meta: [String: String] = [:]
        for line in frontmatter.components(separatedBy: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[line.startIndex..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            meta[key] = value
        }

        guard let idStr = meta["id"], let uuid = UUID(uuidString: idStr) else { return nil }

        // Extract transcript
        let transcriptMarker = "\n## Transcript\n\n"
        let summaryMarker = "\n\n## Summary\n\n"
        var transcript = ""
        var summary = ""

        if let tRange = body.range(of: transcriptMarker) {
            let afterTranscript = body[tRange.upperBound...]
            if let sRange = afterTranscript.range(of: summaryMarker) {
                transcript = String(afterTranscript[afterTranscript.startIndex..<sRange.lowerBound])
                summary = String(afterTranscript[sRange.upperBound...]).trimmingCharacters(in: .newlines)
            } else {
                transcript = String(afterTranscript).trimmingCharacters(in: .newlines)
            }
        }

        let createdAt: Date
        if let ts = meta["created"].flatMap({ Double($0) }) {
            createdAt = Date(timeIntervalSince1970: ts)
        } else {
            createdAt = Date()
        }

        var item = RecordingItem(
            id: uuid,
            title: meta["title"] ?? "Recording",
            date: meta["date"] ?? "",
            duration: meta["duration"] ?? "",
            preview: transcript,
            colorName: meta["color"] ?? "blue",
            isActive: false,
            startDate: nil,
            createdAt: createdAt,
            summary: summary
        )
        // Seed so the "did transcript change?" guard doesn't re-summarize on first load
        if !summary.isEmpty { item.lastSummarizedTranscript = transcript }
        return item
    }
}

// MARK: - Recording Row

private struct RecordingRow: View {
    let recording: RecordingItem
    let isSelected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Circle()
                .fill(recording.isActive ? Color.red : recording.color)
                .frame(width: 10, height: 10)
                .padding(.top, 5)

            VStack(alignment: .leading, spacing: 5) {
                Text(recording.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                if recording.isActive {
                    Text("Recording…")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                } else {
                    Text("\(recording.date) · \(recording.duration)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.tertiary)
                    Text(recording.preview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .background(
            isSelected
                ? (recording.isActive ? DS.errorLight : DS.accentLight.opacity(0.6))
                : DS.bgSurface,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(
                    isSelected
                        ? (recording.isActive ? DS.error.opacity(0.5) : DS.accent.opacity(0.5))
                        : DS.borderDefault,
                    lineWidth: 1
                )
        )
    }
}

// MARK: - Chat Message

struct ChatMessage: Identifiable {
    let id: UUID = UUID()
    let role: Role
    let text: String
    enum Role { case user, alex }
}

// MARK: - Typing Indicator

private struct TypingIndicator: View {
    @State private var phase = 0

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(Color.secondary.opacity(0.6))
                    .frame(width: 7, height: 7)
                    .scaleEffect(phase == i ? 1.3 : 1.0)
                    .animation(.easeInOut(duration: 0.4).repeatForever().delay(Double(i) * 0.15), value: phase)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(DS.bgPage, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(DS.borderDefault, lineWidth: 1))
        .onAppear { phase = 2 }
    }
}

// MARK: - Alex Bubble

private struct AlexBubble: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle().fill(DS.accent).frame(width: 28, height: 28)
                Text("A").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
            }
            MarkdownText(text: text)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(DS.bgPage, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(DS.borderDefault, lineWidth: 1))
            Spacer(minLength: 60)
        }
    }
}

// MARK: - Onboarding Card

private struct OnboardingCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack {
            content
        }
        .padding(32)
        .frame(maxWidth: 860, maxHeight: .infinity, alignment: .topLeading)
        .background(DS.bgSurface, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 32, style: .continuous)
                .stroke(DS.borderDefault, lineWidth: 1)
        )
        .shadow(color: DS.textPrimary.opacity(0.06), radius: 3, x: 0, y: 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
