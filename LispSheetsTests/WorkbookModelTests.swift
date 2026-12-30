//
//  WorkbookModelTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
import LispKit
import LispKitCS
@testable import LispSheets

/// Tests of evaluation in the background, stopping, and trust. A test that hangs because
/// something is not stopped fails after a minute.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct WorkbookModelTests {

  nonisolated static let endless = "(let loop () (loop))"

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  private func makeModel(_ cells: [(String, String)] = []) async throws -> WorkbookModel {
    let model = WorkbookModel(codeTrust: try self.makeTrust())
    try model.addSheet(named: "Sheet1")
    for (name, input) in cells {
      try self.set(name, input, model)
    }
    return model
  }

  private func makeTrust() throws -> CodeTrust {
    return CodeTrust(defaults: try #require(UserDefaults(suiteName: "test." + UUID().uuidString)))
  }

  private func set(_ name: String, _ input: String, _ model: WorkbookModel) throws {
    try model.setCell(input, at: self.position(name), sheet: model.workbook.sheets[0].id)
  }

  private func run(_ source: String, _ model: WorkbookModel) async throws {
    try model.setSource(source, syntax: .lispkit, of: .program(model.workbook.initializer.id))
    try await model.runPrograms()
  }

  private func state(_ name: String, _ model: WorkbookModel) throws -> CellState? {
    return model.state(of: try self.position(name), sheet: model.workbook.sheets[0].id)
  }

  private func text(_ name: String, _ model: WorkbookModel) throws -> String? {
    return try self.state(name, model)?.text
  }

  private func input(_ name: String, _ model: WorkbookModel) throws -> String? {
    return model.workbook.sheets[0].cells[try self.position(name)]?.content?.input
  }

  // MARK: - Styles and sizes

  @Test func formattingIsUndoable() async throws {
    let undoManager = UndoManager()
    undoManager.groupsByEvent = false
    let model = try await self.makeModel([("A1", "1"), ("B1", "=A1 + 1")])
    await model.waitUntilIdle()
    model.undoManager = undoManager
    let id = model.workbook.sheets[0].id
    let original = model.workbook
    func step(_ change: () throws -> Void) rethrows {
      undoManager.beginUndoGrouping()
      try change()
      undoManager.endUndoGrouping()
    }
    let area = StyleArea(columns: 0...2, rows: 0...0)
    try step { try model.toggleStyle(\.bold, in: area, ofSheet: id) }
    // No formula depends on it
    #expect(model.activity == .idle)
    #expect(try self.text("B1", model) == "2")
    #expect(model.workbook.sheets[0].cells.values.allSatisfy { $0.style?.bold == true })
    #expect(model.workbook.sheets[0].cells.count == 3)
    let bold = model.workbook
    try step { try model.toggleStyle(\.bold, in: area, ofSheet: id) }
    #expect(model.workbook.sheets[0].cells.values.allSatisfy { $0.style?.bold == false })
    undoManager.undo()
    #expect(model.workbook == bold)
    try step { try model.setColumnWidths([0: 120, 1: 50], ofSheet: id) }
    #expect(model.workbook.sheets[0].layout.columnWidths == [0: 120, 1: 50])
    #expect(undoManager.undoActionName == "Change Column Width")
    try step { try model.setColumnWidths([0: nil], ofSheet: id) }
    #expect(model.workbook.sheets[0].layout.columnWidths == [1: 50])
    let changed = model.workbook
    (1...3).forEach { _ in undoManager.undo() }
    #expect(model.workbook == original)
    #expect(!undoManager.canUndo)
    (1...3).forEach { _ in undoManager.redo() }
    #expect(model.workbook == changed)
    // Nothing changes, so there is nothing to undo
    try model.setColumnWidths([1: 50], ofSheet: id)
    #expect(model.workbook == changed)
  }

  @Test func hidingIsAnUndoStep() async throws {
    let undoManager = UndoManager()
    undoManager.groupsByEvent = false
    let model = try await self.makeModel()
    model.undoManager = undoManager
    let id = model.workbook.sheets[0].id
    let original = model.workbook
    func step(_ change: () throws -> Void) rethrows {
      undoManager.beginUndoGrouping()
      try change()
      undoManager.endUndoGrouping()
    }
    try step { try model.setHidden(true, columns: 2...4, ofSheet: id) }
    #expect(undoManager.undoActionName == "Hide Columns")
    try step { try model.setHidden(true, rows: 1...1, ofSheet: id) }
    #expect(undoManager.undoActionName == "Hide Row")
    try step { try model.setHidden(false, columns: 0...25, ofSheet: id) }
    #expect(undoManager.undoActionName == "Unhide Columns")
    #expect(model.workbook.sheets[0].layout.hiddenColumns.isEmpty)
    #expect(model.workbook.sheets[0].layout.hiddenRows.ranges == [1...1])
    #expect(throws: (any Error).self) {
      try model.setHidden(true, columns: 0...25, ofSheet: id)
    }
    (1...3).forEach { _ in undoManager.undo() }
    #expect(model.workbook == original)
  }

  @Test func freezingIsAnUndoStep() async throws {
    let undoManager = UndoManager()
    undoManager.groupsByEvent = false
    let model = try await self.makeModel()
    model.undoManager = undoManager
    let id = model.workbook.sheets[0].id
    let original = model.workbook
    func step(_ change: () throws -> Void) rethrows {
      undoManager.beginUndoGrouping()
      try change()
      undoManager.endUndoGrouping()
    }
    try step { try model.setFrozenColumns(2, ofSheet: id) }
    #expect(undoManager.undoActionName == "Freeze Columns")
    try step { try model.setFrozenRows(1, ofSheet: id) }
    #expect(undoManager.undoActionName == "Freeze Rows")
    #expect(model.workbook.sheets[0].layout.frozenColumns == 2)
    #expect(model.workbook.sheets[0].layout.frozenRows == 1)
    try step { try model.setFrozenColumns(0, ofSheet: id) }
    #expect(undoManager.undoActionName == "Unfreeze Columns")
    #expect(model.workbook.sheets[0].layout.frozenColumns == 0)
    (1...3).forEach { _ in undoManager.undo() }
    #expect(model.workbook == original)
  }

  @Test func tryingOutColorsIsOneStep() async throws {
    let undoManager = UndoManager()
    let model = try await self.makeModel()
    model.undoManager = undoManager
    let id = model.workbook.sheets[0].id
    let original = model.workbook
    let cell = StyleArea(columns: 0...0, rows: 0...0)
    for red in 1...3 {
      try model.changeStyles(in: cell, ofSheet: id, id: "color") {
        $0.color = StyleColor(red: UInt8(red), green: 0, blue: 0)
      }
    }
    #expect(model.workbook.sheets[0].cells.values.first?.style?.color?.red == 3)
    undoManager.undo()
    #expect(model.workbook == original)
    undoManager.redo()
    #expect(model.workbook.sheets[0].cells.values.first?.style?.color?.red == 3)
  }

  private func status(_ name: String, _ model: WorkbookModel) throws -> WorkbookModel.Status {
    return model.status(of: try self.position(name), sheet: model.workbook.sheets[0].id)
  }

  private func wait(until condition: () throws -> Bool) async throws {
    while try !condition() {
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  // MARK: - Jobs

  @Test func jobsRunOffTheMainThread() async throws {
    let engine = try SchemeEngine()
    let result = Box()
    await EvaluationJob(engine: engine).run { _ in
      result.set(Thread.isMainThread ? "main" : engine.evaluate("(+ 1 2)").value)
    }
    #expect(result.value == "3")
  }

  @Test func jobsCancelledBeforeTheyRunEnd() async throws {
    let engine = try SchemeEngine()
    let job = EvaluationJob(engine: engine)
    job.cancel()
    // The work does not check `isCancelled`: repeating the abort stops it nevertheless
    await job.run { _ in
      _ = engine.evaluate(WorkbookModelTests.endless)
    }
    #expect(engine.evaluate("(+ 1 2)").value == "3")
  }

  /// Aborts that arrive when an evaluation starts or ends must not affect the next job.
  @Test func cancellingAtAnyTimeKeepsTheEngineUsable() async throws {
    let engine = try SchemeEngine()
    for i in 0..<200 {
      let job = EvaluationJob(engine: engine)
      DispatchQueue.global().asyncAfter(deadline: .now() + .microseconds(i * 10)) {
        job.cancel()
      }
      await job.run { job in
        for _ in 0..<20 where !job.isCancelled {
          _ = engine.evaluate("(+ 1 2)")
        }
      }
    }
    #expect(engine.evaluate("(+ 1 2)").value == "3")
  }

  // MARK: - Programs and formulas

  @Test func computesFormulas() async throws {
    let model = try await self.makeModel([("A1", "7"), ("A2", "=square(A1)")])
    try await self.run("(define (square x) (* x x)) (display \"defined\")", model)
    await model.waitUntilIdle()
    #expect(try self.text("A2", model) == "49")
    #expect(model.output == "defined")
    #expect(model.evaluation?.error == nil)
    try self.set("A1", "8", model)
    await model.waitUntilIdle()
    #expect(try self.text("A2", model) == "64")
    #expect(try self.state("A2", model)?.dependencies == ["Sheet1.A1"])
    #expect(model.results(ofSheet: model.workbook.sheets[0].id).cells ==
              [try self.position("A2"): .value("64")])
  }

  /// Changes that spread over many steps use an index of the formulas.
  @Test func changesSpreadAlongChains() async throws {
    var cells = [("A1", "1"), ("C1", "=sum(A40:A60)"), ("C2", "=sum(A1:A300)"),
                 ("C3", "=sum(A*)"), ("C4", "=C3 + 1"), ("G1", "=A300")]
    cells += (2...300).map { ("A\($0)", "=A\($0 - 1) + 1") }
    cells += (2...20).map { ("G\($0)", "=sum(G\($0 - 1):H\($0 - 1))") }
    let model = try await self.makeModel(cells)
    for (first, last, sums) in [("1", "300", ["1050", "45150", "45150", "45151"]),
                                ("2", "301", ["1071", "45450", "45450", "45451"])] {
      try self.set("A1", first, model)
      await model.waitUntilIdle()
      #expect(try self.text("A300", model) == last)
      #expect(try self.text("G20", model) == last)
      #expect(try ["C1", "C2", "C3", "C4"].map { try self.text($0, model) } == sums)
    }
  }

  @Test func reportsErrors() async throws {
    let model = try await self.makeModel([("A1", "=1 / 0")])
    await model.waitUntilIdle()
    #expect(try self.state("A1", model)?.error != nil)
    #expect(throws: InputError.self) {
      try self.set("A1", "=1 +", model)
    }
    #expect(try self.input("A1", model) == "=1 / 0")
  }

  @Test func removedDefinitionsDisappear() async throws {
    let model = try await self.makeModel([("A1", "=x")])
    try await self.run("(define x 1)", model)
    await model.waitUntilIdle()
    #expect(try self.text("A1", model) == "1" && !model.needsRun)
    try model.setSource("", of: .program(model.workbook.initializer.id))
    #expect(model.needsRun)
    try await model.runPrograms()
    await model.waitUntilIdle()
    #expect(try self.state("A1", model)?.error != nil)
  }

  @Test func formulasFollowInsertedRows() async throws {
    let model = try await self.makeModel([("A1", "7"), ("A2", "=A1 + 1")])
    try await model.apply(.insertRows(at: 0, count: 1), toSheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
    #expect(try self.state("A1", model) == nil)
    #expect(try self.input("A1", model) == nil)
    #expect(try self.input("A3", model) == "=A2 + 1")
    #expect(try self.text("A3", model) == "8")
    await #expect(throws: WorkbookModel.ModelError.invalidChange) {
      try await model.apply(.deleteRows(at: -1, count: 1), toSheet: model.workbook.sheets[0].id)
    }
  }

  @Test func insertingWithTheFormatIsOneUndoStep() async throws {
    let undoManager = UndoManager()
    undoManager.groupsByEvent = false
    let model = try await self.makeModel([("A1", "7"), ("A2", "=A1 + 1")])
    let sheet = model.workbook.sheets[0].id
    try model.changeStyles(in: StyleArea(columns: nil, rows: 0...0), ofSheet: sheet) {
      $0.bold = true
    }
    await model.waitUntilIdle()
    model.undoManager = undoManager
    let original = model.workbook
    undoManager.beginUndoGrouping()
    try await model.apply(.insertRows(at: 1, count: 1), likeIndex: 0, toSheet: sheet)
    undoManager.endUndoGrouping()
    await model.waitUntilIdle()
    #expect(model.workbook.sheets[0].styles.rows == [0: CellStyle(bold: true),
                                                     1: CellStyle(bold: true)])
    #expect(try self.input("A2", model) == nil && self.text("A3", model) == "8")
    undoManager.undo()
    await model.waitUntilIdle()
    #expect(model.workbook == original)
  }

  @Test func formulasFollowSeveralColumnsAndRows() async throws {
    let model = try await self.makeModel([("A1", "7"), ("B1", "1"), ("C1", "2"), ("D1", "=A1 + 1"),
                                          ("A4", "=D1 + 1")])
    let sheet = model.workbook.sheets[0].id
    try await model.apply(.insertColumns(at: 1, count: 2), toSheet: sheet)
    await model.waitUntilIdle()
    #expect(try self.input("D1", model) == "1" && self.input("E1", model) == "2")
    #expect(try self.input("A4", model) == "=F1 + 1")
    try await model.apply(.deleteColumns(at: 1, count: 4), toSheet: sheet)
    try await model.apply(.deleteRows(at: 1, count: 2), toSheet: sheet)
    await model.waitUntilIdle()
    #expect(try self.input("B1", model) == "=A1 + 1")
    #expect(try self.input("A2", model) == "=B1 + 1")
    #expect(try self.text("A2", model) == "9")
    #expect(model.workbook.sheets[0].cells.count == 3)
  }

  @Test func addsRowsAndColumns() async throws {
    let undoManager = UndoManager()
    undoManager.groupsByEvent = false
    let model = try await self.makeModel([("A1", "=A500")])
    await model.waitUntilIdle()
    model.undoManager = undoManager
    let sheet = model.workbook.sheets[0].id
    var size: [Int] {
      let layout = model.workbook.sheets[0].layout
      return [layout.columnCount, layout.rowCount]
    }
    // A formula can refer to cells behind the end
    #expect(size == [26, 200])
    undoManager.beginUndoGrouping()
    try model.addRows(100, toSheet: sheet)
    undoManager.endUndoGrouping()
    undoManager.beginUndoGrouping()
    try model.addColumns(1, toSheet: sheet)
    undoManager.endUndoGrouping()
    #expect(size == [27, 300] && undoManager.undoActionName == "Add Column")
    undoManager.undo()
    #expect(size == [26, 300] && undoManager.undoActionName == "Add Rows")
    undoManager.undo()
    #expect(size == [26, 200])
    undoManager.redo()
    #expect(size == [26, 300])
    #expect(throws: WorkbookModel.ModelError.invalidSheetSize) {
      try model.addRows(0, toSheet: sheet)
    }
    #expect(throws: WorkbookModel.ModelError.invalidSheetSize) {
      try model.addColumns(SheetLayout.maxColumnCount, toSheet: sheet)
    }
  }

  @Test func insertingAndDeletingChangesTheSize() async throws {
    let model = try await self.makeModel([("Z200", "7")])
    let sheet = model.workbook.sheets[0].id
    try await model.apply(.insertRows(at: 200, count: 3), toSheet: sheet)
    try await model.apply(.insertColumns(at: 0, count: 2), toSheet: sheet)
    // Nothing gets behind the end
    #expect(try self.input("AB200", model) == "7")
    #expect(model.workbook.sheets[0].layout.columnCount == 28)
    #expect(model.workbook.sheets[0].layout.rowCount == 203)
    try await model.apply(.deleteRows(at: 1, count: 202), toSheet: sheet)
    #expect(model.workbook.sheets[0].layout.rowCount == 1)
    for change in [CSSheetChange.deleteRows(at: 0, count: 1), .deleteColumns(at: 0, count: 28),
                   .insertColumns(at: 0, count: SheetLayout.maxColumnCount)] {
      await #expect(throws: WorkbookModel.ModelError.invalidSheetSize) {
        try await model.apply(change, toSheet: sheet)
      }
    }
  }

  @Test func addedAndRemovedSheets() async throws {
    let model = try await self.makeModel([("A1", "=New.A1")])
    try await self.run("(define rate 3)", model)
    await model.waitUntilIdle()
    #expect(try self.state("A1", model)?.error != nil)
    var sheet = WorkbookSheet(name: "New")
    sheet.cells[try self.position("A1")] = Cell(.formula("twice(rate)", syntax: .cs))
    sheet.initializer.syntax = .lispkit
    sheet.initializer.source = "(define (twice x) (* 2 x)) 'done"
    try model.addSheet(sheet)
    await model.waitUntilIdle()
    #expect(model.outcome.sheets[sheet.id] == SchemeEngine.Evaluation(value: "done"))
    #expect(try self.text("A1", model) == "6")
    #expect(throws: WorkbookModel.ModelError.duplicateSheetName("New")) {
      try model.addSheet(named: "New")
    }
    try model.removeSheet(sheet.id)
    await model.waitUntilIdle()
    #expect(model.workbook.sheets.count == 1)
    #expect(try self.state("A1", model)?.error != nil)
  }

  @Test func stylesStayWhenTheContentChanges() async throws {
    var sheet = WorkbookSheet(name: "Data")
    let a1 = try self.position("A1")
    sheet.cells[a1] = Cell(.value(CellValue("x")), style: CellStyle(bold: true))
    let model = try await self.makeModel()
    try model.addSheet(sheet)
    try model.setCell("5", at: a1, sheet: sheet.id)
    #expect(model.workbook[sheet: sheet.id]?.cells[a1] ==
              Cell(.value(CellValue(5)), style: CellStyle(bold: true)))
    try model.setCell("", at: a1, sheet: sheet.id)
    #expect(model.workbook[sheet: sheet.id]?.cells[a1] == Cell(style: CellStyle(bold: true)))
    #expect(model.state(of: a1, sheet: sheet.id) == nil)
    await model.waitUntilIdle()
    #expect(model.state(of: a1, sheet: sheet.id) == nil)
  }

  @Test func damagedSheetsCannotBeChanged() async throws {
    var workbook = Workbook()
    let sheet = WorkbookSheet(name: "Data")
    workbook.sheets = [sheet]
    workbook.damagedParts = [.sheet(sheet.id)]
    let model = WorkbookModel(opening: workbook, codeTrust: try self.makeTrust())
    #expect(throws: WorkbookModel.ModelError.damaged(.sheet(sheet.id))) {
      try self.set("A1", "1", model)
    }
    await #expect(throws: WorkbookModel.ModelError.damaged(.sheet(sheet.id))) {
      try await model.apply(.insertRows(at: 0, count: 1), toSheet: sheet.id)
    }
  }

  @Test func stopsPrograms() async throws {
    let model = try await self.makeModel([("A1", "=1 + 1")])
    try await self.run("(display \"started\") " + WorkbookModelTests.endless, model)
    #expect(model.activity == .runningPrograms)
    // The output appears while the program runs
    try await self.wait { model.output == "started" }
    model.stop()
    #expect(model.isStopping)
    await model.waitUntilIdle()
    #expect(model.evaluation?.error == "The program was stopped.")
    #expect(try self.text("A1", model) == "2")
  }

  /// The document can be edited while a program runs. Formulas are computed afterwards.
  @Test func cellsCanBeEditedWhileProgramsRun() async throws {
    let model = try await self.makeModel([("A1", "1"), ("A2", "=A1 + 1")])
    try await self.run(WorkbookModelTests.endless, model)
    try self.set("A1", "5", model)
    try self.set("A3", "=A2 * 2", model)
    #expect(try self.text("A1", model) == "5")
    #expect(try self.input("A3", model) == "=A2 * 2")
    let sheet = model.workbook.sheets[0].id
    let change = Task {
      try await model.apply(.insertRows(at: 0, count: 1), toSheet: sheet)
    }
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.activity == .runningPrograms)
    #expect(try self.text("A1", model) == "5")
    // This change comes before the rows are inserted, although it was made later
    try self.set("B1", "9", model)
    model.stop()
    try await change.value
    await model.waitUntilIdle()
    #expect(try self.text("B2", model) == "9")
    #expect(try self.input("A4", model) == "=A3 * 2")
    #expect(try self.text("A4", model) == "12")
  }

  @Test func stoppedFormulasAreSkipped() async throws {
    let model = try await self.makeModel()
    await model.waitUntilIdle()
    try self.set("A1", "@=" + WorkbookModelTests.endless, model)
    #expect(model.activity == .calculating)
    // The change interrupts the endless formula, which is then computed again
    try self.set("A2", "=1 + 2", model)
    #expect(model.activity == .calculating)
    #expect(try self.status("A2", model) == .calculating)
    try await Task.sleep(for: .milliseconds(200))
    model.stop()
    await model.waitUntilIdle()
    #expect(try self.status("A1", model) == .stopped)
    #expect(try self.status("A2", model) == .notCalculated)
    // The next recalculation skips the stopped formula and reaches the other one
    try self.set("A3", "=A2 * 2", model)
    await model.waitUntilIdle()
    #expect(try self.status("A1", model) == .stopped)
    #expect(try self.text("A2", model) == "3")
    #expect(try self.text("A3", model) == "6")
    // Changing the formula computes it
    try self.set("A1", "=4", model)
    await model.waitUntilIdle()
    #expect(try self.text("A1", model) == "4")
  }

  @Test func releasedModelsStopTheirJob() async throws {
    var model: WorkbookModel? = WorkbookModel(codeTrust: try self.makeTrust())
    weak let released = model
    if let model {
      try await self.run("(display \"started\") " + WorkbookModelTests.endless, model)
      try await self.wait { model.output == "started" }
    }
    // The running engine retains the console
    weak let console = model?.console
    model = nil
    try await self.wait { released == nil && console == nil }
  }

  // MARK: - Undo

  /// Performs `action` as one step of undo.
  private func step(_ undoManager: UndoManager, _ action: () async throws -> Void) async throws {
    undoManager.beginUndoGrouping()
    try await action()
    undoManager.endUndoGrouping()
  }

  private func makeUndoManager(_ model: WorkbookModel) -> UndoManager {
    let undoManager = UndoManager()
    undoManager.groupsByEvent = false
    model.undoManager = undoManager
    return undoManager
  }

  /// The text for editing a cell is kept, but must never be the one of another content.
  @Test func inputsFollowTheWorkbook() async throws {
    let model = try await self.makeModel([("A1", "1e5"), ("A2", "@(1 2)")])
    let undoManager = self.makeUndoManager(model)
    let (a1, a2) = (try self.position("A1"), try self.position("A2"))
    let sheet = model.workbook.sheets[0].id
    func inputs() -> [String?] {
      // Asking twice returns the text that was kept
      return [a1, a1, a2, a2].map { model.input(at: $0, sheet: sheet) }
    }
    #expect(inputs() == ["1e5", "1e5", "@(1 2)", "@(1 2)"])
    try await self.step(undoManager) {
      try model.setContent(.value(CellValue("1e5")), at: a2, sheet: sheet)
    }
    #expect(inputs() == ["1e5", "1e5", "'1e5", "'1e5"])
    undoManager.undo()
    #expect(inputs() == ["1e5", "1e5", "@(1 2)", "@(1 2)"])
    try await self.step(undoManager) {
      try await model.apply(.insertRows(at: 0, count: 1), toSheet: sheet)
    }
    #expect(inputs() == [nil, nil, "1e5", "1e5"])
    try await self.step(undoManager) {
      let other = try model.addSheet(named: "Other")
      #expect(model.input(at: a2, sheet: sheet) == "1e5")
      #expect(model.input(at: a2, sheet: other) == nil)
    }
    model.reload(Workbook())
    #expect(model.input(at: a2, sheet: sheet) == nil)
  }

  @Test func undoesChangesOfCells() async throws {
    let model = try await self.makeModel([("A1", "7"), ("A2", "=A1 + 1")])
    let undoManager = self.makeUndoManager(model)
    let original = model.workbook
    try await self.step(undoManager) {
      try self.set("A1", "8", model)
    }
    try await self.step(undoManager) {
      try self.set("A2", "", model)
    }
    // Entering the same content again is no change
    try self.set("A1", "8", model)
    #expect(undoManager.undoActionName == "Clear Cell")
    undoManager.undo()
    await model.waitUntilIdle()
    #expect(try self.text("A2", model) == "9")
    undoManager.undo()
    #expect(model.workbook == original)
    #expect(!undoManager.canUndo)
    await model.waitUntilIdle()
    #expect(try self.text("A2", model) == "8")
    undoManager.redo()
    await model.waitUntilIdle()
    #expect(try self.text("A2", model) == "9")
    undoManager.redo()
    #expect(try self.state("A2", model) == nil)
  }

  @Test func undoesDeletedRows() async throws {
    let model = try await self.makeModel([("A1", "7"), ("A2", "=A1 + 1"), ("A3", "=A2 * 2")])
    let undoManager = self.makeUndoManager(model)
    let original = model.workbook
    try await self.step(undoManager) {
      try await model.apply(.deleteRows(at: 0, count: 1), toSheet: original.sheets[0].id)
    }
    await model.waitUntilIdle()
    #expect(undoManager.undoActionName == "Delete Row")
    #expect(try self.state("A1", model)?.error != nil)
    let changed = model.workbook
    undoManager.undo()
    #expect(model.workbook == original)
    await model.waitUntilIdle()
    #expect(try self.text("A3", model) == "16")
    undoManager.redo()
    #expect(model.workbook == changed)
    await model.waitUntilIdle()
    #expect(try self.state("A1", model)?.error != nil)
  }

  @Test func undoesDeletedSheets() async throws {
    let model = try await self.makeModel([("A1", "=New.A1")])
    let undoManager = self.makeUndoManager(model)
    var sheet = WorkbookSheet(name: "New")
    sheet.cells[try self.position("A1")] = Cell(.formula("x + 1", syntax: .cs))
    sheet.initializer.syntax = .lispkit
    sheet.initializer.source = "(define x 1)"
    try await self.step(undoManager) {
      try model.addSheet(sheet)
    }
    let original = model.workbook
    await model.waitUntilIdle()
    #expect(try self.text("A1", model) == "2")
    try await self.step(undoManager) {
      try model.removeSheet(sheet.id)
    }
    await model.waitUntilIdle()
    #expect(try self.state("A1", model)?.error != nil)
    undoManager.undo()
    #expect(model.workbook == original)
    // The initializer of the sheet runs again
    await model.waitUntilIdle()
    #expect(try self.text("A1", model) == "2")
    undoManager.undo()
    await model.waitUntilIdle()
    #expect(model.workbook.sheets.count == 1)
    #expect(model.states.count == 1)
  }

  /// Sheets and programs can be changed while a program runs.
  @Test func undoWorksWhileProgramsRun() async throws {
    let model = try await self.makeModel([("A1", "1"), ("A2", "=A1 + 1")])
    try await self.run(WorkbookModelTests.endless, model)
    let undoManager = self.makeUndoManager(model)
    let original = model.workbook
    try await self.step(undoManager) {
      try self.set("A1", "5", model)
      try model.removeSheet(original.sheets[0].id)
      try model.setSource("", of: .program(original.initializer.id))
    }
    #expect(model.activity == .runningPrograms)
    undoManager.undo()
    #expect(model.workbook == original)
    #expect(model.activity == .runningPrograms)
    model.stop()
    await model.waitUntilIdle()
    #expect(try self.text("A2", model) == "2")
  }

  // MARK: - Trust

  @Test func reloadedCodeNeedsTrust() async throws {
    let trust = try self.makeTrust()
    let foreign = try self.makeForeign()
    let model = WorkbookModel(opening: foreign, codeTrust: trust)
    model.trust()
    await model.waitUntilIdle()
    // Other values, but the same code
    var changed = foreign
    changed.sheets[0].cells[try self.position("A1")] = Cell(.value(CellValue(5)))
    model.reload(changed)
    #expect(model.isTrusted)
    await model.waitUntilIdle()
    #expect(try self.text("B1", model) == "6")
    changed.initializer.source = "(display \"other\")"
    model.reload(changed, results: [
      changed.sheets[0].id: SheetResults(cells: [try self.position("B1"): .value("6")]),
    ])
    #expect(!model.isTrusted)
    await model.waitUntilIdle()
    #expect(model.output == "")
    #expect(try self.text("B1", model) == "6")
    #expect(try self.status("B1", model) == .needsTrust)
  }

  private func makeForeign() throws -> Workbook {
    var workbook = Workbook()
    workbook.initializer.syntax = .lispkit
    workbook.initializer.source = "(display \"ran\")"
    var sheet = WorkbookSheet(name: "Data")
    sheet.cells[try self.position("A1")] = Cell(.value(CellValue(1)))
    sheet.cells[try self.position("B1")] = Cell(.formula("A1 + 1", syntax: .cs))
    workbook.sheets = [sheet]
    return workbook
  }

  @Test func codeFromFilesNeedsTrust() async throws {
    let workbook = try self.makeForeign()
    let results = SheetResults(cells: [try self.position("B1"): .value("2")])
    let model = WorkbookModel(opening: workbook, results: [workbook.sheets[0].id: results],
                              codeTrust: try self.makeTrust())
    #expect(!model.isTrusted)
    #expect(model.code == ["Workbook: (display \"ran\")", "Data.B1: =A1 + 1"])
    #expect(try self.text("A1", model) == "1")
    #expect(try self.text("B1", model) == "2")
    #expect(try self.status("B1", model) == .needsTrust)
    await model.waitUntilIdle()
    #expect(try self.text("B1", model) == "2")
    await #expect(throws: WorkbookModel.ModelError.notTrusted) {
      try await model.runPrograms()
    }
    await #expect(throws: WorkbookModel.ModelError.notTrusted) {
      try await model.recalculate()
    }
    // Changes are possible, but compute nothing
    try self.set("A1", "5", model)
    #expect(model.activity == .idle)
    #expect(try self.status("B1", model) == .needsTrust)
    #expect(model.output == "" && model.evaluation == nil)
    model.trust()
    await model.waitUntilIdle()
    #expect(model.output == "ran")
    #expect(try self.text("B1", model) == "6")
  }

  @Test func trustIsRememberedForTheSameCode() async throws {
    let trust = try self.makeTrust()
    func open(_ workbook: Workbook) -> WorkbookModel {
      return WorkbookModel(opening: workbook, codeTrust: trust)
    }
    let foreign = try self.makeForeign()
    let first = open(foreign)
    first.trust()
    let second = open(foreign)
    #expect(second.isTrusted)
    await second.waitUntilIdle()
    #expect(second.output == "ran")
    // Every kind of code needs consent
    var changes: [Workbook] = Array(repeating: foreign, count: 5)
    changes[0].initializer.source += " (display \"more\")"
    changes[1].sheets[0].cells[try self.position("B1")] = Cell(.formula("A1 + 2", syntax: .cs))
    changes[2].sheets[0].initializer.source = "1"
    changes[3].programs = [WorkbookProgram(name: "Other", source: "1")]
    changes[4].libraries = [WorkbookLibrary(source: "(define-library (a))")]
    for changed in changes {
      #expect(!open(changed).isTrusted)
    }
    // Values are no code
    var changed = foreign
    changed.sheets[0].cells[try self.position("A1")] = Cell(.value(CellValue(2)))
    let third = open(changed)
    #expect(third.isTrusted)
    // The user's own changes are remembered when the workbook is saved
    try third.setSource("(display \"mine\")", of: .program(third.workbook.initializer.id))
    #expect(!open(third.workbook).isTrusted)
    third.rememberTrust()
    #expect(open(third.workbook).isTrusted)
  }

  @Test func workbooksWithoutCodeNeedNoTrust() throws {
    var workbook = Workbook()
    workbook.sheets = [WorkbookSheet(name: "Data")]
    #expect(WorkbookModel(opening: workbook, codeTrust: try self.makeTrust()).isTrusted)
  }
}

/// A result that a job hands to the test
nonisolated private final class Box: @unchecked Sendable {
  private(set) var value: String? = nil

  func set(_ value: String?) {
    self.value = value
  }
}
