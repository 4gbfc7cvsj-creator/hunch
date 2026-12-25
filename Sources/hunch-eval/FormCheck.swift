// `form-check`: which screens `OfficialForm` reads as an official form, and why. No model. Takes the case files of
// eval/forms, or the app's eval captures (~/Library/Logs/Hunch/eval-captures.jsonl) to count false alarms on real
// screens (docs/features/official-forms.md).
import Foundation
import HunchCore

private struct FormCheckCase: Decodable {
    var id: String?
    var group: String?
    var domain: String?
    var title: String?
    var windowTitle: String?
    var label: String?
    var screen: String?
}

/// `hunch-eval form-check <cases.jsonl>... [--quiet]`: one line per case read as a form (all cases without `--quiet`),
/// and the counts per group. Signals only, never screen text.
func runFormCheckCommand(_ args: [String]) -> Int32 {
    let quiet = args.contains("--quiet")
    var counts: [String: (forms: Int, all: Int)] = [:]
    for path in args where !path.hasPrefix("--") {
        guard let text = try? String(contentsOfFile: (path as NSString).expandingTildeInPath, encoding: .utf8) else {
            printErr("can't read \(path)")
            return ExitCode.failure
        }
        for line in text.split(separator: "\n") {
            guard let c = try? JSONDecoder().decode(FormCheckCase.self, from: Data(line.utf8)) else { continue }
            let r = OfficialForm.read(screen: c.screen, label: c.label, title: c.title ?? c.windowTitle, host: c.domain,
                                      surface: .unknown)
            let group = c.group ?? "captures"
            counts[group, default: (0, 0)].all += 1
            if r.isOfficial { counts[group]!.forms += 1 }
            if r.isOfficial || !quiet {
                printOut("\(r.isOfficial ? "FORM" : "-   ") \(c.id ?? "?") [\(group)] \(r.signals.joined(separator: "; "))")
            }
        }
    }
    for (group, n) in counts.sorted(by: { $0.key < $1.key }) { printOut("\(group): \(n.forms) of \(n.all) read as official forms") }
    return ExitCode.ok
}
