import SwiftUI

/// About, at the bottom of the Settings sidebar: a grey "About" with an info icon. Like `InfoTip`,
/// the pointer on it shows the version and credits in a popover and a click keeps it open (so its
/// License notices button can be clicked). A search result for About opens it too.
struct AboutFooter: View {
    @State private var showing = false
    @State private var pinned = false
    @State private var showingNotices = false
    private let jump = SettingsJump.shared

    var body: some View {
        HStack {
            Button {
                pinned = !showing || !pinned
                showing = pinned
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "info.circle")
                    Text("About")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .onHover { inside in
                if inside { showing = true } else if !pinned { showing = false }
            }
            .popover(isPresented: Binding(get: { showing },
                                          set: { showing = $0; if !$0 { pinned = false } }),
                     arrowEdge: .trailing) {
                AboutContent(showNotices: {
                    showing = false
                    pinned = false
                    showingNotices = true
                })
            }
            .accessibilityLabel("About Hunch")
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .onAppear(perform: takeRequest)
        .onChange(of: jump.showAbout) { takeRequest() }
        .sheet(isPresented: $showingNotices) { NoticesSheet() }
    }

    private func takeRequest() {
        guard jump.showAbout else { return }
        jump.showAbout = false
        pinned = true
        showing = true
    }
}

/// The About popover: version and credits for the third-party data Hunch ships.
private struct AboutContent: View {
    var showNotices: () -> Void

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Hunch").font(.headline)
                Text("Version \(version)").foregroundStyle(.secondary).textSelection(.enabled)
                    .searchAnchor("about.version")
            }
            Divider()
            Text("Acknowledgements").font(.subheadline.weight(.semibold))
            Text("Hunch's list of common English words, which keeps everyday words from being learned, "
                 + "is built from these word lists:")
            credit("12dicts", "by Alan Beale, public domain. Frequency bands for everyday words.")
            credit("AGID", "by Kevin Atkinson. Plurals and verb forms (uses WordNet 1.6, Princeton University).")
            credit("SCOWL", "by Kevin Atkinson. Keeps only ordinary lowercase words.")
            Text("Hunch's list of first names and places, which autocorrect leaves as typed, is built from:")
                .padding(.top, 4)
            credit("GeoNames", "geonames.org, CC BY 4.0. Cities, countries and regions.")
            credit("Baby names", "US Social Security Administration (public domain); Office for National "
                   + "Statistics, England and Wales (Open Government Licence v3.0); Statistics Canada "
                   + "(Open Government Licence – Canada).")
            credit("Wikidata", "CC0. First names by country.")
            Button("License Notices…", action: showNotices)
                .searchAnchor("about.licenses")
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 320, alignment: .leading)
        .padding(14)
    }

    private func credit(_ name: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).fontWeight(.medium)
            Text(detail).foregroundStyle(.secondary)
        }
    }
}

/// The full THIRD-PARTY-NOTICES.md from the app bundle.
private struct NoticesSheet: View {
    @Environment(\.dismiss) private var dismiss

    private var text: String {
        guard let url = Bundle.main.url(forResource: "THIRD-PARTY-NOTICES", withExtension: "md"),
              let s = try? String(contentsOf: url, encoding: .utf8) else {
            return "THIRD-PARTY-NOTICES.md is missing from this build."
        }
        return s
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Text(text)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 640, height: 520)
    }
}
