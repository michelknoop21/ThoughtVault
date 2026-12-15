#if os(macOS)
import SwiftUI

enum VoysHost {
    static let origin = "chrome-extension://ndkolbjpmoclmgfgjkackppbjighiabf/"
    // Replace with assigned store IDs after registration. Never link to the development key.
    static let stores: [String: String] = [:]
    static func allowed(_ origin: String) -> Bool {
        stores.isEmpty ? origin == Self.origin : stores.values.contains { origin == "chrome-extension://\($0)/" }
    }
    static let directory = AppEnvironment.supportDirectory.appending(path: "ThoughtVault")
    static func url(_ browser: String) -> URL { directory.appending(path: "voys-\(browser)") }

    static func valid(_ state: String) -> Bool {
        let fields = state.split(separator: ":", omittingEmptySubsequences: false)
        return state == "idle" || (fields.count == 2 && ["hold", "active"].contains(fields[0])
            && UUID(uuidString: String(fields[1])) != nil)
    }

    // Chromium native messaging, in the same sandbox as the main app.
    static func run(input: FileHandle = .standardInput, defaults: UserDefaults = .standard) throws {
        func read(_ size: Int) throws -> Data {
            var data = Data()
            while data.count < size {
                guard let part = try input.read(upToCount: size - data.count) else { throw CocoaError(.fileReadCorruptFile) }
                data.append(part)
            }
            return data
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        while true {
            guard let first = try input.read(upToCount: 1), !first.isEmpty else { return }
            let size = try (first + read(3)).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            guard (1...64).contains(size) else { return }
            let message = try JSONDecoder().decode(String.self, from: read(Int(size)))
            let fields = message.split(separator: ":", maxSplits: 1)
            guard fields.count == 2, ["chrome", "edge"].contains(fields[0]), valid(String(fields[1])) else { return }
            guard defaults.bool(forKey: "voysEnabled") else { continue }
            try Data(fields[1].utf8).write(to: url(String(fields[0])), options: .atomic)
        }
    }

    static func current(_ browser: String) -> String? {
        let file = url(browser)
        guard let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              (-2.5...0).contains(date.timeIntervalSinceNow),
              let state = try? String(contentsOf: file, encoding: .utf8), valid(state) else { return nil }
        return state
    }
}

@MainActor @Observable
final class VoysDetector {
    static let shared = VoysDetector()
    var connected: [String] = []
    private var ignored: String?
    private var panel: NSPanel?
    private var autoPaused = false
    private(set) var current: String?
    private weak var vm: RecordingViewModel?
    private var monitor: Task<Void, Never>?

    func configure(_ model: RecordingViewModel? = nil) {
        if let model { vm = model }
        monitor?.cancel()
        if UserDefaults.standard.bool(forKey: "voysEnabled") {
            monitor = Task {
                while !Task.isCancelled {
                    update()
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
        } else {
            update(enabled: false)
        }
    }

    private func update(enabled: Bool = true) {
        guard let vm else { return }
        let statuses = enabled ? ["chrome", "edge"].compactMap { browser in
            VoysHost.current(browser).map { (browser, $0) }
        } : []
        let browsers = statuses.map { $0.0 }
        if connected != browsers { connected = browsers }
        let calls = statuses.map { $0.1 }.filter { $0 != "idle" }
        let call = calls.count == 1 ? calls[0] : ""
        let id = call.split(separator: ":").last.map(String.init)
        current = call.hasPrefix("active:") ? id : nil
        if current == nil || vm.recordingState != .idle || panel?.identifier?.rawValue != id {
            dismiss()
        }
        if let owned = vm.voysID {
            guard vm.recordingState.isRecording else { return }
            if owned != id {
                vm.pauseRecording(byUser: false)
                Task { if vm.voysID == owned && vm.recordingState.isRecording { await vm.stopAndUpload() } }
            } else if current == nil && vm.recordingState == .recording {
                vm.pauseRecording(byUser: false)
                autoPaused = true
            } else if current != nil && autoPaused {
                vm.resumeRecording(byUser: false)
                autoPaused = false
            }
            return
        }
        guard let id = current, ignored != id, panel == nil, vm.recordingState == .idle else { return }
        let prompt = NSPanel(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        prompt.identifier = .init(id)
        prompt.level = .floating
        prompt.title = String(localized: "Telefoongesprek gedetecteerd")
        prompt.contentView = NSHostingView(rootView: VStack(spacing: TS.Spacing.md) {
            Text("Wil je dit gesprek opnemen en laten uitwerken?")
            HStack {
                Button("Negeren") { self.ignored = id; self.dismiss() }
                Button("Opnemen") { self.accept(id) }.buttonStyle(.borderedProminent)
            }
        }.padding().fixedSize())
        prompt.setContentSize(prompt.contentView!.fittingSize)
        prompt.center()
        panel = prompt
        prompt.orderFrontRegardless()
    }

    private func dismiss() {
        panel?.orderOut(nil)
        panel = nil
    }

    private func accept(_ id: String) {
        ignored = id
        dismiss()
        Task {
            guard UserDefaults.standard.bool(forKey: "voysEnabled") else { return }
            update()
            guard current == id, let vm, vm.recordingState == .idle, !vm.updateInstalling,
                  let profile = vm.availableProfiles.first(where: { $0.id == "klantgesprek" }) else { return }
            vm.voysPrevious = (vm.selectedMode, vm.selectedProfile)
            vm.selectedMode = .combined
            vm.selectedProfile = profile
            autoPaused = false
            vm.voysID = id
            await vm.startRecording()
            update(enabled: UserDefaults.standard.bool(forKey: "voysEnabled"))
        }
    }
}

struct VoysSettings: View {
    @AppStorage("voysEnabled") private var enabled = false
    var body: some View {
        Toggle("Telefoongesprekken automatisch herkennen", isOn: $enabled)
            .onChange(of: enabled) { _, _ in VoysDetector.shared.configure() }
        if enabled {
            Text("ThoughtVault kan herkennen wanneer je via Voys belt en je vragen of je het gesprek wilt opnemen.")
            ForEach(["Chrome", "Edge"], id: \.self) { name in
                let chrome = name == "Chrome"
                if NSWorkspace.shared.urlForApplication(withBundleIdentifier: chrome ? "com.google.Chrome" : "com.microsoft.edgemac") != nil {
                    if VoysDetector.shared.connected.contains(name.lowercased()) {
                        Text("\(name) verbonden")
                    } else if let id = VoysHost.stores[name],
                              let url = URL(string: (chrome ? "https://chromewebstore.google.com/detail/" : "https://microsoftedge.microsoft.com/addons/detail/") + id) {
                        Button("Installeren in \(name)") {
                            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: chrome ? "com.google.Chrome" : "com.microsoft.edgemac") {
                                NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                            }
                        }
                    } else {
                        Text("\(name) • Extensie nog niet beschikbaar in de winkel")
                    }
                }
            }
            Text("Open Voys Webphone en houd het gespreksscherm open. Bij verbindingsverlies stopt de opname.")
                .font(TS.Font.caption)
                .task { await PermissionManager.shared.checkAllPermissions() }
        }
    }
}
#endif
