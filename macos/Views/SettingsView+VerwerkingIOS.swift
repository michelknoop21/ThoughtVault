// SettingsView+VerwerkingIOS.swift
// ThoughtVault
//
// iOS Verwerking page: the cards of the macOS page (Snelle setup, Transcriptie,
// Notulen) in one column, with the same building blocks. Adds the Whisper
// model download, which on macOS lives in the side column.

#if os(iOS)
import SwiftUI

extension SettingsView {

    var verwerkingIOSPage: some View {
        let advice = ProcessingAdvisor.cachedTranscription
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    IOSScreenTitle(title: String(localized: "Uitschrijven en notulen"))
                    processingOverview
                    if showProcessingModels || IOSDebug.open == "verwerking-transcriptie" || IOSDebug.open == "verwerking-notulen" {
                        iosTranscriptionCard(advice)
                        iosNotuleCard.id("notuleCard")
                        iosUsageCard
                    }
                }
                .padding(.horizontal, IOSMetric.gutter)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
            .onAppear {
                // Screenshot hooks (debug builds only, see IOSDebug).
                switch IOSDebug.open {
                case "verwerking-transcriptie": proxy.scrollTo("transcriptionModel", anchor: .top)
                case "verwerking-notulen": proxy.scrollTo("notuleCard", anchor: .top)
                default: break
                }
            }
        }
        .iosScreen()
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: Card header

    private func iosCardHeader(icon: String, title: String, subtitle: String, helpShown: Binding<Bool>, help: String) -> some View {
        HStack(alignment: .center, spacing: 14) {
            StudioIconTile(systemName: icon, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(HomeColor.text)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.system(size: 13.5)).foregroundStyle(HomeColor.text2)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button { helpShown.wrappedValue.toggle() } label: {
                Image(systemName: "info.circle").font(.system(size: 18)).foregroundStyle(HomeColor.lavender)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(StudioScalePressStyle(scale: 0.97))
            .accessibilityLabel("Hoe werkt dit?")
            .popover(isPresented: helpShown, arrowEdge: .top) {
                Text(help)
                    .font(.system(size: 14))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 260, alignment: .leading)
                    .padding(16)
                    .presentationCompactAdaptation(.popover)
            }
        }
    }

    private func iosLabel(_ text: String) -> some View {
        Text(text).font(.system(size: 13.5, weight: .medium)).foregroundStyle(HomeColor.text2)
    }

    // MARK: Transcriptie

    private func iosTranscriptionCard(_ advice: ProcessingAdvisor.TranscriptionAdvice) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            iosCardHeader(icon: "mic", title: String(localized: "Transcriptie"), subtitle: String(localized: "Zet audio om naar tekst."),
                          helpShown: $showTranscriptionHelp,
                          help: String(localized: "Lokaal zet WhisperKit, Parakeet of Apple Spraakherkenning de opname op dit toestel om naar tekst en verlaat de audio je apparaat niet."))

            Divider().overlay(HomeColor.divider)

            iosLocalModelRows(advice).transition(.opacity)
        }
        .studioCard(padding: 16)
    }

    @ViewBuilder
    private func iosLocalModelRows(_ advice: ProcessingAdvisor.TranscriptionAdvice) -> some View {
        let whisper = localTranscriber == LocalTranscriberEngine.whisperKit.rawValue
        let automatic = whisper && whisperModel == advice.variant && !showManualModel

        VStack(alignment: .leading, spacing: 4) {
            iosLabel(String(localized: "Engine"))
                .padding(.top, 8)
                .id("transcriptionModel")
            ForEach(LocalTranscriberEngine.allCases) { engine in
                modelOption(selected: localTranscriber == engine.rawValue, title: engine.displayName, badge: nil,
                            subtitle: engine.iosSubtitle) {
                    withAnimation(.easeOut(duration: 0.2)) { localTranscriber = engine.rawValue }
                }
            }
        }

        Divider().overlay(HomeColor.divider)

        VStack(alignment: .leading, spacing: 4) {
            iosLabel(String(localized: "Model"))
            switch LocalTranscriberEngine(rawValue: localTranscriber) ?? .whisperKit {
            case .whisperKit:
                modelOption(selected: automatic, title: String(localized: "Automatisch (aanbevolen)"), badge: String(localized: "Aanbevolen"),
                            subtitle: String(localized: "\(ProcessingAdvisor.displayName(advice.variant)), beste keuze voor dit toestel")) {
                    showManualModel = false
                    whisperModel = advice.variant
                }
                modelOption(selected: !automatic, title: String(localized: "Zelf kiezen"), badge: nil,
                            subtitle: String(localized: "Kies handmatig een model")) {
                    withAnimation(.easeOut(duration: 0.2)) { showManualModel = true }
                }
                if !automatic { manualModelPicker.padding(.vertical, 6).transition(.opacity) }
                WhisperDownloadRow(variant: whisperModel)
                    .padding(.top, 8)
            case .parakeet:
                ParakeetModelRows()
            case .appleSpeech:
                Text("Apple Spraakherkenning werkt direct, zonder download.")
                    .font(.system(size: 13)).foregroundStyle(HomeColor.text3)
            case .cloudAPI:
                CloudSTTConfig { hostedKeyRevision += 1 }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: localTranscriber)

        Divider().overlay(HomeColor.divider)

        VStack(alignment: .leading, spacing: 4) {
            iosLabel(String(localized: "Sprekers"))
            SpeakerModelRow()
        }
    }

    // MARK: Gebruik

    private var iosUsageCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                StudioIconTile(systemName: "eurosign.circle", size: 40)
                Text("Gebruik deze maand").font(.system(size: 17, weight: .semibold)).foregroundStyle(HomeColor.text)
                    .accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
            }
            UsageMonthRows()
        }
        .studioCard(padding: 16)
    }

    // MARK: Notulen

    private var iosNotuleCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            iosCardHeader(icon: "doc.text", title: String(localized: "Notulen"),
                          subtitle: String(localized: "Maak gestructureerde notulen van het transcript."),
                          helpShown: $showNotuleHelp,
                          help: String(localized: "Het transcript gaat naar de aanbieder die je kiest en die schrijft de notulen. Ollama, LM Studio en Apple Intelligence draaien lokaal. OpenRouter, ChatGPT, Claude, Ollama Cloud en een OpenAI-compatibele aanbieder gebruiken je eigen API-sleutel en account."))

            providerTiles(minimum: 118, reduceMotion: reduceMotion)
            providerPanel
            NotuleFallbackPicker()
            Text(localNotuleDescription).font(.system(size: 12.5)).foregroundStyle(HomeColor.text3)
                .fixedSize(horizontal: false, vertical: true)

            Divider().overlay(HomeColor.divider)
            NavigationLink { ProfilesView() } label: {
                HStack(spacing: 12) {
                    Image(systemName: "person.text.rectangle").foregroundStyle(HomeColor.lavender)
                    Text("Eigen profielen beheren").font(.system(size: 14)).foregroundStyle(HomeColor.text)
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(HomeColor.text3)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(StudioScalePressStyle(scale: 0.97))
        }
        .studioCard(padding: 16)
    }
}

