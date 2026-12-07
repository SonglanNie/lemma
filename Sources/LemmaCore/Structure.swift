import Foundation
import PDFKit

/// A place in a document's reading order: a page and a UTF-16 offset in its text layer. PDFKit orders a page's
/// text by reading order, columns included, so offsets compare the way a reader moves through the page.
public struct TextPoint: Codable, Hashable, Comparable, Sendable {
    public var pageIndex: Int
    public var location: Int
    public init(pageIndex: Int, location: Int) { self.pageIndex = pageIndex; self.location = location }
    public static func < (a: TextPoint, b: TextPoint) -> Bool {
        a.pageIndex == b.pageIndex ? a.location < b.location : a.pageIndex < b.pageIndex
    }
}

/// A rectangle on one page, in PDF page space.
public struct PageRect: Codable, Equatable, Sendable {
    public var pageIndex: Int
    public var region: PageRegion
    public init(pageIndex: Int, region: PageRegion) { self.pageIndex = pageIndex; self.region = region }
}

/// A proof, the statement it proves and the lines it covers, so a reader can fold it away and try first.
public struct ProofBlock: Codable, Equatable, Identifiable, Sendable {
    public var id: Int
    /// A name that survives a new analysis of the book: where the proof starts, as “page:offset”.
    public var stableID: String { "\(start.pageIndex):\(start.location)" }
    /// The statement proved: the one the heading names (“Proof of Theorem 2.3”) or the nearest one before it.
    public var statement: ReferenceKey?
    public var start: TextPoint
    public var end: TextPoint
    /// The proof ends at an end-of-proof mark (∎, □, “Q.E.D.”) rather than at the next statement or heading.
    public var endsWithMark: Bool
    /// The proof's lines, one rectangle per page and column.
    public var regions: [PageRect]
    public var lineCount: Int
    public init(id: Int, statement: ReferenceKey?, start: TextPoint, end: TextPoint, endsWithMark: Bool, regions: [PageRect], lineCount: Int) {
        self.id = id; self.statement = statement; self.start = start; self.end = end
        self.endsWithMark = endsWithMark; self.regions = regions; self.lineCount = lineCount
    }
}

/// A numbered statement: its title and where its own text runs.
public struct StatementInfo: Codable, Equatable, Sendable {
    public var key: ReferenceKey
    /// “Gauss–Markov” in “Theorem 3.2 (Gauss–Markov)”, or a short bold or italic name after the label.
    public var title: String?
    public var start: TextPoint
    /// Where the statement's own text ends: its proof, or the next statement or heading.
    public var end: TextPoint
    public var proof: Int?
    public init(key: ReferenceKey, title: String?, start: TextPoint, end: TextPoint, proof: Int?) {
        self.key = key; self.title = title; self.start = start; self.end = end; self.proof = proof
    }
}

/// “Theorem 3.2 uses Lemma 3.1”: the text of `from` (a statement, its proof or a section) mentions `to`.
/// A mention is not a proof of dependency; it is the best evidence a text gives without understanding it.
public struct DependencyEdge: Codable, Hashable, Sendable {
    public var from: ReferenceKey
    public var to: ReferenceKey
    /// The mention sits in the proof rather than in the statement.
    public var inProof: Bool
    public var count: Int
    public init(from: ReferenceKey, to: ReferenceKey, inProof: Bool, count: Int = 1) {
        self.from = from; self.to = to; self.inProof = inProof; self.count = count
    }
}

/// Statements, proofs and the uses between them, read from a whole book once.
public struct DocumentStructure: Codable, Equatable, Sendable {
    public var statements: [StatementInfo] = []
    public var proofs: [ProofBlock] = []
    public var edges: [DependencyEdge] = []
    public init() {}

    public func statement(_ key: ReferenceKey) -> StatementInfo? { statements.first { $0.key == key } }
    public func proof(of key: ReferenceKey) -> ProofBlock? { proofs.first { $0.statement == key } }
    /// What `key`'s text mentions, strongest first.
    public func uses(_ key: ReferenceKey) -> [DependencyEdge] {
        edges.filter { $0.from == key }.sorted { $0.count == $1.count ? $0.to.title < $1.to.title : $0.count > $1.count }
    }
    /// Which statements and sections mention `key`.
    public func usedBy(_ key: ReferenceKey) -> [DependencyEdge] {
        edges.filter { $0.to == key }.sorted { $0.count == $1.count ? $0.from.title < $1.from.title : $0.count > $1.count }
    }
}

