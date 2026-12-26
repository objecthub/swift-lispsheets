//
//  CellValueCoding.swift
//  LispSheets
//

import DynamicJSON
import Foundation
import LispKit
import NumberKit
import SwiftProtobuf

//
// The representation of cell values in documents. A value refers to its vectors and hash tables by
// their index in a list of objects, so they can contain themselves, and an object that occurs
// twice is still one object after reading the document.
//
// Hash tables and JSON objects have no order, so their members are sorted: unchanged values give
// the same bytes.
//

nonisolated extension CellValue {

  /// Throws a `FormatError` for a value of a kind that this version of the app does not know.
  init(_ message: ProtoValue, objects: [ProtoObject]) throws {
    let decoder = ValueDecoder()
    defer {
      decoder.clean()
    }
    try decoder.decode(message, objects)
    try self.init(copying: decoder.expr, immutableTables: decoder.immutableTables)
  }

  init(_ message: ProtoLiteral) throws {
    try self.init(message.value, objects: message.objects)
  }

  /// The value together with its objects
  var message: ProtoLiteral {
    return self.withExpr { expr, sharedAtoms in
      var encoder = ValueEncoder(sharedAtoms: sharedAtoms)
      return encoder.encode(expr)
    }
  }

  /// Equal values have the same bytes.
  var encoded: Data {
    return self.message.data
  }
}

// MARK: - Encoding

nonisolated extension ProtoValue {

  fileprivate init(kind: OneOf_Kind) {
    self.init()
    self.kind = kind
  }
}

