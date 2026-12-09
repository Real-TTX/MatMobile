import MatKit
import SwiftUI
import UIKit

/// The colour of a mark of the parser in the text (as MatDo's editor marks them).
enum MarkColor {
    static func of(_ kind: TokenKind) -> UIColor {
        switch kind {
        case .date, .time, .recurrence: return .systemGreen
        case .project, .section: return .systemBlue
        case .label: return .systemPurple
        case .priority: return .systemOrange
        case .deadline: return .systemRed
        case .description: return .systemGray
        }
    }
}

/// The quick add: one line read as a task – the parts the parser found are marked in the text and shown as chips below. A ThixCloud list reads it with
/// the parser of the app; a MatDo list asks MatDo (`parse`, a moment after typing; offline the app's parser stands in) and adds through MatDo.
struct QuickAddView: View {
    let store: ListStore
    let defaults: QuickDefaults
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var preview = ParsePreview(ParseResult())
    @State private var serverPreview: (text: String, preview: ParsePreview)?
    @State private var added = 0

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                MarkedTextView(text: $text, marks: shown.marks, placeholder: String(localized: "e.g. Call mum tomorrow at 5pm #Family @phone p1"), onSubmit: add)
                    .frame(minHeight: 44, maxHeight: 140)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
                    .accessibilityIdentifier("quickText")

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(chips, id: \.text) { chip in
                            HStack(spacing: 4) {
                                Image(systemName: chip.icon)
                                Text(chip.text)
                                    .lineLimit(1)
                            }
                            .font(.subheadline)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color(chip.color).opacity(0.15)))
                            .foregroundStyle(Color(chip.color))
                        }
                    }
                }
                .accessibilityIdentifier("chips")

                if added > 0 {
                    Label(String(localized: "Added – type the next one or close."), systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.green)
                }

                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle(String(localized: "New task"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(added > 0 ? String(localized: "Done") : String(localized: "Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add", action: add)
                        .fontWeight(.semibold)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("addTask")
                }
            }
            .onChange(of: text) { _, value in
                preview = ParsePreview(store.localParse(value))
            }
            .task(id: text) {
                // MatDo reads it as MatDo will (its keywords and parser are the truth there)
                guard !store.isCloud, !text.isEmpty else { return }
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { return }
                let current = text
                if let answer = await store.serverParse(current), current == text {
                    serverPreview = (current, answer)
                }
            }
        }
        .presentationDetents([.height(300), .large])
    }

    /// MatDo's reading while it belongs to this text, else the app's.
    private var shown: ParsePreview {
        if let serverPreview, serverPreview.text == text {
            return serverPreview.preview
        }

        return preview
    }

    private struct ChipItem {
        let icon: String
        let text: String
        let color: UIColor
    }

    private var chips: [ChipItem] {
        let p = shown
        var out: [ChipItem] = []
        let today = LocalDate.today()
        if let due = p.dueDate ?? defaults.dueDate {
            var text = DayText.short(due, today: today)
            if let time = p.dueTime {
                text += " " + DayText.time(time)
            }

            out.append(ChipItem(icon: "calendar", text: text, color: .systemGreen))
        }

        if let rule = p.recurrence {
            out.append(ChipItem(icon: "repeat", text: RecurrenceText.describe(rule), color: .systemGreen))
        }

        let projectName = p.projectName ?? defaults.projectId.flatMap { store.index.projectsByID[$0] }.map { $0.isInbox ? String(localized: "Inbox") : $0.name }
            ?? String(localized: "Inbox")
        out.append(ChipItem(icon: "folder", text: projectName + (p.sectionName.map { " / " + $0 } ?? ""), color: .systemBlue))
        for label in p.labels {
            out.append(ChipItem(icon: "tag", text: "@" + label, color: .systemPurple))
        }

        for id in defaults.labelIds {
            if let label = store.index.labelsByID[id], !p.labels.contains(where: { $0.caseInsensitiveCompare(label.name) == .orderedSame }) {
                out.append(ChipItem(icon: "tag", text: "@" + label.name, color: .systemPurple))
            }
        }

        if let priority = p.priority, priority < 4 {
            out.append(ChipItem(icon: "flag.fill", text: "P\(priority)", color: .systemOrange))
        }

        if let deadline = p.deadline {
            out.append(ChipItem(icon: "flag.checkered", text: DayText.short(deadline, today: today), color: .systemRed))
        }

        if p.description != nil {
            out.append(ChipItem(icon: "text.alignleft", text: String(localized: "Description"), color: .systemGray))
        }

        return out
    }

    private func add() {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        store.quickAdd(value, defaults: defaults)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        text = ""
        serverPreview = nil
        added += 1
    }
}

/// A text field that shows the marks of the parser behind the text (UITextView: SwiftUI's TextField has no attributed text on iOS 17). Return adds.
struct MarkedTextView: UIViewRepresentable {
    @Binding var text: String
    let marks: [ParsePreview.Mark]
    let placeholder: String
    let onSubmit: () -> Void

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.returnKeyType = .done
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = true
        view.autocorrectionType = .default
        view.accessibilityIdentifier = "quickText"
        let label = UILabel()
        label.text = placeholder
        label.font = .preferredFont(forTextStyle: .body)
        label.textColor = .placeholderText
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        label.tag = 99
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: view.topAnchor),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            label.widthAnchor.constraint(equalTo: view.widthAnchor),
        ])
        DispatchQueue.main.async { view.becomeFirstResponder() }
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let styled = Self.styled(text, marks: marks)
        if view.attributedText.string != text || !view.attributedText.isEqual(to: styled) {
            let selection = view.selectedRange
            view.attributedText = styled
            if selection.location + selection.length <= (text as NSString).length {
                view.selectedRange = selection
            }
        }

        view.viewWithTag(99)?.isHidden = !text.isEmpty
    }

    static func styled(_ text: String, marks: [ParsePreview.Mark]) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label])
        let length = (text as NSString).length
        for mark in marks where mark.start >= 0 && mark.start + mark.length <= length {
            let range = NSRange(location: mark.start, length: mark.length)
            result.addAttribute(.backgroundColor, value: MarkColor.of(mark.kind).withAlphaComponent(0.22), range: range)
            result.addAttribute(.foregroundColor, value: MarkColor.of(mark.kind), range: range)
        }

        return result
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: MarkedTextView

        init(_ parent: MarkedTextView) {
            self.parent = parent
        }

        func textViewDidChange(_ view: UITextView) {
            parent.text = view.text
            view.viewWithTag(99)?.isHidden = !view.text.isEmpty
        }

        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if text == "\n" {
                parent.onSubmit()
                return false
            }

            return true
        }
    }
}
