import FinchEngine
import SwiftUI

struct SpeechSettingsPage: View {
    @Bindable var app: Workspace
    @State private var installRequest: Asset?
    @State private var confirming = false
    private enum Asset { case apple, speakers, parakeet }

    private var localeOptions: [String] {
        let locales = Set(app.localeList + [app.preferences.locale])
        return locales.sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
    }

    private func name(_ code: String) -> String { Locale.current.localizedString(forIdentifier: code) ?? code }

    var body: some View {
        Section("Live captions") {
            Toggle("Use available Apple Speech assets", isOn: $app.preferences.liveCaptions)
            Picker("Language", selection: $app.preferences.locale) {
                ForEach(localeOptions, id: \.self) { Text(name($0)).tag($0) }
            }.disabled(app.installing != nil)
            switch app.speechStatus {
            case .available:
                HStack {
                    Text("Speech is available for this language.")
                    Spacer()
                    Button("Enable…") { request(.apple) }.disabled(app.demo || app.installing != nil)
                }
            case .installed: Label("Ready on this Mac", systemImage: "checkmark.circle")
            case .downloading: Text("macOS is preparing speech assets.")
            case .unsupported: Hint("This language is unavailable for on-device speech.")
            case nil: Hint("Checking language support…")
            }
            Hint("Already enabled languages work offline. Enabling another language may download speech assets from Apple.")
            VStack(alignment: .leading) {
                Text("Names and terms").font(.headline)
                EditorBox(text: $app.preferences.phrases, hint: "One phrase per line", height: 75)
            }
        }
        Section("Optional offline processing") {
            Hint("You can record, import transcripts and use an audio API without downloading any of these models.")
            modelRow(.speakers, title: "Speaker separation", help: "Distinguish voices in call audio or a room after recording.",
                     value: $app.preferences.speakerSeparation)
            modelRow(.parakeet, title: "Parakeet multilingual", help: "Use 25-language transcription for recordings and imports instead of Apple Speech.",
                     value: $app.preferences.parakeet)
            Toggle("Reduce duplicate words from speaker echo", isOn: $app.preferences.removeEcho)
            if let installing = app.installing {
                HStack {
                    if VoiceModel(rawValue: installing) != nil { ProgressView(value: app.installProgress) }
                    else { ProgressView().controlSize(.small) }
                    Button("Cancel") { app.installJob?.cancel() }
                }
            }
            Button("Check installed assets") { Task { await app.refreshModels() } }
        }
        .confirmationDialog("Download optional speech assets?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Download") {
                switch installRequest {
                case .apple: app.install(nil)
                case .speakers: app.install(.speakers)
                case .parakeet: app.install(.parakeet)
                case nil: break
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(installRequest == .apple ? "macOS will enable this language and download any missing data from Apple."
                 : "Voxwing will download the selected Core ML files from Hugging Face and verify them on this Mac. You can turn the feature on afterward.")
        }
    }

    @ViewBuilder private func modelRow(_ model: VoiceModel, title: String, help: String, value: Binding<Bool>) -> some View {
        let present = app.installed.contains(model)
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title).fontWeight(.medium)
                Spacer()
                if present {
                    Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch).accessibilityLabel(title)
                } else {
                    Button("Download…") { request(model == .speakers ? .speakers : .parakeet) }
                        .disabled(app.demo || app.installing != nil)
                }
            }
            Hint(help)
            HStack {
                Text(ByteCountFormatter.string(fromByteCount: model.downloadBytes, countStyle: .file) + " · CC BY 4.0")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if present {
                    Button("Remove…") { app.confirmation = .model(model) }.buttonStyle(.link)
                        .disabled(app.demo || app.installing != nil || !app.busy.isEmpty)
                }
            }
        }
    }

    private func request(_ asset: Asset) {
        installRequest = asset
        confirming = true
    }
}
