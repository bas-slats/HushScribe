import Foundation
import MLX
import MLXEmbedders
import MLXLMCommon

/// Turns text into vectors on-device, so questions can be matched by meaning.
@Observable
@MainActor
final class EmbeddingEngine {
    static let shared = EmbeddingEngine()

    static let repoID = "BAAI/bge-small-en-v1.5"
    static let sizeLabel = "~130 MB"
    private static let maxTokens = 512
    private static let batchSize = 16

    private(set) var isDownloading = false
    private(set) var downloadProgress: Double = 0
    private(set) var lastError: String?
    private(set) var isDownloaded: Bool

    private var container: EmbedderModelContainer?

    private init() {
        isDownloaded = Self.filesExist
    }

    private static var directory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("models/\(repoID)")
    }

    private static var filesExist: Bool {
        ["config.json", "tokenizer.json", "model.safetensors"].allSatisfy {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
        }
    }

    func download() async {
        guard !isDownloading else { return }
        isDownloading = true
        downloadProgress = 0
        lastError = nil
        defer { isDownloading = false }
        do {
            container = try await EmbedderModelFactory.shared.loadContainer(
                from: sharedDownloader, using: sharedTokenizerLoader,
                configuration: ModelConfiguration(id: Self.repoID)
            ) { [weak self] progress in
                Task { @MainActor in self?.downloadProgress = progress.fractionCompleted }
            }
        } catch {
            lastError = "Download failed: \(error.localizedDescription)"
        }
        isDownloaded = Self.filesExist
    }

    func remove() {
        container = nil
        try? FileManager.default.removeItem(at: Self.directory)
        isDownloaded = Self.filesExist
    }

    /// One normalized vector per text, or `nil` if the model has not been downloaded.
    func embed(_ texts: [String]) async throws -> [[Float]]? {
        guard isDownloaded else { return nil }
        if container == nil {
            // Loading from the folder keeps this working with no network.
            container = try await EmbedderModelFactory.shared.loadContainer(
                from: Self.directory, using: sharedTokenizerLoader)
        }
        guard let container else { return nil }

        var vectors: [[Float]] = []
        for start in stride(from: 0, to: texts.count, by: Self.batchSize) {
            try Task.checkCancellation()
            let batch = Array(texts[start..<min(start + Self.batchSize, texts.count)])
            let maxTokens = Self.maxTokens
            vectors += await container.perform { context in
                let encoded = batch.map { text -> [Int] in
                    let tokens = context.tokenizer.encode(text: text, addSpecialTokens: true)
                    guard tokens.count > maxTokens, let end = tokens.last else { return tokens }
                    return tokens.prefix(maxTokens - 1) + [end]
                }
                let width = encoded.map(\.count).max() ?? 0
                let ids = encoded.flatMap { row in
                    row.map(Int32.init) + [Int32](repeating: 0, count: width - row.count)
                }
                let mask = encoded.flatMap { row in
                    [Int32](repeating: 1, count: row.count) + [Int32](repeating: 0, count: width - row.count)
                }
                let shape = [encoded.count, width]
                let input = MLXArray(ids, shape)
                let output = context.model(
                    input, positionIds: nil, tokenTypeIds: MLXArray.zeros(like: input),
                    attentionMask: MLXArray(mask, shape))
                // BGE uses the raw first token. The library's `.cls` strategy adds a layer it was not trained with.
                let pooled = Pooling(strategy: .first)(output, normalize: true)
                pooled.eval()
                return pooled.map { $0.asArray(Float.self) }
            }
        }
        return vectors
    }
}
