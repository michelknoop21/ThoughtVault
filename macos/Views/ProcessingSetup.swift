import Speech
import SwiftUI

enum ProcessingSetup {
    static let deviceSpecificKey = "processingSetupIsDeviceSpecific"
    static let keyName = CloudSTTProvider.openrouter.keychainKey

    enum Issue: LocalizedError {
        case noSpeech, noMinutes, rejected, unreachable, localSpeech, localMinutes, keyChanged

        var errorDescription: String? {
            switch self {
            case .noSpeech: String(localized: "Deze sleutel heeft geen model voor het uitschrijven. Geef de sleutel toegang tot een transcriptiemodel of gebruik een andere sleutel.")
            case .noMinutes: String(localized: "Deze sleutel heeft geen model voor notulen binnen de prijsgrens. Geef de sleutel toegang tot een geschikt model of gebruik een andere sleutel.")
            case .rejected: String(localized: "OpenRouter weigert deze sleutel. Controleer de sleutel of gebruik een andere.")
            case .unreachable: String(localized: "OpenRouter is niet bereikbaar. Controleer je verbinding en probeer opnieuw.")
            case .localSpeech: String(localized: "Er staat nog geen lokaal model voor het uitschrijven klaar. Download een model bij Zelf modellen kiezen.")
            case .localMinutes: String(localized: "Er is geen bereikbaar lokaal model voor notulen. Controleer je instellingen voor lokale notulen.")
            case .keyChanged: String(localized: "De opgeslagen sleutel is gewijzigd. Ga terug en controleer de sleutel opnieuw.")
            }
        }
    }

    struct Selection: Equatable {
        let engine: LocalTranscriberEngine
        let provider: NotulenProvider
        var speechModel: String?
        var minutesModel: String?
        var onlinePrices: [String: ModelPrice] = [:]

        /// The credential is written first. A failed keychain write leaves all preferences untouched.
        func apply(defaults: UserDefaults = .standard, saveKey: () throws -> Void = {}) throws {
            try saveKey()
            defaults.set(true, forKey: ProcessingSetup.deviceSpecificKey)
            if let speechModel, let minutesModel {
                SuggestedModels.rememberReported(onlinePrices, provider: .openRouter,
                                                 baseURL: OpenAICompatibleLLMService.openRouterBaseURL, defaults: defaults)
                defaults.set(CloudSTTProvider.openrouter.rawValue, forKey: CloudSTTProvider.providerDefaultsKey)
                defaults.set(speechModel, forKey: CloudSTTProvider.modelDefaultsKey)
                defaults.set(minutesModel, forKey: "openRouterModel")
            }
            defaults.set(engine.rawValue, forKey: "localTranscriber")
            defaults.set(provider.rawValue, forKey: "notulenProvider")
            defaults.removeObject(forKey: NotuleGenerator.fallbackProviderKey)
        }
    }

    static var deviceName: String {
        #if os(macOS)
        String(localized: "Op deze Mac")
        #else
        String(localized: "Op dit apparaat")
        #endif
    }

