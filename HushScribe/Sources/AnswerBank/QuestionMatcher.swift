import Foundation

/// Finds the stored question closest to one heard on a call.
public struct QuestionMatcher: Sendable {
    public enum Confidence: Sendable, Equatable {
        /// The same question in other words.
        case same
        /// Related, but it may be a different question.
        case close
        case unrelated
    }

    public struct Match: Sendable {
        public let entry: BankEntry
        public let score: Double
        public let confidence: Confidence
    }

    /// Score limits. Meaning-based and word-based scores have different ranges.
    public struct Limits: Sendable {
        public var same: Double
        public var close: Double
        public init(same: Double, close: Double) {
            self.same = same
            self.close = close
        }
        /// Measured with BGE Small on 36 question pairs: unrelated pairs scored up to 0.56, but reworded
        /// and merely related questions overlap from 0.58 to 0.85. So only near-identical ones count as
        /// the same, and the rest are offered as close matches.
        public static let embedding = Limits(same: 0.86, close: 0.57)
        public static let words = Limits(same: 0.75, close: 0.34)
    }

    public let entries: [BankEntry]
    private let vectors: [[Float]]?
    private let terms: [Set<String>]
    private let weights: TermWeights

    /// - Parameter vectors: one embedding per entry, or `nil` to match on words alone.
    public init(entries: [BankEntry], vectors: [[Float]]? = nil) {
        self.entries = entries
        self.vectors = vectors?.count == entries.count ? vectors : nil
        terms = entries.map { Set(TextMatching.terms($0.question)) }
        weights = TermWeights(documents: terms)
    }

    public var usesEmbeddings: Bool { vectors != nil }

    /// The best matches, highest score first. Unrelated entries are left out.
    public func matches(for question: String, vector: [Float]? = nil, limit: Int = 3) -> [Match] {
        let asked = Set(TextMatching.terms(question))
        let semantic = vector != nil && vectors != nil
        let limits = semantic ? Limits.embedding : Limits.words

        return entries.indices.compactMap { i -> Match? in
            let words = weights.overlap(asked, terms[i])
            var score = words
            if semantic, let vector, let vectors {
                // Near-identical wording counts even when the embedding is unsure.
                score = max(Double(TextMatching.cosine(vector, vectors[i])), words >= 0.8 ? words : 0)
            }
            guard score >= limits.close else { return nil }
            return Match(entry: entries[i], score: score, confidence: score >= limits.same ? .same : .close)
        }
        .sorted { a, b in
            // On a tie, an entry that has an answer is more useful than one that does not.
            a.score != b.score ? a.score > b.score : (a.entry.kind != .none && b.entry.kind == .none)
        }
        .prefix(limit)
        .map { $0 }
    }
}
