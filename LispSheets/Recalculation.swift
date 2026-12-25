//
//  Recalculation.swift
//  LispSheets
//

import Foundation
import LispKit
import LispKitCS

///
/// What the interface shows of a cell. Cells are copies, so they can be shown while the
/// engine evaluates code.
///
nonisolated struct CellState {

  /// The longest text shown in a cell
  static let maxLength = 1000

  /// The text that sets the cell to its content when it is typed, e.g. `=A1 + 1`
  let input: String

  /// The formula, if the cell has one
  let formula: CSFormula?

  /// The text of the value. While `isPending` is true, this is the text of the last known
  /// value, which may be outdated.
  var text = ""

  /// The message of the error of a failed formula
  var error: String? = nil

  /// What the formula read, e.g. `Data.A1`
  var dependencies: [String] = []

  /// Does the formula need to be computed?
  var isPending = false

  private init(input: String, formula: CSFormula?) {
    self.input = input
    self.formula = formula
  }

  /// The state of a cell with the given result
  init(input: String, formula: CSFormula?, result: CSFormulaResult, of sheet: CSGridSheet) {
    self.init(input: input, formula: formula)
    self.dependencies = result.dependencies.map { $0.description }
    if let error = result.error {
      self.error = error.message
    } else if let value = result.value {
      let text = sheet.workbook.cs.display(value, syntax: formula?.syntax ?? .cs)
      self.text = String(text.prefix(CellState.maxLength))
    }
  }

  /// Returns the state of the cell at `pos`, or nil if it is empty. This evaluates nothing.
  /// `previous` is the last known state of the cell.
  static func current(at pos: CSGridSheet.Position,
                      of sheet: CSGridSheet,
                      previous: CellState?) -> CellState? {
    let formula = sheet.formula(column: pos.column, row: pos.row)
    if let formula {
      let known = previous?.formula === formula ? previous : nil
      if CellState.isPending(pos, of: sheet) {
        var state = CellState(input: formula.input, formula: formula)
        state.text = known?.text ?? ""
        state.dependencies = known?.dependencies ?? []
        state.isPending = true
        return state
      } else if let known, !known.isPending {
        return known
      }
    }
    let input = sheet.input(column: pos.column, row: pos.row)
    guard !input.isEmpty else {
      return nil
    }
    // The result is known, so this does not evaluate the formula
    return CellState(input: input, formula: formula,
                     result: sheet.result(column: pos.column, row: pos.row), of: sheet)
  }

  /// Is the cell at `pos` a formula whose result is not known?
  static func isPending(_ pos: CSGridSheet.Position, of sheet: CSGridSheet) -> Bool {
    guard let content = try? sheet.cell(column: pos.column, row: pos.row),
          case .pending(_) = content else {
      return false
    }
    return true
  }
}

///
/// Computes pending formulas one after the other. `run` is the work of an `EvaluationJob`;
/// meanwhile, the main thread collects the results with `takeResults`.
///
nonisolated final class Recalculation: @unchecked Sendable {

  /// A formula cell to compute
  nonisolated struct Target {
    let sheetIndex: Int
    let sheet: CSGridSheet
    let position: CSGridSheet.Position
  }

  private let targets: [Target]
  private let lock = NSLock()
  private var results: [(target: Target, cell: CellState)] = []

  /// The formula that was being computed when the job was cancelled; read it only after the
  /// job has ended
  private(set) var interrupted: CSFormula? = nil

  init(targets: [Target]) {
    self.targets = targets
  }

  /// Returns the cells computed since the last call.
  func takeResults() -> [(target: Target, cell: CellState)] {
    return self.lock.withLock {
      let results = self.results
      self.results = []
      return results
    }
  }

  func run(_ job: EvaluationJob) {
    for target in self.targets {
      let (sheet, pos) = (target.sheet, target.position)
      guard let formula = sheet.formula(column: pos.column, row: pos.row) else {
        continue
      }
      // Computing a formula also computes the pending cells that it reads. Those results are
      // reported even after the job was cancelled.
      if job.isCancelled && CellState.isPending(pos, of: sheet) {
        continue
      }
      let result = sheet.result(column: pos.column, row: pos.row)
      if job.isCancelled && CellState.isPending(pos, of: sheet) {
        self.interrupted = formula
        continue
      }
      let cell = CellState(input: formula.input, formula: formula, result: result, of: sheet)
      self.lock.withLock {
        self.results.append((target, cell))
      }
    }
  }
}
