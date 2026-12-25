//
//  JSON.swift
//  LispSheets
//

import Foundation

///
/// A JSON value. In contrast to `JSONSerialization` and `Codable`, it keeps the order of the
/// members of objects and the text of numbers, so that content which this version of the app
/// does not know is written back as it was read, and unchanged content gives the same bytes.
///
nonisolated enum JSONValue: Hashable, Sendable {
  case null
  case bool(Bool)
  case number(String)
  case string(String)
  case array([JSONValue])
  case object(JSONObject)

  init(_ int: Int) {
    self = .number(String(int))
  }

  /// Numbers without a fraction are written without a decimal point. JSON has no infinite
  /// numbers; they become null.
  init(_ double: Double) {
    if !double.isFinite {
      self = .null
    } else if let int = Int(exactly: double) {
      self = .number(String(int))
    } else {
      self = .number(String(double))
    }
  }

  var string: String? {
    guard case .string(let value) = self else {
      return nil
    }
    return value
  }

  var bool: Bool? {
    guard case .bool(let value) = self else {
      return nil
    }
    return value
  }

  var int: Int? {
    guard case .number(let text) = self else {
      return nil
    }
    return Int(text)
  }

  var double: Double? {
    guard case .number(let text) = self, let value = Double(text), value.isFinite else {
      return nil
    }
    return value
  }

  var array: [JSONValue]? {
    guard case .array(let value) = self else {
      return nil
    }
    return value
  }

  var object: JSONObject? {
    guard case .object(let value) = self else {
      return nil
    }
    return value
  }
}

///
/// The members of a JSON object in their order. Setting a new key appends it.
///
nonisolated struct JSONObject: Hashable, Sendable, ExpressibleByDictionaryLiteral {

  nonisolated struct Member: Hashable, Sendable {
    let key: String
    var value: JSONValue
  }

  private(set) var members: [Member]

  init() {
    self.members = []
  }

  init(dictionaryLiteral elements: (String, JSONValue)...) {
    self.members = elements.map { Member(key: $0.0, value: $0.1) }
  }

  /// Objects with many members are created with this initializer, which does not search for
  /// earlier members with the same key.
  init(uniqueMembers members: [Member]) {
    self.members = members
  }

  var isEmpty: Bool {
    return self.members.isEmpty
  }

  subscript(key: String) -> JSONValue? {
    get {
      return self.members.first { $0.key == key }?.value
    }
    set {
      let index = self.members.firstIndex { $0.key == key }
      if let index, let newValue {
        self.members[index].value = newValue
      } else if let index {
        self.members.remove(at: index)
      } else if let newValue {
        self.members.append(Member(key: key, value: newValue))
      }
    }
  }

  /// Removes and returns the value for `key`. What is left in the end is unknown content.
  mutating func take(_ key: String) -> JSONValue? {
    guard let index = self.members.firstIndex(where: { $0.key == key }) else {
      return nil
    }
    return self.members.remove(at: index).value
  }

  /// Removes and returns the value for `key` converted by `convert`. A value that cannot be
  /// converted stays in the object, so that it is kept as unknown content.
  mutating func take<T>(_ key: String, _ convert: (JSONValue) -> T?) -> T? {
    guard let value = self[key], let result = convert(value) else {
      return nil
    }
    self[key] = nil
    return result
  }

  /// Like `take`, but throws an error if the value is missing or cannot be converted.
  mutating func require<T>(_ key: String, _ convert: (JSONValue) -> T?) throws -> T {
    guard let value = self.take(key) else {
      throw JSONError("“\(key)” is missing")
    }
    guard let result = convert(value) else {
      throw JSONError("“\(key)” has an unexpected value")
    }
    return result
  }

  /// Adds the members of `other` whose keys are not used yet.
  mutating func addUnknown(_ other: JSONObject) {
    for member in other.members where self[member.key] == nil {
      self.members.append(member)
    }
  }
}

nonisolated struct JSONError: LocalizedError, Hashable {
  let message: String

  init(_ message: String) {
    self.message = message
  }

  var errorDescription: String? {
    return self.message
  }
}

// MARK: - Writing

