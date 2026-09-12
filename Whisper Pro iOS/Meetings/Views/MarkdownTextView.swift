import SwiftUI

/// Renders the markdown the summary model produces.
///
/// SwiftUI's own `Text(markdown:)` only understands inline syntax — it drops every
/// heading, bullet and checkbox, which is most of what a meeting note is made of.
/// MarkdownUI (used on macOS) is not linked into the iOS target, so the blocks are
/// split here by hand and each line's inline syntax is handed back to
/// `AttributedString` afterwards.
///
/// Supported: ATX headings, paragraphs, bullet/ordered/checkbox lists (nested),
/// block quotes, fenced code and thematic breaks. Anything else falls through as a
/// paragraph, which is the honest thing to do with syntax we don't render.
struct MarkdownTextView: View {
    private let blocks: [MarkdownBlock]

    init(_ markdown: String) {
        blocks = MarkdownBlockParser.parse(markdown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                view(for: block)
                    // Headings need air above them, but not when one opens the note.
                    .padding(.top, block.opensSection && index > 0 ? 6 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func view(for block: MarkdownBlock) -> some View {
        switch block.content {
        case let .heading(level, text):
            Text(MarkdownInline.attributed(text))
                .font(headingFont(level: level))
                .foregroundStyle(Color.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)

        case let .paragraph(text):
            Text(MarkdownInline.attributed(text))
                .font(.subheadline)
                .foregroundStyle(Color.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

        case let .list(items):
            VStack(alignment: .leading, spacing: 7) {
                ForEach(items) { item in
                    listRow(item)
                }
            }

        case let .quote(text):
            HStack(alignment: .top, spacing: 10) {
                Capsule()
                    .fill(Color.secondary.opacity(0.35))
                    .frame(width: 3)
                    .accessibilityHidden(true)

                Text(MarkdownInline.attributed(text))
                    .font(.subheadline)
                    .italic()
                    .foregroundStyle(Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .fixedSize(horizontal: false, vertical: true)

        case let .code(text):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(Color.primary)
                    .padding(10)
            }
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemFill))
            )

        case .rule:
            Divider()
        }
    }

    private func listRow(_ item: MarkdownListItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            marker(for: item)

            Text(MarkdownInline.attributed(item.text))
                .font(.subheadline)
                .foregroundStyle(Color.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, CGFloat(item.indent) * 16)
    }

    @ViewBuilder
    private func marker(for item: MarkdownListItem) -> some View {
        switch item.marker {
        case .bullet:
            Text(verbatim: "•")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.secondary)
                .frame(minWidth: 12, alignment: .leading)
                .accessibilityHidden(true)

        case let .ordered(number):
            Text(verbatim: "\(number).")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Color.secondary)
                .frame(minWidth: 18, alignment: .leading)
                .accessibilityHidden(true)

        case let .checkbox(isChecked):
            // Read-only: the notes are generated text, not a task list the app owns.
            Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                .font(.subheadline)
                .foregroundStyle(isChecked ? Color.accentColor : Color.secondary)
                .frame(minWidth: 18, alignment: .leading)
                .accessibilityLabel(isChecked ? Text("Done") : Text("Open"))
        }
    }

    /// Three steps is all a meeting note needs; deeper headings share the smallest.
    private func headingFont(level: Int) -> Font {
        switch level {
        case 1: return .title3.weight(.bold)
        case 2: return .headline
        default: return .subheadline.weight(.semibold)
        }
    }
}

// MARK: - Inline syntax

