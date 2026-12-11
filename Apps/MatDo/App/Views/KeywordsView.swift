import MatKit
import SwiftUI

extension KeywordKind {
    /// The name of the kind, as MatDo's page of the keywords.
    var title: String {
        switch self {
        case .project: return String(localized: "Project")
        case .label: return String(localized: "Label")
        case .priority: return String(localized: "Priority")
        case .section: return String(localized: "Section")
        case .deadline: return String(localized: "Deadline")
        case .description: return String(localized: "Description")
        }
    }

    var example: String {
        switch self {
        case .project: return String(localized: "“Projekt EIMER” = #EIMER")
        case .label: return String(localized: "“Label Einkauf” = @Einkauf")
        case .priority: return String(localized: "“Priorität 1” or “Priorität hoch” = p1")
        case .section: return String(localized: "“Abschnitt Planung” = /Planung")
        case .deadline: return String(localized: "“Frist Freitag” = {Freitag}")
        case .description: return String(localized: "“Beschreibung …” – the rest is the description")
        }
    }
}

/// The keywords of a list (MatDo's Einstellungen › Schlüsselwörter): words the quick add reads as a kind, e.g. "Projekt EIMER". A list on this iPhone
/// changes them here (with the sync of ThixCloud: those of the account, ThixDo reads them too); a MatDo list shows MatDo's – they are changed in its
/// web. "Try it" reads a line with them.
struct KeywordsView: View {
    let store: ListStore
    @Environment(\.openURL) private var openURL
    @State private var words: [KeywordKind: [String]] = [:]
    @State private var adding: [KeywordKind: String] = [:]
    @State private var trial = ""

    var body: some View {
        let editable = store.keepsRecords
        Form {
            Section {
                TextField("Try it, e.g. Projekt Haus Fenster putzen morgen", text: $trial, axis: .vertical)
                    .accessibilityIdentifier("tryKeywords")
                if !trial.trimmingCharacters(in: .whitespaces).isEmpty {
                    let result = store.localParse(trial)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(result.title.isEmpty ? trial : result.title)
                            .font(.headline)
                        Text(describe(result))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Try it")
            }

            ForEach(KeywordKind.allCases, id: \.self) { kind in
                Section {
                    ForEach(words[kind] ?? [], id: \.self) { word in
                        Text(word)
                    }
                    .onDelete(perform: editable ? { offsets in
                        words[kind, default: []].remove(atOffsets: offsets)
                        store.setKeywords(words)
                    } : nil)

                    if editable {
                        HStack {
                            TextField("New word", text: Binding(get: { adding[kind] ?? "" }, set: { adding[kind] = $0 }))
                                .onSubmit { add(kind) }
                            Button("Add") { add(kind) }
                                .disabled((adding[kind] ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                } header: {
                    Text(kind.title)
                } footer: {
                    Text(kind.example)
                }
            }

            if !editable {
                Section {
                    if let server = store.connection.serverURL {
                        Button("Change them in MatDo") {
                            openURL(server.appendingPathComponent("Account").appendingPathComponent("Keywords"))
                        }
                    }
                } footer: {
                    Text("MatDo keeps the keywords of your account: change them in its web under Settings › Keywords.")
                }
            }
        }
        .matReadableWidth()
        .navigationTitle(String(localized: "Keywords"))
        .onAppear { words = store.data.settings?.keywords ?? [:] }
    }

    private func add(_ kind: KeywordKind) {
        let word = (adding[kind] ?? "").trimmingCharacters(in: .whitespaces)
        guard !word.isEmpty, !(words[kind] ?? []).contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) else { return }
        words[kind, default: []].append(word)
        adding[kind] = ""
        store.setKeywords(words)
    }

    private func describe(_ result: ParseResult) -> String {
        var parts: [String] = []
        if let project = result.project { parts.append("#" + project) }
        if let section = result.section { parts.append("/" + section) }
        parts += result.labels.map { "@" + $0 }
        if let priority = result.priority { parts.append("p\(priority)") }
        if let due = result.dueDate {
            parts.append(DayText.short(due) + (result.dueTime.map { " " + DayText.time($0) } ?? ""))
        }

        if let deadline = result.deadline { parts.append("{" + DayText.short(deadline) + "}") }
        if let description = result.description { parts.append("“" + description + "”") }
        return parts.isEmpty ? String(localized: "Nothing recognised") : parts.joined(separator: " · ")
    }
}
