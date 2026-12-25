import Foundation
import Testing
@testable import HunchCore

@Suite struct OfficialFormTests {
    private struct Case: Decodable {
        var id: String; var group: String; var domain: String; var title: String; var label: String; var screen: String
        var surface: SurfaceKind
    }

    private func check(_ file: String) throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("eval/forms/\(file)")
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            let c = try JSONDecoder().decode(Case.self, from: Data(line.utf8))
            let r = OfficialForm.read(screen: c.screen, label: c.label, title: c.title, host: c.domain, surface: c.surface)
            #expect(r.isOfficial == (c.group != "guard"), "\(c.id): \(r.signals)")
        }
    }

    private let claim = "Auto claim\nPolicy number\nDate of loss *\nDescribe what happened *"

    private func read(_ screen: String?, label: String? = nil, title: String? = nil, host: String? = nil,
                      surface: SurfaceKind = .unknown) -> Bool {
        OfficialForm.read(screen: screen, label: label, title: title, host: host, surface: surface).isOfficial
    }

    /// Shapes seen on real public forms: the star on its own line, colons after the labels, names only in the title.
    @Test func realShapes() {
        #expect(read("Phone Number:\n*\nPolicy Number:\n*\nDate Of Loss:\n*\nYour answer", title: "New Claim"))
        #expect(read("Description*\nImage Upload 1", title: "Pool Incident Report", host: "www.town.example.gov"))
        #expect(read("Major\nGPA\nTell us about yourself *\n0/500", title: "Scholarship Application Form"))
        #expect(read("Date of Incident\nTime of Incident\n* Required Fields", title: "Report Pollution"))
    }

    @Test func notForms() {
        // Talking about a claim is not filing one.
        #expect(!read("My insurance claim got denied, what now?\nr/legaladvice\nAdd a comment\nReply"))
        #expect(!read("City council approves permit fees\nLeave a comment *\nName *\nEmail *", host: "news.example.com"))
        #expect(!read(nil))
        #expect(!read("Search", host: "www.town.example.gov"))
        // A chat, an email or a document is never a form, whatever is on screen; nor is a chat in a browser.
        for surface in SurfaceKind.allCases where surface != .unknown && surface != .form {
            #expect(!read(claim, surface: surface), "\(surface)")
        }
        #expect(!read(claim + "\nThem: did you file it yet?"))
        #expect(read(claim))
    }

    /// The note stays while the screen excerpt changes under the same field, and never moves to another field.
    @Test func memoryKeepsAForm() {
        var memory = OfficialForm.Memory()
        func at(_ key: String, _ screen: String?) -> Bool {
            memory.reading(key: key, screen: screen, label: nil, title: nil, host: nil, surface: .unknown).isOfficial
        }
        #expect(!at("a", nil))
        #expect(at("a", claim))
        #expect(at("a", nil))
        #expect(!at("b", nil))
    }

    /// The conversation's tone and the place's own tone come first; a picked style replaces the note.
    @Test func noteYields() {
        var policy = AppPolicy()
        #expect(SuggestionRequestBuilder.toneNote(policy: policy, threadTone: nil, officialForm: true) == OfficialForm.instruction)
        #expect(SuggestionRequestBuilder.toneNote(policy: policy, threadTone: nil) == nil)
        #expect(SuggestionRequestBuilder.toneNote(policy: policy, threadTone: .casual, officialForm: true) == ThreadTone.casual.instruction)
        #expect(SuggestionRequestBuilder.placeInstructions(policy: policy, threadTone: nil, officialForm: true, styled: true) == nil)
        policy.tone = "Write like a lawyer."
        #expect(SuggestionRequestBuilder.toneNote(policy: policy, threadTone: nil, officialForm: true) == "Write like a lawyer.")
    }

    /// A request in an official form carries the note and calls the text a form entry; elsewhere nothing changes.
    @Test func request() {
        func make(form: Bool, style: SuggestionStyle? = nil, omitSurface: Bool = false) -> PromptInput {
            var policy = AppPolicy()
            policy.omitSurfaceContext = omitSurface
            let context = TextContext(app: AppIdentity(bundleID: "test", pid: 1, localizedName: "Browser"),
                                      field: FieldID(pid: 1, elementHash: 1, generation: 1), urlHost: nil,
                                      before: "The rear bumper is ", after: "", metadata: FieldMetadata(), contentSignature: 0)
            var env = RequestEnvironment(style: style)
            env.officialForm = form
            return SuggestionRequestBuilder.make(id: RequestID(1), context: context, policy: policy,
                                                 settings: HunchSettings(), environment: env).input
        }
        #expect(make(form: true).surface == .form)
        #expect(make(form: true).appInstructions == OfficialForm.instruction)
        #expect(make(form: false).surface == .unknown)
        #expect(make(form: false).appInstructions == nil)
        #expect(make(form: true, omitSurface: true).surface == .unknown)
        let styled = make(form: true, style: SuggestionStyle.builtIn(id: "casual"))
        #expect(styled.surface == .unknown && styled.appInstructions == nil)
    }

    @Test func devCases() throws { try check("cases-dev.jsonl") }
    @Test func testCases() throws { try check("cases-test.jsonl") }
}