private extension LocalTranscriberEngine {
    var iosSubtitle: String {
        switch self {
        case .whisperKit:  String(localized: "Whisper-model, eenmalig downloaden")
        case .parakeet:    String(localized: "Parakeet-model, eenmalig downloaden")
        case .appleSpeech: String(localized: "Werkt direct, zonder download")
        case .cloudAPI:    String(localized: "Audio gaat naar je eigen cloud-aanbieder")
        }
    }
}

/// The selected Whisper model on this device: download with progress and
/// Stop, remove, or retry after a failure.
private struct WhisperDownloadRow: View {
    let variant: String
    @State private var confirmRemove = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let store = WhisperModelStore.shared

    private enum Phase: Equatable { case missing, downloading, installed, failed }

    private var phase: Phase {
        _ = store.revision   // re-read disk state after a download or removal
        if store.downloading == variant { return .downloading }
        if WhisperModelStore.isInstalled(variant) { return .installed }
        if store.failure?.variant == variant { return .failed }
        return .missing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "internaldrive").foregroundStyle(HomeColor.text3).frame(width: 20).padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: ProcessingAdvisor.displayName(variant))
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(HomeColor.text)
                    status.font(.system(size: 13)).foregroundStyle(HomeColor.text3)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            action
                .padding(.leading, 32)
                .transition(.opacity)
                .id(phase)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: phase)
        .confirmationDialog("Model verwijderen?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Verwijderen", role: .destructive) { store.remove(variant) }
            Button("Annuleren", role: .cancel) {}
        } message: {
            Text("Het model wordt van dit toestel verwijderd. Je kunt het later opnieuw downloaden.")
        }
    }

    private var status: Text {
        switch phase {
        case .installed:
            let size = WhisperModelStore.installedSize(variant).map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
            return Text("Gedownload, \(size)")
        case .downloading: return Text("Wordt gedownload")
        case .missing, .failed: return Text("Nog niet gedownload. Nodig om op dit toestel te transcriberen.")
        }
    }

    @ViewBuilder private var action: some View {
        switch phase {
        case .missing:
            Button { store.download(variant) } label: { Label("Download", systemImage: "arrow.down.to.line") }
                .buttonStyle(StudioQuietButtonStyle(height: 44))
                .disabled(store.downloading != nil || variant.isEmpty)
        case .downloading:
            HStack(spacing: 10) {
                ProgressView(value: store.progress)
                    .tint(HomeColor.violet)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: store.progress)
                    .accessibilityLabel("Downloaden")
                Text("\(Int(store.progress * 100))%")
                    .font(.system(size: 12.5).monospacedDigit()).foregroundStyle(HomeColor.text2)
                    .fixedSize()
                Button("Stop") { store.cancel() }
                    .buttonStyle(StudioQuietButtonStyle(height: 44))
            }
        case .installed:
            Button("Verwijder") { confirmRemove = true }
                .buttonStyle(StudioQuietButtonStyle(height: 44))
        case .failed:
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text("Downloaden lukte niet: \(store.failure?.message ?? "")")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.system(size: 12.5)).foregroundStyle(HomeColor.warning)
                .fixedSize(horizontal: false, vertical: true)
                Button("Opnieuw") { store.download(variant) }
                    .buttonStyle(StudioQuietButtonStyle(height: 44))
                    .disabled(store.downloading != nil)
            }
        }
    }
}
#endif
