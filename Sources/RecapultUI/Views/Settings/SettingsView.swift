import SwiftUI

public struct SettingsView: View {
    @Bindable var appModel: AppModel

    public init(appModel: AppModel) {
        self.appModel = appModel
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                machineSummaryBar
                aiAssistantSection
                storageSection
                cloudAPISection
            }
            .padding(28)
        }
        .background(DS.bgPage)
        .frame(width: 620)
        .frame(minHeight: 500)
    }

    // MARK: - Machine Summary

    private var machineSummaryBar: some View {
        HStack(spacing: 14) {
            Image(systemName: "memorychip")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.secondary)
            Text(appModel.machineSummary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(DS.bgSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - AI Assistant

    private var aiAssistantSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("AI Assistant", icon: "sparkles")

            Text("Use an offline model or enter an API key to use cloud AI.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 8) {
                ForEach(appModel.assistantOptions) { model in
                    let isDownloading = appModel.downloadingModelID == model.id
                    let downloadProgress: Double? = isDownloading ? appModel.assistantDownload?.progress : nil
                    AssistantModelRow(
                        model: model,
                        isInstalled: appModel.isInstalled(model),
                        isSelected: appModel.selectedAssistantModelID == model.id,
                        suitability: model.suitability(for: appModel.machineProfile),
                        downloadProgress: downloadProgress
                    ) {
                        if case .cloud = model.kind {
                            appModel.selectAssistantModel(model.id)
                        } else {
                            appModel.downloadLocalModel(model)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Storage

    private var storageSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("Storage", icon: "internaldrive")

            let modelID = appModel.selectedTranscriptionModelID
            let isDownloaded = TranscriptionService.isModelDownloaded(modelID)
            let modelName = appModel.selectedTranscriptionModel.name

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(modelName)
                        .font(.headline)
                    Text(isDownloaded ? "Downloaded · \(appModel.selectedTranscriptionModel.memoryUseLabel)" : "Not downloaded")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(16)
            .background(DS.bgSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(DS.borderDefault, lineWidth: 1))
        }
    }

    // MARK: - Cloud APIs

    private var cloudAPISection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("Cloud AI APIs", icon: "cloud")

            Text("Optional. When configured, Recapult can use cloud models for faster, higher-quality responses. Your transcripts will be sent to the selected provider.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 8) {
                APIKeyRow(
                    provider: "Claude",
                    subtitle: "Anthropic · claude-haiku-5-5",
                    icon: "a.circle.fill",
                    iconColor: Color(red: 0.82, green: 0.58, blue: 0.42),
                    keyName: "apiKey.anthropic"
                ) { appModel.onAPIKeySaved() }
                APIKeyRow(
                    provider: "OpenAI",
                    subtitle: "OpenAI · gpt-4o-mini",
                    icon: "o.circle.fill",
                    iconColor: Color(red: 0.10, green: 0.10, blue: 0.10),
                    keyName: "apiKey.openai"
                ) { appModel.onAPIKeySaved() }
            }
        }
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
        }
    }
}

// MARK: - API Key Row

private struct APIKeyRow: View {
    let provider: String
    let subtitle: String
    let icon: String
    let iconColor: Color
    let keyName: String
    let onKeySaved: () -> Void

    @State private var keyInput: String = ""
    @State private var isRevealed: Bool = false
    @State private var saved: Bool = false

    private var storedKey: String { APIKeyStore.key(for: keyName) }
    private var isConfigured: Bool { !storedKey.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header row
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(iconColor)
                    .frame(width: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text(provider)
                        .font(.headline)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isConfigured {
                    Label("Configured", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.green.opacity(0.10), in: Capsule())
                } else {
                    Text("Not configured")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.08), in: Capsule())
                }
            }

            // Key input row
            HStack(spacing: 8) {
                Group {
                    if isRevealed {
                        TextField("Paste API key…", text: $keyInput)
                    } else {
                        SecureField("Paste API key…", text: $keyInput)
                    }
                }
                .textFieldStyle(.plain)
                .font(.system(.subheadline, design: .monospaced))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(DS.bgPage, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(DS.borderDefault, lineWidth: 1))

                Button {
                    isRevealed.toggle()
                } label: {
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                        .foregroundStyle(.secondary)
                        .frame(width: 28)
                }
                .buttonStyle(.plain)
                .help(isRevealed ? "Hide key" : "Reveal key")

                Button(saved ? "Saved" : "Save") {
                    guard APIKeyStore.save(keyInput, for: keyName) else { return }
                    onKeySaved()
                    saved = true
                    Task {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        saved = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(saved ? DS.success : DS.accent)
                .controlSize(.small)
                .disabled(keyInput.trimmingCharacters(in: .whitespaces).isEmpty)

                if isConfigured {
                    Button("Clear") {
                        APIKeyStore.delete(keyName)
                        keyInput = ""
                        onKeySaved()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .foregroundStyle(.red)
                }
            }
        }
        .padding(16)
        .background(DS.bgSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(DS.borderDefault, lineWidth: 1))
        .onAppear {
            keyInput = storedKey
        }
    }
}

// MARK: - Assistant Model Row

private struct AssistantModelRow: View {
    let model: ModelOption
    let isInstalled: Bool
    let isSelected: Bool
    let suitability: ModelSuitability
    let downloadProgress: Double?
    let onSelect: () -> Void

    private var isCloud: Bool {
        if case .cloud = model.kind { return true }
        return false
    }

    private var installPath: String? {
        guard case .local(let dir, _) = model.kind else { return nil }
        return AppModel.localPath(directoryName: dir).path
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Circle()
                .fill(isInstalled ? Color.green : Color.secondary.opacity(0.3))
                .frame(width: 9, height: 9)
                .padding(.top, 5)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(model.name)
                        .font(.headline)

                    if isSelected {
                        Text("Active")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(DS.accentLight, in: Capsule())
                            .foregroundStyle(DS.accentDark)
                    }

                    if isCloud {
                        Label(isInstalled ? "API key set" : "API key required",
                              systemImage: isInstalled ? "key.fill" : "key")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isInstalled ? .green : .secondary)
                            .labelStyle(.titleAndIcon)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(isInstalled ? Color.green.opacity(0.10) : Color.secondary.opacity(0.08), in: Capsule())
                    } else if isInstalled {
                        Label("Installed", systemImage: "checkmark.seal.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                            .labelStyle(.titleAndIcon)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Color.green.opacity(0.10), in: Capsule())
                    } else {
                        Text("Not installed")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.08), in: Capsule())
                    }

                    if !isCloud {
                        switch suitability {
                        case .recommended:
                            Text("Recommended")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Color.green.opacity(0.12), in: Capsule())
                                .foregroundStyle(.green)
                        case .constrained:
                            Text("Heavy for this Mac")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Color.orange.opacity(0.12), in: Capsule())
                                .foregroundStyle(.orange)
                        case .supported:
                            EmptyView()
                        }
                    }
                }

                Text(model.bestFor)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                if isCloud {
                    HStack(spacing: 12) {
                        infoChip("cloud", "Cloud API")
                        infoChip("speedometer", model.speedLabel)
                    }
                    if !isInstalled {
                        Text("Add API key in the Cloud AI APIs section below")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 2)
                    }
                } else {
                    HStack(spacing: 12) {
                        infoChip("arrow.down.circle", AppModel.formattedGigabytes(model.downloadSizeGB))
                        infoChip("memorychip", model.memoryUseLabel)
                    }
                    if isInstalled, let path = installPath {
                        HStack(spacing: 5) {
                            Image(systemName: "internaldrive.fill")
                                .font(.caption2).foregroundStyle(.tertiary)
                            Text(path)
                                .font(.caption.monospaced()).foregroundStyle(.tertiary)
                                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        }
                        .padding(.top, 2)
                    } else if !isInstalled {
                        if let prog = downloadProgress {
                            Text("Downloading… \(Int(prog * 100))%")
                                .font(.caption)
                                .foregroundStyle(DS.accent)
                                .padding(.top, 2)
                        } else {
                            Text(isSelected
                                 ? "Selected — will download on first use"
                                 : "Downloads automatically when you first use AI features")
                                .font(.caption)
                                .foregroundStyle(isSelected ? DS.accent : Color.secondary.opacity(0.6))
                                .padding(.top, 2)
                        }
                    }
                }
            }

            Spacer()

            if isInstalled {
                Button(isSelected ? "Active" : "Use") { onSelect() }
                    .buttonStyle(.borderedProminent)
                    .tint(isSelected ? DS.success : DS.accent)
                    .controlSize(.small)
                    .disabled(isSelected)
            } else if !isCloud {
                if let prog = downloadProgress {
                    ZStack {
                        Circle()
                            .stroke(DS.bgOverlay, lineWidth: 3)
                            .frame(width: 36, height: 36)
                        Circle()
                            .trim(from: 0, to: prog)
                            .stroke(DS.accent, lineWidth: 3)
                            .frame(width: 36, height: 36)
                            .rotationEffect(.degrees(-90))
                            .animation(.easeInOut(duration: 0.2), value: prog)
                        Text("\(Int(prog * 100))")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(DS.accent)
                    }
                } else {
                    Button("Download") { onSelect() }
                        .buttonStyle(.borderedProminent)
                        .tint(DS.accent)
                        .controlSize(.small)
                }
            }
        }
        .padding(16)
        .background(
            isSelected
                ? DS.accentLight.opacity(0.4)
                : (isInstalled ? DS.successLight.opacity(0.4) : DS.bgSurface),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(
                    isSelected ? DS.accent.opacity(0.5) : (isInstalled ? DS.success.opacity(0.3) : DS.borderDefault),
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
    }

    private func infoChip(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.caption2).foregroundStyle(.tertiary)
            Text(text).font(.caption).foregroundStyle(.tertiary)
        }
    }
}

