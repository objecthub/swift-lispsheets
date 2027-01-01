//
//  NameChange.swift
//  LispSheets
//

import Foundation
import LispKit
import LispKitCS

///
/// A new name of a sheet, a table, a column of a table or a view. Formulas follow, but the text of
/// programs stays as it is.
///
nonisolated struct NameChange: Hashable, Sendable {

  nonisolated enum Kind: Hashable, Sendable {
    case sheet
    /// A table of the sheet with this name
    case table(sheet: String)
    /// A column of a table of the sheet with this name
    case column(sheet: String, table: String)
    /// A view of the sheet with this name
    case view(sheet: String)
  }

  let kind: Kind
  let old: String
  let new: String

  /// The name of the sheet to which the table, column or view belongs
  var sheet: String? {
    switch self.kind {
      case .sheet:
        return nil
      case .table(let sheet), .column(let sheet, _), .view(let sheet):
        return sheet
    }
  }

  /// Returns the source of a formula with the new name. `isOwnSheet` tells that the formula belongs
  /// to the sheet of the table, so that `self` is this sheet.
  ///
  /// For a sheet, this replaces each use of the name as a variable, e.g. in `Data.A1`,
  /// `Data.Sales` or `f(Data)`, and for a table each use after the name of its sheet. A formula
  /// that has a local variable of this name still works, since the variable gets the new name, too.
  /// The name of a column is replaced after the names of its sheet and its table.
  /// For a view, see `ViewReference`.
  func source(from source: String, syntax: CSSyntax, isOwnSheet: Bool) -> String {
    if case .view(let sheet) = self.kind {
      return ViewReference.renaming(self.old, ofSheet: sheet, to: self.new, in: source, syntax,
                                    isOwnSheet: isOwnSheet)
    }
    // Most formulas do not contain the name. In quotes, these characters have a backslash.
    guard source.contains(self.old) || self.old.contains(where: { "`|\\".contains($0) }) else {
      return source
    }
    let scalars = Array(source.unicodeScalars)
    let replacements = syntax == .cs ? self.replacements(cs: source, isOwnSheet) :
      self.replacements(lispkit: scalars, isOwnSheet)
    guard !replacements.isEmpty else {
      return source
    }
    var result = String.UnicodeScalarView()
    var offset = 0
    for (range, text) in replacements {
      result.append(contentsOf: scalars[offset..<range.lowerBound])
      result.append(contentsOf: text.unicodeScalars)
      offset = range.upperBound
    }
    result.append(contentsOf: scalars[offset...])
    return String(result)
  }

  private typealias Replacement = (range: Range<Int>, text: String)

  // MARK: - CS syntax

  private func replacements(cs source: String, _ isOwnSheet: Bool) -> [Replacement] {
    // The interpreter may be busy, so its symbols are not used
    let tokens = CSScanner(source: source, symbols: SymbolTable(), referencesEnabled: true,
                           diagnostics: CSDiagnostics()).scan()
    let map = CSSourceMap(source)
    return tokens.indices.filter { index in
      self.isName(tokens[index]) && self.isUse(index, of: tokens, isOwnSheet)
    }.map { index in
      let token = tokens[index]
      return (map.scalarIndex(of: token.pos)..<map.scalarIndex(of: token.end),
              CodeName.identifier(self.new))
    }
  }

  private func isName(_ token: CSToken) -> Bool {
    if case .column = self.kind, token.kind == .reference {
      // In `Data.Sales.Q1`, this is a column
      return token.text == self.old
    }
    return token.isIdent(self.old)
  }

  /// Is the token the name of a table after the one of its sheet?
  private func isTable(_ index: Int,
                       of tokens: [CSToken],
                       inSheet sheet: String,
                       _ isOwnSheet: Bool) -> Bool {
    guard index > 1, tokens[index - 1].isPunct(".") else {
      return false
    }
    // `x.Data.Sales` is something else
    return isOwnSheet && tokens[index - 2].isKeyword("self") ||
      tokens[index - 2].isIdent(sheet) && !(index > 2 && tokens[index - 3].isPunct("."))
  }

  private func isUse(_ index: Int, of tokens: [CSToken], _ isOwnSheet: Bool) -> Bool {
    let isMember = index > 0 && tokens[index - 1].isPunct(".")
    switch self.kind {
      case .sheet:
        // `'Data` is a symbol, and `Data:` a key
        let isSymbol = index > 0 && tokens[index - 1].isPunct("'") && !tokens[index].spaceBefore
        let isKey = index + 1 < tokens.count && tokens[index + 1].isPunct(":")
        return !isMember && !isSymbol && !isKey
      case .table(let sheet):
        return self.isTable(index, of: tokens, inSheet: sheet, isOwnSheet)
      case .column(let sheet, let table):
        return isMember && index > 1 && tokens[index - 2].isIdent(table) &&
          self.isTable(index - 2, of: tokens, inSheet: sheet, isOwnSheet)
      case .view:
        return false
    }
  }

  // MARK: - LispKit syntax

  /// The characters that end a symbol
  private static let delimiters = Set("()[]\";'`,|".unicodeScalars)

  private static func isDelimiter(_ scalar: Unicode.Scalar) -> Bool {
    return scalar.properties.isWhitespace || self.delimiters.contains(scalar)
  }

  private func replacements(lispkit scalars: [Unicode.Scalar],
                            _ isOwnSheet: Bool) -> [Replacement] {
    var result: [Replacement] = []
    var index = 0
    // The number of open brackets of quoted data
    var quotedDepth = 0
    var isQuoted = false
    // The last symbol that is not quoted
    var last = ""
    // The quoted symbol after it
    var lastData: String? = nil

    /// Returns the text up to the next `end`, and continues after it.
    func skip(to end: Unicode.Scalar) -> String {
      var text = String.UnicodeScalarView()
      while index < scalars.count, scalars[index] != end {
        if scalars[index] == "\\" && index + 1 < scalars.count {
          index += 1
        }
        text.append(scalars[index])
        index += 1
      }
      index = min(index + 1, scalars.count)
      return String(text)
    }

    while index < scalars.count {
      let start = index
      let scalar = scalars[index]
      index += 1
      switch scalar {
        case "'":
          isQuoted = true
        case "(", "[":
          if isQuoted || quotedDepth > 0 {
            quotedDepth += 1
          }
          isQuoted = false
        case ")", "]":
          quotedDepth = max(0, quotedDepth - 1)
        case "\"":
          _ = skip(to: "\"")
          isQuoted = false
        case ";":
          while index < scalars.count, scalars[index] != "\n", scalars[index] != "\r" {
            index += 1
          }
        case "#" where index < scalars.count && scalars[index] == "|":
          self.skipComment(scalars, &index)
        case "#" where index < scalars.count && scalars[index] == "\\":
          // A character, e.g. `#\(` or `#\space`
          index = min(index + 2, scalars.count)
          while index < scalars.count, !NameChange.isDelimiter(scalars[index]) {
            index += 1
          }
          isQuoted = false
        case _ where scalar != "|" && NameChange.isDelimiter(scalar):
          break
        default:
          let isBarred = scalar == "|"
          let name: String
          if isBarred {
            name = skip(to: "|")
          } else {
            while index < scalars.count, !NameChange.isDelimiter(scalars[index]) {
              index += 1
            }
            name = String(String.UnicodeScalarView(scalars[start..<index]))
          }
          let isData = isQuoted || quotedDepth > 0
          isQuoted = false
          // Without bars, this is a number
          guard isBarred || !("0"..."9" ~= scalar) else {
            continue
          }
          if let new = self.symbol(for: name, isData: isData, after: last, lastData,
                                   isOwnSheet) {
            result.append((start..<index, isBarred || !CodeName.isPlainSymbol(new) ?
              CodeName.barred(new) : new))
          }
          if isData {
            lastData = name
          } else {
            last = name
            lastData = nil
          }
      }
    }
    return result
  }

  private func skipComment(_ scalars: [Unicode.Scalar], _ index: inout Int) {
    var depth = 1
    index += 1
    while index < scalars.count && depth > 0 {
      if index + 1 < scalars.count && scalars[index] == "|" && scalars[index + 1] == "#" {
        depth -= 1
        index += 2
      } else if index + 1 < scalars.count && scalars[index] == "#" && scalars[index + 1] == "|" {
        depth += 1
        index += 2
      } else {
        index += 1
      }
    }
  }

  /// Returns the new name of a symbol, or nil if it stays the same. `last` is the last symbol before
  /// it that is not quoted, and `lastData` a quoted one between them.
  private func symbol(for name: String,
                      isData: Bool,
                      after last: String,
                      _ lastData: String?,
                      _ isOwnSheet: Bool) -> String? {
    // In `Q1.2.A1`, the sheet is `Q1.2`
    let dot = name.lastIndex(of: ".")
    let sheet = dot.map { String(name[..<$0]) }
    let member = dot.map { String(name[name.index(after: $0)...]) }
    switch self.kind {
      case .sheet:
        if isData {
          return nil
        } else if name == self.old {
          return self.new
        }
        return sheet == self.old ? self.new + "." + (member ?? "") : nil
      case .table(let own):
        if isData {
          // (member-ref Data 'Sales)
          let isTable = last == own || isOwnSheet && last == "current-sheet"
          return isTable && name == self.old ? self.new : nil
        } else if member == self.old, let sheet, sheet == own || isOwnSheet && sheet == "self" {
          return sheet + "." + self.new
        }
        return nil
      case .column(let own, let table):
        let tables = [own + "." + table] + (isOwnSheet ? ["self." + table] : [])
        if isData {
          // (member-ref (member-ref Data 'Sales) 'amount), or (member-ref Data.Sales 'amount)
          let isSheet = last == own || isOwnSheet && last == "current-sheet"
          let isColumn = isSheet && lastData == table || lastData == nil && tables.contains(last)
          return isColumn && name == self.old ? self.new : nil
        }
        return tables.first { name == $0 + "." + self.old }.map { $0 + "." + self.new }
      case .view:
        return nil
    }
  }

  // MARK: - Programs

  /// Does code contain the old name as a whole word? This does not tell what the word means there.
  /// Names of views are always in quotes. Names of columns are often common words, so the code has to
  /// contain the name of the table, too.
  func isMentioned(in source: String?) -> Bool {
    guard let source else {
      return false
    }
    if case .view = self.kind {
      return source.contains(ViewReference.quoted(self.old))
    }
    if case .column(_, let table) = self.kind, !NameChange.contains(table, in: source) {
      return false
    }
    return NameChange.contains(self.old, in: source)
  }

  /// Does the table invariant of a table contain the old name? It receives the table, so it can use
  /// the columns without the name of the table, e.g. in `unique-column-values(table, "Q1")`.
  func isMentioned(inInvariantOf table: TableDefinition, ofSheet sheet: String) -> Bool {
    let source = table.tableInvariant?.predicate
    if case .column(let own, let name) = self.kind, own == sheet, name == table.name, let source {
      return NameChange.contains(self.old, in: source)
    }
    return self.isMentioned(in: source)
  }

  private static func contains(_ word: String, in source: String) -> Bool {
    func isPart(_ char: Character?) -> Bool {
      return char.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" } ?? false
    }
    return source.ranges(of: word).contains { range in
      !isPart(source[..<range.lowerBound].last) && !isPart(source[range.upperBound...].first)
    }
  }
}

