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
            case .image(let image): "image \(image.alt)|\(image.path)"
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

    @Test func anImageOnTheHostIsABlockWhereItIsWritten() {
        #expect(outline("See ![A](./Output/a.png) and\n![](b.png)") == ["0- p See", "0- image A|./Output/a.png", "0- p and", "0- image |b.png"])
        #expect(outline("![比較](出力/板.png)") == ["0- image 比較|%E5%87%BA%E5%8A%9B/%E6%9D%BF.png"])
        #expect(outline("- one ![A](a.png)\n- ![B](b.png)\n- three") == ["1* p one", "1- image A|a.png", "1* image B|b.png", "1* p three"])
    }

    @Test func theImagesOfATableComeAfterIt() {
        #expect(outline("| A | B |\n|---|---|\n| ![one](1.png) | ![two](2.png) |\n\nEnd") == [
            "0- table A|B/one|two", "0- image one|1.png", "0- image two|2.png", "0- p End",
        ])
        #expect(outline("# Head ![A](a.png)") == ["0- h1 Head A", "0- image A|a.png"])
    }

    @Test func anImageOnTheWebOrInTheTextIsOnlyItsText() {
        #expect(outline("![web](https://e.f/g.png) ![data](data:image/png;base64,AAAA) ![app](muxa://x)") == ["0- p web data app"])
        #expect(outline("`![a](b.png)`\n\n```\n![a](b.png)\n```") == ["0- p ![a](b.png)", "0- code ![a](b.png)"])
    }

    @Test func htmlStaysAsItsSource() {
        #expect(outline("A Vec<String> here\n\n<div>hi</div>\n\nEnd") == ["0- p A Vec<String> here", "0- p <div>hi</div>", "0- p End"])
    }

    @Test func listItemsCopyWithoutEmptyLinesBetween() {
        let blocks = MessageBlock.parse("Intro\n\n- a\n  - b\n- c\n\nEnd")
        #expect(zip(blocks, blocks.dropFirst()).map { $0.breaks(before: $1) } == [2, 1, 1, 2])
    }
}
