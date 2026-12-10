// SettingsView.swift
// ThoughtVault
// com.buildmind.ThoughtVault
//
// Settings interface. On macOS this is a System Settings-style tabbed layout
// (toolbar tabs → per-tab grouped Form). On iOS it falls back to a single
// scrolling Form. All section logic is shared between both layouts.

import SwiftUI
import AVFoundation
import Speech
import UniformTypeIdentifiers


// MARK: - SettingsView

struct SettingsView: View {

    @Environment(CalendarService.self) var calendarService
    @Environment(SupportViewModel.self) var supportVM
    #if os(macOS)
    @Environment(\.openWindow) var openSupportWindow
    #endif

    // MARK: - AppStorage

    @AppStorage("defaultProfile") var defaultProfile: String = ""
    @AppStorage("videoCallDetectionEnabled") private var videoCallDetectionEnabled: Bool = true
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding: Bool = false

    // Obsidian integration (API key lives in the Keychain, not here).
    @AppStorage(ObsidianService.enabledKey) private var obsidianEnabled: Bool = false
    @AppStorage(ObsidianService.baseURLKey) private var obsidianBaseURL: String = ObsidianService.defaultBaseURL
    @AppStorage(ObsidianService.vaultPathKey) private var obsidianVaultPath: String = "Notulen"
    @AppStorage(VaultFolderStore.contextNoteKey) private var obsidianContextNote: String = VaultFolderStore.defaultContextNote

    @Environment(UpdateCheckService.self) var updateCheck
    @AppStorage("checkForUpdates") var checkForUpdates = true
    @AppStorage(SupportIdentity.autoReportKey) var supportAutoReport = true
    @AppStorage(SupportIdentity.nameKey) var supportName = ""
    @AppStorage(SupportIdentity.emailKey) var supportEmail = ""
    @State var supportNameDraft = ""
    @State var supportEmailDraft = ""

    // MARK: - Local State

    @State var profiles: [Profile] = []
    @State private var isLoadingProfiles: Bool = false
    @State var modelToRemove: String?
    @State private var micPermissionGranted: Bool? = nil
    @State private var speechPermissionGranted: Bool? = nil
    @State private var systemAudioGranted: Bool? = nil

    // Obsidian
    @State private var obsidianApiKey: String = ""
    @State private var obsidianTesting: Bool = false
    @State private var obsidianTestResult: ObsidianTestState? = nil
    @State private var showVaultFolderPicker: Bool = false
    @State private var vaultFolderName: String = VaultFolderStore.folderName

    enum ObsidianTestState {
        case success
        case failure(String)
    }

    /// Width-tier responsive flag: below 640pt composite field rows stack
    /// vertically instead of squeezing in a single HStack.
    @State private var isCompact: Bool = false

    #if os(macOS)
    // Verwerking studio layout (SettingsView+Studio / +Verwerking).
    @State var settingsTab: SettingsTab = {
        #if DEBUG
        if let raw = UserDefaults.standard.string(forKey: "TVDebugSettingsTab"), let tab = SettingsTab(rawValue: raw) { return tab }
        #endif
        return .verwerking
    }()
    #endif
    // Verwerking page (SettingsView+Verwerking / +VerwerkingIOS).
    @State var showManualModel: Bool = false
    @State var showProcessingSetup = false
    @State var showProcessingModels = false
    @AppStorage(CloudSTTProvider.providerDefaultsKey) var speechProvider = CloudSTTProvider.openai
    @AppStorage(CloudSTTProvider.baseURLDefaultsKey) var speechURL = ""
    @AppStorage(CloudSTTProvider.modelDefaultsKey) var speechModel = ""
    @AppStorage(NotuleGenerator.fallbackProviderKey) var minutesFallback = ""
    @State var showTranscriptionHelp: Bool = false
    @State var showNotuleHelp: Bool = false
    /// Bumped when a hosted provider key changes; the Keychain is not observable.
    @State var hostedKeyRevision = 0
    @Namespace var providerSelection
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var body: some View {
        GeometryReader { geo in
            Group {
                #if os(macOS)
                settingsStudio
                #else
                iosSettings
                #endif
            }
            .onAppear { isCompact = geo.size.width < 640 }
            .onChange(of: geo.size.width) { _, width in
                isCompact = width < 640
            }
        }
        .sheet(isPresented: $showProcessingSetup) {
            ProcessingSetupView(onDone: {
                hostedKeyRevision += 1
                showProcessingSetup = false
            }, onClose: { showProcessingSetup = false })
            #if os(macOS)
            .frame(width: 580, height: 470)
            #endif
        }
        .navigationTitle("Instellingen")
        .onAppear {
            guard !IOSDebug.supportSettingsSnapshot else { return }
            loadApiKey()
            obsidianApiKey = KeychainService.shared.load(for: ObsidianService.apiKeyKeychainKey) ?? ""
            Task {
                await loadProfiles()
                await checkPermissions()

                if localTranscriber == LocalTranscriberEngine.whisperKit.rawValue { await loadWhisperModels() }
            }
        }
    }