///
/// Names of sheets and tables in code
///
nonisolated enum CodeName {

  /// Can a name be written without quotes in both syntaxes? For some unusual names, this is false
  /// although they need none.
  static func isPlain(_ name: String) -> Bool {
    guard let first = name.unicodeScalars.first, !("0"..."9" ~= first) else {
      return false
    }
    return name.unicodeScalars.allSatisfy {
      $0.isASCII && $0.properties.isAlphabetic || "0"..."9" ~= $0 || $0 == "_"
    }
  }

  /// The name in CS syntax. Names that could mean something else are in backquotes.
  static func identifier(_ name: String) -> String {
    if self.isPlain(name) && name != "self" && !CSScanner.keywords.contains(name) &&
        CSReferenceName.parse(name) == nil {
      return name
    }
    return "`" + name.replacing("\\", with: "\\\\").replacing("`", with: "\\`") + "`"
  }

  private static let symbolPunctuation = Set("_.:$*".unicodeScalars)

  /// Can a symbol such as `Data.A1:C3` be written without bars?
  fileprivate static func isPlainSymbol(_ name: String) -> Bool {
    return name.unicodeScalars.first.map { !("0"..."9" ~= $0) } ?? false &&
      name.unicodeScalars.allSatisfy {
        $0.isASCII && $0.properties.isAlphabetic || "0"..."9" ~= $0 ||
          self.symbolPunctuation.contains($0)
      }
  }

  /// The symbol in LispKit syntax. Names that could mean something else are within bars.
  static func symbol(_ name: String) -> String {
    return self.isPlainSymbol(name) ? name : self.barred(name)
  }

  /// The symbol in LispKit syntax, within bars
  fileprivate static func barred(_ name: String) -> String {
    return "|" + name.replacing("\\", with: "\\\\").replacing("|", with: "\\|") + "|"
  }
}