/// Finds statements' extents, proofs and their end marks, and the mentions made inside each.
public enum StructureAnalyzer {
    /// Statement kinds whose proof follows them. Definitions, examples and remarks are not proved.
    public static let provedNames: Set<String> = ["Theorem", "Lemma", "Proposition", "Corollary", "Claim", "Fact", "Property", "Result", "Conjecture", "Observation"]

    private static let proofHead = try! NSRegularExpression(
        pattern: #"^[ \t]*((?:Proof|PROOF)(?:\s+of\s+[^.\n:]{1,80}|\s*\([^)\n]{1,60}\))?)(?:\s*[.:]|[ \t]*$|[ \t]{1,3}(?=\p{Lu}))"#, options: [.anchorsMatchLines])
    /// “Proof.” inside a text line: PDFKit can join a page's running head and its first line.
    private static let inlineProofHead = try! NSRegularExpression(pattern: #"(?<=\S[ \t])((?:Proof|PROOF)(?:\s+of\s+[^.\n:]{1,80})?)\s*[.:]"#)
    /// End-of-proof marks as text: ∎ □ ■ ◻ ◼ ▫ ▪ ⊓⊔ and Q.E.D.
    private static let endMark = try! NSRegularExpression(pattern: #"[∎□■◻◼▫▪]|⊓⊔|\bQ\.\s?E\.\s?D\.?|\bQED\b|\bq\.e\.d\."#)

    /// - Parameters:
    ///   - texts: each page's text layer, as PDFKit returns it.
    ///   - definitions: every numbered definition found, with `location` set for those read from the text.
    ///   - boundaries: further places where a proof cannot continue (section headings from the outline).
    ///   - sections: the outline's chapters and sections with where they start, so mentions outside statements belong to them.
    ///   - bodyStart: the first heading, from the outline or the text, where the text starts after a paper's title.
    public static func analyze(document: PDFDocument, texts: [String], definitions: [ReferenceTarget], mentions: [MentionRecord],
                               sections outlineSections: [(key: ReferenceKey, point: TextPoint)] = [], bodyStart: TextPoint? = nil,
                               resolve: (ReferenceKey) -> ReferenceKey? = { $0 }) -> DocumentStructure {
        var structure = DocumentStructure()
        // Statement heads in reading order.
        let heads = definitions.filter { [.theorem, .exercise, .algorithm].contains($0.key.kind) && $0.origin == .text && $0.location != nil }
            .map { (target: $0, point: TextPoint(pageIndex: $0.pageIndex, location: $0.location!)) }
            .sorted { $0.point < $1.point }
        let sectionStarts = definitions.filter { $0.key.kind == .section && $0.location != nil }
            .map { TextPoint(pageIndex: $0.pageIndex, location: $0.location!) }
        // Where the text starts on the first page, after a paper's title and abstract.
        let body = ([bodyStart].compactMap { $0 } + sectionStarts).min()
        // Proof heads and end marks.
        var proofStarts: [(point: TextPoint, named: ReferenceKey?, headLength: Int)] = []
        var marks: [TextPoint] = []
        for (pageIndex, text) in texts.enumerated() where !text.isEmpty {
            let string = text as NSString
            let whole = NSRange(location: 0, length: string.length)
            for match in proofHead.matches(in: text, range: whole) {
                let head = string.substring(with: match.range(at: 1))
                let named = ReferenceScanner.mentions(in: head).first { $0.key.kind == .theorem || $0.key.kind == .exercise }?.key
                let point = TextPoint(pageIndex: pageIndex, location: match.range.location)
                // A paper's title can wrap so that a line opens with “Proof of”: “…Error Bound:⏎Proof of Trefethen’s
                // Conjecture, Sharp Asymptotics, and…”. Such a line names no statement and has no full stop or colon, as a
                // book's “Proof of the theorem” on a line of its own has none, but it stands before the text's first heading.
                let punctuated = string.substring(with: match.range).trimmingCharacters(in: .whitespaces).last.map { ".:".contains($0) } ?? false
                if pageIndex == 0, let body, point < body, named == nil, !punctuated,
                   head.range(of: #"^\S+\s+of\s"#, options: .regularExpression) != nil { continue }
                proofStarts.append((point, named.flatMap(resolve) ?? named, match.range.length))
            }
            // A proof opening a page whose running head PDFKit joined to it: the word before sits on another line.
            if let page = document.page(at: pageIndex) {
                for match in inlineProofHead.matches(in: text, range: whole) {
                    let start = match.range(at: 1).location
                    guard start > 0, let head = PageTextMap.bounds(of: start, on: page), let before = PageTextMap.bounds(of: start - 2, on: page),
                          abs(head.midY - before.midY) > max(head.height, 4) * 0.7, head.minY > page.bounds(for: .cropBox).maxY * 0.6 else { continue }
                    let text = string.substring(with: match.range(at: 1))
                    let named = ReferenceScanner.mentions(in: text).first { $0.key.kind == .theorem || $0.key.kind == .exercise }?.key
                    proofStarts.append((TextPoint(pageIndex: pageIndex, location: start), named.flatMap(resolve) ?? named, match.range.length))
                }
            }
            for match in endMark.matches(in: text, range: whole) { marks.append(TextPoint(pageIndex: pageIndex, location: match.range.upperBound)) }
        }
        proofStarts.sort { $0.point < $1.point }

        let stops = (heads.map(\.point) + sectionStarts + outlineSections.map(\.point) + proofStarts.map(\.point)).sorted()
        func nextStop(after point: TextPoint) -> TextPoint? { stops.first { $0 > point } }
        let documentEnd = TextPoint(pageIndex: texts.count, location: 0)

        // Proof ends drawn as rules (amsthm's open box) rather than as a glyph, on every page a proof can reach, and where
        // each box stands.
        var boxes: [TextPoint: CGRect] = [:]
        var proofPages = Set<Int>()
        for start in proofStarts {
            proofPages.formUnion(start.point.pageIndex...(nextStop(after: start.point) ?? documentEnd).pageIndex)
        }
        for pageIndex in proofPages.sorted() where pageIndex < document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            let found = RuleMarks.endOfProofBoxes(on: page)
            guard !found.isEmpty else { continue }
            let map = PageTextMap(page: page), fragments = PageReferenceAnalyzer.fragments(on: page), pageBox = page.bounds(for: .cropBox)
            for box in found {
                if let location = characterBefore(box, in: map, fragments: fragments, page: pageBox) {
                    let point = TextPoint(pageIndex: pageIndex, location: location + 1)
                    marks.append(point); boxes[point] = box
                }
            }
        }
        marks.sort()

        // Proofs: from the head to the first end mark, unless a statement, heading or another proof comes first.
        for (index, start) in proofStarts.enumerated() {
            // The statement proved: named, or the nearest provable statement before the proof (within two pages).
            var statement = start.named
            if statement == nil, let previous = heads.last(where: { $0.point < start.point }),
               start.point.pageIndex - previous.point.pageIndex <= 2,
               previous.target.key.kind == .theorem, provedNames.contains(previous.target.key.name ?? "") {
                statement = previous.target.key
            }
            // A proof of a known statement runs to its mark however far that is. Otherwise “Proof” may be a word in a running
            // text with no end to find, and three pages bound it; a proof with no mark in reach also ends there.
            let stop = nextStop(after: start.point) ?? documentEnd
            let limit = min(stop, TextPoint(pageIndex: start.point.pageIndex + 3, location: 0))
            let mark = marks.first { $0 > start.point && $0 <= (statement == nil ? limit : stop) }
            var end = mark ?? limit
            if end.pageIndex >= texts.count { end = TextPoint(pageIndex: texts.count - 1, location: (texts.last as NSString?)?.length ?? 0) }
            // Where the mark stands: a box's own rectangle, or the glyph that ends the text.
            let markRect = mark.flatMap { mark in
                boxes[mark] ?? document.page(at: mark.pageIndex).flatMap { PageTextMap.bounds(of: mark.location - 1, on: $0) }
            }
            let (regions, lines) = self.regions(from: start.point, to: end, mark: markRect, before: stop, in: document, texts: texts)
            structure.proofs.append(ProofBlock(id: index, statement: statement, start: start.point, end: end, endsWithMark: mark != nil,
                                               regions: regions, lineCount: lines))
        }

        // Statements: from the label to their proof, or to the next statement or heading.
        var proofByStatement: [ReferenceKey: ProofBlock] = [:]
        for proof in structure.proofs { if let key = proof.statement, proofByStatement[key] == nil { proofByStatement[key] = proof } }
        for head in heads where head.target.key.kind == .theorem {
            var end = nextStop(after: head.point) ?? TextPoint(pageIndex: min(texts.count - 1, head.point.pageIndex + 1), location: 0)
            if let proof = proofByStatement[head.target.key], proof.start > head.point { end = min(end, proof.start) }
            let title = self.title(after: head.target, in: texts)
            structure.statements.append(StatementInfo(key: head.target.key, title: title, start: head.point, end: end,
                                                      proof: proofByStatement[head.target.key]?.id))
        }

        // Uses: each mention belongs to the innermost proof or statement around it, else to its section.
        let sections = (definitions.filter { $0.key.kind == .section && $0.location != nil }
            .map { (key: $0.key, point: TextPoint(pageIndex: $0.pageIndex, location: $0.location!)) } + outlineSections).sorted { $0.point < $1.point }
        var counts: [DependencyEdge: Int] = [:]
        for mention in mentions {
            guard let target = resolve(mention.key) else { continue }
            let point = TextPoint(pageIndex: mention.pageIndex, location: mention.location)
            var from: ReferenceKey?
            var inProof = false
            if let proof = structure.proofs.last(where: { $0.start <= point && point < $0.end }), let key = proof.statement {
                from = key; inProof = true
            } else if let statement = structure.statements.last(where: { $0.start <= point && point < $0.end }) {
                from = statement.key
            } else if let section = sections.last(where: { $0.point <= point }) {
                from = section.key
            }
            guard let from, from != target else { continue }
            counts[DependencyEdge(from: from, to: target, inProof: inProof, count: 0), default: 0] += 1
        }
        structure.edges = counts.map { DependencyEdge(from: $0.key.from, to: $0.key.to, inProof: $0.key.inProof, count: $0.value) }
            .sorted { ($0.from.title, $0.to.title) < ($1.from.title, $1.to.title) }
        return structure
    }

    /// “(Gauss–Markov)” after the label, or a short name ending in a full stop: “Theorem 1.5.1. Jensen’s inequality.”
    static func title(after target: ReferenceTarget, in texts: [String]) -> String? {
        guard texts.indices.contains(target.pageIndex), let location = target.location else { return nil }
        let string = texts[target.pageIndex] as NSString
        let head = ReferenceScanner.mentions(in: string.substring(with: NSRange(location: location, length: min(60, string.length - location)))).first
        let start = location + (head?.range.upperBound ?? 0)
        guard start < string.length else { return nil }
        var rest = string.substring(with: NSRange(location: start, length: min(140, string.length - start)))
        rest = rest.replacingOccurrences(of: "\n", with: " ")
        let trimmed = rest.drop { $0 == " " || $0 == "." || $0 == ":" }
        if trimmed.first == "(", let close = trimmed.firstIndex(of: ")") {
            let inside = trimmed[trimmed.index(after: trimmed.startIndex)..<close].trimmingCharacters(in: .whitespaces)
            // A citation (“(see [3])”) or a formula is not a title.
            if (2...70).contains(inside.count), inside.contains(where: \.isLetter), !inside.contains("["), !inside.hasPrefix("see") { return TextRepair.repaired(inside) }
            return nil
        }
        // “1.5.1. Jensen’s inequality. Suppose…”: a name of at most five words, then a full stop and a new sentence.
        if rest.hasPrefix(". ") || rest.hasPrefix(".") {
            let words = trimmed.split(separator: " ", maxSplits: 7, omittingEmptySubsequences: true)
            // A label closing the page has nothing after it.
            for count in 1..<(min(5, words.count) + 1) {
                let candidate = words.prefix(count).joined(separator: " ")
                guard candidate.hasSuffix("."), count < words.count, words[count].first?.isUppercase == true else { continue }
                let name = String(candidate.dropLast())
                let first = name.first
                if first?.isUppercase == true, !["Let", "Suppose", "Assume", "If", "For", "There", "The", "A", "An", "We", "In"].contains(String(name.split(separator: " ").first ?? "")) {
                    return TextRepair.repaired(name)
                }
                return nil
            }
        }
        return nil
    }

    /// One rectangle per page and text column covering the text from `start` to `end`, and the number of lines. The
    /// first rectangle holds the proof's head, where the fold control goes; the rest follow left column first.
    ///
    /// PDFKit's text order is not always the reading order: it can put a few pieces of a display at the start or the end
    /// of a page's text, far from where they stand. Those pieces fall inside the range of a proof that opens or closes on
    /// that page, though they belong to the lines before or after it. PDFKit can also report a line far taller than it is,
    /// reaching into the line below. So the page's geometry bounds the text range: in the head's column nothing above the
    /// head's line is the proof's, and in the end's column nothing below the row of `mark`, the end mark on the last page,
    /// or at or below `stop`, the statement or heading after the proof. The mark is placed by its own rectangle, since the
    /// text before it can be a stray piece too.
    static func regions(from start: TextPoint, to end: TextPoint, mark: CGRect?, before stop: TextPoint, in document: PDFDocument,
                        texts: [String]) -> ([PageRect], Int) {
        var result: [PageRect] = []
        var lines = 0
        guard start.pageIndex <= end.pageIndex else { return ([], 0) }
        for pageIndex in start.pageIndex...end.pageIndex {
            guard let page = document.page(at: pageIndex), texts.indices.contains(pageIndex) else { continue }
            let string = texts[pageIndex] as NSString
            let lower = pageIndex == start.pageIndex ? start.location : 0
            let upper = pageIndex == end.pageIndex ? min(end.location, string.length) : string.length
            guard upper > lower, let selection = page.selection(for: NSRange(location: lower, length: upper - lower)) else { continue }
            let box = page.bounds(for: .cropBox)
            let fragments = PageReferenceAnalyzer.fragments(on: page)
            // A page turned a quarter (a slide set sideways) has its lines running up the page, so it has no rows across it:
            // no running head to drop, and no top or bottom to cut at.
            let upright = page.rotation % 180 == 0
            // Running heads and footers can sit inside the range when a proof turns the page.
            let runningRows = upright ? runningHeadRows(in: fragments, page: box) : []
            func inBody(_ rect: CGRect) -> Bool {
                !rect.isNull && !rect.isEmpty && LayoutFragment.isSane(rect) && rect.minY > box.minY + 36 && rect.maxY < box.maxY - 36
                    && !runningRows.contains { $0.contains(rect.midY) }
            }
            let rects = selection.selectionsByLine().map { $0.bounds(for: page) }.filter(inBody)
            guard !rects.isEmpty else { continue }
            func column(of rect: CGRect) -> ClosedRange<CGFloat> {
                ReferenceLayout.column(containing: rect.midX, near: rect.midY, fragments: fragments, page: box)
            }
            let placed = rects.map { (rect: $0, column: column(of: $0)) }
            // Where the proof opens and closes on this page, each with the column it sits in. The head's line reaches a little
            // above its first letter, for a fraction or an exponent, but not a line's height.
            var head: (top: CGFloat, column: ClosedRange<CGFloat>)?
            if upright, pageIndex == start.pageIndex, let rect = PageTextMap.bounds(of: start.location, on: page) {
                let column = column(of: rect)
                let line = row(around: rect, among: placed.filter { $0.column.overlaps(column) }.map(\.rect))
                head = (min(line.maxY, rect.maxY + rect.height * 0.6), column)
            }
            var closes: [(bottom: CGFloat, column: ClosedRange<CGFloat>)] = []
            if upright, let mark, pageIndex == end.pageIndex {
                let column = column(of: mark)
                closes.append((row(around: mark, among: placed.filter { $0.column.overlaps(column) }.map(\.rect)).minY, column))
            }
            if upright, stop.pageIndex == pageIndex, stop.location < string.length, let rect = PageTextMap.bounds(of: stop.location, on: page) {
                closes.append((rect.maxY, column(of: rect)))
            }
            // Columns are the page's own, split at an empty gutter. PDFKit reads a display in pieces, and an equation
            // number or an item's label stands apart from its line: each piece belongs to the column it sits in, so they
            // fold with the lines around them. A line set sideways up the margin, such as arXiv's stamp or a publisher's
            // download notice, can fall inside the range but is not the proof's.
            // The end mark is the proof's too, alone on its row as amsthm sets it after a display, unless it lies in the margin
            // with the running heads, as a slide's navigation bar does.
            let closing = mark.flatMap { pageIndex == end.pageIndex && inBody($0) ? (rect: $0, column: column(of: $0)) : nil }
            var columns: [(extent: ClosedRange<CGFloat>, rects: [CGRect])] = []
            for (var rect, range, isMark) in placed.map({ ($0.rect, $0.column, false) }) + (closing.map { [($0.rect, $0.column, true)] } ?? []) {
                if rect.height > max(rect.width * 3, 200), rect.maxX < range.lowerBound || rect.minX > range.upperBound { continue }
                let top = head.flatMap { range.overlaps($0.column) ? $0.top : nil } ?? .infinity
                let bottom = closes.filter { range.overlaps($0.column) }.map(\.bottom).max() ?? -.infinity
                guard rect.midY <= top, rect.midY >= bottom else { continue }
                let clippedTop = min(rect.maxY, top), clippedBottom = max(rect.minY, bottom)
                guard clippedTop > clippedBottom else { continue }
                rect = CGRect(x: rect.minX, y: clippedBottom, width: rect.width, height: clippedTop - clippedBottom)
                if !isMark { lines += 1 }
                var extent = min(range.lowerBound, rect.minX)...max(range.upperBound, rect.maxX), members = [rect]
                // The column found near one line can differ a little from the one found near another, and a piece can
                // reach across two: everything that overlaps is one column.
                while let index = columns.firstIndex(where: { $0.extent.overlaps(extent) }) {
                    let other = columns.remove(at: index)
                    extent = min(extent.lowerBound, other.extent.lowerBound)...max(extent.upperBound, other.extent.upperBound)
                    members += other.rects
                }
                columns.append((extent, members))
            }
            var parts = columns.sorted { $0.extent.lowerBound < $1.extent.lowerBound }.flatMap { bodies(of: $0.rects) }
            // The proof's head comes first: a side column left of the main text is not where the proof starts.
            if let head = pageIndex == start.pageIndex ? PageTextMap.bounds(of: start.location, on: page) : nil,
               let index = parts.firstIndex(where: { $0.contains(CGPoint(x: head.midX, y: head.midY)) }) {
                parts.insert(parts.remove(at: index), at: 0)
            }
            result += parts.map { PageRect(pageIndex: pageIndex, region: PageRegion($0.insetBy(dx: -3, dy: -1.5))) }
        }
        return (result, lines)
    }

    /// The row a character or mark sits in, grown by the pieces that share its height: a display's limits and fractions hang
    /// below its baseline, and they end with it.
    static func row(around rect: CGRect, among rects: [CGRect]) -> CGRect {
        var row = rect, rest = rects, grown = true
        while grown {
            grown = false
            rest.removeAll { piece in
                let overlap = min(row.maxY, piece.maxY) - max(row.minY, piece.minY)
                guard overlap > 0.3 * min(row.height, piece.height) else { return false }
                row = row.union(piece); grown = true
                return true
            }
        }
        return row
    }

    /// The heights of a page's running head and foot: the top or bottom row holding the page number, set apart from the
    /// text by at least 6 pt, or a number alone and centered on its row. The text's last line can end in a number too, but
    /// it stands at line spacing from the rest. PDFKit reports a display's pieces far taller than their glyphs, so a page
    /// number under a display can seem to touch it.
    static func runningHeadRows(in fragments: [LayoutFragment], page: CGRect) -> [ClosedRange<CGFloat>] {
        BookAnalyzer.pageNumberLines(fragments, box: page).compactMap { item in
            let number = item.line.bounds
            let row = fragments.map(\.bounds).filter { min($0.maxY, number.maxY) - max($0.minY, number.minY) > 0.5 * min($0.height, number.height) }
            let rest = fragments.map(\.bounds).filter { piece in !row.contains(piece) }
            let band = row.reduce(number) { $0.union($1) }
            let gap = item.isTop ? rest.map { band.minY - $0.maxY }.min() : rest.map { $0.minY - band.maxY }.min()
            let alone = row.count == 1 && abs(number.midX - page.midX) < 20
            guard (gap ?? .infinity) >= 6 || alone else { return nil }
            return band.minY...band.maxY
        }
    }

    /// One column's lines, split where an empty strip runs from top to bottom between two bodies of text, as between a
    /// textbook's side column and its main text, which the page's gutter search, made for two equal columns, misses. A
    /// body has at least three lines of some width; a display's pieces, an equation number or an item's label never do,
    /// and they join the nearest body. Left first.
    static func bodies(of rects: [CGRect]) -> [CGRect] {
        var strips: [[CGRect]] = []
        var right = -CGFloat.infinity
        for rect in rects.sorted(by: { $0.minX < $1.minX }) {
            if strips.isEmpty || rect.minX > right + 1 { strips.append([rect]) } else { strips[strips.count - 1].append(rect) }
            right = max(right, rect.maxX)
        }
        let union = { (rects: [CGRect]) in rects.dropFirst().reduce(rects[0]) { $0.union($1) } }
        let isBody = { (rects: [CGRect]) in rects.filter { $0.width >= 60 }.count >= 3 }
        var bodies = strips.filter(isBody).map(union)
        guard bodies.count > 1 else { return [union(rects)] }
        for strip in strips where !isBody(strip) {
            let piece = union(strip)
            let gap = { (body: CGRect) in max(0, body.minX - piece.maxX, piece.minX - body.maxX) }
            let nearest = bodies.indices.min { gap(bodies[$0]) < gap(bodies[$1]) }!
            bodies[nearest] = bodies[nearest].union(piece)
        }
        return bodies
    }

    /// The text offset of the last character of the line that a mark ends (amsthm pushes the box to the right margin).
    /// A mark alone on its row ends the line or display above it, whose pieces PDFKit may read out of order: the last of
    /// them. Only lines in the box's text column count: on a two-column page, the first column's line level with a box
    /// alone on its row in the second is not the line the box ends. A line is in another column when a gutter lies
    /// between it and the box: the column found at the line's position and the one found at the box's, both near the
    /// box's height, do not overlap. The box's column alone would not do, since an aligned display can put the column's
    /// left edge well inside the text of a single-column page.
    ///
    /// The box's column is found at its left edge, since the box is flush with the column's right edge, where the gutter
    /// search can place the gutter a little inside the column. When the lines near the box are displays and a short last
    /// line, the search can also place a gutter left of the box, so that the column found for the box starts after it.
    /// The box's column is then unknown, and every line counts.
    static func characterBefore(_ box: CGRect, in map: PageTextMap, fragments: [LayoutFragment], page: CGRect) -> Int? {
        let column = ReferenceLayout.column(containing: box.minX, near: box.midY, fragments: fragments, page: page)
        func inColumn(_ line: PageTextMap.Line) -> Bool {
            column.lowerBound > box.minX
                || column.overlaps(ReferenceLayout.column(containing: line.rect.midX, near: box.midY, fragments: fragments, page: page))
        }
        let level = map.lines.filter { line in
            let overlap = min(line.rect.maxY, box.maxY) - max(line.rect.minY, box.minY)
            return overlap > box.height * 0.3 && line.rect.minX < box.minX && inColumn(line)
        }
        if var line = level.max(by: { $0.rect.maxX < $1.rect.maxX }) {
            // PDFKit can report a line far taller than it is, so that it reaches the box's row and ends further right than
            // the row's own last line. The lines it reads straight after, on the box's row, end it.
            while let next = level.first(where: { $0.range.location > line.range.location && (line.range.upperBound...line.range.upperBound + 1).contains($0.range.location) }) {
                line = next
            }
            return line.range.upperBound - 1
        }
        return map.lines.filter { RuleMarks.isJustAbove($0.rect, box) && inColumn($0) }.map { $0.range.upperBound - 1 }.max()
    }
}

/// End-of-proof squares drawn with rules: amsthm's open box is four thin rules, a black box one filled square.
public enum RuleMarks {
    /// Squares of 4–10 pt ending a text line, however short the line when they sit at the column's right edge, or alone
    /// on their row at that edge under a line of text (a proof closing with a display), built from filled rectangles in
    /// the page's content stream.
    public static func endOfProofBoxes(on page: PDFPage) -> [CGRect] {
        guard let cgPage = page.pageRef else { return [] }
        let rules = RuleScanContext.rules(on: cgPage)
        guard !rules.isEmpty else { return [] }
        var boxes: [CGRect] = []
        // A filled square.
        for rule in rules where (3.5...10).contains(rule.width) && (3.5...10).contains(rule.height) && abs(rule.width - rule.height) < 2.5 {
            boxes.append(rule)
        }
        // An open square: thin rules whose union is a square.
        let thin = rules.filter { min($0.width, $0.height) <= 1.2 && max($0.width, $0.height) >= 3 && max($0.width, $0.height) <= 10.5 }
        var used = Set<Int>()
        for (index, rule) in thin.enumerated() where !used.contains(index) {
            let near = thin.indices.filter { !used.contains($0) && thin[$0].insetBy(dx: -1.5, dy: -1.5).intersects(rule.insetBy(dx: -10, dy: -10)) }
            let union = near.map { thin[$0] }.reduce(CGRect.null) { $0.union($1) }
            let horizontal = near.filter { thin[$0].width > thin[$0].height }.count, vertical = near.count - horizontal
            if horizontal >= 2, vertical >= 2, (3.5...11).contains(union.width), (3.5...11).contains(union.height), abs(union.width - union.height) < 3 {
                boxes.append(union); used.formUnion(near)
            }
        }
        // A plot's square markers are not proof ends: they stand among its other rules, where an end mark has at most a
        // few fraction bars near it.
        let fragments = PageReferenceAnalyzer.fragments(on: page)
        let pageBox = page.bounds(for: .cropBox)
        return boxes.filter { box in
            guard rules.filter({ !$0.intersects(box.insetBy(dx: -1, dy: -1)) && $0.intersects(box.insetBy(dx: -24, dy: -24)) }).count < 6 else { return false }
            let column = ReferenceLayout.column(containing: box.midX, near: box.midY, fragments: fragments, page: pageBox)
            // A short page's lines can all stop before the margin the box is pushed to.
            let flush = box.maxX >= column.upperBound - 3
            let row = fragments.filter { min($0.bounds.maxY, box.maxY) - max($0.bounds.minY, box.minY) > box.height * 0.3 }
            if row.isEmpty { return flush && fragments.contains { isJustAbove($0.bounds, box) } }
            return row.contains { $0.bounds.maxX <= box.minX + 2 && (flush || box.minX - $0.bounds.maxX < 380) }
        }
    }

    /// Whether `line` ends within 40 pt above `box`, in the box's column or one to its left.
    static func isJustAbove(_ line: CGRect, _ box: CGRect) -> Bool {
        line.minY >= box.midY && line.minY - box.maxY <= 40 && line.minX < box.maxX
    }
}

/// Collects rules from a page's content stream, in page space: filled rectangles (`re` … `f`, as pdfTeX draws
/// rules) and stroked axis-aligned segments (`m` … `l` … `S`, as xdvipdfmx draws them).
final class RuleScanContext {
    private struct State { var ctm = CGAffineTransform.identity; var lineWidth: CGFloat = 1 }
    private var state = State()
    private var stack: [State] = []
    private var pendingRects: [CGRect] = []
    private var segments: [(CGPoint, CGPoint)] = []
    private var current: CGPoint?
    private(set) var rules: [CGRect] = []

    private static func context(_ info: UnsafeMutableRawPointer?) -> RuleScanContext? {
        info.map { Unmanaged<RuleScanContext>.fromOpaque($0).takeUnretainedValue() }
    }

    private static func numbers(_ scanner: CGPDFScannerRef, _ count: Int) -> [CGFloat]? {
        var values = [CGPDFReal](repeating: 0, count: count)
        for i in stride(from: count - 1, through: 0, by: -1) { guard CGPDFScannerPopNumber(scanner, &values[i]) else { return nil } }
        return values
    }

    private func fill() { rules += pendingRects; clearPath() }
    private func stroke() {
        let width = max(state.lineWidth * max(abs(state.ctm.a), abs(state.ctm.d)), 0.2)
        for (a, b) in segments {
            let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            if rect.width < 0.5 || rect.height < 0.5 { rules.append(rect.insetBy(dx: rect.width < 0.5 ? -width / 2 : 0, dy: rect.height < 0.5 ? -width / 2 : 0)) }
        }
        rules += pendingRects
        clearPath()
    }
    private func clearPath() { pendingRects = []; segments = []; current = nil }

    static func rules(on page: CGPDFPage) -> [CGRect] {
        let context = RuleScanContext()
        guard let table = CGPDFOperatorTableCreate() else { return [] }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            guard let c = RuleScanContext.context(info) else { return }; c.stack.append(c.state)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            guard let c = RuleScanContext.context(info) else { return }; if let s = c.stack.popLast() { c.state = s }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            guard let c = RuleScanContext.context(info), let v = RuleScanContext.numbers(scanner, 6) else { return }
            c.state.ctm = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(c.state.ctm)
        }
        CGPDFOperatorTableSetCallback(table, "w") { scanner, info in
            guard let c = RuleScanContext.context(info), let v = RuleScanContext.numbers(scanner, 1) else { return }
            c.state.lineWidth = v[0]
        }
        CGPDFOperatorTableSetCallback(table, "re") { scanner, info in
            guard let c = RuleScanContext.context(info), let v = RuleScanContext.numbers(scanner, 4) else { return }
            let rect = CGRect(x: v[0], y: v[1], width: v[2], height: v[3]).standardized.applying(c.state.ctm)
            if rect.width.isFinite, rect.height.isFinite, rect.width < 40, rect.height < 40 { c.pendingRects.append(rect) }
        }
        CGPDFOperatorTableSetCallback(table, "m") { scanner, info in
            guard let c = RuleScanContext.context(info), let v = RuleScanContext.numbers(scanner, 2) else { return }
            c.current = CGPoint(x: v[0], y: v[1]).applying(c.state.ctm)
        }
        CGPDFOperatorTableSetCallback(table, "l") { scanner, info in
            guard let c = RuleScanContext.context(info), let v = RuleScanContext.numbers(scanner, 2) else { return }
            let point = CGPoint(x: v[0], y: v[1]).applying(c.state.ctm)
            if let start = c.current, hypot(point.x - start.x, point.y - start.y) < 40 { c.segments.append((start, point)) }
            c.current = point
        }
        for fill in ["f", "F", "f*"] {
            CGPDFOperatorTableSetCallback(table, fill) { _, info in RuleScanContext.context(info)?.fill() }
        }
        for stroke in ["S", "s"] {
            CGPDFOperatorTableSetCallback(table, stroke) { _, info in RuleScanContext.context(info)?.stroke() }
        }
        for other in ["n", "B", "B*", "b", "b*", "W", "W*"] {
            CGPDFOperatorTableSetCallback(table, other) { _, info in RuleScanContext.context(info)?.clearPath() }
        }
        let stream = CGPDFContentStreamCreateWithPage(page)
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(context).toOpaque())
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        CGPDFContentStreamRelease(stream)
        CGPDFOperatorTableRelease(table)
        return context.rules
    }
}
