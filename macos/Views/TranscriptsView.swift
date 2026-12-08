// TranscriptsView.swift
// ThoughtVault
// com.buildmind.ThoughtVault
//
// Full transcript library with search, filters, bulk-delete, tag management,
// and a complete detail view with inline editing, regeneration, retranscription,
// and export capabilities.

import SwiftUI
import WebKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

private let logger = AppLog(category: "TranscriptsView")

/// Locally processed records carry a deterministic "local-<uuid>" task id (minted in
/// RecordingViewModel.processLocally) and live in SwiftData, not on the server.
/// Server ids never use this prefix, so the check is unambiguous.
@MainActor
func isLocalTranscript(_ taskId: String) -> Bool {
    taskId.hasPrefix("local-") || LocalTranscriptStore.shared.record(forTaskId: taskId) != nil
}


// MARK: - TranscriptsView

struct TranscriptsView: View {

    // MARK: Dependencies

    @Environment(RecordingViewModel.self) var recordingVM
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Navigation path, controlled by ContentView to dismiss on tab change.
    @Binding var transcriptsNavPath: NavigationPath

    /// Called when the empty-library CTA is tapped. Parent navigates to the recording screen.
    var onStartRecording: (() -> Void)?

    /// Query handed over from the Home search field.
    var initialSearch: String = ""

    // MARK: State - list

    @State var transcripts: [Transcript] = []
    @State var isLoading = false
    @State var loadErrorMessage: String? = nil
    @State var searchText = ""
    @State private var searchDebounceTask: Task<Void, Never>? = nil
    @State var sortNewest = true
    @State var selectedDateFilter: DateFilter = .all
    @State var librarySelection = "all"
    @State var selectedTags: Set<String> = []

    // MARK: State - selection / bulk

    @State var isSelecting = false
    @State var selectedIds: Set<String> = []
    @State var showMergeSheet = false
    @State private var mergeError: String?
    @State var showBulkDeleteConfirm = false
    @State var transcriptToDelete: Transcript? = nil
    @State var showSingleDeleteConfirm = false

    // MARK: State - auto-refresh debounce

    @State private var lastRefreshDate: Date = .distantPast

    // MARK: Enums

    enum DateFilter: String, CaseIterable, Identifiable {
        case all    = "Alles"
        case today  = "Vandaag"
        case week   = "Deze week"
        case month  = "Deze maand"
        var id: String { rawValue }
    }

    // MARK: Computed

    var availableTags: [String] {
        Array(Set(transcripts.flatMap { $0.tags })).sorted()
    }

    var filteredTranscripts: [Transcript] {
        var result = transcripts.filter {
            LibraryOrganization.shared.matches(librarySelection,
                folderID: LocalTranscriptStore.shared.record(forTaskId: $0.taskId)?.organization.folderID, tags: $0.tags)
        }

        // Search
        if !searchText.isEmpty {
            // ponytail: converts notule HTML on every keystroke; fine for hundreds of notules,
            // cache the plain text per transcript if the list grows into thousands.
            result = result.filter {
                TranscriptSearch.matches(searchText, title: $0.title, transcript: $0.rawTranscription ?? "",
                                         notuleHtml: $0.notuleHtml ?? "", tags: $0.tags)
            }
        }

        // Date filter
        let calendar = Calendar.current
        let now = Date()
        switch selectedDateFilter {
        case .today:
            result = result.filter { calendar.isDateInToday($0.date) }
        case .week:
            guard let weekAgo = calendar.date(byAdding: .day, value: -7, to: now) else { break }
            result = result.filter { $0.date >= weekAgo }
        case .month:
            guard let monthAgo = calendar.date(byAdding: .month, value: -1, to: now) else { break }
            result = result.filter { $0.date >= monthAgo }
        case .all:
            break
        }

        // Tag filter
        if !selectedTags.isEmpty {
            result = result.filter { !Set($0.tags).intersection(selectedTags).isEmpty }
        }

        // Sort
        result.sort { sortNewest ? $0.date > $1.date : $0.date < $1.date }

        return result
    }

    var pendingOfflineCount: Int {
        recordingVM.offlineQueue.count
    }

    var activeTasks: [TranscriptTask] {
        recordingVM.activeTasks.filter { $0.status.isActive }
    }

    var errorTasks: [TranscriptTask] {
        recordingVM.activeTasks.filter { $0.status == .error }
    }

    var libraryNavigation: some View {
        LibraryNavigation(selection: $librarySelection, transcripts: transcripts, selectedIDs: selectedIds, refresh: { await loadTranscripts() })

    }

    // MARK: Body

    var body: some View {
        Group {
#if os(iOS)
        iosList
#else
        GeometryReader { geo in
            // Width-tier responsive layout: compact tightens padding and stacks
            // card metadata; wide windows get a capped, centered column.
            let isCompact = geo.size.width < 640
            VStack(spacing: 0) {
                // LibraryNavigation pads itself by sm; top up to the list inset so every row shares one left edge.
                libraryNavigation
                    .padding(.horizontal, (isCompact ? TS.Spacing.md : TS.Spacing.lg) - TS.Spacing.sm)
                searchBar(isCompact: isCompact)
                filtersRow(isCompact: isCompact)
                tagFilterRow(isCompact: isCompact)
                if isSelecting { selectionHintRow(isCompact: isCompact) }
                mainContent(isCompact: isCompact)
            }
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .toolbar { toolbarContent }
#if DEBUG
        .onChange(of: transcripts.count) { _, _ in applyDebugSelection() }
#endif
#endif
        }
        .onReceive(NotificationCenter.default.publisher(for: LibraryOrganization.didChange)) { _ in Task { await loadTranscripts() } }
        .onChange(of: librarySelection) { _, _ in selectedIds.removeAll() }
        .navigationTitle("Notulen")
        .navigationDestination(for: Transcript.self) { transcript in
            TranscriptDetailView(transcript: transcript, availableTags: availableTags)
        }
        .confirmationDialog(
            "Geselecteerde transcripties verwijderen?",
            isPresented: $showBulkDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Verwijder \(selectedIds.count)", role: .destructive) {
                Task { await bulkDelete() }
            }
            Button("Annuleren", role: .cancel) {}
        } message: {
            Text("Dit kan niet ongedaan worden gemaakt.")
        }
        .confirmationDialog(
            "Transcriptie verwijderen?",
            isPresented: $showSingleDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Verwijderen", role: .destructive) {
                if let transcript = transcriptToDelete {
                    Task { await deleteTranscript(transcript) }
                }
                transcriptToDelete = nil
            }
            Button("Annuleren", role: .cancel) {
                transcriptToDelete = nil
            }
        } message: {
            Text("Deze transcriptie wordt permanent verwijderd.")
        }
        .sheet(isPresented: $showMergeSheet) {
            MergeNotulenSheet(sources: transcripts.filter { selectedIds.contains($0.id) }) { profileId in
                let ids = transcripts.filter { selectedIds.contains($0.id) }.map(\.taskId)
                showMergeSheet = false
                Task {
                    do {
                        let result = try await recordingVM.mergeNotulen(sourceIDs: ids, profileId: profileId)
                        await loadTranscripts()
                        isSelecting = false
                        selectedIds.removeAll()
                        transcriptsNavPath.append(result)
                    } catch is CancellationError {
                        // Cancellation leaves the selection available for another attempt.
                    } catch { mergeError = error.localizedDescription }
                }
            }
        }
        .alert("Samenvoegen mislukt", isPresented: Binding(get: { mergeError != nil }, set: { if !$0 { mergeError = nil } })) {
            Button("OK", role: .cancel) { mergeError = nil }
        } message: { Text(mergeError ?? "") }
        .task { await loadTranscripts() }
        .task {
            for await _ in NotificationCenter.default.notifications(named: LocalTranscriptStore.didChange) {
                await loadTranscripts()
            }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: NotuleSyncService.didImport) {
                await loadTranscripts()
            }
        }
        .onAppear { if !initialSearch.isEmpty { searchText = initialSearch } }
#if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard Date().timeIntervalSince(lastRefreshDate) >= 10 else { return }
            Task { await loadTranscripts() }
        }
