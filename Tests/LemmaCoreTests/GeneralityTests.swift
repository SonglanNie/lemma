import XCTest
import PDFKit
@testable import LemmaCore

/// The book analysis on documents typeset differently from ESL: LaTeX articles with undotted equation numbers and
/// numeric citations, a book with chapters, an index and author–year citations, and an amsart paper with equation
/// numbers on the left and alphabetic citation keys, an article whose proofs run for pages, and proofs that PDFKit reads in pieces, across two columns or out of order. The fixtures are compiled from the `.tex` files beside them.
final class GeneralityTests: XCTestCase {
    private func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "pdf", subdirectory: "Fixtures"), "Missing fixture \(name).pdf")
    }

    private func analyze(_ name: String) throws -> BookAnalysis {
        let url = try fixture(name)
        let document = try XCTUnwrap(PDFDocument(url: url))
        return try XCTUnwrap(BookAnalyzer.analyze(document: document, outline: OutlineReader.items(in: document)))
    }

    func testArticleWithUndottedEquationsNumericCitationsAndProofs() throws {
        let analysis = try analyze("article-numeric")
        let keys = Set(analysis.definitions.map(\.key))
        for number in ["1", "2", "3"] { XCTAssertTrue(keys.contains(ReferenceKey(kind: .equation, number: number)), "Equation (\(number)) is defined") }
        XCTAssertEqual(analysis.plainEquationLabels(), ["1", "2", "3"])
        XCTAssertTrue(keys.contains(ReferenceKey(kind: .figure, number: "1")), "“Figure 1:” on the reference list's page is still a caption.")
        XCTAssertTrue(keys.contains(ReferenceKey(kind: .table, number: "1")))
        for (name, number) in [("Definition", "1"), ("Lemma", "1"), ("Theorem", "2"), ("Corollary", "3")] {
            XCTAssertTrue(keys.contains(ReferenceKey(kind: .theorem, number: number, name: name)), "\(name) \(number) is defined")
        }
        let equationOne = analysis.mentions.filter { $0.key == ReferenceKey(kind: .equation, number: "1") }
        XCTAssertGreaterThanOrEqual(equationOne.count, 2, "“(1)” in the text refers to equation (1) once the document is known to define it.")

        XCTAssertEqual(analysis.bibliography.map(\.label), ["1", "2", "3"])
        let pointer = try XCTUnwrap(analysis.citations.first { $0.text.contains("Theorem 2") }, "“[3, Theorem 2]” is a citation of [3].")
        XCTAssertEqual(pointer.entryIDs.map { analysis.bibliography[$0].label }, ["3"])

        let structure = analysis.structure
        XCTAssertEqual(structure.proofs.count, 2)
        XCTAssertEqual(Set(structure.proofs.compactMap(\.statement)), [ReferenceKey(kind: .theorem, number: "1", name: "Lemma"),
                                                                        ReferenceKey(kind: .theorem, number: "2", name: "Theorem")])
        XCTAssertTrue(structure.proofs.allSatisfy(\.endsWithMark), "amsthm's open box, drawn with rules, ends each proof.")
        let theorem = ReferenceKey(kind: .theorem, number: "2", name: "Theorem")
        XCTAssertEqual(structure.statement(theorem)?.title, "Shrinkage")
        let uses = Set(structure.uses(theorem).map(\.to))
        XCTAssertTrue(uses.contains(ReferenceKey(kind: .theorem, number: "1", name: "Lemma")), "The proof of Theorem 2 uses Lemma 1: \(uses)")
        XCTAssertFalse(uses.contains(ReferenceKey(kind: .figure, number: "1")), "The sentence after the proof's end mark is not part of the proof.")
        XCTAssertEqual(analysis.headings.map(\.title), ["1 Introduction", "2 Ridge regression"], "A PDF without an outline gets one from its bold numbered headings.")
    }

    func testLongProofsRunToTheirEndMarks() throws {
        let analysis = try analyze("long-proofs")
        let structure = analysis.structure
        let lemma = ReferenceKey(kind: .theorem, number: "1", name: "Lemma")
        let theorem = ReferenceKey(kind: .theorem, number: "2", name: "Theorem")
        let proposition = ReferenceKey(kind: .theorem, number: "3", name: "Proposition")

        XCTAssertEqual(structure.statements.map(\.key.title), ["Lemma 1", "Theorem 2", "Remark 1", "Proposition 3"],
                       "“…and we use⏎Lemma 1:” and “…by⏎Lemma 1(a), and” are citations, and a remark's head after an unfinished line is still a head.")
        XCTAssertEqual(structure.proofs.map(\.statement), [lemma, theorem, proposition])
        XCTAssertTrue(structure.proofs.allSatisfy(\.endsWithMark))

        let long = try XCTUnwrap(structure.proof(of: theorem))
        XCTAssertEqual(long.start.pageIndex, 0)
        XCTAssertEqual(long.end.pageIndex, 6, "The mark ends the proof seven pages on, after a last line far to its left.")
        XCTAssertEqual(Set(long.regions.map(\.pageIndex)), Set(0...6), "Every page of the proof is folded.")

        let document = try XCTUnwrap(PDFDocument(url: try fixture("long-proofs")))
        let display = try XCTUnwrap(structure.proof(of: proposition))
        let text = try XCTUnwrap(document.page(at: display.end.pageIndex)?.string) as NSString
        XCTAssertTrue(text.substring(to: display.end.location).hasSuffix("O(h2)."), "A box alone under a display ends the proof at the display.")
        XCTAssertFalse(structure.uses(proposition).contains { $0.to == lemma }, "The sentence after the box is not part of the proof.")
    }

    func testAProofFoldsOnePanelPerColumn() throws {
        let analysis = try analyze("proof-regions")
        let document = try XCTUnwrap(PDFDocument(url: try fixture("proof-regions")))
        let theorem = try XCTUnwrap(analysis.structure.proof(of: ReferenceKey(kind: .theorem, number: "1", name: "Theorem")))
        let lemma = try XCTUnwrap(analysis.structure.proof(of: ReferenceKey(kind: .theorem, number: "2", name: "Lemma")))

        XCTAssertEqual(theorem.regions.map(\.pageIndex), [0, 1, 2],
                       "Item labels, equation numbers and a page holding only the last display's pieces fold with their lines: \(theorem.regions)")
        let display = try XCTUnwrap(theorem.regions.last?.region.rect)
        XCTAssertGreaterThan(display.width, 200, "The last display is folded whole.")

        let twoColumns = lemma.regions.filter { $0.pageIndex == lemma.start.pageIndex }.map(\.region.rect)
        XCTAssertEqual(twoColumns.count, 2, "A proof in both columns of a page folds each column apart: \(twoColumns)")
        if twoColumns.count == 2 { XCTAssertLessThan(twoColumns[0].maxX, twoColumns[1].minX, "The left column comes first.") }

        // amsthm's box sits alone on its row at the second column's right edge, level with a line of the first column.
        let text = (document.page(at: lemma.start.pageIndex)?.string ?? "") as NSString
        let lastLine = text.range(of: "part of the problem.", options: .backwards), following = text.range(of: "The text after the proof continues")
        XCTAssertNotEqual(lastLine.location, NSNotFound); XCTAssertNotEqual(following.location, NSNotFound)
        XCTAssertTrue(lemma.endsWithMark, "The box in the second column ends Lemma 2's proof.")
        XCTAssertEqual(lemma.end, TextPoint(pageIndex: lemma.start.pageIndex, location: lastLine.upperBound), "The proof ends with its last line.")
        XCTAssertLessThan(lemma.end, TextPoint(pageIndex: lemma.start.pageIndex, location: following.location), "The text after the proof is not part of it.")

        for proof in [theorem, lemma] {
            let page = try XCTUnwrap(document.page(at: proof.start.pageIndex))
            let head = try XCTUnwrap(PageTextMap.bounds(of: proof.start.location, on: page))
            let first = try XCTUnwrap(proof.regions.first?.region.rect)
            XCTAssertTrue(first.contains(CGPoint(x: head.midX, y: head.midY)), "The first panel, which holds the fold control, starts at “Proof”.")
            XCTAssertLessThan(first.maxY - head.maxY, 4, "The first panel's top is the proof's first line.")
        }
    }

    func testProofPanelsFollowThePageWhenPDFKitReadsItOutOfOrder() throws {
        let analysis = try analyze("proof-geometry")
        let document = try XCTUnwrap(PDFDocument(url: try fixture("proof-geometry")))
        let structure = analysis.structure
        let lemmas = (1...4).map { ReferenceKey(kind: .theorem, number: "\($0)", name: "Lemma") }

        XCTAssertEqual(structure.statements.map(\.key), lemmas, "“Lemma 1(c) gives” under a display cites a part of Lemma 1.")
        XCTAssertEqual(structure.proofs.map(\.statement), lemmas)
        XCTAssertTrue(structure.proofs.allSatisfy(\.endsWithMark), "Every proof runs to its box.")

        let second = try XCTUnwrap(structure.proof(of: lemmas[1]))
        let text = try XCTUnwrap(document.page(at: second.end.pageIndex)?.string) as NSString
        XCTAssertTrue(text.substring(to: second.end.location).hasSuffix("(ρ)."),
                      "The box ends the short line it stands beside, not the line above that PDFKit reads as tall as both.")

        for proof in structure.proofs {
            let page = try XCTUnwrap(document.page(at: proof.start.pageIndex))
            let head = try XCTUnwrap(PageTextMap.bounds(of: proof.start.location, on: page))
            let first = try XCTUnwrap(proof.regions.first?.region.rect)
            XCTAssertTrue(first.contains(CGPoint(x: head.midX, y: head.midY)), "\(proof.statement?.title ?? ""): the fold control's panel holds “Proof”.")
            XCTAssertLessThan(first.maxY - head.maxY, 4, "\(proof.statement?.title ?? ""): pieces of the statement's display read after “Proof” stay out: \(first)")
        }

        // Panels hold their proof's box, and no panel reaches another proof's, a statement's head or the page number.
        for pageIndex in 0..<document.pageCount {
            let page = try XCTUnwrap(document.page(at: pageIndex))
            let panels = structure.proofs.map { proof in proof.regions.filter { $0.pageIndex == pageIndex }.map(\.region.rect) }
            for box in RuleMarks.endOfProofBoxes(on: page) {
                XCTAssertTrue(panels.joined().contains { $0.contains(box) }, "Page \(pageIndex + 1): the box at \(box) is folded with its proof.")
            }
            for (index, mine) in panels.enumerated() {
                for theirs in panels[(index + 1)...].joined() {
                    for rect in mine { XCTAssertFalse(rect.insetBy(dx: 0, dy: 1.5).intersects(theirs), "Page \(pageIndex + 1): \(rect) overlaps \(theirs).") }
                }
            }
            let heads = analysis.definitions.filter { $0.pageIndex == pageIndex && $0.key.kind == .theorem }.map(\.anchor.rect)
            let string = try XCTUnwrap(page.string) as NSString
            let folio = try XCTUnwrap(PageTextMap.bounds(of: string.length - 1, on: page))
            XCTAssertEqual(string.substring(from: string.length - 1), "\(pageIndex + 1)")
            for rect in panels.joined() {
                XCTAssertFalse(heads.contains { rect.insetBy(dx: 0, dy: 1.5).intersects($0) }, "Page \(pageIndex + 1): \(rect) covers a statement's head.")
                XCTAssertFalse(rect.intersects(folio), "Page \(pageIndex + 1): \(rect) covers the page number.")
            }
        }
    }

    func testATitleLineOpeningWithProofOfIsNotAProof() throws {
        let structure = try analyze("proof-title").structure
        XCTAssertEqual(structure.proofs.map(\.statement), [ReferenceKey(kind: .theorem, number: "1", name: "Lemma"),
                                                         ReferenceKey(kind: .theorem, number: "2", name: "Theorem")],
                       "“Proof of a Conjecture, Sharp Asymptotics…” on the title's second line heads nothing; “Proof of the bound” on its own line does.")
        XCTAssertTrue(structure.proofs.allSatisfy(\.endsWithMark))
    }

    func testParenthesesAfterALabelTellACitationFromAHead() {
        func cites(_ line: String) -> Bool {
            let label = (line as NSString).range(of: #"^\S+\s?[\d.]*\d"#, options: .regularExpression)
            return PageReferenceAnalyzer.citesInParentheses(line as NSString, after: label.upperBound)
        }
        for citation in ["Lemma 2.5(c) gives ∥An∥1,r ≤ 1/(2 sinh λ)", "Theorem 3.1(3) follows from combining", "Lemma 1(a),(d) for Z give", "property 3.5(4) for xk, we get (3.10).",
                         "Lemma 4 (VII. p. 824) is to the effect that", "Theorem 1.1.9 (with parameters) gives that"] {
            XCTAssertTrue(cites(citation), citation)
        }
        for head in ["Lemma 5.4 (decomposition of ∥Qn∥1,r). Let n ≥ 16", "Proposition 15 (Associativity) x+(y+z) = (x+y)+z",
                     "Example 65 (0 1)and R are homeomorphic", "Algorithm 58 (NodalDiscontinuousGalerkin);", "Theorem 2 (Fubini)\nLet f",
                     "Exercise 7.33 (Shortest path lengths and Bellman's equation)\nthe all-to-one", "Problem 1(e): Orthogonality of Legendre Polynomials", "Problem 1(a)\nThe three hat functions are",
                     "Problem 1(b) — Orthonormal bases of the four fundamental subspaces"] {
            XCTAssertFalse(cites(head), head)
        }
    }

    func testCitationsOpeningALineAreNotLabels() throws {
        let analysis = try analyze("line-start-citations")
        let equations = analysis.definitions.filter { $0.key.kind == .equation }
        XCTAssertEqual(equations.map(\.key.number).sorted(), ["1a", "1b", "1c"], "“(1b) for ∆g we have” and “(1a), so y = Y” open a line of prose.")
        XCTAssertEqual(Set(equations.map(\.pageIndex)), [0])
    }

    func testWhatFollowsALabelCarriesOnASentenceOrNot() {
        for text in ["for ∆g we have", ", so y = 1", "and (2.57)", ".", ". Then", ": 1924–1937"] {
            XCTAssertTrue(PageReferenceAnalyzer.continuesSentence(text), text)
        }
        for text in ["a(u, v) = (f, v)", "a= b", ".Xj;Xk/D", ".2 / 1", "y(t) =", ""] {
            XCTAssertFalse(PageReferenceAnalyzer.continuesSentence(text), text)
        }
    }

    func testTagsClearTheTextBesideTheirLabels() throws {
        for name in ["line-start-citations", "leqno-alpha", "book-chapters"] {
            let document = try XCTUnwrap(PDFDocument(url: try fixture(name)))
            let analysis = try XCTUnwrap(BookAnalyzer.analyze(document: document, outline: OutlineReader.items(in: document)))
            for target in analysis.definitions where target.origin == .text {
                let page = try XCTUnwrap(document.page(at: target.pageIndex))
                let box = page.bounds(for: .cropBox)
                guard let frame = target.tagFrame(size: CGSize(width: 34, height: 12), toView: .identity, page: box) else { continue }
                let covered = PageReferenceAnalyzer.fragments(on: page).filter { $0.bounds.intersects(frame.insetBy(dx: 1, dy: 2)) }
                XCTAssertEqual(covered.map(\.text), [], "\(name): the tag of \(target.key.title)")
            }
        }
    }

    func testATagTakesTheMarginWithRoomOrNone() {
        let page = CGRect(x: 0, y: 0, width: 600, height: 800)
        let size = CGSize(width: 40, height: 12)
        func target(label: CGRect, region: CGRect, line: ClosedRange<CGFloat>) -> ReferenceTarget {
            var target = ReferenceTarget(key: ReferenceKey(kind: .equation, number: "1"), pageIndex: 0, anchor: PageRegion(label), region: PageRegion(region), origin: .text)
            target.lineExtent = line
            return target
        }
        let label = CGRect(x: 500, y: 400, width: 20, height: 10)
        let wide = CGRect(x: 70, y: 395, width: 450, height: 20)
        XCTAssertEqual(target(label: label, region: wide, line: 70...520).tagFrame(size: size, toView: .identity, page: page)?.minX, 526)
        XCTAssertEqual(target(label: label, region: wide, line: 70...570).tagFrame(size: size, toView: .identity, page: page)?.maxX, 64, "No room on the right.")
        XCTAssertNil(target(label: label, region: wide, line: 30...570).tagFrame(size: size, toView: .identity, page: page), "A tag never covers the text.")
        let inLeftColumn = CGRect(x: 240, y: 400, width: 20, height: 10)
        let column = CGRect(x: 70, y: 395, width: 190, height: 20)
        XCTAssertEqual(target(label: inLeftColumn, region: column, line: 70...530).tagFrame(size: size, toView: .identity, page: page)?.maxX, 64,
                       "A label in the left column keeps its tag on that side.")
    }

    func testALabelClosingThePageHasNoTitle() {
        let box = PageRegion(CGRect(x: 0, y: 0, width: 10, height: 10))
        let target = ReferenceTarget(key: ReferenceKey(kind: .theorem, number: "5", name: "Theorem"), pageIndex: 0, anchor: box, region: box,
                                     origin: .text, location: 10)
        XCTAssertNil(StructureAnalyzer.title(after: target, in: ["see also: Theorem 5."]))
    }

    func testBookWithChaptersIndexAuthorYearCitationsAndProofs() throws {
        let analysis = try analyze("book-chapters")
        XCTAssertEqual(analysis.numbering?.label(for: 4), "1", "Printed numbers come from the PDF's page labels.")
        let keys = Set(analysis.definitions.map(\.key))
        for number in ["1.1", "1.2", "1.3", "2.1"] { XCTAssertTrue(keys.contains(ReferenceKey(kind: .equation, number: number))) }
        XCTAssertTrue(keys.contains(ReferenceKey(kind: .theorem, number: "1.3", name: "Theorem")))
        XCTAssertTrue(keys.contains(ReferenceKey(kind: .exercise, number: "1.1")))
        XCTAssertEqual(analysis.index.count, 8)
        XCTAssertEqual(analysis.index.first { $0.term == "smoothing spline" }?.locators.map(\.text), ["3–4"])
        XCTAssertEqual(analysis.bibliography.count, 5)
        XCTAssertGreaterThanOrEqual(analysis.citations.count, 6)

        let structure = analysis.structure
        XCTAssertEqual(structure.proofs.count, 4)
        XCTAssertTrue(structure.proofs.allSatisfy { $0.statement != nil }, "Each proof follows the statement it proves.")
        let definition = ReferenceKey(kind: .theorem, number: "1.1", name: "Definition")
        let users = Set(structure.usedBy(definition).map(\.from))
        XCTAssertTrue(users.contains(ReferenceKey(kind: .theorem, number: "1.3", name: "Theorem")))
        XCTAssertTrue(users.contains(ReferenceKey(kind: .theorem, number: "2.1", name: "Theorem")), "Theorem 2.1's proof cites Definition 1.1 from another chapter.")
        let proposition = ReferenceKey(kind: .theorem, number: "1.4", name: "Proposition")
        XCTAssertFalse(structure.uses(proposition).contains { $0.to.kind == .figure }, "The proof ends at its box, before the text that cites Figure 1.1.")
    }

    func testLeftEquationLabelsAndAlphabeticCitationKeys() throws {
        let analysis = try analyze("leqno-alpha")
        let keys = Set(analysis.definitions.map(\.key))
        XCTAssertTrue(keys.contains(ReferenceKey(kind: .equation, number: "1")), "“(1)” at the left of a display is its label.")
        XCTAssertTrue(keys.contains(ReferenceKey(kind: .equation, number: "2")))
        XCTAssertEqual(analysis.bibliography.compactMap(\.label), ["CDS98", "CRT06", "CT05", "Don06"])
        let cited = Set(analysis.citations.flatMap { $0.entryIDs.compactMap { analysis.bibliography[$0].label } })
        XCTAssertEqual(cited, ["CDS98", "CRT06", "CT05", "Don06"])
        XCTAssertTrue(analysis.citations.contains { $0.text.contains("Theorem 1") }, "“[CRT06, Theorem 1]” is a citation with a pointer.")
        XCTAssertFalse(analysis.mentions.contains { $0.key == ReferenceKey(kind: .theorem, number: "1", name: "Theorem") && $0.pageIndex == 0 && $0.key.number == "1" && analysis.definitionsByKey()[$0.key] != nil },
                       "Theorem 1 of the cited work is not this paper's statement.")
        XCTAssertEqual(analysis.structure.proofs.count, 2)
        XCTAssertTrue(analysis.structure.proofs.allSatisfy { $0.endsWithMark && $0.statement != nil })
        XCTAssertTrue(analysis.structure.uses(ReferenceKey(kind: .theorem, number: "2.1", name: "Theorem")).contains { $0.to == ReferenceKey(kind: .theorem, number: "2.2", name: "Lemma") })
    }

    func testExerciseSectionsSmallCapitalHeadsAndSolutionMarks() throws {
        let analysis = try analyze("exercises-smallcaps")
        let keys = Set(analysis.definitions.map(\.key))
        XCTAssertTrue(keys.contains(ReferenceKey(kind: .theorem, number: "1.1", name: "Definition")),
                      "“definition 1.1 (Weak learnability)” in small capitals, set apart from the text above, is a statement head.")
        XCTAssertTrue(keys.contains(ReferenceKey(kind: .theorem, number: "1.2", name: "Lemma")))
        let exercises = Set(analysis.definitions.filter { $0.key.kind == .exercise }.map(\.key.number))
        XCTAssertEqual(exercises, ["1.3.4", "1.3.5", "1.3.6", "1.3.7", "2.1"],
                       "Numbered items of the Exercises section from 1.3.4 on, and “◁ Exercise 2.1.”; not “1.2 for the margin.” or the contents.")
        let mentions = analysis.mentions.filter { $0.key.kind == .exercise }
        XCTAssertGreaterThanOrEqual(mentions.count, 4)
        XCTAssertTrue(mentions.allSatisfy { keys.contains($0.key) }, "Every mention of an exercise finds it: \(mentions.map(\.key.number))")
        // “Exercises 64” in a contents line or a running head names no exercise; “Hypothesis 2.1” is singular.
        XCTAssertTrue(PageReferenceAnalyzer.isPluralHead("Exercises 64"))
        XCTAssertTrue(PageReferenceAnalyzer.isPluralHead("Figures 2.1"))
        XCTAssertFalse(PageReferenceAnalyzer.isPluralHead("Hypothesis 2.1"))
        XCTAssertFalse(PageReferenceAnalyzer.isPluralHead("Exercise 2.1"))
    }

    func testScannerReadsLowerCaseHeadsJoinedWordsAndUndottedEquations() {
        func keys(_ text: String, plain: Set<String> = []) -> [String] { ReferenceScanner.mentions(in: text, plainEquations: plain).map(\.key.spokenTitle) }
        XCTAssertEqual(keys("as in figure 3.7 and section 2.3, see example 3.12"), ["Figure 3.7", "Section 2.3", "Example 3.12"])
        XCTAssertEqual(keys("separately, Figure3.15illustrates the difficulty"), ["Figure 3.15"], "Some PDFs drop the spaces around numbers.")
        XCTAssertEqual(keys("from (1) and (12) we get (3)", plain: ["1", "12"]), ["Equation (1)", "Equation (12)"])
        XCTAssertEqual(keys("from (1) and (12)"), [], "Undotted numbers stay ambiguous unless the document defines such equations.")
        XCTAssertEqual(keys("Corollary1.3.4 and lemma 16.2"), ["Corollary 1.3.4", "Lemma 16.2"])
        XCTAssertEqual(keys("appendix equation (A.1) holds"), ["Equation (A.1)"])
    }

    func testSectionNumbersRejectTableValues() {
        for value in ["0.50", "25.03", "6.66", "62.1", "4.82"] { XCTAssertFalse(ReferenceScanner.isSectionNumber(value), value) }
        for value in ["0.1", "3.4.1", "2.3", "14.10", "11.21"] { XCTAssertTrue(ReferenceScanner.isSectionNumber(value), value) }
    }

    func testKeyResolverFollowsSharedCountersOnly() {
        func target(_ key: ReferenceKey) -> ReferenceTarget {
            ReferenceTarget(key: key, pageIndex: 0, anchor: PageRegion(x: 0, y: 0, width: 1, height: 1), region: PageRegion(x: 0, y: 0, width: 1, height: 1), origin: .text)
        }
        let shared = KeyResolver(definitions: [target(ReferenceKey(kind: .theorem, number: "3.59", name: "Result")),
                                               target(ReferenceKey(kind: .theorem, number: "3.60", name: "Definition"))], itemsByNumber: true)
        XCTAssertEqual(shared.resolve(ReferenceKey(kind: .theorem, number: "3.59", name: "Theorem"))?.name, "Result")
        XCTAssertEqual(shared.resolve(ReferenceKey(kind: .equation, number: "3.60"))?.name, "Definition", "“(3.60)” cites item 3.60 when every item shares one sequence.")
        let separate = KeyResolver(definitions: [target(ReferenceKey(kind: .theorem, number: "1", name: "Lemma")),
                                                 target(ReferenceKey(kind: .theorem, number: "1", name: "Definition")),
                                                 target(ReferenceKey(kind: .theorem, number: "2", name: "Theorem"))])
        XCTAssertNil(separate.resolve(ReferenceKey(kind: .theorem, number: "2", name: "Lemma")), "Separate counters: Lemma 2 is not Theorem 2.")
        XCTAssertNil(separate.resolve(ReferenceKey(kind: .equation, number: "2")))
    }

    func testColumnEdgesThatCrossDoNotTrap() {
        // The most common left edge lies right of the most common right edge (ragged, indented lines): a valid range comes back.
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        var fragments: [LayoutFragment] = []
        for row in 0..<6 { fragments.append(LayoutFragment(text: "indented line of text \(row)", bounds: CGRect(x: 300, y: 700 - CGFloat(row) * 12, width: 200, height: 10))) }
        for row in 0..<6 { fragments.append(LayoutFragment(text: "short line \(row)", bounds: CGRect(x: 100, y: 600 - CGFloat(row) * 12, width: 150, height: 10))) }
        let column = ReferenceLayout.column(containing: 392, near: 622, fragments: fragments, page: page)
        XCTAssertLessThanOrEqual(column.lowerBound, column.upperBound)
    }

    func testJustifiedEdgesCountTogetherAcrossFractionsOfAPoint() {
        // MacKay: the text column's lines end at 395.9–396.6, three margin notes at 547.9.
        let edge = ReferenceLayout.edge([395.9, 396.1, 396.4, 396.6, 547.9, 547.9, 547.9], fallback: 0)
        XCTAssertEqual(edge, 396.25, accuracy: 0.5)
    }

    func testCitationScannerReadsAlphabeticKeysAndPointers() {
        let mentions = CitationScanner.mentions(in: "basis pursuit [CDS98, CT05] and [CRT06, Theorem 1], not [Fig. 2]", labels: ["CDS98", "CT05", "CRT06"])
        XCTAssertEqual(mentions.compactMap(\.label), ["CDS98", "CT05", "CRT06"])
        let numbered = CitationScanner.mentions(in: "see [72, Theorem 1.4] and [3]", numeric: true)
        XCTAssertEqual(numbered.compactMap(\.label), ["72", "3"])
        XCTAssertEqual(BibliographyParser.numericLabel("[ABB+99] E. Anderson, Z. Bai"), "ABB+99")
        XCTAssertEqual(BibliographyParser.authorsAndYear("[CRT06] E. J. Candès, J. Romberg and T. Tao, Stable signal recovery, 2006.").0.first, "Candès")
    }

    func testOutlineRepairNeverRemovesSpaces() {
        XCTAssertEqual(OutlineTitle.repaired("About this book", pageText: "Aboutthisbook\nThis book is about"), "About this book")
        XCTAssertEqual(OutlineTitle.repaired("3.4.1Ridge Regression", pageText: "3.4.1 Ridge Regression\nRidge"), "3.4.1 Ridge Regression")
    }

    func testStatementBodiesAreNotTerms() {
        let text = "Theorem 4.1. Assume that the function f has bounded gradients. A training set is called balanced if"
        let ns = text as NSString
        let body = EmphasisRun(text: "Assume that the function", range: ns.range(of: "Assume that the function"), style: .italic)
        let term = EmphasisRun(text: "balanced", range: ns.range(of: "balanced"), style: .italic)
        let candidates = TermCandidates.candidates(runs: [body, term], pageText: text)
        XCTAssertEqual(candidates.map(\.term), ["balanced"])
    }

    func testRunningHeadsAreReadFromTheTopRowWhateverItsMargin() {
        let box = CGRect(x: 0, y: 0, width: 612, height: 792)
        // Lebl's heads are 16.5 pt tall; Durrett's sit 60 pt below the top edge.
        let lines = [LayoutFragment(text: "2.3. LIMIT SUPERIOR", bounds: CGRect(x: 72, y: 726, width: 400, height: 16.5)),
                     LayoutFragment(text: "81", bounds: CGRect(x: 528, y: 726, width: 12, height: 16.5)),
                     LayoutFragment(text: "Exercise 2.3.5: a) Let x", bounds: CGRect(x: 72, y: 695, width: 300, height: 11)),
                     LayoutFragment(text: "body text continues here with words", bounds: CGRect(x: 72, y: 600, width: 400, height: 11))]
        let candidates = BookAnalyzer.runningHeadCandidates(lines, pageIndex: 80, box: box)
        XCTAssertEqual(candidates.map(\.0.value), [81])
    }
}

