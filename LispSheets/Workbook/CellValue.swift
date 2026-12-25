//
//  CellValue.swift
//  LispSheets
//

import DynamicJSON
import Foundation
import LispKit
import LispKitCS

///
/// A LispKit value in a cell of the document. It is a private copy that never changes and that
/// belongs to no interpreter, so it can be used on any thread. `expr(in:)` returns a new copy
/// for code that wants to work with it.
///
/// A cell can hold the values that LispKit can serialize, with two exceptions: a value that
/// contains itself has no end, and bitsets cannot be created outside of LispKit.
///
nonisolated struct CellValue: Hashable, @unchecked Sendable {

  nonisolated enum ValueError: LocalizedError, Hashable {
    /// Values of this type cannot be stored
    case unsupported(String)
    case tooDeep
    case tooLarge

    var errorDescription: String? {
      switch self {
        case .unsupported(let type):
          return "A cell cannot hold a value of type \(type). Use a formula to compute it."
        case .tooDeep:
          return "A cell cannot hold a value that contains itself or is nested too deeply."
        case .tooLarge:
          return "The value is too large for a cell."
      }
    }
  }

  /// How deeply values can be nested. The elements of a list are on the same level.
  static let maxDepth = 100

  /// The highest number of values in a value
  static let maxCount = 1_000_000

  /// The symbols of all stored values. Every interpreter has symbols of its own.
  nonisolated(unsafe) static let symbols = SymbolTable()

  /// Must not leave this type, since code could change it
  private let expr: Expr

  /// The hash value of LispKit depends on the order of the entries of hash tables, so it is
  /// used only for simple values.
  func hash(into hasher: inout Hasher) {
    switch self.expr {
      case .pair, .array, .vector, .table, .values, .tagged, .object:
        hasher.combine(0)
      default:
        hasher.combine(self.expr)
    }
  }

  /// Copies `expr`. Throws a `ValueError` if a cell cannot hold it.
  init(copying expr: Expr) throws {
    var copier = Copier(symbols: CellValue.symbols)
    self.expr = try copier.copy(expr, depth: 0)
  }

  init(_ string: String) {
    self.expr = .makeString(string)
  }

  init(_ number: Int) {
    self.expr = .makeNumber(number)
  }

  /// Returns a copy with the symbols of `context`.
  func expr(in context: Context) -> Expr {
    return self.expr(symbols: context.symbols)
  }

  private func expr(symbols: SymbolTable) -> Expr {
    var copier = Copier(symbols: symbols)
    // A copy of a stored value cannot fail
    return (try? copier.copy(self.expr, depth: 0)) ?? .undef
  }

  /// Calls `body` with the stored expression, which must neither be changed nor kept.
  func withExpr<T>(_ body: (Expr) throws -> T) rethrows -> T {
    return try body(self.expr)
  }

  // MARK: - Properties

  /// The value if it is a string
  var string: String? {
    guard case .string(let string) = self.expr else {
      return nil
    }
    return string as String
  }

  /// The value if it is a date-time
  var date: CellDate? {
    guard case .object(let object) = self.expr, let dateTime = object as? NativeDateTime else {
      return nil
    }
    return CellDate(dateTime.value)
  }

  var isNumber: Bool {
    switch self.expr {
      case .fixnum, .bignum, .rational, .flonum, .complex:
        return true
      default:
        return false
    }
  }

  /// What a cell with this value shows before the interpreter has been started
  var text: String {
    switch self.expr {
      case .string(let string):
        return string as String
      case .true:
        return "true"
      case .false:
        return "false"
      case .void:
        return ""
      default:
        return self.date?.displayText ?? self.literal
    }
  }

  /// The value as LispKit writes it. Not every value can be read back from it.
  var literal: String {
    return self.expr.description
  }
}