nonisolated extension Workbook {

  /// Changes the name in all formulas and row invariants. The sheet, table, column or view itself
  /// must have its new name already.
  mutating func renameUses(_ change: NameChange) {
    for index in self.sheets.indices {
      let isOwnSheet = change.sheet == self.sheets[index].name
      var sources: [CellPosition: CellContent] = [:]
      for (pos, cell) in self.sheets[index].cells {
        if case .formula(let source, let syntax) = cell.content {
          let new = change.source(from: source, syntax: syntax, isOwnSheet: isOwnSheet)
          if new != source {
            sources[pos] = .formula(new, syntax: syntax)
          }
        }
      }
      for (pos, content) in sources {
        self.sheets[index].setContent(content, at: pos)
      }
      for position in self.sheets[index].views.indices {
        if let invariant = self.sheets[index].views[position].rowInvariant {
          self.sheets[index].views[position].rowInvariant?.predicate = change.source(
            from: invariant.predicate, syntax: invariant.syntax, isOwnSheet: isOwnSheet)
        }
      }
    }
  }

  /// Returns where the old name still appears: in the code of programs and tables, and in quotes in
  /// formulas. `data` returns the data of an asset.
  func uses(after change: NameChange, data: (String) -> Data?) -> [NameUse] {
    // Text with the name of a view often means something else
    let isLeft = { (source: String) -> Bool in
      if case .view = change.kind {
        return ViewReference.isMentioned(change.old, in: source)
      }
      if case .column = change.kind {
        // Also if the table was assigned to a variable, e.g. `s = Data.Sales; s.amount`
        return change.isMentioned(in: source)
      }
      return source.contains("\"\(change.old)\"")
    }
    var uses = self.sheets.flatMap { sheet in
      sheet.cells.filter { _, cell in
        if case .formula(let source, _) = cell.content {
          return isLeft(source)
        }
        return false
      }.keys.sorted().map { NameUse.cell(sheet.id, $0) }
    }
    for sheet in self.sheets {
      for table in sheet.tables where change.isMentioned(in: table.source.code) ||
          change.isMentioned(in: table.invariant?.predicate) ||
          change.isMentioned(inInvariantOf: table, ofSheet: sheet.name) {
        uses.append(.tableCode(sheet.id, table.id))
      }
      for view in sheet.views where view.rowInvariant.map({ isLeft($0.predicate) }) ?? false {
        uses.append(.viewCode(sheet.id, view.id))
      }
    }
    return uses + self.programs(where: { change.isMentioned(in: $0) }, data: data)
      .map { .code($0) }
  }
}
