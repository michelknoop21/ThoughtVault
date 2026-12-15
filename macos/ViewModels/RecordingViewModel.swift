import AVFoundation
import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

private let log = AppLog(category: "RecordingVM")

// MARK: - RecordingViewModel

@MainActor
@Observable
final class RecordingViewModel {

    // MARK: - Published State

    #if os(macOS)
    var voysID: String?
    var voysPrevious: (RecordingMode, Profile?)?
    #endif
    var recordingState: RecordingState = .idle {
        didSet {
            #if os(macOS)
            if let previous = voysPrevious, !recordingState.isRecording, recordingState != .preparing, recordingState != .stopping {
                (selectedMode, selectedProfile) = previous
                voysPrevious = nil
                voysID = nil
            }
            #endif
            recordingStateDidChange(from: oldValue)
        }
    }
    @ObservationIgnored var onFailure: ((SupportStage, String) -> Void)?
    @ObservationIgnored var recordingFailureSupportMessage: String?
    /// The error behind the next `.error` recording state, for the failure log line; cleared on use.
    @ObservationIgnored var recordingFailureError: Error?
    /// Diagnostic of the last failure shown, read by the `onFailure` hook for the automatic report.
    @ObservationIgnored var lastFailureDiagnostic: FailureDiagnostic?
    /// Highest 25% step of local transcription progress logged per task.
    @ObservationIgnored var loggedTranscriptionQuarter: [String: Int] = [:]
    var updateInstalling = false
    var pendingRegenerations = 0
    @ObservationIgnored var mergeTask: Task<Transcript, Error>?
    var isMerging = false
    var updateIsBusy: Bool {
        switch recordingState {
        case .idle, .error: return activeTasks.contains { $0.status.isActive } || !localProcessingTasks.isEmpty || pendingRegenerations > 0
        default: return true
        }
    }
#if os(macOS)
    var selectedMode: RecordingMode = .combined
#else
    var selectedMode: RecordingMode = .microphone
#endif
    var selectedProfile: Profile?
    var availableProfiles: [Profile] = []
    var activeTasks: [TranscriptTask] = []
    var localGenerationProgress: Double = 0
    var isGeneratingLocally: Bool = false
    var lastFailedRecording: SavedRecording?
    var savedRecordings: [SavedRecording] = []
    var audioMixFallbackOccurred: Bool = false

    // MARK: - Agenda Seed

    /// The calendar event linked to the current (or most recent) recording.
    /// Set at recording start sites in ContentView; cleared after attendees are captured.
    var activeMeeting: CalendarEvent? = nil {
        didSet {
            if RecordingFeatures.enabled, let meeting = activeMeeting, oldValue?.id != meeting.id, recordingTitleMode == "automatic" { recordingTitleMode = "meeting" }
        }
    }
    var recordingTitleMode = "automatic" { didSet { saveQuickNoteDraft() } }
    var recordingTitle = "" { didSet { saveQuickNoteDraft() } }
    var currentCalendarMeeting: CalendarEvent? {
        activeMeeting ?? CalendarService.shared.upcomingMeetings.first { $0.date <= Date() && $0.endDate > Date() }
    }
    var recordingIdentity: RecordingIdentity {
        let meeting = recordingTitleMode == "meeting" ? currentCalendarMeeting : nil
        let manual = recordingTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return RecordingIdentity(title: meeting?.title ?? (recordingTitleMode == "manual" && !manual.isEmpty ? manual : nil),
                                 calendarID: meeting?.id, calendarTitle: meeting?.title, calendarStart: meeting?.date, calendarURL: nil)
    }

    /// Attendee emails captured from activeMeeting when stopAndUpload completes.
    /// The View layer observes this to trigger SeedReviewSheet after recordingState settles.
    var pendingSeedAttendees: [String]? = nil

    /// Directory person IDs manually selected for the current recording. Used for
    /// ad-hoc meetings with no calendar link so they still get a deelnemerslijst.
    /// Reset after each recording is dispatched.
    var selectedParticipantIDs: [String] = []
    /// "Snelle notitie" typed during the current recording; kept across pause/resume
    /// and saved while editing, then linked to the final audio file on stop.
    var quickNote: String = "" {
        didSet { saveQuickNoteDraft() }
    }

    func saveQuickNoteDraft() {
        guard recordingState == .recording || recordingState == .paused else { return }
        let url: URL?
        #if os(macOS)
        url = selectedMode == .systemAudio ? systemAudioCapture.currentOutputURL : audioRecorder.currentRecordingURL
        #else
        url = audioRecorder.currentRecordingURL
        #endif
        if let url {
            QuickNoteStore.saveDraft(quickNote, audioFilename: url.lastPathComponent)
            if RecordingFeatures.enabled { recordingIdentity.save(audioFilename: url.lastPathComponent) }
        }
    }

