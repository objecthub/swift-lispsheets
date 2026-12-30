//
//  CellFinderTests.swift
//  LispSheetsTests
//

import SwiftUI
import Testing
@testable import LispSheets

/// Tests of the state of the find bar
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct CellFinderTests {

  private typealias Search = SearchHistory.Search
  private typealias Replacement = SearchHistory.Replacement

  private let defaults: UserDefaults
  private let history: SearchHistory

  init() throws {
    self.defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    self.history = SearchHistory(defaults: self.defaults)
  }

  @Test func wrapsAroundIfWanted() async throws {
    let model = WorkbookModel(codeTrust: CodeTrust(defaults: self.defaults))
    let first = try model.addSheet(named: "Sheet1")
    let second = try model.addSheet(named: "Sheet2")
    let top = CellPosition(column: 0, row: 0)
    let bottom = CellPosition(column: 0, row: 4)
    try model.setCell("x", at: top, sheet: first)
    try model.setCell("x", at: bottom, sheet: second)
    await model.waitUntilIdle()
    let finder = CellFinder(history: self.history)
    finder.text = "x"
    finder.setScope(.allSheets, sheet: first, selection: nil)
    finder.open(showsMatch: true)
    await withCheckedContinuation { continuation in
      finder.update(finder.query(sheet: first), model) {
        continuation.resume()
      }
    }
    func match(_ pos: CellPosition, _ sheet: SheetID, isForward: Bool) -> CellPosition? {
      return finder.match(after: pos, sheet: sheet, sheets: [first, second],
                          isForward: isForward)?.position
    }
    #expect(finder.matches.count == 2)
    #expect(match(bottom, second, isForward: true) == top)
    #expect(match(top, first, isForward: false) == bottom)
    finder.wrapsAround = false
    #expect(match(bottom, second, isForward: true) == nil)
    #expect(match(top, first, isForward: false) == nil)
    #expect(match(top, first, isForward: true) == bottom)
    #expect(match(bottom, second, isForward: false) == top)
  }

  @Test func keepsTheLastSearches() {
    for index in 1...20 {
      self.history.add(Search(text: "\(index)"))
      self.history.add(Replacement(search: Search(text: "\(index)"), text: "r\(index)"))
    }
    #expect(self.history.searches.map(\.text) == (6...20).reversed().map { "\($0)" })
    #expect(self.history.replacements.map(\.text) == (6...20).reversed().map { "r\($0)" })
    #expect(self.history.replacements.map(\.search) == self.history.searches)
    // Nothing is there twice
    self.history.add(Search(text: "10"))
    self.history.add(Search(text: ""))
    #expect(self.history.searches.prefix(2).map(\.text) == ["10", "20"])
    #expect(self.history.searches.count == SearchHistory.maxCount)
    // The same text with other options replaces the old entry
    let search = Search(text: "20", matchesCase: true, kind: .wholeCell)
    self.history.add(search)
    #expect(self.history.searches.first == search)
    #expect(self.history.searches.prefix(3).map(\.text) == ["20", "10", "19"])
    // But a regular expression is another search
    self.history.add(Search(text: "20", kind: .regularExpression))
    #expect(self.history.searches.prefix(3).map(\.text) == ["20", "20", "10"])
    #expect(self.history.searches.prefix(2).map(\.kind) == [.regularExpression, .wholeCell])
    #expect(self.history.searches.count == SearchHistory.maxCount)
    let stored = SearchHistory(defaults: self.defaults)
    #expect(stored.searches == self.history.searches)
    #expect(stored.replacements == self.history.replacements)
    self.history.clear()
    #expect(self.history.searches.isEmpty && self.history.replacements.isEmpty)
    #expect(SearchHistory(defaults: self.defaults).searches.isEmpty)
  }

  @Test func keepsPairsOfReplacements() {
    let pairs = [("a", "b"), ("a", "c"), ("d", "b"), ("a", "")]
    for (old, new) in pairs {
      self.history.add(Replacement(search: Search(text: old), text: new))
    }
    #expect(self.history.replacements.map(\.search.text) == ["a", "d", "a", "a"])
    #expect(self.history.replacements.map(\.text) == ["", "b", "c", "b"])
    // The same pair with other options replaces the old entry
    let replacement = Replacement(search: Search(text: "a", matchesCase: true), text: "b")
    self.history.add(replacement)
    #expect(self.history.replacements.map(\.text) == ["b", "", "b", "c"])
    #expect(self.history.replacements.first == replacement)
    self.history.add(Replacement(search: Search(text: ""), text: "b"))
    #expect(self.history.replacements.count == 4)
    // The first version stored only the new texts
    self.defaults.set(["b", "c"], forKey: "RecentReplacements")
    #expect(SearchHistory(defaults: self.defaults).replacements == self.history.replacements)
    #expect(self.defaults.object(forKey: "RecentReplacements") == nil)
  }

  @Test func readsOldSearches() {
    // The first version did not store all options
    self.defaults.set(Data("""
      [{"text": "a", "isRegularExpression": true}, {"text": "b", "isRegularExpression": false},
       {"text": "c", "kind": "unknown"}]
      """.utf8), forKey: "RecentSearches")
    #expect(SearchHistory(defaults: self.defaults).searches ==
              [Search(text: "a", kind: .regularExpression), Search(text: "b"), Search(text: "c")])
  }

  @Test func recordsAndRestoresSearches() {
    let finder = CellFinder(history: self.history)
    finder.text = "a.c"
    finder.options = CellSearch.Options(matchesCase: true, kind: .regularExpression)
    finder.recordReplacement()
    #expect(self.history.searches ==
              [Search(text: "a.c", matchesCase: true, kind: .regularExpression)])
    // The matches were deleted
    #expect(self.history.replacements ==
              [Replacement(search: self.history.searches[0], text: "")])
    finder.text = "b"
    finder.options = CellSearch.Options(includesFormulas: true)
    finder.wrapsAround = false
    finder.replacement = "c"
    finder.recordReplacement()
    #expect(self.history.searches.map(\.text) == ["b", "a.c"])
    #expect(self.history.replacements.first ==
              Replacement(search: Search(text: "b", wrapsAround: false), text: "c"))
    finder.use(self.history.searches[1])
    #expect(finder.text == "a.c")
    // Where to search stays as it is
    #expect(finder.options == CellSearch.Options(matchesCase: true, kind: .regularExpression,
                                                 includesFormulas: true))
    #expect(finder.wrapsAround)
    // This also restores what was searched
    #expect(!finder.showsReplace)
    finder.use(self.history.replacements[0])
    #expect(finder.text == "b" && finder.replacement == "c" && finder.showsReplace)
    #expect(finder.options == CellSearch.Options(includesFormulas: true))
    #expect(!finder.wrapsAround)
  }

  /// Everything that the user can choose in the bar belongs to the history, except for the button
  /// for formulas and the sheet selector.
  @Test(arguments: [CellSearch.Kind.startsWith, .fullWord, .wholeCell, .regularExpression])
  func storesEverythingButWhereToSearch(_ kind: CellSearch.Kind) {
    let old = CellFinder(history: self.history)
    old.text = "a.c"
    old.replacement = "$0"
    old.options = CellSearch.Options(matchesCase: true, kind: kind, includesFormulas: true)
    old.wrapsAround = false
    old.setScope(.allSheets, sheet: nil, selection: nil)
    old.recordReplacement()
    // As after starting the app again
    let stored = SearchHistory(defaults: self.defaults)
    #expect(stored.searches.count == 1 && stored.replacements.count == 1)
    var expected = old.options
    expected.includesFormulas = false
    for usesReplacement in [false, true] {
      let new = CellFinder(history: stored)
      if usesReplacement {
        new.use(stored.replacements[0])
      } else {
        new.use(stored.searches[0])
      }
      #expect(new.text == old.text)
      #expect(new.options == expected)
      #expect(new.wrapsAround == old.wrapsAround)
      #expect(new.replacement == (usesReplacement ? old.replacement : ""))
      #expect(new.showsReplace == usesReplacement)
      #expect(new.scope == .sheet)
    }
  }

  @Test func convertsCombinedExpressions() throws {
    // Expressions could be combined with the other kinds of match
    let kinds = ["contains", "startsWith", "fullWord", "wholeCell"]
    self.defaults.set(try JSONSerialization.data(withJSONObject: kinds.map {
      ["text": "a|b", "kind": $0, "isRegularExpression": true]
    }), forKey: "RecentSearches")
    let history = SearchHistory(defaults: self.defaults)
    #expect(history.searches.map(\.text) ==
              ["a|b", "\\b(?:a|b)", "\\b(?:a|b)\\b", "^(?:a|b)$"])
    #expect(history.searches.allSatisfy { $0.kind == .regularExpression })
    // They are converted only once
    history.add(Search(text: "c"))
    #expect(SearchHistory(defaults: self.defaults).searches == history.searches)
  }

  @Test func readsPairsWithoutAllOptions() {
    self.defaults.set(Data("""
      [{"search": {"text": "a", "matchesCase": true, "kind": "fullWord",
                   "isRegularExpression": false}, "text": "b"}]
      """.utf8), forKey: "RecentReplacementPairs")
    let search = Search(text: "a", matchesCase: true, kind: .fullWord, wrapsAround: true)
    #expect(SearchHistory(defaults: self.defaults).replacements ==
              [Replacement(search: search, text: "b")])
  }

  #if os(macOS)
  /// The find bar with the active cell `pos`
  private struct Bar: View {
    let model: WorkbookModel
    let finder: CellFinder
    let sheet: SheetID
    let pos: CellPosition
    @FocusState private var focus: WorkbookView.Field?

    var body: some View {
      FindBar(model: self.model, finder: self.finder, sheet: self.sheet,
              selection: GridSelection(self.pos), focus: self.$focus, isEditable: true) { _ in }
    }
  }

  /// The text field gets the space that the sheet selector does not need, so its length would
  /// change from match to match.
  @Test func selectorDoesNotDependOnTheActiveCell() throws {
    let model = WorkbookModel(codeTrust: CodeTrust(defaults: self.defaults))
    let sheet = try model.addSheet(named: "Sheet1")
    let finder = CellFinder(history: self.history)
    func width(_ name: String) throws -> CGFloat {
      let bar = Bar(model: model, finder: finder, sheet: sheet,
                    pos: try #require(CellPosition(name)))
      return NSHostingView(rootView: bar.fixedSize()).fittingSize.width
    }
    let old = try width("A1")
    #expect(old > 300)
    #expect(try width("AB120") == old)
    // Neither does it depend on the message
    finder.showsReplace = true
    #expect(try width("A1") == old)
    finder.message = String(repeating: "Replaced in 2 cells. ", count: 5)
    #expect(try width("A1") == old)
    finder.message = nil
    // The cells that were chosen have a name, but it stays the same
    finder.setScope(.selection, sheet: sheet, selection: GridSelection("A1:AB120"))
    let new = try width("A1")
    #expect(new > old)
    #expect(try width("AB120") == new)
  }
  #endif
}
