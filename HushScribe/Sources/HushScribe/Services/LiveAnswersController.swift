import AnswerBank
import AppKit
import Foundation
import PDFKit

/// Follows a call, looks up each question in the question bank, and stores the ones that are new.
@Observable
@MainActor
final class LiveAnswersController {
    static let shared = LiveAnswersController()

    struct Card: Identifiable {
        enum State: Equatable {
            /// The person may still be speaking.
            case listening
            case found
            /// Only a loosely related question was found.
            case close
            /// Not in the bank. It will be stored when the call ends.
            case new
            case discarded
            /// Already asked earlier in this call.
            case repeated
        }

        let id = UUID()
        var question: String
        let askedAt = Date()
        var state: State = .listening
        var matches: [QuestionMatcher.Match] = []
        var suggestedDraft: String?
        var isDrafting = false
        var saidOnCall = ""
        fileprivate var vector: [Float]?
    }

    /// Newest last.
    private(set) var cards: [Card] = []
    private(set) var isActive = false
    private(set) var status = ""
    private(set) var lastError: String?

    /// How long to wait for more speech before treating a question as finished.
    private static let pause: Duration = .milliseconds(2500)
    /// Longer than the interval at which the transcriber cuts continuous speech (about 6 seconds).
    private static let pauseMidSpeech: Duration = .seconds(9)
    private static let maxSaidWords = 300
    private static let maxPassages = 1500

    private struct Library: Sendable {
        var matcher = QuestionMatcher(entries: [])
        var notes = BackgroundNotes(passages: [])
    }

    private var folder: QuestionBankFolder?
    private var model: SummaryModel = .appleNL
    private var library: Task<Library, Never>?
    private var detector = QuestionDetector()
    private var processed = 0
    private var turnIDs: [UUID] = []
    private var answeringID: UUID?
    private var settleTimer: Task<Void, Never>?
    private var lookups: [UUID: Task<Void, Never>] = [:]
    private var drafts: [UUID: Task<Void, Never>] = [:]
    private var lastDraft: Task<Void, Never>?

    private init() {}

    // MARK: - Session

    func start(settings: AppSettings) {
        guard !isActive else { return }
        isActive = true
        cards = []
        lastError = nil
        processed = 0
        resetTurn()
        answeringID = nil
        lookups = [:]
        drafts = [:]
        lastDraft = nil
        model = settings.summaryModel

        let folder = QuestionBankFolder(url: URL(fileURLWithPath: settings.questionBankPath))
        self.folder = folder
        library = loadLibrary(folder: folder, notesPath: settings.backgroundNotesPath)
    }

    /// Handles utterances not seen yet. Safe to call repeatedly with the same list.
    func ingest(_ utterances: [Utterance]) {
        guard isActive, utterances.count > processed else { return }
        let new = utterances[processed...]
        processed = utterances.count
        for utterance in new {
            switch utterance.speaker {
            case .them: heard(utterance)
            case .you: said(utterance.text)
            }
        }
    }

    /// Ends the call and stores the new questions.
    func finish(_ utterances: [Utterance]) {
        guard isActive else { return }
        ingest(utterances)
        settle()
        isActive = false
        guard let folder else { return }
        let ids = cards.map(\.id)
        let lookups = self.lookups
        Task {
            for id in ids {
                await lookups[id]?.value
                await drafts[id]?.value
            }
            // A new call may have replaced the cards while a draft was being written.
            let new = cards.filter { ids.contains($0.id) && $0.state == .new }
            store(new, in: folder)
        }
    }

    func discard(_ id: UUID) {
        guard isActive else { return }
        update(id) { $0.state = .discarded }
        drafts[id]?.cancel()
    }

    /// Stores a question that only had a loose match.
    func keepAsNew(_ id: UUID) {
        guard isActive, card(id)?.state == .close else { return }
        markNew(id)
    }

    private func store(_ new: [Card], in folder: QuestionBankFolder) {
        guard !new.isEmpty else {
            status = "No new questions to store"
            return
        }
        do {
            for card in new {
                try folder.append(NewQuestion(
                    question: card.question, suggestedDraft: card.suggestedDraft,
                    saidOnCall: card.saidOnCall, askedAt: card.askedAt))
            }
            status = "Stored \(new.count) new question\(new.count == 1 ? "" : "s") in \(QuestionBankFolder.newQuestionsFilename)"
        } catch {
            lastError = "Could not store new questions: \(error.localizedDescription)"
        }
    }

    // MARK: - Library

    private func loadLibrary(folder: QuestionBankFolder, notesPath: String) -> Task<Library, Never> {
        status = "Loading question bank…"
        return Task {
            let (entries, passages) = await Task.detached(priority: .userInitiated) {
                (folder.load(), Self.loadPassages(path: notesPath, excluding: folder.url))
            }.value

            var library = Library(
                matcher: QuestionMatcher(entries: entries), notes: BackgroundNotes(passages: passages))
            do {
                if !entries.isEmpty, let vectors = try await EmbeddingEngine.shared.embed(entries.map(\.question)) {
                    library.matcher = QuestionMatcher(entries: entries, vectors: vectors)
                }
            } catch {
                lastError = "Matching on words only: \(error.localizedDescription)"
            }
            status = "\(entries.count) stored question\(entries.count == 1 ? "" : "s")"
            return library
        }
    }