    // MARK: - Audio Properties (computed, @Observable-compatible)

    var frequencyBands: [Float] {
        #if os(macOS)
        switch selectedMode {
        case .microphone: return audioRecorder.frequencyBands
        case .systemAudio: return systemAudioCapture.frequencyBands
        case .combined: return zip(audioRecorder.frequencyBands, systemAudioCapture.frequencyBands).map(max)
        }
        #else
        return audioRecorder.frequencyBands
        #endif
    }

    /// Combined audio levels from the active recorder(s). In combined mode the
    /// levels from both audioRecorder and systemAudioCapture are merged using
    /// element-wise max so the waveform reflects both audio sources.
    var audioLevels: [Float] {
        switch selectedMode {
        case .microphone:
            return audioRecorder.audioLevels
        case .systemAudio:
#if os(macOS)
            return systemAudioCapture.audioLevels
#else
            return audioRecorder.audioLevels
#endif
        case .combined:
#if os(macOS)
            // Both sources use AudioEnvelopeProcessor at 30 Hz. Align their
            // newest samples in case one history has not filled up yet.
            let sys = Array(systemAudioCapture.audioLevels.suffix(audioRecorder.audioLevels.count))
            let mic = Array(audioRecorder.audioLevels.suffix(sys.count))
            return zip(mic, sys).map(max)
#else
            return audioRecorder.audioLevels
#endif
        }
    }

#if DEBUG
    /// Envelope pipeline diagnostics for the DEBUG waveform overlay.
    var meterDebugText: String {
#if os(macOS)
        // Manual screenshots (`-TVDebugSeed YES`) show the screen as a user sees it.
        if DebugScreenshotSeed.isEnabled { return "" }
        let meters: String
        switch selectedMode {
        case .microphone: meters = audioRecorder.meterDebugText
        case .systemAudio: meters = systemAudioCapture.meterDebugText
        case .combined: meters = audioRecorder.meterDebugText + " | " + systemAudioCapture.meterDebugText
        }
        return meters
#else
        audioRecorder.meterDebugText
#endif
    }
#endif

    /// Duration from the primary active recorder.
    var duration: TimeInterval {
#if os(macOS)
        if selectedMode == .systemAudio || selectedMode == .combined {
            return systemAudioCapture.duration
        }
#endif
        return audioRecorder.duration
    }

    // MARK: - Services

    let audioRecorder = AudioRecorder()
#if os(macOS)
    let systemAudioCapture = SystemAudioCapture()
#endif
    // MARK: - macOS Sleep Handling

#if os(macOS)
    var sleepInterruptedFileURL: URL?
    @ObservationIgnored
    nonisolated(unsafe) var sleepObserver: NSObjectProtocol?
    @ObservationIgnored
    nonisolated(unsafe) var wakeObserver: NSObjectProtocol?
#endif

    // MARK: - Private

    @ObservationIgnored
    private var pendingRemovalTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored
    var localProcessingTasks: [String: Task<Void, Never>] = [:]

    // MARK: - Init

    init() {
        audioRecorder.onSilentFailure = { [weak self] error in
            guard let self else { return }
            Task { @MainActor in
                self.recordingFailureError = error
                self.recordingState = .error(error.localizedDescription)
            }
        }
        audioRecorder.onInterruption = { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                // The recorder already paused or resumed itself. Follow its state as it is now,
                // so two quick notifications cannot leave the screen behind.
                if self.audioRecorder.isPaused { self.pauseRecording(byUser: false) } else { self.resumeRecording(byUser: false) }
            }
        }

        loadSavedRecordings()

#if os(macOS)
        setupSleepWakeObservers()
#endif

        // Load profiles from API (restore saved selection if available)
        Task {
            await loadDefaultProfile(savedId: UserDefaults.standard.string(forKey: "defaultProfile") ?? "")
        }
    }

    deinit {
        mergeTask?.cancel()
        for task in pendingRemovalTasks.values { task.cancel() }
        for task in localProcessingTasks.values { task.cancel() }
#if os(macOS)
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
#endif
    }

    // MARK: - Profile Loading

    /// Reload the built-in and local profiles.
    func reloadProfiles() async {
        if !ProspectFlowService.hasVerifiedKey {
            availableProfiles.removeAll { $0.id == "prospectflow_offerte" }
            if selectedProfile?.id == "prospectflow_offerte" { selectedProfile = availableProfiles.first ?? Profile.defaults.first }
        }
        await loadDefaultProfile(savedId: UserDefaults.standard.string(forKey: "defaultProfile") ?? "")
    }

    private func loadDefaultProfile(savedId: String) async {
        await ProspectFlowService.validateKey()
        var profiles = LocalProfileStore.choices()

        if profiles.isEmpty {
            profiles = Profile.defaults
        }

        availableProfiles = profiles
        if let match = profiles.first(where: { $0.id == savedId }) {
            selectedProfile = match
        } else if let first = profiles.first {
            selectedProfile = first
        }
    }

    // MARK: - macOS Sleep / Wake

