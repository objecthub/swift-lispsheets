//
//  WorkbookRun.swift
//  LispSheets
//

import Foundation
import LispKit
import LispKitCS

///
/// A command in the menu, defined with `add-command!`
///
nonisolated struct WorkbookCommand: Hashable, Sendable {
  /// Unique among the commands of the workbook and of each sheet
  let name: String
  /// The sheet to which the command belongs; nil for a command of the workbook
  let sheet: SheetID?
}

///
/// A run of a program that may write: a command, the procedure `populate` of a sheet, or the change
/// handlers of an edit.
///
/// The program changes a copy of the document, and the sheets of the interpreter at the same time,
/// so that it can read what it has written. The document gets the changes as a whole when the run
/// has succeeded. If it fails, `EngineWorkbook` takes back the changes of the sheets.
///
/// Formulas that the program reads must not write. So the run keeps track of the formulas that are
/// being computed, since LispKitCS does not tell.
///
nonisolated final class WorkbookRun {

  /// The document before the run
  let original: Workbook

  /// The document with the changes of the program
  private(set) var workbook: Workbook

  /// Has the program changed anything?
  private(set) var hasChanges = false

  /// The sheets in which rows or columns were inserted or deleted
  private(set) var movedSheets: Set<SheetID> = []

  /// Changed cells whose dependents are not pending yet. They are collected, since finding the
  /// dependents takes time.
  private var written: [SheetID: Set<CellPosition>] = [:]

  /// The cells whose formulas are being computed; each one is needed by the one before
  private var formulas: [(sheet: SheetID, position: CellPosition)] = []

  private unowned let engine: EngineWorkbook
  private let thread = Thread.current

  init(_ workbook: Workbook, engine: EngineWorkbook) {
    self.original = workbook
    self.workbook = workbook
    self.engine = engine
  }

  // MARK: - Formulas

  /// Is the code that is running part of a formula that the program reads?
  var isComputingFormula: Bool {
    return !self.formulas.isEmpty
  }

  /// Has to be called when the interpreter gets the formula of a cell to compute it.
  func beginFormula(at pos: CellPosition, of sheet: SheetID) {
    self.formulas.append((sheet, pos))
  }

  /// Has to be called when the formula of a cell was computed. If it has failed because of a
  /// circular reference, there are formulas after it that were not computed.
  func endFormula(at pos: CellPosition, of sheet: SheetID) {
    if let index = self.formulas.firstIndex(where: { $0.sheet == sheet && $0.position == pos }) {
      self.formulas.removeSubrange(index...)
    }
  }

  /// Makes the formulas and tables pending that depend on changed cells.
  func flush() {
    if !self.written.isEmpty {
      let written = self.written
      self.written = [:]
      self.engine.invalidate(written)
    }
  }

  // MARK: - Writing

  /// Throws if the code that is running must not write.
  func checkWriting() throws {
    guard self.formulas.isEmpty else {
      throw RuntimeError.custom("error", "formulas cannot change the workbook", [])
    }
    guard Thread.current === self.thread else {
      throw RuntimeError.custom("error", "only the main thread of a program can change the " +
                                  "workbook", [])
    }
  }

  /// Returns the content of a sheet, including the changes of the program.
  func content(of sheet: EngineSheet) throws -> WorkbookSheet {
    guard let content = self.workbook[sheet: sheet.id] else {
      throw RuntimeError.custom("error", "the workbook has no sheet $0", [.makeString(sheet.name)])
    }
    return content
  }

  /// Changes a sheet, except for the content of its cells.
  func change(_ sheet: EngineSheet, _ change: (inout WorkbookSheet) throws -> Void) throws {
    try self.checkWriting()
    guard let index = self.workbook.sheets.firstIndex(where: { $0.id == sheet.id }) else {
      throw RuntimeError.custom("error", "the workbook has no sheet $0", [.makeString(sheet.name)])
    }
    guard !self.workbook.damagedParts.contains(.sheet(sheet.id)) else {
      throw RuntimeError.custom("error", "the sheet $0 is damaged and cannot be changed",
                                [.makeString(sheet.name)])
    }
    self.hasChanges = true
    try change(&self.workbook.sheets[index])
  }

  /// Sets the contents of cells. Their styles stay.
  func setContents(_ contents: [CellPosition: CellContent?], of sheet: EngineSheet) throws {
    var changed: Set<CellPosition> = []
    try self.change(sheet) { content in
      for (pos, new) in contents {
        var cell = content.cells[pos] ?? Cell()
        if cell.content != new {
          cell.content = new
          content.cells[pos] = cell.isEmpty ? nil : cell
          sheet.set(new, at: pos)
          changed.insert(pos)
        }
      }
    }
    if !changed.isEmpty {
      self.written[sheet.id, default: []].formUnion(changed)
    }
  }

  /// Changes the styles of cells.
  func changeStyles(of positions: some Sequence<CellPosition>,
                    of sheet: EngineSheet,
                    _ change: (inout CellStyle) throws -> Void) throws {
    try self.change(sheet) { content in
      for pos in positions {
        var cell = content.cells[pos] ?? Cell()
        var style = cell.style ?? CellStyle()
        try change(&style)
        cell.style = style.isEmpty ? nil : style
        content.cells[pos] = cell.isEmpty ? nil : cell
      }
    }
  }

  /// Inserts or deletes rows or columns. Formulas follow the moved cells.
  func apply(_ change: CSSheetChange, to sheet: EngineSheet) throws {
    guard change.isValid else {
      throw RuntimeError.custom("error", "these rows or columns cannot be changed", [])
    }
    for other in self.workbook.sheets where self.workbook.damagedParts.contains(.sheet(other.id)) {
      throw RuntimeError.custom("error", "the sheet $0 is damaged and cannot be changed",
                                [.makeString(other.name)])
    }
    self.flush()
    try self.change(sheet) { _ in }
    self.movedSheets.insert(sheet.id)
    let sources = self.engine.apply(change, toSheet: sheet.id)
    self.workbook.apply(change, toSheet: sheet.id, sources: sources)
    self.engine.setTables(self.workbook[sheet: sheet.id]?.tables ?? [], ofSheet: sheet.id)
  }
}

