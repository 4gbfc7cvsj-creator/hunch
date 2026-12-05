import AppKit
import Foundation
import HunchCore
import HunchEndpoint
import HunchOverlay

/// A prefix and a prompt typed before the caret, with Tab pressed on the "Ask" hint.
struct DirectPromptAsk {
    var model: PromptModel
    var prompt: String
    /// From the prefix to the caret: what an inserted answer replaces.
    var span: String
    var context: TextContext
    var geometry: CaretGeometry
    var policy: AppPolicy
    /// What Cancel takes out of the field (nil: `span`). A model macro's span includes the text it
    /// works on, which Cancel must leave; only the typed trigger and name go.
    var cancelSpan: String? = nil
    /// A model command that puts its result straight in: no panel, a working pill meanwhile.
    var direct = false
}

/// Direct prompts: Tab on the hint opens the answer panel and sends the prompt as it was typed to
/// the prefix's model (no framing, no field or screen text). Follow-ups keep the conversation while
/// the panel is open; nothing is kept after it closes. Insert replaces the prefix and prompt with
/// the answer, through Write for me's insert.
@MainActor
final class DirectPromptController: DirectPromptPanelDelegate {
    private let coordinator: SuggestionCoordinator
    private let models: ModelController
    private let writeForMe: WriteForMeController
    /// The panel's input gets suggestions and autocorrect while it is open.
    private let ownInputsOpen: (Bool) -> Void
    private let panel = DirectPromptPanel()
    /// Shows a direct model command working, or why it failed.
    private let pill = DictationPill()
    private var directTask: Task<Void, Never>?
    private var directGenerator: (any DirectPromptGenerating)?
    /// The running direct command's ask: its field must stay as it was until the result lands.
    private var directAsk: DirectPromptAsk?
    /// Bumped by every direct command and cancel: a late result from an older one is dropped.
    private var directRun = 0
    /// While a direct model command works (until its result has been handed to the insert): the read
    /// it started from. The coordinator holds that field still and cancels on any change.
    var directCommandStart: TextContext? { directTask != nil ? directAsk?.context : nil }

    private var ask: DirectPromptAsk?
    private var turns: [ChatTurn] = []
    private var generator: (any DirectPromptGenerating)?
    private var generation: Task<Void, Never>?
    /// Bumped for every question; partials from an older one are dropped.
    private var questionNumber = 0
    /// The newest question whose full answer is shown: its late partials are dropped.
    private var answeredNumber = 0
    /// Length of the partial answer on screen: partials only grow, so a shorter one arrived late.
    private var shownPartialLength = 0

    init(coordinator: SuggestionCoordinator, models: ModelController, writeForMe: WriteForMeController,
         ownInputsOpen: @escaping (Bool) -> Void) {
        self.coordinator = coordinator
        self.models = models
        self.writeForMe = writeForMe
        self.ownInputsOpen = ownInputsOpen
        panel.delegate = self
    }

    var isOpen: Bool { panel.isVisible }
    /// The local model is writing an answer: suggestions in the panel's input wait (they would take
    /// the model from the answer).
    private(set) var isGeneratingLocally = false

    func start(_ ask: DirectPromptAsk) {
        guard !panel.isVisible, !writeForMe.isOpen, !writeForMe.isBusy else {
            NSSound.beep()
            return
        }
        if ask.direct { return runDirect(ask) }
        self.ask = ask
        turns = ask.prompt.isEmpty ? [] : [ChatTurn(.user, ask.prompt)]
        generator = makeGenerator(ask.model)
        ownInputsOpen(true)
        panel.show(near: ask.geometry.caretRect, modelName: ask.model.name, online: ask.model.isOnline)
        // The prefix alone: wait for the prompt typed in the panel.
        if !turns.isEmpty { generate() }
    }

