import XCTest
@testable import LoomKit
import MissionKit

final class ProjectFileRuleTests: XCTestCase {
    private func file(_ name: String, saved: Int, by part: ProjectFileAuthor.Part = .worker, ticket: String? = nil, isPinned: Bool = false) -> ProjectFile {
        ProjectFile(name: name, isPinned: isPinned, version: ProjectFileVersion(
            id: saved, digest: "", size: 1, savedMs: saved, author: ProjectFileAuthor(part: part, ticket: ticket)
        ))
    }

    func testAPageIsReadAsTheDaemonWritesIt() throws {
        let page = try XCTUnwrap(ProjectFilePage(try JSONValue.parse(Data("""
        {"project":"p-1","revision":7,"next":null,"usage":{"stored":300,"current":100,"files":2,"versions":3,"limit":5368709120,"file_limit":268435456},
         "files":[{"name":"plans/retry.md","pinned":true,"version":12,"digest":"ab","size":100,"saved_ms":1761993600000,
                   "saved_by":{"part":"worker","session":"s_01","ticket":"t-a"}},
                  {"name":"x","pinned":false,"version":13,"digest":"cd","size":0,"saved_ms":1,"saved_by":{"part":"robot","session":null,"ticket":null}},
                  {"pinned":false}]}
        """.utf8))))
        XCTAssertEqual(page.files.map(\.name), ["plans/retry.md", "x"])
        XCTAssertEqual(page.files[0].version, ProjectFileVersion(
            id: 12, digest: "ab", size: 100, savedMs: 1_761_993_600_000, author: ProjectFileAuthor(part: .worker, session: "s_01", ticket: "t-a")
        ))
        XCTAssertEqual(page.files[1].version.author.part, .unknown("robot"))
        XCTAssertNil(page.next)
        XCTAssertEqual(page.usage, ProjectFileUsage(stored: 300, current: 100, limit: 5_368_709_120, fileLimit: 268_435_456))
    }

    func testAThreadShowsWhatItSavedAndNobodyElseDid() {
        let files = [
            file("old.md", saved: 1, ticket: "t1"), file("new.md", saved: 9, ticket: "t1"),
            file("other.md", saved: 5, ticket: "t2"), file("mine.md", saved: 7, by: .owner, isPinned: true),
        ]
        XCTAssertEqual(ProjectFileRule.files(of: "t1", in: files).map(\.name), ["new.md", "old.md"])
        XCTAssertEqual(ProjectFileRule.artifacts(files).map(\.name), ["new.md", "other.md", "old.md"])
        XCTAssertEqual(ProjectFileRule.ordered(files).map(\.name), ["mine.md", "new.md", "other.md", "old.md"])
    }

    func testOnlyWhatAnotherSavedSinceIsNew() {
        XCTAssertTrue(ProjectFileRule.isNew(file("a", saved: 9), since: 8))
        XCTAssertFalse(ProjectFileRule.isNew(file("a", saved: 8), since: 8))
        XCTAssertFalse(ProjectFileRule.isNew(file("a", saved: 9, by: .owner), since: 8))
        XCTAssertFalse(ProjectFileRule.isNew(file("a", saved: 9), since: nil), "a project seen for the first time has no news")
    }

    func testSizesReadAsTheFinderSaysThem() {
        let words = [0, 1, 999, 1_000, 1_549, 99_950, 999_499, 999_999, 5_368_709_120].map(ProjectFileRule.size)
        XCTAssertEqual(words, ["0 bytes", "1 byte", "999 bytes", "1 KB", "1.5 KB", "100 KB", "999 KB", "1 MB", "5.4 GB"])
    }

    func testStorageSaysWhatOldVersionsTake() {
        let usage = ProjectFileUsage(stored: 300_000, current: 100_000, limit: 1_000_000, fileLimit: 10)
        XCTAssertEqual(ProjectFileRule.storage(usage).share, 0.3)
        XCTAssertEqual(ProjectFileRule.storage(usage).words, "300 KB of 1 MB used")
        XCTAssertEqual(ProjectFileRule.oldWords(usage), "200 KB of it is old versions, kept for 30 days.")
        XCTAssertNil(ProjectFileRule.oldWords(ProjectFileUsage(stored: 1, current: 1, limit: 2, fileLimit: 2)))
    }

    func testNamesAndIcons() {
        XCTAssertEqual(ProjectFileRule.title("plans/deep/retry.md"), "retry.md")
        XCTAssertEqual(ProjectFileRule.folder("plans/deep/retry.md"), "plans/deep")
        XCTAssertNil(ProjectFileRule.folder("retry.md"))
        XCTAssertTrue(ProjectFileRule.isMarkdown("A.MD"))
        XCTAssertFalse(ProjectFileRule.isMarkdown("a.txt"))
        XCTAssertEqual(ProjectFileRule.icon("logo.PNG"), "photo")
        XCTAssertEqual(ProjectFileRule.icon("noending"), "doc")
    }

    func testRefusalsAreSaidInTheDaemonsWords() {
        XCTAssertEqual(ProjectFileRule.refusal(code: "bad_request", message: "the project is full"), "the project is full")
        XCTAssertEqual(ProjectFileRule.refusal(code: "not_found", message: "no such file"), "The file is not in the project any more.")
        XCTAssertEqual(ProjectFileRule.refusal(code: "odd", message: ""), "The daemon refused it (odd).")
    }
}
