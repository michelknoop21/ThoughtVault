import AVFoundation
import Foundation
#if os(iOS)
import UIKit
#endif

private let log = AppLog(category: "AudioRecorder")

// MARK: - Error

enum AudioRecorderError: LocalizedError {
    case permissionDenied
    case failedToStart
    case recordingInterrupted
    case emptyRecording
    /// The OSStatus iOS returned when it refused the audio session.
    case microphoneBusy(status: Int)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Microfoontoestemming is geweigerd. Geef toegang via Instellingen."
        case .failedToStart:
            return "Kon de opname niet starten. Probeer het opnieuw."
        case .recordingInterrupted:
            return "De opname kon na een onderbreking niet worden hervat."
        case .emptyRecording:
            return "De opname is leeg of te kort om te verwerken."
        case .microphoneBusy:
            return "De microfoon is bezet door een gesprek of een andere app. Rond dat af en probeer het opnieuw."
        }
    }

    /// iOS refuses the audio session while a call, Siri or another app holds the microphone.
    /// On iOS the codes come from the SDK; macOS has no AVAudioSession, so its unit tests use the
    /// same values as literals: '!pri' (insufficientPriority), '!rec' (cannotStartRecording), 'siri'.
#if os(iOS)
    static let busyStatusCodes: Set<Int> = Set([
        AVAudioSession.ErrorCode.insufficientPriority,
        .cannotStartRecording,
        .siriIsRecording,
    ].map(\.rawValue))
#else
    static let busyStatusCodes: Set<Int> = [0x2170_7269, 0x2172_6563, 0x7369_7269]
#endif

    /// Maps a busy-microphone OSStatus to `microphoneBusy`; other errors pass unchanged.
    static func sessionActivation(_ error: Error) -> Error {
        let ns = error as NSError
        guard ns.domain == NSOSStatusErrorDomain, busyStatusCodes.contains(ns.code) else { return error }
        return AudioRecorderError.microphoneBusy(status: ns.code)
    }
}

// MARK: - AudioRecorder

@Observable
final class AudioRecorder: NSObject, @unchecked Sendable {

    // MARK: - Constants

    static let minimumValidFileSize: Int64 = 10_240 // 10 KB

    private static let recordingsDirectory = "Recordings"
    /// Days a processed recording stays on disk before the launch cleanup removes it.
    /// Long enough to reprocess a meeting weeks later; shown in the saved recordings list.
    static let retentionDays = 30
    private static let cleanupAge: TimeInterval = TimeInterval(retentionDays) * 24 * 60 * 60
    private static let orphanAge: TimeInterval = 60                   // 60 seconds

    // MARK: - Observable State

    var isRecording: Bool = false
    var isPaused: Bool = false
    var duration: TimeInterval = 0
    var audioLevels: [Float] = Array(repeating: 0, count: AudioEnvelopeConfig.historyLength)
    var frequencyBands = Array(repeating: Float(0), count: AudioSpectrumProcessor.frequencies.count)
#if DEBUG
    /// Live pipeline diagnostics for the DEBUG waveform overlay.
    var meterDebugText: String = ""
#endif
    var currentRecordingURL: URL? = nil
    var errorMessage: String? = nil
    var hasPermission: Bool = false

    // MARK: - Callbacks

    /// Called when a silent/delegate error occurs that cannot be surfaced via throws.
    var onSilentFailure: ((AudioRecorderError) -> Void)?
    /// Called when the system pauses (true) or resumes (false) the recording around an
    /// interruption such as a phone call, Siri or an alarm.
    var onInterruption: ((Bool) -> Void)?
    /// Test seam: stands in for `AVAudioRecorder.record()` when resuming.
    var recordAgain: (() -> Bool)?
    /// Test seam: stands in for `AVAudioRecorder.record()` when starting.
    var recordStart: (() -> Bool)?

    // MARK: - Private

