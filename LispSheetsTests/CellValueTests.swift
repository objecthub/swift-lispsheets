//
//  CellValueTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
import LispKit
import LispKitCS
import SwiftProtobuf
@testable import LispSheets

/// Tests of the values in cells: copies, comparing, and the format in documents
@MainActor
struct CellValueTests {

  private let engine: SchemeEngine

  init() throws {
    self.engine = try SchemeEngine()
  }

  private var context: Context {
    return self.engine.context
  }

  /// Encodes and decodes a value.
  private func reread(_ value: CellValue) throws -> CellValue {
    return try CellValue(ProtoLiteral(reading: value.encoded))
  }

  /// Checks that `value` survives saving, and returns what code gets then.
  private func roundTrip(_ expr: Expr) throws -> Expr {
    let value = try CellValue(copying: expr)
    let read = try self.reread(value)
    #expect(read == value)
    #expect(read.encoded == value.encoded)
    return read.expr(in: self.context)
  }

  private func vector(_ exprs: Expr..., kind: Collection.Kind = .vector) -> Collection {
    return Collection(kind: kind, exprs: Exprs(exprs))
  }

  private func elements(_ expr: Expr) throws -> Exprs {
    switch expr {
      case .vector(let collection), .array(let collection):
        return collection.exprs
      default:
        Issue.record("\(expr.type.description) is not a vector")
        throw CocoaError(.featureUnsupported)
    }
  }

  private func object(_ expr: Expr) throws -> ObjectIdentifier {
    switch expr {
      case .vector(let collection), .array(let collection):
        return ObjectIdentifier(collection)
      case .table(let table):
        return ObjectIdentifier(table)
      case .string(let string):
        return ObjectIdentifier(string)
      case .bytes(let bytes):
        return ObjectIdentifier(bytes)
      case .symbol(let symbol):
        return ObjectIdentifier(symbol)
      case .object(let object as NativeBitset):
        return ObjectIdentifier(object.bitset)
      default:
        Issue.record("\(expr.type.description) has no identity")
        throw CocoaError(.featureUnsupported)
    }
  }

  // MARK: - Cycles

  @Test(arguments: [0, 1, 2])
  func vectorsCanContainThemselves(kind: Int) throws {
    let kinds: [Collection.Kind] = [.vector, .immutableVector, .array]
    let vector = self.vector(kind: kinds[kind])
    let expr = kind == 2 ? Expr.array(vector) : .vector(vector)
    vector.exprs = [expr, .makeNumber(1), .pair(.makeNumber(2), .pair(expr, .null))]
    let copy = try self.roundTrip(expr)
    let elements = try self.elements(copy)
    #expect(elements.count == 3 && elements[1] == .makeNumber(1))
    #expect(try self.object(copy) != self.object(expr))
    #expect(try self.object(elements[0]) == self.object(copy))
    guard case .pair(_, .pair(let inner, .null)) = elements[2] else {
      Issue.record("not a list")
      return
    }
    #expect(try self.object(inner) == self.object(copy))
    vector.exprs = []
  }