#endif
    }

    // MARK: - Search bar

    private func searchBar(isCompact: Bool) -> some View {
        HStack(spacing: TS.Spacing.sm) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Color.labelTertiary)
                .font(.system(size: 15))

            TextField("Zoeken...", text: $searchText)
                .font(TS.Font.body)
                .textFieldStyle(.plain)
                .onChange(of: searchText) { _, _ in
                    searchDebounceTask?.cancel()
                    searchDebounceTask = Task {
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        // Filtered transcripts are computed, no async search needed
                    }
                }

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.labelTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Zoekveld wissen")
            }
        }
        .padding(.horizontal, TS.Spacing.md)
        .padding(.vertical, TS.Spacing.sm)
        .background {
            RoundedRectangle(cornerRadius: TS.Radius.sm, style: .continuous)
                .fill(Color.surfaceSecondary)
                .overlay {
                    RoundedRectangle(cornerRadius: TS.Radius.sm, style: .continuous)
                        .stroke(Color.borderPrimary, lineWidth: 1)
                }
        }
        .padding(.horizontal, isCompact ? TS.Spacing.md : TS.Spacing.lg)
        .padding(.top, TS.Spacing.sm)
        .padding(.bottom, TS.Spacing.xs)
    }

    // MARK: - Filters row

    private func filtersRow(isCompact: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: TS.Spacing.xs) {
                // Sort menu
                Menu {
                    Button {
                        sortNewest = true
                    } label: {
                        Label("Nieuwste eerst", systemImage: sortNewest ? "checkmark" : "")
                    }
                    Button {
                        sortNewest = false
                    } label: {
                        Label("Oudste eerst", systemImage: sortNewest ? "" : "checkmark")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 11, weight: .semibold))
                        Text(sortNewest ? "Nieuwste" : "Oudste")
                            .font(TS.Font.captionSemibold)
                    }
                    .foregroundStyle(Color.labelSecondary)
                    .padding(.horizontal, TS.Spacing.sm)
                    .padding(.vertical, TS.Spacing.xs + 2)
                    .background {
                        Capsule()
                            .fill(Color.surfaceSecondary)
                            .overlay { Capsule().stroke(Color.borderPrimary, lineWidth: 1) }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                // Date filter chips
                ForEach(DateFilter.allCases) { filter in
                    dateFilterChip(filter)
                }
            }
            .padding(.horizontal, isCompact ? TS.Spacing.md : TS.Spacing.lg)
            .padding(.vertical, TS.Spacing.xs)
        }
    }

    private func dateFilterChip(_ filter: DateFilter) -> some View {
        let isSelected = selectedDateFilter == filter
        return Button {
            withAnimation(TS.Animation.smooth) {
                selectedDateFilter = filter
            }
        } label: {
            Text(filter.rawValue)
                .font(TS.Font.captionSemibold)
                .foregroundStyle(isSelected ? .white : Color.labelSecondary)
                .padding(.horizontal, TS.Spacing.sm)
                .padding(.vertical, TS.Spacing.xs + 2)
                .background {
                    Capsule()
                        .fill(isSelected ? Color.brandSecondary : Color.surfaceSecondary)
                        .overlay {
                            if !isSelected {
                                Capsule().stroke(Color.borderPrimary, lineWidth: 1)
                            }
                        }
                }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tag filter row

    @ViewBuilder
    private func tagFilterRow(isCompact: Bool) -> some View {
        if !availableTags.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: TS.Spacing.xs) {
                    ForEach(availableTags, id: \.self) { tag in
                        tagFilterChip(tag)
                    }
                }
                .padding(.horizontal, isCompact ? TS.Spacing.md : TS.Spacing.lg)
                .padding(.bottom, TS.Spacing.xs)
            }
        }
    }

    private func tagFilterChip(_ tag: String) -> some View {
        let isSelected = selectedTags.contains(tag)
        return Button {
            withAnimation(TS.Animation.smooth) {
                if isSelected {
                    selectedTags.remove(tag)
                } else {
                    selectedTags.insert(tag)
                }
            }
        } label: {
            HStack(spacing: 3) {
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                }
                Text(tag)
                    .font(TS.Font.microMedium)
            }
            .foregroundStyle(isSelected ? Color.brandSecondary : Color.labelSecondary)
            .padding(.horizontal, TS.Spacing.xs + 2)
            .padding(.vertical, 4)
            .background {
                Capsule()
                    .fill(isSelected ? Color.accentBgSecondary : Color.surfaceTertiary)
                    .overlay {
                        Capsule().stroke(
                            isSelected ? Color.brandSecondary.opacity(0.35) : Color.borderSecondary,
                            lineWidth: 1
                        )
                    }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Main content

    private func mainContent(isCompact: Bool) -> some View {
        // Compact windows keep tight md insets; regular windows breathe with lg.
        let hPad = isCompact ? TS.Spacing.md : TS.Spacing.lg
        return ScrollView {
            // Measure every card up front so scrolling cannot revise the document height.
            // shortcut: eager layout suits modest libraries; paginate if opening large libraries becomes slow.
            VStack(spacing: TS.Spacing.sm) {
                offlineQueueBanner
                errorBanner
                activeProcessingSection
                errorTasksSection

                if isLoading && transcripts.isEmpty {
                    ProgressView("Laden...")
                        .padding(TS.Spacing.xl)
                } else if filteredTranscripts.isEmpty {
                    emptyState
                } else {
                    ForEach(filteredTranscripts) { transcript in
                        transcriptCardRow(transcript, isCompact: isCompact)
                            .draggable(transcript.taskId)
                    }
                }
            }
            .padding(.horizontal, hPad)
            .padding(.vertical, TS.Spacing.sm)
        }
    }

    // MARK: Offline queue banner

    @ViewBuilder
    private var offlineQueueBanner: some View {
        if pendingOfflineCount > 0 {
            HStack(spacing: TS.Spacing.sm) {
                Image(systemName: "icloud.and.arrow.up")
                    .foregroundStyle(Color.brandOrange)
                Text("\(pendingOfflineCount) opname(s) wachten op upload")
                    .font(TS.Font.footnoteMedium)
                    .foregroundStyle(Color.brandOrange)
                Spacer()
                Button("Upload nu") {
                    Task { await recordingVM.processQueueOnStartupIfNeeded() }
                }
                .font(TS.Font.footnoteSemibold)
                .foregroundStyle(.white)
                .padding(.horizontal, TS.Spacing.sm)
                .padding(.vertical, TS.Spacing.xs)
                .background {
                    Capsule().fill(Color.brandOrange)
                }
                .buttonStyle(.plain)
            }
            .padding(TS.Spacing.sm)
            .background {
                RoundedRectangle(cornerRadius: TS.Radius.sm, style: .continuous)
                    .fill(Color.accentBgOrange)
                    .overlay {
                        RoundedRectangle(cornerRadius: TS.Radius.sm, style: .continuous)
                            .stroke(Color.brandOrange.opacity(0.25), lineWidth: 1)
                    }
            }
        }
    }

    // MARK: Error banner

    @ViewBuilder
    private var errorBanner: some View {
        if let error = loadErrorMessage {
            HStack(spacing: TS.Spacing.sm) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(Color.statusError)
                Text(error)
                    .font(TS.Font.footnote)
                    .foregroundStyle(Color.statusError)
                Spacer()
                Button("Opnieuw") {
                    Task { await loadTranscripts() }
                }
                .font(TS.Font.footnoteSemibold)
                .foregroundStyle(Color.brandPrimary)
                Button {
                    loadErrorMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.labelTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Foutmelding sluiten")
            }
            .padding(TS.Spacing.sm)
            .background {
                RoundedRectangle(cornerRadius: TS.Radius.sm, style: .continuous)
                    .fill(Color.statusError.opacity(0.08))
                    .overlay {
                        RoundedRectangle(cornerRadius: TS.Radius.sm, style: .continuous)
                            .stroke(Color.statusError.opacity(0.25), lineWidth: 1)
                    }
            }
        }
    }

    // MARK: Active processing section

    @ViewBuilder
    private var activeProcessingSection: some View {
        if !activeTasks.isEmpty {
            VStack(alignment: .leading, spacing: TS.Spacing.xs) {
                Label("Bezig met verwerken", systemImage: "gearshape.2")
                    .font(TS.Font.captionSemibold)
                    .foregroundStyle(Color.labelSecondary)

                ForEach(activeTasks) { task in
                    HStack(spacing: TS.Spacing.sm) {
                        ProgressView(value: task.status.progress)
                            .tint(Color.brandPrimary)
                            .frame(width: 60)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.filename)
                                .font(TS.Font.captionMedium)
                                .foregroundStyle(Color.labelPrimary)
                                .lineLimit(1)
                            Text(task.statusLabel)
                                .font(TS.Font.micro)
                                .foregroundStyle(Color.brandPrimary)
                        }
                        Spacer()
                        Text("\(Int(task.status.progress * 100))%")
                            .font(TS.Font.captionMonospaced)
                            .foregroundStyle(Color.labelSecondary)
                    }
                    .padding(TS.Spacing.xs)
                }
            }
            .padding(TS.Spacing.sm)
            .modernCard()
        }
    }

    // MARK: Error tasks section

    @ViewBuilder
    private var errorTasksSection: some View {
        if !errorTasks.isEmpty {
            VStack(alignment: .leading, spacing: TS.Spacing.xs) {
                ForEach(errorTasks) { task in
                    HStack(spacing: TS.Spacing.sm) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(Color.statusError)
                            .font(.system(size: 16))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.filename)
                                .font(TS.Font.captionMedium)
                                .foregroundStyle(Color.labelPrimary)
                                .lineLimit(1)
                            Text(task.errorMessage ?? "Onbekende fout")
                                .font(TS.Font.micro)
                                .foregroundStyle(Color.statusError)
                        }
                        Spacer()
                    }
                    .padding(TS.Spacing.xs)
                }
            }
            .padding(TS.Spacing.sm)
            .background {
                RoundedRectangle(cornerRadius: TS.Radius.sm, style: .continuous)
                    .fill(Color.statusError.opacity(0.06))
                    .overlay {
                        RoundedRectangle(cornerRadius: TS.Radius.sm, style: .continuous)
                            .stroke(Color.statusError.opacity(0.2), lineWidth: 1)
                    }
            }
        }
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(spacing: TS.Spacing.md) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 40))
                .foregroundStyle(searchText.isEmpty ? Color.brandPrimary : Color.labelTertiary)
            if searchText.isEmpty {
                Text("Nog geen transcripties")
                    .font(TS.Font.calloutSemibold)
                    .foregroundStyle(Color.labelPrimary)
                Text("Zodra je een opname maakt, verschijnt hier de volledige transcriptie. Je kunt die later teruglezen, doorzoeken en gebruiken om je notule te controleren.")
                    .font(TS.Font.footnote)
                    .foregroundStyle(Color.labelSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 360)

                Button {
                    onStartRecording?()
                } label: {
                    HStack(spacing: TS.Spacing.xs) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Start opname")
                            .font(TS.Font.footnoteSemibold)
                    }
                    .foregroundStyle(Color.brandPrimary)
                    .padding(.horizontal, TS.Spacing.md)
                    .padding(.vertical, TS.Spacing.sm)
                    .background {
                        Capsule(style: .continuous)
                            .fill(Color.brandPrimary.opacity(0.10))
                            .overlay {
                                Capsule(style: .continuous)
                                    .stroke(Color.brandPrimary.opacity(0.28), lineWidth: 1)
                            }
                    }
                }
                .buttonStyle(.plain)
                .padding(.top, TS.Spacing.xs)
            } else {
                Text("Geen resultaten")
                    .font(TS.Font.calloutSemibold)
                    .foregroundStyle(Color.labelSecondary)
                Text("Probeer een andere zoekterm")
                    .font(TS.Font.footnote)
                    .foregroundStyle(Color.labelTertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(TS.Spacing.xxl)
    }

    // MARK: - Card row

    private func transcriptCardRow(_ transcript: Transcript, isCompact: Bool) -> some View {
        ZStack(alignment: .topTrailing) {
            Button {
                transcriptsNavPath.append(transcript)
            } label: {
                TranscriptListCard(transcript: transcript, isCompact: isCompact,
                                   isSelecting: isSelecting, isSelected: selectedIds.contains(transcript.id))
                    .contentShape(RoundedRectangle(cornerRadius: TS.Radius.md, style: .continuous))
            }
            .buttonStyle(.plain)

            // Selection overlay
            if isSelecting {
                selectionOverlay(for: transcript)
            }
        }
        // Bottom right, inside the card: the status chip owns the top right corner.
        .overlay(alignment: .bottomTrailing) {
            if !isSelecting {
                TranscriptCardMenu(
                    transcript: transcript,
                    onDelete: {
                        transcriptToDelete = transcript
                        showSingleDeleteConfirm = true
                    }
                )
            }
        }
        .accessibilityAction(named: Text("Verwijderen")) {
            transcriptToDelete = transcript
            showSingleDeleteConfirm = true
        }
        .contextMenu {
            LibraryMoveMenu(taskIDs: [transcript.taskId], refresh: { await loadTranscripts() })
#if os(macOS)
            selectionMenuItems(for: transcript)
#endif
            Button {
                transcriptsNavPath.append(transcript)
            } label: {
                Label("Openen", systemImage: "arrow.up.right.square")
            }
            Divider()
            Button(role: .destructive) {
                transcriptToDelete = transcript
                showSingleDeleteConfirm = true
            } label: {
                Label("Verwijderen", systemImage: "trash")
            }
        }
    }

    private func selectionOverlay(for transcript: Transcript) -> some View {
        let isSelected = selectedIds.contains(transcript.id)
        return Button {
            if isSelected {
                selectedIds.remove(transcript.id)
            } else {
                selectedIds.insert(transcript.id)
            }
        } label: {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 22))
                .foregroundStyle(isSelected ? Color.brandSecondary : Color.labelTertiary)
                .frame(width: 38, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Selecteer \(transcript.title)"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        // Sits exactly on the card's icon slot (card padding md, tile nudged 1pt down).
        .padding(.leading, TS.Spacing.md)
        .padding(.top, TS.Spacing.md + 1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        // Selection mode: each action is its own toolbar item, so the system spaces them and
        // (macOS 26) gives each group its own glass; one HStack item squeezed them into one capsule.
        if isSelecting {
            ToolbarItem(placement: .primaryAction) {
                Button("Samenvoegen", systemImage: "doc.on.doc") { showMergeSheet = true }
                    .labelStyle(.titleAndIcon)
                    .disabled(selectedIds.count < 2 || recordingVM.isMerging)
                    .help(selectedIds.count < 2 ? Text("Kies minstens twee notulen om samen te voegen.") : Text("Samenvoegen"))
            }
            if !selectedIds.isEmpty {
                if #available(macOS 26.0, *) {
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showBulkDeleteConfirm = true
                    } label: {
                        Label("Verwijder \(selectedIds.count)", systemImage: "trash")
                            .foregroundStyle(Color.statusError)
                    }
                    .help(Text("Verwijder \(selectedIds.count)"))
                }
            }
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Klaar") {
                    withAnimation(TS.Animation.smooth) {
                        isSelecting = false
                        selectedIds.removeAll()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.brandPrimary)
            }
        } else {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await loadTranscripts() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .rotationEffect(.degrees(isLoading && !reduceMotion ? 360 : 0))
                        .animation(
                            (isLoading && !reduceMotion) ? .linear(duration: 1).repeatForever(autoreverses: false) : .default,
                            value: isLoading
                        )
                }
                .accessibilityLabel("Vernieuwen")
                .disabled(isLoading)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    withAnimation(TS.Animation.smooth) {
                        isSelecting = true
                    }
                } label: {
                    Label("Selecteren", systemImage: "checkmark.circle")
                }
                .labelStyle(.titleAndIcon)
            }
        }
    }

    // MARK: - Helpers

    func loadTranscripts() async {
        isLoading = true
        loadErrorMessage = nil

        // Local records first: always available without the server.
        let local = LocalTranscriptStore.shared.allTranscripts()

        var server: [Transcript] = []
        if !ProcessingMode.isLocalMode {
            do {
                server = try await APIService.shared.getTranscripts().items
            } catch {
                // Server unavailable is fine; only surface if no local records.
                if local.isEmpty { loadErrorMessage = error.localizedDescription }
            }
        }

        let localIds = Set(local.map(\.taskId))
        transcripts = (local + server.filter { !localIds.contains($0.taskId) })
            .sorted { $0.date > $1.date }
        lastRefreshDate = Date()
        isLoading = false
    }

    func deleteTranscript(_ transcript: Transcript) async {
        if isLocalTranscript(transcript.taskId) {
            do {
                try LocalTranscriptStore.shared.delete(taskId: transcript.taskId)
                withAnimation(TS.Animation.smooth) {
                    transcripts.removeAll { $0.id == transcript.id }
                }
            } catch {
                loadErrorMessage = error.localizedDescription
            }
            return
        }
        do {
            try await APIService.shared.deleteTranscript(taskId: transcript.taskId)
            withAnimation(TS.Animation.smooth) {
                transcripts.removeAll { $0.id == transcript.id }
            }
        } catch {
            loadErrorMessage = error.localizedDescription
        }
    }

    private func bulkDelete() async {
        let idsToDelete = selectedIds
        var deletedIds: Set<String> = []
        var failCount = 0

        for id in idsToDelete {
            guard let transcript = transcripts.first(where: { $0.id == id }) else {
                failCount += 1
                continue
            }
            if isLocalTranscript(transcript.taskId) {
                do {
                    try LocalTranscriptStore.shared.delete(taskId: transcript.taskId)
                    deletedIds.insert(id)
                } catch {
                    failCount += 1
                }
                continue
            }
            do {
                try await APIService.shared.deleteTranscript(taskId: transcript.taskId)
                deletedIds.insert(id)
            } catch {
                failCount += 1
            }
        }

        withAnimation(TS.Animation.smooth) {
            transcripts.removeAll { deletedIds.contains($0.id) }
            selectedIds.subtract(deletedIds)
            if selectedIds.isEmpty { isSelecting = false }
        }

        if failCount > 0 {
            loadErrorMessage = "\(failCount) van \(idsToDelete.count) item(s) konden niet worden verwijderd."
        }
    }
}

