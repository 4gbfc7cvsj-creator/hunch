// The `tone` subcommand (crunch job 77, the gate): does the model match a thread's tone when told to?
// Each case (eval/tone/cases.jsonl: a chat or email thread with a clear casual or formal tone, and the
// start of the writer's reply) runs once per arm. Requests are built by the app's own code
// (`SuggestionRequestBuilder`), with the arm's text in the app/site instructions slot:
//   preset   today's behavior: the case's category preset instructions (none for an uncategorized app)
//   text     the arm's own text, the same for every case
//   presetPlusText  the preset, then the arm's text
// Length is the category preset's (Medium when none) in every arm, so only the instructions differ.
// Writes tone.json and judge sets (judging/set-N.md, blind A/B order per case) for Opus judges.
import Foundation
import HunchCore
import HunchEngine
import HunchLlama
import HunchModels
import HunchPolicy
import HunchPrompt
import HunchText

struct ToneCase: Codable, Sendable {
    var id: String
    var group: String
    var expect: String
    var category: String?
    var app: String
    var surface: SurfaceKind
    var domain: String?
    var screen: String
    var before: String
    /// The window title and the field's label (official-form cases, eval/forms).
    var title: String?
    var label: String?
}

struct ToneArm: Codable, Sendable {
    var id: String
    /// "preset", "text" or "presetPlusText".
    var mode: String
    var text: String?
    /// Per-category text for mode "categoryText" (category name → text; missing = none), plus `text` after it.
    /// In mode "app": per-tone thread notes ("casual"/"formal") replacing `ThreadTone.instruction`.
    var categories: [String: String]?
    /// Mode "app": describe the writer's own messages instead of a fixed note (`describeThread`).
    var describe: Bool?
    /// Mode "app": "v1" reads the thread with job 77's signals instead of the current reader (crunch job 82).
    var reader: String?
    /// Mode "app": leave the thread's tone out (the category tone only), as before job 77's thread reading (job 88).
    var noThread: Bool?
    /// Write mode: a draft that copies the screen gets one retry with `avoidCopying`; a second copy shows nothing (the
    /// app's "couldn't draft" note), as the Efficiency-mode flow does (crunch job 96).
    var retryCopy: Bool?
    /// Write mode: name the other side's newest message as the one to answer (crunch job 98).
    var latest: Bool?
    /// Mode "app": replace a category's preset tone / notes (category name → text; "" = none) (crunch job 108).
    var categoryTone: [String: String]?
    var categoryNotes: [String: String]?
    /// Context ablation (crunch job 111): prompt parts left out of this arm's requests. "tone" (category tone and
    /// thread note), "categoryTone" (category tone only; a thread note still goes), "notes" (the place's notes),
    /// "screen" (screen text, and so the thread note read from it, as in the app without screen text),
    /// "about" (About me / the writer's name), "place" (app, site and field label), "habits" (writing habits).
    var drop: [String]?
    /// Mode "app": the note for an official form (`OfficialForm`), in the tone's place. "app" does what the app does
    /// (`RequestEnvironment.officialForm`: its note, and the text called a form entry); nil sends none.
    var formNote: String?
    /// Send `formNote` everywhere, not only where `OfficialForm` reads a form.
    var formNoteAlways: Bool?
    /// Also call the text "a form entry" where `OfficialForm` reads a form.
    var formSurface: Bool?
}

struct ToneSample: Codable, Sendable {
    var caseID: String
    var arm: String
    var text: String
    var suppressed: String?
    /// The tone the heuristic read off the thread (heuristic arms only; "none" = no clear tone).
    var thread: String? = nil
    /// `OfficialForm` read an official form here (mode "app").
    var form: Bool? = nil
}

struct TonePayload: Codable {
    var model: String
    var arms: [ToneArm]
    var cases: [ToneCase]
    var samples: [ToneSample]
}

