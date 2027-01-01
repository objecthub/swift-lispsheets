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
/// A cell can hold the values that LispKit can serialize. A copy has the same structure as the
/// original: vectors and hash tables can contain themselves, and an object to which a value refers
/// twice is one object in the copy, too.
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
          return "A cell cannot hold lists that are nested so deeply."
        case .tooLarge:
          return "The value is too large for a cell."
      }
    }
  }

  /// How deeply lists can be nested. The elements of a list are on the same level. Each vector
  /// and hash table starts again at 0, so there is no limit for these.
  static let maxDepth = 100

  /// The highest number of values in a value
  static let maxCount = 1_000_000

  /// The longest literal, in UTF-16 code units, that the user can edit as text. Generating and
  /// parsing long lists takes too long. Strings and what the user typed can be longer.
  static let maxLiteralLength = 2_000

  /// Lists with at most this number of elements can be freed recursively, even if `maxDepth` of
  /// them are nested, and even on a background thread, which has a small stack
  static let maxShortList = 10

  /// The symbols of all stored values. Every interpreter has symbols of its own.
  nonisolated(unsafe) static let symbols = SymbolTable()

  private enum Storage {
    case simple(Expr)
    /// Values with vectors, hash tables, shared objects or lists that are not short
    case managed(ValueObjects)
  }

  private let storage: Storage

  /// Must not leave this type, since code could change it
  private var expr: Expr {
    switch self.storage {
      case .simple(let expr):
        return expr
      case .managed(let objects):
        return objects.expr
    }
  }

  private var objects: ValueObjects? {
    guard case .managed(let objects) = self.storage else {
      return nil
    }
    return objects
  }

  /// Copies `expr`. Throws a `ValueError` if a cell cannot hold it.
  init(copying expr: Expr) throws {
    try self.init(copying: expr, immutableTables: [])
  }

  /// Copies `expr`. The copies of `immutableTables` are immutable, even if these are mutable.
  init(copying expr: Expr, immutableTables: Set<ObjectIdentifier>) throws {
    var copier = Copier(symbols: CellValue.symbols, immutableTables: immutableTables)
    do {
      let copy = try copier.copy(expr)
      if let objects = copier.objects(of: copy) {
        self.storage = .managed(objects)
      } else {
        self.storage = .simple(copy)
      }
    } catch {
      copier.discard()
      throw error
    }
  }

  init(_ string: String) {
    self.storage = .simple(.makeString(string))
  }

  init(_ number: Int) {
    self.storage = .simple(.makeNumber(number))
  }

  init(_ boolean: Bool) {
    self.storage = .simple(.makeBoolean(boolean))
  }

  /// Returns a copy for code that runs in `context`.
  func expr(in context: Context) -> Expr {
    var copier = Copier(symbols: context.symbols)
    // A copy of a stored value cannot fail
    guard let expr = try? copier.copy(self.expr) else {
      return .undef
    }
    // The garbage collector of the interpreter frees objects that contain themselves
    if copier.hasSharedContainers {
      for container in copier.containers {
        context.objects.manage(container)
      }
    }
    return expr
  }

  /// Calls `body` with the stored expression and the strings, bytevectors, bitsets and symbols to
  /// which it refers more than once. The expression must neither be changed nor kept.
  func withExpr<T>(_ body: (Expr, Set<ObjectIdentifier>) throws -> T) rethrows -> T {
    return try withExtendedLifetime(self.objects) {
      try body(self.expr, self.objects?.sharedAtoms ?? [])
    }
  }

  // MARK: - Comparing

  /// Two values are equal if they have the same structure. In contrast to `equal?`, it matters
  /// whether two places refer to the same object.
  static func == (left: CellValue, right: CellValue) -> Bool {
    switch (left.expr, right.expr) {
      case (.string(let left), .string(let right)):
        return left == right
      case (.fixnum(let left), .fixnum(let right)):
        return left == right
      case (.flonum(let left), .flonum(let right)) where left != right && !left.isNaN &&
           !right.isNaN:
        return false
      case (.flonum(let left), .flonum(let right)) where left.bitPattern == right.bitPattern:
        return true
      case (.true, .true), (.false, .false):
        return true
      case (.true, .false), (.false, .true):
        return false
      default:
        if let objects = left.objects, objects === right.objects {
          return true
        }
        // Encoding is slow, and a sheet can have many dates
        if let left = left.date, let right = right.date,
           (left.year, left.month, left.day) != (right.year, right.month, right.day) {
          return false
        }
        return left.encoded == right.encoded
    }
  }

  /// Compound values have the same hash value, since the order of hash tables is not defined.
  func hash(into hasher: inout Hasher) {
    switch self.expr {
      case .string(let string):
        hasher.combine(string as String)
      case .fixnum(let number):
        hasher.combine(number)
      default:
        hasher.combine(0)
    }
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

  /// The value if it is a boolean
  var boolean: Bool? {
    return self.expr.boolean
  }

  var isNumber: Bool {
    switch self.expr {
      case .fixnum, .bignum, .rational, .flonum, .complex:
        return true
      default:
        return false
    }
  }

  /// The value as text for the formula bar: a string, `true` or `false`, a date, or the literal in
  /// LispKit syntax. The cell shows `displayText` instead.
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

  /// What a cell with this value shows: the display form in the given syntax, in full length
  func displayText(_ syntax: CSSyntax = .cs) -> String {
    switch self.expr {
      case .string, .void:
        return self.text
      default:
        // The printers need more of the stack for each level
        guard (self.objects?.nesting ?? 0) <= CellValue.maxDepth else {
          return self.literal
        }
        return syntax == .cs ? CSPrinter(symbols: CellValue.symbols).display(self.expr) :
          self.expr.unescapedDescription
    }
  }

  /// Is the literal certainly longer than `maxLiteralLength`? This does not generate it, and
  /// stops as soon as the answer is known, so it is fast for large values and for cycles, too.
  var hasLongLiteral: Bool {
    // The characters that are needed at least
    var length = 0
    var pending: [Expr] = [self.expr]
    while var expr = pending.popLast() {
      while case .pair(let car, let cdr) = expr, length <= CellValue.maxLiteralLength {
        // For a space or a parenthesis
        length += 1
        pending.append(car)
        expr = cdr
      }
      switch expr {
        case .pair, .null:
          break
        case .string(let string):
          length += string.length + 2
        case .symbol(let symbol):
          length += symbol.identifier.utf16.count
        case .bytes(let bytes):
          length += 2 * bytes.value.count
        case .vector(let elements), .array(let elements):
          length += elements.exprs.count + 1
          if length <= CellValue.maxLiteralLength {
            pending.append(contentsOf: elements.exprs)
          }
        default:
          length += 1
      }
      guard length <= CellValue.maxLiteralLength else {
        return true
      }
    }
    return false
  }

  /// The value as LispKit writes it. Not every value can be read back from it.
  var literal: String {
    guard let objects = self.objects else {
      return self.expr.description
    }
    // LispKit needs more of the stack for each level
    guard objects.nesting <= CellValue.maxDepth else {
      return "#<\(self.expr.type.description)>"
    }
    return self.expr.toString(shared: objects.hasSharedContainers)
  }
}