    // MARK: - Obsidian

    @State private var revealObsidianKey: Bool = false

    var obsidianSection: some View {
        vaultFolderImporter(Section {
            obsidianRows
            // REST API fields are desktop-only — iOS cannot reach a desktop's
            // localhost. Hidden on iOS to avoid confusion.
            #if os(macOS)
            obsidianRestRows
            #endif
        } header: {
            Text("Obsidian-koppeling")
        } footer: {
            #if os(iOS)
            Text("Kies je Obsidian-vault-map (bijv. via iCloud Drive) om notulen automatisch "
                + "als Markdown-bestanden op te slaan én de context-note te lezen "
                + "(namen/termen zoals \"Michel\"). Werkt volledig offline op iPhone.")
                .font(TS.Font.caption)
                .foregroundStyle(Color.labelTertiary)
            #else
            Text(obsidianFooterText)
                .font(TS.Font.caption)
                .foregroundStyle(Color.labelTertiary)
            #endif
        })
    }

    #if os(macOS)
    var obsidianFooterText: String {
        "Kies je vault-map om notulen als bestand op te slaan én de context-note te lezen "
            + "(namen/termen zoals \"Michel\"). Dit werkt op Mac én iPhone. "
            + "De Base-URL/API-sleutel eronder zijn de desktop-fallback via de Local REST API plugin, "
            + "alleen gebruikt als er geen vault-map is gekozen."
    }
    #endif

    /// Picker for the vault folder; attached once to whatever hosts the Obsidian rows.
    func vaultFolderImporter<V: View>(_ content: V) -> some View {
        content.obsidianVaultPicker(isPresented: $showVaultFolderPicker) { error in
            if let error {
                obsidianTestResult = .failure(error)
            } else {
                vaultFolderName = VaultFolderStore.folderName
            }
        }
    }

    @ViewBuilder
    var obsidianRows: some View {
        ObsidianLinkBanner { showVaultFolderPicker = true }

        Toggle(isOn: $obsidianEnabled) {
            Text("Automatisch exporteren naar Obsidian")
                .font(TS.Font.body)
        }
        .tint(Color.brandPrimary)

        // Folder connection — the cross-platform path (works on iOS too).
        // Compact stacks the folder name above the buttons.
        SettingFieldRow("Vault-map") {
            if isCompact {
                VStack(alignment: .leading, spacing: TS.Spacing.sm) {
                    vaultFolderLabel
                    HStack(spacing: TS.Spacing.sm) {
                        vaultFolderButtons
                        Spacer()
                    }
                }
            } else {
                HStack(spacing: TS.Spacing.sm) {
                    vaultFolderLabel
                    Spacer()
                    vaultFolderButtons
                }
            }
        }

        SettingFieldRow("Context-note") {
            TextField(VaultFolderStore.defaultContextNote, text: $obsidianContextNote)
                .personFieldStyle()
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
        }

    }

    #if os(macOS)
    /// Local REST API fallback fields (desktop only).
    @ViewBuilder
    var obsidianRestRows: some View {
        SettingFieldRow("Base-URL") {
            TextField(ObsidianService.defaultBaseURL, text: $obsidianBaseURL)
                .personFieldStyle()
                .autocorrectionDisabled()
        }

        SettingFieldRow("Vault-pad") {
            TextField("Notulen", text: $obsidianVaultPath)
                .personFieldStyle()
                .autocorrectionDisabled()
        }

        SettingFieldRow("API-sleutel") {
            HStack(spacing: TS.Spacing.sm) {
                Group {
                    if revealObsidianKey {
                        TextField("Bearer-sleutel uit de plugin", text: $obsidianApiKey)
                    } else {
                        SecureField("Bearer-sleutel uit de plugin", text: $obsidianApiKey)
                    }
                }
                .personFieldStyle()
                .autocorrectionDisabled()
                .onChange(of: obsidianApiKey) { _, newValue in saveObsidianKey(newValue) }

                Button {
                    revealObsidianKey.toggle()
                } label: {
                    Image(systemName: revealObsidianKey ? "eye.slash" : "eye")
                }
                .buttonStyle(.bordered)
                .help(revealObsidianKey ? "Verberg sleutel" : "Toon sleutel")
            }
        }

        // Compact stacks the test result below the button.
        if isCompact {
            VStack(alignment: .leading, spacing: TS.Spacing.xs) {
                obsidianTestButton
                obsidianTestStatus
            }
        } else {
            HStack(spacing: TS.Spacing.sm) {
                obsidianTestButton
                obsidianTestStatus
                Spacer()
            }
        }
    }
    #endif