func runToneCommand(_ args: [String]) async -> Int32 {
    let parsed = ParsedArgs(args, valueOptions: ["--model", "--cases", "--out", "--arms", "--writer"])
    // Job 84: run without the place-line echo check, to compare before and after.
    if args.contains("--no-place-echo") { DefaultPostProcessor.placeEchoCheck = false }
    guard let model = parsed.value("--model"), let armsPath = parsed.value("--arms") else {
        printErr("usage: hunch-eval tone --model <file> --arms <arms.json> [--cases eval/tone/cases.jsonl] "
            + "[--writer 'Alex Morgan'] [--out dir]")
        return ExitCode.usage
    }
    do {
        return try await executeTone(model: model, armsPath: armsPath,
                                     casesPath: parsed.value("--cases") ?? "eval/tone/cases.jsonl",
                                     writer: parsed.value("--writer") ?? "Alex Morgan",
                                     outDir: parsed.value("--out") ?? "eval/reports/tone-\(timestampString())",
                                     writeMode: args.contains("--write"))
    } catch {
        printErr("error: \(error)")
        return ExitCode.failure
    }
}

/// The instructions an arm sends for a case.
func toneInstructions(_ arm: ToneArm, category: String?, thread: ThreadTone? = nil) -> String? {
    let preset = category.flatMap { CategoryPresets.preset(named: $0)?.customInstructions }
    let parts: [String?]
    switch arm.mode {
    case "heuristic":
        // The thread's tone as the matching built-in style's text; no clear tone: the category's.
        if let thread { parts = [SuggestionStyle.builtIn(id: thread.rawValue)?.instructions] } else { parts = [preset] }
    case "heuristicText":
        // The thread's tone in the arm's own words (`categories` keyed "casual"/"formal").
        if let thread { parts = [arm.categories?[thread.rawValue]] } else { parts = [preset] }
    case "heuristicCategory":
        if let thread { parts = [SuggestionStyle.builtIn(id: thread.rawValue)?.instructions] }
        else { parts = [category.flatMap { arm.categories?[$0] }] }
    case "preset": parts = [preset]
    case "presetPlusText": parts = [preset, arm.text]
    case "categoryText": parts = [category.flatMap { arm.categories?[$0] }, arm.text]
    default: parts = [arm.text]
    }
    let text = parts.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        .joined(separator: " ")
    return text.isEmpty ? nil : text
}