///
/// A copy of an expression together with its objects
///
nonisolated private final class ValueObjects: @unchecked Sendable {

  private(set) var expr: Expr

  /// The vectors, arrays and hash tables
  let containers: [ManagedObject]

  /// The strings, bytevectors, bitsets and uninterned symbols to which the expression refers more
  /// than once
  let sharedAtoms: Set<ObjectIdentifier>

  /// Does the expression refer to a container more than once? This is the case for all
  /// containers that contain themselves.
  let hasSharedContainers: Bool

  /// How deeply the expression is nested at most
  let nesting: Int

  init(expr: Expr, containers: [ManagedObject], sharedAtoms: Set<ObjectIdentifier>,
       hasSharedContainers: Bool, nesting: Int) {
    self.expr = expr
    self.containers = containers
    self.sharedAtoms = sharedAtoms
    self.hasSharedContainers = hasSharedContainers
    self.nesting = nesting
  }

  deinit {
    var exprs = [self.expr]
    self.expr = .null
    Expr.free(&exprs, self.containers)
  }
}

nonisolated extension Expr {

  /// The value if it is a boolean
  var boolean: Bool? {
    switch self {
      case .true:
        return true
      case .false:
        return false
      default:
        return nil
    }
  }

  /// Frees expressions to which nothing else refers. Swift frees a list recursively, with a call
  /// for each element, which overflows the stack for long lists. This takes them apart, one pair
  /// after the other. There must be no other variable with the expressions. `containers` are the
  /// vectors, arrays and hash tables in the expressions. They lose their content, since those
  /// that contain themselves are not freed otherwise.
  static func free(_ exprs: inout [Expr], _ containers: [ManagedObject] = []) {
    for container in containers {
      if let collection = container as? Collection {
        exprs.append(contentsOf: collection.exprs)
      } else if let table = container as? HashTable {
        for (key, value) in table.mappings {
          exprs.append(key)
          exprs.append(value)
        }
      }
      container.clean()
    }
    while let expr = exprs.popLast() {
      switch expr {
        case .pair(let first, let second), .tagged(let first, let second):
          exprs.append(first)
          exprs.append(second)
        case .values(let expr), .syntax(_, let expr):
          exprs.append(expr)
        default:
          break
      }
    }
  }
}

