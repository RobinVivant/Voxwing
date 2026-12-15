import CoreML
import FluidAudio
import Foundation

/// OfflineDiarizerModels.load can implicitly fetch or repair missing components.
/// Open the installed Core ML bundles and the PLDA tensor directly instead.
enum LocalDiarizer {
    private struct Parameters: Decodable {
        struct Tensors: Decodable { let psi: Tensor }
        struct Tensor: Decodable {
            let shape: [Int]
            let dtype: String
            let data_base64: Data
        }
        let tensors: Tensors
    }

    static func load(_ directory: URL) throws -> OfflineDiarizerModels {
        typealias Names = ModelNames.OfflineDiarizer
        func model(_ name: String, units: MLComputeUnits = .all) throws -> MLModel {
            try Task.checkCancellation()
            let configuration = MLModelConfiguration()
            configuration.computeUnits = units
            return try MLModel(contentsOf: directory.appending(path: name), configuration: configuration)
        }

        let data = try Data(contentsOf: directory.appending(path: Names.pldaParameters))
        let tensor = try JSONDecoder().decode(Parameters.self, from: data).tensors.psi
        guard tensor.dtype == "float32", tensor.shape == [128],
            tensor.data_base64.count == 128 * MemoryLayout<Float>.size
        else { throw VoiceError.integrity(.speakers) }
        let psi = tensor.data_base64.withUnsafeBytes { bytes in
            (0..<128).map { Double(bytes.loadUnaligned(fromByteOffset: $0 * MemoryLayout<Float>.size, as: Float.self)) }
        }

        return try OfflineDiarizerModels(
            segmentationModel: model(Names.segmentationFile),
            fbankModel: model(Names.fbankFile, units: .cpuOnly),
            embeddingModel: model(Names.embeddingFile),
            pldaRhoModel: model(Names.pldaRhoFile),
            pldaPsi: psi,
            compilationDuration: 0)
    }
}

extension VoiceAnalysis {
    init(result: DiarizationResult, duration: Double, profiles: [VoiceProfile]) {
        var ids: [String: Int] = [:]
        var turns: [VoiceTurn] = []
        var embeddings: [Int: [Float]] = [:]
        let ordered = result.segments.filter {
            $0.startTimeSeconds.isFinite && $0.endTimeSeconds.isFinite
        }.sorted { ($0.startTimeSeconds, $0.speakerId) < ($1.startTimeSeconds, $1.speakerId) }
        for segment in ordered {
            let start = max(0, Double(segment.startTimeSeconds))
            let end = min(duration, Double(segment.endTimeSeconds))
            guard end > start else { continue }
            let speaker = segment.speakerId
            let id = ids[speaker] ?? ids.count + 1
            if ids[speaker] == nil {
                ids[speaker] = id
                embeddings[id] = result.speakerDatabase?[speaker] ?? segment.embedding
            }
            turns.append(VoiceTurn(start: start, end: end, speakerID: id))
        }
        var windows: [Int: [[Float]]] = [:]
        for sample in result.chunkEmbeddings ?? [] {
            guard let id = ids[sample.speakerId],
                sample.endTimeSeconds - sample.startTimeSeconds >= VoiceMatcher.minimumSoloSeconds
            else { continue }
            windows[id, default: []].append(sample.embedding256)
        }
        let speakers = VoiceMatcher.speakers(
            turns: turns, embeddings: embeddings, profiles: profiles, windows: windows)
        self.init(speakers: speakers, turns: turns)
    }
}
