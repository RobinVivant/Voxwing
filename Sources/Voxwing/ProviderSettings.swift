import AppKit
import FinchEngine
import SwiftUI

struct ProviderSettings: View {
    @Bindable var app: Workspace
    @State private var key = ""
    @State private var hasKey = false
    @State private var models: [ModelDescriptor] = []
    @State private var loading: Task<Void, Never>?
    @State private var description = ""
    @State private var onlyAudio = false
    @State private var showList = false
    @State private var speechCatalog = false
    @State private var confirmRemove = false
    @State private var filter = ""
    @State private var address = ""
    private var provider: Writer { app.preferences.writer }
    private var selected: ModelDescriptor? { models.first { $0.id == app.preferences.endpoint.model } }
    private var changed: Bool { provider.editableEndpoint && app.preferences.endpoint.baseURL != address.trimmed }

    var body: some View {
        Section {
            ProviderPicker(writer: $app.preferences.writer)
            Hint(explanation)
            if provider.editableEndpoint { addressRow }
            if provider == .codex { codexRow }
            if provider.supportsKey { keyRow }
            if [.openAI, .openRouter, .localCompatible, .compatible].contains(provider) {
                Picker("API format", selection: $app.preferences.endpoint.api) {
                    Text("Chat Completions").tag(ModelAPI.chatCompletions)
                    Text("Responses").tag(ModelAPI.responses)
                }
            }
            if provider.supportsAudio { modelRow }
            if provider.provider?.hasSpeechAPI == true { speechRow }
        }
        .onAppear { reset() }
        .onChange(of: provider) { _, _ in reset() }
        .onChange(of: app.preferences.endpoint.api) { _, _ in clearModels() }
        .onChange(of: app.preferences.endpoint.codexPath) { _, _ in clearModels() }
        .onDisappear { loading?.cancel(); key = "" }
        Section("Summaries") {
            Toggle("Create summaries automatically", isOn: $app.preferences.automaticallySummarize)
            Hint(provider.isLocal ? "New transcripts use the selected local option."
                 : "Automatic summaries use local excerpts. To use \(provider.title), confirm processing for one recording or click Summarize on a saved meeting.")
            if provider != .extracts {
                Picker("Default template", selection: $app.preferences.template) {
                    ForEach(NoteTemplate.allCases) { Text($0.rawValue).tag($0) }
                }
                if app.preferences.template == .custom {
                    EditorBox(text: $app.preferences.instructions, hint: "What should your recaps focus on?")
                }
                TextField("Output language", text: $app.preferences.language, prompt: Text("Same as meeting"))
            }
            if provider.supportsAudio && provider != .ollama {
                Picker("Audio per request", selection: $app.preferences.audioClipSeconds) {
                    ForEach([30, 60, 120, 180, 300], id: \.self) { value in
                        Text("\(value) seconds").tag(value)
                    }
                }
                Hint("Use shorter clips if the model has a smaller context or audio limit. Transcription may label voices separately in each clip.")
            }
        }
    }

    private var explanation: String {
        switch provider {
        case .extracts: "Keep original passages, questions and commitments. This works offline without an AI model."
        case .apple: ModelClient.appleAvailable
            ? "Use the built-in Apple Intelligence language model for text. Audio requires a transcript."
            : "Apple Intelligence is unavailable on this Mac. Check language and Apple Intelligence settings."
        case .codex: "Use a signed-in Codex CLI in an isolated session. Models that advertise audio can listen to recordings. Usage counts toward your ChatGPT limits."
        case .openAI: "Use your OpenAI API account. Choose Responses for Astra or Chat Completions for compatible audio models. API billing applies."
        case .openRouter: "Use your OpenRouter account. Voxwing requests providers that deny data collection. Availability and charges vary."
        case .ollama: "Connect to an existing Ollama server on this Mac. Voxwing lists installed local models and never pulls a model. Audio requires a recent server and a model that advertises audio."
        case .localCompatible: "Connect to an existing OpenAI-compatible server on this Mac. Use a loopback address and trust the server to run locally. No models are downloaded."
        case .compatible: "Use an HTTPS OpenAI-compatible API root, including its version path. This is a cloud provider even if the server is on your own network."
        }
    }