    static func isLoopback(_ address: String) -> Bool {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) else { return false }
        return ["localhost", "127.0.0.1", "::1"].contains(host)
    }

    static var appleMinutesReady: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26, iOS 26, *) { return AppleFoundationModelService.unavailabilityReason == nil }
        #endif
        return false
    }

    static func speechReady(_ engine: LocalTranscriberEngine, whisperModel: String) -> Bool {
        switch engine {
        case .whisperKit:
            #if canImport(WhisperKit)
            WhisperModelStore.isInstalled(whisperModel)
            #else
            false
            #endif
        case .parakeet:
            ParakeetModelStore.isInstalled(ParakeetCatalog.selectedID())
                && ParakeetModelStore.blocker(ParakeetCatalog.model(ParakeetCatalog.selectedID())) == nil
        case .appleSpeech:
            SFSpeechRecognizer.authorizationStatus() == .authorized
                && SFSpeechRecognizer(locale: Locale(identifier: "nl-NL"))?.isAvailable == true
        case .cloudAPI:
            false
        }
    }

    static func local(whisperModel: String, preferredEngine: LocalTranscriberEngine,
                      preferredProvider: NotulenProvider) async throws -> Selection {
        let engines: [LocalTranscriberEngine] = [preferredEngine, .whisperKit, .parakeet]
        guard let engine = engines.first(where: { $0 != .appleSpeech && speechReady($0, whisperModel: whisperModel) }) else {
            throw Issue.localSpeech
        }
        let providers: [NotulenProvider] = [preferredProvider, .appleIntelligence, .ollama, .lmStudio]
        for provider in providers {
            if provider == .appleIntelligence, appleMinutesReady { return Selection(engine: engine, provider: provider) }
            #if os(macOS)
            if provider == .ollama || provider == .lmStudio,
               let service = LLMServiceFactory.service(for: provider) as? OpenAICompatibleLLMService,
               isLoopback(service.baseURL), !service.model.isEmpty {
                let models = provider == .ollama ? (await service.fetchModelsOllamaTags(localOnly: true) ?? [])
                    : await service.fetchModelList().models
                let matchesLatest = provider == .ollama && !service.model.contains(":") && models.contains("\(service.model):latest")
                if models.contains(service.model) || matchesLatest {
                    if provider == .ollama, await !service.isOllamaCompletionModel() { continue }
                    return Selection(engine: engine, provider: provider)
                }
            }
            #endif
        }
        throw Issue.localMinutes
    }

    static func selectOnline(speechIDs: [String], textIDs: [String], prices: [String: ModelPrice],
                             currentSpeech: String, currentMinutes: String) throws -> Selection {
        guard !speechIDs.isEmpty else { throw Issue.noSpeech }
        let speech = speechIDs.contains(currentSpeech) ? currentSpeech : CloudSTTProvider.openrouter.choices(listed: speechIDs)[0]
        let allowed = textIDs.filter { id in
            let modelPrices = [SuggestedModels.price(of: id), prices[id]].compactMap { $0 }
            return !modelPrices.isEmpty && modelPrices.allSatisfy(SuggestedModels.isWithinCap)
        }
        let preferred = [currentMinutes] + SuggestedModels.suggested(for: .openRouter) + allowed
        guard let minutes = preferred.first(where: allowed.contains) else { throw Issue.noMinutes }
        return Selection(engine: .cloudAPI, provider: .openRouter, speechModel: speech, minutesModel: minutes, onlinePrices: prices)
    }

    private static func catalog(_ url: URL, key: String, session: URLSession) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let result: (Data, URLResponse)
        do { result = try await session.data(for: request) }
        catch is CancellationError { throw CancellationError() }
        catch { throw Issue.unreachable }
        let status = (result.1 as? HTTPURLResponse)?.statusCode
        if status == 401 || status == 403 { throw Issue.rejected }
        guard status == 200 else { throw Issue.unreachable }
        return result.0
    }

    static func online(key: String, defaults: UserDefaults = .standard, session: URLSession = .shared) async throws -> Selection {
        let base = OpenAICompatibleLLMService.openRouterBaseURL
        let speech = defaults.string(forKey: CloudSTTProvider.modelDefaultsKey) ?? ""
        let minutes = defaults.string(forKey: "openRouterModel") ?? ""
        async let speechData = catalog(CloudSTTProvider.openRouterTranscriptionModelsURL, key: key, session: session)
        async let textData = catalog(URL(string: base + "/models/user")!, key: key, session: session)
        let (audio, text) = try await (speechData, textData)
        let speechIDs = CloudSTTProvider.transcriptionModelIds(audio)
        guard let audioRoot = try? JSONSerialization.jsonObject(with: audio) as? [String: Any],
              audioRoot["data"] is [[String: Any]],
              let root = try? JSONSerialization.jsonObject(with: text) as? [String: Any],
              let models = root["data"] as? [[String: Any]] else { throw Issue.unreachable }
        let textModels = models.filter {
            let architecture = $0["architecture"] as? [String: Any]
            let outputs = architecture?["output_modalities"] as? [String]
            let inputs = architecture?["input_modalities"] as? [String]
            return (outputs?.contains("text") ?? true) && (inputs?.contains("text") ?? true)
        }
        let prices = SuggestedModels.reportedPrices(textModels)
        return try selectOnline(speechIDs: speechIDs, textIDs: textModels.compactMap { $0["id"] as? String }.sorted(),
                                prices: prices, currentSpeech: speech, currentMinutes: minutes)
    }

    static func speechDestination(engine: LocalTranscriberEngine, whisperModel: String, cloudProvider: CloudSTTProvider,
                                  cloudURL: String, cloudModel: String) -> String {
        let unset = String(localized: "Nog instellen")
        if engine == .cloudAPI {
            guard KeychainService.shared.load(for: cloudProvider.keychainKey)?.isEmpty == false else { return unset }
            if cloudProvider == .custom {
                guard !cloudURL.isEmpty, !cloudModel.isEmpty else { return unset }
                return isLoopback(cloudURL) ? deviceName : String(localized: "Via je eigen server")
            }
            return String(localized: "Via \(cloudProvider.displayName)")
        }
        if engine == .appleSpeech {
            guard speechReady(engine, whisperModel: whisperModel) else { return unset }
            if SFSpeechRecognizer(locale: Locale(identifier: "nl-NL"))?.supportsOnDeviceRecognition != true {
                return String(localized: "Via Apple Spraakherkenning")
            }
        }
        return speechReady(engine, whisperModel: whisperModel) ? deviceName : unset
    }

    static func minutesDestination(_ provider: NotulenProvider, ollamaURL: String, lmStudioURL: String,
                                   requireConfiguration: Bool = true) -> String {
        let unset = String(localized: "Nog instellen")
        switch provider {
        case .appleIntelligence:
            return !requireConfiguration || appleMinutesReady ? deviceName : unset
        case .ollama, .lmStudio:
            let address = provider == .ollama ? ollamaURL : lmStudioURL
            if provider == .ollama, OpenAICompatibleLLMService.isOllamaCloudModel(SuggestedModels.currentModel(for: .ollama)) {
                return String(localized: "Via Ollama Cloud")
            }
            if isLoopback(address) {
                #if os(iOS)
                if requireConfiguration { return unset }
                #endif
                return deviceName
            }
            if provider == .ollama, URL(string: address)?.host?.lowercased() == "ollama.com" {
                if requireConfiguration && KeychainService.shared.load(for: "ollamaApiKey")?.isEmpty != false { return unset }
                return String(localized: "Via Ollama Cloud")
            }
            guard !address.isEmpty else { return unset }
            return String(localized: "Via je \(provider.displayName)-server")
        case .openAICompatible:
            guard let config = CloudAIConfiguration.selected(), !config.baseURL.isEmpty, !config.model.isEmpty else { return unset }
            return isLoopback(config.baseURL) ? deviceName : String(localized: "Via je eigen server")
        default:
            return !requireConfiguration || provider.hasAPIKey ? String(localized: "Via \(provider.displayName)") : unset
        }
    }
}

