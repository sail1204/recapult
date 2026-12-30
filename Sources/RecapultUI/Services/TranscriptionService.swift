@preconcurrency import AVFoundation
@preconcurrency import WhisperKit
import Observation
import AppKit
import UserNotifications

// MARK: - AudioSampleBuffer

/// Non-actor-isolated, thread-safe accumulator safe to write from AVFAudio's realtime queue.
private final class AudioSampleBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    func append(_ newSamples: [Float]) { lock.withLock { samples.append(contentsOf: newSamples) } }
    func all() -> [Float] { lock.withLock { samples } }
    func reset() { lock.withLock { samples = [] } }
}

// MARK: - State

public enum TranscriptionState: Equatable, Sendable {
    case idle
    case loadingModel
    case ready
    case recording
    case paused
    case error(String)
}

// MARK: - TranscriptionService

@Observable
@MainActor
public final class TranscriptionService {

    // MARK: Published state (observed by views)
    public var state: TranscriptionState = .idle
    public var transcript: String = ""
    public var downloadProgress: Double = 0        // 0.0 – 1.0
    public var downloadStatusMessage: String = ""  // shown in the download page
    public var recordingError: String? = nil       // transient mic error, cleared after display

    public var meetingMode: Bool = true
    public let meetingCapture = MeetingAudioCapture()

    // MARK: Private
    nonisolated(unsafe) private var whisperKit: WhisperKit?
    private var streamTranscriber: AudioStreamTranscriber?
    private var recordingTask: Task<Void, Never>?
    nonisolated(unsafe) private var meetingObserver: Any?

    // Custom streaming: AVAudioEngine tap → buffer → WhisperKit transcription every ~5 s
    nonisolated(unsafe) private var audioEngine: AVAudioEngine?
    private let audioSampleBuffer = AudioSampleBuffer()
    private var streamingTask: Task<Void, Never>?

