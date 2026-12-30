import Foundation

@Observable
@MainActor
public final class CloudAIService: AssistantService {

    private let provider: CloudProvider
    private let modelID: String

    public init(provider: CloudProvider, modelID: String) {
        self.provider = provider
        self.modelID = modelID
        super.init()
        refreshState()
    }

    public func refreshState() {
        state = apiKey.isEmpty ? .unavailable : .idle
    }

    private var apiKey: String {
        APIKeyStore.key(for: "apiKey.\(provider.rawValue)")
    }

    // MARK: - Summary

    public override func analyze(transcript: String) async -> SummaryResult? {
        refreshState()
        guard state != .unavailable, !transcript.isEmpty else { return nil }
        var full = ""
        await analyzeStreaming(transcript: transcript) { token in full += token }
        return SummaryResult(title: nil, summary: full)
    }

    public override func analyzeStreaming(
        transcript: String,
        onToken: @escaping @MainActor (String) -> Void
    ) async {
        refreshState()
        guard state != .unavailable, !transcript.isEmpty else { return }
        state = .generating
        let messages: [[String: Any]] = [["role": "user", "content": summaryPrompt(transcript)]]
        do {
            try await streamRequest(messages: messages, maxTokens: 2000, onToken: onToken)
            state = .idle
        } catch {
            state = .error(error.localizedDescription)
        }
    }

    // MARK: - Chat

    public override func ask(
        transcript: String,
        history: [ChatTurn],
        question: String
    ) async -> String? {
        refreshState()
        guard state != .unavailable, !transcript.isEmpty else { return nil }
        state = .generating
        streamingText = ""
        let messages = chatMessages(transcript: transcript, history: history, question: question)
        var full = ""
        do {
            try await streamRequest(messages: messages, maxTokens: 600) { [weak self] token in
                full += token
                self?.streamingText += token
            }
            state = .idle
            streamingText = ""
            return full
        } catch {
            state = .error(error.localizedDescription)
            streamingText = ""
            return nil
        }
    }

    // MARK: - SSE Streaming

    private func streamRequest(
        messages: [[String: Any]],
        maxTokens: Int,
        onToken: @escaping @MainActor (String) -> Void
    ) async throws {
        switch provider {
        case .anthropic: try await streamAnthropic(messages: messages, maxTokens: maxTokens, onToken: onToken)
        case .openai:    try await streamOpenAI(messages: messages, maxTokens: maxTokens, onToken: onToken)
        }
    }

    private func streamAnthropic(
        messages: [[String: Any]],
        maxTokens: Int,
        onToken: @escaping @MainActor (String) -> Void
    ) async throws {
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.setValue(apiKey,         forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01",   forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            // The extra room is for thinking, which counts against max_tokens.
            "model": modelID, "max_tokens": maxTokens + 4000, "stream": true, "messages": messages,
            "output_config": ["effort": "low"]
        ])

        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        if let r = response as? HTTPURLResponse, r.statusCode != 200 {
            throw CloudError.httpError(r.statusCode)
        }

        for try await line in bytes.lines {
            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))
            guard payload != "[DONE]",
                  let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let delta = json["delta"] as? [String: Any]
            else { continue }
            if (delta["stop_reason"] as? String) == "refusal" { throw CloudError.refused }
            guard (delta["type"] as? String) == "text_delta",
                  let text = delta["text"] as? String
            else { continue }
            await onToken(text)
        }
    }

    private func streamOpenAI(
        messages: [[String: Any]],
        maxTokens: Int,
        onToken: @escaping @MainActor (String) -> Void
    ) async throws {
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/chat/completions")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)",  forHTTPHeaderField: "Authorization")
        req.setValue("application/json",  forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": modelID, "max_tokens": maxTokens, "stream": true, "messages": messages
        ])

        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        if let r = response as? HTTPURLResponse, r.statusCode != 200 {
            throw CloudError.httpError(r.statusCode)
        }

        for try await line in bytes.lines {
            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))
            guard payload != "[DONE]",
                  let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any],
                  let text = delta["content"] as? String
            else { continue }
            await onToken(text)
        }
    }

    // MARK: - Prompts

    private func summaryPrompt(_ transcript: String) -> String {
        """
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
    }

    private func chatMessages(transcript: String, history: [ChatTurn], question: String) -> [[String: Any]] {
        let systemContent: String
        if transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            systemContent = "You are Alex, a meeting assistant inside Recapult. There is no transcript yet — the user has not recorded a session. Politely tell them to record a meeting or voice session first, then you can help. Do not answer any other questions."
        } else {
            systemContent = "You are Alex, a meeting assistant inside Recapult. You have access ONLY to the transcript below. Answer questions strictly based on its content. If a question cannot be answered from the transcript, say so — do not use outside knowledge or answer unrelated questions.\n\nTranscript:\n\(transcript)"
        }
        var msgs: [[String: Any]] = [
            ["role": "user",      "content": systemContent],
            ["role": "assistant", "content": transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "There's no transcript yet. Please record a session first and I'll be able to help."
                : "I've read the transcript and I'm ready to help. What would you like to know?"]
        ]
        for turn in history {
            msgs.append(["role": "user",      "content": turn.question])
            msgs.append(["role": "assistant", "content": turn.answer])
        }
        msgs.append(["role": "user", "content": question])
        return msgs
    }
}

// MARK: - CloudError

private enum CloudError: Error, LocalizedError {
    case unsupportedProvider
    case httpError(Int)
    case refused

    var errorDescription: String? {
        switch self {
        case .unsupportedProvider: return "Provider not supported"
        case .refused: return "The model declined this request"
        case .httpError(let code): return "API error \(code) — check your API key"
        }
    }
}
