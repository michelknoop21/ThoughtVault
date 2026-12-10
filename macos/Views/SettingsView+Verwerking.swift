// SettingsView+Verwerking.swift
// ThoughtVault
//
// Verwerking page of the Settings NorthStar: header, Snelle setup, the
// Transcriptie card and the Notulen card. Every control writes the existing
// settings (localTranscriber, whisperModel, notulenProvider,
// per-provider configuration); nothing here has a state of its own.

#if os(macOS)
import SwiftUI

extension SettingsView {

    func verwerkingPage(_ layout: SettingsLayout) -> some View {
        let specs = SystemSpecs.cached
        let advice = ProcessingAdvisor.cachedTranscription
        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                verwerkingHeader
                processingOverview
                if showProcessingModels || Self.debugScrollBottom {
                    HStack(alignment: .top, spacing: layout.gap) {
                        VStack(alignment: .leading, spacing: 18) {
                            transcriptionCard(advice)
                            notuleCard
                            SettingsCard(icon: "eurosign.circle", title: "Gebruik deze maand") { UsageMonthRows() }
                            if !layout.twoColumn { verwerkingSide(specs, advice) }
                        }
                        .frame(maxWidth: 960, alignment: .leading)
                        if layout.twoColumn {
                            verwerkingSide(specs, advice).frame(width: layout.rightWidth)
                        }
                    }
                }
            }
            .padding(.leading, layout.leading)
            .padding(.trailing, layout.trailing)
            .padding(.vertical, 24)
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(Self.debugScrollBottom ? .bottom : .top)
    }

    /// Screenshot hook (debug builds only): `-TVDebugBottom YES`.
    private static var debugScrollBottom: Bool {
        #if DEBUG
        return UserDefaults.standard.string(forKey: "TVDebugBottom") == "YES"
        #else
        return false
        #endif
    }

    private var verwerkingHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Uitschrijven en notulen")
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(HomeColor.text)
                .accessibilityAddTraits(.isHeader)
            Text("Stel in hoe ThoughtVault gesprekken transcribeert en notulen genereert.")
                .font(.system(size: 15))
                .foregroundStyle(HomeColor.text2)
        }
        .padding(.bottom, 10)
    }

    // MARK: Card header

    private func cardHeader(icon: String, title: String, subtitle: String, helpShown: Binding<Bool>, help: String) -> some View {
        HStack(alignment: .center, spacing: 16) {
            StudioIconTile(systemName: icon, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 18, weight: .semibold)).foregroundStyle(HomeColor.text)
                Text(subtitle).font(.system(size: 14)).foregroundStyle(HomeColor.text2)
            }
            Spacer()
            Button { helpShown.wrappedValue.toggle() } label: {
                HStack(spacing: 6) {
                    Text("Hoe werkt dit?")
                    Image(systemName: "info.circle")
                }
                .font(.system(size: 13.5)).foregroundStyle(HomeColor.lavender)
            }
            .buttonStyle(.plain)
            .popover(isPresented: helpShown, arrowEdge: .bottom) {
                Text(help)
                    .font(.system(size: 13))
                    .frame(width: 300, alignment: .leading)
                    .padding(16)
            }
        }
    }

    // MARK: Transcriptie

    private func transcriptionCard(_ advice: ProcessingAdvisor.TranscriptionAdvice) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            cardHeader(icon: "mic", title: "Transcriptie", subtitle: "Zet audio om naar tekst.",
                       helpShown: $showTranscriptionHelp,
                       help: "Lokaal zet WhisperKit, Parakeet of Apple Spraakherkenning de opname op je Mac om naar tekst en verlaat de audio je apparaat niet.")

            localModelRows(advice)

        }
        .studioCard()
    }

    @ViewBuilder
    private func localModelRows(_ advice: ProcessingAdvisor.TranscriptionAdvice) -> some View {
        let whisper = localTranscriber == LocalTranscriberEngine.whisperKit.rawValue
        let automatic = whisper && whisperModel == advice.variant && !showManualModel

        HStack(alignment: .top, spacing: 16) {
            Text("Engine").font(.system(size: 14)).foregroundStyle(HomeColor.text2).frame(width: 96, alignment: .leading)
            Picker("Engine", selection: $localTranscriber) {
                ForEach(LocalTranscriberEngine.allCases) { engine in
                    Text(engine.displayName).tag(engine.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 480)
        }

        if whisper {
            HStack(alignment: .top, spacing: 16) {
                Text("Model").font(.system(size: 14)).foregroundStyle(HomeColor.text2).frame(width: 96, alignment: .leading)
                VStack(alignment: .leading, spacing: 14) {
                    modelOption(selected: automatic,
                                title: "Automatisch (aanbevolen)", badge: "Aanbevolen",
                                subtitle: "\(ProcessingAdvisor.displayName(advice.variant)), beste keuze voor jouw Mac") {
                        showManualModel = false
                        whisperModel = advice.variant
                    }
                    modelOption(selected: !automatic, title: "Zelf kiezen", badge: nil,
                                subtitle: "Kies handmatig een model") {
                        showManualModel = true
                    }
                    if !automatic { manualModelPicker }
                }
            }
        } else if localTranscriber == LocalTranscriberEngine.parakeet.rawValue {
            HStack(alignment: .top, spacing: 16) {
                Text("Model").font(.system(size: 14)).foregroundStyle(HomeColor.text2).frame(width: 96, alignment: .leading).padding(.top, 10)
                ParakeetModelRows().frame(maxWidth: 560, alignment: .leading)
            }
        } else if localTranscriber == LocalTranscriberEngine.cloudAPI.rawValue {
            CloudSTTConfig { hostedKeyRevision += 1 }
        } else {
            Text("Apple Spraakherkenning werkt direct, zonder download.")
                .font(.system(size: 13)).foregroundStyle(HomeColor.text3)
        }

        HStack(alignment: .top, spacing: 16) {
            Text("Sprekers").font(.system(size: 14)).foregroundStyle(HomeColor.text2).frame(width: 96, alignment: .leading).padding(.top, 6)
            SpeakerModelRow().frame(maxWidth: 560, alignment: .leading)
        }
    }

    // MARK: Notulen

    private var notuleCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            cardHeader(icon: "doc.text", title: "Notulen", subtitle: "Maak gestructureerde notulen van het transcript.",
                       helpShown: $showNotuleHelp,
                       help: "Het transcript gaat naar de aanbieder die je kiest en die schrijft de notulen. Ollama, LM Studio en Apple Intelligence draaien lokaal. OpenRouter, ChatGPT, Claude, Ollama Cloud en een OpenAI-compatibele aanbieder gebruiken je eigen API-sleutel en account.")

            // Seven tiles do not fit one row; the grid wraps them.
            providerTiles(minimum: 150, reduceMotion: reduceMotion)
            providerPanel
            NotuleFallbackPicker()
            Text(localNotuleDescription).font(.system(size: 12.5)).foregroundStyle(HomeColor.text3)

            Divider().overlay(HomeColor.divider)
            NavigationLink { ProfilesView() } label: {
                HStack(spacing: 12) {
                    Image(systemName: "person.text.rectangle").foregroundStyle(HomeColor.lavender)
                    Text("Eigen profielen beheren").font(.system(size: 14)).foregroundStyle(HomeColor.text)
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(HomeColor.text3)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .studioCard()
        // Screenshot hook, as on iOS: `-TVDebugOpen profiles` (debug builds only).
        .navigationDestination(isPresented: .constant(IOSDebug.open == "profiles")) { ProfilesView() }
    }
}
#endif