    private var vaultFolderLabel: some View {
        Text(vaultFolderName.isEmpty ? "Geen map gekozen" : vaultFolderName)
            .font(TS.Font.body)
            .foregroundStyle(vaultFolderName.isEmpty ? Color.labelTertiary : Color.labelPrimary)
            .lineLimit(1)
    }

    @ViewBuilder
    private var vaultFolderButtons: some View {
        Button(vaultFolderName.isEmpty ? "Kies map…" : "Wijzig…") {
            showVaultFolderPicker = true
        }
        .buttonStyle(SecondaryButtonStyle())
        if !vaultFolderName.isEmpty {
            Button {
                VaultFolderStore.clear()
                vaultFolderName = ""
            } label: { Image(systemName: "xmark.circle.fill") }
            .buttonStyle(.borderless)
            .foregroundStyle(Color.labelTertiary)
            .help("Map-koppeling verwijderen")
        }
    }

    private var obsidianTestButton: some View {
        Button {
            Task { await testObsidianConnection() }
        } label: {
            if obsidianTesting {
                ProgressView().controlSize(.small)
            } else {
                Text("Test verbinding")
            }
        }
        .buttonStyle(SecondaryButtonStyle())
        .disabled(obsidianTesting || !obsidianEnabled)
        .help(obsidianEnabled ? Text(verbatim: "") : Text("Zet Obsidian eerst aan"))
    }

    @ViewBuilder
    private var obsidianTestStatus: some View {
        if case .success = obsidianTestResult {
            HStack(spacing: TS.Spacing.xs) {
                Circle().fill(Color.statusSuccess).frame(width: 8, height: 8)
                Text("Verbonden")
                    .font(TS.Font.footnote)
                    .foregroundStyle(Color.statusSuccess)
            }
        } else if case .failure(let message) = obsidianTestResult {
            HStack(spacing: TS.Spacing.xs) {
                Circle().fill(Color.statusError).frame(width: 8, height: 8)
                Text(message)
                    .font(TS.Font.footnote)
                    .foregroundStyle(Color.statusError)
                    .lineLimit(2)
            }
        }
    }

