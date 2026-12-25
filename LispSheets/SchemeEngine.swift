//
//  SchemeEngine.swift
//  LispSheets
//

import Foundation
import LispKit
import LispKitCS

///
/// The Scheme interpreter behind a workbook: a LispKit context, the environment in which
/// formulas and scripts are evaluated, and a workbook of sheets.
///
/// An engine is not bound to a thread, but it must be used by one thread at a time.
/// `WorkbookModel` sees to that: it evaluates in the background and leaves the engine alone
/// meanwhile. Only `output` may be read at any time.
///
nonisolated final class SchemeEngine: @unchecked Sendable {

  /// Collects the console output of LispKit, e.g. of `display`. Programs print on the thread
  /// that evaluates them, or on threads they started.
  nonisolated private final class ConsoleDelegate: ContextDelegate, @unchecked Sendable {

    /// The number of UTF-8 bytes from which on old output is dropped, so that a program that
    /// prints in an endless loop does not use up the memory
    static let limit = 200_000

    private let lock = NSLock()
    private var text = ""

    var output: String {
      return self.lock.withLock { self.text }
    }

    func clear() {
      self.lock.withLock { self.text = "" }
    }

    func print(_ str: String) {
      self.lock.withLock {
        self.text += str
        if self.text.utf8.count > 2 * ConsoleDelegate.limit {
          self.text = "…" + String(decoding: self.text.utf8.suffix(ConsoleDelegate.limit),
                                   as: UTF8.self)
        }
      }
    }

    func read() -> String? {
      return nil
    }
  }

  /// The outcome of evaluating a program
  nonisolated struct Evaluation: Sendable {
    /// What the program printed
    let output: String
    /// The value of the last expression in Scheme syntax, or `nil` if there is none
    let value: String?
    /// The error that ended the evaluation, if any
    let error: String?
  }

  private let delegate: ConsoleDelegate

  /// The LispKit context. `cs` refers to it without retaining it.
  let context: LispKitContext

  let cs: CSContext
  let env: Env
  let workbook: CSWorkbook

  init() throws {
    self.delegate = ConsoleDelegate()
    self.context = LispKitContext(delegate: self.delegate,
                                  commandLineArguments: [],
                                  includeDocumentPath: nil)
    try self.context.bootstrap()
    self.cs = try CSContext.shared(in: self.context)
    // Imported last, since the library extends `min` and `max` of `(lispkit base)`
    try FormulaLibrary.register(in: self.context)
    self.env = try self.cs.makeEnvironment(importing: CSContext.defaultLibraries +
                                                      [FormulaLibrary.name])
    self.workbook = try CSWorkbook(cs: self.cs, env: self.env)
  }

  /// What was printed since the last call of `evaluate` started
  var output: String {
    return self.delegate.output
  }

  /// Evaluates a Scheme program in the environment of the workbook.
  func evaluate(_ source: String) -> Evaluation {
    self.delegate.clear()
    do {
      let result = try self.cs.eval(program: source,
                                    options: CSOptions(syntax: .lispkit),
                                    in: self.env)
      let value = result == .void ? nil : self.cs.write(result, syntax: .lispkit)
      return Evaluation(output: self.delegate.output, value: value, error: nil)
    } catch let error as RuntimeError {
      return Evaluation(output: self.delegate.output,
                        value: nil,
                        error: self.cs.printableDescription(of: error))
    } catch {
      return Evaluation(output: self.delegate.output,
                        value: nil,
                        error: error.localizedDescription)
    }
  }
}
