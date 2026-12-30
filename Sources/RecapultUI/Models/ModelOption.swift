import Foundation

// MARK: - ModelKind

public enum ModelKind: Hashable, Sendable {
    case local(directoryName: String, scriptFileName: String)
    case cloud(provider: CloudProvider, modelID: String)
}

// MARK: - CloudProvider

public enum CloudProvider: String, Hashable, Sendable, CaseIterable {
    case anthropic
    case openai

    public var displayName: String {
        switch self {
        case .anthropic: return "Anthropic"
        case .openai:    return "OpenAI"
        }
    }
}

// MARK: - ModelRole / ModelFamily

public enum ModelRole: String, CaseIterable, Sendable {
    case transcription
    case assistant
}

public enum ModelFamily: String, Sendable {
    case whisper
    case qwen
    case claude
    case gpt
}

// MARK: - ModelSource

public enum ModelSource: Hashable, Sendable {
    case direct(url: String, checksum: String?)
    case gated(modelPageURL: String, requirement: String)

    public var accessLabel: String {
        switch self {
        case .direct: return "Direct Download"
        case .gated:  return "License Gate"
        }
    }

    public var detail: String {
        switch self {
        case let .direct(_, checksum):
            if let checksum {
                return "Download inside Recapult, then verify SHA \(checksum.prefix(12))..."
            }
            return "Download inside Recapult without any extra browser steps."
        case let .gated(_, requirement):
            return requirement
        }
    }
}

// MARK: - ModelOption

public struct ModelOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let family: ModelFamily
    public let role: ModelRole
    public let kind: ModelKind
    public let source: ModelSource
    public let downloadSizeGB: Double
    public let installedSizeGB: Double
    public let memoryUseLabel: String
    public let speedLabel: String
    public let bestFor: String
    public let tradeoff: String
    public let pros: [String]
    public let cons: [String]
    public let minimumMemoryGB: Int
    public let minimumDiskGB: Int

    public func suitability(for machineProfile: MachineProfile) -> ModelSuitability {
        if machineProfile.memoryGB >= minimumMemoryGB + 8 && machineProfile.freeDiskGB >= minimumDiskGB + 10 {
            return .recommended
        }
        if machineProfile.memoryGB >= minimumMemoryGB && machineProfile.freeDiskGB >= minimumDiskGB {
            return .supported
        }
        return .constrained
    }
}

// MARK: - ModelSuitability

public enum ModelSuitability: Sendable {
    case recommended
    case supported
    case constrained

    public var title: String {
        switch self {
        case .recommended: return "Recommended"
        case .supported:   return "Works on This Mac"
        case .constrained: return "Heavy for This Mac"
        }
    }

    public var detail: String {
        switch self {
        case .recommended: return "Comfortable fit for near real-time use."
        case .supported:   return "Usable, but users may notice slower live updates."
        case .constrained: return "Likely slower, with higher battery and memory pressure."
        }
    }
}

// MARK: - MachineProfile

public struct MachineProfile: Sendable {
    public let memoryGB: Int
    public let freeDiskGB: Int

    public init(memoryGB: Int, freeDiskGB: Int) {
        self.memoryGB = memoryGB
        self.freeDiskGB = freeDiskGB
    }

    public static var current: MachineProfile {
        let bytesPerGB = 1_073_741_824.0
        let memoryGB = max(8, Int((Double(ProcessInfo.processInfo.physicalMemory) / bytesPerGB).rounded()))
        let freeDiskBytes = (try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())[.systemFreeSize] as? NSNumber)?
            .doubleValue ?? 0
        let freeDiskGB = max(0, Int((freeDiskBytes / bytesPerGB).rounded()))
        return MachineProfile(memoryGB: memoryGB, freeDiskGB: freeDiskGB)
    }
}

// MARK: - ModelCatalog

public enum ModelCatalog {

    // MARK: Transcription