    private nonisolated static func loadPassages(path: String, excluding bank: URL) -> [NotePassage] {
        guard !path.isEmpty else { return [] }
        let bankPrefix = bank.standardizedFileURL.path + "/"
        var passages: [NotePassage] = []
        for file in TextFiles.find(
            in: URL(fileURLWithPath: path), extensions: ["md", "markdown", "txt", "pdf", "docx"])
        where !file.standardizedFileURL.path.hasPrefix(bankPrefix) {
            guard let text = readText(file) else { continue }
            passages += BackgroundNotes.passages(in: text, source: file.lastPathComponent)
            if passages.count >= maxPassages { return Array(passages.prefix(maxPassages)) }
        }
        return passages
    }

    private nonisolated static func readText(_ file: URL) -> String? {
        switch file.pathExtension.lowercased() {
        case "pdf":
            return PDFDocument(url: file)?.string
        case "docx":
            return try? NSAttributedString(
                url: file, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
                documentAttributes: nil
            ).string
        default:
            return try? String(contentsOf: file, encoding: .utf8)
        }
    }

    // MARK: - Following the call

    private func heard(_ utterance: Utterance) {
        let questions = detector.add(utterance.text, continues: utterance.continues)

        for (i, question) in questions.enumerated() {
            if i < turnIDs.count {
                guard card(turnIDs[i])?.question != question else { continue }
                update(turnIDs[i]) { $0.question = question }
            } else {
                let card = Card(question: question)
                cards.append(card)
                turnIDs.append(card.id)
            }
            lookUp(turnIDs[i])
        }
        // Joining cut speech can turn two apparent questions into one.
        while turnIDs.count > questions.count {
            let id = turnIDs.removeLast()
            lookups[id]?.cancel()
            cards.removeAll { $0.id == id }
        }

        settleTimer?.cancel()
        let wait = utterance.continues ? Self.pauseMidSpeech : Self.pause
        settleTimer = Task {
            try? await Task.sleep(for: wait)
            if !Task.isCancelled { settle() }
        }
    }

    private func said(_ text: String) {
        // "Right" or "mm-hm" does not end the other person's turn.
        guard text.split(whereSeparator: \.isWhitespace).count >= 3 else { return }
        settle()
        guard let answeringID else { return }
        update(answeringID) { card in
            let room = Self.maxSaidWords - card.saidOnCall.split(whereSeparator: \.isWhitespace).count
            guard room > 0 else { return }
            let words = text.split(whereSeparator: \.isWhitespace).prefix(room).joined(separator: " ")
            card.saidOnCall += card.saidOnCall.isEmpty ? words : " " + words
        }
    }

    /// Treats the other person's turn as finished and decides which questions are new.
    private func settle() {
        let ids = turnIDs
        resetTurn()
        guard let last = ids.last else { return }
        answeringID = last
        for id in ids {
            let lookup = lookups[id]
            lookups[id] = Task {
                await lookup?.value
                await decide(id)
            }
        }
    }

    private func resetTurn() {
        settleTimer?.cancel()
        settleTimer = nil
        turnIDs = []
        detector.reset()
    }

    private func lookUp(_ id: UUID) {
        lookups[id]?.cancel()
        lookups[id] = Task {
            guard let library = await library?.value, let question = card(id)?.question else { return }
            let vector = try? await EmbeddingEngine.shared.embed([question])?.first
            guard !Task.isCancelled else { return }
            let matches = library.matcher.matches(for: question, vector: vector)
            update(id) {
                $0.vector = vector
                $0.matches = matches
            }
        }
    }

    private func decide(_ id: UUID) async {
        guard let card = card(id), card.state == .listening else { return }
        if let best = card.matches.first {
            update(id) { $0.state = best.confidence == .same ? .found : .close }
            return
        }
        let earlier = cards.filter { $0.state == .new && $0.id != id }
        let earlierEntries = earlier.map {
            BankEntry(question: $0.question, answer: "", kind: .none, status: nil, file: URL(fileURLWithPath: "/"))
        }
        let vectors = earlier.compactMap(\.vector)
        let sameCall = QuestionMatcher(entries: earlierEntries, vectors: vectors)
            .matches(for: card.question, vector: card.vector)
        if sameCall.first?.confidence == .same {
            update(id) { $0.state = .repeated }
        } else {
            markNew(id)
        }
    }

    private func markNew(_ id: UUID) {
        update(id) { $0.state = .new }
        guard !model.isBuiltIn, LLMSummaryEngine.shared.isModelDownloaded(model) else { return }
        update(id) { $0.isDrafting = true }
        let previous = lastDraft
        let model = self.model
        let draft = Task {
            await previous?.value
            defer { update(id) { $0.isDrafting = false } }
            guard !Task.isCancelled, let library = await library?.value, let card = card(id) else { return }
            let passages = library.notes.relevant(to: card.question)
            do {
                let answer = try await LLMSummaryEngine.shared.draftAnswer(
                    question: card.question, passages: passages, model: model)
                update(id) { $0.suggestedDraft = answer }
            } catch {
                lastError = "Could not draft an answer: \(error.localizedDescription)"
            }
        }
        drafts[id] = draft
        lastDraft = draft
    }

    private func card(_ id: UUID) -> Card? { cards.first { $0.id == id } }

    private func update(_ id: UUID, _ change: (inout Card) -> Void) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        change(&cards[index])
    }
}
