//
//  SortTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
import LispKit
import LispKitCS
@testable import LispSheets

/// Tests of sorting rows, for the user and for programs
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct SortTests {

  private let undoManager = UndoManager()
  private let red = CellStyle(background: StyleColor(red: 255, green: 0, blue: 0))
  private let line = CellBorders.Edge(color: nil, width: 1)
  private let sheetArea = StyleArea(columns: nil, rows: nil)

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  private func styleArea(_ name: String) throws -> StyleArea {
    return try #require(GridSelection(name)).styleArea
  }

  /// Creates a workbook whose first sheet has `rows`; empty texts are empty cells.
  private func makeModel(_ rows: [[String]],
                         initializer: String = "",
                         _ change: (inout WorkbookSheet) throws -> Void = { _ in })
      async throws -> WorkbookModel {
    var workbook = Workbook()
    workbook.settings.locale = "en_US"
    var sheet = WorkbookSheet(name: "Data")
    for (row, inputs) in rows.enumerated() {
      for (column, input) in inputs.enumerated() where !input.isEmpty {
        sheet.cells[CellPosition(column: column, row: row)] =
          Cell(try CellContent(input: input))
      }
    }
    sheet.initializer.syntax = .lispkit
    sheet.initializer.source = initializer
    try change(&sheet)
    workbook.sheets = [sheet, WorkbookSheet(name: "Other")]
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    model.undoManager = self.undoManager
    await model.waitUntilIdle()
    #expect(model.loadError == nil)
    return model
  }

  /// The inputs of a column up to the last row with content; empty cells are empty texts.
  private func inputs(_ column: String, _ model: WorkbookModel) throws -> [String] {
    let column = try #require(CellPosition.column(named: column))
    let cells = model.workbook.sheets[0].cells.filter { $0.value.content != nil }
    return (0...(cells.keys.map(\.row).max() ?? 0)).map { row in
      cells[CellPosition(column: column, row: row)]?.content?.input ?? ""
    }
  }

  private func text(_ name: String, _ model: WorkbookModel) throws -> String? {
    return model.state(of: try self.position(name), sheet: model.workbook.sheets[0].id)?.text
  }

  /// Sorts like the items of the context menu. The columns are names, with `-` for Z to A.
  private func sort(_ model: WorkbookModel,
                    by columns: String...,
                    in name: String? = nil,
                    hasHeader: Bool? = nil) async throws {
    let id = model.workbook.sheets[0].id
    let area = try name.map { try self.styleArea($0) } ?? self.sheetArea
    let sortArea = try #require(model.sortArea(in: area, ofSheet: id, hasHeader: hasHeader))
    try await model.sort(sortArea, by: try columns.map { column in
      SortColumn(column: try #require(CellPosition.column(named: column.filter { $0 != "-" })),
                 isDescending: column.hasPrefix("-"))
    }, ofSheet: id)
    await model.waitUntilIdle()
  }

  private func title(_ model: WorkbookModel, _ name: String? = nil) throws -> String? {
    let area = try name.map { try self.styleArea($0) } ?? self.sheetArea
    return model.sortArea(in: area, ofSheet: model.workbook.sheets[0].id)?.title
  }

  // MARK: - Order

  @Test func sortsNumbersExactly() async throws {
    let model = try await self.makeModel([["10"], ["9007199254740993"], ["-1.5"], ["2"],
                                          ["9007199254740992"]])
    try await self.sort(model, by: "A")
    #expect(try self.inputs("A", model) == ["-1.5", "2", "10", "9007199254740992",
                                            "9007199254740993"])
    try await self.sort(model, by: "-A")
    #expect(try self.inputs("A", model) == ["9007199254740993", "9007199254740992", "10", "2",
                                            "-1.5"])
  }

  @Test func sortsTextWithoutCaseAndWithNumbers() async throws {
    let model = try await self.makeModel([["item 10"], ["Zebra"], ["Item 2"], ["äpfel"],
                                          ["Banana"], ["apple"]])
    try await self.sort(model, by: "A")
    #expect(try self.inputs("A", model) == ["äpfel", "apple", "Banana", "Item 2", "item 10",
                                            "Zebra"].sorted {
      $0.compare($1, options: [.caseInsensitive, .numeric], range: nil,
                 locale: Locale(identifier: "en_US")) == .orderedAscending
    })
    #expect(try self.inputs("A", model).suffix(4) == ["Banana", "Item 2", "item 10", "Zebra"])
  }

  @Test func sortsKindsOfValues() async throws {
    let rows = [["", "empty"], ["=1 / 0 + undefined_name", "error"], ["true", "true"],
                ["=[1, 2]", "list"], ["b", "b"], ["2026-12-25", "date 2"], ["false", "false"],
                ["7", "7"], ["=\"\"", "empty text"], ["2026-01-02", "date 1"], ["=3 + 1", "4"]]
    let model = try await self.makeModel(rows)
    try await self.sort(model, by: "A", hasHeader: false)
    #expect(try self.inputs("B", model) == ["4", "7", "date 1", "date 2", "b", "false", "true",
                                            "list", "error", "empty", "empty text"])
    try await self.sort(model, by: "-A", hasHeader: false)
    #expect(try self.inputs("B", model) == ["true", "false", "b", "date 2", "date 1", "7", "4",
                                            "list", "error", "empty", "empty text"])
  }

  @Test func keepsOrderOfEqualValues() async throws {
    let model = try await self.makeModel([["b", "1"], ["a", "2"], ["B", "3"], ["A", "4"]])
    try await self.sort(model, by: "A")
    #expect(try self.inputs("B", model) == ["2", "4", "1", "3"])
    try await self.sort(model, by: "-A")
    #expect(try self.inputs("B", model) == ["1", "3", "2", "4"])
  }

  @Test func sortsBySeveralColumns() async throws {
    let model = try await self.makeModel([["Region", "Sales"], ["West", "3"], ["East", "1"],
                                          ["West", "9"], ["East", "5"]])
    try await self.sort(model, by: "A", "-B")
    #expect(try self.inputs("A", model) == ["Region", "East", "East", "West", "West"])
    #expect(try self.inputs("B", model) == ["Sales", "5", "1", "9", "3"])
  }

  @Test func movesEmptyRowsToTheEnd() async throws {
    let model = try await self.makeModel([["2", "x"], [], ["", "y"], ["1", "z"]])
    try await self.sort(model, by: "-A", hasHeader: false)
    #expect(try self.inputs("B", model) == ["x", "z", "y"])
  }

  // MARK: - Rows

  @Test func findsHeader() async throws {
    let model = try await self.makeModel([[], ["Name", "Born"], ["Ann", "2001-02-03"],
                                          ["Bob", "1999-01-01"]])
    #expect(try self.title(model) == "Rows 3–4")
    #expect(try self.title(model, "A2:B4") == "A3:B4")
    // Without a number or date below, nothing tells that it is a header
    #expect(try self.title(model, "A2:A4") == "A2:A4")
    #expect(try self.title(model, "A:B") == "A3:B4")
    #expect(try self.title(model, "A3:B3") == nil)
    #expect(try self.title(model, "D1:E9") == nil)
    let id = model.workbook.sheets[0].id
    #expect(model.sortArea(in: self.sheetArea, ofSheet: id, hasHeader: false)?.rows == 1...3)
    #expect(model.sortArea(in: self.sheetArea, ofSheet: id)?.header == 1)
  }

  @Test func findsHeaderOfFrozenRowsAndTables() async throws {
    let rows = [["a", "b"], ["x", "1"], ["y", "2"], ["z", "3"]]
    let frozen = try await self.makeModel(rows) { $0.layout.frozenRows = 2 }
    #expect(try self.title(frozen) == "Rows 3–4")
    #expect(try self.title(frozen, "A1:B4") == "A3:B4")
    let table = try await self.makeModel([["a", "b"], ["x", "p"], ["y", "q"]]) { sheet in
      sheet.tables = [TableDefinition(name: "t", source: .region(try #require(CellArea("A1:B3"))))]
    }
    #expect(try self.title(table) == "Rows 2–3")
  }

  @Test func leavesHiddenRowsInPlace() async throws {
    let model = try await self.makeModel([["4", "=A1"], ["3", "=A2"], ["2", "=A3"], ["1", "=A4"]]) {
      $0.layout.hiddenRows.insert(1...1)
      $0.layout.hiddenColumns.insert(1...1)
    }
    try await self.sort(model, by: "A")
    #expect(try self.inputs("A", model) == ["1", "3", "2", "4"])
    #expect(try self.inputs("B", model) == ["=A1", "=A2", "=A3", "=A4"])
    #expect(try self.text("B1", model) == "1")
  }

  // MARK: - Formulas

  @Test func adjustsReferences() async throws {
    let formulas = ["=B1", "=B1 + $B$1", "=sum(B1:B3)", "=sum(C$1:C1)", "=E9", "=Data.B1",
                    "=Other.B1", "=sum(B*)", "@=(+ B1 1)"]
    let model = try await self.makeModel([["3"] + formulas, ["2"], ["1"]])
    try await self.sort(model, by: "A")
    let row = try "BCDEFGHIJ".map { try #require(self.inputs(String($0), model).last) }
    #expect(row == ["=B3", "=B3 + $B$1", "=sum(B1:B3)", "=sum(C$1:C3)", "=E9", "=Data.B3",
                    "=Other.B1", "=sum(B*)", "@=(+ B3 1)"])
  }

  @Test func adjustsReferencesBeforeTheSheet() async throws {
    let model = try await self.makeModel([["3"], ["2"], ["1", "=A2", "@=A2"]])
    try await self.sort(model, by: "A")
    #expect(try self.inputs("B", model).first == "=#REF")
    #expect(try self.inputs("C", model).first == "@=|#REF|")
  }

  @Test func leavesReferencesBesideSelection() async throws {
    let model = try await self.makeModel([["7", "2", "=A1 + B1", "=sum(A1:B1)"],
                                          ["8", "1", "=A2 + B2", "=sum(A2:B2)"]])
    try await self.sort(model, by: "B", in: "B1:D2")
    #expect(try self.inputs("A", model) == ["7", "8"])
    #expect(try self.inputs("B", model) == ["1", "2"])
    #expect(try self.inputs("C", model) == ["=A2 + B1", "=A1 + B2"])
    #expect(try self.inputs("D", model) == ["=sum(A2:B2)", "=sum(A1:B1)"])
  }

  @Test func sortsByResults() async throws {
    let model = try await self.makeModel([["1", "=10 - A1"], ["2", "=10 - A2"], ["3", "=10 - A3"]])
    try await self.sort(model, by: "B")
    #expect(try self.inputs("A", model) == ["3", "2", "1"])
    #expect(try self.inputs("B", model) == ["=10 - A1", "=10 - A2", "=10 - A3"])
    #expect(try self.text("B1", model) == "7" && self.text("B3", model) == "9")
  }

  @Test func computesPendingFormulasFirst() async throws {
    let model = try await self.makeModel([["1", "=10 - A1"], ["2", "=10 - A2"]])
    let id = model.workbook.sheets[0].id
    let area = try #require(model.sortArea(in: self.sheetArea, ofSheet: id))
    try model.setContent(try CellContent(input: "20"), at: self.position("A1"), sheet: id)
    // The formulas have not been computed since the edit
    try await model.sort(area, by: [SortColumn(column: 1, isDescending: true)], ofSheet: id)
    await model.waitUntilIdle()
    #expect(try self.inputs("A", model) == ["2", "20"])
  }

  // MARK: - Looks and merged cells

  @Test func movesStylesButNoBorders() async throws {
    let model = try await self.makeModel([["2"], ["1"]]) { sheet in
      sheet.setStyle(self.red, at: try self.position("A1"))
      sheet.setBorder(self.line, .top, at: try self.position("A1"), CellStyle())
      sheet.styles.rows[0] = CellStyle(bold: true)
      sheet.layout.rowHeights[0] = 50
    }
    try await self.sort(model, by: "A")
    let sheet = model.workbook.sheets[0]
    let (first, second) = (try self.position("A1"), try self.position("A2"))
    #expect(sheet.effectiveStyle(at: first, workbookStyle: CellStyle()).background == nil)
    #expect(sheet.effectiveStyle(at: second, workbookStyle: CellStyle()).background ==
              self.red.background)
    #expect(sheet.effectiveStyle(at: second, workbookStyle: CellStyle()).bold == true)
    #expect(sheet.border(.top, at: first, workbookStyle: CellStyle()) == self.line)
    #expect(sheet.border(.top, at: second, workbookStyle: CellStyle()) == nil)
    #expect(sheet.layout.rowHeights == [1: 50])
  }

  @Test func keepsLookOfSelectedCells() async throws {
    let model = try await self.makeModel([["2", "x"], ["1", "y"]]) { sheet in
      sheet.styles.rows[0] = CellStyle(bold: true)
      sheet.layout.rowHeights[0] = 50
    }
    try await self.sort(model, by: "A", in: "A1:A2")
    let sheet = model.workbook.sheets[0]
    func isBold(_ name: String) throws -> Bool {
      return sheet.effectiveStyle(at: try self.position(name), workbookStyle: CellStyle()).bold ??
        false
    }
    #expect(try !isBold("A1") && isBold("A2") && isBold("B1") && !isBold("B2"))
    #expect(try self.inputs("B", model) == ["x", "y"])
    #expect(sheet.styles.rows.keys.sorted() == [0] && sheet.layout.rowHeights == [0: 50])
  }

  @Test func movesMergedCellsOfRows() async throws {
    let model = try await self.makeModel([["2", "x"], ["1", "y", "z"]]) { sheet in
      sheet.layout.mergedAreas = MergedAreas([try #require(CellArea("B1:C1"))])
    }
    try await self.sort(model, by: "A")
    #expect(model.workbook.sheets[0].layout.mergedAreas.areas.map(\.description) == ["B2:C2"])
    #expect(try self.inputs("B", model) == ["y", "x"])
    #expect(try self.inputs("C", model) == ["z", ""])
  }

  @Test func refusesToSort() async throws {
    let merged = try await self.makeModel([["2", "x"], ["1", "", "c"], ["0", "a", "b"]]) { sheet in
      sheet.layout.mergedAreas = MergedAreas([try #require(CellArea("B1:B2")),
                                              try #require(CellArea("C3:D3"))])
    }
    let workbook = merged.workbook
    let (rows, columns) = (try #require(CellArea("B1:B2")), try #require(CellArea("C3:D3")))
    await #expect(throws: SortError.mergedRows(rows)) {
      try await self.sort(merged, by: "A")
    }
    await #expect(throws: SortError.partlySelected(columns)) {
      try await self.sort(merged, by: "C", in: "C1:C3", hasHeader: false)
    }
    #expect(merged.workbook == workbook)
    let table = try await self.makeModel([["a", "1"], ["name", "n"], ["b", "2"]]) { sheet in
      sheet.tables = [TableDefinition(name: "t", source: .region(try #require(CellArea("A2:B3"))))]
    }
    await #expect(throws: SortError.tableNames("t")) {
      try await self.sort(table, by: "A", hasHeader: false)
    }
  }

  @Test func needsTrustForFormulas() async throws {
    var workbook = Workbook()
    var sheet = WorkbookSheet(name: "Data")
    for (name, input) in ["A1": "2", "A2": "1", "B1": "=A1", "B2": "=A2"] {
      sheet.cells[try self.position(name)] = Cell(try CellContent(input: input))
    }
    workbook.sheets = [sheet]
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(opening: workbook, codeTrust: CodeTrust(defaults: defaults))
    await model.waitUntilIdle()
    try #require(!model.isTrusted)
    let first = try self.position("B1")
    await #expect(throws: SortError.notTrusted(first)) {
      try await self.sort(model, by: "B", hasHeader: false)
    }
    try await self.sort(model, by: "A", hasHeader: false)
    #expect(try self.inputs("A", model) == ["1", "2"])
  }

  // MARK: - Undo and handlers

  @Test func isOneUndoStepWithoutHandlers() async throws {
    let model = try await self.makeModel([["2", "=A1 * 2"], ["1", "=A2 * 2"]], initializer: """
      (add-change-handler! #f "A1:A2" (lambda (sheet cells) (cell-set! sheet "D1" "called")))
      """)
    let old = model.workbook
    try await self.sort(model, by: "A")
    #expect(try self.inputs("A", model) == ["1", "2"])
    #expect(try self.text("B1", model) == "2" && self.text("D1", model) == nil)
    let sorted = model.workbook
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(model.workbook == old)
    #expect(try self.text("B1", model) == "4")
    self.undoManager.redo()
    await model.waitUntilIdle()
    #expect(model.workbook == sorted)
    #expect(try self.text("B1", model) == "2")
  }

  // MARK: - Programs

  /// Runs a command that evaluates `body`.
  private func run(_ body: String, _ rows: [[String]]) async throws -> WorkbookModel {
    let model = try await self.makeModel(
      rows, initializer: "(add-command! \"Test\" (lambda () \(body)))")
    #expect(model.outcome.sheets.values.compactMap(\.error) == [])
    let command = try #require(model.commands.first)
    try await model.runCommand(command, sheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
    return model
  }

  @Test func sortsInPrograms() async throws {
    let rows = [["Name", "N"], ["a", "1", "=B2 * 2"], ["b", "3", "=B3 * 2"], ["a", "2", "=B4 * 2"]]
    var model = try await self.run(
      "(range-sort! #f \"A2:C4\" '((\"A\" . descending) (\"B\" . ascending)))", rows)
    #expect(model.commandError == nil)
    #expect(try self.inputs("B", model) == ["N", "3", "1", "2"])
    #expect(try self.inputs("C", model) == ["", "=B2 * 2", "=B3 * 2", "=B4 * 2"])
    #expect(try self.text("C2", model) == "6")
    // The formulas depend on a value that the program has just changed
    model = try await self.run("""
      (cell-set! #f "B2" 10)
      (range-sort! #f "*2:*4" '("C"))
      (cell-set! #f "E1" (cell-ref #f 2 3))
      """, rows)
    #expect(model.commandError == nil)
    #expect(try self.inputs("B", model) == ["N", "2", "3", "10"])
    #expect(try self.inputs("E", model).first == "20")
  }

  @Test(arguments: [
    "(range-sort! #f \"A1:B2\" '())", "(range-sort! #f \"A1:B2\" '(\"C\"))",
    "(range-sort! #f \"A1:B2\" '((\"A\" . up)))", "(range-sort! #f \"A1:B2\" '(\"1\"))"
  ])
  func checksArguments(_ body: String) async throws {
    let model = try await self.run(body, [["2"], ["1"]])
    #expect(model.commandError != nil)
    #expect(try self.inputs("A", model) == ["2", "1"])
  }
}
