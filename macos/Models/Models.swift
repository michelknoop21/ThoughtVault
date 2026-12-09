// Models.swift
// ThoughtVault
// com.buildmind.ThoughtVault
//
// Core data models for the ThoughtVault app.

import Foundation
import SwiftUI

// MARK: - DateParsing

/// Parse date strings from the backend which may come in various ISO8601 formats.
/// Python's datetime.isoformat() on naive datetimes produces "yyyy-MM-ddTHH:mm:ss.ffffff"
/// without timezone suffix, which ISO8601DateFormatter cannot parse.
enum DateParsing {
    nonisolated(unsafe) private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = {
        ISO8601DateFormatter()
    }()

    nonisolated(unsafe) private static let noTzFrac: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    nonisolated(unsafe) private static let noTz: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    nonisolated(unsafe) private static let spaceSeparated: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    static func parse(_ string: String) -> Date? {
        isoFrac.date(from: string)
            ?? iso.date(from: string)
            ?? noTzFrac.date(from: string)
            ?? noTz.date(from: string)
            ?? spaceSeparated.date(from: string)
    }
}

// MARK: - TaskStatus

enum TaskStatus: String, Codable, Sendable {
    case pending
    case downloading
    case converting
    case transcribing
    case transcribed
    case queued
    case processingWebhook = "processing_webhook"
    case generatingLocal = "generating_local"
    case completed
    case error

    /// Task history can still hold "uploading" from the removed server upload; that task can never finish.
    init(from decoder: Decoder) throws {
        self = TaskStatus(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .error
    }

    /// True for all active/in-progress states, false only for terminal states.
    var isActive: Bool {
        switch self {
        case .completed, .error: return false
        default: return true
        }
    }

    /// Normalized progress value from 0.0 to 1.0.
    var progress: Double {
        switch self {
        case .pending:           return 0.0
        case .downloading:       return 0.10
        case .converting:        return 0.25
        case .transcribing:      return 0.45
        case .transcribed:       return 0.60
        case .queued:            return 0.65
        case .processingWebhook: return 0.85
        case .generatingLocal:   return 0.90
        case .completed:         return 1.0
        case .error:             return 0.0
        }
    }

    /// Dutch display name for use in the UI.
    var displayName: String {
        switch self {
        case .pending:           return "Wachten"
        case .downloading:       return "Downloaden..."
        case .converting:        return "Converteren"
        case .transcribing:      return "Transcriberen"
        case .transcribed:       return "Getranscribeerd"
        case .queued:            return "In wachtrij"
        case .processingWebhook: return "Verwerken"
        case .generatingLocal:   return "Lokaal genereren"
        case .completed:         return "Voltooid"
        case .error:             return "Fout"
        }
    }
}

// MARK: - CloudAIConfiguration

/// A user-defined OpenAI-compatible endpoint. The API key lives in the Keychain.
struct CloudAIConfiguration: Codable, Identifiable, Equatable {
    static let selectedKey = "selectedCloudAIConfiguration"

    var id: String = UUID().uuidString
    var name: String = "Nieuwe aanbieder"
    var baseURL: String = "https://"
    var model: String = ""
    var keychainKey: String { Self.keychainKey(for: id) }

    static func keychainKey(for id: String) -> String { "cloudAI-" + id }

    static func load(defaults: UserDefaults = .standard) -> [Self] {
        guard let data = defaults.data(forKey: "cloudAIConfigurations") else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }

    static func save(_ configurations: [Self], defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(configurations) { defaults.set(data, forKey: "cloudAIConfigurations") }
    }

    static func selected(defaults: UserDefaults = .standard) -> Self? {
        let id = defaults.string(forKey: selectedKey)
        return load(defaults: defaults).first { $0.id == id }
    }
}

// MARK: - NotulenProvider

enum NotulenProvider: String, Codable, Sendable, CaseIterable, Identifiable {
    case ollama         // Local Ollama instance
    case lmStudio       // Local LM Studio instance
    case appleIntelligence  // Apple Intelligence (macOS 26+ / iOS 26+)
    case openAI         // Hosted, user's own API key
    case anthropic      // Hosted, user's own API key
    case ollamaCloud    // Hosted Ollama (https://ollama.com), user's own API key
    case openAICompatible  // Any HTTPS endpoint with the OpenAI chat API
    case openRouter     // Hosted (https://openrouter.ai), user's own API key

