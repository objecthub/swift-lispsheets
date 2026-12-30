//
//  CellFinderTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
@testable import LispSheets

/// Tests of the state of the find bar
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct CellFinderTests {

  private typealias Search = SearchHistory.Search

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
      self.history.add(replacement: "r\(index)")
    }
    #expect(self.history.searches.map(\.text) == (6...20).reversed().map { "\($0)" })
    #expect(self.history.replacements == (6...20).reversed().map { "r\($0)" })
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
    self.history.add(Search(text: "20", isRegularExpression: true))
    #expect(self.history.searches.prefix(3).map(\.text) == ["20", "20", "10"])
    #expect(self.history.searches.prefix(2).map(\.isRegularExpression) == [true, false])
    #expect(self.history.searches.count == SearchHistory.maxCount)
    let stored = SearchHistory(defaults: self.defaults)
    #expect(stored.searches == self.history.searches)
    #expect(stored.replacements == self.history.replacements)
    self.history.clear()
    #expect(self.history.searches.isEmpty && self.history.replacements.isEmpty)
    #expect(SearchHistory(defaults: self.defaults).searches.isEmpty)
  }

  @Test func readsOldSearches() {
    // The first version did not store all options
    self.defaults.set(Data("""
      [{"text": "a", "isRegularExpression": true}, {"text": "b", "isRegularExpression": false},
       {"text": "c", "kind": "unknown"}]
      """.utf8), forKey: "RecentSearches")
    #expect(SearchHistory(defaults: self.defaults).searches ==
              [Search(text: "a", isRegularExpression: true), Search(text: "b"), Search(text: "c")])
  }

  @Test func recordsAndRestoresSearches() {
    let finder = CellFinder(history: self.history)
    finder.text = "a.c"
    finder.options = CellSearch.Options(matchesCase: true, kind: .fullWord,
                                        isRegularExpression: true)
    finder.recordReplacement()
    #expect(self.history.searches ==
              [Search(text: "a.c", matchesCase: true, kind: .fullWord, isRegularExpression: true)])
    #expect(self.history.replacements.isEmpty)
    finder.text = "b"
    finder.options = CellSearch.Options(includesFormulas: true)
    finder.wrapsAround = false
    finder.replacement = "c"
    finder.recordReplacement()
    #expect(self.history.searches.map(\.text) == ["b", "a.c"])
    #expect(self.history.replacements == ["c"])
    finder.use(self.history.searches[1])
    #expect(finder.text == "a.c")
    // Where to search stays as it is
    #expect(finder.options == CellSearch.Options(matchesCase: true, kind: .fullWord,
                                                 isRegularExpression: true,
                                                 includesFormulas: true))
    #expect(!finder.wrapsAround)
  }
}
