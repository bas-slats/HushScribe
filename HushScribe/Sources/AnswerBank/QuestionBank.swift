import Foundation

/// One stored question and what is known about how to answer it.
public struct BankEntry: Sendable, Equatable, Identifiable {
    public enum AnswerKind: Sendable, Equatable {
        /// The user's own stored answer.
        case stored
        /// The user's own words from an earlier call.
        case saidOnCall
        /// Written by a language model and not reviewed.
        case suggested
        case none
    }

    public var question: String
    public var answer: String
    public var kind: AnswerKind
    /// The `status:` value in the note, for example `draft` or `solid`.
    public var status: String?
    public var file: URL

    public var id: String { file.path + "\n" + question }

    public init(question: String, answer: String, kind: AnswerKind, status: String?, file: URL) {
        self.question = question
        self.answer = answer
        self.kind = kind
        self.status = status
        self.file = file
    }
}

/// Reads questions and answers from Markdown notes.
///
/// Three layouts are understood:
/// - `### Q: question` with optional `- status: draft` lines and an `**Answer:**` label
/// - any heading that ends in a question mark, with the answer below it
/// - plain `Q: question` / `A: answer` lines
public enum QuestionBankParser {
    private static let answerLabels = ["answer"]
    private static let suggestedLabel = "suggested draft"
    private static let saidLabel = "said on the call"

    public static func parse(_ text: String, file: URL) -> [BankEntry] {
        var entries: [BankEntry] = []
        var question: String?
        var level = 0
        var body: [String] = []
        var inFence = false

        func finish() {
            if let question { entries.append(entry(question: question, body: body, file: file)) }
            question = nil
            body = []
        }

        for line in withoutFrontmatter(text) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { inFence.toggle() }

            if !inFence, let heading = heading(trimmed) {
                if let found = questionText(heading.text) {
                    finish()
                    question = found
                    level = heading.level
                    continue
                }
                if question != nil {
                    if heading.level <= level || level == 0 { finish() } else { body.append(line) }
                }
                continue
            }
            if !inFence, let found = plainQuestion(trimmed) {
                finish()
                question = found
                level = 0
                continue
            }
            if question != nil { body.append(line) }
        }
        finish()
        return entries
    }

    private static func withoutFrontmatter(_ text: String) -> [String] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return lines }
        return Array(lines[(end + 1)...])
    }

    private static func heading(_ line: String) -> (level: Int, text: String)? {
        let level = line.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let rest = line.dropFirst(level)
        guard rest.first == " " else { return nil }
        return (level, rest.trimmingCharacters(in: .whitespaces))
    }

    private static func questionText(_ heading: String) -> String? {
        let text = heading.replacingOccurrences(of: "**", with: "")
        if let stripped = strip(prefix: "q:", from: text) { return stripped.isEmpty ? nil : stripped }
        return text.hasSuffix("?") ? text : nil
    }

    private static func plainQuestion(_ line: String) -> String? {
        let text = line.replacingOccurrences(of: "**", with: "")
        guard let stripped = strip(prefix: "q:", from: text), !stripped.isEmpty else { return nil }
        return stripped
    }

    private static func strip(prefix: String, from text: String) -> String? {
        guard text.lowercased().hasPrefix(prefix) else { return nil }
        return text.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
    }

    private static func entry(question: String, body: [String], file: URL) -> BankEntry {
        var status: String?
        var sections: [String: [String]] = [:]
        var label = ""
        var sawText = false

        for line in body {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // Metadata bullets sit between the question and the first text.
            if !sawText, let field = metadata(trimmed) {
                if field.key == "status" { status = field.value.lowercased() }
                continue
            }
            if let found = sectionLabel(trimmed) {
                label = found.label
                sawText = true
                if !found.rest.isEmpty { sections[label, default: []].append(found.rest) }
                continue
            }
            if !trimmed.isEmpty { sawText = true }
            sections[label, default: []].append(line)
        }

        func text(_ label: String) -> String { clean(sections[label] ?? []) }

        let stored = answerLabels.map(text).first { !$0.isEmpty } ?? text("")
        if !stored.isEmpty {
            return BankEntry(question: question, answer: stored, kind: .stored, status: status, file: file)
        }
        let said = text(saidLabel)
        if !said.isEmpty {
            return BankEntry(question: question, answer: said, kind: .saidOnCall, status: status, file: file)
        }
        let suggested = text(suggestedLabel)
        return BankEntry(
            question: question, answer: suggested, kind: suggested.isEmpty ? .none : .suggested,
            status: status, file: file)
    }

    private static let metadataKeys: Set<String> = [
        "tags", "roles", "status", "last_reviewed", "asked_at", "story", "related",
    ]

    private static func metadata(_ line: String) -> (key: String, value: String)? {
        guard line.hasPrefix("- "), let colon = line.firstIndex(of: ":") else { return nil }
        let key = line[line.index(line.startIndex, offsetBy: 2)..<colon].trimmingCharacters(in: .whitespaces)
        guard metadataKeys.contains(key.lowercased()) else { return nil }
        let value = withoutComments(String(line[line.index(after: colon)...]))
        return (key.lowercased(), value.trimmingCharacters(in: .whitespaces))
    }

    /// Recognises `**Answer (Name):** text`, `**Improve:**`, `A: text` and similar labels.
    private static func sectionLabel(_ line: String) -> (label: String, rest: String)? {
        if let rest = strip(prefix: "a:", from: line.replacingOccurrences(of: "**", with: "")) {
            return ("answer", rest)
        }
        guard line.hasPrefix("**") else { return nil }
        let inner = line.dropFirst(2)
        guard let end = inner.range(of: "**") else { return nil }
        var name = String(inner[..<end.lowerBound])
        var rest = String(inner[end.upperBound...]).trimmingCharacters(in: .whitespaces)
        if name.hasSuffix(":") {
            name.removeLast()
        } else if rest.hasPrefix(":") {
            rest = rest.dropFirst().trimmingCharacters(in: .whitespaces)
        } else {
            return nil
        }
        if let paren = name.firstIndex(of: "(") { name = String(name[..<paren]) }
        name = name.trimmingCharacters(in: .whitespaces).lowercased()
        let known = answerLabels + [suggestedLabel, saidLabel, "improve"]
        // "**needs review:**" and the like are notes to self, not part of the answer.
        return known.contains(name) || name.hasPrefix("needs ") ? (name, rest) : nil
    }

    private static func withoutComments(_ text: String) -> String {
        text.replacingOccurrences(of: #"<!--[\s\S]*?-->"#, with: "", options: .regularExpression)
    }

    private static func clean(_ lines: [String]) -> String {
        let text = withoutComments(lines.joined(separator: "\n")).trimmingCharacters(in: .whitespacesAndNewlines)
        // An untouched template placeholder such as "<your answer>" is not an answer.
        if text.hasPrefix("<"), text.hasSuffix(">") { return "" }
        return text == "---" ? "" : text
    }
}