///
/// Copies an expression, replacing symbols by those of another table. What cannot change is
/// shared between the original and the copy.
///
nonisolated private struct Copier {

  /// A container whose content has not been copied yet
  private enum Pending {
    case collection(Collection, copy: Collection, level: Int)
    case table(HashTable, copy: HashTable, level: Int)
  }

  private let symbols: SymbolTable
  private let immutableTables: Set<ObjectIdentifier>
  private var count = 0

  /// The copies of all objects that have an identity
  private var copies: [ObjectIdentifier: Expr] = [:]
  private var pending: [Pending] = []
  private(set) var containers: [ManagedObject] = []
  private var tables: [HashTable] = []
  private var sharedAtoms: Set<ObjectIdentifier> = []
  private(set) var hasSharedContainers = false

  /// The copies of all lists that are not short, except for those inside of another one. If
  /// copying fails, they must not be freed recursively (see `Expr.free`).
  private var lists: [Expr] = []

  /// The level of the container whose content is copied
  private var level = 0
  private var nesting = 0

  init(symbols: SymbolTable, immutableTables: Set<ObjectIdentifier> = []) {
    self.symbols = symbols
    self.immutableTables = immutableTables
  }

  /// Returns `copy` with its objects, or nil if it has none and can be freed without them.
  func objects(of copy: Expr) -> ValueObjects? {
    guard !self.containers.isEmpty || !self.sharedAtoms.isEmpty || !self.lists.isEmpty else {
      return nil
    }
    // With shared containers, there can be longer paths than the one that was taken
    let nesting = self.nesting + (self.hasSharedContainers ? self.containers.count : 0)
    return ValueObjects(expr: copy, containers: self.containers, sharedAtoms: self.sharedAtoms,
                        hasSharedContainers: self.hasSharedContainers, nesting: nesting)
  }

  /// Frees what was copied before copying failed.
  mutating func discard() {
    self.copies = [:]
    self.pending = []
    Expr.free(&self.lists, self.containers)
  }

  mutating func copy(_ expr: Expr) throws -> Expr {
    let copy = try self.copy(expr, depth: 0)
    // Containers are created empty and filled here, so they can refer to each other
    while let next = self.pending.popLast() {
      switch next {
        case .collection(let collection, let copy, let level):
          self.level = level
          for expr in collection.exprs {
            copy.exprs.append(try self.copy(expr, depth: 0))
          }
        case .table(let table, let copy, let level):
          self.level = level
          for (key, value) in table.mappings {
            copy.add(key: try self.copy(key, depth: 0), mapsTo: try self.copy(value, depth: 0))
          }
      }
    }
    // When the entries were added, their keys may have been incomplete
    for table in self.tables {
      table.rehash(HashTable.capacity(for: table.count))
    }
    return copy
  }

  /// Copies an expression without the content of new containers.
  private mutating func copy(_ expr: Expr, depth: Int) throws -> Expr {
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
        let root = symbol.root
        guard !root.isInterned else {
          return .symbol(self.symbols.intern(root.identifier))
        }
        return self.copy(atom: root) { .symbol(Symbol(uninterned: root.identifier)) }
      case .string(let string):
        return self.copy(atom: string) { .string(NSMutableString(string: string)) }
      case .bytes(let bytes):
        return self.copy(atom: bytes) { .bytes(ByteVector(bytes.value)) }
      case .pair:
        return try self.copy(list: expr, depth: depth)
      case .array(let elements), .vector(let elements):
        if let copy = self.copy(ofContainer: elements) {
          return copy
        }
        switch elements.kind {
          case .array, .vector, .immutableVector:
            break
          default:
            throw CellValue.ValueError.unsupported(expr.type.description)
        }
        let collection = Collection(kind: elements.kind, exprs: [])
        let copy: Expr
        if case .array = expr {
          copy = .array(collection)
        } else {
          copy = .vector(collection)
        }
        self.add(collection, copy, of: elements, depth: depth)
        self.pending.append(.collection(elements, copy: collection, level: self.level + depth + 1))
        return copy
      case .table(let table):
        return try self.copy(ofContainer: table) ?? self.copy(table, depth: depth)
      case .values(let values):
        return .values(try self.copy(values, depth: depth + 1))
      case .tagged(let tag, let value):
        return .tagged(try self.copy(tag, depth: depth + 1), try self.copy(value, depth: depth + 1))
      case .syntax(_, let expr):
        return try self.copy(expr, depth: depth + 1)
      case .object(let object) where object is NativeDateTime:
        return expr
      case .object(let object):
        if let bitset = (object as? NativeBitset)?.bitset {
          return self.copy(atom: bitset) { .object(NativeBitset(copy: bitset)) }
        }
        guard let json = object as? JSON else {
          throw CellValue.ValueError.unsupported(expr.type.description)
        }
        try self.check(json, depth: depth)
        return expr
      default:
        throw CellValue.ValueError.unsupported(expr.type.description)
    }
  }

  /// Returns the copy of a string, bytevector, bitset or uninterned symbol.
  private mutating func copy(atom: AnyObject, _ make: () -> Expr) -> Expr {
    let id = ObjectIdentifier(atom)
    if let copy = self.copies[id] {
      switch copy {
        case .string(let string):
          self.sharedAtoms.insert(ObjectIdentifier(string))
        case .bytes(let bytes):
          self.sharedAtoms.insert(ObjectIdentifier(bytes))
        case .symbol(let symbol):
          self.sharedAtoms.insert(ObjectIdentifier(symbol))
        case .object(let object):
          if let bitset = (object as? NativeBitset)?.bitset {
            self.sharedAtoms.insert(ObjectIdentifier(bitset))
          }
        default:
          break
      }
      return copy
    }
    let copy = make()
    self.copies[id] = copy
    return copy
  }

  private mutating func copy(ofContainer container: ManagedObject) -> Expr? {
    guard let copy = self.copies[ObjectIdentifier(container)] else {
      return nil
    }
    self.hasSharedContainers = true
    return copy
  }

  private mutating func add(_ container: ManagedObject,
                            _ copy: Expr,
                            of original: ManagedObject,
                            depth: Int) {
    self.copies[ObjectIdentifier(original)] = copy
    self.containers.append(container)
    self.nesting = max(self.nesting, self.level + depth + 1)
  }

  private mutating func copy(_ table: HashTable, depth: Int) throws -> Expr {
    if case .custom = table.equiv {
      throw CellValue.ValueError.unsupported("hashtable with custom procedures")
    }
    let isMutable = table.mutable && !self.immutableTables.contains(ObjectIdentifier(table))
    var copy = HashTable(capacity: HashTable.capacity(for: table.count), equiv: table.equiv)
    if isMutable {
      self.pending.append(.table(table, copy: copy, level: self.level + depth + 1))
    } else {
      // An immutable table gets its entries when it is created. It can only contain itself
      // indirectly, inside of another container, whose content is copied later.
      for (key, value) in table.mappings {
        copy.add(key: try self.copy(key, depth: depth + 1),
                 mapsTo: try self.copy(value, depth: depth + 1))
      }
      copy = HashTable(copy: copy, mutable: false)
    }
    self.add(copy, .table(copy), of: table, depth: depth)
    self.tables.append(copy)
    return .table(copy)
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

  /// Lists can be long, so this does not call itself for the rest of the list.
  private mutating func copy(list: Expr, depth: Int) throws -> Expr {
    let listCount = self.lists.count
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
    if elements.count > CellValue.maxShortList {
      // This list now refers to the lists inside of it
      self.lists.removeSubrange(listCount...)
      self.lists.append(copy)
    }
    return copy
  }
}