    var id: String { rawValue }

    /// Dutch display name.
    var displayName: String {
        switch self {
        case .ollama:            return "Ollama (lokaal)"
        case .lmStudio:          return "LM Studio (lokaal)"
        case .appleIntelligence: return "Apple Intelligence"
        case .openAI:            return "ChatGPT"
        case .anthropic:         return "Claude"
        case .ollamaCloud:       return "Ollama Cloud"
        case .openAICompatible:  return "OpenAI-compatibel"
        case .openRouter:        return "OpenRouter"
        }
    }

    /// Keychain key of the user's own API key for hosted providers; nil for the rest.
    var apiKeyKeychainKey: String? {
        switch self {
        case .openAI:    return "openAIApiKey"
        case .anthropic: return "anthropicApiKey"
        case .ollamaCloud: return "ollamaApiKey"
        case .openRouter: return "openRouterApiKey"
        case .openAICompatible:
            let id = UserDefaults.standard.string(forKey: CloudAIConfiguration.selectedKey) ?? ""
            return id.isEmpty ? nil : CloudAIConfiguration.keychainKey(for: id)
        default:         return nil
        }
    }

    /// Provider name for error messages.
    var studioNameForErrors: String { self == .anthropic ? "Claude" : displayName }

    /// True when a hosted provider has an API key stored.
    var hasAPIKey: Bool {
        guard let key = apiKeyKeychainKey else { return false }
        return !(KeychainService.shared.load(for: key) ?? "").isEmpty
    }

    /// Step-2 audit checks in flight for a long meeting: 8 for a hosted provider, 4 for a local model (DEC-065).
    /// Ollama and LM Studio count as hosted only with an https URL to a public host, as on Windows.
    var auditNoteConcurrency: Int {
        let hosted: Bool
        switch self {
        case .openAI, .anthropic, .ollamaCloud, .openAICompatible, .openRouter: hosted = true
        case .ollama: hosted = isHostedURL(UserDefaults.standard.string(forKey: "ollamaURL") ?? "")
        case .lmStudio: hosted = isHostedURL(UserDefaults.standard.string(forKey: "lmStudioURL") ?? "")
        case .appleIntelligence: hosted = false
        }
        return hosted ? NotuleAudit.hostedAuditConcurrency : NotuleAudit.auditConcurrency
    }

    /// Default local-mode provider for the current platform.
    /// macOS can run Ollama locally, so it stays the default there. iOS/iPadOS cannot run
    /// Ollama on-device, so it prefers on-device Apple Intelligence when available and
    /// otherwise falls back to Ollama (which must then point at a remote server URL).
    static var platformDefault: NotulenProvider {
        #if os(iOS)
        #if canImport(FoundationModels)
        if #available(iOS 26, *), AppleFoundationModelService.unavailabilityReason == nil {
            return .appleIntelligence
        }
        #endif
        return .ollama
        #else
        return .ollama
        #endif
    }

    /// Local, unsynced flag: true for installs that existed before OpenRouter became the default.
    static let legacyDefaultKey = "notulenLegacyDefault"

    /// Fallback when no provider is stored: existing installs keep the platform default, new ones start on OpenRouter.
    static func installDefault(defaults: UserDefaults = .standard) -> NotulenProvider {
        defaults.bool(forKey: legacyDefaultKey) ? platformDefault : .openRouter
    }

    /// The stored provider (an unknown value reads as Ollama), else the install default.
    static func configured(defaults: UserDefaults = .standard) -> NotulenProvider {
        guard let raw = defaults.string(forKey: "notulenProvider") else { return installDefault(defaults: defaults) }
        return NotulenProvider(rawValue: raw) ?? .ollama
    }

    /// Decides once whether this install predates the OpenRouter default. Runs before settings
    /// sync starts and never writes `notulenProvider`, which would be pushed to iCloud.
    static func decideLegacyDefault(defaults: UserDefaults, storeExists: Bool) {
        guard defaults.object(forKey: legacyDefaultKey) == nil else { return }
        defaults.set(storeExists || defaults.object(forKey: "hasCompletedOnboarding") != nil, forKey: legacyDefaultKey)
    }
}

