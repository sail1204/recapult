import Foundation
import Observation

// MARK: - AssistantServiceState

public enum AssistantServiceState: Equatable, Sendable {
    case unavailable
    case idle
    case starting
    case generating
    case error(String)

    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.unavailable, .unavailable), (.idle, .idle),
             (.starting, .starting), (.generating, .generating): return true
        case (.error(let a), .error(let b)): return a == b
        default: return false
        }
    }
}

// MARK: - AssistantService

/// Abstract base class for all AI assistant backends (local models and cloud APIs).
/// Subclass this to add new backends; views only interact with this type.
@Observable
@MainActor
public class AssistantService {

    public struct SummaryResult {
        public let title: String?
        public let summary: String
    }

    public struct ChatTurn {
        public let question: String
        public let answer: String
    }

    public internal(set) var state: AssistantServiceState = .unavailable
    public internal(set) var streamingText: String = ""

    public init() {}

    public func analyze(transcript: String) async -> SummaryResult? { nil }
    public func analyzeStreaming(transcript: String, onToken: @escaping @MainActor (String) -> Void) async {
        guard let result = await analyze(transcript: transcript) else { return }
        await MainActor.run { onToken(result.summary) }
    }
    public func ask(transcript: String, history: [ChatTurn], question: String) async -> String? { nil }
}
