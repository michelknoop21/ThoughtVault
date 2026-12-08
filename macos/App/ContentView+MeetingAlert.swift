// ContentView+MeetingAlert.swift
// ThoughtVault
//
// Meeting alert overlay (bottom right) with direct and scheduled recording start.
// Driven by the calendar check, detected video calls and macOS notification actions.

#if os(macOS)
import SwiftUI

struct MeetingAlertModifier: ViewModifier {
    @Environment(RecordingViewModel.self) private var recordingVM
    @Environment(CalendarService.self) private var calendarService

    @State private var callAlertMeeting: CalendarEvent? = nil
    @State private var callAlertDismissed: Set<String> = []
    @State private var scheduler = ScheduledRecordingService()

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottomTrailing) {
                if let meeting = scheduler.meeting ?? callAlertMeeting {
                    CallAlertView(
                        meeting: meeting,
                        scheduledPhase: scheduler.meeting == nil ? nil : scheduler.phase,
                        onStartRecording: {
                            if scheduler.meeting != nil {
                                Task { await scheduler.startNow() }
                            } else {
                                Task { await startRecording(for: meeting) }
                            }
                        },
                        onSchedule: { withAnimation(TS.Animation.smooth) { scheduler.schedule(meeting) } },
                        onCancelSchedule: {
                            withAnimation(TS.Animation.smooth) {
                                scheduler.cancel()
                                callAlertDismissed.insert(meeting.id)
                                callAlertMeeting = nil
                            }
                        },
                        onStopAndStartNew: { Task { await stopAndStartNew() } },
                        onDismiss: {
                            scheduler.cancel()
                            callAlertDismissed.insert(meeting.id)
                            if meeting.id.hasPrefix("videocall-") {
                                let sessionId = String(meeting.id.dropFirst("videocall-".count))
                                VideoCallDetectionService.shared.dismissSession(sessionId)
                            }
                            callAlertMeeting = nil
                        }
                    )
                    .id("\(meeting.id)-\(String(describing: scheduler.phase))")
                    .padding(TS.Spacing.lg)
                    .frame(width: 420)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .task {
                scheduler.configure(
                    isBusy: { recordingVM.recordingState != .idle },
                    start: { await startRecording(for: $0) }
                )
            }
            .task {
                while !Task.isCancelled {
                    checkForUpcomingMeeting()
                    try? await Task.sleep(for: .seconds(60))
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .meetingRecordRequested)) { notification in
                // "Start nu" (or a tap) on the macOS notification. The app may have been in the
                // background, so the meeting is looked up by id instead of from the overlay.
                let meeting = meeting(for: notification) ?? callAlertMeeting
                if let meeting, scheduler.meeting?.id == meeting.id { scheduler.cancel() }
                Task { await startRecording(for: meeting) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .meetingScheduleRequested)) { notification in
                guard let meeting = meeting(for: notification) else { return }
                withAnimation(TS.Animation.smooth) { scheduler.schedule(meeting) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .videoCallDetected)) { notification in
                guard let event = notification.userInfo?["event"] as? CalendarEvent else { return }
                guard !callAlertDismissed.contains(event.id) else { return }
                guard recordingVM.recordingState == .idle else { return }
                withAnimation(TS.Animation.smooth) {
                    callAlertMeeting = event
                }
            }
    }

    /// Recordings started from the meeting alert always capture mic and system audio.
    private func startRecording(for meeting: CalendarEvent?) async {
        if let meeting {
            recordingVM.activeMeeting = meeting
            callAlertDismissed.insert(meeting.id)
        }
        callAlertMeeting = nil
        recordingVM.selectedMode = .combined
        await recordingVM.startRecording()
    }

    /// Stops the running recording, waits until the recorder is free, then starts the scheduled one.
    private func stopAndStartNew() async {
        // Processing continues after the stop; only wait until the recorder itself is free.
        Task { await recordingVM.stopAndUpload() }
        for _ in 0..<120 where recordingVM.recordingState != .idle {
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard recordingVM.recordingState == .idle else { return }
        await scheduler.startNow()
    }

    private func meeting(for notification: Notification) -> CalendarEvent? {
        guard let id = notification.userInfo?["eventId"] as? String else { return nil }
        if let meeting = calendarService.upcomingMeetings.first(where: { $0.id == id }) { return meeting }
        return callAlertMeeting?.id == id ? callAlertMeeting : nil
    }

    private func checkForUpcomingMeeting() {
        let now = Date()
        let meeting = calendarService.upcomingMeetings.first { event in
            !callAlertDismissed.contains(event.id) &&
            event.date > now &&
            event.date.timeIntervalSince(now) <= 5 * 60
        }
        withAnimation(TS.Animation.smooth) {
            callAlertMeeting = meeting
        }
        // Also send OS notification so the alert appears even when app is in background
        if let meeting {
            Task { await MeetingNotificationService.shared.scheduleIfNeeded(for: meeting) }
        }
    }
}
#endif