///
/// Encodes an expression of a `CellValue`, which consists of the expressions that these allow.
///
nonisolated private struct ValueEncoder {

  /// A container whose content has not been encoded yet
  private enum Pending {
    case collection(Collection)
    case table(HashTable)
  }

  /// Strings, bytevectors, bitsets and uninterned symbols that are stored as objects
  private let sharedAtoms: Set<ObjectIdentifier>

  /// Hash tables whose keys are being sorted
  private let sortedTables: Set<ObjectIdentifier>

  /// The objects and their index
  private var objects: [ProtoObject] = []
  private var indexes: [ObjectIdentifier: UInt32] = [:]

  /// The containers in the order of their index
  private var pending: [(index: Int, container: Pending)] = []

  init(sharedAtoms: Set<ObjectIdentifier>, sortedTables: Set<ObjectIdentifier> = []) {
    self.sharedAtoms = sharedAtoms
    self.sortedTables = sortedTables
  }

  mutating func encode(_ expr: Expr) -> ProtoLiteral {
    var message = ProtoLiteral()
    message.value = self.value(expr)
    var next = 0
    while next < self.pending.count {
      let (index, container) = self.pending[next]
      switch container {
        case .collection(let collection):
          self.objects[index].vector = self.vector(collection)
        case .table(let table):
          self.objects[index].hashTable = self.hashTable(table)
      }
      next += 1
    }
    message.objects = self.objects
    return message
  }

  private mutating func value(_ expr: Expr) -> ProtoValue {
    switch expr {
      case .null:
        return ProtoValue(kind: .constant(.emptyList))
      case .void:
        return ProtoValue(kind: .constant(.void))
      case .eof:
        return ProtoValue(kind: .constant(.endOfFile))
      case .true:
        return ProtoValue(kind: .boolean(true))
      case .false:
        return ProtoValue(kind: .boolean(false))
      case .fixnum(let number):
        return ProtoValue(kind: .integer(number))
      case .bignum(let number):
        return ProtoValue(kind: .bigInteger(number.description))
      case .rational(let numerator, let denominator):
        var fraction = ProtoFraction()
        fraction.numerator = self.value(numerator)
        fraction.denominator = self.value(denominator)
        return ProtoValue(kind: .fraction(fraction))
      case .flonum(let number):
        return ProtoValue(kind: .real(number))
      case .complex(let number):
        return ProtoValue(kind: .complex(.with {
          $0.real = number.value.re
          $0.imaginary = number.value.im
        }))
      case .char(let char):
        return ProtoValue(kind: .character(UInt32(char)))
      case .string(let string):
        return self.object(string) { $0.string = string as String } ??
          ProtoValue(kind: .string(string as String))
      case .symbol(let symbol):
        guard !symbol.isInterned else {
          return ProtoValue(kind: .symbol(symbol.identifier))
        }
        return self.object(symbol) { $0.uninternedSymbol = symbol.identifier } ??
          ProtoValue(kind: .uninternedSymbol(symbol.identifier))
      case .bytes(let bytes):
        return self.object(bytes) { $0.bytevector = Data(bytes.value) } ??
          ProtoValue(kind: .bytevector(Data(bytes.value)))
      case .pair:
        return ProtoValue(kind: .list(self.list(expr)))
      case .array(let elements), .vector(let elements):
        return self.object(elements, .collection(elements))
      case .table(let table):
        return self.object(table, .table(table))
      case .values(let values):
        return ProtoValue(kind: .multipleValues(self.value(values)))
      case .tagged(let tag, let value):
        var tagged = ProtoTagged()
        tagged.tag = self.value(tag)
        tagged.value = self.value(value)
        return ProtoValue(kind: .tagged(tagged))
      case .object(let object):
        if let json = object as? JSON {
          return ProtoValue(kind: .json(ProtoJson(json)))
        } else if let dateTime = object as? NativeDateTime, let date = CellDate(dateTime.value) {
          return ProtoValue(kind: .dateTime(date.text))
        } else if let bitset = (object as? NativeBitset)?.bitset {
          return self.object(bitset) { $0.bitset = bitset.toData() } ??
            ProtoValue(kind: .bitset(bitset.toData()))
        }
        return ProtoValue(kind: .constant(.undefined))
      default:
        return ProtoValue(kind: .constant(.undefined))
    }
  }

  /// Returns a reference to a string, bytevector, bitset or symbol, or nil if it needs no
  /// identity.
  private mutating func object(_ atom: AnyObject,
                               _ fill: (inout ProtoObject) -> Void) -> ProtoValue? {
    let id = ObjectIdentifier(atom)
    guard self.sharedAtoms.contains(id) else {
      return nil
    }
    if let index = self.indexes[id] {
      return ProtoValue(kind: .object(index))
    }
    let index = self.addObject(id)
    fill(&self.objects[Int(index)])
    return ProtoValue(kind: .object(index))
  }

  private mutating func object(_ container: ManagedObject, _ pending: Pending) -> ProtoValue {
    let id = ObjectIdentifier(container)
    if let index = self.indexes[id] {
      return ProtoValue(kind: .object(index))
    }
    let index = self.addObject(id)
    self.pending.append((Int(index), pending))
    return ProtoValue(kind: .object(index))
  }

  private mutating func addObject(_ id: ObjectIdentifier) -> UInt32 {
    let index = UInt32(self.objects.count)
    self.indexes[id] = index
    self.objects.append(ProtoObject())
    return index
  }

  private mutating func list(_ expr: Expr) -> ProtoList {
    // Appending to `list.elements` would copy all elements each time
    var elements: [ProtoValue] = []
    var rest = expr
    while case .pair(let first, let next) = rest {
      elements.append(self.value(first))
      rest = next
    }
    var list = ProtoList()
    list.elements = elements
    if case .null = rest {
      return list
    }
    list.tail = self.value(rest)
    return list
  }

  private mutating func vector(_ collection: Collection) -> ProtoVector {
    var vector = ProtoVector()
    switch collection.kind {
      case .array:
        vector.kind = .array
      case .immutableVector:
        vector.kind = .immutable
      default:
        vector.kind = .mutable
    }
    for expr in collection.exprs {
      vector.elements.append(self.value(expr))
    }
    return vector
  }

  private mutating func hashTable(_ table: HashTable) -> ProtoHashTable {
    var message = ProtoHashTable()
    switch table.equiv {
      case .eq:
        message.equivalence = .eq
      case .eqv:
        message.equivalence = .eqv
      default:
        message.equivalence = .equal
    }
    message.isImmutable = !table.mutable
    for (key, value) in self.sorted(table) {
      var entry = ProtoHashTable.Entry()
      entry.key = self.value(key)
      entry.value = self.value(value)
      message.entries.append(entry)
    }
    return message
  }

  /// Returns the entries in the order of their encoded keys. Tables for `eq?` can have several
  /// keys that look the same; the values decide about their order.
  private func sorted(_ table: HashTable) -> [(Expr, Expr)] {
    let id = ObjectIdentifier(table)
    guard !self.sortedTables.contains(id) else {
      // The table is part of one of its own keys
      return []
    }
    let sortedTables = self.sortedTables.union([id])
    func encode(_ expr: Expr) -> Data {
      var encoder = ValueEncoder(sharedAtoms: self.sharedAtoms, sortedTables: sortedTables)
      return encoder.encode(expr).data
    }
    var entries = table.mappings.map { (order: encode($0.0), entry: $0) }
    if Set(entries.map(\.order)).count < entries.count {
      entries = entries.map { ($0.order + encode($0.entry.1), $0.entry) }
    }
    return entries.sorted { $0.order.lexicographicallyPrecedes($1.order) }.map(\.entry)
  }
}