    private var addressRow: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                TextField("API root", text: $address, prompt: Text(provider.defaultSettings.baseURL.nonEmpty ?? "https://example.com/v1"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { saveEndpoint() }
                Button("Apply", action: saveEndpoint).disabled(!changed)
            }
            if changed { Hint("Apply the address to switch endpoints. Keys are stored separately per address.") }
        }
    }

    private var codexRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("Codex CLI")
                Text(app.preferences.endpoint.codexPath.nonEmpty ?? ModelClient.codexPath ?? "Not found")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if !app.preferences.endpoint.codexPath.isEmpty { Button("Reset") { app.preferences.endpoint.codexPath = "" } }
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = false
                panel.showsHiddenFiles = true
                panel.prompt = "Select Codex"
                if panel.runModal() == .OK, let url = panel.url, FileManager.default.isExecutableFile(atPath: url.path) {
                    app.preferences.endpoint.codexPath = url.path
                }
            }
        }
    }

    private var keyRow: some View {
        HStack {
            SecureField(hasKey ? "API key in Keychain" : (provider.editableEndpoint ? "API key (optional)" : "API key"), text: $key)
                .textFieldStyle(.roundedBorder).onSubmit { if !key.trimmed.isEmpty { saveKey(key) } }
            Button("Save") { saveKey(key) }.disabled(key.trimmed.isEmpty)
            if hasKey { Button("Remove…") { confirmRemove = true } }
        }
        .disabled(changed || app.demo || loading != nil)
        .confirmationDialog("Remove this endpoint’s API key from Keychain?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove key", role: .destructive) { saveKey("") }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var modelRow: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                TextField(app.preferences.endpoint.speech == nil ? "Model ID" : "Recap model", text: $app.preferences.endpoint.model,
                          prompt: Text("Enter a model ID"))
                    .textFieldStyle(.roundedBorder)
                if loading == nil {
                    Button(models.isEmpty || speechCatalog ? "Load models" : "Refresh") { load(speech: false) }
                        .disabled(changed || !key.isEmpty || app.demo && provider != .openRouter)
                } else {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { clearModels() }
                }
            }
            if !models.isEmpty && !speechCatalog {
                HStack {
                    Button("Choose from \(models.count) models…") { showList = true }.buttonStyle(.link)
                        .popover(isPresented: $showList) { modelList }
                    Spacer()
                    if let supports = selected?.supportsAudio {
                        Label(supports ? "Audio input" : "Text only", systemImage: supports ? "waveform" : "text.alignleft")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            if !speechCatalog, let message = description.nonEmpty { Hint(message) }
            else if provider != .codex && provider != .ollama {
                Hint("Manual IDs work even when a catalog omits audio capability. Choose a model that accepts the selected format and returns text.")
            }
        }
    }

    @ViewBuilder private var speechRow: some View {
        Toggle("Use a separate transcription model", isOn: Binding(get: {
            app.preferences.endpoint.speech != nil
        }, set: { enabled in
            clearModels()
            app.preferences.endpoint.speech = enabled ? SpeechAPI(model: "") : nil
        }))
        if let options = app.preferences.endpoint.speech {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    TextField("Speech model", text: Binding(get: { app.preferences.endpoint.speech?.model ?? "" },
                        set: { app.preferences.endpoint.speech?.model = $0 }),
                        prompt: Text(provider == .openAI ? "gpt-transcribe" : "Speech model ID"))
                        .textFieldStyle(.roundedBorder)
                    Button("Browse…") { load(speech: true) }
                        .disabled(changed || !key.isEmpty || loading != nil || app.demo)
                        .popover(isPresented: Binding(get: { showList && speechCatalog }, set: { showList = $0 })) { modelList }
                }
                Picker("Speech output", selection: Binding(get: { app.preferences.endpoint.speech?.output ?? .text },
                    set: { app.preferences.endpoint.speech?.output = $0 })) {
                    Text("Text").tag(SpeechAPI.Output.text)
                    Text("Timestamps").tag(SpeechAPI.Output.timed)
                    Text("Speaker labels").tag(SpeechAPI.Output.speakers)
                }
                if speechCatalog, let message = description.nonEmpty { Hint(message) }
                Hint("Live and saved transcription use /audio/transcriptions on this provider. The main model handles summaries and questions.")
                if options.output == .text {
                    Hint("Text-only responses get the clip’s start time. Saved recordings use clips of up to 30 seconds.")
                } else {
                    Hint("Choose a model that supports the selected format. Speaker labels may cost extra and are independent across clips.")
                }
            }
        }
    }

    private var modelList: some View {
        VStack(spacing: 10) {
            TextField("Search models", text: $filter).textFieldStyle(.roundedBorder)
            if !speechCatalog {
                Toggle("Only models marked for audio", isOn: $onlyAudio).frame(maxWidth: .infinity, alignment: .leading)
            } else if provider != .openRouter {
                Hint("This server may list all models. Choose one that supports speech-to-text.")
            }
            Divider()
            let visible = models.filter {
                (!onlyAudio || $0.supportsAudio == true) && (filter.isEmpty || ($0.name + " " + $0.id).localizedStandardContains(filter))
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(visible) { model in
                        Button {
                            if speechCatalog { app.preferences.endpoint.speech?.model = model.id }
                            else { app.preferences.endpoint.model = model.id }
                            showList = false
                        } label: {
                            HStack {
                                let selected = speechCatalog ? app.preferences.endpoint.speech?.model : app.preferences.endpoint.model
                                Image(systemName: model.id == selected ? "checkmark" : "circle")
                                    .foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(model.name).fontWeight(.medium).lineLimit(1)
                                    if model.name != model.id { Text(model.id).foregroundStyle(.secondary).font(.caption).lineLimit(1) }
                                }
                                Spacer()
                                if model.supportsAudio == true { Image(systemName: "waveform").foregroundStyle(.teal).help("Audio input") }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if visible.isEmpty { Hint("No matching models. Some providers leave audio capability unspecified.") }
                }
            }
        }.padding(16).frame(width: 350, height: 330)
    }

    private func reset() {
        clearModels()
        address = app.preferences.endpoint.baseURL
        key = ""
        hasKey = false
        if provider.supportsKey && !app.demo {
            do { hasKey = try !SecureStore.readString(app.preferences.keyAccount).isEmpty }
            catch { app.report(error) }
        }
    }

    private func saveEndpoint() {
        do {
            try ModelConfiguration.validateEndpoint(address.trimmed, local: provider.isLocal)
            app.preferences.endpoint.baseURL = address.trimmed
            reset()
        } catch { app.report(error) }
    }

    private func saveKey(_ value: String) {
        guard !changed, !app.demo else { return }
        do {
            try SecureStore.setString(value.trimmed, account: app.preferences.keyAccount)
            key = ""
            hasKey = !value.trimmed.isEmpty
            clearModels()
            app.notify(hasKey ? "API key saved" : "API key removed")
        } catch { app.report(error) }
    }

    private func clearModels() {
        loading?.cancel()
        loading = nil
        models = []
        showList = false
        speechCatalog = false
        filter = ""
        description = ""
        onlyAudio = false
    }

    private func load(speech: Bool) {
        clearModels()
        speechCatalog = speech
        loading = Task {
            defer { if !Task.isCancelled { loading = nil } }
            do {
                let config: ModelConfiguration
                if provider == .openRouter {
                    config = ModelConfiguration(provider: .openRouter)
                } else {
                    guard !app.demo, let saved = try app.preferences.configuration() else { return }
                    config = saved
                }
                let client = ModelClient(configuration: config)
                let list = speech ? try await client.speechModels() : try await client.models()
                try Task.checkCancellation()
                models = list
                if list.isEmpty { description = "No eligible models were returned. You can enter a model ID manually." }
                else { showList = true }
            } catch {
                if !Task.isCancelled { description = error.localizedDescription }
            }
        }
    }
}