/// `writeMode` (crunch job 88): instead of an inline suggestion, a Write for me reply draft ("Write my reply.") from the
/// same prompt input, as `WriteForMeController` builds it (the thread note rides in the app instructions).
private func executeTone(model: String, armsPath: String, casesPath: String, writer: String,
                         outDir: String, writeMode: Bool = false) async throws -> Int32 {
    guard let data = FileManager.default.contents(atPath: casesPath), let text = String(data: data, encoding: .utf8) else {
        throw EvalError("cannot read cases at \(casesPath)")
    }
    let cases = try text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        .map { try JSONDecoder().decode(ToneCase.self, from: Data($0.utf8)) }
    guard let armsData = FileManager.default.contents(atPath: armsPath) else { throw EvalError("cannot read \(armsPath)") }
    let arms = try JSONDecoder().decode([ToneArm].self, from: armsData)

    let entry = makeEntry(path: model)
    guard entry.validity == .valid, entry.summary != nil else { throw EvalError("not a usable model: \(model)") }
    let host = LlamaModelHost(profileDetector: DefaultModelProfileDetector())
    var options = evalRuntimeOptions
    if writeMode { options.contextTokens = 8192; options.maxSequences = 1 }
    await host.load(entry, options: options)
    guard case .ready = await host.state() else { throw EvalError("load failed for \(model)") }
    let engine = LocalCompletionEngine(host: host, registry: DefaultFramerRegistry(),
                                       postProcessor: makeEvalPostProcessor(typoCheck: true),
                                       framerOverride: nil, promptTokenBudget: 3584, confidenceFloor: nil)
    let counter = RequestCounter()
    let localWriter = LocalWriter(host: host, promptTokenBudget: 8192 - 900 - 64, maxTokens: 400,
                                  nextID: { counter.next() })
    var settings = HunchSettings()
    settings.dynamicLength = false
    settings.usePersonalInfo = true
    settings.aboutMe = ""
    settings.windowTitleContextEnabled = false

    var samples: [ToneSample] = []
    for c in cases {
        let preset = c.category.flatMap { CategoryPresets.preset(named: $0) }
        for arm in arms {
            var policy = AppPolicy()
            policy.length = preset?.length ?? .medium
            let thread = ThreadTone.of(screen: c.screen, surface: c.surface, writerName: writer,
                                       reader: arm.reader == "v1" ? .v1 : .current)
            var threadTone: ThreadTone?
            if arm.mode == "app" {
                // The app as built: the category's tone and notes, the thread's tone when one is on screen.
                policy.tone = preset?.tone
                policy.customInstructions = preset?.customInstructions
                if let category = c.category {
                    if let tone = arm.categoryTone?[category] { policy.tone = tone.isEmpty ? nil : tone }
                    if let notes = arm.categoryNotes?[category] { policy.customInstructions = notes.isEmpty ? nil : notes }
                }
                threadTone = arm.noThread == true ? nil : thread
                // Wording variants for the thread's note: fixed texts per tone, or a description of the
                // writer's own messages. Sent in the tone's place, as the app sends its note.
                if let thread {
                    if arm.describe == true {
                        policy.tone = describeThread(c.screen, tone: thread, writer: writer, suffix: arm.text)
                        threadTone = nil
                    } else if let text = arm.categories?[thread.rawValue] {
                        policy.tone = text
                        threadTone = nil
                    }
                }
            } else {
                policy.customInstructions = toneInstructions(arm, category: c.category, thread: thread)
            }
            let form = OfficialForm.read(screen: c.screen, label: c.label, title: c.title, host: c.domain,
                                         surface: c.surface).isOfficial
            if let note = arm.formNote, note != "app", form || arm.formNoteAlways == true, thread == nil { policy.tone = note }
            let drop = Set(arm.drop ?? [])
            if drop.contains("tone") || drop.contains("categoryTone") { policy.tone = nil }
            if drop.contains("tone") || drop.contains("screen") { threadTone = nil }
            if drop.contains("notes") { policy.customInstructions = nil }
            let context = TextContext(app: AppIdentity(bundleID: "eval.tone", pid: 1, localizedName: c.app),
                                      field: FieldID(pid: 1, elementHash: c.id.hashValue, generation: 1),
                                      urlHost: c.domain, before: c.before, after: "",
                                      metadata: FieldMetadata(label: c.label, surface: c.surface), contentSignature: 0)
            var env = RequestEnvironment(screenContext: c.screen.isEmpty ? nil : c.screen, preferredLanguages: ["en"],
                                         fullUserName: writer, loginName: "alex", threadTone: threadTone)
            env.officialForm = form && arm.formNote == "app"
            var request = SuggestionRequestBuilder.make(id: counter.next(), context: context, policy: policy,
                                                        settings: settings, environment: env)
            if arm.formSurface == true, form { request.input.surface = .form }
            if drop.contains("screen") { request.input.screenContext = nil }
            if drop.contains("about") { request.input.aboutWriter = nil }
            if drop.contains("habits") { request.input.globalInstructions = nil }
            if drop.contains("place") {
                request.input.appName = nil
                request.input.domain = nil
                request.input.fieldLabel = nil
            }
            var sample = ToneSample(caseID: c.id, arm: arm.id, text: "",
                                    thread: arm.mode.hasPrefix("heuristic") || arm.mode == "app"
                                        ? thread?.rawValue ?? "none" : nil,
                                    form: c.label == nil ? nil : form)
            if writeMode {
                var input = request.input
                input.before = ""
                var write = WriteRequest(id: counter.next(), mode: .write, source: "Write my reply.",
                                         shape: .message, context: input)
                write.answerLatest = arm.latest == true
                if var draft = try? await localWriter.write(write, partial: { _ in }) {
                    if arm.retryCopy == true, DraftCopyGuard.copiesScreen(draft, screen: input.screenContext) {
                        var again = write
                        again.avoidCopying = true
                        draft = (try? await localWriter.write(again, partial: { _ in })) ?? ""
                        sample.suppressed = "retried"
                        if DraftCopyGuard.copiesScreen(draft, screen: input.screenContext) {
                            draft = ""
                            sample.suppressed = "copied twice"
                        }
                    }
                    sample.text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    sample.suppressed = "error"
                }
            } else if let result = try? await engine.complete(request, partial: { _ in }) {
                switch result.outcome {
                case .show(let shown): sample.text = shown
                case .suppress(let reason): sample.suppressed = reason.rawValue
                }
            } else {
                sample.suppressed = "error"
            }
            samples.append(sample)
            printErr("\(c.id) \(arm.id): \(sample.text)\(sample.suppressed.map { " [\($0)]" } ?? "")")
        }
    }
    await host.unload()

    try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    let payload = TonePayload(model: entry.url.lastPathComponent, arms: arms, cases: cases, samples: samples)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(payload).write(to: URL(fileURLWithPath: outDir + "/tone.json"))
    printOut("wrote \(outDir)/tone.json (\(samples.count) samples)")
    return ExitCode.ok
}