    private var audioRecorder: AVAudioRecorder?
    /// Shared cross-platform amplitude envelope (dBFS → 0..1 scalar).
    private var envelope = AudioEnvelopeProcessor()
    private var spectrum = AudioSpectrumProcessor()
    private var spectrumFile: FileHandle?
    private var lastMeterDate: Date?
    private var meteringTimer: Timer?
    private var durationTimer: Timer?
    private var lastDiagnosticLog: Date = .distantPast
    private var recordingStartDate: Date?
    /// Wall-clock start of the last recording; kept after stop for mix alignment.
    private(set) var startedAt: Date?
    private var pausedAt: Date?
    private(set) var accumulatedPauseDuration: TimeInterval = 0
    /// True while a system interruption holds the recording paused. A pause from the user
    /// stays the user's: it never resumes by itself.
    private(set) var interruptedBySystem = false
    /// The first metering sample of a recording is checked once for a silent (floor) input.
    private var checkedFirstMeter = false

#if os(iOS)
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
#endif

    // MARK: - Init / Deinit

    override init() {
        super.init()
        setupNotifications()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        meteringTimer?.invalidate()
        durationTimer?.invalidate()
    }

    // MARK: - Notifications

    /// macOS sleep is handled by RecordingViewModel.handleWillSleep, the single owner of
    /// stopping: it needs the live session to mix (combined) and to keep the file URL.
    private func setupNotifications() {
#if os(iOS)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance()
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance()
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMediaServicesReset(_:)),
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance()
        )
#endif
    }

#if os(iOS)
    @objc private func handleAudioInterruption(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue)
        else { return }

        let reason = AudioRouteLog.interruptionReason(userInfo)
        switch type {
        case .began:
            let recording = isRecording
            let paused = interruptionBegan()
            log.warning("[AudioRecorder] Interruption began reason=\(reason) recording=\(recording) \(AudioRouteLog.session()) action=\(paused ? "pause" : "none")")
        case .ended:
            let options = (userInfo[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init(rawValue:))
            let shouldResume = options?.contains(.shouldResume) == true
            let action = interruptionEnded(shouldResume: shouldResume)
            log.info("[AudioRecorder] Interruption ended reason=\(reason) shouldResume=\(shouldResume) paused=\(isPaused) action=\(action)")
        @unknown default:
            log.info("[AudioRecorder] Interruption type=\(typeValue) reason=\(reason) action=none")
        }
    }

    @objc private func handleRouteChange(_ notification: Notification) {
        let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
        log.info("[AudioRecorder] Route change reason=\(AudioRouteLog.routeChangeReason(raw)) recording=\(isRecording) \(AudioRouteLog.route())")
    }

    @objc private func handleMediaServicesReset(_ notification: Notification) {
        log.warning("[AudioRecorder] Media services were reset recording=\(isRecording)")
    }
#endif

    // MARK: - Permission

    func requestPermission() async {
#if os(iOS)
        let granted: Bool
        if #available(iOS 17.0, *) {
            granted = await AVAudioApplication.requestRecordPermission()
        } else {
            granted = await withCheckedContinuation { continuation in
                AVAudioSession.sharedInstance().requestRecordPermission { result in
                    continuation.resume(returning: result)
                }
            }
        }
        await MainActor.run { self.hasPermission = granted }
#elseif os(macOS)
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            await MainActor.run { self.hasPermission = true }
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            await MainActor.run { self.hasPermission = granted }
        default:
            await MainActor.run { self.hasPermission = false }
        }
