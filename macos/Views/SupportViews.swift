import SwiftUI

// The macOS layouts of these views live in SupportViews+Mac.swift; iOS keeps
// the layouts below.

struct SupportCenterView: View {
    var embedded = false
    @Environment(SupportViewModel.self) var support
    @Environment(\.dismiss) var dismiss
    @State var category: SupportCategory = .bug
    @State var description = ""
    @State var outcome: SendOutcome?
    @State var sending = false
    @State var selectedTicket: SupportTicket?
    @State var replies: [String: String] = [:]
    @State var replying = false
    @Namespace var paneThumb

    var body: some View {
        Group {
            #if os(macOS)
            macBody
            #else
            stackedBody
            #endif
        }
        .onChange(of: support.inboxRequest, initial: true) { _, _ in
            if embedded && !replying { selectedTicket = support.requestedTicket }
        }
        .task {
            #if DEBUG
            if IOSDebug.supportSeed && !embedded {
                DebugScreenshotSeed.seedSupport(support)
                if IOSDebug.open != "support-report" { support.pane = .tickets }
                if IOSDebug.open == "support-thread" { selectedTicket = support.tickets.first }
                DebugScreenshotSeed.sizeWindow()
                await DebugScreenshotSeed.snapshotAndQuit()
            }
            #endif
        }
    }

    func replyDraft(for ticket: SupportTicket) -> Binding<String> {
        Binding(get: { replies[ticket.id, default: ""] }, set: { replies[ticket.id] = $0 })
    }

    private var stackedBody: some View {
        @Bindable var support = support
        return VStack(spacing: TS.Spacing.md) {
            HStack {
                Text("Support").font(TS.Font.titleBold)
                Spacer()
                Button("Sluiten") { dismiss() }
            }
            Picker("Support", selection: $support.pane) {
                Text("Melding maken").tag(SupportPane.report)
                Text("Mijn meldingen").tag(SupportPane.tickets)
            }
            .pickerStyle(.segmented)
            .disabled(replying)
            if support.pane == .report {
                SupportReportForm(category: $category, description: $description,
                                  outcome: $outcome, sending: $sending)
            } else if let ticket = selectedTicket {
                Button("Terug naar Mijn meldingen") { selectedTicket = nil }
                    .disabled(replying)
                    .frame(maxWidth: .infinity, alignment: .leading)
                SupportThreadView(ticket: ticket, draft: replyDraft(for: ticket), sending: $replying)
            } else {
                SupportTicketList { selectedTicket = $0 }
            }
        }
        .padding(TS.Spacing.lg)
        .foregroundStyle(Color.labelPrimary)
        .background(.regularMaterial)
        .frame(idealWidth: 640, idealHeight: 620)
    }
}

struct SupportReportForm: View {
    @Environment(SupportViewModel.self) var support
    @Binding var category: SupportCategory
    @Binding var description: String
    @Binding var outcome: SendOutcome?
    @Binding var sending: Bool
    @FocusState var editorFocused: Bool

    var trimmed: String { description.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Group {
            #if os(macOS)
            macBody
            #else
            stackedBody
            #endif
        }
        .onAppear { AppLog.clickPath.info("Melding maken geopend") }
    }

    func send() {
        guard !sending, !trimmed.isEmpty, !IOSDebug.supportSeed else { return }
        sending = true
        outcome = nil
        let body = trimmed
        let selectedCategory = category
        Task {
            let result = await support.submit(category: selectedCategory, description: body)
            outcome = result
            switch result {
            case .sent, .queued: description = ""
            case .failed: break
            }
            sending = false
        }
    }

    func limitLength(_ value: String) {
        if value.count > 5_000 { description = String(value.prefix(5_000)) }
    }

    @ViewBuilder
    var outcomeText: some View {
        if let outcome {
            switch outcome {
            case .sent:
                Text("Verstuurd. Het antwoord zie je in Mijn meldingen en in je e-mail.")
            case .queued:
                Text("Geen verbinding. De melding gaat vanzelf de deur uit zodra je weer online bent.")
            case .failed:
                Text("Versturen lukte niet. Probeer het zo nog eens.")
            }
        }
    }