    // File-based recording fallback
    nonisolated(unsafe) private var audioRecorder: AVAudioRecorder?
    private var recordingURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("recapult_recording.wav")
    }

    public init() {
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }

        // Watch for meeting apps launching while Recapult is open and send a notification
        meetingObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundleID = app.bundleIdentifier,
                  let match = MeetingAudioCapture.knownMeetingApps.first(where: { $0.bundleID == bundleID })
            else { return }
            Task { @MainActor [weak self] in
                guard let self, self.state == .ready else { return }
                if !NSApp.isActive {
                    Self.sendMeetingNotification(appName: match.name)
                }
            }
        }
    }

    private static func sendMeetingNotification(appName: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(appName) meeting detected"
        content.body = "Tap to open Recapult and start recording"
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "meeting-detected",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - Variant mapping

    static func whisperKitVariant(for modelID: String) -> String {
        switch modelID {
        case "whisper-base":   return "openai_whisper-base"
        case "whisper-small":  return "openai_whisper-small"
        case "whisper-medium": return "openai_whisper-medium"
        default:               return "openai_whisper-base"
        }
    }

    // MARK: - Local model detection

    /// Returns the local folder URL if the model is already downloaded, nil otherwise.
    /// WhisperKit (via HubApi) downloads to ~/Documents/huggingface by default.
    public static func localModelFolder(for modelID: String) -> URL? {
        let variant = whisperKitVariant(for: modelID)
        let fm = FileManager.default
        // HubApi default: ~/Documents/huggingface/models/argmaxinc/whisperkit-coreml/<variant>
        let candidates: [URL] = [
            fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Documents/huggingface/models/argmaxinc/whisperkit-coreml")
                .appendingPathComponent(variant),
            // Legacy fallback: Application Support path used in older builds
            (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.homeDirectoryForCurrentUser)
                .appendingPathComponent("huggingface/models/argmaxinc/whisperkit-coreml")
                .appendingPathComponent(variant),
        ]
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    public static func isModelDownloaded(_ modelID: String) -> Bool {
        localModelFolder(for: modelID) != nil
    }

    // MARK: - Download & Load

    /// Two-phase setup:
    ///   If model already exists on disk: skip Phase 1, go straight to Phase 2.
    ///   Phase 1 (0→63 %): Real byte-level download progress from HuggingFace.
    ///   Phase 2 (63→100 %): CoreML compilation + model load, with status labels
    ///                        driven by WhisperKit's modelStateCallback and a slow
    ///                        ramp so the bar keeps moving.
    public func downloadAndLoad(modelID: String) async {
        guard state == .idle || state == .ready else { return }
        state = .loadingModel
        transcript = ""

        let variant = Self.whisperKitVariant(for: modelID)

        do {
            let folderURL: URL

            if let existingFolder = Self.localModelFolder(for: modelID) {
                // ── Model already on disk: skip download ───────────────────────
                downloadProgress = 0.65
                downloadStatusMessage = "Loading model…"
                folderURL = existingFolder
            } else {
                // ── Phase 1: Download model files ──────────────────────────────
                downloadProgress = 0.03
                downloadStatusMessage = "Downloading \(variant)…"

                // WhisperKit Progress reports file-count completion, not bytes within
                // each file, so fractionCompleted can sit unchanged for a long time.
                // This ramp nudges the bar forward (max 0.002/s) so it never looks frozen.
                let downloadRamp = Task { @MainActor [weak self] in
                    guard let self else { return }
                    while !Task.isCancelled && self.downloadProgress < 0.63 {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        guard !Task.isCancelled else { break }
                        self.downloadProgress = min(self.downloadProgress + 0.002, 0.63)
                    }
                }

                let downloaded = try await WhisperKit.download(variant: variant, progressCallback: { @Sendable [weak self] progress in
                    let mapped = 0.05 + min(progress.fractionCompleted, 1.0) * 0.58
                    let speedStr: String = {
                        guard let bps = progress.throughput, bps > 0 else { return "" }
                        let mbps = Double(bps) / 1_048_576
                        return mbps >= 1 ? String(format: " · %.1f MB/s", mbps) : String(format: " · %.0f KB/s", mbps * 1024)
                    }()
                    let etaStr: String = {
                        guard let eta = progress.estimatedTimeRemaining, eta > 0 else { return "" }
                        if eta >= 60 { return String(format: " · %dm %ds left", Int(eta) / 60, Int(eta) % 60) }
                        return String(format: " · %ds left", Int(eta))
                    }()
                    let msg = "Downloading…\(speedStr)\(etaStr)"
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.downloadProgress = max(self.downloadProgress, mapped)
                        self.downloadStatusMessage = msg
                    }
                })

                downloadRamp.cancel()
                downloadProgress = max(downloadProgress, 0.65)
                folderURL = downloaded
            }

            // ── Phase 2: CoreML compilation + load ─────────────────────────────
            downloadStatusMessage = "Compiling for Apple Neural Engine…"

            let kit = try await WhisperKit(
                modelFolder: folderURL.path,
                verbose: false,
                logLevel: .error,
                load: false,
                download: false
            )

            // Drive the status label and jump the bar forward on key state changes.
            kit.modelStateCallback = { [weak self] (_: ModelState?, newState: ModelState) in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch newState {
                    case .loading:
                        self.downloadStatusMessage = "Compiling for Apple Neural Engine…"
                        self.downloadProgress = max(self.downloadProgress, 0.68)
                    case .prewarming:
                        self.downloadStatusMessage = "Warming up model…"
                        self.downloadProgress = max(self.downloadProgress, 0.88)
                    case .loaded:
                        self.downloadStatusMessage = "Finishing up…"
                        self.downloadProgress = max(self.downloadProgress, 0.96)
                    default:
                        break
                    }
                }
            }

            // Slow ramp that caps at 0.90 so the .prewarming (0.88→) and .loaded (0.96→)
            // callbacks remain visually distinct. Also pulses the status label with elapsed
            // time so the user knows CoreML compilation is still running.
            let compileStart = Date()
            let compileRamp = Task { @MainActor [weak self] in
                guard let self else { return }
                while !Task.isCancelled && self.downloadProgress < 0.90 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    self.downloadProgress = min(self.downloadProgress + 0.005, 0.90)
                }
                // Keep elapsed-time label running after the bar plateaus.
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    guard !Task.isCancelled else { break }
                    let elapsed = Int(-compileStart.timeIntervalSinceNow)
                    let mins = elapsed / 60
                    let secs = elapsed % 60
                    let label = mins > 0
                        ? "Compiling… \(mins)m \(secs)s (first launch takes a few minutes)"
                        : "Compiling for Apple Neural Engine… \(secs)s"
                    self.downloadStatusMessage = label
                }
            }

            try await kit.loadModels()

            compileRamp.cancel()
            whisperKit = kit
            downloadProgress = 1.0
            downloadStatusMessage = ""
            state = .ready

        } catch {
            downloadProgress = 0
            downloadStatusMessage = ""
            state = .error("Could not load \(variant): \(error.localizedDescription)")
        }
    }

    // MARK: - Tap block factory

    /// Returns a tap block that is NOT actor-isolated. Must be static + nonisolated so
    /// the closure it returns inherits nonisolated isolation rather than @MainActor.
    /// Swift 6.2 infers closure isolation from the surrounding function; calling this
    /// from a @MainActor context still produces a nonisolated closure because the
    /// factory function itself is nonisolated.
    private nonisolated static func makeTapBlock(
        into buf: AudioSampleBuffer,
        hwFormat: AVAudioFormat,
        whisperFormat: AVAudioFormat,
        converter: AVAudioConverter
    ) -> (AVAudioPCMBuffer, AVAudioTime) -> Void {
        let ratio = whisperFormat.sampleRate / hwFormat.sampleRate
        return { avBuffer, _ in
            let outFrames = AVAudioFrameCount(Double(avBuffer.frameLength) * ratio + 1)
            guard let converted = AVAudioPCMBuffer(pcmFormat: whisperFormat,
                                                   frameCapacity: outFrames) else { return }
            var convError: NSError?
            converter.convert(to: converted, error: &convError) { _, outStatus in
                outStatus.pointee = .haveData
                return avBuffer
            }
            if convError == nil, converted.frameLength > 0,
               let ptr = converted.floatChannelData?[0] {
                buf.append(Array(UnsafeBufferPointer(start: ptr, count: Int(converted.frameLength))))
            }
        }
    }

    // MARK: - Recording

    /// Live transcription: taps AVAudioEngine in its native format, resamples to 16 kHz,
    /// and calls WhisperKit every ~5 seconds so the transcript updates in real time.
    public func startRecording() async {
        guard state == .ready, let kit = whisperKit else { return }

        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        guard micStatus == .authorized else {
            recordingError = "Microphone access denied. Open System Settings → Privacy & Security → Microphone and enable Recapult."
            return
        }

        transcript = ""
        audioSampleBuffer.reset()

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        // Use outputFormat(forBus:) consistently — no mixing with inputFormat sample rate.
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard let whisperFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ) else {
            recordingError = "Could not create audio format."
            return
        }

        guard let converter = AVAudioConverter(from: hwFormat, to: whisperFormat) else {
            recordingError = "Could not create audio converter (hw: \(hwFormat.sampleRate) Hz → 16 kHz)."
            return
        }

        // Build the tap block via the nonisolated factory so it doesn't inherit
        // @MainActor isolation and is safe to call from AVFAudio's realtime queue.
        let tapBlock = Self.makeTapBlock(
            into: audioSampleBuffer,
            hwFormat: hwFormat,
            whisperFormat: whisperFormat,
            converter: converter
        )
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: hwFormat, block: tapBlock)

        do {
            engine.prepare()
            try engine.start()
        } catch {
            recordingError = "Could not start audio engine: \(error.localizedDescription)"
            return
        }

        audioEngine = engine
        state = .recording

        // Transcription loop: every 5 seconds of captured audio, run Whisper on the full buffer.
        let windowSamples = 16_000 * 5   // 5-second chunks trigger a pass
        streamingTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)   // check every 3 s
                guard !Task.isCancelled else { break }

                let samples = self.audioSampleBuffer.all()
                guard samples.count >= windowSamples else { continue }

                do {
                    let results = try await kit.transcribe(
                        audioArray: samples,
                        decodeOptions: DecodingOptions(
                            verbose: false,
                            wordTimestamps: false,
                            compressionRatioThreshold: 2.4,
                            logProbThreshold: -1.0,
                            noSpeechThreshold: 0.6
                        )
                    )
                    let formatted = Self.formatWithTimestamps(results)
                    if !formatted.isEmpty {
                        await MainActor.run { self.transcript = formatted }
                    }
                } catch {
                    // non-fatal — try again next interval
                }
            }
        }
    }

    public func pauseRecording() async {
        guard state == .recording else { return }
        audioEngine?.pause()
        streamingTask?.cancel()
        state = .paused
    }

    public func resumeRecording() async {
        guard state == .paused else { return }
        do {
            try audioEngine?.start()
            state = .recording
            // restart the streaming task
            let kit = whisperKit
            let windowSamples = 16_000 * 5
            streamingTask = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    guard !Task.isCancelled, let kit else { break }
                    let samples = self.audioSampleBuffer.all()
                    guard samples.count >= windowSamples else { continue }
                    do {
                        let results = try await kit.transcribe(
                            audioArray: samples,
                            decodeOptions: DecodingOptions(verbose: false, wordTimestamps: false,
                                compressionRatioThreshold: 2.4, logProbThreshold: -1.0, noSpeechThreshold: 0.6)
                        )
                        let formatted = Self.formatWithTimestamps(results)
                        if !formatted.isEmpty { await MainActor.run { self.transcript = formatted } }
                    } catch {}
                }
            }
        } catch {
            recordingError = "Could not resume: \(error.localizedDescription)"
        }
    }

    /// Stops recording, cancels the streaming task, and does a final transcription pass.
    public func stopRecording() async {
        streamingTask?.cancel()
        streamingTask = nil

        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
        }

        if meetingMode, #available(macOS 14.2, *) { meetingCapture.cleanup() }

        if case .recording = state { state = .ready }
        if case .paused = state { state = .ready }

        // Final transcription pass over all captured audio
        guard let kit = whisperKit else { return }
        let samples = audioSampleBuffer.all()
        guard samples.count > 16_000 else { return }   // need at least 1 second

        state = .loadingModel
        downloadStatusMessage = "Transcribing…"
        do {
            let results = try await kit.transcribe(
                audioArray: samples,
                decodeOptions: DecodingOptions(verbose: false, wordTimestamps: false,
                    compressionRatioThreshold: 2.4, logProbThreshold: -1.0, noSpeechThreshold: 0.6)
            )
            let formatted = Self.formatWithTimestamps(results)
            if !formatted.isEmpty { transcript = formatted }
        } catch {
            recordingError = "Transcription failed: \(error.localizedDescription)"
        }
        downloadStatusMessage = ""
        state = .ready
    }
    
    // MARK: - Transcript formatting

    public static nonisolated func formatWithTimestamps(_ results: [TranscriptionResult]) -> String {
        results.flatMap { $0.segments }.compactMap { seg -> String? in
            let text = cleanTranscript(seg.text).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            let mins = Int(seg.start) / 60
            let secs = Int(seg.start) % 60
            return "[\(String(format: "%02d:%02d", mins, secs))] \(text)"
        }.joined(separator: "\n")
    }

    /// Strips Whisper special tokens (<|startoftranscript|>, <|0.00|>, <|endoftext|>, etc.)
    /// and normalises whitespace so the stored transcript is plain readable text.
    public static nonisolated func cleanTranscript(_ raw: String) -> String {
        var text = raw
        // Strip Whisper angle-bracket tokens: <|startoftranscript|>, <|0.00|>, etc.
        if let re = try? NSRegularExpression(pattern: #"<\|[^|>]+\|>"#) {
            text = re.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: ""
            )
        }
        // Strip Whisper no-speech / hallucination placeholders (regex handles surrounding whitespace)
        if let re = try? NSRegularExpression(pattern: #"\s*\(no speech detected\)\s*"#, options: .caseInsensitive) {
            text = re.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        }
        if let re = try? NSRegularExpression(pattern: #"\s*\[BLANK_AUDIO\]\s*"#, options: .caseInsensitive) {
            text = re.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        }
        return text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
