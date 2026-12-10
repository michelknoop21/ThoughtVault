// SettingsView+VerwerkingLogic.swift
// ThoughtVault
//
// The parts of the Verwerking page that macOS and iOS share: what Snelle setup
// recommends and applies, the Whisper model choice, the provider tiles and the
// panel of the selected provider. The page layouts are in SettingsView+Verwerking
// (macOS) and SettingsView+VerwerkingIOS.

import SwiftUI

extension SettingsView {

    var processingOverview: some View {
        let _ = hostedKeyRevision
        let _ = WhisperModelStore.shared.revision
        let _ = ParakeetModelStore.shared.states
        let engine = LocalTranscriberEngine(rawValue: localTranscriber) ?? .whisperKit
        return VStack(alignment: .leading, spacing: TS.Spacing.md) {
            ProcessingDestinations(
                speech: ProcessingSetup.speechDestination(engine: engine, whisperModel: whisperModel,
                                                          cloudProvider: speechProvider, cloudURL: speechURL, cloudModel: speechModel),
                minutes: ProcessingSetup.minutesDestination(activeLocalProvider, ollamaURL: ollamaURL, lmStudioURL: lmStudioURL)
            )
            if let fallback = NotulenProvider(rawValue: minutesFallback), fallback != activeLocalProvider {
                let destination = ProcessingSetup.minutesDestination(fallback, ollamaURL: ollamaURL,
                                                                      lmStudioURL: lmStudioURL, requireConfiguration: false)
                Text("Bij een fout bij het maken van notulen: \(destination).")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack { processingSetupButton; processingModelsButton }
                VStack(alignment: .leading) { processingSetupButton; processingModelsButton }
            }
        }
        .studioCard(fill: HomeColor.side, border: HomeColor.sideBorder)
    }

    private var processingSetupButton: some View {
        Button("Instelling wijzigen") {
            showProcessingModels = false
            showProcessingSetup = true
        }
            .buttonStyle(.borderedProminent)
    }

    private var processingModelsButton: some View {
        Button("Zelf modellen kiezen") { showProcessingModels.toggle() }
            .buttonStyle(.bordered)
            .accessibilityValue(showProcessingModels ? Text("Geopend") : Text("Gesloten"))
    }

    // MARK: Whisper model

    func modelOption(selected: Bool, title: String, badge: String?, subtitle: String,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 14) {
                StudioRadio(selected: selected).padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 10) {
                        Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(HomeColor.text)
                        if let badge { StudioBadge(text: badge) }
                    }
                    Text(subtitle).font(.system(size: 13)).foregroundStyle(HomeColor.text3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: Self.minTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(StudioScalePressStyle(scale: 0.97))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    var manualModelPicker: some View {
        HStack(spacing: TS.Spacing.sm) {
            if whisperModels.isEmpty {
                TextField("model", text: $whisperModel)
                    .textFieldStyle(.roundedBorder)
                    .font(TS.Font.bodyMonospaced)
                    .autocorrectionDisabled()
            } else {
                Picker("Model", selection: $whisperModel) {
                    if !whisperModels.contains(whisperModel) && !whisperModel.isEmpty {
                        Text(whisperModel).tag(whisperModel)
                    }
                    ForEach(whisperModels, id: \.self) { name in
                        Text(WhisperModelStore.isInstalled(name) ? "\(name) (geïnstalleerd)" : name).tag(name)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button {
                Task { await loadWhisperModels() }
            } label: {
                if whisperModelsLoading { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.triangle.2.circlepath") }
            }
            .buttonStyle(.bordered)
            .disabled(whisperModelsLoading)
            .help("Beschikbare modellen laden")
            .accessibilityLabel("Beschikbare modellen laden")
        }
        .frame(maxWidth: 520)
    }

    /// Smallest pressable height: 44 pt on iOS, the denser macOS rows elsewhere.
    static var minTarget: CGFloat {
        #if os(iOS)
        44
        #else
        0
        #endif
    }

    // MARK: Notulen

    /// Provider tiles; the selection slides between them unless Reduce Motion is on.
    func providerTiles(minimum: CGFloat, reduceMotion: Bool) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 12, alignment: .top)], spacing: 12) {
            ForEach(NotulenProvider.studioChoices) { provider in
                let ollamaCloud = provider == .ollama && activeLocalProvider == .ollamaCloud
                StudioChoiceTile(selected: activeLocalProvider == provider || ollamaCloud, icon: provider.studioIcon,
                                 title: provider.studioName, subtitle: provider.studioSubtitle, vertical: true,
                                 selection: reduceMotion ? nil : providerSelection) {
                    guard !ollamaCloud else { return }
                    withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .easeOut(duration: 0.25)) {
                        notulenProvider = provider.rawValue
                    }
                }
            }
        }
    }

    var ollamaLocation: Binding<String> {
        Binding(
            get: {
                let url = URL(string: ollamaURL.trimmingCharacters(in: .whitespacesAndNewlines))
                let legacyCloud = url?.scheme?.lowercased() == "https" && url?.host?.lowercased() == "ollama.com"
                return (activeLocalProvider == .ollamaCloud || legacyCloud) ? NotulenProvider.ollamaCloud.rawValue : NotulenProvider.ollama.rawValue
            },
            set: { value in
                if value == NotulenProvider.ollama.rawValue {
                    ollamaURL = "http://localhost:11434"
                    ollamaModel = ""
                }
                notulenProvider = value
            }
        )
    }

    /// Configuration of the selected provider, reusing the existing forms.
    var providerPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            if activeLocalProvider == .ollama || activeLocalProvider == .ollamaCloud {
                Picker("Ollama", selection: ollamaLocation) {
                    Text("Lokaal").tag(NotulenProvider.ollama.rawValue)
                    Text("Cloud").tag(NotulenProvider.ollamaCloud.rawValue)
                }
                .pickerStyle(.segmented)
            }
            switch activeLocalProvider {
            case .ollama:
                VStack(alignment: .leading, spacing: 10) { ollamaConfig }
                    .task(id: ollamaURL) {
                        ollamaModels = []
                        try? await Task.sleep(for: .milliseconds(350))
                        guard !Task.isCancelled else { return }
                        let url = URL(string: ollamaURL.trimmingCharacters(in: .whitespacesAndNewlines))
                        await loadOllamaModels(includeCredential: url?.scheme?.lowercased() == "https" && url?.host?.lowercased() == "ollama.com")
                    }
            case .lmStudio:                    lmStudioConfig
            case .appleIntelligence:           appleIntelligenceNote
            case .openAI, .anthropic, .openRouter:
                HostedProviderConfig(provider: activeLocalProvider, onKeyChange: { hostedKeyRevision += 1 }).id(activeLocalProvider)
            case .ollamaCloud, .openAICompatible: CloudProviderConfig(provider: activeLocalProvider).id(activeLocalProvider)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(HomeColor.field.opacity(0.45)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(HomeColor.controlBorder, lineWidth: 1))
        .id("providerPanel")
    }
}