    private func saveObsidianKey(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            KeychainService.shared.delete(for: ObsidianService.apiKeyKeychainKey)
        } else {
            do {
                try KeychainService.shared.save(trimmed, for: ObsidianService.apiKeyKeychainKey)
            } catch {
                obsidianTestResult = .failure(error.localizedDescription)
            }
        }
    }

    private func testObsidianConnection() async {
        obsidianTesting = true
        obsidianTestResult = nil
        // Use the just-edited field values directly so the test reflects unsaved input.
        let service = ObsidianService(
            baseURL: obsidianBaseURL,
            vaultPath: obsidianVaultPath,
            apiKey: obsidianApiKey
        )
        switch await service.testConnection() {
        case .success:
            obsidianTestResult = .success
        case .failure(let error):
            obsidianTestResult = .failure(error.localizedDescription)
        }
        obsidianTesting = false
    }

    // MARK: - Profielen (Profiles)

    var profielenSection: some View {
        Section {
            profielenRows
        } header: {
            Text("Profielen")
        } footer: {
            Text("Het standaard profiel wordt automatisch geselecteerd bij een nieuwe opname.")
                .font(TS.Font.caption)
                .foregroundStyle(Color.labelTertiary)
        }
    }

    @ViewBuilder
    var profielenRows: some View {
        if isLoadingProfiles {
            HStack {
                ProgressView()
                    .controlSize(.small)
                Text("Profielen laden...")
                    .font(TS.Font.footnote)
                    .foregroundStyle(Color.labelSecondary)
            }
        } else if profiles.isEmpty {
            Text("Geen profielen gevonden")
                .font(TS.Font.footnote)
                .foregroundStyle(Color.labelTertiary)
        } else {
            Picker("Standaard profiel", selection: $defaultProfile) {
                Text("Geen standaard").tag("")
                ForEach(profiles) { profile in
                    Text(profile.name).tag(profile.id)
                }
            }
            .font(TS.Font.body)
        }
    }

    // MARK: - Lokale Verwerking (Local Processing)

    @AppStorage("localTranscriber") var localTranscriber: String = LocalTranscriberEngine.whisperKit.rawValue
    @AppStorage("whisperModel") var whisperModel: String = LocalTranscriberFactory.defaultWhisperModel
    @AppStorage("ollamaURL") var ollamaURL: String = "http://localhost:11434"
    @AppStorage("ollamaModel") var ollamaModel: String = "llama3.2"
    @AppStorage("lmStudioURL") var lmStudioURL: String = "http://localhost:1234"
    @AppStorage("lmStudioModel") var lmStudioModel: String = "local-model"

    // WhisperKit model discovery
    @State var whisperModels: [String] = []
    @State var whisperModelsLoading: Bool = false

    // API key lives in the Keychain, not UserDefaults. Mirrored into @State for editing.
    @State var ollamaApiKey: String = ""
    @State var revealApiKey: Bool = false
    @State var ollamaKeyError: String?
    @FocusState private var apiKeyFocused: Bool

    @State var ollamaTesting: Bool = false
    @State var ollamaStatus: OpenAICompatibleLLMService.ConnectionStatus? = nil
    @State var ollamaModels: [String] = []
    @State var ollamaModelsLoading: Bool = false

    static let apiKeyKeychainKey = "ollamaApiKey"

    /// True when a key is set but the endpoint is plain HTTP — the bearer would be
    /// withheld for safety, so the key won't actually authenticate.
    var apiKeyOverHTTPWarning: Bool {
        !ollamaApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !ollamaURL.lowercased().hasPrefix("https://")
    }

    /// The configured notule provider; an unknown stored value falls back to Ollama.
    var activeLocalProvider: NotulenProvider {
        NotulenProvider(rawValue: notulenProvider) ?? .ollama
    }

    var localNotuleDescription: String {
        switch activeLocalProvider {
        case .ollama:
            return "Notulen worden lokaal gegenereerd via Ollama. Vul een API-sleutel in voor Ollama Cloud."
        case .lmStudio:
            return "Notulen worden lokaal gegenereerd via LM Studio."
        case .appleIntelligence:
            return "Notulen worden gegenereerd met Apple Intelligence op dit apparaat."
        case .openAI:
            return "Het transcript wordt naar OpenAI gestuurd. De kosten lopen via je eigen API-account."
        case .anthropic:
            return "Het transcript wordt naar Anthropic gestuurd. De kosten lopen via je eigen API-account."
        case .ollamaCloud:
            return "Het transcript wordt naar Ollama Cloud gestuurd. De kosten lopen via je eigen account."
        case .openAICompatible:
            return "Het transcript wordt naar het HTTPS-adres van je eigen aanbieder gestuurd."
        case .openRouter:
            return "Het transcript wordt naar OpenRouter gestuurd. De kosten lopen via je eigen account."
        }
    }

    // MARK: - LM Studio config

    @ViewBuilder
    var lmStudioConfig: some View {
        SettingFieldRow(
            "LM Studio-server",
            hint: "LM Studio draait standaard op http://localhost:1234."
        ) {
            TextField("http://localhost:1234", text: $lmStudioURL)
                .textFieldStyle(.roundedBorder)
                .font(TS.Font.bodyMonospaced)
                .autocorrectionDisabled()
        }

        SettingFieldRow("Model") {
            TextField("local-model", text: $lmStudioModel)
                .textFieldStyle(.roundedBorder)
                .font(TS.Font.bodyMonospaced)
                .autocorrectionDisabled()
        }
    }

    // MARK: - Apple Intelligence note

    @ViewBuilder
    var appleIntelligenceNote: some View {
        appleIntelligenceAvailability
        Text("Lange vergaderingen worden meestal als concept bewaard; kies een cloudmodel voor gecontroleerde notulen.")
            .font(TS.Font.caption)
            .foregroundStyle(Color.labelSecondary)
    }

    @ViewBuilder
    private var appleIntelligenceAvailability: some View {
        #if canImport(FoundationModels)
        if #available(macOS 26, iOS 26, *) {
            if let reason = AppleFoundationModelService.unavailabilityReason {
                Label(reason, systemImage: "exclamationmark.triangle.fill")
                    .font(TS.Font.caption)
                    .foregroundStyle(Color.statusWarning)
            } else {
                Label("Beschikbaar op dit apparaat.", systemImage: "checkmark.circle.fill")
                    .font(TS.Font.caption)
                    .foregroundStyle(Color.statusSuccess)
            }
        } else {
            Label("Vereist macOS 26 of nieuwer.", systemImage: "exclamationmark.triangle.fill")
                .font(TS.Font.caption)
                .foregroundStyle(Color.statusWarning)
        }
        #else
        Label("Niet beschikbaar in deze build.", systemImage: "exclamationmark.triangle.fill")
            .font(TS.Font.caption)
            .foregroundStyle(Color.statusWarning)
        #endif
    }

    @ViewBuilder
    var ollamaConfig: some View {
        // Server URL + Cloud preset
        #if os(iOS)
        let ollamaHint = "Ollama draait niet op iPhone/iPad. Vul de URL van een remote Ollama-server in."
        #else
        let ollamaHint = "Lokaal draait standaard op http://localhost:11434."
        #endif
        // Compact stacks the URL field above the Cloud preset button.
        SettingFieldRow(
            "Ollama-server",
            hint: ollamaHint
        ) {
            if isCompact {
                VStack(alignment: .leading, spacing: TS.Spacing.sm) {
                    ollamaURLField
                    #if os(iOS)
                    ollamaCloudButton
                    #endif
                }
            } else {
                HStack(spacing: TS.Spacing.sm) {
                    ollamaURLField
                    #if os(iOS)
                    ollamaCloudButton
                    #endif
                }
            }
        }

        // Model: dynamic picker when loaded, manual entry otherwise
        SettingFieldRow("Model") {
            HStack(spacing: TS.Spacing.sm) {
                if ollamaModels.isEmpty {
                    TextField("llama3.2", text: $ollamaModel)
                        .textFieldStyle(.roundedBorder)
                        .font(TS.Font.bodyMonospaced)
                        .autocorrectionDisabled()
                } else {
                    Picker("", selection: $ollamaModel) {
                        if !ollamaModels.contains(ollamaModel) {
                            Text(ollamaModel.isEmpty ? "Kies een model" : ollamaModel).tag(ollamaModel)
                        }
                        ForEach(ollamaModels, id: \.self) { name in
                            Text(name).tag(name)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button {
                    Task { await loadOllamaModels() }
                } label: {
                    if ollamaModelsLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(ollamaModelsLoading)
                .help("Beschikbare modellen laden")
                .accessibilityLabel("Beschikbare modellen laden")
            }
        }
        if !ollamaModelsLoading && ollamaModels.isEmpty {
            Text("Geen modellen opgehaald. Controleer het adres en de verbinding.")
                .font(TS.Font.caption).foregroundStyle(Color.labelSecondary)
        }
        if !ollamaModels.isEmpty {
            Text("\(ollamaModels.count) modellen beschikbaar")
                .font(TS.Font.caption)
                .foregroundStyle(Color.labelTertiary)
        }

        // API key (Keychain-backed)
        SettingFieldRow("API-sleutel") {
            HStack(spacing: TS.Spacing.sm) {
                Group {
                    if revealApiKey {
                        TextField("leeg = lokale Ollama", text: $ollamaApiKey)
                    } else {
                        SecureField("leeg = lokale Ollama", text: $ollamaApiKey)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .font(TS.Font.bodyMonospaced)
                .autocorrectionDisabled()
                .focused($apiKeyFocused)
                .onChange(of: ollamaApiKey) { _, newValue in saveApiKey(newValue) }

                Button {
                    revealApiKey.toggle()
                } label: {
                    Image(systemName: revealApiKey ? "eye.slash" : "eye")
                }
                .buttonStyle(.bordered)
                .help(revealApiKey ? "Verberg sleutel" : "Toon sleutel")
                .accessibilityLabel(revealApiKey ? "Sleutel verbergen" : "Sleutel tonen")
            }
        }

        HStack(spacing: TS.Spacing.xs) {
            Image(systemName: "link")
                .font(TS.Font.caption)
                .foregroundStyle(Color.labelTertiary)
            Link("Sleutel ophalen op ollama.com", destination: URL(string: "https://ollama.com/settings/keys")!)
                .font(TS.Font.caption)
        }

        if let ollamaKeyError {
            Text(ollamaKeyError)
                .font(TS.Font.footnote)
                .foregroundStyle(Color.statusError)
        }

        if apiKeyOverHTTPWarning {
            Label("Sleutel wordt alleen over HTTPS verstuurd. Gebruik een https-URL (bijv. de Cloud-knop).",
                  systemImage: "exclamationmark.triangle.fill")
                .font(TS.Font.caption)
                .foregroundStyle(Color.statusWarning)
        }

        // Connection test
        HStack(spacing: TS.Spacing.sm) {
            Button {
                Task { await testOllamaConnection() }
            } label: {
                if ollamaTesting {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Verbinding testen", systemImage: "bolt.horizontal.circle")
                        .font(TS.Font.footnoteSemibold)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.brandPrimary)
            .disabled(ollamaTesting)

            if let status = ollamaStatus {
                let ready = status == .ready
                Label(
                    Self.ollamaStatusText(status),
                    systemImage: ready ? "checkmark.circle.fill" : "xmark.circle.fill"
                )
                .font(TS.Font.footnoteSemibold)
                .foregroundStyle(ready ? Color.statusSuccess : Color.statusError)
            }
        }
        .padding(.top, TS.Spacing.xs)
    }

    var ollamaURLField: some View {
        TextField("http://localhost:11434", text: $ollamaURL)
            .textFieldStyle(.roundedBorder)
            .font(TS.Font.bodyMonospaced)
            .autocorrectionDisabled()
    }

    var ollamaCloudButton: some View {
        Button("Cloud") {
            ollamaURL = "https://ollama.com"
            ollamaStatus = nil
            apiKeyFocused = true
        }
        .buttonStyle(.bordered)
        .help("Stel in op Ollama Cloud en vul je API-sleutel in")
    }

    // MARK: - API key (Keychain) helpers

    func loadApiKey() {
        ollamaApiKey = KeychainService.shared.load(for: Self.apiKeyKeychainKey) ?? ""
    }

    func saveApiKey(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        // Loading the stored key into the field must not rewrite it (save() is delete + add).
        guard trimmed != (KeychainService.shared.load(for: Self.apiKeyKeychainKey) ?? "") else { return }
        if trimmed.isEmpty {
            KeychainService.shared.delete(for: Self.apiKeyKeychainKey)
        } else {
            do {
                try KeychainService.shared.save(trimmed, for: Self.apiKeyKeychainKey)
                ollamaKeyError = nil
            } catch {
                ollamaKeyError = error.localizedDescription
            }
        }
    }

    func ollamaService() -> OpenAICompatibleLLMService {
        let key = ollamaApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return OpenAICompatibleLLMService(
            baseURL: ollamaURL,
            model: ollamaModel,
            apiKey: key.isEmpty ? nil : key
        )
    }

    func testOllamaConnection() async {
        ollamaTesting = true
        ollamaStatus = nil
        let status = await ollamaService().checkConnection()
        ollamaStatus = status
        ollamaTesting = false
        // The model list is public on Ollama Cloud, so load it even when the key is missing.
        if status != .unreachable { await loadOllamaModels() }
    }

    static func ollamaStatusText(_ status: OpenAICompatibleLLMService.ConnectionStatus) -> String {
        switch status {
        case .ready: return "Verbonden"
        case .unreachable: return "Niet bereikbaar"
        case .keyMissing: return "Bereikbaar, maar deze server vraagt een API-sleutel"
        case .keyRejected: return "API-sleutel geweigerd door de server"
        }
    }

    /// Fetches the available model list (local Ollama or Ollama Cloud) for the picker.
    func loadOllamaModels(includeCredential: Bool = true) async {
        ollamaModelsLoading = true
        let service = includeCredential ? ollamaService() : OpenAICompatibleLLMService(baseURL: ollamaURL, model: ollamaModel)
        let models = await service.fetchModels()
        guard !Task.isCancelled else { return }
        ollamaModels = models
        ollamaModelsLoading = false
    }

    // MARK: - Notulen Generatie (AI Provider)

    // Source of truth for the local notule provider. Read by RecordingViewModel's
    // processLocally / regenerateNotuleLocally. Selected on the Verwerking page.
    @AppStorage("notulenProvider") var notulenProvider: String = NotulenProvider.installDefault().rawValue

    // MARK: - Onboarding re-entry

    /// Lets the user re-run the first-run onboarding. Resetting the flag makes
    /// RootView (ThoughtVaultApp) present OnboardingView again; OnboardingView
    /// sets the flag back to true on finish/skip. Essential in local-only mode,
    /// where there is no login window to reach onboarding from.
    var onboardingSection: some View {
        Section {
            onboardingRows
        } header: {
            Text("Onboarding")
        } footer: {
            Text("Doorloop de welkomststappen en toestemmingen opnieuw, bijvoorbeeld om je profiel of permissies opnieuw in te stellen.")
                .font(TS.Font.caption)
                .foregroundStyle(Color.labelTertiary)
        }
    }

    @ViewBuilder
    var onboardingRows: some View {
        Button {
            hasCompletedOnboarding = false
        } label: {
            HStack(spacing: TS.Spacing.sm) {
                Image(systemName: "arrow.counterclockwise.circle")
                    .foregroundStyle(Color.brandPrimary)
                Text("Onboarding opnieuw doorlopen")
                    .font(TS.Font.bodyMedium)
                    .foregroundStyle(Color.labelPrimary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(TS.Font.caption)
                    .foregroundStyle(Color.labelTertiary)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Permissies (Permissions)

    var permissiesSection: some View {
        Section {
            permissiesRows
        } header: {
            Text("Permissies")
        }
    }

    @ViewBuilder
    var permissiesRows: some View {
        permissionRow(
            icon: "mic.fill",
            title: "Microfoon",
            description: "Vereist voor audio-opnames",
            status: micPermissionGranted
        )

        permissionRow(
            icon: "waveform",
            title: "Spraakherkenning",
            description: "Vereist voor on-device transcriptie",
            status: speechPermissionGranted
        )

        #if os(macOS)
        permissionRow(
            icon: "rectangle.dashed",
            title: "Systeemaudio",
            description: "Geluid van videocalls; wordt bij de eerste opname gevraagd",
            status: systemAudioGranted,
            negativeLabel: "Controleer toegang"
        )
        #endif

        Button {
            #if os(macOS)
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
            #else
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
            #endif
        } label: {
            HStack {
                Text("Systeeminstellingen openen")
                    .font(TS.Font.bodyMedium)
                    .foregroundStyle(Color.brandSecondary)
                Spacer()
                Image(systemName: "arrow.up.right.square")
                    .font(TS.Font.footnote)
                    .foregroundStyle(Color.labelTertiary)
            }
        }
        .buttonStyle(.plain)
    }

    private func permissionRow(icon: String, title: String, description: String, status: Bool? = nil, negativeLabel: String = "Geweigerd") -> some View {
        HStack(spacing: TS.Spacing.sm) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .foregroundStyle(Color.brandPrimary)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(TS.Font.bodyMedium)
                Text(description)
                    .font(TS.Font.caption)
                    .foregroundStyle(Color.labelSecondary)
            }

            Spacer()

            HStack(spacing: TS.Spacing.xs) {
                switch status {
                case .none:
                    Image(systemName: "questionmark.circle")
                        .foregroundStyle(Color.labelTertiary)
                case .some(true):
                    Text("Verleend")
                        .font(TS.Font.footnote)
                        .foregroundStyle(Color.statusSuccess)
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.statusSuccess)
                case .some(false):
                    Text(negativeLabel)
                        .font(TS.Font.footnote)
                        .foregroundStyle(Color.statusError)
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.statusError)
                }
            }
        }
    }

    // MARK: - Agenda (Calendar)

    var agendaSection: some View {
        Section {
            agendaRows
        } header: {
            Text("Agenda")
        } footer: {
            Text("ThoughtVault detecteert Teams-, Zoom- en Meet-vergaderingen en biedt een snelkoppeling om opnames te starten.")
                .font(TS.Font.caption)
                .foregroundStyle(Color.labelTertiary)
        }
    }

    @ViewBuilder
    var agendaRows: some View {
        appleCalendarStatus

        // Upcoming meetings
        if !calendarService.upcomingMeetings.isEmpty {
            VStack(alignment: .leading, spacing: TS.Spacing.xs) {
                Text("Aankomende vergaderingen")
                    .font(TS.Font.footnoteSemibold)
                    .foregroundStyle(Color.labelSecondary)

                ForEach(calendarService.upcomingMeetings) { meeting in
                    HStack(spacing: TS.Spacing.sm) {
                        Image(systemName: meeting.platform.iconName)
                            .font(TS.Font.footnote)
                            .foregroundStyle(Color.brandSecondary)
                        Text(meeting.title)
                            .font(TS.Font.footnote)
                            .lineLimit(1)
                        Spacer()
                        Text(meeting.formattedTime)
                            .font(TS.Font.captionMonospaced)
                            .foregroundStyle(Color.labelTertiary)
                    }
                }
            }
            .padding(.vertical, TS.Spacing.xs)
        }
        #if os(macOS)
        Divider()

        Toggle(isOn: $videoCallDetectionEnabled) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Automatische vergaderdetectie")
                    .font(TS.Font.body)
                Text("Detecteert wanneer een videogesprek start en toont een melding om de opname te starten.")
                    .font(TS.Font.caption)
                    .foregroundStyle(Color.labelSecondary)
            }
        }
        .tint(Color.brandPrimary)
        #endif
    }

    // MARK: - Apple Calendar Status

    private var appleCalendarStatus: some View {
        Group {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Agenda")
                        .font(TS.Font.body)
                    Text(calendarService.hasCalendarAccess
                        ? "Verbonden, vergaderingen worden gedetecteerd"
                        : "Geen toegang, vergaderingen worden niet gedetecteerd")
                        .font(TS.Font.caption)
                        .foregroundStyle(calendarService.hasCalendarAccess
                            ? Color.statusSuccess
                            : Color.labelSecondary)
                }

                Spacer()

                Image(systemName: calendarService.hasCalendarAccess
                    ? "checkmark.circle.fill"
                    : "xmark.circle")
                    .foregroundStyle(calendarService.hasCalendarAccess
                        ? Color.statusSuccess
                        : Color.labelTertiary)
            }

            if !calendarService.hasCalendarAccess {
                Button {
                    Task { await calendarService.requestAccess() }
                } label: {
                    Text("Agenda koppelen")
                        .font(TS.Font.bodyMedium)
                        .foregroundStyle(Color.brandSecondary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Over (About)

    var overSection: some View {
        Section {
            overRows
        } header: {
            Text("Over")
        }
    }

    @ViewBuilder
    var overRows: some View {
        HStack {
            Text("Versie")
                .font(TS.Font.body)
                .foregroundStyle(Color.labelPrimary)
            Spacer()
            Text(appVersion())
                .font(TS.Font.captionMonospaced)
                .foregroundStyle(Color.labelTertiary)
        }

        HStack {
            Text("Platform")
                .font(TS.Font.body)
                .foregroundStyle(Color.labelPrimary)
            Spacer()
            #if os(macOS)
            Text("macOS")
                .font(TS.Font.captionMonospaced)
                .foregroundStyle(Color.labelTertiary)
            #else
            Text("iOS")
                .font(TS.Font.captionMonospaced)
                .foregroundStyle(Color.labelTertiary)
            #endif
        }
    }

    // MARK: - Helpers

    private func loadProfiles() async {
        await ProspectFlowService.validateKey()
        isLoadingProfiles = true
        defer { isLoadingProfiles = false }
        profiles = LocalProfileStore.choices()
    }

    /// Fetches the available WhisperKit models for the dropdown picker.
    func loadWhisperModels() async {
        whisperModelsLoading = true
        defer { whisperModelsLoading = false }
        if let models = await WhisperKitModelDiscovery.fetchRecommendedModels() {
            whisperModels = models
            // Default the selection to the first model when nothing valid is selected yet.
            if whisperModel.isEmpty, let first = models.first {
                whisperModel = first
            }
        }
        // If fetch fails, the text field fallback remains visible (whisperModels stays empty).
    }

    private func checkPermissions() async {
        // Microphone
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        micPermissionGranted = micStatus == .authorized

        // Speech recognition
        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        speechPermissionGranted = speechStatus == .authorized

        #if os(macOS)
        systemAudioGranted = PermissionManager.shared.systemAudioGranted
        #endif
    }

    private func appVersion() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "v\(version) (\(build))"
    }

    private func deviceInfo() -> String {
        #if os(macOS)
        return "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        #else
        return "\(UIDevice.current.model) - iOS \(UIDevice.current.systemVersion)"
        #endif
    }
}

// MARK: - SettingFieldRow

/// Unified settings field row: a leading caption label, the editable control
/// below it, and an optional explanatory hint. Standardising on a single
/// label-above layout keeps every input (text fields, composite control groups,
/// pickers) aligned across all settings sections, regardless of trailing-control
/// width. Use segmented `Picker`s for true binary toggles instead of this row.
struct SettingFieldRow<Content: View>: View {
    private let title: String
    private let hint: String?
    private let content: Content

    init(
        _ title: String,
        hint: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.hint = hint
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TS.Spacing.xs) {
            Text(title)
                .font(TS.Font.footnoteSemibold)
                .foregroundStyle(Color.labelSecondary)
            content
            if let hint {
                Text(hint)
                    .font(TS.Font.caption)
                    .foregroundStyle(Color.labelTertiary)
            }
        }
        .padding(.vertical, TS.Spacing.xs)
    }
}

// MARK: - Preview

#Preview {
    NavigationStack {
        SettingsView()
            .environment(SupportViewModel())
            .environment(CalendarService.shared)
    }
    .frame(width: 560, height: 700)
}