/// Remote https endpoint (not localhost, a private LAN address or a bare/.local host). Same rule as
/// `isHostedURL` in windows/src/services/ollamaModels.ts.
func isHostedURL(_ string: String) -> Bool {
    guard let url = URL(string: string), url.scheme?.lowercased() == "https",
          let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
          host.contains("."), !host.hasSuffix(".local"), !host.hasSuffix(".localhost") else { return false }
    return host.range(of: #"^(127|10)\.|^192\.168\.|^169\.254\.|^172\.(1[6-9]|2\d|3[01])\."#, options: .regularExpression) == nil
}

// MARK: - RecordingMode

enum RecordingMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case microphone
    case systemAudio
    case combined

    var id: String { rawValue }

    /// Only microphone recording is available on iOS; system audio requires macOS.
    var availableOnIOS: Bool {
        switch self {
        case .microphone: return true
        case .systemAudio, .combined: return false
        }
    }

    /// Dutch display name.
    var displayName: String {
        switch self {
        case .microphone:  return "Microfoon"
        case .systemAudio: return "Systeemgeluid"
        case .combined:    return "Gecombineerd"
        }
    }

    /// SF Symbol name for the mode.
    var iconName: String {
        switch self {
        case .microphone:  return "mic.fill"
        case .systemAudio: return "speaker.wave.2.fill"
        case .combined:    return "waveform"
        }
    }
}

// MARK: - RecordingState

enum RecordingState: Equatable, Sendable {
    case idle
    case preparing
    case recording
    case paused
    case stopping
    case error(String)

    /// True only for actively recording or paused states.
    var isRecording: Bool {
        switch self {
        case .recording, .paused: return true
        default: return false
        }
    }
}

// MARK: - Profile

// ⚠️ COLLISION WARNING: Do NOT rename or reuse `Profile` for person-identity concepts.
// `PersonProfile` (@Model, PersonProfile.swift) is the new type for people/self-profile.
// `Profile` here is the notule-style template (zakelijk, informeel, etc.) — keep separate.
struct Profile: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var description: String?
    var icon: String?
    var systemPrompt: String?
    var notulePrompt: String?
    var template: String?
    var isDefault: Bool?
    /// Default `NotuleDetailLevel` raw value from the bundled templates; nil means volledig.
    var detailLevel: String? = nil

    // MARK: Default profiles

    static let zakelijk = Profile(
        id: "zakelijk",
        name: "Zakelijk",
        description: "Zakelijke vergadernotulen",
        icon: "briefcase.fill",
        systemPrompt: "Je bent een professionele notulist die zakelijke vergaderingen nauwkeurig en beknopt samenvat.",
        notulePrompt: "Maak professionele notulen van deze vergadering. Includeer: aanwezigen (indien vermeld), agendapunten, besluiten, actiepunten met eigenaar en deadline, en een korte samenvatting.",
        template: nil,
        isDefault: true
    )

    static let informeel = Profile(
        id: "informeel",
        name: "Informeel",
        description: "Informele gesprekssamenvattingen",
        icon: "bubble.left.and.bubble.right.fill",
        systemPrompt: "Je bent een vriendelijke assistent die gesprekken in begrijpelijke taal samenvat.",
        notulePrompt: "Vat dit gesprek samen in een informele, leesbare stijl. Benoem de belangrijkste onderwerpen en afspraken die zijn gemaakt.",
        template: nil,
        isDefault: true
    )

    static let technisch = Profile(
        id: "technisch",
        name: "Technisch",
        description: "Technische vergadernotulen",
        icon: "wrench.and.screwdriver.fill",
        systemPrompt: "Je bent een technische notulist gespecialiseerd in software ontwikkeling en IT-projecten.",
        notulePrompt: "Maak technische notulen van dit overleg. Focus op: architectuurbesluiten, technische afspraken, bugs/issues besproken, sprint-items, en actiepunten voor het team.",
        template: nil,
        isDefault: true
    )

    static let handleiding = Profile(
        id: "handleiding",
        name: "Handleiding",
        description: "Eindgebruikershandleiding op basis van ingesproken schermopnames",
        icon: "book.fill",
        systemPrompt: "Je bent een technisch schrijver die ingesproken walkthroughs omzet naar stapsgewijze eindgebruikershandleidingen.",
        notulePrompt: "Analyseer deze ingesproken walkthrough en maak er een gestructureerde handleiding van. Benoem schermen, knoppen, menu's en velden. Structureer per functionaliteit met genummerde stappen.",
        template: nil,
        isDefault: true
    )

    static let blogSamenvatting = Profile(
        id: "blog_samenvatting",
        name: "Blog Samenvatting",
        description: "Blogklare samenvatting van een ingesproken verhaal",
        icon: "doc.richtext.fill",
        systemPrompt: "Je bent een contentschrijver die audio omzet naar een blogklare samenvatting.",
        notulePrompt: "Maak een blogklare samenvatting van deze opname met een pakkende titel, kernboodschap en heldere alinea's.",
        template: nil,
        isDefault: true
    )

    static let notitie = Profile(
        id: "notitie",
        name: "Notitie",
        description: "Korte gedachten en ideeën → Obsidian-notitie",
        icon: "note.text",
        systemPrompt: "Je bent een assistent die gesproken notities opschont tot leesbare tekst. Behoud de toon en inhoud, verwijder alleen vulwoorden en herhalingen. Maak géén samenvatting, structuur of notulen — gewoon schone, leesbare tekst.",
        notulePrompt: "Schonk deze gesproken tekst op tot een leesbare notitie. Behoud de originele betekenis, toon en alle details. Verwijder alleen vulwoorden (uh, eh, nou), herhalingen en aarzelingen. Maak géén samenvatting, géén structuur, géén notulen — gewoon schone tekst die direct in Obsidian kan worden opgeslagen.",
        template: nil,
        isDefault: true
    )

    /// Only current built-ins appear for new recordings. The static legacy
    /// definitions above remain available when reading old document IDs.
    static var defaults: [Profile] {
        ProfileTemplates.entries.filter { $0.id != "prospectflow_offerte" || ProspectFlowService.hasVerifiedKey }.map { entry in
            Profile(id: entry.id, name: entry.name, description: entry.description,
                    icon: entry.icon, systemPrompt: entry.systemPrompt,
                    notulePrompt: entry.notulePrompt, template: entry.template,
                    isDefault: true, detailLevel: entry.detailLevel)
        }
    }

    var sectionNames: [String] {
        guard let template, template.contains("[Brongebonden inhoud]") else { return [] }
        return template.components(separatedBy: "<h2>").dropFirst().compactMap { part in
            guard let name = part.components(separatedBy: "</h2>").first, !name.isEmpty else { return nil }
            return name.replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&amp;", with: "&")
        }
    }

}

