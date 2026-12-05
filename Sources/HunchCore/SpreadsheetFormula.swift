import Foundation

/// A spreadsheet formula being typed in a cell or formula bar (`=VLOOKUP(A2,Sheet1!B:`,
/// `=SUM(B2:B9)+AVERAGE(`): no place for a prose suggestion. Live in Google Sheets (2026-12-02)
/// these went to the model and were dropped only for low confidence.
///
/// What counts is the field's own text from its start: an `=` followed by a function name and
/// `(` (or a name still being typed: `=VLOO`), a cell or sheet reference, a number, a bracket, a
/// quote or a sign. A leading `+` or `-` alone isn't
/// enough (Sheets reads `-5` and `+1 555 0100` as values), and "= total" in prose (a word, then a
/// space) isn't a formula.
public enum SpreadsheetFormula {
    static let pattern = try! NSRegularExpression(
        pattern: #"^\s*=\s*(?:[A-Za-z_][A-Za-z0-9_.]*(?:\s*\(|$)|[A-Za-z0-9_]*!|\$?[A-Za-z]{1,3}\$?[0-9]+|[0-9(+\-"'{.$]|$)"#)

    /// Outside spreadsheets only a clear formula counts: a function call (`=SUM(`), a sheet reference
    /// (`=Sheet1!`) or a cell reference (`=A1`, `=B2+`). "= 5 apples", "=D" or a bare "=" in a chat or a note
    /// is text (code-review-3 P2-8).
    static let strictPattern = try! NSRegularExpression(
        pattern: #"^\s*=\s*(?:[A-Za-z_][A-Za-z0-9_.]*\s*\(|[A-Za-z0-9_]*!|\$?[A-Za-z]{1,3}\$?[0-9]+(?:\s*[-+*/^&:,)<>=]|$))"#)

    /// Apps and sites where a cell or formula bar takes the focus: Google Sheets (docs.google.com, or its own
    /// site with `GoogleAppSites`), Numbers, Excel, LibreOffice, Excel on the web.
    public static func isSpreadsheet(bundleID: String, urlHost: String?) -> Bool {
        if spreadsheetApps.contains(bundleID) { return true }
        guard let host = urlHost?.lowercased() else { return false }
        return spreadsheetHosts.contains(host) || host.hasSuffix(".officeapps.live.com")
    }
    static let spreadsheetApps: Set<String> = ["com.apple.iWork.Numbers", "com.microsoft.Excel", "org.libreoffice.script"]
    static let spreadsheetHosts: Set<String> = ["docs.google.com", "sheets.google.com", "excel.cloud.microsoft"]

    /// True when the field's text (from its start, so `beforeIsCut` must be false) is a formula.
    /// - Parameters:
    ///   - before: the field's text before the caret.
    ///   - beforeIsCut: the field's start is missing from `before` (a long field).
    ///   - inSpreadsheet: the field is in a spreadsheet app or site (`isSpreadsheet`); elsewhere only a clear
    ///     formula counts.
    /// Whether `context`'s field holds a formula, by the loose shape in spreadsheet apps and sites and the
    /// strict one elsewhere (so `=12*7+3` alone in a note is math for Macros, not a formula).
    public static func isFormula(in context: TextContext) -> Bool {
        isFormula(before: context.before, beforeIsCut: context.beforeIsCut,
                  inSpreadsheet: isSpreadsheet(bundleID: context.app.bundleID, urlHost: context.urlHost))
    }

    public static func isFormula(before: String, beforeIsCut: Bool, inSpreadsheet: Bool = true) -> Bool {
        // One line only: a formula has no line breaks, and a note that starts with one goes on.
        guard !beforeIsCut, before.contains("="), !before.contains(where: \.isNewline) else { return false }
        let shape = inSpreadsheet ? pattern : strictPattern
        return shape.firstMatch(in: before, range: NSRange(before.startIndex..., in: before)) != nil
    }
}
