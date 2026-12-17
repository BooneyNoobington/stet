import SwiftUI
import ZadurKit

// MARK: - About Zadur: the version testers quote, and the licences the app must ship with

/// The app's version as testers see it in TestFlight: "1.1.0 (20261214.153200)".
enum AppVersion {
    static var text: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

/// THIRD-PARTY-NOTICES.md, cut into its components. The file is written by
/// scripts/third-party-notices.sh for both apps: a "##" heading starts a group, "###" one more
/// component in it, and a heading such as "## libgit2 (compiled into Zadur mobile) – GPL-2.0 …"
/// gives the name before the brackets and the licence after the dash. Licence texts sit between
/// ``` lines; headings inside them (PCRE's, in libgit2's) are part of the text.
struct Notices: Equatable {
    struct Component: Identifiable, Equatable {
        var name: String
        var licence: String
        var text: String
        var id: String { name }
    }
    struct Group: Identifiable, Equatable {
        var name: String
        var components: [Component]
        var id: String { name }
    }
    var groups: [Group]

    /// Leaves out the groups and components whose heading contains `skipping`, such as the
    /// Mac's updater on the phone.
    static func parse(_ markdown: String, skipping: String) -> Notices {
        var groups: [Group] = []
        var skippingGroup = false
        var current: (heading: String, lines: [String])?

        func finish() {
            guard let entry = current else { return }
            let (heading, lines) = entry
            current = nil
            let text = lines.filter { !$0.hasPrefix("```") }.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !groups.isEmpty else { return }
            let (name, headingLicence) = split(heading)
            var licence = headingLicence
            // "## Yams (…)" has its licence in the line below: "6.0.1 – MIT, https://…".
            if licence.isEmpty, let first = text.components(separatedBy: "\n").first, first.contains(" – ") {
                licence = split(first).licence
            }
            groups[groups.count - 1].components.append(Component(name: name, licence: licence, text: text))
        }

        var inLicenceText = false
        for line in markdown.components(separatedBy: "\n") {
            if line.hasPrefix("```") { inLicenceText.toggle() }
            if inLicenceText || line.hasPrefix("```") {
                current?.lines.append(line)
            } else if line.hasPrefix("## ") {
                finish()
                let heading = String(line.dropFirst(3))
                skippingGroup = heading.contains(skipping)
                if !skippingGroup {
                    groups.append(Group(name: split(heading).name, components: []))
                    current = (heading, [])
                }
            } else if line.hasPrefix("### ") {
                finish()
                let heading = String(line.dropFirst(4))
                if !skippingGroup, !heading.contains(skipping) { current = (heading, []) }
            } else {
                current?.lines.append(line)
            }
        }
        finish()
        return Notices(groups: groups.filter { !$0.components.isEmpty })
    }

    /// "libgit2 (compiled into Zadur mobile) – GPL-2.0 with …" → ("libgit2", "GPL-2.0 with …");
    /// "crelt 1.0.7 – MIT" → ("crelt 1.0.7", "MIT"); "libYAML (…) – MIT, https://…" → ("libYAML", "MIT").
    private static func split(_ heading: String) -> (name: String, licence: String) {
        let parts = heading.components(separatedBy: " – ")
        var name = parts[0]
        if let bracket = name.range(of: " (") { name = String(name[..<bracket.lowerBound]) }
        var licence = parts.dropFirst().joined(separator: " – ")
        if let comma = licence.range(of: ", http") { licence = String(licence[..<comma.lowerBound]) }
        return (name, licence)
    }

    /// The notices shipped inside the app.
    static let bundled: Notices = {
        guard let url = Bundle.main.url(forResource: "THIRD-PARTY-NOTICES", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return Notices(groups: []) }
        return parse(text, skipping: "Mac only")
    }()

    static var zadurLicence: String {
        guard let url = Bundle.main.url(forResource: "LICENSE", withExtension: nil),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }
}

struct AboutSection: View {
    var body: some View {
        Section {
            LabeledContent("Version", value: AppVersion.text)
            NavigationLink("Lizenzen") { LicencesView() }
        } header: {
            Text("Über Zadur")
        } footer: {
            Text("Zadur ist freie Software unter der GNU General Public License, Version 3 oder neuer. Quelltext: github.com/BooneyNoobington/stet")
        }
    }
}

struct LicencesView: View {
    private let notices = Notices.bundled

    var body: some View {
        List {
            Section {
                NavigationLink {
                    LicenceText(title: "Zadur", text: Notices.zadurLicence)
                } label: {
                    LicenceRow(name: "Zadur", licence: "GPL-3.0 oder neuer")
                }
            } footer: {
                Text("Zadur enthält die folgenden Bausteine anderer Projekte, jeden unter seiner eigenen Lizenz.")
            }
            ForEach(notices.groups) { group in
                Section(group.name) {
                    ForEach(group.components) { component in
                        NavigationLink {
                            LicenceText(title: component.name, text: component.text)
                        } label: {
                            LicenceRow(name: component.name, licence: component.licence)
                        }
                    }
                }
            }
        }
        .navigationTitle("Lizenzen")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LicenceRow: View {
    var name: String
    var licence: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name)
            if !licence.isEmpty { Text(licence).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// A licence's full text. Long ones (libgit2's is some 1,500 lines) go paragraph by paragraph,
/// so the screen opens at once.
private struct LicenceText: View {
    var title: String
    var text: String

    var body: some View {
        let paragraphs = text.components(separatedBy: "\n\n")
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph).font(.caption.monospaced())
                }
            }
            .textSelection(.enabled)
            .padding()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
