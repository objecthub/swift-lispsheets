//
//  CellSearchTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
import LispKitCS
@testable import LispSheets

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct CellSearchTests {

  private typealias Options = CellSearch.Options

  private let wholeCell = CellSearch.Options(kind: .wholeCell)
  private let expression = CellSearch.Options(isRegularExpression: true)
  private let formulas = CellSearch.Options(includesFormulas: true)

  private func makeModel(_ cells: [(String, String)],
                         initializer: String? = nil) async throws -> WorkbookModel {
    let model = WorkbookModel(codeTrust: CodeTrust(
      defaults: try #require(UserDefaults(suiteName: "test." + UUID().uuidString))))
    let id = try model.addSheet(named: "Sheet1")
    for (name, input) in cells {
      try model.setCell(input, at: try #require(CellPosition(name)), sheet: id)
    }
    if let initializer {
      try model.setSource(initializer, syntax: .lispkit, of: .sheetInitializer(id))
      try await model.runPrograms()
    }
    await model.waitUntilIdle()
    return model
  }

  private func result(_ text: String,
                      _ model: WorkbookModel,
                      _ options: CellSearch.Options = CellSearch.Options(),
                      area: String? = nil,
                      allSheets: Bool = false) throws -> CellSearch.Result {
    let search = try #require(try CellSearch(text, options))
    let area = area.flatMap { GridSelection($0)?.styleArea }
    let sources = model.searchSources(sheet: allSheets ? nil : model.workbook.sheets[0].id,
                                      area: area)
    return search.result(in: sources, settings: model.workbook.settings)
  }

  /// The names of the cells that match. Those in which nothing can be replaced are in brackets.
  private func find(_ text: String,
                    _ model: WorkbookModel,
                    _ options: CellSearch.Options = CellSearch.Options(),
                    area: String? = nil) throws -> [String] {
    return try self.result(text, model, options, area: area).matches.map {
      $0.canReplace ? $0.position.description : "(\($0.position))"
    }
  }

  private func replace(_ text: String,
                       _ replacement: String,
                       _ model: WorkbookModel,
                       _ options: CellSearch.Options = CellSearch.Options(),
                       allSheets: Bool = false) async throws -> WorkbookModel.ReplaceOutcome {
    let matches = try self.result(text, model, options, allSheets: allSheets).matches
    let search = try #require(try CellSearch(text, options))
    let outcome = try await model.replace(matches, with: replacement, search)
    await model.waitUntilIdle()
    return outcome
  }

  private func input(_ name: String, _ model: WorkbookModel, sheet: Int = 0) throws -> String? {
    let pos = try #require(CellPosition(name))
    return model.workbook.sheets[sheet].cells[pos]?.content?.input
  }

  // MARK: - Finding

  @Test func findsTextRowByRow() async throws {
    let model = try await self.makeModel([("B1", "Coffee"), ("A2", "tea"), ("A3", "iced coffee"),
                                          ("C1", "coffee cup"), ("A1", "Coffee")])
    #expect(try self.find("coffee", model) == ["A1", "B1", "C1", "A3"])
    #expect(try self.find("coffee", model, self.wholeCell) == ["A1", "B1"])
    #expect(try self.find("coffee", model, Options(matchesCase: true)) == ["C1", "A3"])
    #expect(try self.find("coffee", model, area: "A2:C9") == ["A3"])
    #expect(try self.find("^(tea|iced)", model, self.expression) == ["A2", "A3"])
    #expect(try self.find("^(tea|iced)", model) == [])
    #expect(try CellSearch("") == nil)
    #expect(throws: CellSearch.InvalidExpression.self) {
      try CellSearch("a)(b", Options(kind: .wholeCell, isRegularExpression: true))
    }
  }

  @Test(arguments: [
    (.startsWith, "count", ["A1", "A2", "B1"]), (.fullWord, "count", ["A1", "B1"]),
    (.wholeCell, "count", ["A1"]), (.contains, "count", ["A1", "A2", "B1", "A3"]),
    // Characters that do not belong to words
    (.fullWord, "-5", ["B2"]), (.startsWith, "$", ["B3"]), (.fullWord, "$", ["B3"]),
    (.fullWord, "5", ["B2", "B3"])
  ] as [(CellSearch.Kind, String, [String])])
  func findsWords(_ kind: CellSearch.Kind, _ text: String, _ expected: [String]) async throws {
    let model = try await self.makeModel([("A1", "Count"), ("A2", "counter"), ("A3", "account"),
                                          ("B1", "the count"), ("B2", "x -5"), ("B3", "US$5")])
    let found = try self.find(text, model, Options(kind: kind))
    #expect(Set(found) == Set(expected))
    // The same as a regular expression
    let pattern = NSRegularExpression.escapedPattern(for: text)
    #expect(try self.find(pattern, model, Options(kind: kind, isRegularExpression: true)) == found)
  }

  @Test func kindsApplyToAlternatives() async throws {
    let model = try await self.makeModel([("A1", "tea"), ("A2", "steam"), ("A3", "an ice"),
                                          ("A4", "iced")])
    #expect(try self.find("tea|ice", model, Options(kind: .fullWord, isRegularExpression: true))
              == ["A1", "A3"])
    #expect(try self.find("tea|ice", model, Options(kind: .startsWith, isRegularExpression: true))
              == ["A1", "A3", "A4"])
  }

  @Test func findsWhatCellsShow() async throws {
    let model = try await self.makeModel([("A1", "1250"), ("A2", "=A1 * 2"), ("A3", "=1 / 0"),
                                          ("A4", "'1250")])
    let id = model.workbook.sheets[0].id
    try model.changeStyles(in: StyleArea(columns: 0...0, rows: nil), ofSheet: id) {
      var format = ValueFormat(.number)
      format.decimals = 2
      format.grouping = true
      $0.format = format
    }
    #expect(try self.find("1250", model) == ["A1", "A4"])
    // The separators depend on the locale
    #expect(try self.find("2.?500.00", model, self.expression) == ["(A2)"])
    #expect(try self.find("1.250.00", model, self.expression) == ["(A1)"])
    #expect(try self.find("A1", model) == [])
    #expect(try self.find("a1", model, self.formulas) == ["A2"])
    #expect(try self.find("#error", model) == ["(A3)"])
  }

  @Test func countsHiddenCells() async throws {
    let model = try await self.makeModel([("A1", "x"), ("A2", "x"), ("B1", "x"), ("C3", "x")])
    let id = model.workbook.sheets[0].id
    try model.setHidden(true, rows: 1...1, ofSheet: id)
    try model.setHidden(true, columns: 1...1, ofSheet: id)
    let result = try self.result("x", model)
    #expect(result.matches.map(\.position.description) == ["A1", "C3"])
    #expect(result.hiddenCount == 2)
    #expect(try await self.replace("x", "y", model).count == 2)
    #expect(try self.input("A2", model) == "x")
  }

  @Test func skipsCheckboxes() async throws {
    let model = try await self.makeModel([("A1", "true"), ("A2", "=1 == 1"), ("B1", "'true")])
    #expect(try self.find("true", model) == ["A1", "B1", "(A2)"])
    try model.changeStyles(in: StyleArea(columns: 0...0, rows: nil),
                           ofSheet: model.workbook.sheets[0].id) {
      $0.format = ValueFormat(.checkbox)
    }
    #expect(try self.find("true", model) == ["B1"])
  }

  // MARK: - Replacing

  @Test(arguments: [
    // Read as if it was typed
    ("a12", "a", "", "12"), ("coffee Coffee", "coffee", "tea", "tea tea"),
    ("1250", "25", "3", "130"), ("2025-01-14", "2025", "2026", "2026-01-14"),
    ("1.50", "5", "6", "1.60"), ("abc", "abc", "", nil), ("x", "x", "$1", "$1"),
    ("x", "x", "\\n", "\\n"),
    // Text does not become a formula, and keeps its apostrophe
    ("a=1", "a", "", "'=1"), ("a", "a", "@b", "'@b"), ("a'b", "a", "", "''b"),
    ("'2025", "2025", "2026", "'2026"), ("'=a", "a", "b", "'=b"), ("12", "1", "=", "'=2"),
    // Expressions
    ("@(1 2 3)", "2", "4", "@(1 4 3)")
  ] as [(String, String, String, String?)])
  func replacesText(_ old: String, _ text: String, _ new: String, _ expected: String?) throws {
    let content = try #require(try CellContent(input: old))
    let search = try #require(try CellSearch(text))
    let replacement = search.replacement(in: content, with: new)
    #expect(replacement == .content(try expected.flatMap { try CellContent(input: $0) }))
  }

  @Test func replacesOnlyWords() throws {
    let content = try #require(try CellContent(input: "count counter account count"))
    for (kind, expected) in [(CellSearch.Kind.fullWord, "n counter account n"),
                             (.startsWith, "n ner account n")] {
      let search = try #require(try CellSearch("count", Options(kind: kind)))
      #expect(search.replacement(in: content, with: "n") ==
                .content(try CellContent(input: expected)))
    }
  }

  @Test func expressionsStayExpressions() throws {
    let content = try #require(try CellContent(input: "@(1 2)"))
    for (text, new) in [("(", ""), ("@", ""), ("(", "=(")] {
      let search = try #require(try CellSearch(text))
      #expect(search.replacement(in: content, with: new) == .invalid)
    }
  }

  @Test(arguments: [
    ("Smith John", "(\\w+) (\\w+)", "$2, $1", "John, Smith"), ("a-b", "-", "\\n", "a\nb"),
    ("a-b", "-", "\\$", "a$b"), ("a", "^", "b", "ba")
  ])
  func replacesGroups(_ old: String, _ text: String, _ new: String, _ expected: String) throws {
    let content = try #require(try CellContent(input: old))
    let search = try #require(try CellSearch(text, self.expression))
    #expect(search.replacement(in: content, with: new) ==
              .content(try CellContent(input: expected)))
  }

  @Test func replacesInFormulas() async throws {
    let model = try await self.makeModel([("A1", "1"), ("A2", "2"), ("B1", "=A1 + 1"),
                                          ("B2", "=sum(A1:A2)")])
    #expect(try await self.replace("A1", "A2", model).count == 0)
    let outcome = try await self.replace("A1 ", "A2 ", model, self.formulas)
    #expect(outcome == WorkbookModel.ReplaceOutcome(count: 1))
    #expect(try self.input("B1", model) == "=A2 + 1")
    #expect(model.state(of: try #require(CellPosition("B1")),
                        sheet: model.workbook.sheets[0].id)?.text == "3")
    // The first formula would not be valid
    #expect(try await self.replace("+", "(", model, self.formulas) ==
              WorkbookModel.ReplaceOutcome(count: 0, invalidCount: 1))
    #expect(try self.input("B1", model) == "=A2 + 1")
    // A formula cannot become text
    #expect(try await self.replace("=", "", model, self.formulas).invalidCount == 2)
  }

  @Test func isOneUndoStepOnAllSheets() async throws {
    let model = try await self.makeModel([("A1", "x1"), ("A2", "x2")])
    let other = try model.addSheet(named: "Sheet2")
    try model.setCell("x3", at: CellPosition(column: 0, row: 0), sheet: other)
    try model.toggleStyle(\.bold, in: StyleArea(columns: 0...0, rows: 0...0), ofSheet: other)
    await model.waitUntilIdle()
    let undoManager = UndoManager()
    undoManager.groupsByEvent = false
    model.undoManager = undoManager
    let original = model.workbook
    undoManager.beginUndoGrouping()
    let outcome = try await self.replace("x", "", model, allSheets: true)
    undoManager.endUndoGrouping()
    #expect(outcome.count == 3)
    #expect(undoManager.undoActionName == "Replace")
    #expect(try self.input("A2", model) == "2")
    #expect(try self.input("A1", model, sheet: 1) == "3")
    #expect(model.workbook.sheets[1].cells.values.first?.style?.bold == true)
    undoManager.undo()
    #expect(model.workbook == original)
    #expect(!undoManager.canUndo)
  }

  @Test func callsChangeHandlersOnce() async throws {
    let model = try await self.makeModel([("A1", "x"), ("A2", "x"), ("A3", "y")], initializer: """
      (define count 0)
      (add-change-handler! #f "A*" (lambda (sheet cells)
        (set! count (+ count 1))
        (cell-set! sheet "C1" count)
        (cell-set! sheet "C2" (length cells))))
      """)
    #expect(model.outcome.sheets.values.compactMap(\.error) == [])
    #expect(try await self.replace("x", "z", model).count == 2)
    #expect(try self.input("C1", model) == "1")
    #expect(try self.input("C2", model) == "2")
  }
}