    private var stackedBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TS.Spacing.md) {
                Picker("Categorie", selection: $category) {
                    Text("Fout").tag(SupportCategory.bug)
                    Text("Idee").tag(SupportCategory.featureRequest)
                    Text("Vraag").tag(SupportCategory.question)
                }
                .pickerStyle(.segmented)
                .disabled(sending)
                Text("Omschrijving").font(TS.Font.calloutSemibold)
                TextEditor(text: $description)
                    .font(TS.Font.body)
                    .frame(minHeight: 160)
                    .accessibilityLabel(Text("Omschrijving"))
                    .disabled(sending)
                    .onChange(of: description) { _, value in limitLength(value) }
                Text("\(description.count)/5000").font(TS.Font.caption).foregroundStyle(Color.labelSecondary)
                Button("Versturen", action: send)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(trimmed.isEmpty || sending || IOSDebug.supportSeed)
                if sending { ProgressView().accessibilityLabel(Text("Versturen")) }
                outcomeText
            }
        }
    }
}

struct SupportTicketList: View {
    @Environment(SupportViewModel.self) var support
    /// Highlighted ticket in the macOS two-pane layout.
    var selectedID: String?
    let select: (SupportTicket) -> Void

    var markAllReadButton: some View {
        Button { Task { await support.markAllRead() } } label: {
            Text(String(localized: "support.readAll"))
                #if os(iOS)
                .frame(minHeight: 44)
                #endif
        }
            .disabled(support.markingAllRead || (support.unreadCount == 0 && !support.tickets.contains(where: \.unread)))
    }

    var body: some View {
        Group {
            #if os(macOS)
            macBody
            #else
            stackedBody
            #endif
        }
        .task {
            AppLog.clickPath.info("Mijn meldingen geopend")
            await support.loadTickets()
        }
    }

    private var stackedBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TS.Spacing.md) {
                markAllReadButton
                if let error = support.markReadError {
                    Text(error).foregroundStyle(Color.statusError)
                }
                Button("Vernieuwen") { Task { await support.loadTickets() } }
                if support.tickets.isEmpty {
                    Text("Nog geen meldingen. Via Melding maken stuur je een fout, idee of vraag.")
                        .foregroundStyle(Color.labelSecondary)
                }
                ForEach(support.tickets) { ticket in
                    Button { select(ticket) } label: {
                        VStack(alignment: .leading, spacing: TS.Spacing.sm) {
                            HStack {
                                Text(ticket.ref).font(TS.Font.calloutSemibold)
                                if ticket.unread {
                                    Circle().fill(Color.brandPrimary).frame(width: 8, height: 8)
                                        .accessibilityLabel(Text("Ongelezen"))
                                }
                                Spacer()
                                Text(ticket.updatedAt ?? ticket.createdAt, style: .relative)
                                    .font(TS.Font.caption).foregroundStyle(Color.labelSecondary)
                            }
                            Text(ticket.description.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? "")
                                .font(TS.Font.body).lineLimit(1)
                            Text(Self.statusLabel(ticket.status)).font(TS.Font.caption)
                                .foregroundStyle(Color.labelSecondary)
                        }
                        .padding(TS.Spacing.md)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: TS.Radius.sm))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    static func statusLabel(_ status: String) -> String {
        switch status {
        case "NEW": String(localized: "Nieuw")
        case "IN_PROGRESS": String(localized: "In behandeling")
        case "WAITING_FOR_USER": String(localized: "Wacht op jou")
        case "RESOLVED": String(localized: "Opgelost")
        case "CLOSED": String(localized: "Gesloten")
        default: status
        }
    }
}

struct SupportThreadView: View {
    @Environment(SupportViewModel.self) var support
    let ticket: SupportTicket
    @Binding var draft: String
    @Binding var sending: Bool
    @State var failed = false
    @State var loading = true
    @State var snapshot = SupportThreadSnapshot()
    @FocusState var editorFocused: Bool

