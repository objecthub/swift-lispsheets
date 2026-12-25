//
//  CellInput.swift
//  LispSheets
//

import Foundation
import LispKit
import LispKitCS

///
/// A syntax error in a formula that the user typed
///
nonisolated struct FormulaError: LocalizedError, Equatable {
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
  /// - a formula in LispKit CS after `=`, or in LispKit syntax after `#=`
  /// - the text after `'`
  /// - a number or a boolean (`true`, `false`, in any case)
  /// - a date in ISO 8601 format, e.g. `2026-12-25` or `2026-12-25T08:30:00`
  /// - any other input as text
  ///
  /// Throws a `FormulaError` for syntax errors in formulas.
  init?(input: String) throws {
    if input.isEmpty {
      return nil
    } else if input.hasPrefix("'") {
      self = .text(String(input.dropFirst()))
    } else if input.hasPrefix("=") {
      self = .formula(String(input.dropFirst()), syntax: .cs)
    } else if input.hasPrefix("#=") {
      self = .formula(String(input.dropFirst(2)), syntax: .lispkit)
    } else if let date = CellDate(text: input) {
      self = .date(date)
    } else {
      switch CSGridSheet.value(of: input) {
        case .string(_):
          self = .text(input)
        case let value:
          self = .datum(value.description)
      }
    }
    if case .formula(let source, let syntax) = self {
      try CellContent.check(formula: source, syntax: syntax)
    }
  }

  /// The text that gives this content when it is typed, or nil for a value that cannot be
  /// typed, e.g. an image
  var input: String? {
    switch self {
      case .text(let text):
        return CellContent.isPlainText(text) ? text : "'" + text
      case .datum(let datum):
        let plain = datum == "#t" ? "true" : datum == "#f" ? "false" : datum
        if (try? CellContent(input: plain)) == self {
          return plain
        }
        return "#='" + datum
      case .date(let date):
        return date.text
      case .serialized, .image:
        return nil
      case .formula(let source, let syntax):
        return (syntax == .cs ? "=" : "#=") + source
    }
  }

  /// Replaces typographic quotes in formulas, which the keyboard of iOS types by default.
  static func straightened(_ input: String) -> String {
    guard input.hasPrefix("=") || input.hasPrefix("#=") else {
      return input
    }
    return String(input.map { char in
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

  /// Is `text` read as text if it is typed?
  private static func isPlainText(_ text: String) -> Bool {
    if text.isEmpty || text.hasPrefix("'") || text.hasPrefix("=") || text.hasPrefix("#=") {
      return false
    }
    return (try? CellContent(input: text)) == .text(text)
  }

  /// Throws the first syntax error of a formula.
  private static func check(formula source: String, syntax: CSSyntax) throws {
    // The interpreter may be busy, so its symbols are not used
    let symbols = SymbolTable()
    switch syntax {
      case .cs:
        let parser = CSParser(source: source, symbols: symbols, referencesEnabled: true)
        let (_, diagnostics) = parser.parseFormula()
        if let error = diagnostics.first(where: { $0.isError }) {
          throw FormulaError(message: error.message)
        }
      case .lispkit:
        let count: Int
        do {
          count = try CSLispKitTranslator.parse(source, symbols: symbols,
                                                sourceId: SourceManager.consoleSourceId).count
        } catch let error as RuntimeError {
          throw FormulaError(message: error.message)
        }
        guard count == 1 else {
          throw FormulaError(message: count == 0 ? "The formula is empty."
                                                 : "A formula consists of a single expression.")
        }
    }
  }
}
