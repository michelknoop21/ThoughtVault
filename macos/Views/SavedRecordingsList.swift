// SavedRecordingsList.swift
// ThoughtVault
//
// Full list of saved audio files, grouped by month, with the matching note title
// when one exists. Shown in the "Opgeslagen opnames" sheet on macOS and iOS.

import SwiftUI

struct SavedRecordingsList: View {

    @Environment(RecordingViewModel.self) private var recordingVM
    let onReprocess: (SavedRecording) -> Void

    @State private var query = ""
    @State private var recordingToDelete: SavedRecording?
    @State private var notes: [String: TranscriptRecord] = [:]
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: TS.Spacing.md) {
            toolbar
            if recordingVM.savedRecordings.isEmpty {
                emptyState("Nog geen opgeslagen opnames", icon: "waveform")
            } else if sections.isEmpty {
                emptyState("Geen opnames gevonden voor ‘\(query)’", icon: "magnifyingglass")
            } else {
                ForEach(sections, id: \.title) { section in
                    VStack(alignment: .leading, spacing: TS.Spacing.xs) {
                        Text(section.title)
                            .font(TS.Font.microBold)
                            .foregroundStyle(Color.labelTertiary)
                            .textCase(.uppercase)
                            .padding(.leading, TS.Spacing.xs)
                        VStack(spacing: 0) {
                            ForEach(Array(section.items.enumerated()), id: \.element.id) { index, recording in
                                if index > 0 { Divider().padding(.leading, 52) }
                                row(recording)
                            }
                        }
                        .vaultPanel(radius: TS.Radius.md)
                    }
                }
            }
            Text("Opnames waarvan al notulen bestaan, worden \(AudioRecorder.retentionDays) dagen na het opnemen automatisch verwijderd. Andere opnames blijven staan.")
                .font(TS.Font.caption)
                .foregroundStyle(Color.labelTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear(perform: loadNotes)
        .onChange(of: recordingVM.savedRecordings.count) { loadNotes() }
        // A note that finishes while the sheet is open updates its row.
        .task {
            for await _ in NotificationCenter.default.notifications(named: LocalTranscriptStore.didChange) { loadNotes() }
        }
        .confirmationDialog("Opname verwijderen?", isPresented: Binding(
            get: { recordingToDelete != nil },
            set: { if !$0 { recordingToDelete = nil } }
        ), titleVisibility: .visible, presenting: recordingToDelete) { recording in
            Button("Verwijderen", role: .destructive) {
                withAnimation(TS.Animation.smooth) { recordingVM.deleteSavedRecording(recording) }
                recordingToDelete = nil
            }
            Button("Annuleren", role: .cancel) { recordingToDelete = nil }
        } message: { _ in
            Text("Het audiobestand wordt permanent verwijderd. Dit kan niet ongedaan worden gemaakt.")
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: TS.Spacing.sm) {
            HStack(spacing: TS.Spacing.xs) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Color.labelTertiary)
                TextField("Zoek op titel of bestandsnaam", text: $query)
                    .textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Color.labelTertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Zoekveld leegmaken")
                }
            }
            .font(TS.Font.footnote)
            .padding(.horizontal, TS.Spacing.sm)
            .padding(.vertical, 7)
            .background {
                RoundedRectangle(cornerRadius: TS.Radius.sm, style: .continuous)
                    .fill(Color.surfaceSecondary)
            }

            Text(countLabel)
                .font(TS.Font.caption)
                .foregroundStyle(Color.labelSecondary)
                .monospacedDigit()
                .fixedSize()

            #if os(macOS)
            Button {
                recordingVM.openRecordingsFolder()
            } label: {
                pill("Toon in Finder", icon: "folder", tint: Color.labelSecondary, fill: Color.surfaceSecondary)
            }
            .buttonStyle(.plain)
            .fixedSize()
            #endif
        }
    }

    private var countLabel: String {
        let total = recordingVM.savedRecordings.count
        let shown = sections.reduce(0) { $0 + $1.items.count }
        if shown != total { return String(localized: "\(shown) van \(total)") }
        return total == 1 ? String(localized: "1 opname") : String(localized: "\(total) opnames")
    }

    // MARK: Row

    private func row(_ recording: SavedRecording) -> some View {
        let note = notes[recording.filename]
        return HStack(spacing: TS.Spacing.sm) {
            // Tapping the row opens reprocess, like the old list did.
            Button { onReprocess(recording) } label: {
                HStack(spacing: TS.Spacing.sm) {
                    Image(systemName: note == nil ? "waveform" : "doc.text")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(note == nil ? Color.labelSecondary : Color.brandPrimary)
                        .frame(width: 30, height: 30)
                        .background {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(note == nil ? Color.surfaceSecondary : Color.accentBgPrimary)
                        }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayTitle(recording, note: note))
                            .font(TS.Font.footnoteMedium)
                            .foregroundStyle(Color.labelPrimary)
                            .lineLimit(1)
                        Text(details(recording, note: note))
                            .font(TS.Font.caption)
                            .foregroundStyle(Color.labelTertiary)
                            // Narrow screens: wrap to a second line instead of truncating the details.
                            .lineLimit(sizeClass == .compact ? 2 : 1)
                            .fixedSize(horizontal: false, vertical: sizeClass == .compact)
                    }
                    .help(recording.filename)

                    Spacer(minLength: TS.Spacing.sm)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button { onReprocess(recording) } label: {
                if sizeClass == .compact {
                    // Narrow screens: icon only, so the title keeps its room.
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.brandPrimary)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.accentBgPrimary))
                        // 44x44 pt touch target that reaches into the free space on the left
                        // (row spacing, same action), so the text column keeps its width.
                        .touchTarget(leading: 12, trailing: 0, vertical: 6)
                } else {
                    pill("Opnieuw verwerken", icon: "arrow.clockwise", tint: Color.brandPrimary, fill: Color.accentBgPrimary)
                }
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Opnieuw verwerken")

            Menu {
                Button { onReprocess(recording) } label: {
                    Label("Opnieuw verwerken", systemImage: "arrow.clockwise")
                }
                #if os(macOS)
                Button { reveal(recording) } label: {
                    Label("Toon in Finder", systemImage: "folder")
                }
                #endif
                Divider()
                Button(role: .destructive) { recordingToDelete = recording } label: {
                    Label("Verwijderen", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.labelSecondary)
                    .frame(width: 26, height: 26)
                    // Narrow screens (touch): 44x44 pt touch target that reaches into the gap
                    // before it and the row padding after it, without taking layout width.
                    .touchTarget(leading: 8, trailing: 10, vertical: 9, enabled: sizeClass == .compact)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Meer acties")
        }
        .padding(.horizontal, TS.Spacing.sm)
        .padding(.vertical, TS.Spacing.sm)
        .contentShape(Rectangle())
        .contextMenu {
            Button { onReprocess(recording) } label: {
                Label("Opnieuw verwerken", systemImage: "arrow.clockwise")
            }
            #if os(macOS)
            Button { reveal(recording) } label: {
                Label("Toon in Finder", systemImage: "folder")
            }
            #endif
            Divider()
            Button(role: .destructive) { recordingToDelete = recording } label: {
                Label("Verwijderen", systemImage: "trash")
            }
        }
    }

    private func pill(_ title: LocalizedStringKey, icon: String, tint: Color, fill: Color) -> some View {
        Label(title, systemImage: icon)
            .font(TS.Font.captionMedium)
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(fill))
            .contentShape(Capsule())
    }

    // MARK: Data

    private struct MonthSection { let title: String; let items: [SavedRecording] }

    private var sections: [MonthSection] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        let matches = recordingVM.savedRecordings.filter { recording in
            needle.isEmpty
                || recording.filename.lowercased().contains(needle)
                || displayTitle(recording, note: notes[recording.filename]).lowercased().contains(needle)
        }
        let calendar = Calendar.current
        var result: [MonthSection] = []
        for recording in matches {
            let title = Self.monthTitle(recording.date, calendar: calendar)
            if result.last?.title == title {
                result[result.count - 1] = MonthSection(title: title, items: result[result.count - 1].items + [recording])
            } else {
                result.append(MonthSection(title: title, items: [recording]))
            }
        }
        return result
    }

    private func loadNotes() {
        var byName: [String: TranscriptRecord] = [:]
        for record in LocalTranscriptStore.shared.allRecords() where byName[record.filename] == nil {
            byName[record.filename] = record
        }
        var result: [String: TranscriptRecord] = [:]
        for recording in recordingVM.savedRecordings {
            // A source file belongs to the note of its combined file, the same rule the launch cleanup uses.
            let combined = AudioRecorder.combinedRecordingName(for: recording.filename)
            if let note = byName[recording.filename] ?? combined.flatMap({ byName[$0] }) {
                result[recording.filename] = note
            }
        }
        notes = result
    }

    #if os(macOS)
    private func reveal(_ recording: SavedRecording) {
        let url = AudioRecorder.recordingsDirectoryURL().appendingPathComponent(recording.filename)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    #endif

    // MARK: Formatting

    /// The note title when the file was processed; otherwise a readable name from the file name.
    private func displayTitle(_ recording: SavedRecording, note: TranscriptRecord?) -> String {
        if let title = note?.title.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return title }
        return Self.readableName(recording.filename)
    }

    private func details(_ recording: SavedRecording, note: TranscriptRecord?) -> String {
        var parts = [Self.rowDate.string(from: recording.date)]
        if let seconds = note?.durationSeconds, seconds >= 1 { parts.append(Self.duration(seconds)) }
        parts.append(recording.formattedSize)
        // Non-breaking spaces keep the phrase on one line when the details wrap.
        if note == nil { parts.append(String(localized: "nog geen notulen").replacingOccurrences(of: " ", with: "\u{00A0}")) }
        return parts.joined(separator: "  ·  ")
    }

    static func readableName(_ filename: String) -> String {
        let base = (filename as NSString).deletingPathExtension
        if base.hasPrefix("import_") {
            // import_<timestamp>_<original name>
            let parts = base.split(separator: "_", maxSplits: 2)
            if parts.count == 3 { return String(parts[2]) }
        }
        if base.hasPrefix("combined_") { return String(localized: "Opname (microfoon en systeemgeluid)") }
        if base.hasPrefix("system_audio_") { return String(localized: "Opname (alleen systeemgeluid)") }
        if base.hasPrefix("recording_") { return String(localized: "Opname (alleen microfoon)") }
        return base
    }

    static func duration(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 1 { return String(localized: "\(Int(seconds)) sec") }
        if minutes < 60 { return String(localized: "\(minutes) min") }
        return String(localized: "\(minutes / 60) u \(minutes % 60) min")
    }

    private static func monthTitle(_ date: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, equalTo: Date(), toGranularity: .month) { return String(localized: "Deze maand") }
        return monthFormatter.string(from: date)
    }

    /// Dates follow the app's UI language (Dutch or English), not the system region.
    private static let uiLocale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "nl")

    private static let monthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Self.uiLocale
        formatter.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        return formatter
    }()

    private static let rowDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Self.uiLocale
        formatter.setLocalizedDateFormatFromTemplate("EEEdMMMHHmm")
        return formatter
    }()

    private func emptyState(_ text: LocalizedStringKey, icon: String) -> some View {
        VStack(spacing: TS.Spacing.sm) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(Color.labelTertiary)
            Text(text)
                .font(TS.Font.footnote)
                .foregroundStyle(Color.labelSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, TS.Spacing.xl)
    }
}

private extension View {
    /// Widens the tappable area by the given insets without changing the layout size.
    func touchTarget(leading: CGFloat, trailing: CGFloat, vertical: CGFloat, enabled: Bool = true) -> some View {
        let l = enabled ? leading : 0, t = enabled ? trailing : 0, v = enabled ? vertical : 0
        return self
            .padding(EdgeInsets(top: v, leading: l, bottom: v, trailing: t))
            .contentShape(Rectangle())
            .padding(EdgeInsets(top: -v, leading: -l, bottom: -v, trailing: -t))
    }
}