enum LocalProfileStore {
    private static let key = "localNotuleProfiles"

    static func load(defaults: UserDefaults = .standard) -> [Profile] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Profile].self, from: data)) ?? []
    }

    static func choices(defaults: UserDefaults = .standard) -> [Profile] {
        Profile.defaults + load(defaults: defaults).filter { $0.id != "prospectflow_offerte" }
    }

    static func save(_ profile: Profile, defaults: UserDefaults = .standard) throws {
        var profiles = load(defaults: defaults)
        profiles.removeAll { $0.id == profile.id }
        profiles.append(profile)
        defaults.set(try JSONEncoder().encode(profiles), forKey: key)
    }

    static func delete(id: String, defaults: UserDefaults = .standard) throws {
        let profiles = load(defaults: defaults).filter { $0.id != id }
        defaults.set(try JSONEncoder().encode(profiles), forKey: key)
    }
}

// MARK: - TranscriptTask

struct TranscriptTask: Identifiable, Codable, Sendable {
    /// Local client-side UUID (also used as `Identifiable` key).
    var id: String
    /// Server-assigned task identifier (used for SSE streams and status polling).
    var taskId: String
    var filename: String
    var status: TaskStatus
    var rawTranscription: String?
    var notuleHtml: String?
    var errorMessage: String?
    var localAudioPath: String?
    var progress: Double
    var tags: [String]
    var profileId: String?
    var createdAt: Date?
    var username: String?
    /// Client-only note shown instead of the status name (not encoded).
    var statusDetail: String?

    enum CodingKeys: String, CodingKey {
        case id
        case taskId = "task_id"
        case filename
        case status
        case rawTranscription = "raw_transcription"
        case notuleHtml = "notule_html"
        case errorMessage = "error_message"
        case localAudioPath = "local_audio_path"
        case progress
        case tags
        case profileId = "profile_id"
        case createdAt = "created_at"
        case username
    }

    private enum ResultCodingKey: String, CodingKey { case result }

