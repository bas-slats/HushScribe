import AnswerBank
import AppKit
import SwiftUI

/// A small window that stays above the call and shows stored answers as questions are asked.
@MainActor
enum LiveAnswersPanel {
    private static var panel: NSPanel?

    static func show(settings: AppSettings) {
        if panel == nil {
            let hosting = NSHostingController(rootView: LiveAnswersView(settings: settings))
            hosting.sizingOptions = []
            let panel = NSPanel(contentViewController: hosting)
            panel.styleMask = [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel]
            panel.title = "Live Answers"
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.setContentSize(NSSize(width: 420, height: 420))
            panel.minSize = NSSize(width: 320, height: 240)
            panel.center()
            panel.setFrameAutosaveName("LiveAnswers")
            self.panel = panel
        }
        panel?.sharingType = settings.hideFromScreenShare ? .none : .readOnly
        panel?.orderFrontRegardless()
    }
}

struct LiveAnswersView: View {
    @Bindable var settings: AppSettings
    private var controller: LiveAnswersController { .shared }

    var body: some View {
        VStack(spacing: 0) {
            if controller.cards.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(controller.cards.reversed()) { card in
                            LiveAnswerCard(card: card, isActive: controller.isActive)
                        }
                    }
                    .padding(12)
                }
            }
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.bg0)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "text.bubble")
                .font(.system(size: 28))
                .foregroundStyle(Color.fg3)
            Text(controller.isActive ? "Listening for questions" : "Live Answers")
                .font(.system(size: 13, weight: .semibold))
            Text(settings.liveAnswersEnabled
                ? "Questions asked during Call Capture appear here with your stored answer."
                : "Turn this on to see your stored answer when someone asks a question during Call Capture.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if !settings.liveAnswersEnabled {
                Button("Turn On") { settings.liveAnswersEnabled = true }
                    .controlSize(.small)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let error = controller.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(error)
            } else {
                Text(controller.status)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open Bank") {
                let url = URL(fileURLWithPath: settings.questionBankPath)
                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                NSWorkspace.shared.open(url)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accent1)
        }
        .font(.system(size: 11))
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(.bar)
        .overlay(Divider(), alignment: .top)
    }
}

private struct LiveAnswerCard: View {
    let card: LiveAnswersController.Card
    let isActive: Bool

    private var isMuted: Bool { card.state == .discarded || card.state == .repeated }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(card.question)
                    .font(.system(size: 12, weight: .semibold))
                    .strikethrough(card.state == .discarded)
                Spacer(minLength: 8)
                badge
            }

            if !isMuted {
                if let best = card.matches.first {
                    if best.entry.question != card.question {
                        Text("\(best.confidence == .same ? "Stored as" : "Closest stored question"): \(best.entry.question)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    answer(best.entry)
                    ForEach(card.matches.dropFirst(), id: \.entry.id) { match in
                        DisclosureGroup {
                            answer(match.entry)
                        } label: {
                            Text(match.entry.question)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let draft = card.suggestedDraft {
                    note("AI draft from your notes, not reviewed")
                    answerText(draft)
                } else if card.isDrafting {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        note("Drafting from your notes…")
                    }
                }
                actions
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.bg1, in: RoundedRectangle(cornerRadius: 8))
        .opacity(isMuted ? 0.5 : 1)
    }

    @ViewBuilder
    private func answer(_ entry: BankEntry) -> some View {
        switch entry.kind {
        case .stored:
            if entry.status == "draft" { note("Marked as draft") }
            answerText(entry.answer)
        case .saidOnCall:
            note("What you said last time")
            answerText(entry.answer)
        case .suggested:
            note("AI draft from your notes, not reviewed")
            answerText(entry.answer)
        case .none:
            note("Stored, but no answer written yet")
        }
    }

    private func answerText(_ text: String) -> some View {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return Text((try? AttributedString(markdown: text, options: options)) ?? AttributedString(text))
            .font(.system(size: 13))
            .lineSpacing(2)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.orange)
    }

    @ViewBuilder
    private var actions: some View {
        if isActive {
            if card.state == .new {
                Button("Don't store") { LiveAnswersController.shared.discard(card.id) }
                    .font(.system(size: 11))
                    .buttonStyle(.link)
            } else if card.state == .close {
                Button("Same question, don't store") { LiveAnswersController.shared.markSame(card.id) }
                    .font(.system(size: 11))
                    .buttonStyle(.link)
            }
        }
    }

    @ViewBuilder
    private var badge: some View {
        switch card.state {
        case .listening: EmptyView()
        case .found: label("Match", .green)
        case .close: label("Closest", .orange)
        case .new: label("New", .blue)
        case .discarded: label("Not stored", .secondary)
        case .repeated: label("Asked earlier", .secondary)
        }
    }

    private func label(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .fixedSize()
    }
}

// MARK: - Settings

struct LiveAnswersSettingsTab: View {
    @Bindable var settings: AppSettings
    private var embedder: EmbeddingEngine { .shared }

    var body: some View {
        Form {
            Section {
                Toggle("Show stored answers during Call Capture", isOn: $settings.liveAnswersEnabled)
                    .font(.system(size: 12))
                caption("Looks up each question the other side asks. A question without a clear match is added to \(QuestionBankFolder.newQuestionsFilename) when the call ends.")
            }

            Section("Question Bank") {
                pathRow("Folder", path: settings.questionBankPath, files: false) { settings.questionBankPath = $0 }
                caption("Markdown notes with \"### Q:\" headings, headings that end in a question mark, or \"Q:\" and \"A:\" lines.")
            }

            Section("Matching") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("BGE Small").font(.system(size: 12, weight: .medium))
                        caption("Finds related questions by meaning. Without it, only shared words count. English only.")
                    }
                    Spacer()
                    if embedder.isDownloading {
                        ProgressView(value: embedder.downloadProgress).frame(width: 90)
                    } else if embedder.isDownloaded {
                        Button("Remove", role: .destructive) { embedder.remove() }.font(.system(size: 11))
                    } else {
                        Button("Download \(EmbeddingEngine.sizeLabel)") { Task { await embedder.download() } }
                            .font(.system(size: 11))
                    }
                }
                if let error = embedder.lastError {
                    Text(error).font(.system(size: 11)).foregroundStyle(.red)
                }
            }

            Section("Drafts for New Questions") {
                pathRow("Resume or notes", path: settings.backgroundNotesPath, files: true) {
                    settings.backgroundNotesPath = $0
                }
                caption(settings.summaryModel.isBuiltIn
                    ? "Drafts need a language model. Choose one in Models → AI Summaries."
                    : "\(settings.summaryModel.displayName) writes a draft using only these files. Drafts are marked until you write your own answer.")
            }
        }
        .formStyle(.grouped)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func pathRow(
        _ title: String, path: String, files: Bool, onSelect: @escaping (String) -> Void
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .medium))
                Text(path.isEmpty ? "Not set" : path)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if files, !path.isEmpty {
                Button("Clear") { onSelect("") }.font(.system(size: 11))
            }
            Button("Choose...") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = files
                panel.canCreateDirectories = true
                if panel.runModal() == .OK, let url = panel.url { onSelect(url.path) }
            }
        }
    }
}