    public static let transcriptionOptions: [ModelOption] = [
        ModelOption(
            id: "whisper-base",
            name: "Whisper Base",
            family: .whisper,
            role: .transcription,
            kind: .local(directoryName: "openai_whisper-base", scriptFileName: ""),
            source: .direct(
                url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin",
                checksum: "465707469ff3a37a2b9b8d8f89f2f99de7299dac"
            ),
            downloadSizeGB: 0.14,
            installedSizeGB: 0.14,
            memoryUseLabel: "~0.4 GB",
            speedLabel: "Fastest",
            bestFor: "Smaller download and broad compatibility",
            tradeoff: "Lower accuracy on accents, noisy rooms, and dense speech",
            pros: ["Tiny download", "Starts quickly", "Lightest RAM usage"],
            cons: ["More correction work", "Less robust in noise"],
            minimumMemoryGB: 8,
            minimumDiskGB: 1
        ),
        ModelOption(
            id: "whisper-small",
            name: "Whisper Small",
            family: .whisper,
            role: .transcription,
            kind: .local(directoryName: "openai_whisper-small", scriptFileName: ""),
            source: .direct(
                url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin",
                checksum: "55356645c2b361a969dfd0ef2c5a50d530afd8d5"
            ),
            downloadSizeGB: 0.47,
            installedSizeGB: 0.47,
            memoryUseLabel: "~0.9 GB",
            speedLabel: "Best balance",
            bestFor: "Near real-time transcription on most Apple Silicon Macs",
            tradeoff: "Bigger download than Base, but worth it for quality",
            pros: ["Noticeably better accuracy", "Still light enough for first launch", "Strong default for 16 GB Macs"],
            cons: ["Heavier than Base", "Not the strongest option for very noisy audio"],
            minimumMemoryGB: 12,
            minimumDiskGB: 2
        ),
        ModelOption(
            id: "whisper-medium",
            name: "Whisper Medium",
            family: .whisper,
            role: .transcription,
            kind: .local(directoryName: "openai_whisper-medium", scriptFileName: ""),
            source: .direct(
                url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium.bin",
                checksum: "fd9727b6e1217c2f614f9b698455c4ffd82463b4"
            ),
            downloadSizeGB: 1.5,
            installedSizeGB: 1.5,
            memoryUseLabel: "~2.1 GB",
            speedLabel: "Highest quality",
            bestFor: "Users who care more about accuracy than startup weight",
            tradeoff: "Much heavier for live transcription on lower-memory Macs",
            pros: ["Strongest transcript quality", "Better with accents and difficult audio"],
            cons: ["Large first download", "Higher battery and memory cost"],
            minimumMemoryGB: 16,
            minimumDiskGB: 4
        ),
    ]

    // MARK: Assistant

    public static let assistantOptions: [ModelOption] = [
        // Qwen3-4B — recommended default, works on 8 GB Macs
        ModelOption(
            id: "qwen3-4b",
            name: "Qwen3 4B",
            family: .qwen,
            role: .assistant,
            kind: .local(directoryName: "Qwen3-4B-4bit", scriptFileName: "qwen_server.py"),
            source: .direct(
                url: "https://huggingface.co/mlx-community/Qwen3-4B-4bit",
                checksum: nil
            ),
            downloadSizeGB: 2.3,
            installedSizeGB: 2.3,
            memoryUseLabel: "~4–5 GB",
            speedLabel: "Fast",
            bestFor: "Summaries, cleanup, and Q&A on most Macs",
            tradeoff: "Runs locally — no internet or API key needed",
            pros: ["Works on 8 GB Macs", "Fast responses", "Small download"],
            cons: ["Requires one-time setup"],
            minimumMemoryGB: 8,
            minimumDiskGB: 4
        ),
        // Claude Haiku 5.5 — fast Anthropic cloud model
        ModelOption(
            id: "claude-haiku",
            name: "Claude Haiku 5.5",
            family: .claude,
            role: .assistant,
            kind: .cloud(provider: .anthropic, modelID: "claude-haiku-5-5"),
            source: .direct(url: "", checksum: nil),
            downloadSizeGB: 0, installedSizeGB: 0,
            memoryUseLabel: "Cloud",
            speedLabel: "Fast",
            bestFor: "Summaries and Q&A via Anthropic API — no local download",
            tradeoff: "Requires internet and Anthropic API key. Transcript sent to Anthropic.",
            pros: ["No download needed", "Fast and high quality", "Works on any Mac"],
            cons: ["Requires API key", "Transcript leaves device"],
            minimumMemoryGB: 0, minimumDiskGB: 0
        ),
        // GPT-4o Mini — fast OpenAI cloud model
        ModelOption(
            id: "gpt-4o-mini",
            name: "GPT-4o Mini",
            family: .gpt,
            role: .assistant,
            kind: .cloud(provider: .openai, modelID: "gpt-4o-mini"),
            source: .direct(url: "", checksum: nil),
            downloadSizeGB: 0, installedSizeGB: 0,
            memoryUseLabel: "Cloud",
            speedLabel: "Fast",
            bestFor: "Summaries and Q&A via OpenAI API — no local download",
            tradeoff: "Requires internet and OpenAI API key. Transcript sent to OpenAI.",
            pros: ["No download needed", "Fast and high quality", "Works on any Mac"],
            cons: ["Requires API key", "Transcript leaves device"],
            minimumMemoryGB: 0, minimumDiskGB: 0
        ),
    ]

    // MARK: Defaults

    public static func defaultTranscriptionOption(for machineProfile: MachineProfile) -> ModelOption {
        if machineProfile.memoryGB >= 16 && machineProfile.freeDiskGB >= 4 {
            return transcriptionOptions[1]
        }
        return transcriptionOptions[0]
    }

    /// Returns the recommended assistant model for the given machine, or nil if the Mac is underpowered.
    public static func defaultAssistantOption(for machineProfile: MachineProfile) -> ModelOption? {
        guard machineProfile.memoryGB >= 8 && machineProfile.freeDiskGB >= 4 else { return nil }
        return assistantOptions.first { $0.id == "qwen3-4b" }
    }
}