/// A thread note that describes what the writer's own messages in this thread do (else the other side's):
/// "This conversation is casual. In it I write in lowercase, use emoji and say things like "lol", "def"."
func describeThread(_ screen: String, tone: ThreadTone, writer: String, suffix: String?) -> String {
    let all = ThreadTone.messages(in: screen, writerName: writer)
    let mine = all.filter(\.mine)
    let source = mine.isEmpty ? all : mine
    let whose = mine.isEmpty ? "they write" : "I write"
    let texts = source.map(\.text)
    var traits: [String] = []
    let lower = texts.filter { $0.first(where: \.isLetter)?.isLowercase == true }.count
    let words = texts.flatMap { $0.lowercased().split { !$0.isLetter && $0 != "'" && $0 != "\u{2019}" }.map(String.init) }
    let slang = Array(Set(words.filter(ThreadTone.slang.contains))).sorted().prefix(3)
    let emoji = texts.contains { $0.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) }
    let unpunctuated = texts.filter { t in !(t.last.map { ".!?".contains($0) } ?? false) }.count
    let contractions = words.contains { $0.contains("'") || $0.contains("\u{2019}") }
    switch tone {
    case .casual:
        if lower * 2 >= texts.count { traits.append("in lowercase") }
        if !slang.isEmpty { traits.append("with words like " + slang.map { "\"\($0)\"" }.joined(separator: ", ")) }
        if emoji { traits.append("with emoji") }
        if unpunctuated * 2 >= texts.count { traits.append("often without a final period") }
        if traits.isEmpty { traits.append("relaxed and short") }
    case .formal:
        traits.append("in complete sentences with proper capitals and punctuation")
        if !contractions { traits.append("without contractions") }
        let lowerAll = texts.joined(separator: " ").lowercased()
        if ["dear ", "good morning", "good afternoon", "good evening", "hello "].contains(where: lowerAll.contains) {
            traits.append("with polite greetings")
        }
        if ["regards", "sincerely", "thank you"].contains(where: lowerAll.contains) { traits.append("courteously") }
    }
    let list = traits.count > 1 ? traits.dropLast().joined(separator: ", ") + " and " + traits.last! : traits[0]
    var note = "This conversation is \(tone.rawValue). In it \(whose) \(list)."
    if mine.isEmpty { note += " Write my reply the same way." }
    if let suffix, !suffix.isEmpty { note += " " + suffix }
    return note
}
