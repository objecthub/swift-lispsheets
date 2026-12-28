//
//  SchemeEngine.swift
//  LispSheets
//

import Foundation
import LispKit
import LispKitCS

///
/// Collects the console output of LispKit, e.g. of `display`. Programs print on the thread
/// that evaluates them, or on threads they started. The output can be read at any time.
///
nonisolated final class Console: ContextDelegate, @unchecked Sendable {

  /// The number of UTF-8 bytes from which on old output is dropped, so that a program that
  /// prints in an endless loop does not use up the memory
  static let limit = 200_000

  private let lock = NSLock()
  private var text = ""

  /// What was printed since the last call of `takeUnread`
  private var unread = ""

  /// Did the last output end with a line break?
  private var endsLine = true

  /// Does the next output start a new line in `unread`?
  private var startsLine = false

  /// What was printed
  var output: String {
    return self.lock.withLock { self.text }
  }

  func print(_ str: String) {
    self.lock.withLock {
      Console.append(str, to: &self.text)
      if self.startsLine && !str.isEmpty {
        self.startsLine = false
        if !self.endsLine {
          Console.append("\n", to: &self.unread)
        }
      }
      Console.append(str, to: &self.unread)
      self.endsLine = str.isEmpty ? self.endsLine : str.hasSuffix("\n")
    }
  }

  private static func append(_ str: String, to text: inout String) {
    text += str
    if text.utf8.count > 2 * Console.limit {
      text = "…" + String(decoding: text.utf8.suffix(Console.limit), as: UTF8.self)
    }
  }

  /// Has to be called before a program starts, so that `takeUnread` returns its output in lines of
  /// its own.
  func startLine() {
    self.lock.withLock { self.startsLine = true }
  }

  /// Returns what was printed since the last call.
  func takeUnread() -> String {
    return self.lock.withLock {
      defer {
        self.unread = ""
      }
      return self.unread
    }
  }

  func read() -> String? {
    return nil
  }
}

///
/// The Scheme interpreter behind a workbook: a LispKit context and the environment of the
/// workbook. Every sheet has an environment of its own (see `makeEnvironment`).
///
/// An engine is not bound to a thread, but it must be used by one thread at a time.
/// `WorkbookModel` sees to that: it evaluates in the background and leaves the engine alone
/// meanwhile.
///
nonisolated final class SchemeEngine: @unchecked Sendable {

  /// The outcome of evaluating a program
  nonisolated struct Evaluation: Hashable, Sendable {
    /// The value of the last expression in the syntax of the program, or `nil` if there is none
    var value: String? = nil
    /// The error that ended the evaluation, if any
    var error: String? = nil
  }

  /// LispKit does not retain it
  let console: Console

  /// The LispKit context. `cs` refers to it without retaining it.
  let context: LispKitContext

  let cs: CSContext

  /// The environment of the programs of the workbook
  let env: Env

  init(console: Console = Console()) throws {
    self.console = console
    self.context = LispKitContext(delegate: console,
                                  commandLineArguments: [],
                                  includeDocumentPath: nil)
    try self.context.bootstrap()
    self.cs = try CSContext.shared(in: self.context)
    try FormulaLibrary.register(in: self.context)
    try WorkbookProcedures.register(in: self.context)
    self.env = try SchemeEngine.makeEnvironment(self.cs)
  }

  /// The library through which code changes the workbook. It has to know the workbook.
  var procedures: WorkbookProcedures? {
    return try? self.context.libraries.lookup(WorkbookProcedures.self)
  }

  /// Creates an environment with the libraries that all code can use.
  func makeEnvironment() throws -> Env {
    return try SchemeEngine.makeEnvironment(self.cs)
  }

  private static func makeEnvironment(_ cs: CSContext) throws -> Env {
    // The formula library is imported last, since it extends `min` and `max` of
    // `(lispkit base)`
    return try cs.makeEnvironment(importing: CSContext.defaultLibraries +
                                    [WorkbookProcedures.libraryName, FormulaLibrary.name])
  }

  /// The options for code of a workbook. All code can refer to cells, e.g. with `Data.A1`.
  static func options(_ syntax: CSSyntax) -> CSOptions {
    return CSOptions(syntax: syntax, referencesEnabled: true)
  }

  /// Evaluates a program in `env`, or in the environment of the workbook. References without
  /// a sheet and `self` refer to `sheet`.
  func evaluate(_ source: String,
                syntax: CSSyntax = .lispkit,
                in env: Env? = nil,
                sheet: CSSheet? = nil) -> Evaluation {
    self.cs.defaultSheet = sheet
    defer {
      self.cs.defaultSheet = nil
    }
    do {
      let result = try self.cs.eval(program: source,
                                    options: SchemeEngine.options(syntax),
                                    in: env ?? self.env)
      return Evaluation(value: result == .void ? nil : self.cs.write(result, syntax: syntax))
    } catch let error as RuntimeError {
      return Evaluation(error: self.cs.printableDescription(of: error))
    } catch {
      return Evaluation(error: error.localizedDescription)
    }
  }
}
