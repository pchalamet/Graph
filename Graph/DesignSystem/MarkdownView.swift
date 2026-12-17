import SwiftUI

/// Foundation parses the source locally. Never load repository HTML, images or custom URL schemes.
struct MarkdownDocument: Sendable {
    static let enabledKey = "markdown.render"
    static let maxBytes = 512 * 1024

    struct Block: Sendable {
        var text: AttributedString
        var heading: Int?
        var code = false
        var mermaid = false
        var divider = false
        var quoted = false
        var depth = 0
        var marker: String?
        var table: [[AttributedString]] = []
    }

    var blocks: [Block] = []

    init?(_ source: String, inline: Bool = false, highlight: Bool = true) {
        guard !source.isEmpty, source.utf8.count <= Self.maxBytes,
              let parsed = try? AttributedString(markdown: source, options: .init(
                interpretedSyntax: inline ? .inlineOnlyPreservingWhitespace : .full,
                failurePolicy: .returnPartiallyParsedIfPossible)) else { return nil }

        // Each live Mermaid render uses an isolated WebKit document.
        var remainingDiagrams = 8
        var lastItem: Int?
        var lastTable: Int?
        var lastRow: Int?
        for (intent, range) in parsed.runs[\.presentationIntent] {
            guard !Task.isCancelled, blocks.count < 5000 else { return nil }
            let components = intent?.components ?? []
            var text = AttributedString(parsed[range])
            text.presentationIntent = nil
            // Keep wrapped commit messages and Git trailers on their original lines.
            for run in text.runs.reversed() {
                if run.inlinePresentationIntent?.contains(.softBreak) == true {
                    text.replaceSubrange(run.range, with: AttributedString("\n"))
                    continue
                }
                if let url = run.link, !["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                    text[run.range].link = nil
                }
                if run.imageURL != nil { text[run.range].imageURL = nil }
            }
            if !inline && components.isEmpty { continue } // Raw HTML block
            var block = Block(text: text)
            var item: Int?
            var ordinal = 0
            var row: Int?
            var table: Int?
            for component in components {
                switch component.kind {
                case .header(let level): block.heading = level
                case .codeBlock(let language):
                    block.code = true
                    if block.text.characters.last == "\n" { block.text.characters.removeLast() }
                    let label = language?.split(whereSeparator: \.isWhitespace).first?.lowercased()
                    if label == "mermaid", remainingDiagrams > 0 {
                        block.mermaid = true
                        remainingDiagrams -= 1
                    } else if highlight {
                        Self.highlightJSON(&block.text, language: label)
                    }
                case .thematicBreak: block.divider = true
                case .blockQuote: block.quoted = true
                case .listItem(let number):
                    if item == nil { item = component.identity; ordinal = number }
                    block.depth += 1
                case .orderedList, .unorderedList:
                    if block.depth == 1, item != lastItem {
                        block.marker = component.kind == .orderedList ? "\(ordinal)." : "•"
                    }
                case .table: table = component.identity
                case .tableRow, .tableHeaderRow: row = component.identity
                default: break
                }
            }
            lastItem = item
            if let table, let row {
                if table != lastTable { blocks.append(Block(text: "")); lastTable = table }
                let index = blocks.count - 1
                if row != lastRow { blocks[index].table.append([]); lastRow = row }
                let line = blocks[index].table.count - 1
                blocks[index].table[line].append(text)
            } else {
                blocks.append(block)
            }
        }
        if blocks.isEmpty { return nil }
    }

    private static func highlightJSON(_ text: inout AttributedString, language: String?) {
        let source = String(text.characters)
        if let language {
            guard SyntaxLanguage.named(language) == .json else { return }
        } else {
            // Unlabelled fences must be valid JSON objects or arrays.
            guard let first = source.first(where: { !$0.isWhitespace }), first == "{" || first == "[",
                  (try? JSONSerialization.jsonObject(with: Data(source.utf8))) != nil else { return }
        }
        let lines = source.components(separatedBy: "\n")
        guard let rows = TreeSitterHighlighter.shared.highlight(lines: lines, language: .json) else { return }
        var offset = 0
        for (line, spans) in zip(lines, rows) {
            guard !Task.isCancelled else { return }
            for span in spans {
                let range = NSRange(location: offset + span.start, length: span.length)
                if let color = Palette.syntaxNSColor(span.token), let indices = Range(range, in: text) {
                    text[indices].foregroundColor = Color(nsColor: color)
                }
            }
            offset += line.utf16.count + 1
        }
    }
}

struct MarkdownView: View {
    let source: String
    var inline = false
    @AppStorage(SyntaxSettings.enabledKey) private var highlight = true
    @State private var document: MarkdownDocument?

    private struct ParseKey: Equatable {
        let source: String
        let inline: Bool
        let highlight: Bool
    }

    var body: some View {
        Group {
            if let document {
                MarkdownContent(document: document)
            } else {
                Text(verbatim: source)
            }
        }
        .textSelection(.enabled)
        .task(id: ParseKey(source: source, inline: inline, highlight: highlight)) {
            document = nil
            let result = await Self.parse(source, inline: inline, highlight: highlight)
            guard !Task.isCancelled else { return }
            document = result
        }
    }

    @concurrent private static func parse(_ source: String, inline: Bool, highlight: Bool) async -> MarkdownDocument? {
        MarkdownDocument(source, inline: inline, highlight: highlight)
    }
}

struct MarkdownContent: View {
    let document: MarkdownDocument

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 7) {
            ForEach(document.blocks.indices, id: \.self) { index in
                blockView(document.blocks[index])
            }
        }
    }

    @ViewBuilder private func blockView(_ block: MarkdownDocument.Block) -> some View {
        HStack(alignment: .top, spacing: 6) {
            if block.depth > 0 {
                Text(block.marker ?? "").monospacedDigit().frame(minWidth: 16, alignment: .trailing)
            }
            if block.divider {
                Divider()
            } else if !block.table.isEmpty {
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        ForEach(block.table.indices, id: \.self) { row in
                            GridRow {
                                ForEach(block.table[row].indices, id: \.self) { col in
                                    Text(block.table[row][col]).fontWeight(row == 0 ? .semibold : .regular)
                                }
                            }
                            Divider().gridCellUnsizedAxes(.horizontal)
                        }
                    }
                }
            } else if block.mermaid {
                MermaidDiagram(source: String(block.text.characters)).id(block.text)
            } else if block.code {
                Text(block.text).appFont(.control, design: .monospaced)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
            } else if let level = block.heading {
                Text(block.text).appFont(level == 1 ? .title : level == 2 ? .heading : .subtitle, .bold)
                    .accessibilityAddTraits(.isHeader)
            } else {
                Text(block.text)
            }
        }
        .padding(.leading, CGFloat(max(0, block.depth - 1)) * 14)
        .padding(.leading, block.quoted ? 10 : 0)
        .overlay(alignment: .leading) {
            if block.quoted { Capsule().fill(.secondary.opacity(0.5)).frame(width: 3) }
        }
    }
}

struct CommitMarkdownPreview: View {
    let summary: String
    let details: String
    @State private var presented = false

    var body: some View {
        Button { presented.toggle() } label: { Label("Preview Markdown", systemImage: "eye") }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            .help("Preview Markdown")
            .disabled(summary.isEmpty && details.isEmpty)
            .popover(isPresented: $presented) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        MarkdownView(source: summary, inline: true).appFont(.subtitle, .semibold)
                        MarkdownView(source: details).appFont(.row)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .frame(width: 400, height: 240)
            }
    }
}