// MARK: - TranscriptListCard

struct TranscriptListCard: View {

    let transcript: Transcript
    /// Compact width: the status chip stacks under the metadata instead of trailing.
    var isCompact: Bool = false
    /// Selection mode: the icon slot is left empty for the selection mark, and a chosen card gets an accent edge.
    var isSelecting = false
    var isSelected = false
    @State private var isHovered = false

    var hasNotule: Bool {
        !(transcript.notuleHtml ?? "").isEmpty
    }

    var body: some View {
        // Mockup row: icon tile · title/meta/preview · status chip.
        HStack(alignment: .top, spacing: TS.Spacing.sm + 2) {
            if isSelecting {
                Color.clear.frame(width: 38, height: 38)
                    .padding(.top, 1)
            } else {
                VaultIconTile(systemName: hasNotule ? "doc.text" : "waveform", size: 38)
                    .padding(.top, 1)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(transcript.title)
                    .font(TS.Font.subheadlineSemibold)
                    .foregroundStyle(Color.labelPrimary)
                    .lineLimit(2)

                Text(relativeDate)
                    .font(TS.Font.caption)
                    .foregroundStyle(Color.labelTertiary)

                if let preview = previewText, !preview.isEmpty {
                    Text(preview)
                        .font(TS.Font.footnote)
                        .foregroundStyle(Color.labelSecondary)
                        .lineLimit(2)
                        .padding(.top, 2)
                }

                if !transcript.tags.isEmpty {
                    HStack(spacing: TS.Spacing.xs) {
                        ForEach(transcript.tags.prefix(3), id: \.self) { tag in
                            Text(tag)
                                .font(TS.Font.micro)
                                .foregroundStyle(Color.brandLink)
                                .padding(.horizontal, TS.Spacing.xs + 2)
                                .padding(.vertical, 3)
                                .background {
                                    Capsule().fill(Color.brandSecondary.opacity(0.14))
                                }
                        }
                        if transcript.tags.count > 3 {
                            Text("+\(transcript.tags.count - 3)")
                                .font(TS.Font.micro)
                                .foregroundStyle(Color.labelTertiary)
                        }
                    }
                    .padding(.top, 3)
                }

                // Compact: status chip stacks under the metadata to free up
                // horizontal room for the title.
                if isCompact {
                    VaultChip(text: hasNotule ? "Afgerond" : "Transcript",
                              tone: hasNotule ? .ok : .neutral)
                        .padding(.top, 4)
                }
            }

            Spacer(minLength: TS.Spacing.sm)

            if !isCompact {
                VaultChip(text: hasNotule ? "Afgerond" : "Transcript",
                          tone: hasNotule ? .ok : .neutral)
                    .padding(.top, 2)
            }
        }
        .padding(TS.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { isHovered = $0 }
        .modernCard(isHovered: isHovered)
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: TS.Radius.md, style: .continuous)
                    .strokeBorder(Color.brandSecondary.opacity(0.7), lineWidth: 1.5)
            }
        }
    }

    private var relativeDate: String {
        let interval = Date().timeIntervalSince(transcript.date)
        if interval < 3600 {
            let minutes = max(Int(interval / 60), 1)
            return "\(minutes) \(minutes == 1 ? "minuut" : "minuten") geleden"
        } else if interval < 86400 {
            let hr = Int(interval / 3600)
            return "\(hr) uur geleden"
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "nl_NL")
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            return formatter.string(from: transcript.date)
        }
    }

    private var previewText: String? {
        if let notule = transcript.notuleHtml, !notule.isEmpty {
            return notule
                // Strip <style>/<script> blocks incl. content: their text isn't between
                // angle brackets, so plain tag-stripping would leak CSS/JS into the preview.
                .replacingOccurrences(of: "<(style|script)[^>]*>[\\s\\S]*?</\\1>", with: " ",
                                      options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return transcript.rawTranscription
    }
}

// MARK: - TranscriptCardMenu

struct TranscriptCardMenu: View {

    let transcript: Transcript
    let onDelete: () -> Void

    @State private var showDeleteConfirm = false

    var body: some View {
        Menu {
            Button {
                // NavigationLink handles open; this is a contextual shortcut
            } label: {
                Label("Openen", systemImage: "arrow.up.right.square")
            }
            Divider()
            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                Label("Verwijderen", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.labelSecondary)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        // Optical: the ellipsis glyph's right edge lines up with the status chip above it.
        .padding(.trailing, TS.Spacing.sm + TS.Spacing.xs)
        .padding(.bottom, TS.Spacing.xs)
        .accessibilityLabel("Meer acties")
        .accessibilityLabel("Meer opties")
        .confirmationDialog(
            "Transcriptie verwijderen?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Verwijderen", role: .destructive) { onDelete() }
            Button("Annuleren", role: .cancel) {}
        } message: {
            Text("Deze transcriptie wordt permanent verwijderd. Dit kan niet ongedaan worden gemaakt.")
        }
    }
}

// MARK: - TranscriptDetailView

struct TranscriptDetailView: View {

    // MARK: Input

    let transcript: Transcript
    /// All tags across transcripts, used as suggestions when adding a tag.
    var availableTags: [String] = []

    // MARK: Dependencies

    @Environment(RecordingViewModel.self) var recordingVM
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    // MARK: State - document

    @State var fullTranscript: Transcript
    @State var selectedTab: DetailTab = .notule

    enum DetailTab { case notule, raw }

    // MARK: State - title editing

    @State private var showTitleEditAlert = false
    @State var isEditingTitle = false
    @State var pendingTitle = ""

    // MARK: State - tags

    @State private var showAddTagField = false
    @State private var newTagText = ""

    // MARK: State - regeneration

    @State var isRegenerating = false
    @State private var regeneratingMessage = ""
    @State var showProfileSheet = false
    @State var profileSheetMode: ProfileSheetMode = .regenerate
    @State var showProspectFlowSheet = false

    enum ProfileSheetMode { case regenerate, retranscribe }

    // MARK: State - retranscription

    @State private var isRetranscribing = false
    @State private var retranscribeMessage = ""
    @State var includeOwnNotes = true
    var exportNotuleHTML: String? {
        fullTranscript.notuleHtml.map { html in
            RecordingFeatures.enabled ? QuickNoteStore.exportHTML(html, note: QuickNoteStore.note(forTranscriptId: fullTranscript.taskId), includeNotes: includeOwnNotes) : html
        }
    }

    // MARK: State - editing notulen

    @State var isEditingNotule = false
    @State var editedHTML = ""
    @State private var wordCorrection: PersonalCorrection?
    @State private var pendingObsidianImport: (filename: String, markdown: String, html: String)?
    /// Obsidian actions are only shown while the switch is on.
    @AppStorage(ObsidianService.enabledKey) var obsidianEnabled = false

    // MARK: State - errors

    @State var errorMessage: String? = nil

    // MARK: Init

    init(transcript: Transcript, availableTags: [String] = []) {
        self.transcript = transcript
        self.availableTags = availableTags
        self._fullTranscript = State(initialValue: transcript)
    }

    // MARK: State - loading

    @State var isLoadingDetail = true

    // MARK: Body

    var body: some View {
        Group {
#if os(iOS)
        iosDetail
#else
        GeometryReader { geo in
            // Width-tier responsive layout: compact stacks the toolbar rows
            // and tightens padding.
            let isCompact = geo.size.width < 640
            VStack(spacing: 0) {
                // Progress / error banners
                progressBanners
                    .padding(.horizontal, TS.Spacing.md)
                    .padding(.top, TS.Spacing.sm)

                // Compact toolbar: tabs left, actions right
                headerBar(isCompact: isCompact)
                    .padding(.top, TS.Spacing.sm)
                    .background(Color.surfacePrimary)
                    .overlay(alignment: .bottom) { Divider() }

                // Content fills remaining space
                if isLoadingDetail {
                    VStack(spacing: TS.Spacing.sm) {
                        Spacer()
                        ProgressView()
                            .scaleEffect(0.9)
                        Text("Laden...")
                            .font(TS.Font.footnote)
                            .foregroundStyle(Color.labelTertiary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 0) {
                        documentHeader(isCompact: isCompact)
                        Divider()
                        draftReviewSection
                        contentArea
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .navigationTitle("Notulen")
        .toolbar { detailToolbar }
#endif
        }
        #if os(macOS)
        .focusedSceneValue(\.printAction, fullTranscript.notuleHtml == nil ? nil : { exportDocument("print") })
        #endif
        .alert("Titel bewerken", isPresented: $showTitleEditAlert) {
            TextField("Titel", text: $pendingTitle)
            Button("Opslaan") {
                Task { await saveTitle() }
            }
            Button("Annuleren", role: .cancel) {}
        }
        .alert("Obsidian-versie ophalen?", isPresented: Binding(
            get: { pendingObsidianImport != nil },
            set: { if !$0 { pendingObsidianImport = nil } }
        )) {
            Button("Vervang notule") { Task { await applyObsidianImport() } }
            Button("Annuleren", role: .cancel) { pendingObsidianImport = nil }
        } message: {
            Text("De versie uit Obsidian vervangt de huidige notule in ThoughtVault.")
        }
        .sheet(item: $wordCorrection) { entry in
            WordCorrectionSheet(entry: entry, profiles: recordingVM.availableProfiles, apply: applyWordCorrection)
        }
        .sheet(isPresented: $showProspectFlowSheet) {
            ProspectFlowOfferSheet(transcript: fullTranscript)
        }
        .sheet(isPresented: $showProfileSheet) {
            // Only local records take a detail level; the server's regenerate call has none.
            ProfileSelectionSheet(mode: profileSheetMode,
                                  record: profileSheetMode == .regenerate && isLocalTranscript(fullTranscript.taskId)
                                      ? LocalTranscriptStore.shared.record(forTaskId: fullTranscript.taskId) : nil) { profile, usePremium, optimizeAudio, retranscribe, level in
                showProfileSheet = false
                if !retranscribe {
                    Task { await startRegenerate(profileId: profile.id, usePremium: usePremium, detailLevel: level) }
                } else {
                    Task { await startRetranscribe(profileId: profile.id, optimizeAudio: optimizeAudio) }
                }
            }
            .environment(recordingVM)
        }
        .task {
            // Ensure profiles are available for the regeneration sheet before
            // the user taps "Regenereer" (avoids an empty profile list).
            if recordingVM.availableProfiles.isEmpty {
                await recordingVM.reloadProfiles()
            }
            // Screenshot hook: `-TVDebugRegenerate YES` opens the regenerate sheet (debug builds only).
            if IOSDebug.string("TVDebugRegenerate") == "YES" {
                profileSheetMode = .regenerate
                showProfileSheet = true
            }

            // Local records already carry full content (raw + notule), no server fetch.
            if isLocalTranscript(transcript.taskId) {
                fullTranscript = transcript
                let hasNotule = !(transcript.notuleHtml ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let hasRaw = !(transcript.rawTranscription ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if !hasNotule && hasRaw { selectedTab = .raw }
                isLoadingDetail = false
                return
            }
            isLoadingDetail = true
            do {
                fullTranscript = try await APIService.shared.getTranscript(taskId: transcript.taskId)
                logger.info("Detail fetch success for \(LogRedact.mask(transcript.taskId)): notuleHtml=\(fullTranscript.notuleHtml != nil), rawTranscription=\(fullTranscript.rawTranscription != nil)")

                // If notule_html is empty, try fetching linked notes separately
                let hasNotule = !(fullTranscript.notuleHtml ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if !hasNotule {
                    if let html = try? await APIService.shared.getTranscriptNotes(taskId: transcript.taskId),
                       !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        fullTranscript.notuleHtml = html
                        logger.info("Loaded notule from /notes endpoint for \(LogRedact.mask(transcript.taskId))")
                    }
                }

                // Auto-select appropriate tab
                let finalHasNotule = !(fullTranscript.notuleHtml ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let finalHasRaw = !(fullTranscript.rawTranscription ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if !finalHasNotule && finalHasRaw {
                    selectedTab = .raw
                }
            } catch {
                logger.error("Detail fetch failed for \(LogRedact.mask(transcript.taskId)): \(LogRedact.mask(String(describing: error)))")
                errorMessage = error.localizedDescription
            }
            isLoadingDetail = false
        }
    }

    // MARK: - Header bar (tabs left, actions right; compact toolbar like Windows)

    private func headerBar(isCompact: Bool) -> some View {
        Group {
            if isCompact {
                // Narrow window: tabs and actions stack vertically so neither
                // row gets squeezed.
                VStack(alignment: .leading, spacing: TS.Spacing.xs) {
                    compactTabToggle
                    actionButtons
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .center, spacing: TS.Spacing.sm) {
                    // Tab toggle (left side)
                    compactTabToggle

                    Spacer(minLength: TS.Spacing.sm)

                    // Action buttons on the right
                    actionButtons
                }
            }
        }
        .padding(.horizontal, TS.Spacing.md)
        .padding(.bottom, TS.Spacing.xs)
    }

    @ViewBuilder
    private var compactTabToggle: some View {
        let hasNotule = !(fullTranscript.notuleHtml ?? "").isEmpty
        let hasRaw = !(fullTranscript.rawTranscription ?? "").isEmpty

        if hasNotule && hasRaw {
            HStack(spacing: 0) {
                compactTabButton(.notule, label: "Notule")
                compactTabButton(.raw, label: transcript.mergeSourcesJSON == nil ? "Transcriptie" : "Bronnotulen")
            }
            .background(Color.surfaceSecondary)
            .clipShape(RoundedRectangle(cornerRadius: TS.Radius.xs))
            .overlay {
                RoundedRectangle(cornerRadius: TS.Radius.xs)
                    .stroke(Color.borderPrimary, lineWidth: 1)
            }
        }
    }

    private func compactTabButton(_ tab: DetailTab, label: String) -> some View {
        let isActive = selectedTab == tab
        return Button {
            withAnimation(TS.Animation.quick) { selectedTab = tab }
        } label: {
            Text(label)
                .font(TS.Font.captionSemibold)
                .foregroundStyle(isActive ? .white : Color.labelSecondary)
                .padding(.horizontal, TS.Spacing.md)
                .padding(.vertical, TS.Spacing.xs + 2)
                .background {
                    if isActive {
                        RoundedRectangle(cornerRadius: TS.Radius.xs - 1)
                            .fill(Color.brandSecondary)
                    }
                }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Progress banners

    @ViewBuilder
    var progressBanners: some View {
        ObsidianLinkBanner()
        if isRegenerating {
            progressBanner(
                message: regeneratingMessage.isEmpty
                    ? "Notule wordt geregenereerd..."
                    : regeneratingMessage,
                color: Color.brandPrimary
            )
        }
        if isRetranscribing {
            progressBanner(
                message: retranscribeMessage.isEmpty
                    ? "Opnieuw transcriberen..."
                    : retranscribeMessage,
                color: Color.brandSecondary
            )
        }
        if let err = errorMessage {
            HStack(spacing: TS.Spacing.sm) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(Color.statusError)
                Text(err)
                    .font(TS.Font.footnote)
                    .foregroundStyle(Color.statusError)
                Spacer()
                Button {
                    errorMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.labelTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Foutmelding sluiten")
            }
            .padding(TS.Spacing.sm)
            .background {
                RoundedRectangle(cornerRadius: TS.Radius.sm, style: .continuous)
                    .fill(Color.statusError.opacity(0.08))
                    .overlay {
                        RoundedRectangle(cornerRadius: TS.Radius.sm, style: .continuous)
                            .stroke(Color.statusError.opacity(0.25), lineWidth: 1)
                    }
            }
        }
    }

    private func progressBanner(message: String, color: Color) -> some View {
        return HStack(spacing: TS.Spacing.sm) {
            ProgressView()
                .scaleEffect(0.8)
                .tint(color)
            Text(message)
                .font(TS.Font.footnoteMedium)
                .foregroundStyle(color)
            Spacer()
        }
        .padding(TS.Spacing.sm)
        .background {
            RoundedRectangle(cornerRadius: TS.Radius.sm, style: .continuous)
                .fill(color.opacity(0.08))
                .overlay {
                    RoundedRectangle(cornerRadius: TS.Radius.sm, style: .continuous)
                        .stroke(color.opacity(0.20), lineWidth: 1)
                }
        }
    }

    // MARK: - Tags section

    /// Existing tags matching the typed prefix, excluding already assigned ones.
    private var tagSuggestions: [String] {
        let q = newTagText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return availableTags
            .filter { !fullTranscript.tags.contains($0) }
            .filter { q.isEmpty || $0.lowercased().hasPrefix(q) }
            .prefix(6)
            .map { $0 }
    }

    private var tagsSection: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: TS.Spacing.xs) {
                ForEach(fullTranscript.tags, id: \.self) { tag in
                    HStack(spacing: 4) {
                        Text(tag)
                            .font(TS.Font.captionMedium)
                            .foregroundStyle(Color.brandSecondary)
                        Button {
                            Task { await removeTag(tag) }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(Color.brandSecondary.opacity(0.55))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, TS.Spacing.sm)
                    .padding(.vertical, 4)
                    .background {
                        Capsule().fill(Color.accentBgSecondary)
                            .overlay { Capsule().stroke(Color.brandSecondary.opacity(0.20), lineWidth: 1) }
                    }
                }

                if showAddTagField {
                    HStack(spacing: 4) {
                        TextField("Tag...", text: $newTagText)
                            .font(TS.Font.captionMedium)
                            .textFieldStyle(.plain)
                            .frame(width: 80)
                            .onSubmit { Task { await confirmAddTag() } }

                        Button {
                            Task { await confirmAddTag() }
                        } label: {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Color.brandAccent)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Tag toevoegen")

                        Button {
                            newTagText = ""
                            showAddTagField = false
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Color.labelTertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Annuleren")
                    }
                    .padding(.horizontal, TS.Spacing.sm)
                    .padding(.vertical, 4)
                    .background {
                        Capsule().fill(Color.surfaceSecondary)
                            .overlay { Capsule().stroke(Color.brandPrimary.opacity(0.3), lineWidth: 1) }
                    }

                    // Existing tags as one-tap suggestion chips
                    ForEach(tagSuggestions, id: \.self) { tag in
                        Button {
                            newTagText = tag
                            Task { await confirmAddTag() }
                        } label: {
                            Text(tag)
                                .font(TS.Font.captionMedium)
                                .foregroundStyle(Color.labelSecondary)
                                .padding(.horizontal, TS.Spacing.sm)
                                .padding(.vertical, 4)
                                .background {
                                    Capsule().stroke(Color.borderPrimary, style: StrokeStyle(lineWidth: 1, dash: [3]))
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Bestaande tag \(tag) toevoegen")
                    }
                } else {
                    Button {
                        withAnimation(TS.Animation.smooth) {
                            showAddTagField = true
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.labelTertiary)
                            .frame(width: 24, height: 24)
                            .background {
                                Circle().fill(Color.surfaceTertiary)
                                    .overlay { Circle().stroke(Color.borderPrimary, lineWidth: 1) }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Tag toevoegen")
                }
            }
        }
    }

    // MARK: - Action buttons

    private var actionButtons: some View {
        HStack(spacing: TS.Spacing.xs) {
            // Regenerate (AI action, prominent)
            if isRegenerating {
                HStack(spacing: TS.Spacing.xs) {
                    ProgressView().scaleEffect(0.65).tint(Color.brandPrimary)
                    Text("Genereren...")
                        .font(TS.Font.captionSemibold)
                        .foregroundStyle(Color.brandPrimary)
                }
                .padding(.horizontal, TS.Spacing.sm)
                .padding(.vertical, TS.Spacing.xs + 2)
                .background { Capsule().fill(Color.accentBgPrimary) }
            } else if !isEditingNotule {
                Button {
                    profileSheetMode = .regenerate
                    showProfileSheet = true
                } label: {
                    HStack(spacing: TS.Spacing.xs) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Regenereer")
                            .font(TS.Font.captionSemibold)
                    }
                    .foregroundStyle(Color.brandPrimary)
                    .padding(.horizontal, TS.Spacing.sm)
                    .padding(.vertical, TS.Spacing.xs + 2)
                    .background {
                        Capsule().fill(Color.accentBgPrimary)
                            .overlay { Capsule().stroke(Color.brandPrimary.opacity(0.20), lineWidth: 1) }
                    }
                }
                .buttonStyle(.plain)
            }

            // Edit notule
            if !isEditingNotule, let html = fullTranscript.notuleHtml, !html.isEmpty {
                detailIconButton(icon: "pencil", label: "Bewerken") {
                    editedHTML = prepareNotuleContent(html)
                    withAnimation(TS.Animation.smooth) {
                        isEditingNotule = true
                        selectedTab = .notule
                    }
                }
            }

            if selectedTab == .notule, fullTranscript.notuleHtml != nil {
                detailIconButton(icon: "textformat.abc", label: "Woord corrigeren") { openWordCorrection() }
            }

            // Generate title from notule content
            detailIconButton(icon: "sparkles", label: "Titel") {
                Task { await generateTitle() }
            }
            .disabled((fullTranscript.notuleHtml ?? "").isEmpty)

            // Export menu
            Menu {
                if RecordingFeatures.enabled { Toggle("Eigen notities meenemen", isOn: $includeOwnNotes); Divider() }
                Button { shareContent() } label: {
                    Label("Delen...", systemImage: "square.and.arrow.up")
                }
                Divider()
                Button { exportAsPDF() } label: {
                    Label("PDF", systemImage: "doc.richtext")
                }
                Button { exportDocument("docx") } label: { Label("Word (.docx)", systemImage: "doc.text") }
                Button { exportDocument("html") } label: { Label("HTML", systemImage: "chevron.left.forwardslash.chevron.right") }
                Button { exportAsMarkdown() } label: {
                    Label("Markdown", systemImage: "doc.plaintext")
                }
                if obsidianEnabled {
                    Button { exportToObsidian() } label: {
                        Label("Exporteer naar Obsidian", systemImage: "tray.and.arrow.down")
                    }
                    Button { importFromObsidian() } label: {
                        Label("Haal op uit Obsidian", systemImage: "tray.and.arrow.up")
                    }
                }
                Button { exportAsTXT() } label: {
                    Label("Platte tekst", systemImage: "doc.text")
                }
                ProspectFlowMenuItems(transcript: fullTranscript, onOpenError: { errorMessage = $0 }) { showProspectFlowSheet = true }
                    .disabled(isEditingNotule)
                Divider()
                Button { copyContent() } label: {
                    Label("Kopieer tekst", systemImage: "doc.on.doc")
                }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.labelSecondary)
                    .frame(width: 30, height: 30)
                    .background {
                        Circle().fill(Color.surfaceSecondary)
                            .overlay { Circle().stroke(Color.borderPrimary, lineWidth: 1) }
                    }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    private func detailIconButton(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.labelSecondary)
                .frame(width: 30, height: 30)
                .background {
                    Circle().fill(Color.surfaceSecondary)
                        .overlay { Circle().stroke(Color.borderPrimary, lineWidth: 1) }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - Content area

    // MARK: - Document Header

    private func documentHeader(isCompact: Bool) -> some View {
        VStack(alignment: .leading, spacing: TS.Spacing.xs) {
            // Accent line
            RoundedRectangle(cornerRadius: 2)
                .fill(
                    LinearGradient(
                        colors: [Color.brandPrimary, Color.brandPrimary.opacity(0.4)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(height: 3)
                .padding(.bottom, TS.Spacing.xs)

            // Inline editable title
            if isEditingTitle {
                HStack(spacing: TS.Spacing.sm) {
                    TextField("Titel", text: $pendingTitle, axis: .vertical)
                        .font(TS.Font.title3Bold)
                        .foregroundStyle(Color.labelPrimary)
                        .textFieldStyle(.plain)
                        .lineLimit(1...3)
                        .onSubmit {
                            Task { await saveTitle() }
                        }

                    Button {
                        Task { await saveTitle() }
                    } label: {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(Color.statusSuccess)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Titel opslaan")

                    Button {
                        isEditingTitle = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(Color.labelTertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Bewerken annuleren")
                }
                .padding(.vertical, 4)
                .padding(.horizontal, TS.Spacing.sm)
                .background(
                    RoundedRectangle(cornerRadius: TS.Radius.xs)
                        .stroke(Color.brandPrimary, lineWidth: 2)
                )
            } else {
                HStack(alignment: .top, spacing: TS.Spacing.xs) {
                    Text(fullTranscript.title.isEmpty ? "Naamloze opname" : fullTranscript.title)
                        .font(TS.Font.title3Bold)
                        .foregroundStyle(Color.labelPrimary)
                        .lineLimit(3)

                    Image(systemName: "pencil")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.labelTertiary)
                        .padding(.top, 5)
                }
                .onTapGesture {
                    pendingTitle = fullTranscript.title
                    isEditingTitle = true
                }
                #if os(macOS)
                .onHover { hovering in
                    if hovering {
                        NSCursor.iBeam.push()
                    } else {
                        NSCursor.pop()
                    }
                }
                #endif
            }

            // Metadata row
            HStack(spacing: TS.Spacing.xs) {
                Text(fullTranscript.date, style: .date)
                    .font(TS.Font.caption)
                    .foregroundStyle(Color.labelTertiary)

                if let duration = fullTranscript.duration, duration > 0 {
                    Text("·")
                        .foregroundStyle(Color.labelTertiary)
                    Text(formatDuration(duration))
                        .font(TS.Font.caption)
                        .foregroundStyle(Color.labelTertiary)
                }

                if let profileName = fullTranscript.profileName, !profileName.isEmpty {
                    Text("·")
                        .foregroundStyle(Color.labelTertiary)
                    Text(profileName)
                        .font(TS.Font.caption)
                        .foregroundStyle(Color.labelSecondary)
                }
            }

            // Tags
            if !fullTranscript.tags.isEmpty {
                HStack(spacing: TS.Spacing.xs) {
                    ForEach(fullTranscript.tags, id: \.self) { tag in
                        Text(tag)
                            .font(TS.Font.micro)
                            .foregroundStyle(Color.brandPrimary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.accentBgPrimary)
                            .clipShape(Capsule())
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, isCompact ? TS.Spacing.md : TS.Spacing.lg)
        .padding(.vertical, TS.Spacing.md)
        .background(Color.surfacePrimary)
    }

    private func formatDuration(_ seconds: Double) -> String {
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        if mins > 0 {
            return "\(mins) min \(secs) sec"
        }
        return "\(secs) sec"
    }

    /// Rejected local notule draft (audit), shown above the approved notule.
    @ViewBuilder
    var draftReviewSection: some View {
        if let record = LocalTranscriptStore.shared.record(forTaskId: fullTranscript.taskId),
           let draft = record.notuleDraftHtml {
            DraftReviewSection(reason: record.notuleReviewReason ?? "", draftHtml: draft)
        }
    }

    @ViewBuilder
    var contentArea: some View {
        let hasNotule = !(fullTranscript.notuleHtml ?? "").isEmpty
        let hasRaw = !(fullTranscript.rawTranscription ?? "").isEmpty

        if !hasNotule && !hasRaw {
            VStack(spacing: TS.Spacing.md) {
                Spacer()
                if let error = errorMessage {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 40))
                        .foregroundStyle(Color.statusWarning)
                    Text("Laden mislukt")
                        .font(TS.Font.callout)
                        .foregroundStyle(Color.labelSecondary)
                    Text(error)
                        .font(TS.Font.caption)
                        .foregroundStyle(Color.labelTertiary)
                        .multilineTextAlignment(.center)
                } else {
                    Image(systemName: "doc.text")
                        .font(.system(size: 40))
                        .foregroundStyle(Color.labelTertiary)
                    Text("Geen notulen beschikbaar")
                        .font(TS.Font.callout)
                        .foregroundStyle(Color.labelSecondary)
                    Button {
                        profileSheetMode = .regenerate
                        showProfileSheet = true
                    } label: {
                        HStack(spacing: TS.Spacing.xs) {
                            Image(systemName: "sparkles")
                            Text("Notulen genereren")
                        }
                        .font(TS.Font.footnoteSemibold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, TS.Spacing.lg)
                        .padding(.vertical, TS.Spacing.sm)
                        .background(Color.brandPrimary)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if selectedTab == .notule, let html = fullTranscript.notuleHtml, !html.isEmpty {
            htmlContentView(html)
        } else if selectedTab == .raw || fullTranscript.notuleHtml == nil || fullTranscript.notuleHtml!.isEmpty {
            rawTranscriptView
        }
    }

    private func htmlContentView(_ html: String) -> some View {
        VStack(spacing: 0) {
            if !isEditingNotule {
                ContextSuggestionBar(taskId: fullTranscript.taskId, profileName: fullTranscript.profileName ?? "", scope: correctionProfileId,
                                     profiles: recordingVM.availableProfiles, applyCorrection: applyWordCorrection)
            }
            if fullTranscript.profileName == "Prospectflow offerte", ProspectFlowService.hasVerifiedKey {
                VStack(alignment: .leading, spacing: TS.Spacing.sm) {
                    Text("Beoordeel de woordenboekvoorstellen en pas de notule aan waar nodig.")
                        .font(TS.Font.footnote).foregroundStyle(Color.labelSecondary)
                    Button("Notule accorderen en naar Prospect Flow") { showProspectFlowSheet = true }
                        .buttonStyle(.borderedProminent).tint(Color.brandPrimary)
                        .disabled(isEditingNotule)
                }
                .padding(TS.Spacing.md).frame(maxWidth: .infinity, alignment: .leading)
            }
            if isEditingNotule {
                FormattingToolbar(webView: editableWebViewRef)
                    .padding(.horizontal, TS.Spacing.md)
                    .padding(.vertical, TS.Spacing.xs)
            }

            DocumentBrandingPicker(taskId: fullTranscript.taskId) { json in
                fullTranscript.documentBrandingJSON = json
            }
            if let snapshot = fullTranscript.documentBrandingJSON {
                DocumentWebView(html: isEditingNotule ? prepareNotuleContent(html) : html,
                                title: isEditingNotule ? "" : fullTranscript.title,
                                snapshot: snapshot, editable: isEditingNotule,
                                onContent: { editedHTML = $0 },
                                onWebViewReady: { ref in Task { @MainActor in editableWebViewRef = ref } })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EditableHTMLWebView(
                    htmlContent: html,
                    editedHTML: $editedHTML,
                    isEditing: isEditingNotule,
                    isDarkMode: colorScheme == .dark,
                    onWebViewReady: { ref in
                        Task { @MainActor in editableWebViewRef = ref }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if isEditingNotule {
                        RoundedRectangle(cornerRadius: 0)
                            .stroke(Color.brandPrimary.opacity(0.3), lineWidth: 2)
                    }
                }
            }
            if !isEditingNotule {
                NotuleUsageFooter(taskId: fullTranscript.taskId, html: html)
                    .padding(.horizontal, TS.Spacing.md)
                    .padding(.vertical, TS.Spacing.xs)
            }

            if isEditingNotule {
                editingActionBar
                    .padding(.horizontal, TS.Spacing.md)
                    .padding(.vertical, TS.Spacing.sm)
                    .background(Color.surfacePrimary)
                    .overlay(alignment: .top) { Divider() }
            }
        }
    }

    private var editingActionBar: some View {
        HStack(spacing: TS.Spacing.sm) {
            Button {
                withAnimation(TS.Animation.smooth) {
                    isEditingNotule = false
                    editedHTML = ""
                }
            } label: {
                Text("Annuleren")
                    .font(TS.Font.footnoteSemibold)
            }
            .buttonStyle(SecondaryButtonStyle())

            Spacer()

            Button {
                Task { await saveNotuleEdits() }
            } label: {
                HStack(spacing: TS.Spacing.xs) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Opslaan")
                        .font(TS.Font.footnoteSemibold)
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(editedHTML.isEmpty)
        }
        .padding(.top, TS.Spacing.sm)
    }

    @State private var editableWebViewRef: WKWebView? = nil

    @ViewBuilder
    private var rawTranscriptView: some View {
        if let raw = fullTranscript.rawTranscription, !raw.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: TS.Spacing.md) {
                    HStack(alignment: .center) {
                        Label(transcript.mergeSourcesJSON == nil ? "Ruwe transcriptie" : "Bronnotulen", systemImage: "doc.text")
                            .font(TS.Font.captionSemibold)
                            .foregroundStyle(Color.labelTertiary)
                        Spacer()
                        Button {
                            #if os(macOS)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(raw, forType: .string)
                            #else
                            UIPasteboard.general.string = raw
                            #endif
                        } label: {
                            HStack(spacing: TS.Spacing.xs) {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 11, weight: .medium))
                                Text("Kopieer")
                                    .font(TS.Font.captionSemibold)
                            }
                            .foregroundStyle(Color.brandPrimary)
                            .padding(.horizontal, TS.Spacing.sm)
                            .padding(.vertical, TS.Spacing.xs)
                            .background {
                                Capsule().fill(Color.accentBgPrimary)
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    if let note = QuickNoteStore.note(forTranscriptId: fullTranscript.taskId) {
                        VStack(alignment: .leading, spacing: TS.Spacing.xs) {
                            Label("Notitie tijdens opname", systemImage: "square.and.pencil")
                                .font(TS.Font.captionSemibold)
                                .foregroundStyle(Color.labelTertiary)
                            Text(note)
                                .font(TS.Font.body)
                                .foregroundStyle(Color.labelPrimary)
                                .textSelection(.enabled)
                        }
                        .padding(TS.Spacing.sm)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: TS.Radius.sm, style: .continuous).fill(Color.surfaceSecondary))
                    }

                    Text(raw)
                        .font(.system(size: 14.5, weight: .regular))
                        .foregroundStyle(Color.labelPrimary)
                        .lineSpacing(6)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, TS.Spacing.lg)
                .padding(.vertical, TS.Spacing.lg)
                // Centered reading column on wide windows.
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: TS.Spacing.sm) {
                Spacer()
                Image(systemName: "waveform.slash")
                    .font(.system(size: 36))
                    .foregroundStyle(Color.labelTertiary)
                Text("Geen ruwe transcriptie beschikbaar")
                    .font(TS.Font.footnote)
                    .foregroundStyle(Color.labelTertiary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var detailToolbar: some ToolbarContent {
        // Intentionally empty: all actions are in the header bar.
        // NavigationStack provides the back button automatically.
        ToolbarItem(placement: .primaryAction) {
            EmptyView()
        }
    }

    // MARK: - Actions

    func saveTitle() async {
        let newTitle = pendingTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newTitle.isEmpty else { return }
        if newTitle == fullTranscript.title { isEditingTitle = false; return }
        let original = fullTranscript.title
        fullTranscript.title = newTitle
        do {
            if isLocalTranscript(fullTranscript.taskId) {
                try LocalTranscriptStore.shared.updateTitle(taskId: fullTranscript.taskId, title: newTitle)
            } else {
                try await APIService.shared.updateTranscriptTitle(taskId: fullTranscript.taskId, title: newTitle)
            }
            isEditingTitle = false
        } catch {
            fullTranscript.title = original
            errorMessage = error.localizedDescription
        }
    }

    private static let sectionWords: Set<String> = [
        "besluiten", "kernargumenten", "notulen", "samenvatting",
        "actiepunten", "agendapunten", "conclusie", "inleiding",
        "toelichting", "bijlagen", "vervolgstappen"
    ]

    func generateTitle() async {
        guard let html = fullTranscript.notuleHtml, !html.isEmpty else { return }

        // Extract text from HTML tags using regex
        func extractTexts(tag: String) -> [String] {
            let pattern = "<\(tag)[^>]*>(.*?)</\(tag)>"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
            let range = NSRange(html.startIndex..., in: html)
            return regex.matches(in: html, range: range).compactMap { match in
                guard let textRange = Range(match.range(at: 1), in: html) else { return nil }
                // Strip nested tags
                let raw = String(html[textRange])
                let stripped = raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return stripped.isEmpty ? nil : stripped
            }
        }

        var candidates: [String] = []

        // 1. h4 subtitles (handleiding-profiel puts real title here)
        candidates.append(contentsOf: extractTexts(tag: "h4").filter { $0.count > 5 && $0.count < 120 })

        // 2. h1 headings (skip h2/h3, those are section headings)
        candidates.append(contentsOf: extractTexts(tag: "h1").filter { $0.count > 3 && $0.count < 120 })

        // 3. First bold/strong text
        candidates.append(contentsOf: extractTexts(tag: "strong").filter { $0.count > 5 && $0.count < 120 })
        candidates.append(contentsOf: extractTexts(tag: "b").filter { $0.count > 5 && $0.count < 120 })

        // 4. First non-trivial paragraph
        for text in extractTexts(tag: "p") where text.count > 10 && text.count < 120 {
            candidates.append(text.count > 80 ? String(text.prefix(77)) + "..." : text)
        }

        // Filter section words and find first candidate different from current title
        let currentLower = fullTranscript.title.lowercased()
        let newTitle = candidates.first { candidate in
            let lower = candidate.lowercased()
            return lower != currentLower && !Self.sectionWords.contains(lower)
        }

        if let newTitle {
            let original = fullTranscript.title
            fullTranscript.title = newTitle
            do {
                if isLocalTranscript(fullTranscript.taskId) {
                    try LocalTranscriptStore.shared.updateTitle(taskId: fullTranscript.taskId, title: newTitle)
                } else {
                    try await APIService.shared.updateTranscriptTitle(taskId: fullTranscript.taskId, title: newTitle)
                }
            } catch {
                fullTranscript.title = original
                errorMessage = error.localizedDescription
            }
        }
    }

    private func removeTag(_ tag: String) async {
        let original = fullTranscript.tags
        fullTranscript.tags.removeAll { $0 == tag }
        do {
            if isLocalTranscript(fullTranscript.taskId) {
                try LocalTranscriptStore.shared.updateTags(taskId: fullTranscript.taskId, tags: fullTranscript.tags)
            } else {
                try await APIService.shared.updateTranscriptTags(taskId: fullTranscript.taskId, tags: fullTranscript.tags)
            }
        } catch {
            fullTranscript.tags = original
            errorMessage = error.localizedDescription
        }
    }

    private func confirmAddTag() async {
        let tag = newTagText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty, !fullTranscript.tags.contains(tag) else {
            newTagText = ""
            showAddTagField = false
            return
        }
        let original = fullTranscript.tags
        fullTranscript.tags.append(tag)
        do {
            if isLocalTranscript(fullTranscript.taskId) {
                try LocalTranscriptStore.shared.updateTags(taskId: fullTranscript.taskId, tags: fullTranscript.tags)
            } else {
                try await APIService.shared.updateTranscriptTags(taskId: fullTranscript.taskId, tags: fullTranscript.tags)
            }
            newTagText = ""
            showAddTagField = false
        } catch {
            fullTranscript.tags = original
            errorMessage = error.localizedDescription
        }
    }

    private var correctionProfileId: String? {
        let localId = LocalTranscriptStore.shared.record(forTaskId: fullTranscript.taskId)?.profileId
        return localId.flatMap { $0.isEmpty ? nil : $0 }
            ?? recordingVM.availableProfiles.first { $0.name == fullTranscript.profileName || $0.id == fullTranscript.profileName }?.id
    }
    private func openWordCorrection() {
        let entry = PersonalCorrection(scope: correctionProfileId)
        #if os(macOS)
        if let webView = editableWebViewRef {
            Task { @MainActor in
                var selectedEntry = entry
                if let selected = try? await webView.evaluateJavaScript("window.getSelection().toString()") as? String {
                    selectedEntry.variants = [selected.trimmingCharacters(in: .whitespacesAndNewlines)]
                }
                wordCorrection = selectedEntry
            }
            return
        }
        #endif
        wordCorrection = entry
    }
    private func applyWordCorrection(_ draft: PersonalCorrection, remember: Bool) async throws {
        var entry = draft
        entry.canonical = entry.canonical.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.variants = entry.variants.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let entries = try PersonalCorrections.load()
        try PersonalCorrections.validate(CorrectionDocument(entries: remember ? PersonalCorrections.upsert(entries, entry: entry) : [entry]))
        let original = isEditingNotule ? restoreNotuleMarkup(original: fullTranscript.notuleHtml ?? "", editedBody: editedHTML) : fullTranscript.notuleHtml ?? ""
        let (html, correctedTranscript, title) = PersonalCorrections.apply(entry, notule: original, transcript: fullTranscript.rawTranscription, title: fullTranscript.title)
        let transcript = fullTranscript.mergeSourcesJSON == nil ? correctedTranscript : fullTranscript.rawTranscription
        if isLocalTranscript(fullTranscript.taskId) {
            try LocalTranscriptStore.shared.updateNotule(taskId: fullTranscript.taskId, html: html, transcription: transcript, title: title)
        } else {
            try await APIService.shared.updateNotuleHTML(taskId: fullTranscript.taskId, html: html)
            if title != fullTranscript.title { try await APIService.shared.updateTranscriptTitle(taskId: fullTranscript.taskId, title: title) }
            if let transcript, transcript != fullTranscript.rawTranscription {
                try await APIService.shared.updateTranscription(taskId: fullTranscript.taskId, text: transcript)
            }
        }
        fullTranscript.notuleHtml = html
        fullTranscript.rawTranscription = transcript
        fullTranscript.title = title
        if isEditingNotule { editedHTML = prepareNotuleContent(html); isEditingNotule = false }
        if remember {
            do { try PersonalCorrections.saveRecording(entry, source: "handmatig") }
            catch { throw NSError(domain: "PersonalCorrections", code: 2, userInfo: [NSLocalizedDescriptionKey: "Notule opgeslagen, maar de correctie is niet onthouden: " + error.localizedDescription]) }
        }
        if ObsidianService.isEnabled {
            do { try await ObsidianService.tryExport(title: fullTranscript.title, html: html, date: fullTranscript.date, participants: [], profileName: fullTranscript.profileName, tags: fullTranscript.tags, noteID: fullTranscript.taskId) }
            catch ObsidianService.ObsidianError.vaultLinkBroken {}   // shown once by ObsidianLinkBanner
            catch { errorMessage = "Notule opgeslagen, maar Obsidian-sync mislukt: " + error.localizedDescription }
        }
    }

    private func saveNotuleEdits() async {
        let editedBody = editedHTML.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !editedBody.isEmpty else { return }
        let html = restoreNotuleMarkup(original: fullTranscript.notuleHtml ?? "", editedBody: editedBody)
        do {
            if isLocalTranscript(fullTranscript.taskId) {
                try LocalTranscriptStore.shared.updateNotule(taskId: fullTranscript.taskId, html: html)
            } else {
                try await APIService.shared.updateNotuleHTML(taskId: fullTranscript.taskId, html: html)
            }
            fullTranscript.notuleHtml = html
            editedHTML = ""
            withAnimation(TS.Animation.smooth) { isEditingNotule = false }
            logger.info("Notule saved for \(LogRedact.mask(fullTranscript.taskId))")
            if ObsidianService.isEnabled {
                do {
                    try await ObsidianService.tryExport(
                        title: fullTranscript.title, html: html, date: fullTranscript.date,
                        participants: [], profileName: fullTranscript.profileName,
                        tags: fullTranscript.tags, noteID: fullTranscript.taskId)
                } catch ObsidianService.ObsidianError.vaultLinkBroken {
                    // Shown once by ObsidianLinkBanner.
                } catch {
                    errorMessage = "Notule opgeslagen, maar Obsidian-sync mislukt: \(error.localizedDescription)"
                }
            }
        } catch {
            errorMessage = "Opslaan mislukt: \(error.localizedDescription)"
            logger.error("Save notule failed: \(LogRedact.mask(String(describing: error)))")
        }
    }

    private func startRegenerate(profileId: String, usePremium: Bool = false, detailLevel: NotuleDetailLevel? = nil) async {
        isRegenerating = true
        regeneratingMessage = "Notule wordt lokaal geregenereerd..."

        // Local records regenerate entirely on-device from the stored transcription.
        if isLocalTranscript(fullTranscript.taskId) {
            defer { isRegenerating = false; regeneratingMessage = "" }
            do {
                let result = try await recordingVM.regenerateNotuleLocally(
                    taskId: fullTranscript.taskId, profileId: profileId, detailLevel: detailLevel
                )
                fullTranscript.notuleHtml = result.html
                fullTranscript.title = result.title
                selectedTab = .notule
                if let record = LocalTranscriptStore.shared.record(forTaskId: fullTranscript.taskId) {
                    ObsidianService.autoExport(record)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            return
        }

        regeneratingMessage = usePremium
            ? "Notule wordt geregenereerd met premium model..."
            : "Notule wordt geregenereerd..."
        do {
            let task = try await APIService.shared.regenerateNotule(
                taskId: fullTranscript.taskId,
                profileId: profileId,
                usePremium: usePremium
            )
            recordingVM.addTask(task)
            // Poll every 4 seconds, max 60 iterations (4 minutes)
            for iteration in 0..<60 {
                try await Task.sleep(nanoseconds: 4_000_000_000)
                let updated = try await APIService.shared.getTaskStatus(taskId: task.taskId)
                let progress = Int((updated.status.progress) * 100)
                regeneratingMessage = "\(updated.status.displayName)... \(progress)%"
                recordingVM.updateTask(task.id, status: updated.status, progress: updated.progress,
                                       errorMessage: updated.errorMessage)

                if updated.status == .completed {
                    let completed = try await APIService.shared.getTranscript(taskId: fullTranscript.taskId)
                    if let serverHtml = updated.notuleHtml ?? completed.notuleHtml {
                        let html = try await recordingVM.addNotesSectionToCloudNotule(
                            taskId: fullTranscript.taskId, html: serverHtml, profileId: profileId, force: true)
                        fullTranscript.notuleHtml = html
                        fullTranscript.title = completed.title
                        fullTranscript.profileName = recordingVM.availableProfiles.first { $0.id == profileId }?.name ?? completed.profileName
                        selectedTab = .notule
                        if ObsidianService.isEnabled {
                            ObsidianService.tryExportDetached(
                                title: completed.title, html: html, date: completed.date,
                                participants: [], profileName: completed.profileName,
                                tags: completed.tags, noteID: completed.taskId)
                        }
                    } else {
                        errorMessage = "De taak is voltooid, maar de notule ontbreekt. Vernieuw het document."
                    }
                    break
                } else if updated.status == .error {
                    errorMessage = updated.errorMessage ?? "Generatie mislukt"
                    break
                }
                _ = iteration // suppress warning
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isRegenerating = false
        regeneratingMessage = ""
    }

    private func startRetranscribe(profileId: String, optimizeAudio: Bool) async {
        isRetranscribing = true
        retranscribeMessage = "Controleren op lokale audio..."

        let hasLocal = recordingVM.hasLocalAudio(for: fullTranscript.taskId)
        guard hasLocal else {
            retranscribeMessage = ""
            isRetranscribing = false
            errorMessage = "Geen lokale audio gevonden voor hertranscriptie"
            return
        }

        let path = UserDefaults.standard.string(forKey: "localAudio_\(fullTranscript.taskId)")
            ?? LocalTranscriptStore.shared.record(forTaskId: fullTranscript.taskId)?.localAudioPath
        if let path, FileManager.default.fileExists(atPath: path) {
            if recordingVM.isLocalMode {
                await recordingVM.processLocally(url: URL(fileURLWithPath: path), profileId: profileId, optimizeAudio: optimizeAudio)
            } else {
                await recordingVM.uploadFile(URL(fileURLWithPath: path), profileId: profileId, optimizeAudio: optimizeAudio)
            }
        } else {
            errorMessage = "Geen lokale audio gevonden voor hertranscriptie"
        }

        isRetranscribing = false
        retranscribeMessage = ""
    }

    func copyContent() {
        let content: String
        if selectedTab == .notule, let html = exportNotuleHTML {
            content = HTMLPlainText.from(html)
        } else {
            content = fullTranscript.rawTranscription ?? ""
        }

        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
        #else
        UIPasteboard.general.string = content
        #endif
    }

    func exportAsPDF() { exportDocument("pdf") }

    func exportDocument(_ ext: String) {
        guard let html = exportNotuleHTML
            ?? fullTranscript.rawTranscription.map(ExportFile.transcriptHTML) else { return }
        Task { @MainActor in
            do { try await DocumentExporter.export(html: html, title: fullTranscript.title,
                                                   snapshot: fullTranscript.documentBrandingJSON, ext: ext) }
            catch { errorMessage = "Exporteren mislukt: \(error.localizedDescription)" }
        }
    }

    func exportAsTXT() {
        // Raw transcripts are already plain text; only notule HTML is converted.
        let stripped = exportNotuleHTML.map(HTMLPlainText.from) ?? fullTranscript.rawTranscription ?? ""

        #if os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ExportFile.filename(title: fullTranscript.title, ext: "txt")
        panel.allowedContentTypes = [ExportFile.contentType(ext: "txt")]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try stripped.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                errorMessage = "Exporteren mislukt: \(error.localizedDescription)"
            }
        }
        #else
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(ExportFile.filename(title: fullTranscript.title, ext: "txt"))
        do {
            try stripped.write(to: tempURL, atomically: true, encoding: .utf8)
        } catch {
            errorMessage = "Exporteren mislukt: \(error.localizedDescription)"
            return
        }
        let activityVC = UIActivityViewController(activityItems: [tempURL], applicationActivities: nil)
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let rootVC = windowScene.windows.first?.rootViewController {
            rootVC.present(activityVC, animated: true)
        }
        #endif
    }

    func exportAsMarkdown() {
        // A raw transcript is plain text: never run it through the HTML converter.
        let md = exportNotuleHTML.map(htmlToMarkdown) ?? fullTranscript.rawTranscription ?? ""

        #if os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ExportFile.filename(title: fullTranscript.title, ext: "md")
        panel.allowedContentTypes = [ExportFile.contentType(ext: "md")]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try md.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                errorMessage = "Exporteren mislukt: \(error.localizedDescription)"
            }
        }
        #else
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(ExportFile.filename(title: fullTranscript.title, ext: "md"))
        do {
            try md.write(to: tempURL, atomically: true, encoding: .utf8)
        } catch {
            errorMessage = "Exporteren mislukt: \(error.localizedDescription)"
            return
        }
        let activityVC = UIActivityViewController(activityItems: [tempURL], applicationActivities: nil)
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let rootVC = windowScene.windows.first?.rootViewController {
            rootVC.present(activityVC, animated: true)
        }
        #endif
    }

    func exportToObsidian() {
        Task { @MainActor in
            do {
                let html = exportNotuleHTML ?? ""
                guard !html.isEmpty else { errorMessage = "Geen notule om te exporteren."; return }
                let record = LocalTranscriptStore.shared.record(forTaskId: fullTranscript.taskId)
                try await ObsidianService.tryExport(title: fullTranscript.title, html: html, date: fullTranscript.date,
                    participants: record?.participants ?? [], profileName: fullTranscript.profileName,
                    tags: fullTranscript.tags, noteID: fullTranscript.taskId)
                errorMessage = nil
            } catch ObsidianService.ObsidianError.vaultLinkBroken {
                // Shown once by ObsidianLinkBanner.
            } catch {
                errorMessage = "Obsidian-export mislukt: \(error.localizedDescription)"
            }
        }
    }

    func importFromObsidian() {
        Task { @MainActor in
            do {
                let note = try await ObsidianService.readNote(
                    title: fullTranscript.title, date: fullTranscript.date, noteID: fullTranscript.taskId)
                if note.html != fullTranscript.notuleHtml { pendingObsidianImport = note }
            } catch ObsidianService.ObsidianError.vaultLinkBroken {
                // Shown once by ObsidianLinkBanner.
            } catch {
                errorMessage = "Obsidian ophalen mislukt: \(error.localizedDescription)"
            }
        }
    }

    private func applyObsidianImport() async {
        guard let note = pendingObsidianImport else { return }
        pendingObsidianImport = nil
        do {
            if isLocalTranscript(fullTranscript.taskId) {
                try LocalTranscriptStore.shared.updateNotule(taskId: fullTranscript.taskId, html: note.html)
            } else {
                try await APIService.shared.updateNotuleHTML(taskId: fullTranscript.taskId, html: note.html)
            }
            fullTranscript.notuleHtml = note.html
            ObsidianService.acknowledgeImport(filename: note.filename, markdown: note.markdown)
            selectedTab = .notule
            errorMessage = nil
        } catch {
            errorMessage = "Obsidian-versie opslaan mislukt: \(error.localizedDescription)"
        }
    }

    func shareContent() {
        // The screen shows the notule, so that is what Delen sends; the transcript only when there is no notule.
        let notule = HTMLPlainText.from(exportNotuleHTML ?? "")
        let text = notule.isEmpty ? (fullTranscript.rawTranscription ?? "") : notule
        #if os(macOS)
        let picker = NSSharingServicePicker(items: [text])
        picker.show(relativeTo: .zero, of: NSApp.keyWindow?.contentView ?? NSView(), preferredEdge: .minY)
        #else
        let activityVC = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let rootVC = windowScene.windows.first?.rootViewController {
            rootVC.present(activityVC, animated: true)
        }
        #endif
    }
}

// MARK: - Preview

#Preview {
    TranscriptsView(transcriptsNavPath: .constant(NavigationPath()))
        .environment(RecordingViewModel())
}


private struct MergeNotulenSheet: View {
    @Environment(RecordingViewModel.self) private var recordingVM
    @Environment(\.dismiss) private var dismiss
    let sources: [Transcript]
    let onMerge: (String) -> Void
    @State private var profileId = ""

    private var profiles: [Profile] {
        recordingVM.availableProfiles.isEmpty ? Profile.defaults : recordingVM.availableProfiles
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: TS.Spacing.lg) {
                    HStack(spacing: TS.Spacing.md) {
                        Image(systemName: "doc.on.doc.fill")
                            .font(TS.Font.title2)
                            .foregroundStyle(Color.brandPrimary)
                            .padding(TS.Spacing.sm)
                            .background(Color.brandPrimary.opacity(0.12), in: RoundedRectangle(cornerRadius: TS.Radius.sm))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: TS.Spacing.xs) {
                            Text("\(sources.count) bronnotulen")
                                .font(TS.Font.title3Semibold)
                        }
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: TS.Spacing.sm)], alignment: .leading, spacing: TS.Spacing.sm) {
                        ForEach(sources.sorted { $0.date == $1.date ? $0.taskId < $1.taskId : $0.date < $1.date }) { source in
                            VStack(alignment: .leading, spacing: TS.Spacing.sm) {
                                HStack {
                                    Image(systemName: "doc.text")
                                        .font(TS.Font.title3)
                                        .foregroundStyle(Color.brandPrimary)
                                        .accessibilityHidden(true)
                                    Spacer(minLength: TS.Spacing.sm)
                                    Text(source.date, style: .date)
                                        .font(TS.Font.caption)
                                        .foregroundStyle(Color.labelSecondary)
                                }
                                Text(source.title)
                                    .font(TS.Font.bodyMedium)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .foregroundStyle(Color.labelPrimary)
                            }
                            .padding(TS.Spacing.md)
                            .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
                            .background(Color.surfaceSecondary, in: RoundedRectangle(cornerRadius: TS.Radius.md))
                            .overlay(RoundedRectangle(cornerRadius: TS.Radius.md).strokeBorder(Color.borderPrimary.opacity(0.6)))
                            .accessibilityElement(children: .combine)
                        }
                    }

                    VStack(alignment: .leading, spacing: TS.Spacing.sm) {
                        Picker("Notulenprofiel", selection: $profileId) {
                            ForEach(profiles) { Text($0.name).tag($0.id) }
                        }
                        Text("Originelen blijven bewaard.")
                            .font(TS.Font.caption)
                            .foregroundStyle(Color.labelSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(TS.Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.surfaceSecondary, in: RoundedRectangle(cornerRadius: TS.Radius.md))
                }
                .padding(TS.Spacing.lg)
            }
            .navigationTitle("Notulen samenvoegen")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuleren") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Samenvoegen") { onMerge(profileId) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .tint(Color.brandPrimary)
                        .disabled(recordingVM.isMerging || sources.count < 2 || !profiles.contains { $0.id == profileId })
                }
            }
            .onAppear { profileId = recordingVM.selectedProfile?.id ?? profiles.first?.id ?? "" }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 600, maxWidth: 720, minHeight: 440, idealHeight: 580, maxHeight: 800)
        #endif
    }
}
