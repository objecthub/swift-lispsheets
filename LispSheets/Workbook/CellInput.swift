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
  ///   `@sym` or `@(1 2 3)`. The symbol `=` is written `@ =` or `@|=|`.
  /// - the text after `'`
  /// - a number, boolean, character or date as in LispKit CS, e.g. `42`, `4/5`, `#xFF`, `#t`,
  ///   `#\a` or `#date[2026-12-25]`; numbers can have a sign
  /// - `true` or `false` in any case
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

  /// Is this the input of a formula? It can be incomplete.
  static func isFormula(_ input: String) -> Bool {
    return input.hasPrefix("=") || input.hasPrefix("@=")
  }

  /// Is this the input of a formula or of a LispKit expression? Unlike other inputs, it can be
  /// incomplete.
  static func isExpression(_ input: String) -> Bool {
    return input.hasPrefix("=") || input.hasPrefix("@")
  }

  /// Replaces typographic quotes in formulas and expressions, which the keyboard of iOS types
  /// by default.
  static func straightened(_ input: String) -> String {
    guard CellContent.isExpression(input) else {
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
      try self.init(copying: CellValue.literal(input) ?? .makeString(input))
    }
  }

  /// Returns the value of an input that consists of a single number, boolean, character or date
  /// of LispKit CS. Nil for all others, which are text; this includes strings in quotes.
  private static func literal(_ input: String) -> Expr? {
    if let number = Int64(input) {
      // The scanner gives the same, but this is faster for large tables
      return .fixnum(number)
    }
    switch input.lowercased() {
      case "true":
        return .true
      case "false":
        return .false
      default:
        break
    }
    guard let first = input.unicodeScalars.first,
          "0"..."9" ~= first || "+-−.#".unicodeScalars.contains(first) else {
      return nil
    }
    let diagnostics = CSDiagnostics()
    let scanner = CSScanner(source: input, symbols: CellValue.symbols, diagnostics: diagnostics)
    // The last token is the end of the input
    var tokens = scanner.scan().dropLast()
    var isNegative = false
    var sign = ""
    if let token = tokens.first, token.isPunct("-") || token.isPunct("+") {
      isNegative = token.isPunct("-")
      sign = token.lexeme
      tokens = tokens.dropFirst()
    }
    // Text with spaces or comments around a literal is still text
    guard let token = tokens.first, tokens.count == 1, !diagnostics.hasErrors,
          sign + token.lexeme == input else {
      return nil
    }
    switch token.kind {
      case .number:
        return isNegative ? CellValue.negated(token.lexeme) : token.value
      case .boolean, .char:
        return sign.isEmpty ? token.value : nil
      case .date:
        return sign.isEmpty ? token.date.flatMap { CellDate($0)?.dateTime }.map { .object($0) } :
          nil
      default:
        return nil
    }
  }

  /// Returns the negation of a number that is written as in LispKit CS.
  private static func negated(_ number: String) -> Expr? {
    // The sign is behind prefixes such as `#x`
    var digits = number[...]
    while digits.hasPrefix("#") {
      digits = digits.dropFirst(2)
    }
    let prefix = number[..<digits.startIndex]
    let magnitude: Substring
    let sign: String
    if digits.hasPrefix("-") {
      (sign, magnitude) = ("+", digits.dropFirst())
    } else {
      (sign, magnitude) = ("-", digits.hasPrefix("+") ? digits.dropFirst() : digits)
    }
    return try? CellValue.parse(String(prefix) + sign + String(magnitude),
                                symbols: CellValue.symbols, name: "A number")
  }

  /// Is this text that would be another value if it were typed without an apostrophe, such as
  /// `4/5` or `true`?
  var looksLikeValue: Bool {
    guard let string = self.string, let first = string.first, !"'=@".contains(first),
          // Longer numbers are improbable, and checking every long text would take time
          string.utf16.count <= CellValue.maxCheckedLength,
          let value = try? CellValue(input: string) else {
      return false
    }
    return value.string == nil
  }

  private static let maxCheckedLength = 100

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
    // Only booleans and dates have a text that is not their literal, but these were returned above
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
