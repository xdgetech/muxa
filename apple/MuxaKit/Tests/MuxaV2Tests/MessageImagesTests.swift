import Foundation
import Testing

@testable import MuxaV2

struct MessageImagesTests {
    private let date = Date(timeIntervalSince1970: 1_798_346_405)
    private let utc = TimeZone(identifier: "UTC")!

    @Test func theTextAndItsImagesAreOneMessage() {
        #expect(MessageImages.message("Fix this", paths: [".muxa/uploads/a.png", ".muxa/uploads/b 2.png"])
            == "Fix this\n\nImage: .muxa/uploads/a.png\nImage: .muxa/uploads/b 2.png")
        #expect(MessageImages.message("", paths: ["a.png"]) == "Image: a.png")
        #expect(MessageImages.message("Fix this", paths: []) == "Fix this")
    }

    @Test func aNameHasNoSpaceAndNoFolder() {
        func name(_ given: String?, _ n: Int = 1) -> String { MessageImages.name(given, ext: "png", at: date, number: n, in: utc) }
        #expect(name("Screenshot 2026-12-27 at 1.11.46\u{202F}PM.png") == "Screenshot-2026-12-27-at-1.11.46-PM.png")
        #expect(name("画面 1.heic") == "画面-1.png")
        #expect(name("../.hidden") == "hidden.png")
        #expect(name(nil) == "image-2026-12-27T04-40-05.png")
        #expect(name(nil, 2) == "image-2026-12-27T04-40-05-2.png")
        #expect(name("..") == name(nil))
        #expect(name(String(repeating: "画", count: 200)).utf8.count < 255)
    }

    @Test func anotherFileIsNamedAsOne() {
        #expect(MessageImages.message("Read", paths: ["a.PNG", "spec.pdf", "Makefile"]) == "Read\n\nImage: a.PNG\nFile: spec.pdf\nFile: Makefile")
        #expect(MessageImages.count([]) == nil)
        #expect(MessageImages.count(["a.png"]) == "1 image")
        #expect(MessageImages.count(["a.png", "b.webp"]) == "2 images")
        #expect(MessageImages.count(["a.png", "b.log"]) == "2 files")
    }

    @Test func aFileKeepsItsExtension() {
        func name(_ given: String?, _ n: Int = 1) -> String { MessageImages.fileName(given, at: date, number: n, in: utc) }
        #expect(name("Q4 report.pdf") == "Q4-report.pdf")
        #expect(name("logs.tar.gz") == "logs.tar.gz")
        #expect(name("Makefile") == "Makefile")
        #expect(name("見積 2.xlsx") == "見積-2.xlsx")
        #expect(name("v1.2 notes") == "v1.2-notes")
        #expect(name("../a\nb.log") == "a-b.log")
        #expect(name(".env") == "env")
        #expect(name("...csv", 2) == "file-2026-12-27T04-40-05-2.csv")
        #expect(name(nil) == "file-2026-12-27T04-40-05")
        #expect(name(String(repeating: "画", count: 200) + ".markdown").utf8.count < 255)
    }

    @Test func anOlderHostRefusesWhatItCannotHandOn() {
        #expect(BotTakes.files.refusal(of: ["a.pdf", "a.png"]) == nil)
        #expect(BotTakes.images.refusal(of: ["a.png"]) == nil)
        #expect(BotTakes.images.refusal(of: ["a.png", "a.pdf"])?.contains("only images") == true)
        #expect(BotTakes.nothing.refusal(of: ["a.png"]) != nil)
        #expect(BotTakes.nothing.refusal(of: []) == nil)
    }

    @Test func textWinsOverItsPicture() {
        #expect(MessageImages.wins(files: false, text: nil))
        #expect(MessageImages.wins(files: true, text: "login.png"))
        #expect(MessageImages.wins(files: false, text: "https://example.com/a.png"))
        #expect(!MessageImages.wins(files: false, text: "a cell\tof a table"))
        #expect(!MessageImages.wins(files: false, text: "see https://example.com/a.png"))
    }
}
