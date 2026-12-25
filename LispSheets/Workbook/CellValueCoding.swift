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
// The representation of cell values in documents. Hash tables and JSON objects have no order, so
// their members are sorted: unchanged values give the same bytes.
//

nonisolated extension CellValue {

  /// Throws a `FormatError` for a value of a kind that this version of the app does not know.
  init(_ message: ProtoValue) throws {
    try self.init(copying: message.makeExpr())
  }

  var message: ProtoValue {
    return self.withExpr { ProtoValue($0) }
  }
}

nonisolated extension ProtoValue {

  private init(kind: OneOf_Kind) {
    self.init()
    self.kind = kind
  }

  /// The value if it is an integer
  fileprivate var bigInt: BigInt? {
    switch self.kind {
      case .integer(let number):
        return BigInt(number)
      case .bigInteger(let digits):
        return BigInt(digits, radix: 10)
      default:
        return nil
    }
  }

  /// `expr` comes from a `CellValue`, so it consists of the expressions that these allow.
  fileprivate init(_ expr: Expr) {
    switch expr {
      case .null:
        self.init(kind: .constant(.emptyList))
      case .void:
        self.init(kind: .constant(.void))
      case .eof:
        self.init(kind: .constant(.endOfFile))
      case .true:
        self.init(kind: .boolean(true))
      case .false:
        self.init(kind: .boolean(false))
      case .fixnum(let number):
        self.init(kind: .integer(number))
      case .bignum(let number):
        self.init(kind: .bigInteger(number.description))
      case .rational(let numerator, let denominator):
        self.init(kind: .fraction(.with {
          $0.numerator = ProtoValue(numerator)
          $0.denominator = ProtoValue(denominator)
        }))
      case .flonum(let number):
        self.init(kind: .real(number))
      case .complex(let number):
        self.init(kind: .complex(.with {
          $0.real = number.value.re
          $0.imaginary = number.value.im
        }))
      case .char(let char):
        self.init(kind: .character(UInt32(char)))
      case .string(let string):
        self.init(kind: .string(string as String))
      case .symbol(let symbol):
        self.init(kind: symbol.isInterned ? .symbol(symbol.identifier)
                                          : .uninternedSymbol(symbol.identifier))
      case .bytes(let bytes):
        self.init(kind: .bytevector(Data(bytes.value)))
      case .pair:
        self.init(kind: .list(ProtoList(expr)))
      case .array(let elements), .vector(let elements):
        self.init(kind: .vector(.with {
          switch elements.kind {
            case .array:
              $0.kind = .array
            case .immutableVector:
              $0.kind = .immutable
            default:
              $0.kind = .mutable
          }
          $0.elements = elements.exprs.map { ProtoValue($0) }
        }))
      case .table(let table):
        self.init(kind: .hashTable(ProtoHashTable(table)))
      case .values(let values):
        self.init(kind: .multipleValues(ProtoValue(values)))
      case .tagged(let tag, let value):
        self.init(kind: .tagged(.with {
          $0.tag = ProtoValue(tag)
          $0.value = ProtoValue(value)
        }))
      case .object(let object):
        if let json = object as? JSON {
          self.init(kind: .json(ProtoJson(json)))
        } else if let dateTime = object as? NativeDateTime, let date = CellDate(dateTime.value) {
          self.init(kind: .dateTime(date.text))
        } else {
          self.init(kind: .constant(.undefined))
        }
      default:
        self.init(kind: .constant(.undefined))
    }
  }

  fileprivate func makeExpr() throws -> Expr {
    switch self.kind {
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
        return try fraction.makeExpr()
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
        var expr = list.hasTail ? try list.tail.makeExpr() : .null
        for element in list.elements.reversed() {
          expr = .pair(try element.makeExpr(), expr)
        }
        return expr
      case .vector(let vector):
        return try vector.makeExpr()
      case .hashTable(let table):
        return .table(try table.makeTable())
      case .dateTime(let text):
        guard let dateTime = CellDate(text: text)?.dateTime else {
          throw FormatError("“\(text)” is not a date")
        }
        return .object(dateTime)
      case .json(let json):
        return .object(try json.makeJSON())
      case .multipleValues(let values):
        return .values(try values.makeExpr())
      case .tagged(let tagged):
        return .tagged(try tagged.tag.makeExpr(), try tagged.value.makeExpr())
      case nil:
        throw FormatError("a value has an unknown kind")
    }
  }
}

nonisolated extension ProtoFraction {

  fileprivate func makeExpr() throws -> Expr {
    guard let numerator = self.numerator.bigInt, let denominator = self.denominator.bigInt,
          denominator > 1 else {
      throw FormatError("a fraction is not valid")
    }
    // LispKit uses the same type for both parts
    if let numerator = numerator.intValue, let denominator = denominator.intValue {
      return .rational(.fixnum(numerator), .fixnum(denominator))
    }
    return .rational(.bignum(numerator), .bignum(denominator))
  }
}

nonisolated extension ProtoList {

  fileprivate init(_ expr: Expr) {
    self.init()
    var rest = expr
    while case .pair(let first, let next) = rest {
      self.elements.append(ProtoValue(first))
      rest = next
    }
    if case .null = rest {
      return
    }
    self.tail = ProtoValue(rest)
  }
}

nonisolated extension ProtoVector {

  fileprivate func makeExpr() throws -> Expr {
    let exprs = Exprs(try self.elements.map { try $0.makeExpr() })
    switch self.kind {
      case .mutable:
        return .vector(Collection(kind: .vector, exprs: exprs))
      case .immutable:
        return .vector(Collection(kind: .immutableVector, exprs: exprs))
      case .array:
        return .array(Collection(kind: .array, exprs: exprs))
      case .UNRECOGNIZED:
        throw FormatError("a vector has an unknown kind")
    }
  }
}

nonisolated extension ProtoHashTable {

  fileprivate init(_ table: HashTable) {
    self.init()
    switch table.equiv {
      case .eq:
        self.equivalence = .eq
      case .eqv:
        self.equivalence = .eqv
      default:
        self.equivalence = .equal
    }
    self.isImmutable = !table.mutable
    let entries = table.mappings.map { key, value in
      Entry.with {
        $0.key = ProtoValue(key)
        $0.value = ProtoValue(value)
      }
    }
    self.entries = entries.map { (bytes: $0.key.data, entry: $0) }
      .sorted { $0.bytes.lexicographicallyPrecedes($1.bytes) }
      .map(\.entry)
  }

  fileprivate func makeTable() throws -> HashTable {
    let equiv: HashTable.Equivalence
    switch self.equivalence {
      case .equal:
        equiv = .equal
      case .eqv:
        equiv = .eqv
      case .eq:
        equiv = .eq
      case .UNRECOGNIZED:
        throw FormatError("a hash table has an unknown kind")
    }
    let entries = try self.entries.map { (try $0.key.makeExpr(), try $0.value.makeExpr()) }
    return HashTable(entries: entries, isMutable: !self.isImmutable, equiv: equiv)
  }
}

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
