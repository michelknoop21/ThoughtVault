import CryptoKit
import Foundation
import Observation

enum SupportPane: Hashable { case report, tickets }

@MainActor @Observable
final class SupportViewModel {
    private(set) var hasBegunSession = false
    @ObservationIgnored private var pollingTask: Task<Void, Never>?
    var unreadCount = 0
    private(set) var markingAllRead = false
    private(set) var markReadError: String?
    var tickets: [SupportTicket] = []
    var thread: [SupportMessage] = []
    private(set) var requestedTicket: SupportTicket?
    private(set) var inboxRequest = UUID()

    func showInbox(ticket: SupportTicket? = nil) {
        requestedTicket = ticket
        inboxRequest = UUID()
        pane = .tickets
    }

    var pane: SupportPane = .report
    @ObservationIgnored private let relay: SupportRelay
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let logger = AppLog(category: "Support")

    init(relay: SupportRelay = .shared, defaults: UserDefaults = .standard) {
        self.relay = relay
        self.defaults = defaults
    }

    deinit { pollingTask?.cancel() }

    /// The app owns one view model across all windows and root-view task restarts.
    func beginSessionIfNeeded(in directory: URL = AppLog.directory) -> SessionOutcome? {
        guard !hasBegunSession else { return nil }
        hasBegunSession = true
        return AppLog.beginSession(in: directory)
    }

    /// Reconcile only after startup has consumed the previous process marker.
    func reconcileSession(isBackground: Bool, in directory: URL = AppLog.directory) {
        guard hasBegunSession else { return }
        if isBackground { AppLog.endSession(in: directory) }
        else { AppLog.resumeSession(in: directory) }
    }

    var isAutoReportEnabled: Bool {
        defaults.object(forKey: SupportIdentity.autoReportKey) == nil
            || defaults.bool(forKey: SupportIdentity.autoReportKey)
    }

    /// `diagnostic` (from `RecordingViewModel.failureDiagnostic`) becomes the report's `errorText` and fingerprint.
    func report(stage: SupportStage, shown: String, error: String, diagnostic: FailureDiagnostic? = nil) async {
        // Error strings can contain provider response text; never copy them into the log.
        logger.warning("Failure during \(stage.rawValue)")
        guard isAutoReportEnabled, Self.shouldReport(shown) else { return }
        let clickPath = AppLog.clickPath(in: await AppLog.tail())
        guard isAutoReportEnabled else { return }
        let report = SupportReport.make(kind: "auto", category: .bug, stage: stage.rawValue,
                                        shown: shown, error: error,
                                        fingerprint: Self.fingerprint(stage: stage, error: diagnostic?.fingerprintKey ?? error),
                                        clickPath: clickPath, diagnostic: diagnostic)
        do {
            try await relay.enqueue(report)
            Task { await relay.flush() }
        } catch { logger.warning("Automatic support report could not be queued error=\(LogRedact.describe(error))") }
    }

    func reportCrash(runningStage: SupportStage?) async {
        let message = runningStage.map { "gestopt tijdens \($0.rawValue)" } ?? "onverwacht gestopt"
        await report(stage: runningStage ?? .crash, shown: message, error: message)
    }

    func submit(category: SupportCategory, description: String) async -> SendOutcome {
        let report = SupportReport.make(kind: "manual", category: category, stage: "",
                                        shown: description, error: "", fingerprint: nil,
                                        clickPath: AppLog.clickPath(in: await AppLog.tail()))
        return await relay.send(report)
    }

    func refreshUnread() async {
        guard !IOSDebug.supportSeed && !IOSDebug.supportBadgeSnapshot else { return }
        do { unreadCount = try await relay.unreadCount() }
        catch { logger.warning("Support unread count could not be loaded") }
    }

    func loadTickets() async {
        guard !IOSDebug.supportSeed && !IOSDebug.supportBadgeSnapshot else { return }
        do { tickets = try await relay.tickets() }
        catch { logger.warning("Support tickets could not be loaded") }
    }

    func markAllRead() async {
        guard !markingAllRead else { return }
        markingAllRead = true
        markReadError = nil
        defer { markingAllRead = false }
        #if DEBUG
        if IOSDebug.supportBadgeSnapshot || IOSDebug.supportSeed {
            tickets = tickets.map { ticket in
                SupportTicket(id: ticket.id, ref: ticket.ref, status: ticket.status, category: ticket.category,
                              description: ticket.description, unread: false, createdAt: ticket.createdAt,
                              updatedAt: ticket.updatedAt, lastMessage: ticket.lastMessage)
            }
            unreadCount = 0
            return
        }
        #endif
        do {
            try await relay.markAllRead()
            await loadTickets()
            await refreshUnread()
        } catch {
            markReadError = String(localized: "support.readAll.error")
        }
    }

    func messages(for ticket: SupportTicket) async -> [SupportMessage]? {
        #if DEBUG
        if IOSDebug.supportSeed || IOSDebug.supportBadgeSnapshot {
            if let index = tickets.firstIndex(where: { $0.id == ticket.id }) {
                tickets[index].unread = false
                unreadCount = tickets.filter(\.unread).count
            }
            return DebugScreenshotSeed.supportMessages(for: ticket)
        }
        #endif
        do {
            let messages = try await relay.messages(ticketId: ticket.id)
            if let index = tickets.firstIndex(where: { $0.id == ticket.id }) { tickets[index].unread = false }
            await refreshUnread()
            return messages
        } catch {
            logger.warning("Support messages could not be loaded")
            return nil
        }
    }

    func openThread(_ ticket: SupportTicket) async {
        if let messages = await messages(for: ticket) { thread = messages }
    }

    @discardableResult
    func reply(_ body: String, to ticket: SupportTicket) async throws -> [SupportMessage]? {
        try await relay.sendMessage(ticketId: ticket.id, body: body)
        let messages = await messages(for: ticket)
        if let messages { thread = messages }
        return messages
    }

    func startPolling() async {
        guard !IOSDebug.supportSeed else { return }
        guard pollingTask == nil else { return }
        let relay = relay
        // Polling belongs to the app view model, not the first window's cancellable task.
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                await relay.flush()
                await self?.refreshUnread()
                do { try await Task.sleep(for: .seconds(15 * 60)) }
                catch { return }
            }
        }
    }

    nonisolated static func fingerprint(stage: SupportStage, error: String) -> String {
        let normalized = (stage.rawValue + "|" + error).filter { $0 < "0" || $0 > "9" }
        return SHA256.hash(data: Data(normalized.utf8)).prefix(8)
            .map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func shouldReport(_ message: String) -> Bool {
        // Add each new user instruction sentence here.
        let instructions: Set<String> = [
            "Microfoontoestemming geweigerd. Geef toegang via Instellingen.",
            "Opname is leeg of te kort om te verwerken.",
            "Opname is te kort (minimaal 3 seconden). Probeer opnieuw.",
            "Geen profiel geselecteerd. Kies een profiel en probeer opnieuw.",
            "Geannuleerd door gebruiker."
        ]
        return !instructions.contains(message)
    }

    nonisolated static func stage(afterFailureOf status: TaskStatus) -> SupportStage {
        status == .generatingLocal ? .notule : .transcriberen
    }
}
