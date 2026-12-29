//
//  FormulaText.swift
//  LispSheets
//

import Foundation
import LispKit
@preconcurrency import LispKitCS

///
/// The text of a formula that the user is typing, which can be incomplete: where its references
/// are, and where another one fits. All offsets and ranges are in UTF-16 code units, like those of
/// text fields.
///
nonisolated struct FormulaText {

  /// A reference to cells
  nonisolated struct Reference: Hashable, Sendable {
    let range: NSRange
    /// The name of another sheet; nil for the sheet of the formula
    let sheet: String?
    let area: StyleArea
    /// The number of the color. References to the same cells have the same one.
    let color: Int
    /// The part of `range` without the name of the sheet
    fileprivate let ownRange: NSRange
    fileprivate let reference: CSReference
  }

  private enum Kind {
    /// A name, a number, or another complete operand
    case operand
    /// After an operator or a separator, an operand follows
    case separator
    case open(closing: String)
    case close(closing: String)
    /// Nothing can be inserted after this, e.g. the dot before a member
    case prefix
    /// A string or a symbol without its end
    case unfinished
  }

  private struct Token {
    let kind: Kind
    let range: NSRange

    var isOperand: Bool {
      switch self.kind {
        case .operand, .unfinished, .prefix, .open:
          return true
        case .separator, .close:
          return false
      }
    }
  }

  let text: String
  let syntax: CSSyntax

  /// The length of `=` or `@=`
  private let start: Int
  private var tokens: [Token] = []
  private(set) var references: [Reference] = []

  /// Returns nil if the text is no formula. `sheet` is the name of the sheet of the formula.
  init?(_ text: String, sheet: String) {
    if text.hasPrefix("@=") {
      (self.syntax, self.start) = (.lispkit, 2)
    } else if text.hasPrefix("=") {
      (self.syntax, self.start) = (.cs, 1)
    } else {
      return nil
    }
    self.text = text
    switch self.syntax {
      case .cs:
        self.scanCS(sheet)
      case .lispkit:
        self.scanLispKit(sheet)
    }
  }

  private mutating func add(_ reference: CSReference,
                            _ range: NSRange,
                            own ownRange: NSRange,
                            sheet: String?,
                            _ ownSheet: String) {
    guard !reference.isInvalid else {
      return
    }
    func indices(_ path: KeyPath<CSReference.Coordinate, Int?>) -> ClosedRange<Int>? {
      guard let first = reference.from[keyPath: path] else {
        return nil
      }
      let last = reference.to?[keyPath: path] ?? first
      return min(first, last)...max(first, last)
    }
    let sheet = sheet == ownSheet ? nil : sheet
    let area = StyleArea(columns: indices(\.column), rows: indices(\.row))
    let known = self.references.first { $0.sheet == sheet && $0.area == area }
    let color = known?.color ?? (self.references.map(\.color).max() ?? -1) + 1
    self.references.append(Reference(range: range, sheet: sheet, area: area, color: color,
                                     ownRange: ownRange, reference: reference))
  }

  // MARK: - CS syntax

  /// Keywords after which a name is defined, or that are values
  private static let keywordsWithoutOperand: Set<String> =
    ["let", "for", "import", "catch", "record", "datatype", "extends", "true", "false", "self"]

  private mutating func scanCS(_ sheet: String) {
    let source = String(self.text.dropFirst(self.start))
    // The interpreter may be busy, so its symbols are not used
    let scanned = CSScanner(source: source, symbols: SymbolTable(), referencesEnabled: true,
                            diagnostics: CSDiagnostics()).scan()
    let map = CSSourceMap(source)
    let ranges = scanned.map { token in
      let first = map.utf16Offset(ofScalar: map.scalarIndex(of: token.pos))
      let last = map.utf16Offset(ofScalar: map.scalarIndex(of: token.end))
      return NSRange(location: self.start + first, length: max(0, last - first))
    }
    for (index, token) in scanned.enumerated() {
      let range = ranges[index]
      switch token.kind {
        case .eof:
          continue
        case .error:
          self.tokens.append(Token(kind: .unfinished, range: range))
        case .keyword:
          let isOperand = FormulaText.keywordsWithoutOperand.contains(token.text)
          self.tokens.append(Token(kind: isOperand ? .operand : .separator, range: range))
        case .punct:
          self.tokens.append(Token(kind: FormulaText.kind(ofPunctuation: token.text), range: range))
        default:
          self.tokens.append(Token(kind: .operand, range: range))
      }
      guard token.kind == .reference, let reference = token.reference else {
        continue
      }
      if index > 0, scanned[index - 1].isPunct("'"), !token.spaceBefore {
        // A symbol
        continue
      }
      guard index > 0, scanned[index - 1].isPunct(".") else {
        self.add(reference, range, own: range, sheet: nil, sheet)
        continue
      }
      // `x.Data.A1` is something else
      if index > 1, !(index > 2 && scanned[index - 3].isPunct(".")),
         scanned[index - 2].isKeyword("self") || scanned[index - 2].kind == .ident {
        let name = scanned[index - 2].isKeyword("self") ? nil : scanned[index - 2].text
        self.add(reference, NSUnionRange(ranges[index - 2], range), own: range, sheet: name, sheet)
      }
    }
  }

  private static func kind(ofPunctuation text: String) -> Kind {
    switch text {
      case ")", "]", "}":
        return .close(closing: text)
      case ".", "'", "...":
        return .prefix
      default:
        if text.hasSuffix("(") {
          return .open(closing: ")")
        } else if text.hasSuffix("[") {
          return .open(closing: "]")
        } else if text.hasSuffix("{") {
          return .open(closing: "}")
        }
        return .separator
    }
  }

  // MARK: - LispKit syntax

  private mutating func scanLispKit(_ sheet: String) {
    let units = Array(self.text.utf16)
    let string = self.text as NSString
    func unit(_ char: Character) -> UInt16 {
      return char.utf16.first!
    }
    let delimiters = Set("()[]\";'`,| \t\n\r".utf16)
    var index = self.start
    var quotedDepth = 0
    var isQuoted = false

    /// Skips to the end of a string or a symbol within bars. Returns false if there is none.
    func skip(to end: UInt16) -> Bool {
      while index < units.count {
        if units[index] == unit("\\") {
          index += 1
        } else if units[index] == end {
          index += 1
          return true
        }
        index += 1
      }
      index = units.count
      return false
    }

    while index < units.count {
      let first = index
      index += 1
      func range() -> NSRange {
        return NSRange(location: first, length: index - first)
      }
      var name: String? = nil
      switch units[first] {
        case unit(" "), unit("\t"), unit("\n"), unit("\r"):
          continue
        case unit(";"):
          while index < units.count, units[index] != unit("\n"), units[index] != unit("\r") {
            index += 1
          }
          // Nothing can be inserted at the end of a comment
          self.tokens.append(Token(kind: .unfinished, range: range()))
          continue
        case unit("'"), unit("`"), unit(","):
          isQuoted = units[first] != unit(",")
          self.tokens.append(Token(kind: .prefix, range: range()))
          continue
        case unit("("), unit("["):
          if isQuoted || quotedDepth > 0 {
            quotedDepth += 1
          }
          isQuoted = false
          let closing = units[first] == unit("(") ? ")" : "]"
          self.tokens.append(Token(kind: .open(closing: closing), range: range()))
          continue
        case unit(")"), unit("]"):
          quotedDepth = max(0, quotedDepth - 1)
          let closing = units[first] == unit(")") ? ")" : "]"
          self.tokens.append(Token(kind: .close(closing: closing), range: range()))
          continue
        case unit("\""):
          let isFinished = skip(to: unit("\""))
          self.tokens.append(Token(kind: isFinished ? .operand : .unfinished, range: range()))
        case unit("|"):
          let isFinished = skip(to: unit("|"))
          self.tokens.append(Token(kind: isFinished ? .operand : .unfinished, range: range()))
          if isFinished {
            name = string.substring(with: NSRange(location: first + 1, length: index - first - 2))
          }
        default:
          if units[first] == unit("#"), index < units.count, units[index] == unit("\\") {
            // A character, which can be a delimiter
            index = min(index + 2, units.count)
          }
          while index < units.count, !delimiters.contains(units[index]) {
            index += 1
          }
          self.tokens.append(Token(kind: .operand, range: range()))
          name = string.substring(with: range())
      }
      if let name, !isQuoted && quotedDepth == 0 {
        let isBarred = units[first] == unit("|")
        let dot = name.lastIndex(of: ".")
        let own = dot.map { String(name[name.index(after: $0)...]) } ?? name
        if let reference = CSReferenceName.parse(own) {
          let length = own.utf16.count
          let prefix = dot.map { String(name[..<$0]) }
          self.add(reference, range(), own: NSRange(location: index - length - (isBarred ? 1 : 0),
                                                    length: length),
                   sheet: prefix == "self" ? nil : prefix, sheet)
        }
      }
      isQuoted = false
    }
  }

  // MARK: - Inserting

  /// Where a reference is inserted
  nonisolated struct Insertion: Equatable, Sendable {
    /// What is replaced by `prefix` and the reference
    let range: NSRange
    let prefix: String
  }

  private static let operators = CharacterSet(charactersIn: "+-*/&<>=!")

  /// Is this an operator of CS that needs spaces around it?
  static func needsSpaces(_ text: String) -> Bool {
    return !text.isEmpty && text.unicodeScalars.allSatisfy(self.operators.contains)
  }

  /// Returns how a reference is inserted at `offset`, or nil if none fits there. In CS, operators
  /// need spaces around them. They are added if they are missing: `A1*` is a name.
  func insertion(at offset: Int) -> Insertion? {
    guard offset >= self.start && offset <= self.text.utf16.count else {
      return nil
    }
    let here = Insertion(range: NSRange(location: offset, length: 0), prefix: "")
    if self.syntax == .cs, let insertion = self.insertionAfterOperator(at: offset) {
      return insertion
    }
    guard !self.tokens.contains(where: { $0.range.lowerBound < offset &&
            offset < $0.range.upperBound }) else {
      return nil
    }
    let previous = self.tokens.last { $0.range.upperBound <= offset }
    let next = self.tokens.first { $0.range.lowerBound >= offset }
    switch self.syntax {
      case .cs:
        if next?.isOperand ?? false {
          return nil
        }
        switch previous?.kind {
          case .separator:
            // A keyword needs a space
            let last = (self.text as NSString).substring(to: offset).last
            return last?.isLetter ?? false ? Insertion(range: here.range, prefix: " ") : here
          case .open, nil:
            return here
          case .operand, .close, .prefix, .unfinished:
            return nil
        }
      case .lispkit:
        if let next, next.range.lowerBound == offset, next.isOperand {
          return nil
        }
        switch previous?.kind {
          case .open:
            return here
          case nil:
            // A formula is a single expression
            return next == nil ? here : nil
          case .prefix, .unfinished:
            return nil
          case .operand, .close, .separator:
            return previous.map { $0.range.upperBound < offset } ?? false &&
              !self.openBrackets(before: offset).isEmpty ? here : nil
        }
    }
  }

  /// Handles a binary operator of CS directly before `offset`, without a space before or after it.
  private func insertionAfterOperator(at offset: Int) -> Insertion? {
    let string = self.text as NSString
    var first = offset
    while first > self.start,
          FormulaText.needsSpaces(string.substring(with: NSRange(location: first - 1, length: 1))) {
      first -= 1
    }
    guard first < offset, first > self.start,
          !(self.tokens.first { $0.range.lowerBound >= offset }?.isOperand ?? false) else {
      return nil
    }
    // Strings and names in quotes can contain operators
    let containing = self.tokens.first {
      $0.range.lowerBound < offset && offset <= $0.range.upperBound
    }
    if let containing, containing.range.lowerBound < first,
       string.substring(with: containing.range).contains(where: { "\"`".contains($0) }) {
      return nil
    }
    let sign = string.substring(with: NSRange(location: first, length: offset - first))
    let before = string.substring(to: first)
    if before.last?.isWhitespace ?? false {
      // Otherwise, it is a sign, e.g. in `f(1, -A1)`
      let previous = self.tokens.last { $0.range.upperBound <= first }
      switch previous?.kind {
        case .operand, .close:
          return Insertion(range: NSRange(location: offset, length: 0), prefix: " ")
        case .separator, .open, .prefix, .unfinished, nil:
          return nil
      }
    }
    // The operand before the operator
    let word = String(before.reversed().prefix { $0.isLetter || $0.isNumber || "$.:".contains($0) }
      .reversed())
    let name = word.split(separator: ".").last.map { String($0) } ?? ""
    let isOperand = before.hasSuffix(")") || before.hasSuffix("]") ||
      CSReferenceName.parse(name) != nil || Double(word) != nil
    return isOperand && CSReferenceName.parse(name + sign) == nil ?
      Insertion(range: NSRange(location: first, length: offset - first),
                prefix: " " + sign + " ") : nil
  }

  /// The closing brackets that are missing at `offset`, from the inside to the outside
  private func openBrackets(before offset: Int) -> [String] {
    var open: [String] = []
    for token in self.tokens where token.range.upperBound <= offset {
      switch token.kind {
        case .open(let closing):
          open.append(closing)
        case .close(let closing):
          if open.last == closing {
            open.removeLast()
          }
        case .operand, .separator, .prefix, .unfinished:
          break
      }
    }
    return open.reversed()
  }

  /// The text with the closing brackets that are missing at its end
  var closed: String {
    if case .unfinished = self.tokens.last?.kind {
      return self.text
    }
    return self.text + self.openBrackets(before: self.text.utf16.count).joined()
  }

  /// The reference that the cursor touches
  func reference(at offset: Int) -> Reference? {
    return self.references.first {
      $0.range.lowerBound <= offset && offset <= $0.range.upperBound
    }
  }

  /// Returns what refers to the selected cells, or nil for the whole sheet. `sheet` is the name of
  /// another sheet.
  static func name(of selection: GridSelection, sheet: String?, syntax: CSSyntax) -> String? {
    guard selection.kind != .sheet else {
      return nil
    }
    let name = selection.isSingleCell ? selection.active.description :
      CSReferenceName.range(column1: selection.columns?.lowerBound,
                            row1: selection.rows?.lowerBound,
                            column2: selection.columns?.upperBound,
                            row2: selection.rows?.upperBound)
    guard let sheet else {
      return name
    }
    return syntax == .cs ? CodeName.identifier(sheet) + "." + name :
      CodeName.symbol(sheet + "." + name)
  }

  /// Returns the next form of the reference at `offset`, and where it is: `A1`, `$A$1`, `A$1` and
  /// `$A1` follow each other.
  func togglingDollars(at offset: Int) -> (range: NSRange, name: String)? {
    guard let found = self.reference(at: offset) else {
      return nil
    }
    var reference = found.reference
    let from = reference.from
    let isColumnFixed = from.column != nil && !from.columnAbsolute
    let isRowFixed = from.row != nil && (from.column == nil ? !from.rowAbsolute :
                                           from.columnAbsolute == from.rowAbsolute)
    reference.from.columnAbsolute = isColumnFixed
    reference.from.rowAbsolute = isRowFixed
    reference.to?.columnAbsolute = isColumnFixed
    reference.to?.rowAbsolute = isRowFixed
    return (found.ownRange, CSReferenceName.text(of: reference))
  }
}