// MARK: - Decoding

///
/// Creates expressions, which `CellValue` copies. Hash tables are always mutable, since they
/// are filled after all objects have been created.
///
nonisolated private final class ValueDecoder {

  /// The hash tables that should be immutable
  private(set) var immutableTables: Set<ObjectIdentifier> = []

  /// The decoded value
  private(set) var expr: Expr = .null

  private var objects: [Expr] = []

  /// All lists that are not short, except for those inside of another one (see `Expr.free`)
  private var lists: [Expr] = []

  /// Sets `expr`.
  func decode(_ message: ProtoValue, _ objects: [ProtoObject]) throws {
    for object in objects {
      self.objects.append(try self.makeObject(object))
    }
    for (object, message) in zip(self.objects, objects) {
      switch object {
        case .vector(let collection), .array(let collection):
          for element in message.vector.elements {
            collection.exprs.append(try self.makeExpr(element))
          }
        case .table(let table):
          for entry in message.hashTable.entries {
            table.add(key: try self.makeExpr(entry.key), mapsTo: try self.makeExpr(entry.value))
          }
        default:
          break
      }
    }
    self.expr = try self.makeExpr(message)
  }

  /// Frees everything that was decoded.
  func clean() {
    self.expr = .null
    let containers = self.objects.compactMap { object -> ManagedObject? in
      switch object {
        case .vector(let collection), .array(let collection):
          return collection
        case .table(let table):
          return table
        default:
          return nil
      }
    }
    Expr.free(&self.lists, containers)
  }

  /// Creates an object. Vectors and hash tables are still empty.
  private func makeObject(_ message: ProtoObject) throws -> Expr {
    switch message.kind {
      case .string(let string):
        return .makeString(string)
      case .bytevector(let data):
        return .bytes(ByteVector([UInt8](data)))
      case .uninternedSymbol(let name):
        return .symbol(Symbol(uninterned: name))
      case .vector(let vector):
        switch vector.kind {
          case .mutable:
            return .vector(Collection(kind: .vector, exprs: []))
          case .immutable:
            return .vector(Collection(kind: .immutableVector, exprs: []))
          case .array:
            return .array(Collection(kind: .array, exprs: []))
          case .UNRECOGNIZED:
            throw FormatError("a vector has an unknown kind")
        }
      case .hashTable(let message):
        let equiv: HashTable.Equivalence
        switch message.equivalence {
          case .equal:
            equiv = .equal
          case .eqv:
            equiv = .eqv
          case .eq:
            equiv = .eq
          case .UNRECOGNIZED:
            throw FormatError("a hash table has an unknown kind")
        }
        let table = HashTable(equiv: equiv)
        if message.isImmutable {
          self.immutableTables.insert(ObjectIdentifier(table))
        }
        return .table(table)
      case .bitset(let data):
        return .object(NativeBitset(Bitset(bytes: data)))
      case nil:
        throw FormatError("an object has an unknown kind")
    }
  }

  private func makeExpr(_ message: ProtoValue) throws -> Expr {
    switch message.kind {
      case .constant(let constant):
        switch constant {
          case .emptyList:
            return .null
          case .void:
            return .void
          case .undefined:
            return .undef
          case .endOfFile:
            return .eof
          case .UNRECOGNIZED:
            throw FormatError("a value has an unknown kind")
        }
      case .boolean(let value):
        return .makeBoolean(value)
      case .integer(let number):
        return .makeNumber(number)
      case .bigInteger(let digits):
        guard let number = BigInt(digits, radix: 10) else {
          throw FormatError("“\(digits)” is not an integer")
        }
        return .makeNumber(number)
      case .fraction(let fraction):
        return try self.makeExpr(fraction)
      case .real(let number):
        return .makeNumber(number)
      case .complex(let number):
        return .complex(DoubleComplex(Complex(number.real, number.imaginary)))
      case .character(let char):
        guard let char = UniChar(exactly: char) else {
          throw FormatError("a character is not valid")
        }
        return .char(char)
      case .string(let string):
        return .makeString(string)
      case .symbol(let name):
        return .symbol(CellValue.symbols.intern(name))
      case .uninternedSymbol(let name):
        return .symbol(Symbol(uninterned: name))
      case .bytevector(let data):
        return .bytes(ByteVector([UInt8](data)))
      case .list(let list):
        let listCount = self.lists.count
        let elements = try list.elements.map { try self.makeExpr($0) }
        var expr = list.hasTail ? try self.makeExpr(list.tail) : .null
        for element in elements.reversed() {
          expr = .pair(element, expr)
        }
        if elements.count > CellValue.maxShortList {
          // This list now refers to the lists inside of it
          self.lists.removeSubrange(listCount...)
          self.lists.append(expr)
        }
        return expr
      case .object(let index):
        guard index < self.objects.count else {
          throw FormatError("an object is missing")
        }
        return self.objects[Int(index)]
      case .dateTime(let text):
        guard let dateTime = CellDate(text: text)?.dateTime else {
          throw FormatError("“\(text)” is not a date")
        }
        return .object(dateTime)
      case .json(let json):
        return .object(try json.makeJSON())
      case .multipleValues(let values):
        return .values(try self.makeExpr(values))
      case .tagged(let tagged):
        return .tagged(try self.makeExpr(tagged.tag), try self.makeExpr(tagged.value))
      case .bitset(let data):
        return .object(NativeBitset(Bitset(bytes: data)))
      case nil:
        throw FormatError("a value has an unknown kind")
    }
  }

  private func makeExpr(_ fraction: ProtoFraction) throws -> Expr {
    guard let numerator = self.makeInteger(fraction.numerator),
          let denominator = self.makeInteger(fraction.denominator), denominator > 1 else {
      throw FormatError("a fraction is not valid")
    }
    // LispKit uses the same type for both parts
    if let numerator = numerator.intValue, let denominator = denominator.intValue {
      return .rational(.fixnum(numerator), .fixnum(denominator))
    }
    return .rational(.bignum(numerator), .bignum(denominator))
  }

  private func makeInteger(_ message: ProtoValue) -> BigInt? {
    switch message.kind {
      case .integer(let number):
        return BigInt(number)
      case .bigInteger(let digits):
        return BigInt(digits, radix: 10)
      default:
        return nil
    }
  }
}