struct ProcessingDestinations: View {
    let speech: String
    let minutes: String

    var body: some View {
        VStack(alignment: .leading, spacing: TS.Spacing.sm) {
            row("Opname uitschrijven", speech)
            Divider()
            row("Notulen maken", minutes)
        }
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: TS.Spacing.md) {
                Text(title).fontWeight(.semibold).fixedSize()
                Spacer()
                Text(value).foregroundStyle(.secondary).fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.semibold)
                Text(value).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct ProcessingSetupView: View {
    var firstRun = false
    let onDone: () -> Void
    let onClose: () -> Void

    @AppStorage("localTranscriber") private var engine = LocalTranscriberEngine.whisperKit
    @AppStorage("whisperModel") private var whisperModel = LocalTranscriberFactory.defaultWhisperModel
    @AppStorage("notulenProvider") private var provider = NotulenProvider.installDefault()
    @State private var online: Bool?
    @State private var step = 0
    @State private var savedKey = false
    @State private var replaceKey = false
    @State private var draft = ""
    @State private var testedKey: String?
    @State private var selection: ProcessingSetup.Selection?
    @State private var localReason: String?
    @State private var recommendLocal = false
    @State private var error: String?
    @State private var checking = false
    @AccessibilityFocusState private var headingFocused: Bool

    private let notice: LocalizedStringKey = "Je audio gaat naar OpenRouter om uit te schrijven. De uitgeschreven tekst gaat naar OpenRouter om notulen te maken. Gebruik kan geld kosten."

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TS.Spacing.lg) {
                Text(step == 0 ? "Waar wil je de opname en notulen verwerken?" :
                        step == 1 ? "Maak je keuze gebruiksklaar" : "Controleer je keuze")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($headingFocused)
                if step == 0 {
                    VStack(alignment: .leading, spacing: TS.Spacing.xs) {
                        if recommendLocal {
                            Text("Advies voor dit apparaat: Op dit apparaat").fontWeight(.semibold)
                        } else {
                            Text("Advies voor dit apparaat: Online via OpenRouter").fontWeight(.semibold)
                            Text("Je apparaat hoeft de opname en de notulen dan niet zelf te verwerken.")
                        }
                        if let localReason { Text(localReason).foregroundStyle(.secondary) }
                    }
                    Picker("Kies waar het werk gebeurt", selection: $online) {
                        Text("Kies waar het werk gebeurt").tag(nil as Bool?)
                        Text("Op dit apparaat").tag(Optional(false))
                        Text("Online via OpenRouter").tag(Optional(true))
                    }
                    if online == true { Text(notice) }
                } else if step == 1 {
                    if online == true {
                        Text(notice)
                        if savedKey && !replaceKey {
                            Text("Je opgeslagen OpenRouter-sleutel wordt voor beide taken gebruikt.")
                            Button("Andere sleutel gebruiken") { replaceKey = true }
                        } else {
                            SecureField("OpenRouter-sleutel", text: $draft)
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                        }
                        Link("OpenRouter-sleutels beheren", destination: URL(string: "https://openrouter.ai/settings/keys")!)
                    } else {
                        Text("ThoughtVault controleert of beide lokale modellen klaarstaan.")
                    }
                } else {
                    let destination = online == true ? String(localized: "Via OpenRouter") : ProcessingSetup.deviceName
                    ProcessingDestinations(speech: destination, minutes: destination)
                    if online == true { Text(notice) }
                    if NotuleGenerator.fallbackProvider(for: provider) != nil {
                        Text("Bij een fout schakelt ThoughtVault met deze keuze niet over naar een andere aanbieder.")
                    }
                }
                if let error { Text(error).foregroundStyle(.red).accessibilityAddTraits(.updatesFrequently) }
                ViewThatFits(in: .horizontal) {
                    HStack { backButton; Spacer(); nextButton }
                    VStack(alignment: .leading) { backButton; nextButton }
                }
            }
            .padding(TS.Spacing.lg)
            .frame(maxWidth: 570)
            .frame(maxWidth: .infinity)
        }
        .tint(Color.brandPrimary)
        .disabled(checking)
        .interactiveDismissDisabled(checking)
        .onChange(of: step) { _, _ in headingFocused = true }
        .task {
            savedKey = KeychainService.shared.load(for: ProcessingSetup.keyName)?.isEmpty == false
            do {
                _ = try await ProcessingSetup.local(whisperModel: whisperModel, preferredEngine: engine, preferredProvider: provider)
                #if os(iOS)
                // On iPhone and iPad the local path requires device-supported Apple Intelligence.
                recommendLocal = true
                localReason = String(localized: "De modellen voor uitschrijven en notulen maken staan klaar op dit apparaat.")
                #else
                localReason = String(localized: "De snelheid van beide lokale taken is op dit apparaat nog niet vastgesteld.")
                #endif
            } catch { localReason = error.localizedDescription }
        }
    }

    private var backButton: some View {
        Button(step == 0 ? (firstRun ? "Later instellen" : "Annuleren") : "Terug") {
            if step == 0 { onClose() }
            else {
                step -= 1
                selection = nil
                testedKey = nil
                error = nil
            }
        }
        .buttonStyle(.bordered)
    }

    private var nextButton: some View {
        Button(checking ? "Even geduld…" : step == 0 ? "Volgende" : step == 1 ? "Controleren" : "Instelling opslaan") {
            error = nil
            if step == 0 { step = 1 }
            else if step == 1 {
                guard !checking else { return }
                checking = true
                Task { await prepare() }
            } else { apply() }
        }
        .buttonStyle(.borderedProminent)
        .disabled(online == nil)
    }

    private func prepare() async {
        defer { checking = false }
        do {
            if online == true {
                let key = savedKey && !replaceKey ? KeychainService.shared.load(for: ProcessingSetup.keyName) ?? ""
                    : draft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty else {
                    error = String(localized: "Vul je OpenRouter-sleutel in om beide taken te controleren.")
                    return
                }
                selection = try await ProcessingSetup.online(key: key)
                testedKey = key
            } else {
                selection = try await ProcessingSetup.local(whisperModel: whisperModel, preferredEngine: engine, preferredProvider: provider)
            }
            step = 2
        } catch { self.error = error.localizedDescription }
    }

    private func apply() {
        guard let selection else { return }
        do {
            try selection.apply {
                guard let testedKey else { return }
                if replaceKey || !savedKey { try KeychainService.shared.save(testedKey, for: ProcessingSetup.keyName) }
                else if testedKey != KeychainService.shared.load(for: ProcessingSetup.keyName) { throw ProcessingSetup.Issue.keyChanged }
            }
            onDone()
        } catch let issue as ProcessingSetup.Issue {
            error = issue.localizedDescription
        } catch {
            self.error = String(localized: "Opslaan in Sleutelhanger is mislukt. Controleer de toegang en probeer opnieuw.")
        }
    }
}