final class AnkiExportTests: XCTestCase {
    func testReviewCardsBecomeATabSeparatedAnkiFileWithImagesInline() {
        var workspace = StudyWorkspace(id: "w", title: "Notes on Linear Smoothers", sourcePath: "/b.pdf", sourceBookmark: nil, fingerprint: "w")
        let anchor = SourceAnchor(pageIndex: 4, pageLabel: "1", region: PageRegion(x: 0, y: 0, width: 10, height: 10), quote: "The hat matrix\tH is idempotent.", imageName: "a.png")
        var card = StudyNote(anchor: anchor, question: "Lemma 1.2", kind: .theorem)
        card.recallPrompt = "State Lemma 1.2 and its hypotheses."
        card.body = "H = X(XᵀX)⁻¹Xᵀ\nso H² = H."
        card.review = ReviewSchedule(dueAt: .now)
        let other = StudyNote(anchor: anchor, question: "Not in review")
        workspace.notes = [card, other]
        let cards = AnkiExport.cards(for: workspace) { _ in Data([0x89, 0x50]) }
        XCTAssertEqual(cards.count, 1, "Only notes in the review deck become cards.")
        XCTAssertTrue(cards[0].front.hasPrefix("<div>State Lemma 1.2 and its hypotheses.</div>"))
        XCTAssertTrue(cards[0].front.contains("data:image/png;base64,iVA="), "The source crop travels inside the card.")
        XCTAssertTrue(cards[0].back.contains("H = X(XᵀX)⁻¹Xᵀ<br>so H² = H."))
        let text = AnkiExport.text(cards, deck: "Lemma::Notes")
        let lines = text.split(separator: "\n")
        XCTAssertEqual(Array(lines.prefix(4)), ["#separator:tab", "#html:true", "#tags column:3", "#deck:Lemma::Notes"])
        XCTAssertEqual(lines[4].split(separator: "\t", omittingEmptySubsequences: false).count, 3, "Front, back and tags; tabs inside fields are removed.")
        XCTAssertTrue(lines[4].hasSuffix("\tlemma theorem"))
    }
}