    var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var messages: [SupportMessage] {
        (snapshot.ticketID == ticket.id ? snapshot.messages : []).sorted { $0.createdAt < $1.createdAt }
    }

    var canSend: Bool {
        !(trimmed.isEmpty || trimmed.unicodeScalars.count > 5_000 || sending || loading || snapshot.ticketID != ticket.id || IOSDebug.supportSeed)
    }

    func send() {
        guard !sending, !trimmed.isEmpty, trimmed.unicodeScalars.count <= 5_000, !IOSDebug.supportSeed else { return }
        sending = true
        failed = false
        let body = trimmed
        let request = snapshot.begin(ticketID: ticket.id)
        Task {
            do {
                let messages = try await support.reply(body, to: ticket)
                snapshot.complete(messages, ticketID: ticket.id, request: request)
                draft = ""
            } catch { failed = true }
            sending = false
        }
    }

    var body: some View {
        Group {
            #if os(macOS)
            macBody
            #else
            stackedBody
            #endif
        }
        .task(id: ticket.id) {
            loading = true
            let request = snapshot.begin(ticketID: ticket.id)
            let messages = await support.messages(for: ticket)
            guard !Task.isCancelled else { return }
            snapshot.complete(messages, ticketID: ticket.id, request: request)
            loading = false
        }
    }

    private var stackedBody: some View {
        VStack(alignment: .leading, spacing: TS.Spacing.md) {
            Text(ticket.description).font(TS.Font.calloutSemibold).lineLimit(2)
            Text(SupportTicketList.statusLabel(ticket.status)).font(TS.Font.caption).foregroundStyle(Color.labelSecondary)
            Divider()
            if loading { ProgressView() }
            ScrollView {
                VStack(spacing: TS.Spacing.md) {
                    ForEach(messages) { message in
                        HStack {
                            if message.senderRole != "ADMIN" { Spacer(minLength: TS.Spacing.xl) }
                            VStack(alignment: message.senderRole == "ADMIN" ? .leading : .trailing, spacing: TS.Spacing.xs) {
                                HStack(spacing: 4) {
                                    Text(message.senderRole == "ADMIN" ? "Support" : "Jij")
                                    Text(message.createdAt, style: .time)
                                }.font(TS.Font.caption).foregroundStyle(Color.labelSecondary)
                                Text(message.body).font(TS.Font.body).textSelection(.enabled)
                                    .padding(TS.Spacing.md)
                                    .background(message.senderRole == "ADMIN" ? Color.secondary.opacity(0.14) : Color.brandPrimary.opacity(0.22), in: RoundedRectangle(cornerRadius: 16))
                            }
                            if message.senderRole == "ADMIN" { Spacer(minLength: TS.Spacing.xl) }
                        }
                    }
                }
            }
            HStack(alignment: .bottom) {
                TextField("Antwoord", text: $draft, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...4)
                    .accessibilityLabel(Text("Antwoord")).disabled(sending)
                Button("Stuur", action: send)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!canSend)
            }
            if trimmed.unicodeScalars.count > 5_000 {
                Text(String(localized: "support.reply.limit"))
                    .font(TS.Font.caption).foregroundStyle(Color.statusError)
            }
            if failed { Text("Versturen lukte niet. Probeer het zo nog eens.") }
        }
    }
}

struct SupportThreadSnapshot {
    private(set) var ticketID: String?
    private(set) var messages: [SupportMessage] = []
    private var request: UUID?

    mutating func begin(ticketID: String) -> UUID {
        if self.ticketID != ticketID { messages = [] }
        self.ticketID = ticketID
        let request = UUID()
        self.request = request
        return request
    }

    mutating func complete(_ messages: [SupportMessage]?, ticketID: String, request: UUID) {
        guard self.ticketID == ticketID, self.request == request, let messages else { return }
        self.messages = messages
    }
}