enum MarkdownInline {
    /// Bold, italics, code spans and links, with the line's own whitespace kept —
    /// the full parser would otherwise re-flow the text into its own blocks.
    static func attributed(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

// MARK: - Blocks

struct MarkdownBlock: Identifiable {
    enum Content {
        case heading(level: Int, text: String)
        case paragraph(String)
        case list([MarkdownListItem])
        case quote(String)
        case code(String)
        case rule
    }

    let id: Int
    let content: Content

    /// Headings and rules start a new visual section and get extra space above.
    var opensSection: Bool {
        switch content {
        case .heading, .rule: return true
        default: return false
        }
    }
}

struct MarkdownListItem: Identifiable {
    enum Marker {
        case bullet
        case ordered(Int)
        case checkbox(Bool)
    }

    /// Assigned by the parser once the item is known to belong to the open list.
    var id: Int = 0
    let indent: Int
    let marker: Marker
    var text: String
}

enum MarkdownBlockParser {
    static func parse(_ markdown: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var quote: [String] = []
        var items: [MarkdownListItem] = []
        var nextID = 0

        func makeID() -> Int {
            defer { nextID += 1 }
            return nextID
        }

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(MarkdownBlock(id: makeID(), content: .paragraph(paragraph.joined(separator: " "))))
            paragraph.removeAll()
        }

        func flushQuote() {
            guard !quote.isEmpty else { return }
            blocks.append(MarkdownBlock(id: makeID(), content: .quote(quote.joined(separator: " "))))
            quote.removeAll()
        }

        func flushList() {
            guard !items.isEmpty else { return }
            blocks.append(MarkdownBlock(id: makeID(), content: .list(items)))
            items.removeAll()
        }

        func flushAll() {
            flushParagraph()
            flushQuote()
            flushList()
        }

        let lines = markdown.components(separatedBy: "\n")
        var index = 0

        while index < lines.count {
            let raw = lines[index].replacingOccurrences(of: "\t", with: "    ")
            let trimmed = raw.trimmingCharacters(in: .whitespaces)

            if isFence(trimmed) {
                flushAll()
                var body: [String] = []
                index += 1
                while index < lines.count, !isFence(lines[index].trimmingCharacters(in: .whitespaces)) {
                    body.append(lines[index])
                    index += 1
                }
                blocks.append(MarkdownBlock(id: makeID(), content: .code(body.joined(separator: "\n"))))
                index += 1 // step over the closing fence (or past the end)
                continue
            }

            if trimmed.isEmpty {
                flushAll()
                index += 1
                continue
            }

            if isRule(trimmed) {
                flushAll()
                blocks.append(MarkdownBlock(id: makeID(), content: .rule))
                index += 1
                continue
            }

            if let heading = heading(from: trimmed) {
                flushAll()
                blocks.append(MarkdownBlock(id: makeID(), content: .heading(level: heading.level, text: heading.text)))
                index += 1
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                flushList()
                quote.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
                index += 1
                continue
            }

            let indentSpaces = raw.prefix { $0 == " " }.count
            if var item = listItem(from: trimmed, indentSpaces: indentSpaces) {
                flushParagraph()
                flushQuote()
                item.id = makeID()
                items.append(item)
                index += 1
                continue
            }

            // An indented plain line under an open list continues its last item.
            if !items.isEmpty, indentSpaces >= 2 {
                items[items.count - 1].text += " " + trimmed
                index += 1
                continue
            }

            flushQuote()
            flushList()
            paragraph.append(trimmed)
            index += 1
        }

        flushAll()
        return blocks
    }

    private static func isFence(_ line: String) -> Bool {
        line.hasPrefix("```") || line.hasPrefix("~~~")
    }

    private static func isRule(_ line: String) -> Bool {
        let stripped = line.replacingOccurrences(of: " ", with: "")
        guard stripped.count >= 3 else { return false }
        return stripped.allSatisfy { $0 == "-" } || stripped.allSatisfy { $0 == "*" } || stripped.allSatisfy { $0 == "_" }
    }

    private static func heading(from line: String) -> (level: Int, text: String)? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = String(line.dropFirst(hashes))
        guard rest.isEmpty || rest.hasPrefix(" ") else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (hashes, text)
    }

    private static func listItem(from line: String, indentSpaces: Int) -> MarkdownListItem? {
        // Two spaces per level is the common nesting in generated notes; deeper than
        // three levels stops indenting rather than marching off the screen.
        let indent = min(indentSpaces / 2, 3)

        for bullet in ["- ", "* ", "+ "] where line.hasPrefix(bullet) {
            let rest = String(line.dropFirst(bullet.count)).trimmingCharacters(in: .whitespaces)
            if let checkbox = checkbox(from: rest) {
                return MarkdownListItem(indent: indent, marker: .checkbox(checkbox.isChecked), text: checkbox.text)
            }
            return MarkdownListItem(indent: indent, marker: .bullet, text: rest)
        }

        let digits = line.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3 {
            let afterDigits = line.dropFirst(digits.count)
            if let separator = afterDigits.first, separator == "." || separator == ")" {
                let rest = String(afterDigits.dropFirst()).trimmingCharacters(in: .whitespaces)
                guard !rest.isEmpty else { return nil }
                return MarkdownListItem(indent: indent, marker: .ordered(Int(digits) ?? 1), text: rest)
            }
        }

        return nil
    }

    private static func checkbox(from text: String) -> (isChecked: Bool, text: String)? {
        let lowercased = text.lowercased()
        for (prefix, isChecked) in [("[ ]", false), ("[x]", true)] where lowercased.hasPrefix(prefix) {
            return (isChecked, String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces))
        }
        return nil
    }
}
