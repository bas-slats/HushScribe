import Foundation

/// Word-level helpers shared by question matching and note search.
public enum TextMatching {
    private static let stopWords: Set<String> = [
        "a", "about", "an", "and", "any", "are", "as", "at", "be", "been", "but", "by", "can", "could",
        "did", "do", "does", "for", "from", "had", "has", "have", "how", "i", "if", "in", "is", "it", "its",
        "just", "kind", "let", "like", "me", "my", "of", "ok", "okay", "on", "one", "or", "our", "please",
        "s", "so", "some", "sort", "t", "tell", "that", "the", "their", "them", "then", "there", "these",
        "they", "this", "to", "um", "uh", "us", "was", "we", "well", "were", "what", "when", "where",
        "which", "who", "why", "will", "with", "would", "you", "your", "yeah", "re", "ve", "ll", "d", "m",
    ]

    /// Lowercased words with accents and simple plurals removed. Stop words are dropped.
    public static func terms(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .split { !($0.isLetter || $0.isNumber || $0 == "+" || $0 == "#") }
            .map(String.init)
            .filter { !stopWords.contains($0) }
            .map(singular)
    }

    private static func singular(_ word: String) -> String {
        guard word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss"), !word.hasSuffix("us"), !word.hasSuffix("is")
        else { return word }
        return String(word.dropLast())
    }

    public static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        guard na > 0, nb > 0 else { return 0 }
        return dot / (na.squareRoot() * nb.squareRoot())
    }
}

/// Weighs shared words by how rare they are across a set of texts.
public struct TermWeights: Sendable {
    private let documentFrequency: [String: Int]
    private let count: Int

    public init(documents: [Set<String>]) {
        var frequency: [String: Int] = [:]
        for terms in documents { for term in terms { frequency[term, default: 0] += 1 } }
        documentFrequency = frequency
        count = documents.count
    }

    private func total(_ terms: Set<String>) -> Double {
        terms.reduce(0) { sum, term in
            let df = Double(documentFrequency[term] ?? 0)
            return sum + log(1 + (Double(count) + 1) / (df + 1))
        }
    }

    /// 0 for no shared words, 1 for the same set of words.
    public func overlap(_ a: Set<String>, _ b: Set<String>) -> Double {
        let both = total(a) + total(b)
        return both > 0 ? 2 * total(a.intersection(b)) / both : 0
    }
}
