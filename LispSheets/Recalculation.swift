//
//  Recalculation.swift
//  LispSheets
//

import Foundation

///
/// Computes pending formulas one after the other. `run` is the work of an `EvaluationJob`;
/// meanwhile, the main thread collects the results with `takeResults`.
///
nonisolated final class Recalculation: @unchecked Sendable {

  /// A formula cell to compute
  nonisolated struct Target {
    let sheet: EngineSheet
    let position: CellPosition
  }

  private let targets: [Target]
  private let lock = NSLock()
  private var results: [(target: Target, state: CellState)] = []

  /// The formula that was being computed when the job was cancelled; read it only after the
  /// job has ended
  private(set) var interrupted: Target? = nil

  init(targets: [Target]) {
    self.targets = targets
  }

  /// Returns the cells computed since the last call.
  func takeResults() -> [(target: Target, state: CellState)] {
    return self.lock.withLock {
      let results = self.results
      self.results = []
      return results
    }
  }

  func run(_ job: EvaluationJob) {
    for target in self.targets {
      let (sheet, pos) = (target.sheet, target.position)
      // Computing a formula also computes the pending cells that it reads. Those results are
      // reported even after the job was cancelled.
      if sheet.isPending(pos) {
        guard !job.isCancelled else {
          continue
        }
        sheet.compute(pos)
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
