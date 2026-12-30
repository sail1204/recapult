import Foundation

/// Generic local AI backend. Launches a Python mlx-lm server as a subprocess,
/// communicating via stdin/stdout JSON. Pass any model path and server script —
/// one instance handles one loaded model at a time.
@MainActor
public final class LocalAIService: AssistantService {

    // MARK: - Init

    public init(modelPath: URL, scriptFileName: String) {
        self.modelPath = modelPath
        self.scriptFileName = scriptFileName
        super.init()
        state = isModelInstalled ? .idle : .unavailable
    }

    // MARK: - Private state

    private let modelPath: URL
    private let scriptFileName: String
    private var serverProcess: Process?
    private var serverStdin: FileHandle?
    private var stderrHandle: FileHandle?
    private var lineBuffer = ""
    private var pendingContinuation: CheckedContinuation<String?, Never>?
    private var tokenCallback: ((String) -> Void)?

    private var isModelInstalled: Bool {
        guard FileManager.default.fileExists(atPath: modelPath.path) else { return false }
        return (try? FileManager.default.contentsOfDirectory(atPath: modelPath.path))?.isEmpty == false
    }

    // MARK: - Public API

    public override func analyze(transcript: String) async -> SummaryResult? {
        guard state != .unavailable, !transcript.isEmpty else { return nil }
        if !isServerRunning { guard await startServer() else { return nil } }
        guard let raw = await sendRequest(transcript: transcript) else { return nil }
        return Self.parse(raw)
    }

    public override func analyzeStreaming(
        transcript: String,
        onToken: @escaping @MainActor (String) -> Void
    ) async {
        guard state != .unavailable, !transcript.isEmpty else { return }
        if !isServerRunning { guard await startServer() else { return } }
        tokenCallback = { token in Task { @MainActor in onToken(token) } }
        defer { tokenCallback = nil }
        _ = await sendRequest(transcript: transcript)
    }

    public override func ask(transcript: String, history: [ChatTurn], question: String) async -> String? {
        guard state != .unavailable, !transcript.isEmpty else { return nil }
        if !isServerRunning { guard await startServer() else { return nil } }
        return await sendAsk(transcript: transcript, history: history, question: question)
    }

    // MARK: - Parsing

