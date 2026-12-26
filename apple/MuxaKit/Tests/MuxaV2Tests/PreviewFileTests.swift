import Testing

@testable import MuxaV2

struct PreviewFileTests {
    private func list(_ paths: [String], root: String? = "app", branch: [String]? = nil) -> ReaderList {
        ReaderList(root: root, entries: paths.map { ReaderEntry(path: $0) },
                   branch: branch.map { ReaderBranch(base: "main", commits: 1, entries: $0.map { ReaderEntry(path: $0) }) })
    }

    @Test
    func namedFilesComeFirstAndEachPathOnce() {
        let files = PreviewFile.pick(
            named: ["b.rs", "PLAN.md", "gone.rs"], docs: list(["PLAN.md", "README.md", ".muxa/TASK.md"]),
            changes: list(["a.rs", "PLAN.md"], branch: ["a.rs", "b.rs"]), images: list(["shot.png"]))
        #expect(files.map(\.id) == ["changes/branch/b.rs", "docs/uncommitted/PLAN.md", "changes/uncommitted/a.rs"])
    }

    @Test
    func aFolderWithoutARepoShowsItsDocumentsAndImages() {
        let files = PreviewFile.pick(named: [], docs: list(["report.md", ".muxa/TASK.md"], root: nil), changes: nil,
                                     images: list(["chart.png"], root: nil))
        #expect(files.map(\.id) == ["docs/uncommitted/report.md", "images/uncommitted/chart.png"])
    }
}
