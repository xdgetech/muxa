import Foundation
import Testing

@testable import MuxaSession

struct MessageBlocksTests {
    private func plain(_ spans: [MessageBlock.Span]) -> String { spans.map(\.text).joined() }

    private func outline(_ markdown: String) -> [String] {
        MessageBlock.parse(markdown).map { block in
            let mark = switch block.marker {
            case .bullet: "*"
            case .number(let n): "\(n)."
            case nil: "-"
            }
            let text = switch block.kind {
            case .paragraph(let spans): "p \(plain(spans))"
            case .heading(let level, let spans): "h\(level) \(plain(spans))"
            case .code(let code): "code \(code)"
            case .table(let rows, _, _): "table " + rows.map { $0.map(plain).joined(separator: "|") }.joined(separator: "/")
            case .rule: "rule"
            }
            return "\(block.quoted ? ">" : "")\(block.depth)\(mark) \(text)"
        }
    }

    @Test func blocksKeepTheirOrderAndLists() {
        let text = "# Head\n\nOne **two**\nthree\n\n- a\n- b\n  1. c\n  2. d\n\n  more of b\n\n> said\n\n---\n\nEnd"
        #expect(outline(text) == [
            "0- h1 Head", "0- p One two three", "1* p a", "1* p b", "21. p c", "22. p d", "1- p more of b", ">0- p said", "0- rule", "0- p End",
        ])
    }

    @Test func codeKeepsItsIndentAndEmptyLines() {
        #expect(outline("```py\ndef f():\n    if 日本:\n\n\treturn 1\n```") == ["0- code def f():\n    if 日本:\n\n\treturn 1"])
        #expect(outline("```\n\n```\n\nx").last == "0- p x")
    }

    @Test func anEmptyCellKeepsItsColumn() {
        let blocks = MessageBlock.parse("Before\n\n| A | B | C |\n|---|:-:|--:|\n| 1 |  | **3** |\n|  | 2 |  |\n\nAfter")
        guard case .table(let rows, let columns, let source) = blocks[1].kind else { return #expect(Bool(false), "no table") }
        #expect(rows.map { $0.map(plain) } == [["A", "B", "C"], ["1", "", "3"], ["", "2", ""]])
        #expect(columns == [.left, .center, .right])
        #expect(source == "| A | B | C |\n|---|:-:|--:|\n| 1 |  | **3** |\n|  | 2 |  |")
    }

    @Test func onlyWebLinksOpen() {
        guard case .paragraph(let spans) = MessageBlock.parse("[a](https://a.b) [b](file:///etc) https://c.d ![pic](https://e.f/g.png)")[0].kind else {
            return #expect(Bool(false), "no paragraph")
        }
        #expect(spans.filter(\.isLink).map(\.text) == ["a", "b", "https://c.d"])
        #expect(spans.compactMap(\.url?.absoluteString) == ["https://a.b", "https://c.d"])
        #expect(plain(spans).hasSuffix(" pic"), "an image is its text")
    }

    @Test func htmlStaysAsItsSource() {
        #expect(outline("A Vec<String> here\n\n<div>hi</div>\n\nEnd") == ["0- p A Vec<String> here", "0- p <div>hi</div>", "0- p End"])
    }

    @Test func listItemsCopyWithoutEmptyLinesBetween() {
        let blocks = MessageBlock.parse("Intro\n\n- a\n  - b\n- c\n\nEnd")
        #expect(zip(blocks, blocks.dropFirst()).map { $0.breaks(before: $1) } == [2, 1, 1, 2])
    }
}
