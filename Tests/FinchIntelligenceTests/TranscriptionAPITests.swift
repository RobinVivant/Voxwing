import Foundation
import Testing
@testable import FinchIntelligence

struct TranscriptionAPITests {
    @Test func openAIUsesMultipartWithoutSendingTheLocalFilenameOrTheRecapModel() async throws {
        let options = SpeechAPI(model: "gpt-transcribe")
        let config = ModelConfiguration(provider: .openAI, model: "summary-model", apiKey: "fixture", speech: options)
        let clip = try makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let client = ModelClient(configuration: config) { request in
            #expect(request.url?.absoluteString == "https://api.openai.com/v1/audio/transcriptions")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
            let bytes = try #require(request.httpBody)
            let form = String(decoding: bytes, as: UTF8.self)
            #expect(form.contains("name=\"model\"\r\n\r\ngpt-transcribe\r\n"))
            #expect(form.contains("name=\"file\"; filename=\"clip.wav\""))
            #expect(!form.contains(clip.lastPathComponent))
            #expect(!form.contains("summary-model") && !form.contains("response_format"))
            #expect(bytes.range(of: try Data(contentsOf: clip)) != nil)
            return (Data(#"{"text":"Bonjour","languages":[{"code":"fr"}]}"#.utf8), 200)
        }
        let result = try await client.transcribe(clip)
        #expect(result.text == "Bonjour")
        #expect(result.segments.isEmpty)
    }

    @Test func openRouterHasAPublicSpeechCatalogAndParsesWordSpeakers() async throws {
        let config = ModelConfiguration(provider: .openRouter, apiKey: "fixture", speech: .init(model: "test/speech", output: .speakers))
        let client = ModelClient(configuration: config) { request in
            if request.httpMethod == "GET" {
                #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/audio/transcriptions/models")
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                return (Data(#"{"data":[{"id":"test/speech","name":"Test","output_modalities":[{"type":"transcription"}]}]}"#.utf8), 200)
            }
            #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/audio/transcriptions")
            let body = try request.bodyObject()
            #expect(body["provider"] as? [String: String] == ["data_collection": "deny"])
            #expect(body["input_audio"] as? [String: String] == ["format": "wav", "data": fixtureWAV])
            #expect(body["response_format"] as? String == "verbose_json")
            #expect(body["diarize"] as? Bool == true)
            return (Data(#"{"segments":[{"text":"Hi. Bye.","start":0,"end":2}],"words":[{"word":"Hi.","speaker":0,"start":0.1,"end":0.9},{"word":"Bye.","speaker":1,"start":1,"end":2}]}"#.utf8), 200)
        }
        let catalog = try await client.speechModels()
        #expect(catalog.map(\.id) == ["test/speech"])
        let clip = try makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let result = try await client.transcribe(clip)
        #expect(result.words)
        #expect(result.segments.map(\.speaker) == ["0", "1"])
        #expect(result.segments.last?.text == "Bye.")
    }

    @Test func aLoopbackCatalogCannotAdvertiseACloudModelAsSpeech() async throws {
        let options = SpeechAPI(model: "local-name")
        let config = ModelConfiguration(provider: .localCompatible, model: "chat", baseURL: "http://localhost:9000/v1", speech: options)
        let client = ModelClient(configuration: config) { request in
            #expect(request.url?.absoluteString == "http://127.0.0.1:9000/v1/models")
            #expect(request.httpBody == nil)
            return (Data(#"{"data":[{"id":"local-name","remote_host":"https://example.test"},{"id":"chat"}]}"#.utf8), 200)
        }
        let clip = try makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        await #expect(throws: ModelError.localModelUnavailable) { _ = try await client.transcribe(clip) }
    }

    @Test func malformedSpeechOrAnInvalidModelCannotBecomeACompletedTranscript() async throws {
        let clip = try makeClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let config = ModelConfiguration(provider: .openAI, apiKey: "test", speech: .init(model: "bad\r\nfield"))
        let invalid = ModelClient(configuration: config) { _ in
            Issue.record("Unexpected request")
            throw ModelError.network
        }
        await #expect(throws: ModelError.missingModel) { _ = try await invalid.transcribe(clip) }
        let diarize = ModelConfiguration(provider: .compatible, baseURL: "https://speech.example.test/v1",
                                         speech: .init(model: "voice", output: .speakers))
        let client = ModelClient(configuration: diarize) { request in
            let form = String(decoding: try #require(request.httpBody), as: UTF8.self)
            #expect(form.contains("diarized_json"))
            #expect(form.contains("name=\"chunking_strategy\"\r\n\r\nauto"))
            return (Data(#"{"text":"bad","segments":[{"start":-1,"end":3,"text":"invalid"}]}"#.utf8), 200)
        }
        await #expect(throws: ModelError.invalidResponse) { _ = try await client.transcribe(clip) }
    }
}
