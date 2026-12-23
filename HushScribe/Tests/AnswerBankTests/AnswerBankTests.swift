import Foundation
import Testing

@testable import AnswerBank

private let file = URL(fileURLWithPath: "/bank/Topic.md")

private func entry(_ question: String, _ answer: String = "x") -> BankEntry {
    BankEntry(question: question, answer: answer, kind: answer.isEmpty ? .none : .stored, status: nil, file: file)
}

private func temporaryFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
}

@Suite struct ParserTests {
    @Test func readsBankFormat() {
        let text = """
        ---
        type: bank
        ---
        # System Design

        ### Q: How do you scale reads?
        - tags: #db
        - status: solid            <!-- draft | solid | polished -->
        - asked_at: Acme

        **Answer (Sam):**
        Replicas first, then caching.
        - measure before sharding

        **Improve:**
        - add a number

        ### Q: When do you shard?
        - status: draft

        **Answer (Sam):**
        <your answer>

        **needs Sam:** first pass
        """
        let entries = QuestionBankParser.parse(text, file: file)
        #expect(entries.count == 2)
        #expect(entries[0].question == "How do you scale reads?")
        #expect(entries[0].status == "solid")
        #expect(entries[0].answer == "Replicas first, then caching.\n- measure before sharding")
        #expect(entries[0].kind == .stored)
        #expect(entries[1].kind == .none)
    }

    @Test func readsHeadingAndPlainLayouts() {
        let text = """
        ## Why do you want to leave?
        I want a smaller team.

        ### Detail
        More on that.

        ## Notes
        Not an answer.

        Q: What is a mutex?
        A: A lock with one owner.
        It blocks others.

        **Q:** What is a semaphore?
        **A:** A counter.
        """
        let entries = QuestionBankParser.parse(text, file: file)
        #expect(entries.map(\.question) == ["Why do you want to leave?", "What is a mutex?", "What is a semaphore?"])
        #expect(entries[0].answer.contains("smaller team"))
        #expect(entries[0].answer.contains("More on that."))
        #expect(!entries[0].answer.contains("Not an answer"))
        #expect(entries[1].answer == "A lock with one owner.\nIt blocks others.")
        #expect(entries[2].answer == "A counter.")
    }

    @Test func ignoresQuestionsInsideCode() {
        let entries = QuestionBankParser.parse("### Q: One?\nyes\n```\n# really?\n```\nend", file: file)
        #expect(entries.count == 1)
        #expect(entries[0].answer.hasSuffix("end"))
    }

    @Test func newQuestionsRoundTripAndKeepExistingText() throws {
        let folder = QuestionBankFolder(url: temporaryFolder())
        defer { try? FileManager.default.removeItem(at: folder.url) }
        try folder.append(NewQuestion(
            question: "What is your\nbiggest failure?", suggestedDraft: "# Title\n**Answer:** I broke it.",
            saidOnCall: nil, askedAt: .now))
        let before = try String(contentsOf: folder.newQuestionsFile, encoding: .utf8)
        try folder.append(NewQuestion(
            question: "Why us?", suggestedDraft: "Draft.", saidOnCall: "Because of the team.", askedAt: .now,
            related: "Why this company?"))
        try folder.append(NewQuestion(question: "Any hobbies?", suggestedDraft: nil, saidOnCall: nil, askedAt: .now))

        let after = try String(contentsOf: folder.newQuestionsFile, encoding: .utf8)
        #expect(after.hasPrefix(before))
        let entries = folder.load()
        #expect(entries.map(\.question) == ["What is your biggest failure?", "Why us?", "Any hobbies?"])
        #expect(entries.map(\.kind) == [.suggested, .saidOnCall, .none])
        #expect(entries.allSatisfy { $0.status == "draft" })
        #expect(after.contains("- related: Why this company?"))
        #expect(entries[1].answer == "Because of the team.")
    }

    @Test func aWrittenAnswerReplacesTheDraft() {
        let new = NewQuestion(question: "Why us?", suggestedDraft: "Draft.", saidOnCall: "Um.", askedAt: .now)
        let edited = new.markdown.replacingOccurrences(of: "**Answer:**", with: "**Answer:**\nMy real answer.")
        let entries = QuestionBankParser.parse(edited, file: file)
        #expect(entries.first?.answer == "My real answer.")
        #expect(entries.first?.kind == .stored)
    }

    @Test func missingFolderIsEmpty() {
        #expect(QuestionBankFolder(url: temporaryFolder()).load().isEmpty)
    }
}

@Suite struct DetectorTests {
    private func ask(_ pieces: (String, Bool)...) -> String? {
        var detector = QuestionDetector()
        var found: [String] = []
        for (text, continues) in pieces { found = detector.add(text, continues: continues) }
        return found.last
    }

