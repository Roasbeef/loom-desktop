import XCTest
@testable import MissionKit

/// Where a message goes, read from its own words.
final class AddressRuleTests: XCTestCase {
    private let book = AddressBook(
        projects: [.init(id: "d", name: "loom-desktop"), .init(id: "l", name: "loom"), .init(id: "b", name: "btcd")],
        tickets: [
            .init(id: "fit", project: "d", title: "Fit project page at 880pt", session: "s1"),
            .init(id: "vm", project: "d", title: "UI checks in a virtual machine", session: "s2"),
            .init(id: "dial", project: "b", title: "Bound the peer dial retry", session: nil),
        ]
    )
    private let worker = Recipient.worker(project: "d", ticket: "fit", session: "s1")

    func testADraftIsCutOnlyWhenItEndsInAQuestionAfterSomethingElse() {
        XCTAssertEqual(AddressRule.parts("the 880pt page clips, and can we ship tonight?"), ["the 880pt page clips", "can we ship tonight?"])
        XCTAssertEqual(AddressRule.parts("The build fails on main. What is left?"), ["The build fails on main.", "What is left?"])
        XCTAssertEqual(AddressRule.parts("fix the list, the grid, and ship"), ["fix the list, the grid, and ship"])
        XCTAssertEqual(AddressRule.parts("remove the list, the grid, and the header?"), ["remove the list, the grid, and the header?"], "a list is not a question")
        XCTAssertEqual(AddressRule.parts("why is it red? and what is left?"), ["why is it red? and what is left?"], "two questions have one reader")
        XCTAssertEqual(AddressRule.parts("Look. Why?"), ["Look. Why?"], "one word is no message")
        XCTAssertEqual(AddressRule.parts("  \n "), [])
    }

    func testANumberOrTwoWordsOfATitleNameItsWorker() {
        XCTAssertEqual(AddressRule.resolve("the 880pt layout still clips", book: book), Address(recipient: worker, matched: "880pt"))
        XCTAssertEqual(
            AddressRule.resolve("run the virtual machine headless", book: book),
            Address(recipient: .worker(project: "d", ticket: "vm", session: "s2"), matched: "virtual machine")
        )
    }

    func testOneWordOfATitleIsOfferedAndNotTaken() {
        let address = AddressRule.resolve("the machine is slow", book: book)
        XCTAssertNil(address.recipient)
        XCTAssertEqual(address.suggestion, .worker(project: "d", ticket: "vm", session: "s2"))
    }

    func testAQuestionGoesToTheProjectAndNotToTheWorker() {
        XCTAssertEqual(AddressRule.resolve("is the 880pt page done?", book: book).recipient, .project("d"))
    }

    func testAWorkerThatIsNotRunningIsReachedThroughItsProject() {
        XCTAssertEqual(AddressRule.resolve("the peer dial never stops", book: book).recipient, .project("b"))
    }

    func testAProjectIsNamedByItsWholeName() {
        XCTAssertEqual(AddressRule.resolve("tidy the loom-desktop readme", book: book).recipient, .project("d"))
        XCTAssertEqual(AddressRule.resolve("tidy the Loom Desktop readme", book: book).recipient, .project("d"))
        XCTAssertEqual(AddressRule.resolve("tidy the loom readme", book: book).recipient, .project("l"))
        XCTAssertNil(AddressRule.resolve("loom and btcd disagree", book: book).recipient, "two projects are named")
        XCTAssertNil(AddressRule.resolve("hello", book: book).recipient)
    }

    func testANamedProjectNarrowsWhichTicketIsMeant() {
        let two = AddressBook(projects: book.projects, tickets: book.tickets + [.init(id: "other", project: "l", title: "Print at 880pt", session: "s9")])
        XCTAssertNil(AddressRule.resolve("the 880pt one is wrong", book: two).recipient, "two tickets match alike")
        XCTAssertEqual(AddressRule.resolve("the 880pt one in loom is wrong", book: two).recipient, .worker(project: "l", ticket: "other", session: "s9"))
    }

    func testTheOnlyProjectNeedsNoName() {
        let one = AddressBook(projects: [.init(id: "b", name: "btcd")], tickets: [])
        XCTAssertEqual(AddressRule.resolve("hello", book: one).recipient, .project("b"))
    }
}