#if os(macOS)
    private func setupSleepWakeObservers() {
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.handleWillSleep()
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.handleDidWake()
            }
        }
    }
#endif

    // MARK: - Recording Lifecycle

    func startRecording() async {
        AppLog.clickPath.info("Opname starten")
        guard recordingState == .idle, !updateInstalling else { return }

        await MainActor.run {
            recordingState = .preparing
            audioMixFallbackOccurred = false
        }

        // Only microphone/combined capture needs the microphone permission.
        if selectedMode != .systemAudio {
            await audioRecorder.requestPermission()
            guard audioRecorder.hasPermission else {
                recordingState = .error("Microfoontoestemming geweigerd. Geef toegang via Instellingen.")
                return
            }
        }

        do {
            switch selectedMode {
            case .microphone:
                try await audioRecorder.startRecording()

            case .systemAudio:
#if os(macOS)
                try await systemAudioCapture.startCapture()
                PermissionManager.shared.recordSystemAudioResult(nil)
#else
                try await audioRecorder.startRecording()
#endif

            case .combined:
#if os(macOS)
                if let voysID, VoysDetector.shared.current != voysID {
                    recordingState = .idle
                    return
                }
                // Capture system audio via Core Audio and microphone via AVAudioRecorder.
                // The existing microphone pipeline remains separate.
                _ = try await systemAudioCapture.startCapture(includeMicrophone: false)
                PermissionManager.shared.recordSystemAudioResult(nil)
                try await audioRecorder.startRecording()
#else
                try await audioRecorder.startRecording()
#endif
            }

            await MainActor.run {
                // An interruption can pause the recorder before this state is set.
                recordingState = audioRecorder.isPaused ? .paused : .recording
                #if os(macOS)
                sleepInterruptedFileURL = nil
                #endif
            }

        } catch {
#if os(macOS)
            if selectedMode == .systemAudio || selectedMode == .combined {
                PermissionManager.shared.recordSystemAudioResult(error)
                _ = await systemAudioCapture.stopCapture()
            }
#endif
            _ = await audioRecorder.stopRecording()
            await MainActor.run {
                recordingFailureError = error
                recordingState = .error(error.localizedDescription)
            }
        }
    }

    func pauseRecording(byUser: Bool = true) {
        if byUser { AppLog.clickPath.info("Opname pauzeren") }
        guard case .recording = recordingState else { return }
#if os(macOS)
        if selectedMode != .systemAudio {
            audioRecorder.pauseRecording()
        }
        if selectedMode == .systemAudio || selectedMode == .combined {
            systemAudioCapture.pauseDurationTimer()
        }
#else
        audioRecorder.pauseRecording()
#endif
        recordingState = .paused
    }

    func resumeRecording(byUser: Bool = true) {
        if byUser { AppLog.clickPath.info("Opname hervatten") }
        guard case .paused = recordingState else { return }
#if os(macOS)
        if let voysID, VoysDetector.shared.current != voysID { return }
        if selectedMode != .systemAudio {
            audioRecorder.resumeRecording()
        }
#else
        audioRecorder.resumeRecording()
#endif
        // The recorder refused (a call or Siri still holds the session): stay paused, so the
        // screen never shows a running recording while nothing is captured.
        guard !(audioRecorder.isRecording && audioRecorder.isPaused) else {
            log.warning("Resume refused by the recorder; recording stays paused")
            return
        }
#if os(macOS)
        if selectedMode == .systemAudio || selectedMode == .combined {
            systemAudioCapture.resumeDurationTimer()
        }
#endif
        recordingState = .recording
    }

    func stopAndUpload() async {
        AppLog.clickPath.info("Opname stoppen")
        guard recordingState == .recording || recordingState == .paused else { return }

        log.info("[RecordingVM] stopAndUpload: state=\(recordingState), profile=\(LogRedact.mask(selectedProfile?.name ?? "nil"))")

        // Capture attendees before clearing activeMeeting (D-07 / T-02-06).
        // Signal is set after recordingState settles to .idle so the View layer
        // presents the sheet only when the UI is ready (Pitfall 3 avoidance).
        let identity = RecordingFeatures.enabled ? recordingIdentity : RecordingIdentity(title: nil, calendarID: nil, calendarTitle: nil, calendarStart: nil, calendarURL: nil)
        let capturedAttendees = (recordingTitleMode == "meeting" ? currentCalendarMeeting : activeMeeting)?.attendees ?? []
        activeMeeting = nil

        // Resolve the participant list (self + calendar attendees + manual picks)
        // before any early return so every dispatch path can carry it (D-B).
        let participants = PersonDirectoryService.shared.resolveParticipants(
            attendeeEmails: capturedAttendees,
            manualIDs: selectedParticipantIDs
        )
        selectedParticipantIDs = []

        await MainActor.run { recordingState = .stopping }

        // Determine final audio URL
        let finalURL: URL?

#if os(macOS)
        finalURL = await finishCapturedSession()
#else
        let micURL = await audioRecorder.stopRecording()
        finalURL = micURL
#endif

        guard let url = finalURL else {
            await MainActor.run {
                recordingState = .error("Opname is leeg of te kort om te verwerken.")
            }
            return
        }

        identity.save(audioFilename: url.lastPathComponent)
        recordingTitleMode = "automatic"
        recordingTitle = ""
        QuickNoteStore.save(quickNote, audioFilename: url.lastPathComponent)
        quickNote = ""

        // Validate file has actual audio content (16kHz mono 16-bit = ~32KB/sec, minimum 3 seconds)
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64 ?? 0
        log.info("[RecordingVM] stopAndUpload: fileSize=\(fileSize)")
        if fileSize < 96_000 {
            log.error("[RecordingVM] Recording file too small (\(fileSize) bytes), likely too short")
            await MainActor.run {
                recordingState = .error("Opname is te kort (minimaal 3 seconden). Probeer opnieuw.")
            }
            return
        }

        guard let profile = selectedProfile else {
            await MainActor.run {
                recordingState = .error("Geen profiel geselecteerd. Kies een profiel en probeer opnieuw.")
            }
            return
        }

        // Signal the View layer to present SeedReviewSheet after recordingState settles.
        // capturedAttendees is non-empty only when the recording was linked to a meeting.
        if !capturedAttendees.isEmpty {
            await MainActor.run {
                pendingSeedAttendees = capturedAttendees
            }
        }

        await dispatchProcessing(url: url, profile: profile, participants: participants)
    }

    /// Routes a finished audio file (live recording or imported) through local processing.
    func dispatchProcessing(url: URL, profile: Profile, participants: [Participant]) async {
        log.info("[RecordingVM] dispatchProcessing: path=local")
        await processLocally(url: url, profileId: profile.id, participants: participants)
    }

    /// Imports an external audio file (iPhone voice memo, dictaphone), copies it into
    /// the persistent Recordings directory and runs it through the standard pipeline.
    /// The picked URL is security-scoped (from .fileImporter).
    func importAudioFile(_ pickedURL: URL) async {
        AppLog.clickPath.info("Bestand importeren")
        guard !updateInstalling else { return }
        let accessed = pickedURL.startAccessingSecurityScopedResource()
        defer { if accessed { pickedURL.stopAccessingSecurityScopedResource() } }

        guard let profile = selectedProfile else {
            await MainActor.run {
                recordingState = .error("Geen profiel geselecteerd. Kies een profiel en probeer opnieuw.")
            }
            return
        }

        // Copy into Recordings/ → stable path for localAudioPath and "Opgeslagen opnames".
        let recordingsDir = AudioRecorder.recordingsDirectoryURL()
        let stamp = "import_\(Int(Date().timeIntervalSince1970))_"
        let type = (try? pickedURL.resourceValues(forKeys: [.contentTypeKey]))?.contentType
        let isVideo = type.map { $0.conforms(to: .audiovisualContent) && !$0.conforms(to: .audio) } ?? false
        let dest = recordingsDir.appendingPathComponent(
            stamp + (isVideo ? pickedURL.deletingPathExtension().lastPathComponent + ".wav" : pickedURL.lastPathComponent))
        do {
            if isVideo {
                try await AudioExtractor.extractAudio(from: pickedURL, to: dest)
            } else {
                try FileManager.default.copyItem(at: pickedURL, to: dest)
            }
        } catch {
            log.error("[RecordingVM] importAudioFile: import failed: \(LogRedact.mask(error.localizedDescription)) error=\(LogRedact.describe(error))")
            await MainActor.run {
                recordingFailureError = error
                recordingState = .error(isVideo ? error.localizedDescription : "Kon het audiobestand niet importeren.")
            }
            return
        }

        let participants = PersonDirectoryService.shared.resolveParticipants(
            attendeeEmails: [],
            manualIDs: selectedParticipantIDs
        )
        selectedParticipantIDs = []

        loadSavedRecordings()
        await dispatchProcessing(url: dest, profile: profile, participants: participants)
    }

    func cancelRecording() async {
        AppLog.clickPath.info("Opname annuleren")
        guard recordingState == .recording || recordingState == .paused else { return }

#if os(macOS)
        let captureResult = await systemAudioCapture.stopCapture()
#endif
        let sessionMicURL = await audioRecorder.stopRecording(discardingTooSmall: false)

        // Delete only this session's files
#if os(macOS)
        let discard = AudioRecorder.filesToDiscard(sessionMicURL: sessionMicURL, systemURL: captureResult.systemAudioURL, microphoneURL: captureResult.microphoneURL)
#else
        let discard = AudioRecorder.filesToDiscard(sessionMicURL: sessionMicURL, systemURL: nil, microphoneURL: nil)
#endif
        discard.forEach { try? FileManager.default.removeItem(at: $0) }

        await MainActor.run {
            recordingState = .idle
            activeMeeting = nil
            recordingTitleMode = "automatic"
            recordingTitle = ""
            quickNote = ""
        }
    }

    // MARK: - Fully Local Processing

    /// Transcribes and generates notulen entirely on-device, then stores the result
    /// in the local SwiftData store. No backend server is contacted.
    /// Runs on a detached Task so the MainActor stays responsive and the user can cancel.
    func processLocally(url: URL, profileId: String, participants: [Participant] = [], optimizeAudio: Bool = false) async {
        guard !updateInstalling else { return }
        logSettings(trigger: "processing")
        let profile = availableProfiles.first { $0.id == profileId }
            ?? Profile.defaults.first { $0.id == profileId }
            ?? selectedProfile
            ?? Profile.defaults[0]

        let localId = "local-\(UUID().uuidString)"
        saveLocalAudioPath(url: url, taskId: localId)
        let task = TranscriptTask(
            id: localId,
            taskId: localId,
            filename: url.lastPathComponent,
            status: .transcribing,
            localAudioPath: url.path,
            progress: TaskStatus.transcribing.progress,
            profileId: profile.id,
            createdAt: Date()
        )

        await MainActor.run {
            addTask(task)
            recordingState = .idle
        }

        // iOS: keep the run alive in the background; an expired or user-stopped task cancels it.
        ContinuedProcessing.shared?.track(runId: localId) { [weak self] in
            self?.cancelLocalProcessing(localId, message: "Verwerking gestopt op de achtergrond. De opname staat bij Opgeslagen opnames; verwerk hem daar opnieuw.")
        }

        // Run on a detached Task so the MainActor stays responsive. The task
        // reference is stored for cancellation.
        localProcessingTasks[localId] = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.processLocallyWorker(url: url, localId: localId, profile: profile, participants: participants, optimizeAudio: optimizeAudio)
        }
        await ContinuedProcessing.shared?.submit(runId: localId)
    }

    /// Worker that does the actual transcription + notule generation. Runs off the
    /// MainActor on a detached Task. All @MainActor state updates go through Task hops.
    private func processLocallyWorker(url: URL, localId: String, profile: Profile, participants: [Participant], optimizeAudio: Bool) async {
        // 1. Local transcription, then speaker detection on the whole recording
        let transcription: String
        var speakers: SpeakerDiarizer.Labels?
        let selfName = await MainActor.run { LocalTranscriptStore.shared.fetchSelfProfile()?.name }
        let audioSeconds = await Self.audioDuration(url)
        let transcriptionStart = Date()
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64) ?? -1
        log.info("[RecordingVM] Local transcription start task=\(LogRedact.mask(localId)) audio_s=\(audioSeconds.map { String(Int($0.rounded())) } ?? "?") bytes=\(size)")
        do {
            try Task.checkCancellation()
            try LocalTranscriberFactory.validateAudioFile(at: url)
            let inputURL = try await AudioPreConverter.transcriptionInput(url, optimize: optimizeAudio) { [weak self] fraction in
                Task { @MainActor in self?.updateTask(localId, status: .transcribing, progress: fraction * 0.15, statusDetail: "Audio optimaliseren") }
            }
            defer { if inputURL != url { try? FileManager.default.removeItem(at: inputURL) } }
            let transcriber = LocalTranscriberFactory.make()
            let result: (TimedTranscript, SpeakerDiarizer.Labels?) = try await LocalTranscriptionQueue.shared.run(id: localId, onWait: { [weak self] in
                Task { @MainActor in
                    self?.updateTask(localId, status: .transcribing, statusDetail: "Wacht op vorige transcriptie")
                    ContinuedProcessing.shared?.update(runId: localId, phase: .waiting)
                }
            }) { [weak self] in
                await self?.updateTask(localId, status: .transcribing)  // clears the waiting note
                let timed = try await AudioPreConverter.$usesOptimizedAudio.withValue(inputURL != url) {
                try await transcriber.transcribeTimed(url: inputURL, profileId: profile.id) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self else { return }
                        guard !Task.isCancelled else { return }
                        self.logTranscriptionProgress(localId, fraction)
                        ContinuedProcessing.shared?.update(runId: localId, phase: .transcribing(fraction))
                        self.updateTask(localId, status: .transcribing,
                                         progress: 0.15 + fraction * 0.35)
                    }
                }
                }
                // Same queue slot as the transcription, so two heavy models never load at once.
                guard SpeakerDiarizer.isInstalled, !timed.pieces.isEmpty else { return (timed, nil) }
                await self?.updateTask(localId, status: .transcribing, statusDetail: "Sprekers herkennen")
                return (timed, await SpeakerDiarizer.label(timed, audio: inputURL, selfName: selfName))
            }
            speakers = result.1
            transcription = speakers.map { SpeakerTranscript.text($0.segments) } ?? result.0.text
            log.info("[RecordingVM] Local transcription done task=\(LogRedact.mask(localId)) s=\(Int(Date().timeIntervalSince(transcriptionStart).rounded())) chars=\(transcription.count)")
            guard Self.hasUsableTranscription(transcription) else {
                throw LLMError.generationFailed("Geen bruikbare spraak herkend. Controleer de opname en probeer opnieuw.")
            }
            try Task.checkCancellation()
        } catch is CancellationError {
            log.info("[RecordingVM] Local transcription cancelled task=\(LogRedact.mask(localId))")
            await MainActor.run { self.cancelLocalTaskCleanup(localId) }
            return
        } catch {
            log.error("[RecordingVM] processLocally transcription failed: \(LogRedact.mask(error.localizedDescription)) after_s=\(Int(Date().timeIntervalSince(transcriptionStart).rounded())) error=\(LogRedact.describe(error))")
            await MainActor.run {
                self.updateTask(localId, status: .error, errorMessage: Self.transcriptionFailureMessage(error), failure: error)
                self.localProcessingTasks.removeValue(forKey: localId)
                // The recording itself is safe in Documents/Recordings — offer it
                // under "Opgeslagen opnames" so the user has a retry route.
                self.loadSavedRecordings()
                self.lastFailedRecording = self.savedRecordings.first { $0.filename == url.lastPathComponent }
            }
            return
        }

        try? await Task.sleep(for: .milliseconds(100))
        try? Task.checkCancellation()

        // 2. Persist a partial record immediately so an expensive transcription is
        //    never lost if notule generation fails afterwards.
        let fallback = fallbackTitle(transcription: transcription, filename: url.lastPathComponent)
        let record = TranscriptRecord(
            id: localId,
            taskId: localId,
            title: fallback,
            filename: url.lastPathComponent,
            rawTranscription: transcription,
            notuleHtml: "",
            profileId: profile.id,
            profileName: profile.name,
            createdAt: Date(),
            localAudioPath: url.path,
            source: "local"
        )
        record.participants = participants
        record.durationSeconds = audioSeconds
        if let speakers {
            record.segments = speakers.segments
            record.speakerNames = speakers.names
        }
        record.detailLevel = NotuleDetailLevel.effective(for: profile).rawValue
        do {
            try LocalTranscriptStore.shared.save(record)
        } catch {
            log.error("[RecordingVM] processLocally save failed: \(LogRedact.mask(error.localizedDescription)) error=\(LogRedact.describe(error))")
            await MainActor.run {
                self.updateTask(localId, status: .error, errorMessage: "Opslaan mislukt: \(error.localizedDescription)", failure: error)
                self.localProcessingTasks.removeValue(forKey: localId)
            }
            return
        }

        await MainActor.run {
            self.setTaskTranscription(localId, transcription)
            self.updateTask(localId, status: .generatingLocal, progress: TaskStatus.generatingLocal.progress)
            self.isGeneratingLocally = true
            self.localGenerationProgress = 0
            self.saveLocalAudioPath(url: url, taskId: localId)
            self.loadSavedRecordings()
        }

        // 3. Local notule generation, audited before anything is saved.
        await generateLocalNotule(url: url, localId: localId, transcription: transcription, createdAt: record.createdAt,
                                  fallbackTitle: fallback, profile: profile, participants: participants)
    }

    /// Cancels an in-progress local processing task (transcription or notule generation).
    func cancelLocalProcessing(_ taskId: String, message: String = "Geannuleerd door gebruiker.") {
        if taskId.hasPrefix("local-merge-") { mergeTask?.cancel() }
        localProcessingTasks[taskId]?.cancel()
        localProcessingTasks.removeValue(forKey: taskId)
        cancelLocalTaskCleanup(taskId, message: message)
    }

    /// Marks a cancelled task as error and cleans up. A task already marked as failed keeps its message,
    /// so the worker's own cancellation catch does not overwrite why it was stopped.
    func cancelLocalTaskCleanup(_ taskId: String, message: String = "Geannuleerd door gebruiker.") {
        if activeTasks.first(where: { $0.id == taskId })?.status != .error {
            updateTask(taskId, status: .error, errorMessage: message)
        }
        isGeneratingLocally = false
        // The message points the user to "Opgeslagen opnames"; make sure the recording is listed there.
        loadSavedRecordings()
    }

    nonisolated static func hasUsableTranscription(_ text: String) -> Bool {
        let spoken = text.replacingOccurrences(
            of: "\\b(ruis|stilte|onverstaanbaar|muziek|applaus|gelach)\\b",
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        return spoken.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count >= 10
            && text.trimmingCharacters(in: .whitespacesAndNewlines)
                .range(of: "^(geen transcriptie|transcriptie ontbreekt|onvoldoende transcriptie)[.!\\s]*$", options: [.regularExpression, .caseInsensitive]) == nil
    }

    /// Builds a fallback title from the transcription's first sentence or the filename.
    private func fallbackTitle(transcription: String, filename: String) -> String {
        let firstSentence = transcription
            .components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if firstSentence.count >= 6 {
            return String(firstSentence.prefix(80))
        }
        return filename
    }

    private func setTaskTranscription(_ id: String, _ text: String) {
        guard let idx = activeTasks.firstIndex(where: { $0.id == id }) else { return }
        guard activeTasks[idx].status.isActive else { return }
        activeTasks[idx].rawTranscription = text
    }

    // MARK: - Reprocess Saved Recording

    func reprocessRecording(_ recording: SavedRecording, profileId: String, useOnDevice: Bool, optimizeAudio: Bool = false) async {
        log.info("[RecordingVM] reprocessRecording: \(LogRedact.mask(recording.filename)), onDevice=\(useOnDevice ? "true" : "false")")
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("Recordings").appendingPathComponent(recording.filename)

        guard FileManager.default.fileExists(atPath: url.path) else {
            await MainActor.run {
                recordingState = .error("Bestand niet gevonden: \(recording.filename)")
            }
            return
        }

        await processLocally(url: url, profileId: profileId, optimizeAudio: optimizeAudio)
    }

    // MARK: - Saved Recordings

    func loadSavedRecordings() {
        let urls = AudioRecorder.primaryRecordingURLs(from: AudioRecorder.savedRecordingURLs())
        let fm = FileManager.default
        var recordings: [SavedRecording] = []

        for url in urls {
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let created = attrs[.creationDate] as? Date,
                  let size = attrs[.size] as? Int64
            else { continue }

            recordings.append(SavedRecording(
                filename: url.lastPathComponent,
                date: created,
                fileSize: size
            ))
        }

        recordings.sort { $0.date > $1.date }

        Task { @MainActor in
            self.savedRecordings = recordings
        }
    }

    func openRecordingsFolder() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Recordings")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        #if os(macOS)
        NSWorkspace.shared.open(dir)
        #endif
        // ponytail: iOS has no "reveal in Finder"; folder is reachable via Files app share sheet elsewhere.
    }

    func deleteSavedRecording(_ recording: SavedRecording) {
        let urls = AudioRecorder.savedRecordingURLs()
        if let url = urls.first(where: { $0.lastPathComponent == recording.filename }) {
            try? FileManager.default.removeItem(at: url)
        }
        savedRecordings.removeAll { $0.id == recording.id }
    }

    func hasLocalAudio(for transcriptId: String) -> Bool {
        let key = "localAudio_\(transcriptId)"
        guard let path = UserDefaults.standard.string(forKey: key)
            ?? LocalTranscriptStore.shared.record(forTaskId: transcriptId)?.localAudioPath else { return false }
        return FileManager.default.fileExists(atPath: path)
    }

    func saveLocalAudioPath(url: URL, taskId: String) {
        let key = "localAudio_\(taskId)"
        UserDefaults.standard.set(url.path, forKey: key)
        if RecordingFeatures.enabled, TaskHistoryStore.shared.entry(taskId) == nil, let title = RecordingIdentity.load(audioFilename: url.lastPathComponent)?.title {
            TaskHistoryStore.shared.carryTitle(title, to: taskId)
        }
    }

    private func scheduleRemoval(of taskId: String) {
        pendingRemovalTasks[taskId]?.cancel()
        pendingRemovalTasks[taskId] = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self.removeTask(taskId)
            self.pendingRemovalTasks.removeValue(forKey: taskId)
        }
    }

    // MARK: - Task Management

    func clearError() {
        guard case .error = recordingState else { return }
        recordingState = .idle
        lastFailedRecording = nil
    }

    func removeTask(_ taskId: String) {
        activeTasks.removeAll { $0.taskId == taskId }
    }

    func addTask(_ task: TranscriptTask) {
        // Avoid duplicates
        if !activeTasks.contains(where: { $0.taskId == task.taskId }) {
            // A new run under a reused id (regeneration) must not be removed by the previous run's timer.
            pendingRemovalTasks.removeValue(forKey: task.taskId)?.cancel()
            activeTasks.append(task)
            taskHistoryDidChange(task)
        }
    }

    func updateTask(_ id: String, status: TaskStatus, progress: Double? = nil, errorMessage: String? = nil, statusDetail: String? = nil, supportMessage: String? = nil, failure: Error? = nil) {
        guard let idx = activeTasks.firstIndex(where: { $0.id == id }) else { return }
        if !activeTasks[idx].status.isActive, activeTasks[idx].status != status {
            return
        }
        let previous = activeTasks[idx].status
        activeTasks[idx].status = status
        if let progress { activeTasks[idx].progress = progress }
        if let errorMessage { activeTasks[idx].errorMessage = errorMessage }
        activeTasks[idx].statusDetail = statusDetail
        taskHistoryDidChange(activeTasks[idx])
        taskDidChange(from: previous, to: status, message: supportMessage ?? activeTasks[idx].errorMessage,
                      shown: activeTasks[idx].errorMessage, failure: failure)
        if !status.isActive {
            loggedTranscriptionQuarter.removeValue(forKey: id)
            ContinuedProcessing.shared?.finish(runId: id, success: status == .completed)
        }

        // Local processing reports completion through updateTask (not SSE), so the
        // auto-removal must be scheduled here too. Failures are deliberately left
        // standing until the user dismisses them — a 3s window is not enough to
        // read (let alone act on) an error.
        if status == .completed {
            scheduleRemoval(of: activeTasks[idx].taskId)
        }
    }

    // MARK: - Audio Mixing (macOS Combined Mode)

