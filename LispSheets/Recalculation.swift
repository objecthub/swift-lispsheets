//
//  Recalculation.swift
//  LispSheets
//

import Foundation

///
/// Loads pending tables and computes pending formulas, one after the other. `run` is the work
/// of an `EvaluationJob`; meanwhile, the main thread collects the results with `takeResults` and
/// `takeTables`.
///
nonisolated final class Recalculation: @unchecked Sendable {

  /// A formula cell to compute
  nonisolated struct Target {
    let sheet: EngineSheet
    let position: CellPosition
  }

  private let targets: [Target]
  private let tables: [EngineTable]
  private let loader: TableLoader

  /// False in a workbook that is not trusted. Then only tables from assets are loaded.
  private let runsCode: Bool

  private let lock = NSLock()
  private var results: [(target: Target, state: CellState)] = []
  private var tableResults: [(table: EngineTable, state: TableState)] = []

  /// The formula that was being computed when the job was cancelled; read it only after the
  /// job has ended
  private(set) var interrupted: Target? = nil

  /// The table that was being loaded when the job was cancelled
  private(set) var interruptedTable: EngineTable? = nil

  init(targets: [Target], tables: [EngineTable], loader: TableLoader, runsCode: Bool) {
    self.targets = targets
    self.tables = tables
    self.loader = loader
    self.runsCode = runsCode
  }

  /// Returns the cells computed since the last call.
  func takeResults() -> [(target: Target, state: CellState)] {
    return self.lock.withLock {
      let results = self.results
      self.results = []
      return results
    }
  }

  /// Returns the tables loaded since the last call.
  func takeTables() -> [(table: EngineTable, state: TableState)] {
    return self.lock.withLock {
      let results = self.tableResults
      self.tableResults = []
      return results
    }
  }

  func run(_ job: EvaluationJob) {
    defer {
      self.interruptedTable = self.loader.takeInterrupted()
      if self.interruptedTable != nil {
        self.interrupted = nil
      }
    }
    for table in self.tables {
      if !job.isCancelled {
        // This also loads the tables and computes the formulas that the table needs
        self.loader.load(table, runsCode: self.runsCode, job)
      }
      if !table.isPending, let state = table.takeChange(previous: nil) {
        self.lock.withLock {
          self.tableResults.append((table, state))
        }
      }
    }
    guard self.runsCode else {
      return
    }
    for target in self.targets {
      let (sheet, pos) = (target.sheet, target.position)
      // Computing a formula also computes the pending cells that it reads. Those results are
      // reported even after the job was cancelled.
      if sheet.isPending(pos) {
        guard !job.isCancelled else {
          continue
        }
        sheet.compute(pos, job)
        if job.isCancelled && self.interrupted == nil && sheet.isPending(pos) {
          self.interrupted = target
        }
      }
      if let state = sheet.state(at: pos, previous: nil), !state.isPending {
        self.lock.withLock {
          self.results.append((target, state))
        }
      }
    }
  }
}
