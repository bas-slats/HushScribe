import Foundation

/// A passage from the user's resume or notes, used to ground a suggested answer.
public struct NotePassage: Sendable, Equatable {
    public let source: String
    public let text: String
    public init(source: String, text: String) {
        self.source = source
        self.text = text
    }
}

/// Splits documents into passages and finds the ones that bear on a question.
public struct BackgroundNotes: Sendable {
    public static let maxWords = 160

    public let passages: [NotePassage]
    private let vectors: [[Float]]?
    private let terms: [Set<String>]
    private let weights: TermWeights

    public init(passages: [NotePassage], vectors: [[Float]]? = nil) {
        self.passages = passages
        self.vectors = vectors?.count == passages.count ? vectors : nil
        terms = passages.map { Set(TextMatching.terms($0.text)) }
        weights = TermWeights(documents: terms)
    }

    /// Paragraphs are kept whole and packed together up to `maxWords`; longer ones are cut.
    public static func passages(in text: String, source: String) -> [NotePassage] {
        var result: [NotePassage] = []
        var current: [String] = []
        var count = 0

        func flush() {
            if !current.isEmpty { result.append(NotePassage(source: source, text: current.joined(separator: "\n"))) }
            current = []
            count = 0
        }

        for paragraph in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let words = paragraph.split(whereSeparator: \.isWhitespace)
            guard !words.isEmpty else { continue }
            if paragraph.hasPrefix("#") || count + words.count > maxWords { flush() }
            if words.count > maxWords {
                for start in stride(from: 0, to: words.count, by: maxWords) {
                    let piece = words[start..<min(start + maxWords, words.count)].joined(separator: " ")
                    result.append(NotePassage(source: source, text: piece))
                }
                continue
            }
            current.append(paragraph.trimmingCharacters(in: .whitespaces))
            count += words.count
        }
        flush()
        return result
    }

    public func relevant(to question: String, vector: [Float]? = nil, limit: Int = 5) -> [NotePassage] {
        let asked = Set(TextMatching.terms(question))
        let scored = passages.indices.map { i -> (index: Int, score: Double) in
            if let vector, let vectors { return (i, Double(TextMatching.cosine(vector, vectors[i]))) }
            return (i, weights.overlap(asked, terms[i]))
        }
        return scored.filter { $0.score > 0 }.sorted { $0.score > $1.score }.prefix(limit).map { passages[$0.index] }
    }
}

/// The prompt used to suggest an answer to a question that is not in the bank.
public enum DraftPrompt {
    /// What the model is told to say when the notes do not cover the question.
    public static let noAnswer = "NOT IN NOTES"

    public static let system = """
    You help someone prepare interview answers. Write a short spoken answer to the question, in the first person, \
    three to five sentences.
    Use only facts from the notes. Never invent employers, projects, numbers, dates or events.
    If the notes do not contain what the answer needs, reply with exactly: \(noAnswer)
    Output only the answer, with no headings and no preamble.
    """

    public static func user(question: String, passages: [NotePassage]) -> String {
        let notes = passages.map { "[\($0.source)]\n\($0.text)" }.joined(separator: "\n\n")
        return "Notes:\n\n\(notes)\n\nQuestion: \(question)"
    }

    /// Returns the usable part of a model reply, or `nil` if there is none.
    public static func answer(from reply: String) -> String? {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("<think>"), !text.uppercased().contains(noAnswer) else { return nil }
        return text
    }
}