    init(
        id: String = UUID().uuidString,
        taskId: String = "",
        filename: String = "",
        status: TaskStatus = .pending,
        rawTranscription: String? = nil,
        notuleHtml: String? = nil,
        errorMessage: String? = nil,
        localAudioPath: String? = nil,
        progress: Double = 0.0,
        tags: [String] = [],
        profileId: String? = nil,
        createdAt: Date? = nil,
        username: String? = nil
    ) {
        self.id = id
        self.taskId = taskId
        self.filename = filename
        self.status = status
        self.rawTranscription = rawTranscription
        self.notuleHtml = notuleHtml
        self.errorMessage = errorMessage
        self.localAudioPath = localAudioPath
        self.progress = progress
        self.tags = tags
        self.profileId = profileId
        self.createdAt = createdAt
        self.username = username
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        let decodedTaskId = try container.decodeIfPresent(String.self, forKey: .taskId) ?? ""
        let decodedId = try container.decodeIfPresent(String.self, forKey: .id)
        self.id = decodedId.flatMap { $0.isEmpty ? nil : $0 } ?? (decodedTaskId.isEmpty ? UUID().uuidString : decodedTaskId)
        self.taskId = decodedTaskId
        self.filename = try container.decodeIfPresent(String.self, forKey: .filename) ?? ""

        if let rawStatus = try container.decodeIfPresent(String.self, forKey: .status),
           let parsedStatus = TaskStatus(rawValue: rawStatus) {
            self.status = parsedStatus
        } else if let rawStatus = try container.decodeIfPresent(String.self, forKey: .status),
                  ["failed", "cancelled", "canceled"].contains(rawStatus) {
            // Terminal server statuses (as on Windows); must not fall back to an active state.
            self.status = .error
        } else {
            self.status = .pending
        }

        self.rawTranscription = try container.decodeIfPresent(String.self, forKey: .rawTranscription)
        self.notuleHtml = try container.decodeIfPresent(String.self, forKey: .notuleHtml)
            ?? decoder.container(keyedBy: ResultCodingKey.self).decodeIfPresent(String.self, forKey: .result)
        self.errorMessage = try container.decodeIfPresent(String.self, forKey: .errorMessage)
        self.localAudioPath = try container.decodeIfPresent(String.self, forKey: .localAudioPath)
        self.progress = try container.decodeIfPresent(Double.self, forKey: .progress) ?? 0.0
        self.tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.profileId = try container.decodeIfPresent(String.self, forKey: .profileId)
        self.createdAt = Self.decodeDateLossy(from: container, key: .createdAt)
        self.username = try container.decodeIfPresent(String.self, forKey: .username)
    }

    private static func decodeDateLossy(from container: KeyedDecodingContainer<CodingKeys>, key: CodingKeys) -> Date? {
        if let date = try? container.decodeIfPresent(Date.self, forKey: key) {
            return date
        }
        if let rawString = try? container.decodeIfPresent(String.self, forKey: key),
           !rawString.isEmpty {
            if let parsed = DateParsing.parse(rawString) { return parsed }
        }
        if let unix = try? container.decodeIfPresent(Double.self, forKey: key) {
            return Date(timeIntervalSince1970: unix)
        }
        return nil
    }
}

extension TranscriptTask {
    /// Local processing updates `progress` live; other states use the status step.
    var displayProgress: Double {
        status == .transcribing || status == .generatingLocal ? progress : status.progress
    }

    var statusLabel: String { statusDetail ?? status.displayName }
}

// MARK: - Transcript

struct Transcript: Identifiable, Codable, Hashable, Sendable {
    var id: String
    /// Server-assigned task identifier used for all API calls (detail, update, delete).
    var taskId: String
    var title: String
    var date: Date
    var rawTranscription: String?
    var notuleHtml: String?
    var tags: [String]
    var createdAt: String?
    var duration: Double?
    var profileName: String?
    var mergeSourcesJSON: String?
    var documentBrandingJSON: String?

    enum CodingKeys: String, CodingKey {
        case id
        case taskId = "task_id"
        case title
        case date
        case rawTranscription = "raw_transcription"
        case notuleHtml = "notule_html"
        case tags
        case createdAt = "created_at"
        case duration
        case profileName = "profile_name"
        case mergeSourcesJSON = "merge_sources_json"
        case documentBrandingJSON = "document_branding_json"
        // Backend sometimes returns these alternative field names
        case transcription
        case result
        case filename
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        // Decode task_id (used for all API calls)
        let decodedTaskId = try container.decodeIfPresent(String.self, forKey: .taskId) ?? ""