///
/// Copies an expression, replacing symbols by those of another table. What cannot change is
/// shared between the original and the copy.
///
nonisolated private struct Copier {
  let symbols: SymbolTable
  private var count = 0

  init(symbols: SymbolTable) {
    self.symbols = symbols
  }

  mutating func copy(_ expr: Expr, depth: Int) throws -> Expr {
    guard depth <= CellValue.maxDepth else {
      throw CellValue.ValueError.tooDeep
    }
    self.count += 1
    guard self.count <= CellValue.maxCount else {
      throw CellValue.ValueError.tooLarge
    }
    switch expr {
      case .undef, .void, .eof, .null, .true, .false, .fixnum, .bignum, .rational, .flonum,
           .complex, .char:
        return expr
      case .symbol(let symbol):
        let name = symbol.rawIdentifier
        return .symbol(symbol.root.isInterned ? self.symbols.intern(name)
                                              : Symbol(uninterned: name))
      case .string(let string):
        return .string(NSMutableString(string: string))
      case .bytes(let bytes):
        return .bytes(ByteVector(bytes.value))
      case .pair:
        return try self.copy(list: expr, depth: depth)
      case .array(let elements), .vector(let elements):
        switch elements.kind {
          case .array, .vector, .immutableVector:
            break
          default:
            throw CellValue.ValueError.unsupported(expr.type.description)
        }
        let copy = Collection(kind: elements.kind, exprs: try self.copy(elements.exprs, depth))
        if case .array = expr {
          return .array(copy)
        }
        return .vector(copy)
      case .table(let table):
        return .table(try self.copy(table, depth: depth))
      case .values(let values):
        return .values(try self.copy(values, depth: depth + 1))
      case .tagged(let tag, let value):
        return .tagged(try self.copy(tag, depth: depth + 1), try self.copy(value, depth: depth + 1))
      case .syntax(_, let expr):
        return try self.copy(expr, depth: depth + 1)
      case .object(let object) where object is NativeDateTime:
        return expr
      case .object(let object):
        guard let json = object as? JSON else {
          throw CellValue.ValueError.unsupported(expr.type.description)
        }
        try self.check(json, depth: depth)
        return expr
      default:
        throw CellValue.ValueError.unsupported(expr.type.description)
    }
  }

  /// Checks the limits for a JSON value, which cannot change and is not copied.
  private mutating func check(_ json: JSON, depth: Int) throws {
    guard depth <= CellValue.maxDepth else {
      throw CellValue.ValueError.tooDeep
    }
    self.count += 1
    guard self.count <= CellValue.maxCount else {
      throw CellValue.ValueError.tooLarge
    }
    switch json {
      case .array(let elements):
        for element in elements {
          try self.check(element, depth: depth + 1)
        }
      case .object(let members):
        for member in members.values {
          try self.check(member, depth: depth + 1)
        }
      default:
        break
    }
  }

  private mutating func copy(_ exprs: Exprs, _ depth: Int) throws -> Exprs {
    var copies: Exprs = []
    for expr in exprs {
      copies.append(try self.copy(expr, depth: depth + 1))
    }
    return copies
  }

  /// Lists can be long, so this does not call itself for the rest of the list.
  private mutating func copy(list: Expr, depth: Int) throws -> Expr {
    var elements: [Expr] = []
    var rest = list
    while case .pair(let first, let next) = rest {
      elements.append(try self.copy(first, depth: depth + 1))
      rest = next
    }
    var copy = try self.copy(rest, depth: depth + 1)
    for element in elements.reversed() {
      copy = .pair(element, copy)
    }
    return copy
  }

  private mutating func copy(_ table: HashTable, depth: Int) throws -> HashTable {
    if case .custom = table.equiv {
      throw CellValue.ValueError.unsupported("hashtable with custom procedures")
    }
    var entries: [(Expr, Expr)] = []
    for (key, value) in table.mappings {
      entries.append((try self.copy(key, depth: depth + 1), try self.copy(value, depth: depth + 1)))
    }
    return HashTable(entries: entries, isMutable: table.mutable, equiv: table.equiv)
  }
}

nonisolated extension HashTable {

  /// Creates a table with entries whose keys are different.
  convenience init(entries: [(Expr, Expr)], isMutable: Bool, equiv: Equivalence) {
    let table = HashTable(capacity: max(127, entries.count * 4 / 3), equiv: equiv)
    for (key, value) in entries {
      table.add(key: key, mapsTo: value)
    }
    self.init(copy: table, mutable: isMutable)
  }
}

nonisolated extension CellDate {

  /// The date for people, without time zone, and without time at midnight
  var displayText: String {
    guard let time = self.time, time != Time(hour: 0, minute: 0) else {
      return CellDate(year: self.year, month: self.month, day: self.day).text
    }
    var date = self
    date.zone = nil
    let text = date.text.replacingOccurrences(of: "T", with: " ")
    return time.second == 0 && time.nanosecond == 0 ? String(text.dropLast(3)) : text
  }

  /// Is this a day of the calendar? February 30 is not.
  var exists: Bool {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return DateComponents(year: self.year, month: self.month, day: self.day)
      .isValidDate(in: calendar)
  }

  /// A date-time object of `(lispkit date-time)`. These always have a time and a time zone; a
  /// date without them is midnight in the current time zone. Nil if the calendar has no
  /// such date.
  var dateTime: NativeDateTime? {
    var components = self.components
    let timeZone = components.timeZone ?? TimeZone.current
    components.timeZone = timeZone
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return calendar.date(from: components).map {
      NativeDateTime(calendar.dateComponents(in: timeZone, from: $0))
    }
  }
}
