import XCTest
import PDFKit
import LemmaCore
@testable import Lemma

/// Tabs moving between the windows of one library.
final class WindowTests: XCTestCase {
    @MainActor
    func testMovingABookToAnotherWindowHandsOverItsDocumentAndShowsTheNeighbour() throws {
        let fixture = try WorkbenchFixture()
        defer { fixture.close() }
        let first = fixture.store
        first.open(fixture.book); let bookID = try XCTUnwrap(first.workspace?.id)
        first.open(fixture.paper); let paperID = try XCTUnwrap(first.workspace?.id)
        first.activateTab(bookID)
        first.workspace?.reading.pageIndex = 2
        let document = try XCTUnwrap(first.document)
        let second = StudyStore(app: first.app, windowID: UUID())
        XCTAssertTrue(second.dropBookTab(["lemma-tab:\(bookID)"], onto: nil))
        XCTAssertEqual(first.tabs.map(\.id), [paperID])
        XCTAssertEqual(first.workspace?.id, paperID, "The neighbouring tab takes the moved book's place.")
        XCTAssertEqual(second.tabs.map(\.id), [bookID])
        XCTAssertEqual(second.workspace?.id, bookID)
        XCTAssertTrue(second.document === document, "The document comes along rather than being read again.")
        XCTAssertEqual(second.workspace?.reading.pageIndex, 2, "The reading position comes along, though each window keeps its own.")
        XCTAssertTrue(first.app.owner(of: bookID) === second)
    }

    @MainActor
    func testMovingABookToAWindowThatShowsItKeepsThatWindowsPosition() throws {
        let fixture = try WorkbenchFixture()
        defer { fixture.close() }
        let first = fixture.store
        first.open(fixture.book); let bookID = try XCTUnwrap(first.workspace?.id)
        first.open(fixture.paper); let paperID = try XCTUnwrap(first.workspace?.id)
        first.activateTab(bookID)
        first.workspace?.reading.pageIndex = 2
        let second = StudyStore(app: first.app, windowID: UUID())
        second.open(fixture.book)
        XCTAssertEqual(second.tabs.map(\.id), [bookID])
        let document = try XCTUnwrap(second.document)
        second.workspace?.reading.pageIndex = 1
        first.app.moveBook(bookID, from: first, to: second)
        XCTAssertEqual(first.tabs.map(\.id), [paperID])
        XCTAssertEqual(second.tabs.map(\.id), [bookID], "The book has one tab here, not two.")
        XCTAssertTrue(second.document === document)
        XCTAssertEqual(second.workspace?.reading.pageIndex, 1)
    }

    @MainActor
    func testOpeningABookWithEveryWindowClosedAsksForItsWindow() throws {
        let fixture = try WorkbenchFixture()
        let app = fixture.store.app
        defer { app.prepareForTermination(); fixture.close() }
        let store = app.claimWindow(nil)
        var requested: [UUID] = []
        app.openWindow = { requested.append($0) }
        store.open(fixture.book)
        XCTAssertTrue(requested.isEmpty, "The book opens in the window that is there.")
        store.closeBook()
        store.hasWindow = false
        store.open(fixture.paper)
        XCTAssertEqual(requested, [store.windowID])
    }

    @MainActor
    func testANewWindowKeepsTheLayoutOfTheWindowItComesFrom() throws {
        let fixture = try WorkbenchFixture()
        let app = fixture.store.app
        defer { app.prepareForTermination(); fixture.close() }
        let first = app.claimWindow(nil)
        first.open(fixture.book)
        first.open(fixture.paper); let paperID = try XCTUnwrap(first.workspace?.id)
        first.showLibrary = false; first.showStudy = false; first.showPanel = true; first.panelTab = .console
        first.workbenchLayout.inspectorWidth = 412; first.workbenchLayout.activityBar = false

        func assertSameLayout(_ store: StudyStore, _ message: String) {
            XCTAssertEqual(store.showLibrary, first.showLibrary, message)
            XCTAssertEqual(store.showStudy, first.showStudy, message)
            XCTAssertEqual(store.showPanel, first.showPanel, message)
            XCTAssertEqual(store.panelTab, first.panelTab, message)
            XCTAssertEqual(store.workbenchLayout, first.workbenchLayout, message)
        }
        assertSameLayout(app.newWindow(), "File › New Window")
        app.moveBookToNewWindow(paperID, from: first)
        let moved = try XCTUnwrap(app.owner(of: paperID))
        assertSameLayout(moved, "A tab dragged out")
        XCTAssertTrue(moved.specialTabs.isEmpty, "The window has its book, so no Welcome page.")
    }

