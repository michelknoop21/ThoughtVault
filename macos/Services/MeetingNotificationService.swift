// MeetingNotificationService.swift
// ThoughtVault
// com.buildmind.ThoughtVault
//
// Schedules macOS Notification Center alerts for upcoming calendar meetings.
// When the user taps "Start opname", posts a Notification.Name to trigger recording.

import Foundation
import UserNotifications

private let logger = AppLog(category: "MeetingNotifications")

extension Notification.Name {
    static let meetingRecordRequested = Notification.Name("meetingRecordRequested")
    /// "Start om HH:MM" on the notification: start recording at the meeting start.
    static let meetingScheduleRequested = Notification.Name("meetingScheduleRequested")
    static let videoCallDetected = Notification.Name("videoCallDetected")
}

@MainActor
final class MeetingNotificationService: NSObject, UNUserNotificationCenterDelegate {

    static let shared = MeetingNotificationService()

    private let center = UNUserNotificationCenter.current()
    private let categoryId = "MEETING_ALERT"
    private let recordActionId = "RECORD_ACTION"
    private let scheduleActionId = "SCHEDULE_ACTION"
    private let dismissActionId = "DISMISS_ACTION"
    private var scheduledEventIds: Set<String> = []

    private override init() {
        super.init()
    }

    // MARK: - Setup

    func setup() {
        center.delegate = self

        center.setNotificationCategories([category(id: categoryId, startTime: nil)])
    }

    func requestPermission() async {
        #if DEBUG
        // Simulator screenshots cannot dismiss the system prompt.
        if UserDefaults.standard.bool(forKey: "TVDebugNoNotify") { return }
        #endif
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            logger.info("Notification permission granted: \(granted)")
        } catch {
            logger.error("Notification permission failed: \(LogRedact.mask(error.localizedDescription))")
        }
    }

    /// Notification actions are fixed per category, so a meeting that can still be scheduled
    /// gets its own category carrying "Start om HH:MM".
    private func category(id: String, startTime: String?) -> UNNotificationCategory {
        var actions: [UNNotificationAction] = []
        if let startTime {
            actions.append(UNNotificationAction(identifier: scheduleActionId, title: "Start om \(startTime)", options: []))
        }
        actions.append(UNNotificationAction(identifier: recordActionId, title: "Start nu", options: [.foreground]))
        actions.append(UNNotificationAction(identifier: dismissActionId, title: "Negeren", options: [.destructive]))
        return UNNotificationCategory(identifier: id, actions: actions, intentIdentifiers: [], options: [])
    }

    // MARK: - Schedule

    func scheduleIfNeeded(for meeting: CalendarEvent) async {
        guard !scheduledEventIds.contains(meeting.id) else { return }
        scheduledEventIds.insert(meeting.id)

        let content = UNMutableNotificationContent()
        content.title = meeting.title
        content.body = "Begint om \(meeting.formattedTime) \u{00b7} \(meeting.platform.rawValue)"
        content.sound = .default
        if meeting.date > Date() {
            let meetingCategoryId = "\(categoryId)-\(meeting.id)"
            var categories = await center.notificationCategories()
            categories.insert(category(id: meetingCategoryId, startTime: meeting.formattedTime))
            center.setNotificationCategories(categories)
            content.categoryIdentifier = meetingCategoryId
        } else {
            content.categoryIdentifier = categoryId
        }
        content.userInfo = ["eventId": meeting.id]

        let triggerDate = meeting.date.addingTimeInterval(-5 * 60)
        let timeInterval = triggerDate.timeIntervalSinceNow

        let trigger: UNNotificationTrigger?
        if timeInterval <= 0 {
            // Already within 5 minutes — send immediately
            trigger = nil
        } else {
            trigger = UNTimeIntervalNotificationTrigger(timeInterval: timeInterval, repeats: false)
        }

        let request = UNNotificationRequest(
            identifier: "meeting-\(meeting.id)",
            content: content,
            trigger: trigger
        )

        do {
            try await center.add(request)
            logger.info("Scheduled notification for '\(LogRedact.mask(meeting.title))' at \(triggerDate)")
        } catch {
            logger.error("Failed to schedule notification: \(LogRedact.mask(error.localizedDescription))")
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    // Show notification banner even when app is in foreground
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        return [.banner, .sound]
    }

    // Handle notification actions
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let actionId = response.actionIdentifier
        let eventId = response.notification.request.content.userInfo["eventId"] as? String
        let userInfo: [String: Any] = eventId.map { ["eventId": $0] } ?? [:]

        if actionId == scheduleActionId {
            await MainActor.run {
                NotificationCenter.default.post(name: .meetingScheduleRequested, object: nil, userInfo: userInfo)
            }
        } else if actionId == recordActionId || actionId == UNNotificationDefaultActionIdentifier {
            // User tapped "Start nu" or tapped the notification itself
            await MainActor.run {
                NotificationCenter.default.post(name: .meetingRecordRequested, object: nil, userInfo: userInfo)
            }
        }
    }
}