///
/// Calls procedures in the way in which LispKitCS computes formulas: there is a current sheet, what
/// the code reads is recorded, and errors are part of the result.
///
nonisolated final class ProcedureCall {

  /// What a program that may write consists of
  nonisolated enum Call {
    case procedure(Procedure, Exprs = [])
    /// The procedure gets the sheet and a list with the identifiers of the cells.
    case handler(Procedure, sheet: EngineSheet, cells: [CellPosition])
  }

  private let cs: CSContext
  private let formula: CSFormula
  private var body: (() throws -> (Procedure, Exprs))? = nil

  /// Makes the identifiers of the cells for a change handler and calls it. The environment of the
  /// formula refers to it, so that the garbage collector sees it.
  private let handlerCall: Procedure

  init(_ engine: SchemeEngine) throws {
    self.cs = engine.cs
    let env = try engine.makeEnvironment()
    self.handlerCall = try engine.cs.eval(program: """
      (define (call-handler handler sheet cells)
        (handler sheet (map (lambda (cell) (cell-id sheet (car cell) (cdr cell))) cells)))
      call-handler
      """, options: SchemeEngine.options(.lispkit), in: env).asProcedure()
    // The procedure is defined later, since it needs `self`
    self.formula = try engine.cs.makeFormula("(run)", options: SchemeEngine.options(.lispkit),
                                             in: env)
    let run = Procedure("run", { [unowned self] (_: Arguments) throws -> (Procedure, Exprs) in
      guard let body = self.body else {
        throw RuntimeError.custom("error", "there is nothing to run", [])
      }
      return try body()
    })
    env.environment?.define(engine.context.symbols.intern("run"), as: .procedure(run))
  }

  func evaluate(_ call: Call, sheet: CSSheet) -> CSFormulaResult {
    return self.evaluate(sheet: sheet) {
      switch call {
        case .procedure(let procedure, let arguments):
          return (procedure, arguments)
        case .handler(let procedure, let sheet, let cells):
          let cells = cells.map { Expr.pair(.makeNumber($0.column), .makeNumber($0.row)) }
          return (self.handlerCall,
                  [.procedure(procedure), .object(sheet), .makeList(Exprs(cells))])
      }
    }
  }

  /// Calls the procedure that `body` returns. The interpreter must not evaluate anything else.
  func evaluate(sheet: CSSheet,
                _ body: @escaping () throws -> (Procedure, Exprs)) -> CSFormulaResult {
    // Loading a table can need another one, which is loaded in between
    let outer = self.body
    self.body = body
    defer {
      self.body = outer
    }
    return self.cs.evaluate(self.formula, sheet: sheet)
  }
}
