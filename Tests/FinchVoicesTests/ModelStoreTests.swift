import Foundation
import Synchronization
import Testing
@testable import FinchVoices

struct ModelStoreTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private let manifest = ModelManifest(
        repository: "fixture/test", revision: String(repeating: "1", count: 40),
        files: [
            ModelFile("Test.mlmodelc/weights/weight.bin", 3,
                      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        ])

    private func store() -> ModelStore {
        ModelStore(root: root) { url, progress in
            let revision = String(repeating: "1", count: 40)
            #expect(url.absoluteString == "https://huggingface.co/fixture/test/resolve/\(revision)/Test.mlmodelc/weights/weight.bin")
            let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
            try Data("abc".utf8).write(to: file)
            progress(2)
            return file
        }
    }

    @Test func installVerifyRepairAndRemove() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = store()
        let reports = Mutex<[Double]>([])
        #expect(!store.isInstalled(.speakers, manifest))
        try await store.install(.speakers, manifest) { value in reports.withLock { $0.append(value) } }
        let progress = reports.withLock { $0 }
        #expect(progress.first == 0)
        #expect(progress.last == 1)
        #expect(progress == progress.sorted())
        #expect(progress.contains { $0 > 0 && $0 < 1 })
        #expect(store.isInstalled(.speakers, manifest))
        #expect(!store.isInstalled(.parakeet, manifest))
        let directory = try store.verifiedDirectory(.speakers, manifest)
        let weight = directory.appending(path: manifest.files[0].name)
        #expect(try Data(contentsOf: weight) == Data("abc".utf8))
        try Data("bad".utf8).write(to: weight)
        #expect(throws: VoiceError.integrity(.speakers)) { try store.verifiedDirectory(.speakers, manifest) }
        try await store.install(.speakers, manifest) { _ in }
        #expect(try Data(contentsOf: weight) == Data("abc".utf8))
        let neighbor = root.appending(path: "notes.txt")
        try Data("safe".utf8).write(to: neighbor)
        try store.remove(.speakers)
        try store.remove(.speakers)
        #expect(!store.isInstalled(.speakers, manifest))
        #expect(try Data(contentsOf: neighbor) == Data("safe".utf8))
    }

    @Test func corruptDownloadNeverReplacesExistingModel() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let original = store()
        try await original.install(.speakers, manifest) { _ in }
        let update = ModelManifest(repository: manifest.repository, revision: String(repeating: "2", count: 40), files: manifest.files)
        let failing = ModelStore(root: root) { _, _ in
            let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
            try Data("bad".utf8).write(to: file)
            return file
        }
        await #expect(throws: VoiceError.integrity(.speakers)) {
            try await failing.install(.speakers, update) { _ in }
        }
        #expect(original.isInstalled(.speakers, manifest))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 1)
    }

    @Test func cancellationDoesNotLeavePartialModels() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ModelStore(root: root) { _, _ in throw CancellationError() }
        await #expect(throws: CancellationError.self) {
            try await store.install(.speakers, manifest) { _ in }
        }
        #expect(!store.isInstalled(.speakers, manifest))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func removalRefusesUnownedNamespaceAndLinks() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = store()
        let directory = store.directory(.speakers)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "other")
        try Data("unknown".utf8).write(to: file)
        try FileManager.default.createSymbolicLink(at: store.directory(.parakeet), withDestinationURL: directory)
        #expect(throws: VoiceError.unsafeDirectory) { try store.remove(.speakers) }
        #expect(throws: VoiceError.unsafeDirectory) { try store.remove(.parakeet) }
        try Data("not a model".utf8).write(to: directory.appending(path: ".voxwing-model"))
        #expect(throws: VoiceError.unsafeDirectory) { try store.remove(.speakers) }
        #expect(try Data(contentsOf: file) == Data("unknown".utf8))
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentRemovalCannotInterruptInstallationAndCancelReleasesTheModel() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let started = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        defer {
            started.continuation.finish()
            gate.continuation.finish()
        }
        let store = ModelStore(root: root) { _, _ in
            started.continuation.yield()
            for await _ in gate.stream { break }
            try Task.checkCancellation()
            throw VoiceError.download(500)
        }
        let engine = VoiceEngine(store: store)
        let task = Task { try await engine.install(.speakers) }
        for await _ in started.stream { break }
        await #expect(throws: VoiceError.busy(.speakers)) { try await engine.remove(.speakers) }
        await #expect(throws: VoiceError.busy(.speakers)) { try await engine.install(.speakers) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        try await engine.remove(.speakers)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func missingModelsFailLocallyWithoutFetching() async {
        let engine = VoiceEngine(store: ModelStore(root: root) { _, _ in
            Issue.record("Inference attempted to fetch a model.")
            throw CancellationError()
        })
        await #expect(throws: VoiceError.notInstalled(.speakers)) { try await engine.diarize(root) }
        await #expect(throws: VoiceError.notInstalled(.parakeet)) { try await engine.transcribe(root) }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }
}
