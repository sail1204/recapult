import SwiftUI

// MARK: - MarkdownText
// Pure SwiftUI block-level markdown renderer. No WKWebView, no height math.
// Handles: headings, bold, italic, bullet/numbered lists, blockquotes, paragraphs.

struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(parse(text), id: \.id) { block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Block rendering

    @ViewBuilder
    private func blockView(_ block: Block) -> some View {
        switch block.kind {
        case .h1:
            inlineText(block.content).font(.title2.bold())
        case .h2:
            inlineText(block.content).font(.title3.bold())
        case .h3:
            inlineText(block.content).font(.headline)
        case .h4:
            inlineText(block.content).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        case .bullet(let depth):
            HStack(alignment: .top, spacing: 6) {
                Text("•")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.leading, CGFloat(depth) * 12)
                inlineText(block.content).font(.subheadline)
            }
        case .numbered(let n):
            HStack(alignment: .top, spacing: 6) {
                Text("\(n).")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 20, alignment: .trailing)
                inlineText(block.content).font(.subheadline)
            }
        case .blockquote:
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(DS.accent)
                    .frame(width: 3)
                inlineText(block.content).font(.subheadline).foregroundStyle(.secondary)
            }
        case .hr:
            Divider()
        case .paragraph:
            inlineText(block.content).font(.subheadline)
        }
    }

    // MARK: - Inline formatting via AttributedString

    private func inlineText(_ raw: String) -> Text {
        if let attr = try? AttributedString(
            markdown: raw,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attr)
        }
        return Text(raw)
    }

    // MARK: - Block parser

    private func parse(_ input: String) -> [Block] {
        var blocks: [Block] = []
        var numberedCounter: [Int: Int] = [:]

        for raw in input.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("#### ") { blocks.append(.init(.h4, String(line.dropFirst(5)))); continue }
            if line.hasPrefix("### ")  { blocks.append(.init(.h3, String(line.dropFirst(4)))); continue }
            if line.hasPrefix("## ")   { blocks.append(.init(.h2, String(line.dropFirst(3)))); continue }
            if line.hasPrefix("# ")    { blocks.append(.init(.h1, String(line.dropFirst(2)))); continue }

            if line == "---" || line == "***" || line == "___" {
                blocks.append(.init(.hr, "")); continue
            }

            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                let depth = raw.prefix(while: { $0 == " " }).count / 2
                blocks.append(.init(.bullet(depth), String(line.dropFirst(2)))); continue
            }

            if let match = line.range(of: #"^(\d+)\.\s+"#, options: .regularExpression) {
                let numStr = String(line[match].filter(\.isNumber))
                let n = Int(numStr) ?? 1
                blocks.append(.init(.numbered(n), String(line[match.upperBound...]))); continue
            }

            if line.hasPrefix("> ") {
                blocks.append(.init(.blockquote, String(line.dropFirst(2)))); continue
            }

            blocks.append(.init(.paragraph, line))
        }
        return blocks
    }

    // MARK: - Block model

    private struct Block: Identifiable {
        let id = UUID()
        let kind: Kind
        let content: String

        init(_ kind: Kind, _ content: String) {
            self.kind = kind
            self.content = content
        }

        enum Kind {
            case h1, h2, h3, h4
            case bullet(Int)
            case numbered(Int)
            case blockquote
            case hr
            case paragraph
        }
    }
}