/// A question heard on a call that had no stored answer.
public struct NewQuestion: Sendable {
    public var question: String
    public var suggestedDraft: String?
    public var saidOnCall: String?
    public var askedAt: Date
    /// The closest question already stored, which may turn out to be the same one.
    public var related: String?

    public init(
        question: String, suggestedDraft: String?, saidOnCall: String?, askedAt: Date, related: String? = nil
    ) {
        self.question = question
        self.suggestedDraft = suggestedDraft
        self.saidOnCall = saidOnCall
        self.askedAt = askedAt
        self.related = related
    }

    /// The Markdown stored for this question. `**Answer:**` stays empty until the user fills it in.
    public var markdown: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        var parts = [
            "### Q: \(Self.oneLine(question))\n- tags: #from-call\n- status: draft\n- asked_at: call \(format.string(from: askedAt))"
                + (related.map { "\n- related: \(Self.oneLine($0))" } ?? ""),
            "**Answer:**",
        ]
        if let suggestedDraft, !suggestedDraft.isEmpty {
            parts.append("**Suggested draft (AI, not reviewed):**\n\(Self.quotingHeadings(suggestedDraft))")
        }
        if let saidOnCall, !saidOnCall.isEmpty {
            parts.append("**Said on the call:**\n\(Self.quotingHeadings(saidOnCall))")
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Keeps a model's own headings or labels from being read back as bank structure.
    private static func quotingHeadings(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").map { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let plain = trimmed.replacingOccurrences(of: "**", with: "").lowercased()
            let structural = trimmed.hasPrefix("#") || trimmed.hasPrefix("```")
                || ["q:", "a:", "answer"].contains { plain.hasPrefix($0) }
            return structural ? "> " + line : line
        }.joined(separator: "\n")
    }
}

/// The folder of Markdown notes that holds the question bank.
public struct QuestionBankFolder: Sendable {
    public static let newQuestionsFilename = "New From Calls.md"

    public let url: URL

    public init(url: URL) { self.url = url }

    public var newQuestionsFile: URL { url.appendingPathComponent(Self.newQuestionsFilename) }

    public func load() -> [BankEntry] {
        TextFiles.find(in: url, extensions: ["md", "markdown", "txt"]).flatMap { file -> [BankEntry] in
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
            return QuestionBankParser.parse(text, file: file)
        }
    }

    /// Adds a question to the end of `New From Calls.md`. Existing text is never rewritten.
    public func append(_ new: NewQuestion) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let file = newQuestionsFile
        guard FileManager.default.fileExists(atPath: file.path) else {
            let header = "# New From Calls\n\nQuestions heard on calls that had no stored answer. "
                + "Write your answer under **Answer:** to have it shown next time.\n\n"
            try (header + new.markdown).write(to: file, atomically: true, encoding: .utf8)
            return
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(("\n" + new.markdown).utf8))
    }
}

public enum TextFiles {
    /// Visible files under `root`, sorted by path. `root` may also be a single file.
    public static func find(in root: URL, extensions: Set<String>) -> [URL] {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) else { return [] }
        guard isDirectory.boolValue else {
            return extensions.contains(root.pathExtension.lowercased()) ? [root] : []
        }
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        else { return [] }
        return walker.compactMap { $0 as? URL }
            .filter { extensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.path < $1.path }
    }
}
