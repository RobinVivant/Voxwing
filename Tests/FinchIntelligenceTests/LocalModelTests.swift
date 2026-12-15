import Foundation
import Testing
@testable import FinchIntelligence

struct LocalModelTests {
    @Test func localSelectionIsExplicit() {
        #expect(Set(ModelProvider.allCases.filter(\.isLocal)) == [.apple, .ollama, .localCompatible])
    }

    @Test func stoppedLocalServerProvidesALocalRecoveryMessage() async {
        let client = ModelClient(configuration: .init(provider: .ollama)) { _ in
            throw URLError(.cannotConnectToHost)
        }
        await #expect(throws: ModelError.localServerUnavailable) { try await client.models() }
    }

    @Test(arguments: [
        "https://api.example/v1", "http://127.0.0.1.example/v1", "http://localhost@api.example/v1",
        "https://localhost.example", "http://192.168.0.2/v1", "http://[::2]:11434", "http://127.0.0.1/v1?foo",
    ])
    func localProvidersRejectEveryNonLoopbackTarget(_ endpoint: String) async {
        for provider in [ModelProvider.ollama, .localCompatible] {
            let config = ModelConfiguration(provider: provider, model: "test", baseURL: endpoint, apiKey: "test")
            let client = ModelClient(configuration: config) { _ in
                Issue.record("Local transport must not receive off-device requests")
                throw ModelError.network
            }
            await #expect(throws: ModelError.invalidLocalEndpoint) { try await client.models() }
            await #expect(throws: ModelError.invalidLocalEndpoint) {
                try await client.generate(instructions: "", input: "sensitive")
            }
        }
    }

    @Test func localCompatiblePinsLocalhostToANumericAddress() async throws {
        let config = ModelConfiguration(
            provider: .localCompatible, model: "custom.id", api: .responses,
            baseURL: "http://localhost:1234/v1", apiKey: "fixture"
        )
        let client = ModelClient(configuration: config) { request in
            if request.httpMethod == "GET" {
                #expect(request.url?.absoluteString == "http://127.0.0.1:1234/v1/models")
                return (Data(#"{"data":[{"id":"custom.id"}]}"#.utf8), 200)
            }
            #expect(request.url?.absoluteString == "http://127.0.0.1:1234/v1/responses")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
            let body = try request.bodyObject()
            #expect(body["model"] as? String == "custom.id")
            return (Data(#"{"output_text":"answer"}"#.utf8), 200)
        }
        #expect(try await client.generate(instructions: "", input: "sensitive") == "answer")
    }

    @Test func localCompatibleChecksRemoteAliasesBeforePrivateInput() async throws {
        let config = ModelConfiguration(provider: .localCompatible, model: "custom.id", baseURL: "http://localhost:1234/v1")
        let client = ModelClient(configuration: config) { request in
            #expect(request.httpMethod == "GET")
            #expect(request.httpBody == nil)
            return (Data(#"{"data":[{"id":"custom.id","remote_host":"https://cloud.example"}]}"#.utf8), 200)
        }
        await #expect(throws: ModelError.localModelUnavailable) {
            try await client.generate(instructions: "", input: "synthetic note")
        }
    }

    @Test func directServerWithoutDiscoveryCanUseManualIDs() async throws {
        let config = ModelConfiguration(provider: .localCompatible, model: "custom.id", baseURL: "http://localhost:1234/v1")
        let client = ModelClient(configuration: config) { request in
            if request.httpMethod == "GET" { return (Data(), 404) }
            #expect(request.url?.absoluteString == "http://127.0.0.1:1234/v1/chat/completions")
            return (Data(#"{"choices":[{"message":{"content":"ok"}}]}"#.utf8), 200)
        }
        #expect(try await client.generate(instructions: "", input: "synthetic") == "ok")
    }

    @Test func ollamaDiscoversInstalledCompletionsAndPinsLocalOnEveryTurn() async throws {
        let config = ModelConfiguration(provider: .ollama, model: "gemma4:e2b", apiKey: "never-send")
        let client = ModelClient(configuration: config) { request in
            #expect(request.url?.host == "127.0.0.1")
            #expect(request.url?.port == 11434)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            switch request.url?.path {
            case "/api/tags":
                #expect(request.httpMethod == "GET")
                return (Data("""
                {"models":[
                    {"model":"gemma4:e2b","name":"gemma4:e2b","size":300,"digest":"fixture"},
                    {"model":"embeddings:latest","size":888,"digest":"fixture","capabilities":["embedding"]},
                    {"model":"remote:cloud","size":20,"digest":"fixture"},
                    {"model":"other:7b-cloud","size":20,"digest":"fixture"},
                    {"model":"aliased:latest","remote_host":"https://example.test","size":20,"digest":"fixture"},
                    {"model":"second-alias","remote_model":"other","size":20,"digest":"fixture"}
                ]}
                """.utf8), 200)
            case "/api/show":
                #expect(request.httpMethod == "POST")
                let body = try request.bodyObject()
                #expect(body["model"] as? String == "gemma4:e2b:local")
                #expect(body["messages"] == nil)
                return (Data(#"{"capabilities":["completion","audio"]}"#.utf8), 200)
            case "/api/chat":
                let body = try request.bodyObject()
                #expect(body["model"] as? String == "gemma4:e2b:local")
                #expect(body["stream"] as? Bool == false)
                #expect(body["truncate"] as? Bool == false)
                let messages = try #require(body["messages"] as? [[String: Any]])
                #expect(messages.first?["role"] as? String == "system")
                #expect(messages.last?["content"] as? String == "Listen")
                #expect(messages.last?["images"] as? [String] == [fixtureWAV])
                return (Data(#"{"done":true,"done_reason":"stop","message":{"thinking":"private","content":"ok"}}"#.utf8), 200)
            default:
                Issue.record("Unexpected route, including any model download")
                throw ModelError.invalidEndpoint
            }
        }
        let installed = try await client.models()
        #expect(installed == [ModelDescriptor(id: "gemma4:e2b", name: "gemma4:e2b", supportsAudio: true)])
        let url = try makeClip()
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try await client.generate(instructions: "Transcribe", input: "Listen", audioURL: url) == "ok")
    }

    @Test(arguments: ["x:cloud", "x:20B-CLOUD", "x:Cloud:local", "x: cloud", "x:CLOUD  "])
    func cloudAliasesCannotReceiveLocalMeetings(_ id: String) async {
        for provider in [ModelProvider.ollama, .localCompatible] {
            let config = ModelConfiguration(provider: provider, model: id, baseURL: "http://127.0.0.1:11434")
            let client = ModelClient(configuration: config) { _ in
                Issue.record("Cloud alias reached local transport")
                throw ModelError.network
            }
            await #expect(throws: ModelError.localModelUnavailable) {
                try await client.generate(instructions: "", input: "sensitive")
            }
        }
    }

    @Test(arguments: [#"{"remote_model":"cloud","capabilities":["completion"]}"#,
                      #"{"remote_host":"https://example.test","capabilities":["completion"]}"#,
                      #"{"capabilities":["embedding"]}"#, "{}"])
    func ollamaChecksTheModelAgainBeforeSendingContent(_ detail: String) async {
        let config = ModelConfiguration(provider: .ollama, model: "installed", baseURL: "http://[::1]:11434")
        let client = ModelClient(configuration: config) { request in
            switch request.url?.path {
            case "/api/tags":
                return (Data(#"{"models":[{"model":"installed:latest","size":1000,"digest":"x","capabilities":["completion"]}]}"#.utf8), 200)
            case "/api/show":
                #expect(try request.bodyObject()["model"] as? String == "installed:latest:local")
                return (Data(detail.utf8), 200)
            default:
                Issue.record("Meeting left the client before checking its model")
                throw ModelError.network
            }
        }
        await #expect(throws: ModelError.localModelUnavailable) {
            try await client.generate(instructions: "", input: "sensitive")
        }
    }
}