    @MainActor
    func testWindowsAndTheirTabsSurviveRestart() throws {
        let fixture = try WorkbenchFixture()
        let before = fixture.store.app
        defer { before.prepareForTermination(); fixture.close() }
        let first = before.claimWindow(nil)
        first.open(fixture.book); let bookID = try XCTUnwrap(first.workspace?.id)
        first.open(fixture.paper); let paperID = try XCTUnwrap(first.workspace?.id)
        before.moveBookToNewWindow(paperID, from: first)
        let second = try XCTUnwrap(before.owner(of: paperID))
        XCTAssertFalse(second === first)
        XCTAssertEqual(second.workspace?.id, paperID)
        XCTAssertEqual(first.tabs.map(\.id), [bookID])
        first.flush(); second.flush()

        let app = AppModel(root: first.repository.root)
        app.restoreWindows()
        defer { app.prepareForTermination() }
        XCTAssertEqual(app.window(first.windowID)?.tabs.map(\.id), [bookID])
        XCTAssertEqual(app.window(second.windowID)?.tabs.map(\.id), [paperID])
        XCTAssertEqual(app.window(second.windowID)?.workspace?.id, paperID)
    }

    // MARK: A PDF opened again

    /// Writes a PDF whose pages name `label`, so another label gives other bytes.
    @MainActor
    private func write(_ label: String, pages: Int = 3, to url: URL) throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 400, height: 500)
        let context = try XCTUnwrap(CGContext(consumer: try XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        for page in 1...pages {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 40, y: 400)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "\(label) page \(page)", attributes: [.font: NSFont.systemFont(ofSize: 20)])), context)
            context.endPDFPage()
        }
        context.closePDF()
        try (data as Data).write(to: url)
    }

    /// What a document says on its first page.
    @MainActor
    private func text(_ document: PDFDocument?) -> String? {
        document?.page(at: 0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Two windows: the first with the fixture's book, the second with the draft's tab, dragged out of the first.
    @MainActor
    private func draftInItsOwnWindow(_ fixture: WorkbenchFixture) throws -> (app: AppModel, first: StudyStore, second: StudyStore, draft: URL, id: String) {
        let app = fixture.store.app
        let first = app.claimWindow(nil)
        first.open(fixture.book)
        let draft = fixture.book.deletingLastPathComponent().appendingPathComponent("Draft.pdf")
        try write("Draft 1", to: draft)
        first.open(draft)
        let id = try XCTUnwrap(first.workspace?.id)
        app.moveBookToNewWindow(id, from: first)
        let second = try XCTUnwrap(app.owner(of: id))
        XCTAssertFalse(second === first)
        _ = app.claimWindow(second.windowID)
        return (app, first, second, draft, id)
    }

    @MainActor
    func testAPDFOpenedFromFinderComesForwardInTheWindowThatHasIt() throws {
        let fixture = try WorkbenchFixture()
        defer { fixture.store.app.prepareForTermination(); fixture.close() }
        let (app, first, second, draft, id) = try draftInItsOwnWindow(fixture)
        second.open(fixture.paper)
        app.show(first)
        app.openLink(draft)
        XCTAssertTrue(app.front === second)
        XCTAssertEqual(second.workspace?.id, id, "Its tab comes to the front.")
        XCTAssertFalse(first.tabs.contains { $0.id == id }, "No second copy in the window used last.")

        // A PDF no window has opens in the window used last; one that several have stays in it.
        app.show(first)
        let other = draft.deletingLastPathComponent().appendingPathComponent("Other.pdf")
        try write("Other", to: other)
        app.openLink(other)
        XCTAssertTrue(app.front === first)
        XCTAssertEqual(text(first.document), "Other page 1")
        first.open(draft)
        XCTAssertEqual(first.workspace?.id, id, "Opened within a window, a book can be in two of them.")
        first.activateTab(try XCTUnwrap(first.tabs.first?.id))
        app.openLink(draft)
        XCTAssertTrue(app.front === first)
        XCTAssertEqual(first.workspace?.id, id)
    }

    @MainActor
    func testAPDFChangedOnDiskIsReadAgainInEveryWindow() throws {
        let fixture = try WorkbenchFixture()
        defer { fixture.store.app.prepareForTermination(); fixture.close() }
        let (_, first, second, draft, id) = try draftInItsOwnWindow(fixture)
        first.open(draft)
        second.workspace?.reading.pageIndex = 2
        let old = try XCTUnwrap(second.document)
        try write("Draft 2", to: draft)
        first.open(draft)
        XCTAssertEqual(text(first.document), "Draft 2 page 1")
        XCTAssertEqual(text(second.document), "Draft 2 page 1", "The other window reads the new PDF too.")
        XCTAssertFalse(second.document === old)
        XCTAssertEqual(second.workspace?.id, id)
        XCTAssertEqual(second.workspace?.reading.pageIndex, 2, "It stays at its own page.")
        XCTAssertTrue(second.references?.document === second.document)

        // The same from the window the tab was dragged into, with Settings in front of the book in the other one.
        first.openSpecial(.settings)
        let editor = first.activeEditorID
        try write("Draft 3", pages: 2, to: draft)
        second.open(draft)
        XCTAssertEqual(text(second.document), "Draft 3 page 1")
        XCTAssertEqual(second.workspace?.reading.pageIndex, 1, "The page it was at is gone: the last one.")
        XCTAssertEqual(text(first.document), "Draft 3 page 1")
        XCTAssertEqual(first.activeEditorID, editor)

        // In a background tab the new PDF is read when the tab is shown.
        let book = try XCTUnwrap(first.tabs.first { $0.id != id }?.id)
        first.activateTab(book)
        try write("Draft 4", to: draft)
        second.open(draft)
        XCTAssertEqual(first.workspace?.id, book, "The book in front stays there.")
        first.activateTab(id)
        XCTAssertEqual(text(first.document), "Draft 4 page 1")
    }

    /// A book's id is the fingerprint of the first bytes it was opened with; they can come back (an undone edit).
    @MainActor
    func testAPDFPutBackToItsFirstBytesIsReadAgain() throws {
        let fixture = try WorkbenchFixture()
        defer { fixture.close() }
        let store = fixture.store
        let draft = fixture.book.deletingLastPathComponent().appendingPathComponent("Draft.pdf")
        try write("Draft 1", to: draft)
        let original = try Data(contentsOf: draft)
        store.open(draft)
        let id = try XCTUnwrap(store.workspace?.id)
        XCTAssertEqual(store.workspace?.fingerprint, id)
        try write("Draft 2", to: draft)
        store.open(draft)
        XCTAssertEqual(text(store.document), "Draft 2 page 1")
        try original.write(to: draft)
        store.open(draft)
        XCTAssertEqual(store.workspace?.id, id)
        XCTAssertEqual(store.workspace?.fingerprint, id)
        XCTAssertEqual(text(store.document), "Draft 1 page 1")
    }

    @MainActor
    func testAChangedPDFKeepsNotesAnotherWindowHasNotSaved() throws {
        let fixture = try WorkbenchFixture()
        defer { fixture.store.app.prepareForTermination(); fixture.close() }
        let (_, first, second, draft, _) = try draftInItsOwnWindow(fixture)
        second.reader.selection = (0, CGRect(x: 40, y: 390, width: 200, height: 30), "Passage")
        second.addNote()
        second.flush()
        second.updateNote { $0.body = "Just typed" }
        try write("Draft 2", to: draft)
        first.open(draft)
        XCTAssertEqual(first.workspace?.notes.first?.body, "Just typed")
        XCTAssertEqual(second.workspace?.notes.first?.body, "Just typed")
        XCTAssertEqual(text(second.document), "Draft 2 page 1")
    }

    @MainActor
    func testAChangedPDFIsReadAgainInSideEditors() throws {
        let fixture = try WorkbenchFixture()
        defer { fixture.store.app.prepareForTermination(); fixture.close() }
        let (_, first, second, draft, id) = try draftInItsOwnWindow(fixture)
        first.openBookToTheSide(id)
        let side = try XCTUnwrap(first.split)
        XCTAssertEqual(text(first.sideDocument(for: side)), "Draft 1 page 1")
        let revision = first.sideDocumentsRevision
        try write("Draft 2", to: draft)
        second.open(draft)
        XCTAssertGreaterThan(first.sideDocumentsRevision, revision, "The side editor draws again.")
        XCTAssertEqual(text(first.sideDocument(for: side)), "Draft 2 page 1")

        // Opened beside its own book, the changed PDF replaces both views.
        try write("Draft 3", to: draft)
        second.open(draft, toSide: true)
        XCTAssertEqual(text(second.document), "Draft 3 page 1")
        XCTAssertEqual(text(second.sideDocument(for: try XCTUnwrap(second.split))), "Draft 3 page 1")
    }
}