#endif
    }

    // MARK: - Recording Lifecycle

    func startRecording() async throws {
        guard hasPermission else {
            throw AudioRecorderError.permissionDenied
        }

#if os(iOS)
        try configureAudioSession()
        log.info("[AudioRecorder] Audio session active \(AudioRouteLog.session())")
        await beginBackgroundTask()
#else
        log.info("[AudioRecorder] Input transport=\(AudioRouteLog.inputTransport())")
#endif

        // Until the recorder runs, a failure gives the session and background task back:
        // stopRecording() returns early because isRecording is still false.
        var started = false
        defer { if !started { releaseAfterFailedStart() } }

        let url = makeRecordingURL()

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]

        // AVAudioRecorder must be created and started on the main thread
        // to avoid dispatch_assert_queue failures in CoreAudio.
        try await MainActor.run {
            do {
                let recorder = try AVAudioRecorder(url: url, settings: settings)
                recorder.delegate = self
                recorder.isMeteringEnabled = true
                guard recordStart?() ?? recorder.record() else {
                    log.error("[AudioRecorder] AVAudioRecorder.record() returned false for \(LogRedact.mask(url.lastPathComponent))")
                    throw AudioRecorderError.failedToStart
                }
                self.audioRecorder = recorder
                self.currentRecordingURL = url
                self.spectrumFile = try? FileHandle(forReadingFrom: url)
                self.spectrum = AudioSpectrumProcessor()
                self.frequencyBands = Array(repeating: 0, count: AudioSpectrumProcessor.frequencies.count)
                self.isRecording = true
                self.isPaused = false
                self.duration = 0
                self.recordingStartDate = Date()
                self.startedAt = self.recordingStartDate
                self.pausedAt = nil
                self.accumulatedPauseDuration = 0
                self.interruptedBySystem = false
                self.audioLevels = Array(repeating: 0, count: AudioEnvelopeConfig.historyLength)
                self.envelope.reset()
                self.lastMeterDate = nil
                self.checkedFirstMeter = false
                self.errorMessage = nil
                log.info("[AudioRecorder] Started recording to \(LogRedact.mask(url.lastPathComponent)) — 16kHz mono PCM")
            } catch let error as AudioRecorderError {
                throw error
            } catch {
                log.error("[AudioRecorder] Failed to create AVAudioRecorder: \(LogRedact.mask(error.localizedDescription)) error=\(LogRedact.describe(error))")
                throw AudioRecorderError.failedToStart
            }
        }

        started = true
        startTimers()
    }

    private func releaseAfterFailedStart() {
#if os(iOS)
        endBackgroundTask()
        deactivateAudioSession()
#endif
        log.warning("[AudioRecorder] Start failed, audio session released")
    }

    func pauseRecording() {
        guard isRecording, !isPaused else { return }
        audioRecorder?.pause()
        isPaused = true
        pausedAt = Date()
    }

    /// Returns false, and stays paused, when AVAudioRecorder refuses to record again:
    /// iOS does that while a call or Siri still holds the audio session.
    @discardableResult
    func resumeRecording() -> Bool {
        guard isRecording, isPaused else { return false }
        guard recordAgain?() ?? (audioRecorder?.record() == true) else {
            log.warning("[AudioRecorder] Resume refused: record() returned false, recording stays paused")
            return false
        }
        lastMeterDate = nil  // don't count paused time as envelope dt
        isPaused = false
        interruptedBySystem = false  // a manual resume during an interruption ends the system's claim
        if let pauseStart = pausedAt {
            accumulatedPauseDuration += Date().timeIntervalSince(pauseStart)
            pausedAt = nil
        }
        return true
    }

    // MARK: - System interruptions

    // Kept outside `#if os(iOS)` so the macOS test run covers the transitions; only iOS
    // delivers the notification that calls them.

    /// An interruption is a pause, not a failure: the recorder can continue in the same file.
    /// Returns whether it paused the recording.
    @discardableResult
    func interruptionBegan() -> Bool {
        guard isRecording, !isPaused else { return false }
        pauseRecording()
        interruptedBySystem = true
        onInterruption?(true)
        return true
    }

    /// Without `shouldResume`, or when the resume is refused, the recording stays paused
    /// and the user resumes or stops it: what was captured stays usable.
    /// Returns what happened, for the log: "resume", "refused" or "none".
    @discardableResult
    func interruptionEnded(shouldResume: Bool) -> String {
        guard interruptedBySystem else { return "none" }
        interruptedBySystem = false
        guard shouldResume, isRecording, isPaused else { return "none" }
        guard resumeRecording() else { return "refused" }
        onInterruption?(false)
        return "resume"
    }

    /// Ends the session bookkeeping: returns the URL of the session that was recording
    /// (nil if none) and clears `currentRecordingURL` so it can never go stale.
    func finishSession() -> URL? {
        guard isRecording else { return nil }
        defer { currentRecordingURL = nil }
        return currentRecordingURL
    }

    /// `discardingTooSmall: false` always returns the session URL (used by cancel, which deletes it).
    func stopRecording(discardingTooSmall: Bool = true) async -> URL? {
        guard isRecording else { return nil }
        let url = finishSession()

        // AVAudioRecorder.stop() must run on the main thread to match
        // the thread it was created/started on.
        await MainActor.run {
            audioRecorder?.stop()
            audioRecorder = nil  // Force dealloc to flush WAV header
            try? spectrumFile?.close()
            spectrumFile = nil
            self.isRecording = false
            self.isPaused = false
            self.recordingStartDate = nil
            self.pausedAt = nil
            self.accumulatedPauseDuration = 0
            self.interruptedBySystem = false
        }
        finalizeTimers()

#if os(iOS)
        endBackgroundTask()
        deactivateAudioSession()
#endif

        resetMetrics()

        // Log file size for diagnostics
        if let url, let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int64 {
            log.info("[AudioRecorder] Recording stopped — file size: \(size) bytes at \(LogRedact.mask(url.lastPathComponent))")
            if discardingTooSmall, size < Self.minimumValidFileSize {
                log.warning("[AudioRecorder] File too small (\(size) bytes < \(Self.minimumValidFileSize)), discarding")
                return nil
            }
        }

        return url
    }

    /// Files a cancelled session owns; never includes earlier recordings.
    static func filesToDiscard(sessionMicURL: URL?, systemURL: URL?, microphoneURL: URL?) -> [URL] {
        [sessionMicURL, systemURL, microphoneURL].compactMap { $0 }
    }

    // MARK: - Timers

    private func startTimers() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.meteringTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / AudioEnvelopeConfig.publishRateHz, repeats: true) { [weak self] _ in
                self?.updateMetering()
            }
            self.durationTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                guard let self, let start = self.recordingStartDate, !self.isPaused else { return }
                self.duration = Date().timeIntervalSince(start) - self.accumulatedPauseDuration
            }
        }
    }

    private func finalizeTimers() {
        DispatchQueue.main.async { [weak self] in
            self?.meteringTimer?.invalidate()
            self?.meteringTimer = nil
            self?.durationTimer?.invalidate()
            self?.durationTimer = nil
        }
    }

    // MARK: - Metering

    private func updateMetering() {
        guard let recorder = audioRecorder, isRecording, !isPaused else { return }
        recorder.updateMeters()

        // averagePower is already a dBFS mean-power measurement — deliberate
        // deviation from raw-PCM RMS so the recording path and combined mode
        // stay untouched (no second capture graph). Pipeline parity with
        // Windows is guaranteed at the envelope level via the shared fixture.
        let db = recorder.averagePower(forChannel: 0)
        if !checkedFirstMeter {
            checkedFirstMeter = true
            if db <= -120 {
#if os(iOS)
                log.warning("[AudioRecorder] First metering sample at the floor dB=\(db) \(AudioRouteLog.route())")
#else
                log.warning("[AudioRecorder] First metering sample at the floor dB=\(db) transport=\(AudioRouteLog.inputTransport())")
#endif
            }
        }
        let now = Date()
        let dt = lastMeterDate.map { now.timeIntervalSince($0) } ?? 1.0 / AudioEnvelopeConfig.publishRateHz
        lastMeterDate = now
        let level = envelope.process(db: db, dt: dt)
        // Read the existing mono Int16 writer; never open a second microphone capture graph.
        // ponytail: latency follows AVAudioRecorder flushes; use a shared PCM tap if hardware checks show visible lag.
        if let spectrumFile, let end = try? spectrumFile.seekToEnd(), end >= 4096 {
            do {
                try spectrumFile.seek(toOffset: end - 2048)
                if let data = try spectrumFile.read(upToCount: 2048) {
                    let samples = stride(from: 0, to: data.count - 1, by: 2).map { index in
                        Float(Int16(bitPattern: UInt16(data[index]) | UInt16(data[index + 1]) << 8)) / 32768
                    }
                    frequencyBands = spectrum.process(samples: samples, sampleRate: 16_000, dt: dt).map { $0 * envelope.lastGate }
                }
            } catch { frequencyBands = spectrum.process(samples: [0], sampleRate: 16_000, dt: dt) }
        }

#if DEBUG
        meterDebugText = String(format: "db %.1f  floor %.1f  gate %.2f  target %.2f  out %.3f  dt %.0fms",
                                db, envelope.noiseFloorDb, envelope.lastGate, envelope.lastTarget, level, dt * 1000)
#endif

        // Diagnostic logging every 5 seconds
        if now.timeIntervalSince(lastDiagnosticLog) >= 5.0 {
            lastDiagnosticLog = now
            log.info(String(format: "[AudioRecorder] Metering — dB=%.1f, floor=%.1f, level=%.3f, duration=%.1fs", db, self.envelope.noiseFloorDb, level, self.duration))
        }

        var levels = self.audioLevels
        levels.removeFirst()
        levels.append(level)
        self.audioLevels = levels
    }

    // MARK: - Reset

    func resetMetrics() {
        Task { @MainActor in
            self.duration = 0
            self.audioLevels = Array(repeating: 0, count: AudioEnvelopeConfig.historyLength)
            self.envelope.reset()
            self.lastMeterDate = nil
        }
    }

    // MARK: - File Management

    private func makeRecordingURL() -> URL {
        let dir = Self.recordingsDirectoryURL()
        let timestamp = Int(Date().timeIntervalSince1970)
        return dir.appendingPathComponent("recording_\(timestamp).wav")
    }

    static func recordingsDirectoryURL() -> URL {
        // Tests must never list, repair or clean up the user's real recordings.
        let docs = AppEnvironment.isRunningTests
            ? AppEnvironment.supportDirectory
            : FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent(recordingsDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Returns all WAV URLs from the persistent Recordings directory.
    static func savedRecordingURLs() -> [URL] {
        let dir = recordingsDirectoryURL()
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.creationDateKey, .fileSizeKey],
            options: .skipsHiddenFiles
        ) else { return [] }
        // ponytail: vaste extensielijst; uitbreiden als er een nieuw bronformaat opduikt.
        let audioExts: Set<String> = ["wav", "m4a", "mp3", "aiff", "caf"]
        return items.filter { audioExts.contains($0.pathExtension.lowercased()) }
    }

    /// Keep source audio recoverable, but show a combined session only once.
    static func primaryRecordingURLs(from urls: [URL], defaults: UserDefaults = .standard) -> [URL] {
        urls.filter { url in
            guard let combinedPath = defaults.string(forKey: "combinedAudio_\(url.lastPathComponent)") else { return true }
            return !FileManager.default.fileExists(atPath: combinedPath)
        }
    }

    static func removeSourceIfMixIsComplete(sourceURL: URL, combinedURL: URL, expectedFrames: AVAudioFramePosition) throws -> Bool {
        guard sourceURL.standardizedFileURL != combinedURL.standardizedFileURL, expectedFrames > 0 else { return false }
        do {
            let mixed = try AVAudioFile(forReading: combinedURL)
            guard mixed.length == expectedFrames,
                  mixed.processingFormat.sampleRate == 16_000,
                  (1...2).contains(mixed.processingFormat.channelCount),
                  let buffer = AVAudioPCMBuffer(pcmFormat: mixed.processingFormat, frameCapacity: 16_000 * 10)
            else { return false }
            var readFrames: AVAudioFramePosition = 0
            while readFrames < expectedFrames {
                try mixed.read(into: buffer, frameCount: AVAudioFrameCount(min(160_000, expectedFrames - readFrames)))
                guard buffer.frameLength > 0 else { return false }
                readFrames += AVAudioFramePosition(buffer.frameLength)
            }
        } catch {
            return false
        }
        try FileManager.default.removeItem(at: sourceURL)
        return true
    }

    /// File name of the combined recording a microphone or system source file was mixed into, if any.
    /// The cleanup and the saved recordings list both use it to find the note of a source file.
    static func combinedRecordingName(for filename: String) -> String? {
        UserDefaults.standard.string(forKey: "combinedAudio_\(filename)").map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    /// Deletes processed recordings older than `retentionDays`, protecting any URLs in the given set.
    /// Files without a transcript record (by name, directly or via their combined file) are never deleted.
    static func cleanupOldRecordings(protecting protectedURLs: Set<URL>, knownRecordingNames: Set<String>) {
        let cutoff = Date().addingTimeInterval(-cleanupAge)
        let fm = FileManager.default
        for url in savedRecordingURLs() {
            guard !protectedURLs.contains(url) else { continue }
            let combinedName = combinedRecordingName(for: url.lastPathComponent)
            guard knownRecordingNames.contains(url.lastPathComponent)
                    || combinedName.map(knownRecordingNames.contains) == true else { continue }
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let created = attrs[.creationDate] as? Date,
                  created < cutoff
            else { continue }
            try? fm.removeItem(at: url)
        }
    }

    /// Returns recording files older than 60 seconds that are not being written:
    /// the active microphone file and any `active` file (the system capture's output).
    func getOrphanedRecordings(excluding active: [URL?] = []) -> [URL] {
        let cutoff = Date().addingTimeInterval(-Self.orphanAge)
        let fm = FileManager.default
        let busy = Set((active + [currentRecordingURL]).compactMap { $0?.lastPathComponent })
        return Self.savedRecordingURLs().filter { url in
            if busy.contains(url.lastPathComponent) { return false }
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let created = attrs[.creationDate] as? Date
            else { return false }
            return created < cutoff
        }
    }

    // MARK: - iOS Specifics

#if os(iOS)
    private func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .default,
                // mixWithOthers: a video or music playing in another app keeps playing and no
                // longer interrupts the recording; the microphone records it through the speaker.
                // No allowBluetoothHFP: with it, earbuds switch to call mode (mono, low quality) as
                // soon as the microphone opens. With A2DP only, their sound stays as it was and the
                // device microphone records.
                options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP]
            )
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            log.warning("[AudioRecorder] Audio session setup failed \(LogRedact.describe(error)) \(AudioRouteLog.session(session))")
            throw AudioRecorderError.sessionActivation(error)
        }
    }

    private func deactivateAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // AudioRecorder is a nonisolated class, so these run off the main thread.
    // UIApplication background-task APIs are main-actor-only — hop explicitly
    // instead of assuming isolation (assumeIsolated traps off the main thread).
    private func beginBackgroundTask() async {
        backgroundTask = await MainActor.run {
            log.info("[AudioRecorder] Background task begin remaining=\(DiagnosticLog.backgroundTimeRemaining)")
            return UIApplication.shared.beginBackgroundTask(withName: "AudioRecording") {
                [weak self] in
                log.warning("[AudioRecorder] Background task expired")
                self?.endBackgroundTask()
            }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        let task = backgroundTask
        backgroundTask = .invalid
        Task { @MainActor in
            log.info("[AudioRecorder] Background task end remaining=\(DiagnosticLog.backgroundTimeRemaining)")
            UIApplication.shared.endBackgroundTask(task)
        }
    }
#endif
}

// MARK: - AVAudioRecorderDelegate

extension AudioRecorder: AVAudioRecorderDelegate {

    func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        if !flag {
            log.error("[AudioRecorder] onSilentFailure(failedToStart) from audioRecorderDidFinishRecording successfully=false")
            Task { @MainActor in
                self.isRecording = false
                self.isPaused = false
                self.errorMessage = AudioRecorderError.failedToStart.errorDescription
            }
            finalizeTimers()
            onSilentFailure?(.failedToStart)
        }
    }

    func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        log.error("[AudioRecorder] onSilentFailure(failedToStart) from audioRecorderEncodeErrorDidOccur error=\(error.map(LogRedact.describe) ?? "none")")
        Task { @MainActor in
            self.isRecording = false
            self.isPaused = false
            self.errorMessage = error?.localizedDescription ?? AudioRecorderError.failedToStart.errorDescription
        }
        finalizeTimers()
        onSilentFailure?(.failedToStart)
    }
}
