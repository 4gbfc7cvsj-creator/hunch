import HunchCore
import SwiftUI

/// "What's new" after an update: each new version's bullets, newest first.
struct WhatsNewSheet: View {
    let entries: [WhatsNew.Entry]
    let onContinue: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("What's new in Hunch")
                .font(.title2.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(entries, id: \.version) { entry in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(entry.version).font(.headline)
                                Text(Self.dateText(entry.date))
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            ForEach(entry.bullets, id: \.self) { bullet in
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text("•").foregroundStyle(.secondary)
                                    Text(Self.markdown(bullet))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Link("Earlier versions", destination: WhatsNew.updatesPage)
                Spacer()
                Button("Continue", action: onContinue)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .frame(minHeight: 260, maxHeight: 520)
    }

    static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text)) ?? AttributedString(text)
    }

    /// "2026-11-30" → "November 30, 2026"; anything else as given.
    static func dateText(_ ymd: String) -> String {
        let parse = DateFormatter()
        parse.locale = Locale(identifier: "en_US_POSIX")
        parse.dateFormat = "yyyy-MM-dd"
        guard let date = parse.date(from: ymd) else { return ymd }
        return date.formatted(date: .long, time: .omitted)
    }
}
