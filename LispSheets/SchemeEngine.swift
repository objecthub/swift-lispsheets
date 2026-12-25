//
//  SchemeEngine.swift
//  LispSheets
//

import Foundation
import LispKit
import LispKitCS

///
/// The Scheme interpreter behind a workbook: a LispKit context, the environment in which
/// formulas and scripts are evaluated, and a workbook of sheets. All evaluation happens on
/// the main thread.
///
final class SchemeEngine {

  /// Collects the console output of LispKit, e.g. of `display`.
  private final class ConsoleDelegate: ContextDelegate {
    var output = ""

    func print(_ str: String) {
      self.output += str
    }

    func read() -> String? {
      return nil
    }
  }

  /// The outcome of evaluating a program
  struct Evaluation {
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
    try FunctionLibrary.register(in: self.context)
    self.env = try self.cs.makeEnvironment(importing: CSContext.defaultLibraries +
                                                      [FunctionLibrary.name])
    self.workbook = try CSWorkbook(cs: self.cs, env: self.env)
  }

  /// Evaluates a Scheme program in the environment of the workbook.
  func evaluate(_ source: String) -> Evaluation {
    self.delegate.output = ""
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