nonisolated extension JSONValue {

  /// The value on a single line
  var compactText: String {
    var out = ""
    self.write(to: &out, indent: nil)
    return out
  }

  /// The value with one member or element per line, and a line end after the value
  var prettyText: String {
    var out = ""
    self.write(to: &out, indent: 0)
    return out + "\n"
  }

  private func write(to out: inout String, indent: Int?) {
    switch self {
      case .null:
        out += "null"
      case .bool(let value):
        out += value ? "true" : "false"
      case .number(let text):
        out += text
      case .string(let value):
        JSONValue.write(value, to: &out)
      case .array(let values):
        JSONValue.write(values, "[", "]", to: &out, indent: indent) { value, out, indent in
          value.write(to: &out, indent: indent)
        }
      case .object(let object):
        JSONValue.write(object.members, "{", "}", to: &out, indent: indent) { member, out, indent in
          JSONValue.write(member.key, to: &out)
          out += indent == nil ? ":" : ": "
          member.value.write(to: &out, indent: indent)
        }
    }
  }

  private static func write<T>(_ items: [T],
                               _ open: String,
                               _ close: String,
                               to out: inout String,
                               indent: Int?,
                               item: (T, inout String, Int?) -> Void) {
    out += open
    let inner = indent.map { $0 + 2 }
    for (i, value) in items.enumerated() {
      if i > 0 {
        out += ","
      }
      if let inner {
        out += "\n" + String(repeating: " ", count: inner)
      }
      item(value, &out, inner)
    }
    if let indent, !items.isEmpty {
      out += "\n" + String(repeating: " ", count: indent)
    }
    out += close
  }

  private static func write(_ string: String, to out: inout String) {
    out += "\""
    for scalar in string.unicodeScalars {
      switch scalar {
        case "\"":
          out += "\\\""
        case "\\":
          out += "\\\\"
        case "\n":
          out += "\\n"
        case "\r":
          out += "\\r"
        case "\t":
          out += "\\t"
        // U+2028 and U+2029 are escaped since some tools treat them as line ends
        case "\u{0}"..."\u{1F}", "\u{7F}", "\u{2028}", "\u{2029}":
          let hex = String(scalar.value, radix: 16)
          out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
        default:
          out.unicodeScalars.append(scalar)
      }
    }
    out += "\""
  }
}

// MARK: - Reading

nonisolated extension JSONValue {

  /// Parses UTF-8 encoded JSON text, which must contain a single value.
  init(parsing data: some Sequence<UInt8>) throws {
    var parser = JSONParser(data)
    self = try parser.parse()
  }
}