final class NotationTests: XCTestCase {
    private func meanings(_ text: String) -> [String: String] {
        Dictionary(Notation.definitions(in: text, pageIndex: 0).map { ($0.symbol, $0.meaning) }, uniquingKeysWith: { first, _ in first })
    }

    func testSentencesThatDefineSymbols() {
        XCTAssertEqual(meanings("Here λ ≥ 0 is a complexity parameter that controls the amount of shrinkage.")["λ"],
                       "complexity parameter that controls the amount of shrinkage")
        XCTAssertEqual(meanings("Let X denote the N × p input matrix.")["X"], "N × p input matrix")
        XCTAssertEqual(meanings("We use R to denote the set of real numbers, R+ to denote the set of nonnegative real numbers.")["R"],
                       "set of real numbers", "The meaning stops at the next symbol's definition.")
        XCTAssertEqual(meanings("Let C ⊆ Rn be a convex set, with x1, . . . , xk ∈ C.")["C"], "convex set", "…and at a clause that moves on.")
        XCTAssertEqual(meanings("(where n is its dimension), and therefore the generic results apply.")["n"], "its dimension")
        XCTAssertNil(meanings("We write x ⪰K y for y ⪯K x.")["x"], "The notation defined there is a relation, not x.")
    }

    func testSymbolsUsedSurviveACombiningMarkAfterALineBreak() {
        // Mathematics for Machine Learning sets ∉ as a line break followed by U+0338: one composed sequence for
        // NSString, two characters for Swift. Scanning such a page stopped the app before 3.0.
        let index = NotationIndex(Notation.definitions(in: "Let X denote the input matrix.", pageIndex: 0))
        let text = "where X is given and y\n\u{0338}∈ S, so X has rank p."
        let found = index.symbols(usedIn: text, pageIndex: 1)
        XCTAssertEqual(found.map(\.symbol), ["X"])
    }

    func testTheMeaningInForceIsTheLatestBeforeThePlace() {
        let index = NotationIndex(Notation.definitions(in: "Let X denote the input matrix.", pageIndex: 2)
                                  + Notation.definitions(in: "Now X is a random vector.", pageIndex: 9))
        XCTAssertEqual(index.definition(of: "X", at: TextPoint(pageIndex: 5, location: 0))?.definition.meaning, "input matrix")
        XCTAssertEqual(index.definition(of: "X", at: TextPoint(pageIndex: 12, location: 0))?.definition.meaning, "random vector")
        XCTAssertEqual(index.definition(of: "X", at: TextPoint(pageIndex: 0, location: 0))?.later, true, "Before page 3 it is only defined later.")
    }
}