    @Test func findsQuestions() {
        #expect(ask(("Great, thanks. So, what does your current team look like?", false))
            == "What does your current team look like?")
        #expect(ask(("Okay. Tell me about a time you missed a deadline.", false))
            == "Tell me about a time you missed a deadline.")
        #expect(ask(("How would you design a rate limiter", false)) == "How would you design a rate limiter")
    }

    @Test func joinsSpeechThatWasCut() {
        #expect(ask(("Can you tell me about a time.", true), ("When you disagreed with your manager?", false))
            == "Can you tell me about a time when you disagreed with your manager?")
        #expect(ask(("How did you use.", true), ("AWS at your last job?", false))
            == "How did you use AWS at your last job?")
    }

    @Test func ignoresStatementsAndSmallTalk() {
        #expect(ask(("We are a team of twelve people in Denver.", false)) == nil)
        #expect(ask(("Hey, how are you doing today?", false)) == nil)
        #expect(ask(("Does that make sense?", false)) == nil)
        #expect(ask(("Can you hear me okay?", false)) == nil)
        #expect(ask(("When we started the company it was only two of us.", false)) == nil)
        #expect(ask(("Really?", false)) == nil)
    }

    @Test func addsContextToShortFollowUps() {
        #expect(ask(("You mentioned the billing migration. How did that go?", false))
            == "You mentioned the billing migration. How did that go?")
    }

    @Test func keepsQuestionWhenStatementFollows() {
        #expect(ask(("Why are you leaving your job?", false), ("Take your time.", false))
            == "Why are you leaving your job?")
    }

    @Test func findsEveryQuestionInATurn() {
        var detector = QuestionDetector()
        #expect(detector.add("Why are you leaving your job? And what salary are you looking for?", continues: false)
            == ["Why are you leaving your job?", "What salary are you looking for?"])
    }

    @Test func resetStartsANewTurn() {
        var detector = QuestionDetector()
        _ = detector.add("What is your notice period?", continues: false)
        detector.reset()
        #expect(detector.add("Sounds good.", continues: false).isEmpty)
    }
}

@Suite struct MatcherTests {
    private let entries = [
        entry("A time you disagreed with a technical decision above you"),
        entry("Your biggest production failure. What did you change afterwards?"),
        entry("Design rate limiting for a public API."),
        entry("Why leave a Principal role after nine years?"),
    ]

    @Test func matchesOnWordsWithoutAModel() {
        let matcher = QuestionMatcher(entries: entries)
        let same = matcher.matches(for: "How would you design rate limiting for a public API?")
        #expect(same.first?.entry == entries[2])
        #expect(same.first?.confidence == .same)
        #expect(matcher.matches(for: "What is your favourite editor?").isEmpty)
    }

    @Test func usesVectorsWhenPresent() {
        let matcher = QuestionMatcher(entries: entries, vectors: [[1, 0, 0], [0, 1, 0], [0, 0, 1], [0, 0.6, 0.8]])
        let found = matcher.matches(for: "zzz", vector: [0, 0, 1])
        #expect(found.map(\.entry) == [entries[2], entries[3]])
        #expect(matcher.matches(for: "zzz", vector: [0, 0.72, 0.69]).first?.confidence == .same)
        #expect(matcher.matches(for: "zzz", vector: [-1, 0, 0]).isEmpty)
    }

    @Test func relatedQuestionsAreNotTreatedAsTheSame() {
        // 0.85 is what BGE Small gives "How do you test your code?" and "How do you review other people's code?".
        let matcher = QuestionMatcher(entries: [entry("How do you review other people's code?")], vectors: [[1, 0]])
        let found = matcher.matches(for: "How do you test your code?", vector: [0.85, 0.5268])
        #expect(found.first?.confidence == .close)
    }

    @Test func fallsBackWhenVectorsDoNotLineUp() {
        #expect(!QuestionMatcher(entries: entries, vectors: [[1]]).usesEmbeddings)
    }

    @Test func emptyBankHasNoMatches() {
        #expect(QuestionMatcher(entries: []).matches(for: "Why us?", vector: [1]).isEmpty)
    }
}

@Suite struct NotesTests {
    @Test func splitsLongTextWithoutLosingWords() {
        let words = (0..<500).map { "w\($0)" }
        let passages = BackgroundNotes.passages(in: "# Intro\nshort one\n\n" + words.joined(separator: " "), source: "cv")
        #expect(passages.allSatisfy { $0.text.split(whereSeparator: \.isWhitespace).count <= BackgroundNotes.maxWords })
        #expect(passages.dropFirst().flatMap { $0.text.split(separator: " ").map(String.init) } == words)
    }

    @Test func findsRelevantPassages() {
        let notes = BackgroundNotes(passages: [
            NotePassage(source: "cv", text: "Led the billing migration to Postgres."),
            NotePassage(source: "cv", text: "Coaches a youth football team."),
        ])
        #expect(notes.relevant(to: "Tell me about a database migration").map(\.text)
            == ["Led the billing migration to Postgres."])
    }

    @Test func rejectsUnusableReplies() {
        #expect(DraftPrompt.answer(from: "NOT IN NOTES.") == nil)
        #expect(DraftPrompt.answer(from: "<think>hmm") == nil)
        #expect(DraftPrompt.answer(from: "  ") == nil)
        #expect(DraftPrompt.answer(from: " I led it. ") == "I led it.")
    }
}