    /// A model command without the panel: the result goes straight in place of its span. A failure
    /// shows on the pill and leaves the text as it was.
    private func runDirect(_ ask: DirectPromptAsk) {
        guard directTask == nil else {
            NSSound.beep()
            return
        }
        guard let generator = makeGenerator(ask.model) else {
            showDirectProblem("No local model is loaded. Choose one in Settings → Models.", near: ask)
            return
        }
        let local = if case .local = ask.model.source { true } else { false }
        isGeneratingLocally = local
        pill.show(.working("\(ask.model.name)…"), near: ask.geometry.caretRect)
        directRun += 1
        let run = directRun
        directGenerator = generator
        directAsk = ask
        directTask = Task { [weak self] in
            let outcome: Result<String, any Error>
            do {
                outcome = .success(try await generator.chat([ChatTurn(.user, ask.prompt)]) { _ in })
            } catch {
                outcome = .failure(error)
            }
            // Cancelled (Escape, typing, focus left) or replaced meanwhile: the result is dropped.
            guard let self, self.directRun == run else { return }
            self.endDirect(local: local)
            switch outcome {
            case .success(let answer):
                let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    self.showDirectProblem("The model answered with nothing.", near: ask)
                    return
                }
                // Never take focus back: if the user is in another app now, the result is dropped
                // (the clipboard is left alone) and the pill says so. The text in the field stays.
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ask.context.app.pid else {
                    NSSound.beep()
                    self.showDirectProblem("Not inserted: you switched to another app.", near: ask)
                    return
                }
                self.pill.hide()
                self.writeForMe.insertAnswer(text, replacing: ask.span, context: ask.context,
                                             geometry: ask.geometry, policy: ask.policy,
                                             // Focus never left the field, so an unchanged field sends no
                                             // new read: the one the command was found in counts.
                                             closedAt: ask.context.capturedAt, reactivateApp: false)
            case .failure(let error):
                if error is CancellationError { return self.pill.hide() }
                self.showDirectProblem(Self.describe(error), near: ask)
            }
        }
    }

    /// Escape, typing, or focus leaving the field while a direct command works: stop it; nothing goes in.
    func cancelDirect() {
        guard directTask != nil else { return }
        directRun += 1
        directTask?.cancel()
        directGenerator?.cancelChats()
        endDirect(local: isGeneratingLocally && !panel.isVisible)
        pill.hide()
    }

    private func endDirect(local: Bool) {
        directTask = nil
        directGenerator = nil
        directAsk = nil
        if local { isGeneratingLocally = false }
    }

    private func showDirectProblem(_ text: String, near ask: DirectPromptAsk) {
        pill.show(.message(text, isProblem: true), near: ask.geometry.caretRect)
        pill.hide(after: 4)
    }

    private func makeGenerator(_ model: PromptModel) -> (any DirectPromptGenerating)? {
        switch model.source {
        case .endpoint(let config):
            return EndpointChat(config: config)
        case .local:
            let settings = models.settings
            if !settings.useWritingModel || models.writingModelIsLanguageModel {
                let id = coordinator.currentRequestID
                return models.languageModelWriter(currentID: { id })
            }
            return models.instructWriter()
        }
    }

    private func generate() {
        generation?.cancel()
        generator?.cancelChats()
        // The shared local model runs a job only if its id is the newest there. Typing in the panel
        // (a follow-up, or the first prompt after the prefix alone) sends newer suggestion requests,
        // so a writer made with an older id would be refused: make it again with the current id.
        if let model = ask?.model, case .local = model.source { generator = makeGenerator(model) }
        guard let generator else {
            panel.showError("No local model is loaded. Choose one in Settings → Models.")
            return
        }
        questionNumber += 1
        let number = questionNumber
        let conversation = turns
        panel.show(turns: conversation, streaming: "")
        if case .local = ask?.model.source { isGeneratingLocally = true }
        shownPartialLength = 0
        generation = Task { [weak self] in
            guard let self else { return }
            defer { if self.questionNumber == number { self.isGeneratingLocally = false } }
            do {
                let answer = try await generator.chat(conversation) { [weak self] text in
                    Task { @MainActor in
                        guard let self, self.questionNumber == number, self.answeredNumber != number,
                              text.count >= self.shownPartialLength else { return }
                        self.shownPartialLength = text.count
                        self.panel.show(turns: conversation, streaming: text)
                    }
                }
                guard self.questionNumber == number, !Task.isCancelled else { return }
                self.answeredNumber = number
                self.turns.append(ChatTurn(.assistant, answer))
                self.panel.show(turns: self.turns, streaming: nil)
            } catch is CancellationError {
            } catch {
                guard self.questionNumber == number else { return }
                self.panel.show(turns: self.turns, streaming: nil)
                self.panel.showError(Self.describe(error))
            }
        }
    }

    nonisolated static func describe(_ error: any Error) -> String {
        if let endpoint = error as? EndpointError {
            switch endpoint {
            case .http(401), .http(403):
                return "The service refused the API key. Check it in Settings → Performance & Models → Providers."
            case .http(404): return "The service doesn't know this model (or the address is wrong)."
            case .http(429): return "The service says too many requests (or no credit left). Try again later."
            default: return endpoint.errorDescription ?? "The prompt failed."
            }
        }
        if case WriteError.failed(let why) = error { return "The prompt failed: \(why)." }
        return "The prompt failed: \(error.localizedDescription)"
    }

    /// Drops the newest question and its answer (if it has one), keeping earlier turns.
    private func dropNewestQuestion() {
        if turns.last?.role == .assistant { turns.removeLast() }
        if turns.last?.role == .user { turns.removeLast() }
    }

    // MARK: Panel

    func promptPanel(didEditPrompt prompt: String) {
        dropNewestQuestion()
        turns.append(ChatTurn(.user, prompt))
        generate()
    }

    func promptPanel(didAsk question: String) {
        // A follow-up after a failed or cancelled answer replaces the unanswered question.
        if turns.last?.role == .user { turns.removeLast() }
        turns.append(ChatTurn(.user, question))
        generate()
    }

    func promptPanelRetry() {
        guard let question = turns.last(where: { $0.role == .user })?.text else { return }
        dropNewestQuestion()
        turns.append(ChatTurn(.user, question))
        generate()
    }

    func promptPanel(didAccept answer: String) {
        guard let ask else { return }
        let closedAt = ContinuousClock.now
        close()
        writeForMe.insertAnswer(answer, replacing: ask.span, context: ask.context, geometry: ask.geometry,
                                policy: ask.policy, closedAt: closedAt)
    }

    /// Cancel takes the prefix and prompt back out of the field: nothing typed there was meant to stay.
    func promptPanelDidCancel() {
        guard let ask else { return close() }
        let closedAt = ContinuousClock.now
        close()
        self.ask = nil
        writeForMe.deleteSpan(ask.cancelSpan ?? ask.span, context: ask.context, geometry: ask.geometry, policy: ask.policy,
                              closedAt: closedAt)
    }

    private func close() {
        questionNumber += 1
        isGeneratingLocally = false
        generation?.cancel()
        generation = nil
        generator?.cancelChats()
        generator = nil
        turns = []
        panel.hide()
        ownInputsOpen(false)
    }
}