    private static func parse(_ raw: String) -> SummaryResult {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var title: String? = nil
        var summary = text

        if text.hasPrefix("# "), let nl = text.firstIndex(of: "\n") {
            // New markdown format: # Title\n\n**TL;DR:**...
            title = String(text[text.index(text.startIndex, offsetBy: 2)..<nl])
                .trimmingCharacters(in: .whitespaces)
            summary = String(text[text.index(after: nl)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let titleRange = text.range(of: "TITLE:", options: .caseInsensitive) {
            // Legacy format
            let afterTitle = text[titleRange.upperBound...].trimmingCharacters(in: .whitespaces)
            let titleLine = afterTitle.components(separatedBy: "\n").first ?? ""
            title = titleLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if title?.isEmpty == true { title = nil }
            if let summaryRange = text.range(of: "SUMMARY:", options: .caseInsensitive) {
                summary = String(text[summaryRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                summary = text.components(separatedBy: "\n").dropFirst()
                    .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } else if let summaryRange = text.range(of: "SUMMARY:", options: .caseInsensitive) {
            summary = String(text[summaryRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return SummaryResult(title: title, summary: summary)
    }

    // MARK: - Server lifecycle

    private var isServerRunning: Bool { serverProcess?.isRunning == true }

    private func startServer() async -> Bool {
        state = .starting

        let proc = Process()
        proc.executableURL = executableURL
        proc.arguments = executableArguments
        proc.qualityOfService = .userInitiated

        let stdinPipe  = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput  = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError  = stderrPipe

        do { try proc.run() } catch {
            state = .error("Could not launch Python: \(error.localizedDescription)")
            return false
        }

        // When the process exits, resolve any pending continuation so callers don't hang.
        proc.terminationHandler = { [weak self] p in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.serverProcess = nil
                self.stderrHandle = nil
                if let cont = self.pendingContinuation {
                    self.pendingContinuation = nil
                    let reason = p.terminationReason == .uncaughtSignal
                        ? "Qwen server crashed (signal \(p.terminationStatus)) — tap Retry"
                        : "Qwen server stopped (exit \(p.terminationStatus)) — tap Retry"
                    self.state = .error(reason)
                    cont.resume(returning: nil)
                }
            }
        }

        serverProcess = proc
        serverStdin   = stdinPipe.fileHandleForWriting
        stderrHandle  = stderrPipe.fileHandleForReading

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] fh in
            let data = fh.availableData
            guard !data.isEmpty, let str = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor [weak self] in self?.handleStdoutData(str) }
        }

        final class StartupState: @unchecked Sendable {
            var resolved = false
            var buf = ""
        }
        let startup = StartupState()

        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            stderrPipe.fileHandleForReading.readabilityHandler = { fh in
                let data = fh.availableData
                guard let str = String(data: data, encoding: .utf8), !str.isEmpty else { return }
                guard !startup.resolved else {
                    NSLog("[Qwen stderr] %@", str.trimmingCharacters(in: .whitespacesAndNewlines))
                    return
                }
                startup.buf += str
                if startup.buf.contains("READY") {
                    startup.resolved = true
                    Task { @MainActor in self.state = .idle; cont.resume(returning: true) }
                } else if startup.buf.contains("ERROR") {
                    startup.resolved = true
                    fh.readabilityHandler = nil
                    let msg = startup.buf.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task { @MainActor in self.state = .error(msg); cont.resume(returning: false) }
                }
            }
            Task {
                try? await Task.sleep(nanoseconds: 180_000_000_000)
                guard !startup.resolved else { return }
                startup.resolved = true
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                Task { @MainActor in
                    self.state = .error("Model timed out loading")
                    proc.terminate()
                    cont.resume(returning: false)
                }
            }
        }
    }

    // MARK: - Ask

    private func sendAsk(transcript: String, history: [ChatTurn], question: String) async -> String? {
        state = .generating

        let systemContent: String
        if transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            systemContent = "You are Alex, a meeting assistant inside Recapult. There is no transcript yet — the user has not recorded a session. Politely tell them to record a meeting or voice session first, then you can help. Do not answer any other questions."
        } else {
            systemContent = "You are Alex, a meeting assistant inside Recapult. You have access ONLY to the transcript below. Answer questions strictly based on its content. If a question cannot be answered from the transcript, say so — do not use outside knowledge or answer unrelated questions.\n\nTranscript:\n\(transcript)"
        }
        var messages: [[String: Any]] = [
            ["role": "user", "content": systemContent],
            ["role": "assistant", "content": transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "There's no transcript yet. Please record a session first and I'll be able to help."
                : "I've read the transcript and I'm ready to help. What would you like to know?"]
        ]
        for turn in history {
            messages.append(["role": "user",      "content": turn.question])
            messages.append(["role": "assistant", "content": turn.answer])
        }
        messages.append(["role": "user", "content": question])

        let payload: [String: Any] = ["messages": messages, "max_tokens": 600, "temp": 0.4, "stream": true]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let line = String(data: data, encoding: .utf8) else { state = .idle; return nil }

        streamingText = ""
        return await withCheckedContinuation { cont in
            pendingContinuation = cont
            serverStdin?.write(Data((line + "\n").utf8))
        }
    }

    // MARK: - Summary request

    private func sendRequest(transcript: String) async -> String? {
        state = .generating

        let content = """
        You are an expert meeting summarization assistant.

        Step 1 — Identify the session type: Read the transcript and determine what kind of meeting or conversation this is (e.g. standup, product brainstorm, 1-on-1, client call, design review, retrospective, interview, sales call, casual discussion, or something else).

        Step 2 — Choose your structure: Based on the session type, select only the sections that are actually relevant and have meaningful content. Do not use a fixed template. Examples of sections you might use (pick what fits the content):
        - TL;DR / Executive Summary
        - Key Decisions
        - Action Items (owner and due date if mentioned)
        - Open Questions / Follow-ups
        - Key Themes Discussed
        - Risks or Blockers
        - Next Steps
        - Feedback or Concerns
        - Agreements Reached
        - Context / Background

        Step 3 — Write the summary using only the sections you chose.

        Rules:
        - First line must be a descriptive title: # [3–7 words capturing the main topic, no generic phrases like "Meeting Summary"]
        - Do not invent facts, owners, dates, or decisions not in the transcript.
        - Omit any section that has nothing meaningful to report — do not pad.
        - If the session is short or informal, the summary can be short too.
        - Use concise, clear language. Remove filler and repetition.
        - If something is ambiguous, label it as ambiguous.

        Transcript:
        \(transcript)
        """

        let messages: [[String: Any]] = [["role": "user", "content": content]]
        let payload: [String: Any] = ["messages": messages, "max_tokens": 2000, "temp": 0.4, "stream": true]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let line = String(data: data, encoding: .utf8) else { state = .idle; return nil }

        return await withCheckedContinuation { cont in
            pendingContinuation = cont
            serverStdin?.write(Data((line + "\n").utf8))
        }
    }

    // MARK: - stdout handling

    private func handleStdoutData(_ str: String) {
        lineBuffer += str
        while let newlineIdx = lineBuffer.firstIndex(of: "\n") {
            let line = String(lineBuffer[lineBuffer.startIndex..<newlineIdx])
            lineBuffer = String(lineBuffer[lineBuffer.index(after: newlineIdx)...])
            processLine(line.trimmingCharacters(in: .whitespaces))
        }
    }

    private func processLine(_ line: String) {
        guard !line.isEmpty,
              let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }

        if let partial = json["partial"] as? String {
            if let cb = tokenCallback {
                cb(partial)
            } else {
                streamingText += partial
            }
        } else if let text = json["text"] as? String {
            state = .idle
            streamingText = ""
            pendingContinuation?.resume(returning: text)
            pendingContinuation = nil
        } else if let error = json["error"] as? String {
            state = .error("AI: \(error)")
            streamingText = ""
            pendingContinuation?.resume(returning: nil)
            pendingContinuation = nil
        }
    }

    // MARK: - Helpers

    // MARK: - Executable resolution
    //
    // Preferred: bundled frozen binary at Contents/MacOS/qwen_server (no Python needed).
    // Fallback: python3 + script — used for local `swift run` development.

    private var executableURL: URL {
        // Bundled frozen binary (production app)
        let binaryName = scriptFileName.replacingOccurrences(of: ".py", with: "")
        if let bundled = Bundle.main.url(forAuxiliaryExecutable: binaryName) {
            return bundled
        }
        // Dev fallback: python3 interpreter
        let python = [
            "/Library/Frameworks/Python.framework/Versions/3.12/bin/python3",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "/usr/bin/python3",
        ].first { FileManager.default.fileExists(atPath: $0) } ?? "/usr/bin/python3"
        return URL(fileURLWithPath: python)
    }

    private var executableArguments: [String] {
        // If we're using the frozen binary, only the model path is needed
        if Bundle.main.url(forAuxiliaryExecutable: scriptFileName.replacingOccurrences(of: ".py", with: "")) != nil {
            return [modelPath.path]
        }
        // Dev: python3 <script> <model>
        let scriptDir: URL
        if let bundled = Bundle.main.url(forResource: scriptFileName, withExtension: nil, subdirectory: "scripts") {
            scriptDir = bundled
        } else {
            scriptDir = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("scripts/\(scriptFileName)")
        }
        return [scriptDir.path, modelPath.path]
    }
}