#if os(macOS)
    /// Mixes mic and system audio (average, start-aligned by `systemStartOffset`) into a new
    /// recording. Falls back to the mic file on any error so the upload always proceeds.
    func mixAudioFiles(micURL: URL, systemURL: URL, systemStartOffset: TimeInterval = 0) async -> URL {
        await Task.detached(priority: .userInitiated) {
            let outputURL = AudioRecorder.recordingsDirectoryURL()
                .appendingPathComponent("combined_\(Int(Date().timeIntervalSince1970)).wav")
            do {
                let frames = try AudioMixer.mix(micURL: micURL, systemURL: systemURL, systemStartOffset: systemStartOffset, into: outputURL)
                // Reopen the finalized file before removing the redundant sources.
                guard try AudioRecorder.removeSourceIfMixIsComplete(sourceURL: micURL, combinedURL: outputURL, expectedFrames: frames) else {
                    log.error("[RecordingVM] Finalized mix is incomplete, using mic only")
                    return micURL
                }
                // The mic source is gone and the mix verified: a failed cleanup must not return the deleted mic URL.
                _ = try? AudioRecorder.removeSourceIfMixIsComplete(sourceURL: systemURL, combinedURL: outputURL, expectedFrames: frames)
                log.info(String(format: "[RecordingVM] Audio mix OK: %lld frames, offset %.3fs", frames, systemStartOffset))
                return outputURL
            } catch {
                log.error("[RecordingVM] Audio mix failed: \(LogRedact.mask(error.localizedDescription)) error=\(LogRedact.describe(error)), using mic only")
                return micURL
            }
        }.value
    }
#endif

    // MARK: - Helpers

#if os(macOS)
#endif
}
