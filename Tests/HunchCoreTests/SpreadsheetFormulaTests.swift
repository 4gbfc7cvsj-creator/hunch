import Testing
@testable import HunchCore

@Test func formulasAreRecognized() {
    for text in ["=VLOOKUP(A2,Sheet1!B:", "=SUM(B2:B9)+AVERAGE(", "=", "= sum(", "=A1+B1", "=$B$2*3",
                 "=Sheet1!A1", "='Q3 plan'!B4", "=12*4", "=(A1+B1)/2", "=\"Total: \"&A1", "={1,2;3,4}",
                 "=-A1", "=VLOO", "=Sheet1!", "='Q3", "=IF(A1>0,\"yes please\",\"no\")", "  =AVERAGE("] {
        #expect(SpreadsheetFormula.isFormula(before: text, beforeIsCut: false), "\(text)")
    }
}

@Test func proseIsNotAFormula() {
    for text in ["Ask the team whether we can move the launch to", "= total of the three rows", "x = 4",
                 "-5", "+1 555 0100", "Cost =", "", "=hello there"] {
        #expect(!SpreadsheetFormula.isFormula(before: text, beforeIsCut: false), "\(text)")
    }
    // A note that starts with a formula and goes on.
    #expect(!SpreadsheetFormula.isFormula(before: "=SUM(A1:A3)\nthen divide by the head count", beforeIsCut: false))
    // The field's start isn't known.
    #expect(!SpreadsheetFormula.isFormula(before: "=SUM(", beforeIsCut: true))
}

/// code-review-3 P2-8: outside spreadsheets only a clear formula counts; "= 5 apples" or a bare "=" in a chat
/// is text to suggest for.
struct SpreadsheetFormulaScopeTests {
    @Test func strictOutsideSpreadsheets() {
        for text in ["=", "= 5 apples", "=D", "=(", "=\"quoted\""] {
            #expect(!SpreadsheetFormula.isFormula(before: text, beforeIsCut: false, inSpreadsheet: false), "\(text)")
        }
        for text in ["=SUM(", "=VLOOKUP(A2,", "=Sheet1!B2", "=A1+B2", "=B12"] {
            #expect(SpreadsheetFormula.isFormula(before: text, beforeIsCut: false, inSpreadsheet: false), "\(text)")
        }
    }

    @Test func spreadsheetPlaces() {
        #expect(SpreadsheetFormula.isSpreadsheet(bundleID: "com.apple.iWork.Numbers", urlHost: nil))
        #expect(SpreadsheetFormula.isSpreadsheet(bundleID: "com.microsoft.Excel", urlHost: nil))
        #expect(SpreadsheetFormula.isSpreadsheet(bundleID: "com.google.Chrome", urlHost: "docs.google.com"))
        #expect(SpreadsheetFormula.isSpreadsheet(bundleID: "com.google.Chrome", urlHost: "sheets.google.com"))
        #expect(!SpreadsheetFormula.isSpreadsheet(bundleID: "com.apple.MobileSMS", urlHost: nil))
        #expect(!SpreadsheetFormula.isSpreadsheet(bundleID: "com.google.Chrome", urlHost: "mail.google.com"))
        // The loose shape still holds in a spreadsheet.
        #expect(SpreadsheetFormula.isFormula(before: "=", beforeIsCut: false, inSpreadsheet: true))
    }
}
