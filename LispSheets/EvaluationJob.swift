//
//  EvaluationJob.swift
//  LispSheets
//

import Foundation
import LispKit
import LispKitCS

///
/// A piece of work that evaluates code on a thread of its own and can be cancelled. Only one
/// job of an engine may run at a time.
///
/// `Evaluator.abort()` of LispKit has no effect while nothing is being evaluated, so a single
/// call can get lost between two evaluations. Cancelling a job therefore sets a flag, which
/// the work checks before each evaluation, and repeats the abort until the job has ended.
///
nonisolated final class EvaluationJob: @unchecked Sendable {

  /// The interpreter recurses deeply, e.g. for nested expressions; the stacks of dispatch
  /// queues (512 KB) are too small for it
  static let stackSize = 16 * 1024 * 1024

  /// The time between two attempts to abort the evaluation
  static let abortInterval: TimeInterval = 0.02

  private let lock = NSLock()
  private var engine: SchemeEngine?
  private var cancelled = false
  private var ended = false

  /// A job that creates its engine sets it later with `use`.
  init(engine: SchemeEngine? = nil) {
    self.engine = engine
  }

  /// Sets the engine whose evaluations are aborted when the job is cancelled.
  func use(_ engine: SchemeEngine) {
    self.lock.withLock { self.engine = engine }
  }

  /// Was the job cancelled? The work checks this before each evaluation.
  var isCancelled: Bool {
    return self.lock.withLock { self.cancelled }
  }

  /// Runs `work` on a new thread and returns when it has ended. Must be called once.
  func run(_ work: @escaping @Sendable (EvaluationJob) -> Void) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let thread = Thread {
        work(self)
        self.end()
        continuation.resume()
      }
      thread.name = "LispSheets evaluation"
      thread.stackSize = EvaluationJob.stackSize
      thread.qualityOfService = .userInitiated
      thread.start()
    }
  }

  /// Asks the job to end as soon as possible. Returns immediately; `run` returns once the
  /// work has ended, which takes longer if a primitive procedure is busy. Can be called from
  /// any thread, also before the job runs.
  func cancel() {
    let first = self.lock.withLock {
      let first = !self.cancelled && !self.ended
      self.cancelled = true
      return first
    }
    if first {
      self.abort()
    }
  }

  private func abort() {
    let ended = self.lock.withLock {
      // Within the lock, so that no abort can reach the evaluation of a later job
      if !self.ended, let evaluator = self.engine?.context.evaluator, evaluator.isRunning() {
        evaluator.abort()
      }
      return self.ended
    }
    if !ended {
      DispatchQueue.global().asyncAfter(deadline: .now() + EvaluationJob.abortInterval) {
        self.abort()
      }
    }
  }

  private func end() {
    let engine = self.lock.withLock {
      self.ended = true
      return self.engine
    }
    // An abort at the very moment at which an evaluation ends can leave the request behind.
    // The next evaluation would then fail a precondition, so the request is removed.
    if let evaluator = engine?.context.evaluator,
       evaluator.isAbortionRequested(), !evaluator.isRunning() {
      evaluator.machine.clean()
    }
  }
}
