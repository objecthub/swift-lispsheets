//
//  CellInput.swift
//  LispSheets
//

import Foundation
import LispKit
import LispKitCS

///
/// An error in what the user typed into a cell
///
nonisolated struct InputError: LocalizedError, Equatable {
  let message: String

  var errorDescription: String? {
    return self.message
  }
}

///
/// Conversion between the content of a cell and the text that the user types. Neither
/// direction needs the interpreter, so cells can be edited while it runs a program.
///
nonisolated extension CellContent {

  /// Returns the content of a cell into which `input` was typed, or nil for an empty cell:
  ///
  /// - a formula in LispKit CS after `=`, or in LispKit syntax after `@=`
  /// - the value of a LispKit expression after `@`, which is read and not evaluated, e.g.
  ///   `@sym`, `@3/7` or `@(1 2 3)`. The symbol `=` is written `@ =` or `@|=|`.
  /// - the text after `'`
  /// - a number or a boolean (`true`, `false`, in any case)
  /// - a date in ISO 8601 format, e.g. `2026-12-25` or `2026-12-25T08:30:00`
  /// - any other input as text
  ///
  /// Throws an `InputError` for syntax errors in formulas and expressions.
  init?(input: String) throws {
    if input.isEmpty {
      return nil
    } else if input.hasPrefix("@=") {
      self = try CellContent.checkedFormula(String(input.dropFirst(2)), syntax: .lispkit)
    } else if input.hasPrefix("=") {
      self = try CellContent.checkedFormula(String(input.dropFirst()), syntax: .cs)
    } else {
      let value = try CellValue(input: input)
      self = .value(value, input: value.input == input ? nil : input)
    }
  }

  /// The text that gives this content when it is typed, or nil for content that cannot be
  /// typed, e.g. a hash table
  var input: String? {
    switch self {
      case .value(let value, let input):
        return input ?? value.input
      case .formula(let source, let syntax):
        return (syntax == .cs ? "=" : "@=") + source
      case .unavailable:
        return nil
    }
  }

  /// Replaces typographic quotes in formulas and expressions, which the keyboard of iOS types
  /// by default.
  static func straightened(_ input: String) -> String {
    guard input.hasPrefix("=") || input.hasPrefix("@") else {
      return input
    }
    return CellContent.withStraightQuotes(input)
  }

  static func withStraightQuotes(_ text: String) -> String {
    return String(text.map { char in
      switch char {
        case "“", "”", "„":
          return "\""
        case "‘", "’", "‚":
          return "'"
        default:
          return char
      }
    })
  }

  /// Returns a formula, or throws its first syntax error.
  private static func checkedFormula(_ source: String, syntax: CSSyntax) throws -> CellContent {
    switch syntax {
      case .cs:
        // The interpreter may be busy, so its symbols are not used
        let parser = CSParser(source: source, symbols: SymbolTable(), referencesEnabled: true)
        let (_, diagnostics) = parser.parseFormula()
        if let error = diagnostics.first(where: { $0.isError }) {
          throw InputError(message: error.message)
        }
      case .lispkit:
        var exprs = [try CellValue.parse(source, symbols: SymbolTable(), name: "A formula")]
        Expr.free(&exprs)
    }
    return .formula(source, syntax: syntax)
  }
}

nonisolated extension CellValue {

  /// Returns the value for `input`, which is not empty and no formula.
  fileprivate init(input: String) throws {
    if input.hasPrefix("'") {
      self.init(String(input.dropFirst()))
    } else if input.hasPrefix("@") {
      var exprs = [try CellValue.parse(String(input.dropFirst()), symbols: CellValue.symbols,
                                       name: "A value")]
      defer {
        Expr.free(&exprs)
      }
      do {
        try self.init(copying: exprs[0])
      } catch let error as ValueError {
        throw InputError(message: error.localizedDescription)
      }
    } else if let date = CellDate(text: input), date.exists, let dateTime = date.dateTime {
      try self.init(copying: .object(dateTime))
    } else {
      try self.init(copying: CSGridSheet.value(of: input))
    }
  }

  /// The standard form of the value: the text that gives it when it is typed. Nil for a value
  /// that cannot be typed, or whose literal is longer than `maxLiteralLength`.
  var input: String? {
    if let date = self.date {
      return date.text
    }
    let string = self.string
    guard string != nil || !self.hasLongLiteral else {
      return nil
    }
    let plain = self.text
    if let first = plain.first, !"'=@".contains(first),
       (try? CellValue(input: plain)) == self {
      return plain
    } else if let string {
      return "'" + string
    }
    // Only booleans have a text that is not their literal, but these were returned above
    let literal = plain
    guard literal.utf16.count <= CellValue.maxLiteralLength else {
      return nil
    }
    let input = (literal.hasPrefix("=") ? "@ " : "@") + literal
    return (try? CellValue(input: input)) == self ? input : nil
  }

  /// Parses a single expression in LispKit syntax.
  fileprivate static func parse(_ source: String,
                                symbols: SymbolTable,
                                name: String) throws -> Expr {
    let exprs: [Expr]
    do {
      exprs = try CSLispKitTranslator.parse(source, symbols: symbols,
                                            sourceId: SourceManager.consoleSourceId)
    } catch let error as RuntimeError {
      throw InputError(message: error.message)
    }
    guard let expr = exprs.first, exprs.count == 1 else {
      throw InputError(message: exprs.isEmpty ? "There is no expression."
                                              : "\(name) consists of a single expression.")
    }
    return expr
  }
}
