// TranscriptsView+Selection.swift
// ThoughtVault
//
// Entry points into multi-select on the Notulen list: context menu items on a card
// (right-click on macOS, long press on iOS) and, on macOS, the hint row that says how
// many notes are chosen and what merging still needs (iOS has its selection bar).

import SwiftUI

extension TranscriptsView {
    /// Context menu items that start the selection or merge it.
    @ViewBuilder
    func selectionMenuItems(for transcript: Transcript) -> some View {
        if isSelecting, selectedIds.count >= 2 {
            Button {
                AppLog.clickPath.info("Samenvoegen vanuit contextmenu: \(selectedIds.count) notulen")
                showMergeSheet = true
            } label: {
                Label("Samenvoegen (\(selectedIds.count))", systemImage: "doc.on.doc")
            }
            .disabled(recordingVM.isMerging)
        } else {
            Button { beginSelection(with: transcript) } label: {
                Label("Samenvoegen met…", systemImage: "doc.on.doc")
            }
            .disabled(recordingVM.isMerging)
        }
        if !isSelecting {
            Button { beginSelection(with: transcript) } label: {
                Label("Selecteren", systemImage: "checkmark.circle")
            }
        } else if selectedIds.contains(transcript.id) {
            Button { toggleSelection(transcript) } label: {
                Label("Uitvinken", systemImage: "circle")
            }
        } else {
            Button { toggleSelection(transcript) } label: {
                Label("Aanvinken", systemImage: "checkmark.circle")
            }
        }
    }

    /// Turns on selection mode with this card already checked.
    func beginSelection(with transcript: Transcript) {
        AppLog.clickPath.info("Selectie gestart vanuit contextmenu")
        withAnimation(TS.Animation.smooth) {
            isSelecting = true
            selectedIds.insert(transcript.id)
        }
    }

    func toggleSelection(_ transcript: Transcript) {
        if selectedIds.contains(transcript.id) {
            selectedIds.remove(transcript.id)
        } else {
            selectedIds.insert(transcript.id)
        }
    }

#if DEBUG
    /// Screenshot hook: `-TVDebugSelect <n>` opens selection mode with the first n notes checked.
    func applyDebugSelection() {
        let count = UserDefaults.standard.integer(forKey: "TVDebugSelect")
        guard count > 0, !isSelecting, !transcripts.isEmpty else { return }
        isSelecting = true
        selectedIds = Set(transcripts.prefix(count).map(\.id))
    }
#endif

#if os(macOS)
    /// Shown above the list while selecting: the count and what merging still needs.
    func selectionHintRow(isCompact: Bool) -> some View {
        HStack(spacing: TS.Spacing.xs) {
            Image(systemName: "checkmark.circle")
                .foregroundStyle(Color.brandSecondary)
            switch selectedIds.count {
            case 0: Text("Kies minstens twee notulen om samen te voegen.")
            case 1: Text("1 gekozen. Kies nog minstens één notule om samen te voegen.")
            default: Text("\(selectedIds.count) gekozen.")
            }
        }
        .font(TS.Font.footnote)
        .foregroundStyle(Color.labelSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, isCompact ? TS.Spacing.md : TS.Spacing.lg)
        // Belongs to the list below, not the filters above: more air above than below.
        .padding(.top, TS.Spacing.sm)
    }
#endif
}