        // Flexible ID decoding: accept both String and Int from backend
        if let stringId = try? container.decode(String.self, forKey: .id) {
            id = stringId
        } else if let intId = try? container.decode(Int.self, forKey: .id) {
            id = String(intId)
        } else {
            id = UUID().uuidString
        }

        // Use task_id for API calls; fall back to id if task_id is absent
        taskId = decodedTaskId.isEmpty ? id : decodedTaskId

        // Flexible title: fall back to filename
        let decodedTitle = try? container.decodeIfPresent(String.self, forKey: .title)
        let decodedFilename = try? container.decodeIfPresent(String.self, forKey: .filename)
        title = decodedTitle ?? decodedFilename ?? "Naamloze opname"

        // Flexible date decoding: try `date` field, fall back to `created_at`
        let rawCreatedAt = try? container.decodeIfPresent(String.self, forKey: .createdAt)
        let dateString = (try? container.decodeIfPresent(String.self, forKey: .date)) ?? rawCreatedAt

        if let ds = dateString {
            if let parsed = DateParsing.parse(ds) {
                date = parsed
            } else {
                AppLog(category: "Transcript").error("Failed to parse Transcript date: \(LogRedact.mask(ds))")
                date = Date()
            }
        } else {
            date = Date()
        }

        // Flexible field names: raw_transcription or transcription
        rawTranscription = (try? container.decodeIfPresent(String.self, forKey: .rawTranscription))
            ?? (try? container.decodeIfPresent(String.self, forKey: .transcription))

        // Flexible field names: notule_html or result
        notuleHtml = (try? container.decodeIfPresent(String.self, forKey: .notuleHtml))
            ?? (try? container.decodeIfPresent(String.self, forKey: .result))

        tags = (try? container.decodeIfPresent([String].self, forKey: .tags)) ?? []
        createdAt = rawCreatedAt
        duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        profileName = try container.decodeIfPresent(String.self, forKey: .profileName)
        mergeSourcesJSON = try container.decodeIfPresent(String.self, forKey: .mergeSourcesJSON)
        documentBrandingJSON = try container.decodeIfPresent(String.self, forKey: .documentBrandingJSON)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(taskId, forKey: .taskId)
        try container.encode(title, forKey: .title)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        try container.encode(formatter.string(from: date), forKey: .date)
        try container.encodeIfPresent(rawTranscription, forKey: .rawTranscription)
        try container.encodeIfPresent(notuleHtml, forKey: .notuleHtml)
        try container.encode(tags, forKey: .tags)
        try container.encodeIfPresent(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(duration, forKey: .duration)
        try container.encodeIfPresent(profileName, forKey: .profileName)
        try container.encodeIfPresent(mergeSourcesJSON, forKey: .mergeSourcesJSON)
        try container.encodeIfPresent(documentBrandingJSON, forKey: .documentBrandingJSON)
    }

    init(
        id: String = UUID().uuidString,
        taskId: String = "",
        title: String,
        date: Date = Date(),
        rawTranscription: String? = nil,
        notuleHtml: String? = nil,
        tags: [String] = [],
        createdAt: String? = nil,
        duration: Double? = nil,
        profileName: String? = nil,
        mergeSourcesJSON: String? = nil,
        documentBrandingJSON: String? = nil
    ) {
        self.id = id
        self.taskId = taskId.isEmpty ? id : taskId
        self.title = title
        self.date = date
        self.rawTranscription = rawTranscription
        self.notuleHtml = notuleHtml
        self.tags = tags
        self.createdAt = createdAt
        self.duration = duration
        self.profileName = profileName
        self.mergeSourcesJSON = mergeSourcesJSON
        self.documentBrandingJSON = documentBrandingJSON
    }
}

// MARK: - SavedRecording

struct SavedRecording: Identifiable, Sendable {
    let filename: String
    let date: Date
    let fileSize: Int64

    var id: String { filename }

    /// Human-readable file size string (KB or MB).
    /// Non-breaking space keeps number and unit on one line when the details wrap.
    var formattedSize: String {
        let mb = Double(fileSize) / 1_048_576
        if mb >= 1.0 {
            return String(format: "%.1f\u{00A0}MB", mb)
        } else {
            let kb = Double(fileSize) / 1_024
            return String(format: "%.0f\u{00A0}KB", kb)
        }
    }

    /// Dutch-localized date and time string.
    var formattedDate: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "nl_NL")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
