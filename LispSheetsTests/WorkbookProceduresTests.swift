//
//  WorkbookProceduresTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
import LispKit
import LispKitCS
@testable import LispSheets

/// Tests of `(lispsheets workbook)`, of commands, change handlers and `populate`
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct WorkbookProceduresTests {

  nonisolated private struct Assets: AssetStore {
    let data: [String: Data]

    func data(ofAsset name: String) throws -> Data {
      guard let data = self.data[name] else {
        throw CocoaError(.fileNoSuchFile)
      }
      return data
    }
  }

  /// Models only have a weak reference to it
  private let undoManager = UndoManager()

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  /// Creates a workbook with a sheet `Data` and a sheet `Other`.
  private func makeWorkbook(_ cells: [String: String] = [:],
                            initializer: String = "") throws -> Workbook {
    var workbook = Workbook()
    var sheet = WorkbookSheet(name: "Data")
    for (pos, input) in cells {
      sheet.cells[try self.position(pos)] = Cell(try CellContent(input: input))
    }
    sheet.initializer.syntax = .lispkit
    sheet.initializer.source = initializer
    workbook.sheets = [sheet, WorkbookSheet(name: "Other")]
    return workbook
  }

  private func makeModel(_ workbook: Workbook) async throws -> WorkbookModel {
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    model.undoManager = self.undoManager
    await model.waitUntilIdle()
    #expect(model.loadError == nil)
    return model
  }

  /// Creates a workbook with a command that evaluates `body`, and runs it.
  private func run(_ body: String,
                   _ cells: [String: String] = [:]) async throws -> WorkbookModel {
    let model = try await self.makeModel(
      try self.makeWorkbook(cells, initializer: "(add-command! \"Test\" (lambda () \(body)))"))
    #expect(model.outcome.sheets.values.compactMap(\.error) == [])
    try await self.runCommand(model)
    return model
  }

  private func runCommand(_ model: WorkbookModel, _ index: Int = 0) async throws {
    let command = try #require(model.commands.dropFirst(index).first)
    try await model.runCommand(command, sheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
  }

  private func input(_ name: String, _ model: WorkbookModel, sheet: Int = 0) throws -> String? {
    return model.workbook.sheets[sheet].cells[try self.position(name)]?.content?.input
  }

  private func text(_ name: String, _ model: WorkbookModel, sheet: Int = 0) throws -> String? {
    return model.state(of: try self.position(name), sheet: model.workbook.sheets[sheet].id)?.text
  }

  // MARK: - Cells and ranges

  @Test func commandsWriteCells() async throws {
    let model = try await self.run("""
      (cell-set! #f "A1" 5)
      (cell-set! (current-sheet) "A2" "=A1")
      (cell-set! (workbook-sheet "Other") "B1" '(1 2))
      (cell-formula-set! #f "A3" "A1 * 2")
      (cell-formula-set! #f "A4" "(+ A1 1)" 'lispkit)
      (cell-input-set! #f "A5" "1e3")
      (cell-clear! #f "C1")
      (cell-set! #f "C2" (void))
      """, ["A1": "1", "B1": "=A1 + 1", "C1": "x", "C2": "y"])
    #expect(model.commandError == nil)
    #expect(try self.text("A1", model) == "5")
    #expect(try self.input("A2", model) == "'=A1")
    #expect(try self.text("A3", model) == "10")
    #expect(try self.input("A4", model) == "@=(+ A1 1)")
    #expect(try self.text("A4", model) == "6")
    #expect(try self.input("A5", model) == "1e3")
    #expect(try self.text("B1", model) == "6")
    #expect(try self.input("C1", model) == nil)
    #expect(try self.input("C2", model) == nil)
    #expect(try self.input("B1", model, sheet: 1) == "@(1 2)")
  }

  @Test func programsReadWhatTheyWrite() async throws {
    let model = try await self.run("""
      (let ((before (cell-ref #f 1 0)))
        (cell-set! #f "A1" 10)
        (cell-set! #f "C1" (list before (cell-ref #f 1 0)
                                 (cell-formula #f "B1") (cell-input #f "B1")
                                 (cell-formula #f "A1") (cell-input #f "A1"))))
      """, ["A1": "1", "B1": "=A1 + 1"])
    #expect(model.commandError == nil)
    #expect(try self.input("C1", model) == "@(2 11 \"A1 + 1\" \"=A1 + 1\" #f \"10\")")
  }

  @Test func commandsWriteRanges() async throws {
    let model = try await self.run("""
      (range-set! #f "A1:B2" '((1 2) #(3 4)))
      (range-set! #f "D1" '(("a" "b" "c")))
      (range-fill! #f "A4:B5" 0)
      (range-clear! #f "F*")
      """, ["F1": "1", "F9": "2", "G1": "3"])
    #expect(model.commandError == nil)
    let cells = model.workbook.sheets[0].cells
    let inputs = cells.mapValues { $0.content?.input ?? "" }
    let expected = ["A1": "1", "B1": "2", "A2": "3", "B2": "4", "D1": "a", "E1": "b", "F1": "c",
                    "A4": "0", "B4": "0", "A5": "0", "B5": "0", "G1": "3"]
    // The last call has also cleared F1, which the second one has set
    #expect(inputs == Dictionary(uniqueKeysWithValues:
      try expected.filter { $0.key != "F1" }.map { (try self.position($0.key), $0.value) }))
  }

  // MARK: - Finding and replacing

  /// Returns the names of the cells that `(range-find arguments)` finds.
  private func find(_ arguments: String, _ cells: [String: String]) async throws -> String? {
    let model = try await self.run(
      "(cell-set! #f \"Z9\" (map cell-name (range-find \(arguments))))", cells)
    #expect(model.commandError == nil)
    return try self.input("Z9", model)
  }

  @Test func programsFindCells() async throws {
    let cells = ["A1": "Green tea", "B1": "Steam", "A2": "tea",
                 "C2": "=string-append(\"te\", \"a\")", "A3": "=tea", "B3": "=1 + 1"]
    #expect(try await self.find("#f #f \"TEA\"", cells) == "@(\"A1\" \"B1\" \"A2\" \"C2\")")
    #expect(try await self.find("#f \"A*\" \"tea\"", cells) == "@(\"A1\" \"A2\")")
    #expect(try await self.find("#f \"A1:B1\" \"TEA\" 'match-case", cells) == "@()")
    #expect(try await self.find("#f #f \"tea\" 'full-word", cells) == "@(\"A1\" \"A2\" \"C2\")")
    #expect(try await self.find("#f #f \"tea\" 'whole-cell", cells) == "@(\"A2\" \"C2\")")
    #expect(try await self.find("#f #f \"st\" 'starts-with", cells) == "@(\"B1\")")
    #expect(try await self.find("#f #f \"^.t\" 'regular-expression", cells) == "@(\"B1\")")
    #expect(try await self.find("#f #f \"#ERROR\"", cells) == "@(\"A3\")")
    #expect(try await self.find("#f \"*3\" \"1 +\" 'formulas", cells) == "@(\"B3\")")
    #expect(try await self.find("#f #f \"\"", cells) == "@()")
    #expect(try await self.find("(workbook-sheet \"Other\") #f \"tea\"", cells) == "@()")
  }

  @Test func programsFindWhatTheyWrite() async throws {
    let model = try await self.run("""
      (cell-set! #f "A1" 5)
      (range-style-update! #f "A1:B1" '((format . percent)))
      (rows-hide! #f 0)
      (for-each (lambda (cell) (cell-set! #f (cell-id #f 3 (cell-id-column cell)) (cell-ref cell)))
                (range-find #f "A1:C1" "%"))
      """, ["A1": "1", "B1": "=A1 + 1", "C1": "5"])
    #expect(model.commandError == nil)
    #expect(try self.input("D1", model) == "5")
    #expect(try self.input("D2", model) == "6")
    #expect(try self.input("D3", model) == nil)
  }

  @Test func programsReplaceText() async throws {
    let cells = ["A1": "tea and Tea", "A2": "a12", "A3": "=len(\"tea\")", "A4": "Doe, Jane",
                 "A5": "x1 + 1", "B1": "tea"]
    let model = try await self.run("""
      (rows-hide! #f 0)
      (cell-set! #f "D1" (range-replace! #f "A*" "tea" "ice"))
      (cell-set! #f "D2" (range-replace! #f "A2" "a" ""))
      (cell-set! #f "D3"
                 (range-replace! #f "A4" "^(\\\\w+), (\\\\w+)$" "$2 $1" 'regular-expression))
      (cell-set! #f "D4" (range-replace! #f "A5" "x" "="))
      (cell-set! #f "D5" (range-replace! #f #f "" "y"))
      """, cells)
    #expect(model.commandError == nil)
    #expect(try self.input("A1", model) == "ice and ice")
    #expect(try self.input("A2", model) == "12")
    #expect(try self.input("A3", model) == cells["A3"])
    #expect(try self.input("A4", model) == "Jane Doe")
    #expect(try self.input("A5", model) == "'=1 + 1")
    #expect(try self.input("B1", model) == "tea")
    #expect(try ["D1", "D2", "D3", "D4", "D5"].map { try self.input($0, model) }
              == ["1", "1", "1", "1", "0"])
    self.undoManager.undo()
    #expect(try self.input("A1", model) == "tea and Tea")
    #expect(try self.input("D1", model) == nil)
  }

  @Test func programsReplaceInFormulas() async throws {
    let model = try await self.run("""
      (cell-set! #f "C1" (range-replace! #f "A1:A2" "2" "3" 'formulas))
      (cell-set! #f "C2" (cell-ref #f 0 0))
      (cell-set! #f "C3" (range-replace! #f "A1" "3" "(" 'formulas))
      """, ["A1": "=1 + 2", "A2": "2"])
    #expect(model.commandError == nil)
    #expect(try self.input("C1", model) == "2")
    #expect(try self.input("A2", model) == "3")
    #expect(try self.input("C2", model) == "4")
    #expect(try self.input("C3", model) == "0")
    #expect(try self.input("A1", model) == "=1 + 3")
  }

  @Test func formulasFindCells() async throws {
    var workbook = try self.makeWorkbook([
      "A1": "@=(length (range-find #f \"B*\" \"x\"))",
      "A2": "@=(length (range-find #f \"B*\" \"%\"))",
      "A3": "=found", "A4": "=length(range-find(Other, false, \"x\", \"whole-cell\"))",
      "B1": "x", "B2": "=C1", "B3": "0.5", "C1": "xy"
    ], initializer: "(define found (length (range-find #f \"B1:C1\" \"x\")))")
    var style = CellStyle()
    style.format = ValueFormat(.percent)
    workbook.sheets[0].cells[try self.position("B3")]?.style = style
    let model = try await self.makeModel(workbook)
    #expect(model.outcome.sheets.values.compactMap(\.error) == [])
    #expect(try ["A1", "A2", "A3", "A4"].map { try self.text($0, model) } == ["2", "1", "2", "0"])
    // The formulas depend on all cells that they search, including empty ones
    let ids = model.workbook.sheets.map(\.id)
    try model.setCell("z", at: self.position("C1"), sheet: ids[0])
    try model.setCell("x", at: self.position("B9"), sheet: ids[0])
    try model.setCell("xx", at: self.position("B10"), sheet: ids[0])
    try model.setCell("x", at: self.position("D4"), sheet: ids[1])
    await model.waitUntilIdle()
    #expect(try ["A1", "A2", "A4"].map { try self.text($0, model) } == ["3", "1", "1"])
  }

  @Test func formulasCannotFindThemselves() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(
      ["A1": "x", "A2": "@=(length (range-find #f \"A*\" \"x\"))",
       "B1": "@=(range-replace! #f \"A1\" \"x\" \"y\")"]))
    let states = try #require(model.states[model.workbook.sheets[0].id])
    #expect(states[try self.position("A2")]?.error?.contains("circular reference") == true)
    #expect(states[try self.position("B1")]?.error != nil)
    #expect(try self.input("A1", model) == "x")
  }

  /// All formulas of a circle have to show an error, whichever is computed first.
  @Test(arguments: [
    ["A1": "@=(length (range-find #f \"B*\" \"x\"))",
     "B1": "@=(length (range-find #f \"A*\" \"x\"))"],
    ["A1": "@=(length (range-find #f \"B*\" \"x\"))", "B1": "=A1 + 1"],
    ["A1": "=B1 + 1", "B1": "@=(length (range-find #f \"A*\" \"x\"))"],
    ["A1": "@=(length (range-find #f \"B*\" \"x\"))", "B1": "=C1", "C1": "=A1"]
  ])
  func searchesReportCircularReferences(_ cells: [String: String]) async throws {
    let model = try await self.makeModel(try self.makeWorkbook(cells))
    for name in cells.keys {
      let state = model.state(of: try self.position(name), sheet: model.workbook.sheets[0].id)
      #expect(state?.error?.contains("circular reference") == true, "\(name)")
    }
  }

  /// A circle in the cells that are searched is an error like others.
  @Test func searchesFindOtherCircularReferences() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(
      ["A1": "@=(length (range-find #f \"B*\" \"#ERROR\"))", "B1": "=B2", "B2": "=B1"]))
    #expect(try self.text("A1", model) == "2")
  }

  @Test(arguments: [
    "(range-find #f \"foo\" \"x\")", "(range-find #f \"A1\" 1)",
    "(range-find #f \"A1\" \"x\" 'fuzzy)", "(range-find #f \"A1\" \"(\" 'regular-expression)",
    "(range-find #f \"A1\" \"x\" 'full-word 'whole-cell)", "(range-replace! #f \"A1\" \"x\")",
    "(range-replace! #f \"A1\" \"x\" 1)"
  ])
  func checksSearches(_ code: String) async throws {
    let model = try await self.run(code, ["A1": "x"])
    #expect(model.commandError != nil)
    #expect(try self.input("A1", model) == "x")
  }

  // MARK: - Errors

  @Test(arguments: [
    "(cell-set! #f \"A1\" car)", "(cell-set! #f \"A1:B2\" 1)", "(cell-set! #f \"foo\" 1)",
    "(range-set! #f \"A1:B2\" '((1 2)))", "(range-fill! #f \"A*\" 1)",
    "(cell-formula-set! #f \"A1\" \"1 +\")", "(cell-style-update! #f \"A1\" '((bald . #t)))",
    "(cell-style-update! #f \"A1\" '((color . \"red\")))", "(rows-insert! #f -1)",
    "(read-asset \"x\")", "(image-asset \"x\")", "(table-refresh! #f \"T\")", "(add-command! \" \" (lambda () 1))",
    "(add-change-handler! #f \"foo\" (lambda (sheet cells) 1))",
    "(add-change-handler! #f \"A1\" 1)", "(remove-change-handler! #f \"A1\")"
  ])
  func reportsErrors(_ code: String) async throws {
    let model = try await self.run("(cell-set! #f \"B1\" 2) \(code)", ["A1": "1", "B1": "1"])
    #expect(model.commandError?.command == "Test")
    #expect(model.commandError?.message.contains("call trace") == false)
    // Nothing has changed
    #expect(try self.input("A1", model) == "1")
    #expect(try self.input("B1", model) == "1")
    #expect(try self.text("B1", model) == "1")
    #expect(!(model.undoManager?.canUndo ?? true))
  }

  @Test func programsCanHandleErrors() async throws {
    let model = try await self.run("""
      (guard (e (#t (cell-set! #f "A2" "failed")))
        (cell-set! #f "A1" car))
      """)
    #expect(model.commandError == nil)
    #expect(try self.input("A2", model) == "failed")
  }

  // MARK: - Rows and columns

  @Test func commandsInsertAndDeleteRowsAndColumns() async throws {
    let model = try await self.run("""
      (rows-insert! #f 0 2)
      (columns-delete! #f "B")
      (cell-set! #f "A1" (cell-ref #f 1 2))
      (column-width-set! #f "C" 150)
      (row-height-set! #f 1 40)
      (row-height-set! #f 5 #f)
      """, ["A1": "7", "B1": "8", "C1": "=A1 + 1"])
    #expect(model.commandError == nil)
    #expect(try self.input("A3", model) == "7")
    #expect(try self.input("B3", model) == "=A3 + 1")
    #expect(try self.text("B3", model) == "8")
    #expect(try self.text("A1", model) == "8")
    #expect(model.workbook.sheets[0].layout.columnWidths == [2: 150])
    #expect(model.workbook.sheets[0].layout.rowHeights == [1: 40])
    model.undoManager?.undo()
    await model.waitUntilIdle()
    #expect(try self.input("C1", model) == "=A1 + 1")
    #expect(try self.text("C1", model) == "8")
    #expect(try self.text("B3", model) == nil)
  }

  @Test func commandsChangeTheSize() async throws {
    func size(_ body: String) async throws -> [Int] {
      let model = try await self.run(body)
      #expect(model.commandError == nil)
      let layout = model.workbook.sheets[0].layout
      model.undoManager?.undo()
      #expect(model.workbook.sheets[0].layout == SheetLayout())
      return [layout.columnCount, layout.rowCount]
    }
    #expect(try await size("(rows-add! #f 10) (columns-add! #f 2)") == [28, 210])
    // What a program writes behind the end makes the sheet larger
    #expect(try await size("(cell-set! #f \"AB300\" 1)") == [28, 300])
    #expect(try await size("(cell-style-update! #f \"A201\" '((bold . #t)))") == [26, 201])
    #expect(try await size("(range-style-update! #f \"AC*\" '((bold . #t)))") == [29, 200])
    #expect(try await size("(range-merge! #f \"Z200:AA201\")") == [27, 201])
    #expect(try await size("(row-height-set! #f 250 40)") == [26, 251])
    #expect(try await size("(rows-insert! #f 0 5) (columns-delete! #f 0 6)") == [20, 205])
    // Reading does not
    #expect(try await size("(cell-set! #f \"A1\" (cell-ref #f 0 999))") == [26, 200])
    let model = try await self.run("""

      (rows-add! #f 1)
      (cell-set! #f "A1" (row-count #f))
      (cell-set! #f "B1" (column-count #f))
      """)

    #expect(try self.input("A1", model) == "201" && self.input("B1", model) == "26")
  }

  @Test(arguments: [
    "(rows-delete! #f 0 200)", "(columns-delete! #f 0 26)", "(rows-add! #f 0)",
    "(columns-add! #f 18270)", "(cell-set! #f \"A1048577\" 1)", "(frozen-columns-set! #f 26)"
  ])
  func reportsInvalidSizes(_ code: String) async throws {
    let model = try await self.run(code)
    #expect(model.commandError?.command == "Test")
    #expect(model.workbook.sheets[0].layout == SheetLayout())
  }

  @Test func commandsHideRowsAndColumns() async throws {
    let model = try await self.run("""
      (columns-hide! #f "C" 3)
      (columns-unhide! #f 3)
      (rows-hide! #f 4)
      (cell-set! #f "A1" (equal? (hidden-columns #f) '(2 4)))
      (cell-set! #f "A2" (equal? (hidden-rows #f) '(4)))
      """)
    #expect(model.commandError == nil)
    #expect(model.workbook.sheets[0].layout.hiddenColumns.ranges == [2...2, 4...4])
    #expect(model.workbook.sheets[0].layout.hiddenRows.ranges == [4...4])
    for name in ["A1", "A2"] {
      let content = model.workbook.sheets[0].cells[try self.position(name)]?.content
      #expect(content == .value(CellValue(true)))
    }
  }

  @Test(arguments: [
    "(columns-hide! #f 0 26)", "(rows-hide! #f 200)", "(rows-hide! #f 199 2)",
    "(columns-unhide! #f \"AA\")"
  ])
  func reportsWhatCannotBeHidden(_ code: String) async throws {
    let model = try await self.run(code)
    #expect(model.commandError?.command == "Test")
    #expect(model.workbook.sheets[0].layout == SheetLayout())
  }

  @Test func commandsFreezeRowsAndColumns() async throws {
    let model = try await self.run("""
      (frozen-columns-set! #f 2)
      (frozen-rows-set! #f 3)
      (rows-insert! #f 0)
      (cell-set! #f "A1" (frozen-columns #f))
      (cell-set! #f "A2" (frozen-rows #f))
      """)
    #expect(model.commandError == nil)
    #expect(model.workbook.sheets[0].layout.frozenColumns == 2)
    #expect(model.workbook.sheets[0].layout.frozenRows == 4)
    #expect(try self.input("A1", model) == "2")
    #expect(try self.input("A2", model) == "4")
    let failed = try await self.run("(frozen-columns-set! #f -1)")
    #expect(failed.commandError != nil)
    #expect(failed.workbook.sheets[0].layout.frozenColumns == 0)
  }

  // MARK: - Styles

  @Test func commandsChangeStyles() async throws {
    let model = try await self.run("""
      (cell-style-set! #f "A1" '((bold . #t) (color . "#C00000") (align . center)
                                 (format . (number (decimals . 2) (grouping . #t)))
                                 (borders . ((top . #t) (left . ((width . 2)))))))
      (cell-style-update! #f "A1" '((bold . default) (size . 20)))
      (range-style-update! #f "B1:B2" '((italic . #t)))
      (range-style-update! #f "C*" '((background . "#DDEBF7")))
      (cell-set! #f "D1" (cdr (assq 'size (cell-style #f "A1"))))
      (cell-set! #f "D2" (cell-style #f "C5"))
      (cell-set! #f "D3" (cdr (assq 'background (cell-effective-style #f "C5"))))
      """, ["A1": "1234.5"])
    #expect(model.commandError == nil)
    let sheet = model.workbook.sheets[0]
    let style = try #require(sheet.cells[try self.position("A1")]?.style)
    var expected = CellStyle()
    expected.size = 20
    expected.color = StyleColor("#C00000")
    expected.align = .center
    expected.format = ValueFormat(.number)
    expected.format?.decimals = 2
    expected.format?.grouping = true
    expected.borders = CellBorders(top: CellBorders.Edge(), left: CellBorders.Edge(width: 2))
    #expect(style == expected)
    #expect(sheet.cells[try self.position("B2")]?.style?.italic == true)
    #expect(sheet.styles.columns[2]?.background == StyleColor("#DDEBF7"))
    #expect(try self.input("D1", model) == "20.0")
    #expect(try self.input("D2", model) == "@()")
    #expect(try self.input("D3", model) == "#DDEBF7")
  }

  @Test func stylesAcceptColorObjects() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(initializer: """
      (import (lispkit draw))
      (add-command! "Test"
        (lambda ()
          (cell-style-set! #f "A1"
            (list (cons 'color (color 0.2 0.4 0.6)) (cons 'background "DDEBF780")
                  (list 'borders (list 'top (cons 'color (color 1 0 0 0.5))))))
          (cell-set! #f "B1" (cdr (assq 'color (cell-style #f "A1"))))))
      """))
    #expect(model.outcome.sheets.values.compactMap(\.error) == [])
    try await self.runCommand(model)
    #expect(model.commandError == nil)
    let style = try #require(model.workbook.sheets[0].cells[try self.position("A1")]?.style)
    let edge = CellBorders.Edge(color: StyleColor("#FF000080"))
    #expect(style == CellStyle(color: StyleColor("#336699"), background: StyleColor("#DDEBF780"),
                               borders: CellBorders(top: edge)))
    #expect(try self.input("B1", model) == "#336699")
  }

  @Test func theLastStyleOfARangeWins() async throws {
    let model = try await self.run("""
      (range-style-update! #f "*2" '((background . "#0000FF")))
      (range-style-update! #f "C*" '((background . "#FF0000")))
      (cell-set! #f "D1" (cdr (assq 'background (cell-effective-style #f "C2"))))
      (cell-style-set! #f "A1" '((borders . ((top . ((width . 0)))))))
      """)
    #expect(model.commandError == nil)
    #expect(try self.input("D1", model) == "#FF0000")
    #expect(model.workbook.sheets[0].cells[try self.position("A1")]?.style?.borders?.top ==
              CellBorders.Edge(width: 0))
  }

  @Test func programsMakeStylesAutomatic() async throws {
    let model = try await self.run("""
      (range-style-update! #f "A*"
        '((color . "#C00000") (size . 20) (bold . #t) (borders . ((top . #t) (left . #t)))))
      (cell-style-update! #f "A1"
        '((color . automatic) (bold . automatic) (borders . automatic)))
      (cell-style-update! #f "A2" '((color . automatic) (borders . ((top . automatic)))))
      (cell-set! #f "D1" (cdr (assq 'color (cell-style #f "A1"))))
      (cell-set! #f "D2" (if (assq 'color (cell-effective-style #f "A1")) "color" "none"))
      (cell-style-set! #f "C1" (cell-style #f "A2"))
      (cell-style-update! #f "A2" '((color . default)))
      """)
    #expect(model.commandError == nil)
    let sheet = model.workbook.sheets[0]
    let style = try #require(sheet.cells[try self.position("A1")]?.style)
    let hidden = CellBorders.Edge(width: 0)
    #expect(style.automatic == .color && style.bold == false)
    #expect(style.borders == CellBorders(top: hidden, left: hidden, bottom: hidden, right: hidden))
    #expect(sheet.effectiveStyle(at: try self.position("A1"), workbookStyle: CellStyle()).size ==
              20)
    #expect(try self.input("D1", model) == "@automatic")
    #expect(try self.input("D2", model) == "none")
    #expect(sheet.cells[try self.position("C1")]?.style?.automatic == .color)
    #expect(sheet.cells[try self.position("A2")]?.style?.ownProperties == [])
    #expect(sheet.effectiveStyle(at: try self.position("A2"), workbookStyle: CellStyle()).color ==
              StyleColor("#C00000"))
  }

  @Test func formattingWaitsForPrograms() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(initializer: Self.slowHandler))
    let id = model.workbook.sheets[0].id
    try model.setCell("1", at: self.position("A1"), sheet: id)
    #expect(model.isRunningHandler)
    try model.toggleStyle(\.bold, in: StyleArea(columns: 0...0, rows: 0...0), ofSheet: id)
    #expect(model.workbook.sheets[0].cells[try self.position("A1")]?.style == nil)
    await model.waitUntilIdle()
    #expect(model.commandError == nil)
    #expect(try self.input("B1", model) == "2")
    #expect(model.workbook.sheets[0].cells[try self.position("A1")]?.style?.bold == true)
  }

  @Test func formatsNumbersAndDates() throws {
    func text(_ input: String, _ kind: ValueFormat.Kind,
              _ change: (inout ValueFormat) -> Void = { _ in }) throws -> String? {
      var format = ValueFormat(kind)
      change(&format)
      guard case .value(let value, _) = try CellContent(input: input),
            let plain = PlainValue(value) else {
        return nil
      }
      return ValueFormatter.shared.text(plain, format, locale: "en_US")
    }
    #expect(try text("1234.565", .number) == "1234.565")
    #expect(try text("1234.5", .number) { $0.decimals = 2; $0.grouping = true } == "1,234.50")
    #expect(try text("9007199254740993", .number) == "9007199254740993")
    #expect(try text("0.125", .percent) == "12.5%")
    #expect(try text("1234.5", .currency) { $0.currency = "USD" } == "$1,234.50")
    #expect(try text("1200", .scientific) == "1.2E3")
    #expect(try text("@1/4", .number) == "0.25")
    #expect(try text("2026-12-25", .date) { $0.pattern = "dd.MM.yyyy" } == "25.12.2026")
    #expect(try text("2026-12-25T23:30:00+09:00", .date) { $0.pattern = "dd.MM. HH:mm" } ==
              "25.12. 23:30")
    #expect(try text("2026-12-25", .number) == nil)
    #expect(try text("1", .date) == nil)
    #expect(try text("text", .number) == nil)
    #expect(try text("true", .number) == nil)
  }

  // MARK: - Tables and assets

  @Test func programsReadTables() async throws {
    var workbook = try self.makeWorkbook(["A1": "n", "A2": "1", "A3": "-2", "A4": "3"],
                                         initializer: """
      (add-command! "Test"
        (lambda ()
          (cell-set! #f "C1" (list (table-names #f) (table-schema #f "T")
                                   (table-valid? #f "T") (table-invalid-rows #f "T")))))
      (add-command! "Change"
        (lambda () (cell-set! #f "A3" 2)))
      (add-command! "Change and read"
        (lambda () (cell-set! #f "A3" -2) (table-valid? #f "T")))
      """)
    workbook.sheets[0].cells[try self.position("D1")] =
      Cell(try CellContent(input: "@=(table-valid? #f \"T\")"))
    workbook.sheets[0].tables = [
      TableDefinition(name: "T", columns: [TableColumn("n", .integer)],
                      invariant: TableInvariant(columns: ["n"], predicate: "(n) => n > 0"),
                      source: .region(try #require(CellArea("A1:A4"))))
    ]
    let model = try await self.makeModel(workbook)
    #expect(try self.text("D1", model) == "#f")
    try await self.runCommand(model)
    #expect(model.commandError == nil)
    #expect(try self.input("C1", model) == "@((\"T\") ((\"n\" . integer)) #f (1))")
    try await self.runCommand(model, 1)
    #expect(try self.text("D1", model) == "#t")
    // The table has an invariant, which cannot be checked while the command runs
    try await self.runCommand(model, 2)
    #expect(model.commandError?.message.contains("has changed") == true)
    #expect(try self.input("A3", model) == "2")
    #expect(try self.text("D1", model) == "#t")
  }

  @Test func tablesCanBeInvalidWithoutInvalidRows() async throws {
    var workbook = try self.makeWorkbook([
      "A1": "n", "A2": "1", "A3": "2", "C1": "3", "D1": "@=(table-valid? #f \"T\")",
      "D2": "@=(table-invalid-rows #f \"T\")"
    ])
    workbook.sheets[0].tables = [
      TableDefinition(name: "T", tableInvariant: WholeTableInvariant(
        predicate: "t => if C1 == 0 then unique-column-values(t, 0) else sum(t.n) <= C1"),
                      source: .region(try #require(CellArea("A1:A3"))))
    ]
    let model = try await self.makeModel(workbook)
    let sheet = model.workbook.sheets[0].id
    func results(_ input: String, _ pos: String) async throws -> [String?] {
      try model.setCell(input, at: try self.position(pos), sheet: sheet)
      await model.waitUntilIdle()
      return [try self.text("D1", model), try self.text("D2", model)]
    }
    #expect(try self.text("D1", model) == "#t")
    #expect(try await results("2", "C1") == ["#f", "()"])
    #expect(try await results("1", "A3") == ["#t", "()"])
    #expect(try await results("0", "C1") == ["#f", "(0 1)"])
    #expect(try await results("7", "A2") == ["#t", "()"])
    #expect(try await results("x", "C1") == ["#f", "()"])
    #expect(model.tableState(model.workbook.sheets[0].tables[0].id).failure != nil)
  }

  @Test func commandsRefreshTables() async throws {
    var workbook = try self.makeWorkbook(["A1": "=sum(self.T.n)"], initializer: """
      (define count 0)
      (define (count-table) (make-table '("n") (list (list count))))
      (add-command! "Count" (lambda () (set! count (+ count 1))))
      (add-command! "Refresh" (lambda () (table-refresh! #f "T")))
      """)
    workbook.sheets[0].tables = [
      TableDefinition(name: "T", source: .program("(count-table)", syntax: .lispkit))
    ]
    let model = try await self.makeModel(workbook)
    #expect(try self.text("A1", model) == "0")
    // The app does not know that the table depends on a variable
    try await self.runCommand(model)
    #expect(try self.text("A1", model) == "0")
    try await self.runCommand(model, 1)
    #expect(model.commandError == nil)
    #expect(try self.text("A1", model) == "1")
    #expect(model.undoManager?.canUndo == false)
  }

  @Test func programsReadAssets() throws {
    var workbook = try self.makeWorkbook(["A1": "@=(asset-names)",
                                          "A2": "@=(utf8->string (read-asset \"a.txt\"))",
                                          "A3": "@=(asset-exists? \"b.txt\")"])
    workbook.assets.set(AssetCatalog.Entry(name: "a.txt"))
    let engine = try EngineWorkbook(workbook, assets: Assets(data: ["a.txt": Data("abc".utf8)]))
    _ = engine.run(EvaluationJob(engine: engine.engine))
    let texts = try ["A1", "A2", "A3"].map { name in
      let pos = try self.position(name)
      engine.sheets[0].compute(pos)
      return engine.sheets[0].state(at: pos, previous: nil)?.text
    }
    #expect(texts == ["(a.txt)", "abc", "#f"])
  }

  // MARK: - Who may write

  @Test func formulasAndInitializersCannotWrite() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(
      ["A1": "@=(cell-set! #f \"B1\" 1)", "A2": "@=(write-b1)"], initializer: """
        (define (write-b1) (cell-set! #f "B1" 2))
        (add-command! "Test" (lambda () (cell-ref #f 0 1)))
        (cell-set! #f "B1" 3)
        """))
    let id = model.workbook.sheets[0].id
    #expect(model.outcome.sheets[id]?.error != nil)
    #expect(model.state(of: try self.position("A1"), sheet: id)?.error != nil)
    #expect(model.state(of: try self.position("A2"), sheet: id)?.error != nil)
    #expect(try self.input("B1", model) == nil)
  }

  /// A command changes a cell, so the formula is computed again while the command runs.
  @Test func formulasThatCommandsReadCannotWrite() async throws {
    let model = try await self.run("""
      (cell-set! #f "A1" 2)
      (cell-set! #f "C1" (guard (e (#t "failed")) (cell-ref #f 0 1)))
      (cell-set! #f "C2" "written")
      """, ["A1": "1", "A2": "@=(begin (cell-set! #f \"B1\" A1) A1)"])
    #expect(model.commandError == nil)
    #expect(try self.input("C1", model) == "failed")
    #expect(try self.input("C2", model) == "written")
    #expect(try self.input("B1", model) == nil)
  }

  // MARK: - Buttons

  private func press(_ name: String, _ model: WorkbookModel, sheet: Int = 0) async throws {
    try await model.pressButton(at: try self.position(name),
                                sheet: model.workbook.sheets[sheet].id)
    await model.waitUntilIdle()
  }

  private func status(_ name: String,
                      _ model: WorkbookModel,
                      sheet: Int = 0) throws -> WorkbookModel.ButtonStatus? {
    return model.buttonStatus(at: try self.position(name), sheet: model.workbook.sheets[sheet].id)
  }

  @Test func buttonsRunCommands() async throws {
    let model = try await self.makeModel(try self.makeWorkbook([
      "A1": "=button(\"Test\")", "A2": "=button(\"Add one\", \"Test\")",
      "A3": "=button(\"None\")", "A4": "=button(1)", "A5": "=button(\"x\", 1)",
      "A6": "=button(\" \")", "B1": "1"
    ], initializer: """
      (add-command! "Test" (lambda () (cell-set! #f "B1" (+ (cell-ref #f 1 0) 1))))
      """))
    #expect(try self.text("A1", model) == "Test")
    #expect(try self.text("A2", model) == "Add one")
    #expect(try self.status("A1", model) == .ready)
    #expect(try self.status("A3", model) == .unavailable)
    #expect(try self.status("B1", model) == nil)
    for name in ["A4", "A5", "A6"] {
      #expect(model.state(of: try self.position(name),
                          sheet: model.workbook.sheets[0].id)?.error != nil)
    }
    try await self.press("A1", model)
    try await self.press("A2", model)
    #expect(model.commandError == nil)
    #expect(try self.input("B1", model) == "3")
    #expect(self.undoManager.undoActionName == "Test")
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(try self.input("B1", model) != "3")
    await #expect(throws: WorkbookModel.ModelError.unknownCommand("None")) {
      try await self.press("A3", model)
    }
    // An empty cell has no button
    try await self.press("D9", model)
  }

  @Test func buttonsCallProcedures() async throws {
    let model = try await self.makeModel(try self.makeWorkbook([
      "A1": "=button(\"Add\", => add(C1))", "A2": "=button(\"Fail\", => add(\"x\"))",
      "A3": "=if B1 > 5 then button(\"Reset\", reset) else \"-\"", "B1": "1", "C1": "5"
    ], initializer: """
      (define (add n) (cell-set! #f "B1" (+ (cell-ref #f 1 0) n)))
      (define (reset) (cell-set! #f "B1" 0))
      """))
    #expect(try self.status("A3", model) == nil)
    try await self.press("A1", model)
    #expect(model.commandError == nil)
    #expect(try self.input("B1", model) == "6")
    #expect(try self.status("A3", model) == .ready)
    try await self.press("A2", model)
    #expect(model.commandError?.command == "Fail")
    #expect(try self.input("B1", model) == "6")
    try await self.press("A3", model)
    #expect(try self.input("B1", model) == "0")
    #expect(try self.text("A3", model) == "-")
  }

  @Test func buttonsHaveColors() async throws {
    var workbook = try self.makeWorkbook([
      "A1": "=button(\"Test\")", "A2": "=button(\"x\", \"Test\", \"#2F6FDE\")",
      "A3": "=button(\"x\", => 1, \"#2f6fde80\")", "A4": "@=(button \"x\" \"Test\" #f)",
      "A5": "=button(\"x\", \"Test\", \"blue\")", "A6": "=button(\"x\", \"Test\", 1)"
    ], initializer: "(add-command! \"Test\" (lambda () 1))")
    // The background belongs to the cell and not to the button
    for name in ["A1", "A2"] {
      workbook.sheets[0].cells[try self.position(name)]?.style =
        CellStyle(background: StyleColor("#C00000"))
    }
    let model = try await self.makeModel(workbook)
    let states = try ["A1", "A2", "A3", "A4", "A5", "A6"].map {
      model.state(of: try self.position($0), sheet: model.workbook.sheets[0].id)
    }
    #expect(states.prefix(4).allSatisfy { $0?.button != nil && $0?.error == nil })
    #expect(states.prefix(4).map { $0?.button?.color } ==
              [nil, StyleColor("#2F6FDE"), StyleColor("#2F6FDE80"), nil])
    #expect(states.suffix(2).allSatisfy { $0?.button == nil && $0?.error != nil })
  }

  @Test func buttonsHaveColorsOfPrograms() async throws {
    let colors = [
      "\"2F6FDE\"": "#2F6FDE", "\"2f6fde80\"": "#2F6FDE80", "\"#2F6FDE80\"": "#2F6FDE80",
      "blue": "#0000FF", "accent": "#336699", "color(0.2, 0.4, 0.6)": "#336699",
      "color(1, 0, 0, 0.5)": "#FF000080", "color(2, -1, 0.5)": "#FF0080", "B1": "#336699"
    ]
    let invalid = ["\"\"", "\"#\"", "\"##2F6FDE\"", "\"FFF\"", "\"2F6FD\"", "\"2F6FDE8\"",
                   "\"+2F6FD\"", "\"GGGGGG\"", "\"blue\"", "true", "[1, 0, 0]", "A1"]
    let arguments = colors.keys.sorted() + invalid
    var cells = ["B1": "=accent"]
    for (row, argument) in arguments.enumerated() {
      cells["A\(row + 1)"] = "=button(\"x\", \"Test\", \(argument))"
    }
    // It must not refer to itself
    cells["A\(arguments.count)"] = "=button(\"x\", \"Test\", button(\"y\"))"
    let model = try await self.makeModel(try self.makeWorkbook(cells, initializer: """
      (import (lispkit draw))
      (define accent (color 0.2 0.4 0.6))
      (add-command! "Test" (lambda () 1))
      """))
    #expect(model.outcome.sheets.values.compactMap(\.error) == [])
    for (row, argument) in arguments.enumerated() {
      let state = model.state(of: CellPosition(column: 0, row: row),
                              sheet: model.workbook.sheets[0].id)
      #expect(state?.button?.color?.description == colors[argument], "\(argument)")
      #expect((state?.error == nil) == (colors[argument] != nil), "\(argument)")
    }
  }

  @Test func buttonsKeepTheirProcedures() async throws {
    let model = try await self.makeModel(try self.makeWorkbook([
      "A1": "=button(\"Set\", let n := [1, 2] in => cell-set!(self, \"B1\", n))"
    ], initializer: """
      (import (lispkit debug))
      (add-command! "Collect" (lambda () (gc) (gc)))
      """))
    #expect(try self.status("A1", model) == .ready)
    try await self.runCommand(model)
    #expect(model.commandError == nil)
    try await self.press("A1", model)
    #expect(model.commandError == nil)
    #expect(try self.input("B1", model) == "@(1 2)")
  }

  @Test func programsKnowTheButton() async throws {
    let model = try await self.makeModel(try self.makeWorkbook([
      "B3": "=button(\"Name\")", "C1": "@=(button-cell)"
    ], initializer: """
      (add-command! "Name"
        (lambda ()
          (let ((cell (button-cell)))
            (cell-set! #f "A1"
              (if cell
                  (list (cell-name cell) (equal? (cell-id-sheet cell) (current-sheet)))
                  "none"))
            ;; Formulas have not been started by the button
            (cell-formula-set! #f "A2" "(button-cell)" 'lispkit)
            (cell-set! #f "A3" (cell-ref #f 0 1)))))
      """))
    #expect(try self.text("C1", model) == "#f")
    try await self.press("B3", model)
    #expect(model.commandError == nil)
    #expect(try self.input("A1", model) == "@(\"B3\" #t)")
    #expect(try self.input("A3", model) == "false")
    try await self.runCommand(model)
    #expect(try self.input("A1", model) == "none")
  }

  @Test func buttonsPreferCommandsOfTheirSheet() async throws {
    var workbook = try self.makeWorkbook(["A1": "=button(\"Test\")"], initializer: """
      (add-command! "Test" (lambda () (cell-set! #f "B1" "sheet")))
      """)
    workbook.initializer.syntax = .lispkit
    workbook.initializer.source = """
      (add-command! "Test" (lambda () (cell-set! #f "B1" "workbook")))
      """
    workbook.sheets[1].cells[try self.position("A1")] = workbook.sheets[0].cells[
      try self.position("A1")]
    let model = try await self.makeModel(workbook)
    try await self.press("A1", model)
    try await self.press("A1", model, sheet: 1)
    #expect(try self.input("B1", model) == "sheet")
    #expect(try self.input("B1", model, sheet: 1) == "workbook")
  }

  @Test func buttonsRunOnceAndAfterEdits() async throws {
    let model = try await self.makeModel(try self.makeWorkbook([
      "A1": "=button(C1, \"Test\")", "B1": "0", "C1": "a"
    ], initializer: """
      (add-command! "Test"
        (lambda ()
          (cell-set! #f "B1" (+ (cell-ref #f 1 0) 1))
          (cell-set! #f "B2" (cell-ref #f 2 0))))
      """))
    let (pos, id) = (try self.position("A1"), model.workbook.sheets[0].id)
    // The formula of the button has to be computed again
    try model.setCell("b", at: try self.position("C1"), sheet: id)
    async let first: Void = model.pressButton(at: pos, sheet: id)
    async let second: Void = model.pressButton(at: pos, sheet: id)
    _ = try await (first, second)
    await model.waitUntilIdle()
    #expect(try self.input("B1", model) == "1")
    #expect(try self.input("B2", model) == "b")
    #expect(try self.text("A1", model) == "b")
  }

  @Test func insertsButtons() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(initializer: """
      (add-command! "Say \\"hi\\"" (lambda () (cell-set! #f "B1" "hi")))
      """))
    let id = model.workbook.sheets[0].id
    let command = "Say \"hi\""
    try model.insertButton(title: "", command: command, at: try self.position("A1"), sheet: id)
    try model.insertButton(title: "Hi", command: command, at: try self.position("A2"), sheet: id)
    await model.waitUntilIdle()
    #expect(try self.input("A1", model) == "=button(\"Say \\\"hi\\\"\")")
    #expect(try self.text("A1", model) == command)
    #expect(try self.text("A2", model) == "Hi")
    try await self.press("A2", model)
    #expect(try self.input("B1", model) == "hi")
  }

  // MARK: - Commands

  @Test func commandsAreOneUndoStep() async throws {
    let model = try await self.run("""
      (cell-set! #f "A1" 2)
      (cell-set! #f "A2" 3)
      (cell-style-update! #f "A1" '((bold . #t)))
      """, ["A1": "1", "B1": "=A1 + 1"])
    let changed = model.workbook
    #expect(model.undoManager?.undoActionName == "Test")
    #expect(try self.text("B1", model) == "3")
    model.undoManager?.undo()
    await model.waitUntilIdle()
    #expect(try self.input("A1", model) == "1")
    #expect(try self.input("A2", model) == nil)
    #expect(try self.text("B1", model) == "2")
    #expect(model.undoManager?.canUndo == false)
    model.undoManager?.redo()
    await model.waitUntilIdle()
    #expect(model.workbook == changed)
    #expect(try self.text("B1", model) == "3")
  }

  @Test func commandsBelongToTheWorkbookOrToASheet() async throws {
    var workbook = try self.makeWorkbook(
      initializer: "(add-command! \"Mark\" (lambda () (cell-set! #f \"A1\" \"sheet\")))")
    workbook.initializer.syntax = .lispkit
    workbook.initializer.source =
      "(add-command! \"Mark\" (lambda () (cell-set! #f \"A1\" \"workbook\")))"
    let model = try await self.makeModel(workbook)
    let ids = model.workbook.sheets.map(\.id)
    #expect(model.commands == [WorkbookCommand(name: "Mark", sheet: nil),
                               WorkbookCommand(name: "Mark", sheet: ids[0])])
    for command in model.commands {
      try await model.runCommand(command, sheet: ids[1])
      await model.waitUntilIdle()
    }
    #expect(try self.input("A1", model, sheet: 0) == "sheet")
    #expect(try self.input("A1", model, sheet: 1) == "workbook")
    try model.removeSheet(ids[0])
    await model.waitUntilIdle()
    #expect(model.commands.count == 1)
  }

  @Test func stoppedCommandsChangeNothing() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(["A1": "1", "B1": "=A1"],
                                                               initializer: """
      (add-command! "Endless"
        (lambda () (cell-set! #f "A1" 2) (let loop () (loop))))
      """))
    let command = try #require(model.commands.first)
    try await model.runCommand(command, sheet: model.workbook.sheets[0].id)
    #expect(model.isWriting)
    #expect(throws: WorkbookModel.ModelError.programIsWriting) {
      try model.setCell("3", at: self.position("A1"), sheet: model.workbook.sheets[0].id)
    }
    try await Task.sleep(for: .milliseconds(100))
    model.stop()
    await model.waitUntilIdle()
    #expect(!model.isWriting)
    #expect(model.commandError == nil)
    #expect(try self.input("A1", model) == "1")
    #expect(try self.text("B1", model) == "1")
  }

  @Test func changesOfTheUserWinAgainstCommands() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(["A1": "1", "B1": "=A1"],
                                                               initializer: """
      (add-command! "Slow"
        (lambda ()
          (cell-set! #f "A1" 2)
          (let loop ((i 0)) (if (< i 1000000) (loop (+ i 1))))))
      """))
    let command = try #require(model.commands.first)
    try await model.runCommand(command, sheet: model.workbook.sheets[0].id)
    try model.addSheet(named: "New")
    await model.waitUntilIdle()
    #expect(model.commandError != nil)
    #expect(model.workbook.sheets.count == 3)
    #expect(try self.input("A1", model) == "1")
    #expect(try self.text("B1", model) == "1")
  }

  @Test func programsManageCommands() async throws {
    var workbook = try self.makeWorkbook(["A1": "@=(map car (commands))"], initializer: """
      (add-command! "Sheet" (lambda ()
        (add-command! "New" (lambda () 1))
        (cell-set! #f "B1" (map car (commands)))
        (cell-set! #f "B2" (list (remove-command! "Sheet") (remove-command! "Sheet")))))
      """)
    workbook.initializer.syntax = .lispkit
    workbook.initializer.source = """
      (add-command! "All" (lambda ()
        (cell-set! #f "B3" (map car (commands)))
        (cell-set! #f "B4" (map car (commands #f)))))
      (add-command! "Other" (lambda () 1) (workbook-sheet "Other"))
      (add-command! "Fail" (lambda () (remove-command! "All") (error "failed")))
      """
    let model = try await self.makeModel(workbook)
    let ids = model.workbook.sheets.map(\.id)
    #expect(model.commands == [WorkbookCommand(name: "All", sheet: nil),
                               WorkbookCommand(name: "Other", sheet: ids[1]),
                               WorkbookCommand(name: "Fail", sheet: nil),
                               WorkbookCommand(name: "Sheet", sheet: ids[0])])
    #expect(try self.text("A1", model) == "(Sheet)")
    try await self.runCommand(model, 0)
    #expect(try self.text("B3", model) == "[\"All\", \"Fail\"]")
    #expect(try self.text("B4", model) == "[\"Sheet\"]")
    try await self.runCommand(model, 2)
    #expect(model.commandError?.command == "Fail")
    #expect(model.commands.count == 4)
    try await self.runCommand(model, 3)
    #expect(try self.text("B1", model) == "[\"Sheet\", \"New\"]")
    #expect(try self.text("B2", model) == "[true, false]")
    #expect(model.commands.map(\.name) == ["All", "Other", "Fail", "New"])
  }

  // MARK: - Change handlers

  /// Edits a cell of the first sheet like the user.
  private func edit(_ name: String,
                    _ input: String,
                    _ model: WorkbookModel) async throws {
    try model.setCell(input, at: self.position(name), sheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
  }

  @Test func handlersRunAfterEdits() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(
      ["B2": "1", "C2": "0", "D2": "=C2 + 1"], initializer: """
      (add-change-handler! #f "B*" (lambda (sheet cells)
        (for-each (lambda (cell)
                    (cell-set! sheet (cell-id sheet 2 (cell-id-row cell)) (* 10 (cell-ref cell))))
                  cells)))
      (add-change-handler! #f "B2:C3" (lambda (sheet cells)
        (cell-set! sheet "E1" (list (cell-ref #f 2 1) (map cell-name cells)))))
      """))
    let original = model.workbook
    try await self.edit("A1", "5", model)
    #expect(try self.input("E1", model) == nil)
    model.undoManager?.undo()
    await model.waitUntilIdle()
    #expect(model.workbook == original)
    try await self.edit("B2", "7", model)
    #expect(model.commandError == nil)
    #expect(!model.isRunningHandler)
    #expect(try self.text("C2", model) == "70")
    #expect(try self.text("D2", model) == "71")
    #expect(try self.text("E1", model) == "[70, [\"B2\"]]")
    let changed = model.workbook
    // The edit and the changes of the handlers are one step, and undo calls no handlers
    #expect(model.undoManager?.undoActionName == "Edit Cell")
    model.undoManager?.undo()
    await model.waitUntilIdle()
    #expect(model.workbook == original)
    #expect(try self.text("D2", model) == "1")
    #expect(model.undoManager?.canUndo == false)
    model.undoManager?.redo()
    await model.waitUntilIdle()
    #expect(model.workbook == changed)
    #expect(try self.text("D2", model) == "71")
    #expect(model.undoManager?.canRedo == false)
  }

  @Test func handlersGetAllClearedCells() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(
      ["A1": "1", "B1": "2", "A2": "3", "B2": "4", "D1": "5"], initializer: """
      (add-change-handler! #f "A1:B9" (lambda (sheet cells)
        (cell-set! sheet "E1" (map cell-name cells))))
      (add-change-handler! #f "B*" (lambda (sheet cells)
        (cell-set! sheet "E2" (map cell-name cells))))
      (add-change-handler! #f "C*" (lambda (sheet cells) (cell-set! sheet "E3" "wrong")))
      """))
    let original = model.workbook
    let selection = GridSelection(try self.position("D1"))
      .extended(to: try self.position("A2"))
    try model.clearCells(ofSheet: original.sheets[0].id, where: selection.contains)
    await model.waitUntilIdle()
    #expect(try self.text("E1", model) == "[\"A1\", \"B1\", \"A2\", \"B2\"]")
    #expect(try self.text("E2", model) == "[\"B1\", \"B2\"]")
    #expect(try self.input("D1", model) == nil)
    #expect(try self.input("E3", model) == nil)
    #expect(model.undoManager?.undoActionName == "Clear Cells")
    model.undoManager?.undo()
    await model.waitUntilIdle()
    #expect(model.workbook == original)
    #expect(model.undoManager?.canUndo == false)
  }

  /// Rows cannot be undone cell by cell.
  @Test func handlersCanInsertRows() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(["A1": "1", "A2": "=A1"],
                                                               initializer: """
      (add-change-handler! #f "A1" (lambda (sheet cells) (rows-insert! sheet 1)))
      """))
    let original = model.workbook
    try await self.edit("A1", "2", model)
    #expect(try self.input("A3", model) == "=A1")
    #expect(try self.text("A3", model) == "2")
    model.undoManager?.undo()
    await model.waitUntilIdle()
    #expect(model.workbook == original)
    #expect(try self.text("A2", model) == "1")
    #expect(model.undoManager?.canUndo == false)
  }

  /// An action of an edit without changes by a handler has to stay.
  @Test func editsWithoutChangesByHandlersCanBeUndone() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(["A1": "1"], initializer: """
      (add-change-handler! #f "A1" (lambda (sheet cells) 1))
      """))
    try await self.edit("A1", "2", model)
    try await self.edit("A1", "3", model)
    model.undoManager?.undo()
    await model.waitUntilIdle()
    #expect(try self.input("A1", model) != "3")
    model.undoManager?.redo()
    await model.waitUntilIdle()
    #expect(try self.input("A1", model) == "3")
  }

  @Test func programsDoNotCallHandlers() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(initializer: """
      (add-change-handler! #f "A*" (lambda (sheet cells)
        (cell-set! sheet "A2" (+ 1 (cell-ref #f 0 0)))))
      (add-command! "Test" (lambda () (cell-set! #f "A1" 1)))
      """))
    try await self.runCommand(model)
    #expect(try self.input("A2", model) == nil)
    try await self.edit("A1", "5", model)
    #expect(try self.input("A2", model) == "6")
  }

  @Test func programsManageHandlers() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(
      ["D1": "@=(map car (change-handlers #f))",
       "D2": "@=(map cadr (change-handlers #f \"A1\"))",
       "D3": "@=(add-change-handler! #f \"A1\" (lambda (sheet cells) 1))"], initializer: """
        (define own (add-change-handler! #f "A*" (lambda (sheet cells)
          (cell-set! sheet "B1" "called")
          (remove-change-handler! sheet own))))
        (add-change-handler! #f "*2" (lambda (sheet cells) 1))
        (add-change-handler! (workbook-sheet "Other") "A1" (lambda (sheet cells)
          (cell-set! sheet "B1" "other")))
        (add-command! "Fail" (lambda ()
          (add-change-handler! #f "A1" (lambda (sheet cells) (cell-set! #f "C1" "wrong")))
          (error "failed")))
        (add-command! "Remove" (lambda ()
          (cell-set! #f "C2" (list (remove-change-handler! #f 3) (remove-change-handler! #f 2)
                                   (remove-change-handler! #f 2)))))
        """))
    let ids = model.workbook.sheets.map(\.id)
    #expect(model.outcome.sheets[ids[0]]?.error == nil)
    #expect(try self.text("D1", model) == "(1 2)")
    #expect(try self.text("D2", model) == "(A*)")
    #expect(model.state(of: try self.position("D3"), sheet: ids[0])?.error != nil)
    try await self.runCommand(model, 0)
    #expect(model.commandError != nil)
    try await self.edit("A1", "1", model)
    #expect(try self.input("B1", model) == "called")
    #expect(try self.input("C1", model) == nil)
    // The handler has removed itself
    try await self.edit("B1", "", model)
    try await self.edit("A1", "2", model)
    #expect(try self.input("B1", model) == nil)
    try model.setCell("1", at: self.position("A1"), sheet: ids[1])
    await model.waitUntilIdle()
    #expect(try self.input("B1", model, sheet: 1) == "other")
    try await self.runCommand(model, 1)
    #expect(try self.text("C2", model) == "[false, true, false]")
  }

  @Test func failedHandlersKeepTheEdit() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(["A1": "1"], initializer: """
      (add-change-handler! #f "A1" (lambda (sheet cells) (cell-set! sheet "B1" "first")))
      (add-change-handler! #f "A1" (lambda (sheet cells) (error "no luck")))
      """))
    try await self.edit("A1", "2", model)
    #expect(model.commandError?.command == nil)
    #expect(model.commandError?.message.contains("no luck") == true)
    #expect(try self.input("A1", model) == "2")
    #expect(try self.input("B1", model) == nil)
    #expect(try self.text("B1", model) == nil)
    model.undoManager?.undo()
    await model.waitUntilIdle()
    #expect(try self.input("A1", model) == "1")
  }

  /// A handler that runs for a while when A1 is edited
  private static let slowHandler = """
    (add-change-handler! #f "A*" (lambda (sheet cells)
      (let ((value (cell-ref #f 0 0)))
        (cell-set! sheet "B1" (if (number? value) (+ 1 value) 0)))
      (cell-set! sheet "B2" (map cell-name cells))
      (let loop ((i 0)) (if (< i 1000000) (loop (+ i 1))))))
    """

  @Test func editsWaitForHandlers() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(["C1": "=A2"],
                                                               initializer: Self.slowHandler))
    let id = model.workbook.sheets[0].id
    try model.setCell("1", at: self.position("A1"), sheet: id)
    #expect(model.isRunningHandler)
    try model.setCell("2", at: self.position("A2"), sheet: id)
    try model.setCell("3", at: self.position("B1"), sheet: id)
    try model.setCell("4", at: self.position("B1"), sheet: id)
    // They are shown, but not in the document yet
    #expect(try self.input("A2", model) == nil)
    #expect(try model.input(at: self.position("A2"), sheet: id) == "2")
    #expect(try model.input(at: self.position("B1"), sheet: id) == "4")
    #expect(try self.text("A2", model) == "2")
    await model.waitUntilIdle()
    #expect(try self.input("A1", model) == "1")
    #expect(try self.input("A2", model) == "2")
    #expect(try self.text("B2", model) == "[\"A2\"]")
    #expect(try self.input("B1", model) == "4")
    #expect(try self.text("C1", model) == "2")
    #expect(model.commandError == nil)
  }

  @Test func clearingWaitsForHandlers() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(["A3": "3", "C1": "4"],
                                                               initializer: Self.slowHandler))
    let id = model.workbook.sheets[0].id
    try model.setCell("1", at: self.position("A1"), sheet: id)
    try model.setCell("2", at: self.position("A2"), sheet: id)
    let column = GridSelection(try self.position("A1"), .columns)
    try model.clearCells(ofSheet: id, where: column.contains)
    // What was entered while the handler runs is cleared as well
    #expect(try model.input(at: self.position("A2"), sheet: id) == nil)
    #expect(try model.input(at: self.position("A3"), sheet: id) == nil)
    #expect(try self.input("A3", model) == "3")
    await model.waitUntilIdle()
    #expect(try self.input("A1", model) == nil && self.input("A2", model) == nil)
    #expect(try self.input("A3", model) == nil)
    #expect(try self.input("C1", model) == "4")
    #expect(try self.text("B2", model) == "[\"A1\", \"A2\", \"A3\"]")
    #expect(model.commandError == nil)
  }

  @Test func undoWhileAHandlerRuns() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(initializer: Self.slowHandler))
    try model.setCell("1", at: self.position("A1"), sheet: model.workbook.sheets[0].id)
    // Lets the undo manager close the group of the edit
    try await Task.sleep(for: .milliseconds(20))
    #expect(model.isRunningHandler)
    model.undoManager?.undo()
    await model.waitUntilIdle()
    #expect(model.workbook.sheets[0].cells.isEmpty)
    #expect(model.states[model.workbook.sheets[0].id]?.isEmpty ?? true)
    #expect(model.commandError == nil)
  }

  @Test func editsWhileProgramsRunCallHandlers() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(initializer: """
      (let loop ((i 0)) (if (< i 1000000) (loop (+ i 1))))
      (add-change-handler! #f "A1" (lambda (sheet cells) (cell-set! sheet "B1" "called")))
      """))
    try await model.runPrograms()
    #expect(model.activity == .runningPrograms)
    try await self.edit("A1", "1", model)
    #expect(try self.input("B1", model) == "called")
  }

  // MARK: - Populating sheets

  @Test func populatesSheetsOnce() async throws {
    let source = """
      (define (populate sheet)
        (range-set! sheet "A1:B1" '(("x" 1)))
        (cell-formula-set! sheet "C1" "B1 + Other.A1"))
      """
    var workbook = try self.makeWorkbook(initializer: source)
    workbook.sheets[1].cells[try self.position("A1")] = Cell(try CellContent(input: "=2 * 3"))
    let model = try await self.makeModel(workbook)
    #expect(model.outcome.sheets.values.compactMap(\.error) == [])
    #expect(model.workbook.sheets[0].isPopulated)
    #expect(!model.workbook.sheets[1].isPopulated)
    #expect(try self.input("A1", model) == "x")
    #expect(try self.text("C1", model) == "7")
    try model.setCell("5", at: self.position("B1"), sheet: model.workbook.sheets[0].id)
    try await model.runPrograms()
    await model.waitUntilIdle()
    #expect(try self.input("B1", model) == "5")
  }

  @Test func populatesOnlySheetsWithoutContents() async throws {
    let source = "(define (populate sheet) (cell-set! sheet \"B1\" 1))"
    let model = try await self.makeModel(try self.makeWorkbook(["A1": "x"], initializer: source))
    #expect(!model.workbook.sheets[0].isPopulated)
    #expect(try self.input("B1", model) == nil)
    // Styles are not contents
    var workbook = try self.makeWorkbook(initializer: source)
    workbook.sheets[0].cells[try self.position("A1")] = Cell(style: CellStyle(bold: true))
    let other = try await self.makeModel(workbook)
    #expect(other.workbook.sheets[0].isPopulated)
    #expect(try self.input("B1", other) == "1")
  }

  @Test func populatesNewSheets() async throws {
    let model = try await self.makeModel(Workbook())
    var sheet = WorkbookSheet(name: "New")
    sheet.initializer.source = "populate(sheet) := cell-set!(sheet, \"A1\", 42)"
    try model.addSheet(sheet)
    await model.waitUntilIdle()
    #expect(model.outcome.sheets[sheet.id]?.error == nil)
    #expect(try self.input("A1", model) == "42")
    #expect(model.workbook.sheets[0].isPopulated)
  }

  @Test func reportsWhyASheetCannotBePopulated() async throws {
    let model = try await self.makeModel(try self.makeWorkbook(initializer: """
      (define (populate sheet)
        (cell-set! sheet "A1" 1)
        (error "no data"))
      """))
    let sheet = model.workbook.sheets[0]
    #expect(model.outcome.sheets[sheet.id]?.error?.contains("no data") == true)
    #expect(!sheet.isPopulated)
    #expect(sheet.cells.isEmpty)
    #expect(model.states[sheet.id]?.isEmpty ?? true)
  }
}
