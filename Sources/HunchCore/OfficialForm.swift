// Whether the field being written in belongs to an official form: a claim, an application, a complaint, a request to an
// office (docs/features/official-forms.md). Hunch's suggestions sounded too chatty there ("completely smashed in" for a
// damaged bumper), because nothing told the model that strangers will read the text as a record. The reading works in
// any app or browser: it looks at what forms have in common (required-field marks, "Step 2 of 4", "Date of loss",
// "I certify that…"), never at a list of apps or sites. Pure, on the device, no model.
//
// Informal forms (a potluck sign-up, a review, a listing) have some of the same marks, so the marks alone are never
// enough: something must also say "official" (what the form is for, what it asks about, who runs the site).
import Foundation

public enum OfficialForm {
    /// The tone note sent in an official form, in the tone's place (`SuggestionRequestBuilder.toneNote`).
    public static let instruction =
        "This is an official form. Others will read it as a record, so it is plain, complete, and neutral in tone."

    /// What was found, and the score it adds up to.
    public struct Reading: Sendable, Equatable {
        public var isOfficial: Bool
        /// The signals found, for the diagnostics console (kinds of signal, never the form's own text).
        public var signals: [String]
    }

    /// Points for "official" needed, and points in all (official + form marks).
    static let officialNeeded = 2
    static let totalNeeded = 3

    /// Reads the form around a field. `screen` is the screen excerpt, `label` the field's label or placeholder.
    /// Chats, emails, notes, documents, code and searches are never forms.
    public static func read(screen: String?, label: String?, title: String?, host: String?,
                            surface: SurfaceKind) -> Reading {
        let none = Reading(isOfficial: false, signals: [])
        guard surface == .unknown || surface == .form else { return none }
        let lines = ([title, label].compactMap { $0 } + (screen ?? "").components(separatedBy: "\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // A conversation on screen: whatever else is there, this is a message.
        if lines.contains(where: { $0.hasPrefix("Me:") || $0.hasPrefix("Them:") }) { return none }

        var signals: [String] = []
        var marks = 0
        if lines.contains(where: isRequiredMark) { marks += 1; signals.append("required fields") }
        if lines.contains(where: { matches($0, #"(?i)\b(?:step|page|section|part) \d+(?: of \d+|:)"#) }) {
            marks += 1; signals.append("numbered steps")
        }
        if lines.contains(where: { matches($0, #"(?i)^(?:0 ?/ ?[\d,]+(?: characters)?|(?:maximum|max\.?|up to) [\d,]+ (?:words|characters)|[\d,]+ characters (?:left|remaining))$"#) }) {
            marks += 1; signals.append("length limit")
        }

        var official = 0
        if lines.contains(where: { matches($0, declaration) }) { official += 3; signals.append("a declaration") }
        if let host = host?.lowercased(), isGovernment(host) { official += 2; signals.append("a government site") }
        // What the form is called. Only short lines: a heading, not a sentence that mentions a report.
        let short = lines.filter { $0.count <= 60 && $0.split(separator: " ").count <= 8 }
        if short.contains(where: { matches($0, purpose) }) { official += 1; signals.append("a claim, application or report") }
        // "Scholarship Application Form", "Claim form": the page calls itself one.
        if short.contains(where: { matches($0, name) }) { official += 1; signals.append("calls itself a form") }
        // What it asks for.
        let asked = Set(short.compactMap { line in fields.first { matches(line, $0.pattern) }?.name })
        if !asked.isEmpty { official += min(asked.count, 3); signals.append("asks for " + asked.sorted().joined(separator: ", ")) }

        return Reading(isOfficial: official >= officialNeeded && official + marks >= totalNeeded, signals: signals)
    }

    static func isRequiredMark(_ line: String) -> Bool {
        if line.hasSuffix("*"), line.count > 2, line.count <= 90, !line.hasSuffix("**") { return true }
        return matches(line, #"(?i)\(required\)|required fields?\b|\bare required\b|indicates required"#)
    }

    static func isGovernment(_ host: String) -> Bool {
        matches(host, #"(?:^|\.)(?:gov|gob|gouv|govt|mil)(?:\.[a-z]{2})?$|\.(?:gc\.ca|admin\.ch|europa\.eu)$"#)
    }

    static let declaration = #"(?i)under penalty of perjury|\bI (?:hereby )?(?:certify|declare|attest|affirm) (?:that|under)|false (?:report|statement|information)s? (?:is|are|may)"#

    static let purpose = #"(?i)\b(?:claims?|application|complaint|appeal|petition|dispute|citation|incident|accident|absence|accommodation|grievance|affidavit|questionnaire|intake|variance|(?:damage|crime|baggage|police|expense|injury) report|report a|(?:maintenance|refund|reservation|leave|permit|records) request|recommendation form)\b"#

    static let name = #"(?i)\b(?:application|claims?|complaint|incident|report|appeal|petition|intake|grievance) form\b"#

    static let fields: [(name: String, pattern: String)] = [
        ("an ID or case number", #"(?i)\b(?:policy|claim|case|citation|parcel|account|passport|member|student|employee|juror|applicant|agreement|reference|confirmation|bag tag|flight|tax|license|licence|permit|booking|file|tracking|invoice|unit|serial) (?:id|no\.?|number|reference|plate)\b|\bfile reference\b|\bbooking reference\b|\bEIN\b|social security|driver.s licen[sc]e"#),
        ("a date it happened", #"(?i)\bdates? (?:and time )?of (?:loss|incident|accident|damage|travel|change|absences?|injury|service|birth|purchase)|\btransaction date\b|\b(?:expected )?return date\b"#),
        ("the reason or facts", #"(?i)\breasons? for\b|\bpurpose of\b|\bjustification\b|statement of facts|\bnarrative\b|describe (?:what happened|your complaint|the damage|the incident)|description of (?:damage|issue|incident|loss)"#),
        ("the person's status", #"(?i)\bemergency contact\b|\binsurance provider\b|\bhousehold income\b|legally authorized|\bnationality\b|\bmarital status\b|\bapplicant\b|\bsignature\b|\bpermission to enter\b|police report|\bmanager approval\b|\bwitness(?:es)?\b|amount (?:requested|in dispute)|\bresume/cv\b|current medications|\bcertify\b"#),
    ]

    /// Remembers the fields read as part of an official form, so the note doesn't come and go while the screen excerpt
    /// changes under the same field (every change makes the model read the prompt again).
    public struct Memory: Sendable {
        private var known: [String: Reading] = [:]
        /// The newest reading that found no form, with what it read: the same page isn't searched again at each key.
        private var lastMiss: (inputs: [String?], reading: Reading)?
        /// Above this many fields the memory starts over.
        static let limit = 200
        public init() {}

        /// The reading for the field `key`: the first one that found an official form stands.
        public mutating func reading(key: String, screen: String?, label: String?, title: String?, host: String?,
                                     surface: SurfaceKind) -> Reading {
            if let kept = known[key] { return kept }
            let inputs = [key, screen, label, title, host, surface.rawValue]
            if let lastMiss, lastMiss.inputs == inputs { return lastMiss.reading }
            let now = OfficialForm.read(screen: screen, label: label, title: title, host: host, surface: surface)
            guard now.isOfficial else {
                lastMiss = (inputs, now)
                return now
            }
            if known.count >= Self.limit { known.removeAll() }
            known[key] = now
            return now
        }
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}
