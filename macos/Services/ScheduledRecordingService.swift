// ScheduledRecordingService.swift
// ThoughtVault
//
// Holds one recording that should start at a meeting's start time.
// Chosen from the meeting alert ("Start om HH:MM"); lives only while the app runs.

import Foundation
import Observation

private let logger = AppLog(category: "ScheduledRecording")

@MainActor
@Observable
final class ScheduledRecordingService {

    enum Phase: Equatable {
        /// Waiting for the meeting start.
        case scheduled
        /// Start time reached while another recording was running.
        case blocked
    }

    /// A start missed by more than this (Mac asleep) is dropped instead of started late.
    static let lateTolerance: TimeInterval = 60

    private(set) var meeting: CalendarEvent?
    private(set) var phase: Phase?

    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let sleep: (TimeInterval) async throws -> Void
    @ObservationIgnored private var isBusy: () -> Bool = { false }
    @ObservationIgnored private var startHandler: (CalendarEvent) async -> Void = { _ in }

    init(
        now: @escaping () -> Date = Date.init,
        sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.now = now
        self.sleep = sleep
    }

    /// Wires the service to the recorder. Called once by the view that owns it.
    func configure(isBusy: @escaping () -> Bool, start: @escaping (CalendarEvent) async -> Void) {
        self.isBusy = isBusy
        self.startHandler = start
    }

    func schedule(_ meeting: CalendarEvent) {
        timer?.cancel()
        self.meeting = meeting
        phase = .scheduled
        logger.info("Recording scheduled for \(meeting.date)")
        let delay = max(0, meeting.date.timeIntervalSince(now()))
        timer = Task { [weak self] in
            do { try await self?.sleep(delay) } catch { return }
            await self?.fire()
        }
    }

    func cancel() {
        timer?.cancel()
        timer = nil
        meeting = nil
        phase = nil
    }

    /// Starts right away, skipping the wait (or retrying after a block).
    func startNow() async {
        guard let meeting else { return }
        cancel()
        await startHandler(meeting)
    }

    /// Called when the timer ends. Internal for tests.
    func fire() async {
        guard phase == .scheduled, let meeting else { return }
        timer = nil
        if now().timeIntervalSince(meeting.date) > Self.lateTolerance {
            logger.info("Scheduled start missed, dropping it")
            cancel()
            return
        }
        if isBusy() {
            logger.info("Scheduled start blocked by a running recording")
            phase = .blocked
            return
        }
        cancel()
        await startHandler(meeting)
    }
}
