//
//  WorkbookProceduresTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
import LispKit
import LispKitCS
@testable import LispSheets

/// Tests of `(lispsheets workbook)`, of commands and of `populate`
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

  @Test(arguments: [
    "(cell-set! #f \"A1\" car)", "(cell-set! #f \"A1:B2\" 1)", "(cell-set! #f \"foo\" 1)",
    "(range-set! #f \"A1:B2\" '((1 2)))", "(range-fill! #f \"A*\" 1)",
    "(cell-formula-set! #f \"A1\" \"1 +\")", "(cell-style-update! #f \"A1\" '((bald . #t)))",
    "(cell-style-update! #f \"A1\" '((color . \"red\")))", "(rows-insert! #f -1)",
    "(asset-read \"x\")", "(table-refresh! #f \"T\")", "(add-command! \"x\" (lambda () 1))"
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
                                          "A2": "@=(utf8->string (asset-read \"a.txt\"))",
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
