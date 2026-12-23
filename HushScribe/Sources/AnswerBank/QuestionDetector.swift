import Foundation

/// Turns the other side's speech into questions.
///
/// Speech arrives in pieces: long sentences are cut every few seconds, and each piece may be
/// given its own capital letter and full stop. The pieces of one turn are joined before looking
/// for a question.
public struct QuestionDetector: Sendable {
    private var turn = ""
    private var lastWasCut = false

    public init() {}

    public var isEmpty: Bool { turn.isEmpty }

    /// Adds a piece of the other side's speech and returns the questions in the turn so far.
    /// - Parameter continues: true if the piece was cut while the person was still speaking.
    public mutating func add(_ piece: String, continues: Bool) -> [String] {
        let piece = piece.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !piece.isEmpty else { return questions }
        if turn.isEmpty {
            turn = piece
        } else if lastWasCut {
            while let last = turn.last, ".?!…".contains(last) { turn.removeLast() }
            turn += " " + Self.lowercasingStart(piece)
        } else {
            turn += " " + piece
        }
        lastWasCut = continues
        return questions
    }

    /// Call when the turn is over.
    public mutating func reset() {
        turn = ""
        lastWasCut = false
    }

    public var questions: [String] { Self.questions(in: turn) }

    private static func lowercasingStart(_ text: String) -> String {
        let first = text.prefix { !$0.isWhitespace }
        let isAcronym = first.count > 1 && first.dropFirst().contains { $0.isUppercase }
        if isAcronym || first == "I" || first.hasPrefix("I'") || first.hasPrefix("I\u{2019}") { return text }
        return text.prefix(1).lowercased() + text.dropFirst()
    }

    // MARK: - Finding questions

    private static let requests = [
        "tell me about", "tell us about", "tell me a bit", "tell me a little", "tell me how", "tell me why",
        "talk me through", "talk to me about", "talk about", "walk me through", "walk us through",
        "describe", "explain", "give me an example", "give an example", "share an example",
        "i'd love to hear", "i would love to hear", "i'd like to hear", "i'm curious", "i am curious",
        "i was wondering", "design a", "design an", "how would you",
    ]
    private static let openers: Set<String> = [
        "what", "what's", "why", "how", "how's", "when", "where", "who", "which", "can", "could", "would", "will",
        "do", "does", "did", "are", "is", "was", "were", "have", "has", "had", "should",
    ]
    private static let leadIns: Set<String> = [
        "so", "and", "but", "okay", "ok", "well", "um", "uh", "right", "great", "alright", "now", "then",
        "cool", "awesome", "perfect", "yeah", "also", "or", "like",
    ]
    private static let smallTalk = [
        "how are you", "how's it going", "how is it going", "how you doing", "how are things", "can you hear me",
        "can you see", "does that make sense", "does that sound", "is that right", "is now a good time",
        "is this a good time", "do you have any questions", "any questions for", "what questions do you have",
        "how was your", "how's your day", "are you there", "you know what i mean", "is that okay", "is that ok",
        "do you mind if", "how's the weather",
    ]

    static func questions(in text: String) -> [String] {
        let sentences = split(text)
        return sentences.indices.filter { isQuestion(sentences[$0]) }.compactMap { index in
            var question = droppingLeadIns(sentences[index])
            // "How did that go?" means little alone, so include the sentence before it.
            if TextMatching.terms(question).count < 2, index > 0 {
                question = droppingLeadIns(sentences[index - 1]) + " " + question
            }
            guard !TextMatching.terms(question).isEmpty else { return nil }
            return question.prefix(1).uppercased() + question.dropFirst()
        }
    }

    static func split(_ text: String) -> [String] {
        var sentences: [String] = []
        var current = ""
        let characters = Array(text)
        for (i, c) in characters.enumerated() {
            current.append(c)
            let atBreak = i + 1 == characters.count || characters[i + 1].isWhitespace
            if ".?!".contains(c), atBreak {
                sentences.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { sentences.append(rest) }
        return sentences
    }

    static func isQuestion(_ sentence: String) -> Bool {
        let text = droppingLeadIns(sentence).lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count >= 3, !smallTalk.contains(where: text.contains) else { return false }
        if text.hasSuffix("?") { return true }
        if requests.contains(where: { text.hasPrefix($0) }) { return true }
        // Speech recognition often drops the question mark from longer questions.
        let opener = words[0].trimmingCharacters(in: .punctuationCharacters)
        guard openers.contains(opener), words.count >= 5 else { return false }
        return ["do", "does", "did", "would", "can", "could", "are", "is", "have", "you", "your", "was", "were"]
            .contains(String(words[1])) || requests.contains { text.contains($0) }
    }

    private static func droppingLeadIns(_ sentence: String) -> String {
        var words = sentence.split(separator: " ")
        while words.count > 1,
              leadIns.contains(words[0].lowercased().trimmingCharacters(in: .punctuationCharacters)) {
            words.removeFirst()
        }
        return words.joined(separator: " ")
    }
}
