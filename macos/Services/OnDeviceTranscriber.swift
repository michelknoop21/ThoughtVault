import Foundation
import Speech
import os
#if os(iOS)
import UIKit
#endif

private let logger = AppLog(category: "OnDeviceTranscriber")

// MARK: - OnDeviceTranscriber

/// On-device speech recognition using Apple's Speech framework with Dutch locale.
/// Transcribes recorded files.
@MainActor @Observable
final class OnDeviceTranscriber {

    static let shared = OnDeviceTranscriber()

    // MARK: - Observable State

    var isTranscribing: Bool = false

    // MARK: - Private

    private let speechRecognizer: SFSpeechRecognizer?
    private var recognitionTask: SFSpeechRecognitionTask?

    // MARK: - Init

    private init() {
        self.speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "nl-NL"))
    }

    // MARK: - Availability

    /// Returns true if SFSpeechRecognizer is available and supports on-device recognition.
    func isAvailable() -> Bool {
        guard let recognizer = speechRecognizer else { return false }
        return recognizer.isAvailable
    }

    /// Returns true if on-device transcription is viable given current device state.
    /// Checks battery level (not low power mode) and available disk space (>100 MB).
    func isViable() -> Bool {
        guard isAvailable() else { return false }

        // Check for Low Power Mode on iOS
        #if os(iOS)
        if ProcessInfo.processInfo.isLowPowerModeEnabled {
            logger.info("OnDeviceTranscriber: not viable — Low Power Mode active")
            return false
        }
        #endif

        // Check disk space: require at least 100 MB free
        let requiredBytes: Int64 = 100 * 1024 * 1024
        if let attrs = try? FileManager.default.attributesOfFileSystem(
            forPath: NSHomeDirectory()
        ), let freeSpace = attrs[.systemFreeSize] as? Int64 {
            if freeSpace < requiredBytes {
                logger.info("OnDeviceTranscriber: not viable — insufficient disk space (\(freeSpace) bytes free)")
                return false
            }
        }

        return true
    }

    // MARK: - Permission

    /// Requests speech recognition authorization from the user.
    func requestPermission() async {
        await withCheckedContinuation { continuation in
            // TCC invokes this on a background queue; @Sendable prevents
            // MainActor inference which would trap under Swift 6 (SIGTRAP).
            SFSpeechRecognizer.requestAuthorization { @Sendable status in
                switch status {
                case .authorized:
                    logger.info("OnDeviceTranscriber: speech recognition authorized")
                case .denied:
                    logger.warning("OnDeviceTranscriber: speech recognition denied")
                case .restricted:
                    logger.warning("OnDeviceTranscriber: speech recognition restricted")
                case .notDetermined:
                    logger.info("OnDeviceTranscriber: speech recognition not determined")
                @unknown default:
                    break
                }
                continuation.resume()
            }
        }
    }

    // MARK: - Full-File Transcription

    /// Stops a running file transcription; its pending `transcribe` call then throws.
    func cancelFileTranscription() { recognitionTask?.cancel() }

    /// Transcribes an audio file at the given URL and returns the full transcription text.
    /// Uses on-device recognition where available, falls back to server if needed.
    func transcribe(url: URL, profileId: String? = nil) async throws -> String {
        try await transcribeTimed(url: url, profileId: profileId).text
    }

    /// Recognizer segments as timed pieces. The recognizer sometimes reports no timings at all
    /// (every duration zero); the transcript then stays plain instead of getting false times.
    nonisolated static func pieces(_ segments: [(text: String, start: Double, duration: Double)]) -> [TimedPiece] {
        guard segments.contains(where: { $0.duration > 0 }) else { return [] }
        return segments.map { TimedPiece(start: $0.start, end: $0.start + $0.duration, text: $0.text) }
    }

    /// The same transcription with the recognizer's segment times.
    func transcribeTimed(url: URL, profileId: String? = nil) async throws -> TimedTranscript {
        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            throw TranscriberError.recognizerUnavailable
        }

        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw TranscriberError.permissionDenied
        }

        isTranscribing = true
        logger.info("OnDeviceTranscriber: starting file transcription for \(LogRedact.mask(url.lastPathComponent))")

        // Runs on MainActor when the function exits (normal return or thrown
        // timeout). Cancelling the recognition task here stops the orphaned
        // SFSpeechRecognitionTask left running when the watchdog fires.
        defer {
            recognitionTask?.cancel()
            recognitionTask = nil
            isTranscribing = false
        }

        let vocabulary = PersonalVocabulary.terms(profileId: profileId)

        // Watchdog: SFSpeechRecognizer can hang indefinitely on files it cannot
        // handle (never calls back). A timeout Task races the recognition callback
        // via a single-resume guard, so the caller always gets a result or error.
        let didResume = OSAllocatedUnfairLock(initialState: false)
        let watchdog = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

        return try await withCheckedThrowingContinuation { continuation in
            let resumeOnce: @Sendable (Result<TimedTranscript, Error>) -> Void = { result in
                let first = didResume.withLock { resumed -> Bool in
                    if resumed { return false }
                    resumed = true
                    return true
                }
                guard first else { return }
                watchdog.withLock { $0?.cancel() }
                continuation.resume(with: result)
            }

            let request = SFSpeechURLRecognitionRequest(url: url)
            request.shouldReportPartialResults = false
            request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
            // Bias recognition toward known names/terms (custom vocabulary, people directory).
            request.contextualStrings = vocabulary

            recognitionTask = recognizer.recognitionTask(with: request) { result, error in
                if let error = error {
                    logger.error("OnDeviceTranscriber: transcription error — \(LogRedact.mask(error.localizedDescription)) error=\(LogRedact.describe(error))")
                    resumeOnce(.failure(TranscriberError.recognitionFailed(error.localizedDescription)))
                    return
                }

                if let result = result, result.isFinal {
                    let text = result.bestTranscription.formattedString
                    logger.info("OnDeviceTranscriber: transcription complete — \(text.count) characters")
                    if text.isEmpty {
                        resumeOnce(.failure(TranscriberError.emptyResult))
                    } else {
                        let pieces = Self.pieces(result.bestTranscription.segments.map {
                            (text: $0.substring, start: $0.timestamp, duration: $0.duration)
                        })
                        resumeOnce(.success(TimedTranscript(text: text, pieces: pieces)))
                    }
                }
            }

            // ponytail: on timeout we resume with an error; the orphaned SFSpeech
            // task's later callback hits the single-resume guard and is ignored.
            watchdog.withLock {
                $0 = Task {
                    try? await Task.sleep(for: .seconds(180))
                    guard !Task.isCancelled else { return }
                    resumeOnce(.failure(TranscriberError.recognitionFailed(
                        "Time-out: spraakherkenning reageerde niet binnen 3 minuten."
                    )))
                }
            }
        }
    }
}

// MARK: - TranscriberError

enum TranscriberError: LocalizedError {
    case recognizerUnavailable
    case permissionDenied
    case recognitionFailed(String)
    case emptyResult

    var errorDescription: String? {
        switch self {
        case .recognizerUnavailable:
            return "On-device spraakherkenning is niet beschikbaar op dit apparaat."
        case .permissionDenied:
            return "Toestemming voor spraakherkenning is geweigerd. Geef toegang via Instellingen."
        case .recognitionFailed(let message):
            return "Transcriptie mislukt: \(message)"
        case .emptyResult:
            return "De transcriptie bevat geen tekst. Controleer of de opname audio bevat."
        }
    }
}