  @Test func hashTablesCanContainThemselves() throws {
    let table = HashTable(equiv: .equal)
    table.add(key: .makeString("self"), mapsTo: .table(table))
    let copy = try self.roundTrip(.table(table))
    guard case .table(let read) = copy else {
      Issue.record("not a hash table")
      return
    }
    #expect(read !== table && read.mutable && read.count == 1)
    guard case .pair(_, let value) = try #require(read.get(.makeString("self"))) else {
      Issue.record("no entry")
      return
    }
    #expect(try self.object(value) == self.object(copy))
    _ = table.clear()
  }

  /// An immutable table cannot be filled later, so the vector is what closes the cycle.
  @Test func immutableHashTablesCanBePartOfCycles() throws {
    let vector = self.vector()
    let mutable = HashTable(equiv: .eqv)
    mutable.add(key: .makeNumber(1), mapsTo: .vector(vector))
    vector.exprs = [.table(HashTable(copy: mutable, mutable: false))]
    let copy = try self.roundTrip(.vector(vector))
    guard case .table(let table) = try self.elements(copy)[0],
          case .pair(_, let value) = try #require(table.get(.makeNumber(1))) else {
      Issue.record("no entry")
      return
    }
    #expect(!table.mutable)
    #expect(try self.object(value) == self.object(copy))
    vector.exprs = []
  }

  /// Keys are found again, although they are filled after the table was created.
  @Test func keysCanBeVectors() throws {
    for isMutable in [true, false] {
      let table = HashTable(equiv: .equal)
      for number in 0..<300 {
        table.add(key: .vector(self.vector(.makeNumber(number), .makeString("x"))),
                  mapsTo: .makeNumber(number))
      }
      let copy = try self.roundTrip(.table(HashTable(copy: table, mutable: isMutable)))
      guard case .table(let read) = copy else {
        Issue.record("not a hash table")
        return
      }
      #expect(read.count == 300 && read.mutable == isMutable)
      for number in 0..<300 {
        let key = Expr.vector(self.vector(.makeNumber(number), .makeString("x")))
        #expect(read.get(key) == .pair(key, .makeNumber(number)))
      }
    }
  }

  // MARK: - Shared objects

  @Test func sharedObjectsStayShared() throws {
    let objects: [Expr] = [
      .vector(self.vector(.makeNumber(1))), .table(HashTable(equiv: .eq)), .makeString("a"),
      .bytes(ByteVector([1, 2])), .symbol(Symbol(uninterned: "g")),
      .object(NativeBitset(Bitset([1, 5])))
    ]
    for object in objects {
      let shared = try self.elements(self.roundTrip(.vector(self.vector(object, object))))
      #expect(try self.object(shared[0]) == self.object(shared[1]))
    }
    // Different objects stay different, even if they look the same
    let different = try self.elements(self.roundTrip(
      .vector(self.vector(.makeString("a"), .makeString("a")))))
    #expect(try self.object(different[0]) != self.object(different[1]))
  }

  private func typed(_ input: String) throws -> CellValue {
    guard case .value(let value, _) = try #require(try CellContent(input: input)) else {
      throw CancellationError()
    }
    return value
  }

  @Test func simpleValuesAreEqualIfTheirEncodingIs() throws {
    let inputs = ["1.5", "-1.5", "0.0", "-0.0", "1", "1.0", "true", "false", "text", "2026-01-02",
                  "2026-01-03", "2026-01-02T08:30:00", "2026-01-02T08:30:01",
                  "2026-01-02T08:30:00Z", "2026-01-02T08:30:00+01:00", "1/2", "@sym"]
    for left in inputs {
      for right in inputs {
        let (first, second) = (try self.typed(left), try self.typed(right))
        #expect((first == second) == (first.encoded == second.encoded), "\(left) and \(right)")
      }
    }
    #expect(try CellValue(copying: .flonum(.nan)) == CellValue(copying: .flonum(.nan)))
  }

  @Test func equalValuesHaveTheSameStructure() throws {
    let one = Expr.vector(self.vector(.makeNumber(1)))
    let other = Expr.vector(self.vector(.makeNumber(1)))
    let shared = try CellValue(copying: .pair(one, .pair(one, .null)))
    let different = try CellValue(copying: .pair(one, .pair(other, .null)))
    #expect(shared != different)
    #expect(shared == (try CellValue(copying: .pair(other, .pair(other, .null)))))
    #expect(shared.hashValue == different.hashValue)
    // The order in which entries were added does not matter
    let numbers = Array(0..<50)
    let tables = try [numbers, numbers.reversed()].map { numbers in
      let table = HashTable(equiv: .equal)
      for number in numbers {
        table.add(key: .makeNumber(number), mapsTo: .makeString("\(number)"))
      }
      return try CellValue(copying: .table(table))
    }
    #expect(tables[0] == tables[1])
    #expect(tables[0].encoded == tables[1].encoded)
  }

  /// Programs see what they change, but the document does not.
  @Test func programsGetCopies() throws {
    let vector = self.vector(.makeNumber(0))
    let value = try CellValue(copying: .pair(.vector(vector), .pair(.vector(vector), .null)))
    vector.exprs[0] = .makeNumber(5)
    guard case .pair(let first, .pair(let second, .null)) = value.expr(in: self.context) else {
      Issue.record("not a list")
      return
    }
    #expect(try self.elements(first)[0] == .makeNumber(0))
    #expect(try self.object(first) == self.object(second))
    guard case .pair(let again, _) = value.expr(in: self.context) else {
      Issue.record("not a list")
      return
    }
    #expect(try self.object(again) != self.object(first))
  }

  // MARK: - Bitsets

  @Test(arguments: [[], [0], [1, 5], [63], [64], [1, 1000]])
  func bitsets(numbers: [Int]) throws {
    let bitset = Bitset(numbers)
    let value = try CellValue(copying: .object(NativeBitset(bitset)))
    // Changes of the original and of the copies for programs do not matter
    bitset.add(7)
    for value in [value, try self.reread(value)] {
      for _ in 0..<2 {
        guard case .object(let object as NativeBitset) = value.expr(in: self.context) else {
          Issue.record("not a bitset")
          return
        }
        #expect(Array(object.bitset) == numbers)
        object.bitset.add(2000)
        #expect(Array(object.bitset) == numbers + [2000])
      }
    }
    #expect(try self.reread(value) == value)
    #expect(value.input == nil)
    #expect(value != (try CellValue(copying: .object(NativeBitset(bitset)))))
  }

  @Test func bitsetsCanBeKeys() throws {
    let table = HashTable(equiv: .equal)
    for number in 0..<100 {
      table.add(key: .object(NativeBitset(Bitset([number]))), mapsTo: .makeNumber(number))
    }
    guard case .table(let copy) = try self.roundTrip(.table(table)) else {
      Issue.record("not a hash table")
      return
    }
    for number in 0..<100 {
      let key = Expr.object(NativeBitset(Bitset([number])))
      #expect(copy.get(key) == .pair(key, .makeNumber(number)))
    }
  }

  // MARK: - Long lists

  /// Runs `body` on a thread with a stack as small as that of the background threads on which
  /// documents are read.
  private func onSmallStack(_ body: @escaping @Sendable () throws -> Bool) async throws -> Bool {
    return try await withCheckedThrowingContinuation { continuation in
      let thread = Thread {
        continuation.resume(with: Result { try body() })
      }
      thread.stackSize = 512 * 1024
      thread.start()
    }
  }

  /// A message with a list of `count` numbers, followed by `last` if there is one
  nonisolated private static func list(_ count: Int, last: ProtoValue? = nil) -> ProtoValue {
    var elements = (0..<count).map { number in ProtoValue.with { $0.integer = Int64(number) } }
    if let last {
      elements.append(last)
    }
    return .with { $0.list.elements = elements }
  }

  /// Swift frees lists recursively, which must not overflow the stack.
  @Test(arguments: 0..<5)
  func longLists(kind: Int) async throws {
    let isSame = try await self.onSmallStack {
      let list = CellValueTests.list(100_000)
      var message = ProtoLiteral()
      switch kind {
        case 0:
          message.value = list
        case 1:
          // Nested lists
          message.value = CellValueTests.list(20_000, last: CellValueTests.list(5, last: list))
        case 2:
          message.value.tagged = .with {
            $0.tag = list
            $0.value = list
          }
        case 3:
          // A vector that contains itself, too
          message.value.object = 0
          message.objects = [.with {
            $0.vector.elements = [list, .with { $0.object = 0 }]
          }]
        default:
          message.value.object = 0
          message.objects = [.with {
            $0.hashTable.isImmutable = true
            $0.hashTable.entries = [.with {
              $0.key.integer = 1
              $0.value = list
            }]
          }]
      }
      let value = try CellValue(message)
      let copy = try CellValue(ProtoLiteral(reading: value.encoded))
      return value == copy && value.message == message
    }
    #expect(isSame)
  }

  /// What was created before an error is freed, too.
  @Test func longListsWithErrors() async throws {
    let isRejected = try await self.onSmallStack {
      let list = CellValueTests.list(100_000)
      // An unknown kind of value, which cannot be decoded, and a list that is nested too deeply,
      // which cannot be copied
      var nested = CellValueTests.list(1)
      for _ in 0..<(CellValue.maxDepth + 10) {
        nested = CellValueTests.list(1, last: nested)
      }
      for last in [ProtoValue(), nested] {
        for elements in [[list, last], [CellValueTests.list(100_000, last: last)]] {
          var message = ProtoLiteral()
          message.value.list.elements = elements
          if (try? CellValue(message)) != nil {
            return false
          }
        }
      }
      return true
    }
    #expect(isRejected)
  }

  @Test func longListsCanBeTyped() async throws {
    let isSame = try await self.onSmallStack {
      let input = "@(" + (0..<10_000).map { "\($0)" }.joined(separator: " ") + ")"
      guard case .value(let value, let typed) = try CellContent(input: input) else {
        return false
      }
      return typed == input && value.message.value == CellValueTests.list(10_000)
    }
    #expect(isSame)
  }

  // MARK: - Limits

  @Test func containersCanBeNestedDeeply() throws {
    var expr = Expr.null
    for number in 0..<2_000 {
      expr = .vector(self.vector(.makeNumber(number), expr))
    }
    let value = try CellValue(copying: expr)
    #expect(try self.reread(value) == value)
    #expect(value.text == "#<vector>")
    #expect(value.input == nil)
  }

  @Test func valuesThatCannotBeStored() throws {
    var nested = Expr.null
    for _ in 0..<200 {
      nested = .pair(nested, .null)
    }
    #expect(throws: CellValue.ValueError.tooDeep) {
      try CellValue(copying: nested)
    }
    let long = Expr.vector(Collection(kind: .vector, count: CellValue.maxCount + 1))
    #expect(throws: CellValue.ValueError.tooLarge) {
      try CellValue(copying: long)
    }
    #expect(throws: CellValue.ValueError.self) {
      try CellValue(copying: .env(self.context.environment))
    }
  }

  @Test func damagedValuesAreRejected() throws {
    // The last one stays empty
    var messages = Array(repeating: ProtoLiteral(), count: 4)
    // A reference to a missing object, an object without content, a table that only contains
    // itself and cannot be created, and an unknown kind of value
    messages[0].value.object = 1
    messages[0].objects = [.with { $0.string = "x" }]
    messages[1].value.object = 0
    messages[1].objects = [ProtoObject()]
    messages[2].value.object = 0
    messages[2].objects = [.with {
      $0.hashTable.isImmutable = true
      $0.hashTable.entries = [.with {
        $0.key.integer = 1
        $0.value.object = 0
      }]
    }]
    for message in messages {
      #expect(throws: (any Error).self) {
        try CellValue(message)
      }
    }
  }
}