nonisolated private struct JSONParser {

  /// Limits the recursion, so that a manipulated file cannot exhaust the stack
  private static let maxDepth = 100

  private let bytes: [UInt8]
  private var pos = 0

  init(_ data: some Sequence<UInt8>) {
    self.bytes = Array(data)
  }

  mutating func parse() throws -> JSONValue {
    let value = try self.value(depth: 0)
    self.skipSpace()
    guard self.pos == self.bytes.count else {
      throw self.error("unexpected text after the value")
    }
    return value
  }

  private func error(_ message: String) -> JSONError {
    let line = self.bytes[..<min(self.pos, self.bytes.count)].count { $0 == UInt8(ascii: "\n") }
    return JSONError("\(message) (line \(line + 1))")
  }

  private var current: UInt8? {
    return self.pos < self.bytes.count ? self.bytes[self.pos] : nil
  }

  private mutating func skipSpace() {
    while let byte = self.current, byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 {
      self.pos += 1
    }
  }

  private mutating func skip(_ char: Unicode.Scalar) -> Bool {
    guard self.current == UInt8(ascii: char) else {
      return false
    }
    self.pos += 1
    return true
  }

  private mutating func expect(_ char: Unicode.Scalar) throws {
    guard self.skip(char) else {
      throw self.error("“\(char)” expected")
    }
  }

  private mutating func value(depth: Int) throws -> JSONValue {
    guard depth < JSONParser.maxDepth else {
      throw self.error("too many nested values")
    }
    self.skipSpace()
    switch self.current {
      case UInt8(ascii: "{"):
        return .object(try self.object(depth: depth))
      case UInt8(ascii: "["):
        return .array(try self.array(depth: depth))
      case UInt8(ascii: "\""):
        return .string(try self.string())
      case UInt8(ascii: "t"):
        return try self.literal("true", .bool(true))
      case UInt8(ascii: "f"):
        return try self.literal("false", .bool(false))
      case UInt8(ascii: "n"):
        return try self.literal("null", .null)
      default:
        return .number(try self.number())
    }
  }

  private mutating func literal(_ text: String, _ value: JSONValue) throws -> JSONValue {
    guard self.bytes[self.pos...].starts(with: text.utf8) else {
      throw self.error("value expected")
    }
    self.pos += text.utf8.count
    return value
  }

  private mutating func object(depth: Int) throws -> JSONObject {
    try self.expect("{")
    self.skipSpace()
    if self.skip("}") {
      return JSONObject()
    }
    var members: [JSONObject.Member] = []
    var keys: Set<String> = []
    repeat {
      self.skipSpace()
      let key = try self.string()
      guard keys.insert(key).inserted else {
        throw self.error("“\(key)” occurs twice")
      }
      self.skipSpace()
      try self.expect(":")
      members.append(JSONObject.Member(key: key, value: try self.value(depth: depth + 1)))
      self.skipSpace()
    } while self.skip(",")
    try self.expect("}")
    return JSONObject(uniqueMembers: members)
  }

  private mutating func array(depth: Int) throws -> [JSONValue] {
    try self.expect("[")
    self.skipSpace()
    if self.skip("]") {
      return []
    }
    var values: [JSONValue] = []
    repeat {
      values.append(try self.value(depth: depth + 1))
      self.skipSpace()
    } while self.skip(",")
    try self.expect("]")
    return values
  }

  private mutating func digits() throws {
    let start = self.pos
    while let byte = self.current, UInt8(ascii: "0")...UInt8(ascii: "9") ~= byte {
      self.pos += 1
    }
    guard self.pos > start else {
      throw self.error("value expected")
    }
  }

  private mutating func number() throws -> String {
    let start = self.pos
    _ = self.skip("-")
    if !self.skip("0") {
      try self.digits()
    }
    if self.skip(".") {
      try self.digits()
    }
    if self.skip("e") || self.skip("E") {
      if !self.skip("+") {
        _ = self.skip("-")
      }
      try self.digits()
    }
    return String(decoding: self.bytes[start..<self.pos], as: UTF8.self)
  }

  private mutating func string() throws -> String {
    try self.expect("\"")
    var result: [UInt8] = []
    while true {
      let start = self.pos
      while let byte = self.current, byte != UInt8(ascii: "\""), byte != UInt8(ascii: "\\"),
            byte >= 0x20 {
        self.pos += 1
      }
      result.append(contentsOf: self.bytes[start..<self.pos])
      if self.skip("\"") {
        guard let string = String(validating: result, as: UTF8.self) else {
          throw self.error("the text is not UTF-8 encoded")
        }
        return string
      }
      guard self.skip("\\") else {
        throw self.error("a string does not end")
      }
      result.append(contentsOf: String(try self.escape()).utf8)
    }
  }

  private mutating func escape() throws -> Unicode.Scalar {
    let char = self.current
    self.pos += 1
    switch char {
      case UInt8(ascii: "\""):
        return "\""
      case UInt8(ascii: "\\"):
        return "\\"
      case UInt8(ascii: "/"):
        return "/"
      case UInt8(ascii: "b"):
        return "\u{8}"
      case UInt8(ascii: "f"):
        return "\u{C}"
      case UInt8(ascii: "n"):
        return "\n"
      case UInt8(ascii: "r"):
        return "\r"
      case UInt8(ascii: "t"):
        return "\t"
      case UInt8(ascii: "u"):
        let unit = try self.hexUnit()
        if let scalar = Unicode.Scalar(unit) {
          return scalar
        }
        // The first half of a surrogate pair
        guard 0xD800...0xDBFF ~= unit, self.skip("\\"), self.skip("u") else {
          throw self.error("invalid character in a string")
        }
        let low = try self.hexUnit()
        guard 0xDC00...0xDFFF ~= low,
              let scalar = Unicode.Scalar(0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)) else {
          throw self.error("invalid character in a string")
        }
        return scalar
      default:
        throw self.error("invalid escape in a string")
    }
  }

  private mutating func hexUnit() throws -> UInt32 {
    var unit: UInt32 = 0
    for _ in 0..<4 {
      guard let byte = self.current,
            let digit = Character(Unicode.Scalar(byte)).hexDigitValue else {
        throw self.error("invalid escape in a string")
      }
      unit = unit * 16 + UInt32(digit)
      self.pos += 1
    }
    return unit
  }
}
