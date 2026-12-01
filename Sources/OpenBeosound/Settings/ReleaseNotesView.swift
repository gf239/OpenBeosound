import Foundation
import SwiftUI

/// The bundled CHANGELOG.md, which the build copies into the app. Kept in the repository so the
/// notes are versioned with the code and cannot drift from what shipped.
struct ReleaseNotesView: View {
    private struct Group: Identifiable {
        let id = UUID()
        let name: String         // "Features" / "Fixes"; empty for bullets that sit under no heading
        let lines: [String]
    }
    private struct Section: Identifiable {
        let id = UUID()
        let title: String        // "1.0.0 — 2026-11-21"
        let version: String      // "1.0.0"
        let groups: [Group]
    }

    // Parsed once per launch, not per init: aboutPane builds a fresh ReleaseNotesView() on every
    // SettingsView body evaluation, which happens on every publish from any of its five observed
    // objects — far more often than the About tab is even visible.
    private static let sections: [Section] = load()
    private var sections: [Section] { Self.sections }

    var body: some View {
        CardBox(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Release notes").font(Theme.heading(14)).foregroundStyle(Theme.ink)
                if sections.isEmpty {
                    Text("No release notes were bundled with this build.")
                        .font(Theme.body(12)).foregroundStyle(Theme.muted)
                }
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(section.title).font(Theme.body(12, weight: .semibold)).foregroundStyle(Theme.ink)
                            if section.version == Version.short {
                                Text("this build").font(Theme.body(10, weight: .semibold))
                                    .foregroundStyle(Theme.oliveText)
                                    .padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(Theme.oliveLight).clipShape(Capsule())
                            }
                        }
                        ForEach(section.groups) { group in
                            if !group.name.isEmpty {
                                Text(group.name.uppercased())
                                    .font(Theme.body(10, weight: .semibold))
                                    .foregroundStyle(group.name == "Fixes" ? Theme.terraText : Theme.oliveText)
                                    .padding(.top, 2)
                            }
                            ForEach(Array(group.lines.enumerated()), id: \.offset) { _, line in
                                HStack(alignment: .top, spacing: 6) {
                                    Text("•").foregroundStyle(group.name == "Fixes" ? Theme.terra : Theme.olive)
                                    Text(line).foregroundStyle(Theme.ink)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .font(Theme.body(12))
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    /// Minimal parse of the changelog: "## " starts a version, "### " starts a group inside it
    /// (Features, Fixes), "- " is a bullet. The intro above the first version is skipped.
    private static func load() -> [Section] {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var result: [Section] = []
        var title: String?
        var groups: [Group] = []
        var groupName = ""
        var lines: [String] = []
        func flushGroup() {
            if !lines.isEmpty { groups.append(Group(name: groupName, lines: lines)) }
            lines = []
        }
        func flushSection() {
            flushGroup()
            if let t = title {
                let version = t.split(separator: " ").first.map(String.init) ?? t
                result.append(Section(title: t, version: version, groups: groups))
            }
            title = nil; groups = []; groupName = ""
        }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                flushSection()
                title = String(line.dropFirst(3))
            } else if line.hasPrefix("### "), title != nil {
                flushGroup()
                groupName = String(line.dropFirst(4))
            } else if line.hasPrefix("- "), title != nil {
                lines.append(String(line.dropFirst(2)))
            } else if !line.isEmpty, !line.hasPrefix("#"), title != nil {
                lines.append(line)
            }
        }
        flushSection()
        return result
    }
}
