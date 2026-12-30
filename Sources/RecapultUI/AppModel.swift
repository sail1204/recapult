import Foundation
import Observation

@Observable
@MainActor
public final class AppModel {
    public let machineProfile: MachineProfile
    public let transcriptionOptions = ModelCatalog.transcriptionOptions
    public let assistantOptions = ModelCatalog.assistantOptions
    public let modelStoragePath = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Recapult/Models")
        .path
    public let transcriptionService = TranscriptionService()

    public var selectedAssistantModelID: ModelOption.ID?
    private var serviceCache: [String: AssistantService] = [:]
    // Incremented whenever an API key is saved/cleared or a local model finishes downloading;
    // views that call isInstalled() track this so they re-render immediately.
    private(set) var apiKeyChangeToken: Int = 0

    public private(set) var assistantDownload: LocalModelDownloadService? = nil
    public private(set) var downloadingModelID: ModelOption.ID? = nil

    public init(machineProfile: MachineProfile = .current) {
        self.machineProfile = machineProfile
        self.selectedAssistantModelID = UserDefaults.standard.string(forKey: "selectedAssistantModelID")
    }

    // Always auto-selected based on machine — users don't choose this.
    public var selectedTranscriptionModel: ModelOption {
        ModelCatalog.defaultTranscriptionOption(for: machineProfile)
    }

    public var selectedTranscriptionModelID: ModelOption.ID {
        selectedTranscriptionModel.id
    }

    public var selectedAssistantModel: ModelOption? {
        guard let selectedAssistantModelID else { return nil }
        return assistantOptions.first(where: { $0.id == selectedAssistantModelID })
    }

    public var activeAssistantService: AssistantService? {
        guard let model = selectedAssistantModel else { return nil }
        // Model is mid-download — don't vend a service on an incomplete model
        if downloadingModelID == model.id { return nil }
        if serviceCache[model.id] == nil {
            switch model.kind {
            case .local(let dirName, let scriptFile):
                serviceCache[model.id] = LocalAIService(
                    modelPath: Self.localPath(directoryName: dirName),
                    scriptFileName: scriptFile
                )
            case .cloud(let provider, let modelID):
                serviceCache[model.id] = CloudAIService(provider: provider, modelID: modelID)
            }
        }
        // Refresh cloud service state in case API key was added/removed
        if case .cloud = model.kind {
            (serviceCache[model.id] as? CloudAIService)?.refreshState()
        }
        return serviceCache[model.id]
    }

    /// Call after saving or clearing an API key so cloud services re-check availability
    /// and views that call isInstalled() re-render immediately.
    public func onAPIKeySaved() {
        for key in serviceCache.keys {
            if let model = assistantOptions.first(where: { $0.id == key }),
               case .cloud = model.kind {
                serviceCache.removeValue(forKey: key)
            }
        }
        apiKeyChangeToken += 1
    }

    public func selectAssistantModel(_ id: ModelOption.ID?) {
        selectedAssistantModelID = id
        UserDefaults.standard.set(id, forKey: "selectedAssistantModelID")
    }

    public func downloadLocalModel(_ model: ModelOption) {
        guard case .local(let dir, _) = model.kind else { return }
        guard assistantDownload?.state != .downloading,
              assistantDownload?.state != .fetching else { return }
        selectAssistantModel(model.id)
        let svc = LocalModelDownloadService(
            repoID: "mlx-community/Qwen3-4B-4bit",
            destination: Self.localPath(directoryName: dir)
        )
        assistantDownload = svc
        downloadingModelID = model.id
        Task {
            await svc.start()
            if svc.state == .complete {
                apiKeyChangeToken += 1
                downloadingModelID = nil
            }
        }
    }

    public static func localPath(directoryName: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Recapult/Models/\(directoryName)")
    }

    public func isInstalled(_ model: ModelOption) -> Bool {
        // Touch apiKeyChangeToken so any view rendering this re-renders when a key is saved/cleared.
        _ = apiKeyChangeToken
        switch model.kind {
        case .local(let dirName, _):
            let url = Self.localPath(directoryName: dirName)
            guard let contents = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return false }
            return contents.contains { $0.hasSuffix(".safetensors") }
        case .cloud(let provider, _):
            return !APIKeyStore.key(for: "apiKey.\(provider.rawValue)").isEmpty
        }
    }

    public var recommendedAssistantModel: ModelOption? {
        ModelCatalog.defaultAssistantOption(for: machineProfile)
    }

    public var totalDownloadSize: String {
        Self.formattedGigabytes(selectedModels.reduce(0) { $0 + $1.downloadSizeGB })
    }

    public var totalDiskFootprint: String {
        Self.formattedGigabytes(selectedModels.reduce(0) { $0 + $1.installedSizeGB })
    }

    public var selectedModels: [ModelOption] {
        [selectedTranscriptionModel] + (selectedAssistantModel.map { [$0] } ?? [])
    }

    public var machineSummary: String {
        "\(machineProfile.memoryGB) GB unified memory, \(machineProfile.freeDiskGB) GB free disk"
    }

    public var setupSummary: String {
        if let selectedAssistantModel {
            return "Recapult will download \(selectedTranscriptionModel.name) for transcription plus \(selectedAssistantModel.name) for AI tools."
        }

        return "Recapult will download \(selectedTranscriptionModel.name) for transcription. An AI assistant can be added later."
    }

    public static func formattedGigabytes(_ value: Double) -> String {
        if value >= 10 {
            return String(format: "%.0f GB", value)
        }

        return String(format: "%.1f GB", value)
    }
}