nonisolated extension HashTable {

  /// The number of buckets for `count` entries, with which adding them does not rehash
  fileprivate static func capacity(for count: Int) -> Int {
    return max(127, count * 2 + 1)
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
    return DateComponents(year: self.year, month: self.month, day: self.day)
      .isValidDate(in: .gregorian(in: .gmt))
  }

  /// The date of a literal of LispKit CS, e.g. `#date[2026-12-25T08:30 Europe/Zurich]`. Without a
  /// zone, it is in the current one. Nil if the zone is unknown.
  init?(_ date: CSDate) {
    var components = DateComponents()
    components.year = date.year
    components.month = date.month
    components.day = date.day
    if date.hour != nil || date.zone != nil {
      components.hour = date.hour ?? 0
      components.minute = date.minute
      components.second = date.second
      components.nanosecond = date.nanosecond
    }
    if let zone = date.zone {
      guard let timeZone = TimeZone(identifier: zone) ?? TimeZone(abbreviation: zone) else {
        return nil
      }
      components.timeZone = timeZone
    }
    self.init(components)
  }

  /// A date-time object of `(lispkit date-time)`. These always have a time and a time zone; a
  /// date without them is midnight in the current time zone. Nil if the calendar has no
  /// such date.
  var dateTime: NativeDateTime? {
    var components = self.components
    let timeZone = components.timeZone ?? TimeZone.current
    components.timeZone = timeZone
    let calendar = Calendar.gregorian(in: timeZone)
    return calendar.date(from: components).map {
      NativeDateTime(calendar.dateComponents(in: timeZone, from: $0))
    }
  }
}