// MARK: - JSON

nonisolated extension ProtoJson {

  fileprivate init(_ json: JSON) {
    self.init()
    switch json {
      case .null:
        break
      case .boolean(let value):
        self.kind = .boolean(value)
      case .integer(let number):
        self.kind = .integer(number)
      case .float(let number):
        self.kind = .number(number)
      case .string(let string):
        self.kind = .string(string)
      case .array(let elements):
        self.kind = .array(.with {
          $0.elements = elements.map { ProtoJson($0) }
        })
      case .object(let members):
        self.kind = .object(.with {
          $0.members = members.sorted { $0.key < $1.key }.map { member in
            Member.with {
              $0.name = member.key
              $0.value = ProtoJson(member.value)
            }
          }
        })
    }
  }

  fileprivate func makeJSON() throws -> JSON {
    switch self.kind {
      case .boolean(let value):
        return .boolean(value)
      case .integer(let number):
        return .integer(number)
      case .number(let number):
        return .float(number)
      case .string(let string):
        return .string(string)
      case .array(let array):
        return .array(try array.elements.map { try $0.makeJSON() })
      case .object(let object):
        var members: [String: JSON] = [:]
        for member in object.members {
          members[member.name] = try member.value.makeJSON()
        }
        return .object(members)
      case nil:
        guard self.unknownFields.data.isEmpty else {
          throw FormatError("a JSON value has an unknown kind")
        }
        return .null
    }
  }
}
