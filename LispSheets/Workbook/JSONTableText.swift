//
//  JSONTableText.swift
//  LispSheets
//

import Foundation

///
/// A JSON file with an array of objects, and the places of these objects, so that an edit only
/// replaces the bytes of the changed values. The file was read before, so it is valid.
///
nonisolated struct JSONTableText: Sendable {

  /// A key of an object with its value
  nonisolated struct Member: Sendable {
    let key: String
    /// The bytes of the key with its quotes
    let keyRange: Range<Int>
    let value: Range<Int>
  }

  /// The characters between the parts of an object
  private nonisolated struct Style {
    var open: [UInt8] = []
    var colon = Array(": ".utf8)
    var separator = Array(", ".utf8)
    var close: [UInt8] = []
  }

  private let bytes: [UInt8]
  /// The bytes of the objects with their braces
  private let objects: [Range<Int>]
  /// The bytes between the brackets of the array
  private let content: Range<Int>

  init(_ data: Data) throws {
    let bytes = [UInt8](data)
    // The app can also read other encodings, in which ASCII characters have a zero byte
    guard String(validating: bytes, as: UTF8.self) != nil, !bytes.contains(0) else {
      throw TableError("The file is not UTF-8 encoded.")
    }
    var objects: [Range<Int>] = []
    let content = bytes.withUnsafeBufferPointer { buffer -> Range<Int>? in
      var scanner = JSONScanner(buffer, at: buffer.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0)
      scanner.skipSpace()
      guard scanner.skip("[") else {
        return nil
      }
      let start = scanner.index
      scanner.skipSpace()
      while !scanner.isAt("]") {
        guard let value = scanner.value() else {
          return nil
        }
        objects.append(value)
        scanner.skipSpace()
        if scanner.skip(",") {
          scanner.skipSpace()
        } else if !scanner.isAt("]") {
          return nil
        }
      }
      return start..<scanner.index
    }
    guard let content else {
      throw TableError("The file has to contain an array of objects.")
    }
    self.bytes = bytes
    self.objects = objects
    self.content = content
  }

  // MARK: - Reading

  func members(ofObject index: Int) -> [Member] {
    return self.bytes.withUnsafeBufferPointer { buffer in
      var scanner = JSONScanner(buffer, at: self.objects[index].lowerBound)
      var members: [Member] = []
      guard scanner.skip("{") else {
        return members
      }
      scanner.skipSpace()
      while !scanner.isAt("}"), let keyRange = scanner.value() {
        let key = JSONTableText.string(buffer[keyRange])
        scanner.skipSpace()
        guard scanner.skip(":") else {
          return members
        }
        scanner.skipSpace()
        guard let value = scanner.value() else {
          return members
        }
        members.append(Member(key: key, keyRange: keyRange, value: value))
        scanner.skipSpace()
        if scanner.skip(",") {
          scanner.skipSpace()
        }
      }
      return members
    }
  }

  /// Returns what the file contains for a value, e.g. `"a\n"` or `1e3`; nil if there is no such key.
  func literal(object: Int, key: String) -> [UInt8]? {
    return self.members(ofObject: object).last { $0.key == key }.map { Array(self.bytes[$0.value]) }
  }

  private static func string(_ literal: Slice<UnsafeBufferPointer<UInt8>>) -> String {
    let content = literal.dropFirst().dropLast()
    return content.contains(UInt8(ascii: "\\")) ? JSONTableText.string(Array(literal)) ?? "" :
      String(decoding: content, as: UTF8.self)
  }

  /// Returns the text of a literal; nil if it is no string.
  static func string(_ literal: [UInt8]) -> String? {
    return (try? JSONSerialization.jsonObject(with: Data(literal),
                                              options: .fragmentsAllowed)) as? String
  }

  /// Returns the literal for a text. Only what JSON requires is escaped.
  static func literal(_ text: String) -> [UInt8] {
    var result = [UInt8(ascii: "\"")]
    for byte in text.utf8 {
      switch byte {
        case UInt8(ascii: "\""), UInt8(ascii: "\\"):
          result.append(contentsOf: [UInt8(ascii: "\\"), byte])
        case UInt8(ascii: "\n"):
          result.append(contentsOf: "\\n".utf8)
        case UInt8(ascii: "\r"):
          result.append(contentsOf: "\\r".utf8)
        case UInt8(ascii: "\t"):
          result.append(contentsOf: "\\t".utf8)
        case 0..<0x20:
          result.append(contentsOf: String(format: "\\u%04x", Int(byte)).utf8)
        default:
          result.append(byte)
      }
    }
    result.append(UInt8(ascii: "\""))
    return result
  }

  /// Is `text` a number as JSON writes it? For example, `+1` and `.5` are not.
  static func isNumber(_ text: String) -> Bool {
    return text.wholeMatch(of: /-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?/) != nil
  }

  // MARK: - Writing

  private func style(ofObject index: Int) -> Style? {
    let members = self.members(ofObject: index)
    guard let first = members.first, let last = members.last else {
      return nil
    }
    let object = self.objects[index]
    var style = Style()
    style.open = Array(self.bytes[(object.lowerBound + 1)..<first.keyRange.lowerBound])
    style.colon = Array(self.bytes[first.keyRange.upperBound..<first.value.lowerBound])
    style.close = Array(self.bytes[last.value.upperBound..<(object.upperBound - 1)])
    if members.count > 1 {
      style.separator = Array(
        self.bytes[first.value.upperBound..<members[1].keyRange.lowerBound])
    } else if style.open.contains(UInt8(ascii: "\n")) {
      style.separator = [UInt8(ascii: ",")] + style.open
    } else if style.colon.count == 1 {
      style.separator = [UInt8(ascii: ",")]
    }
    return style
  }

  /// The style for an object without members, and for new ones
  private var commonStyle: Style {
    return self.objects.indices.reversed().lazy.compactMap { self.style(ofObject: $0) }.first ??
      Style()
  }

  /// Returns the keys that are before `key` in an object that is near the given one.
  private func keys(before key: String, near index: Int) -> [String]? {
    for distance in 1...100 {
      for other in [index - distance, index + distance] where self.objects.indices.contains(other) {
        let keys = self.members(ofObject: other).map(\.key)
        if let position = keys.firstIndex(of: key) {
          return Array(keys[..<position])
        }
      }
    }
    return nil
  }

  /// Returns a patch that changes the values of keys, by the positions of their objects, and adds
  /// objects behind the last one. Keys that an object does not have are added in the order of other
  /// objects.
  func patch(_ literals: [Int: [(key: String, literal: [UInt8])]],
             adding newObjects: [[(key: String, literal: [UInt8])]] = []) throws -> DataPatch {
    var patch = DataPatch()
    for (index, literals) in literals.sorted(by: { $0.key < $1.key }) {
      for (range, bytes) in try self.replacements(literals, inObject: index) {
        patch.replace(range, with: bytes)
      }
    }
    guard !newObjects.isEmpty else {
      return patch
    }
    let style = self.commonStyle
    let order = self.objects.isEmpty ? [] : self.members(ofObject: self.objects.count - 1)
      .map(\.key)
    let objects = newObjects.map { members in
      let sorted = order.compactMap { key in members.first { $0.key == key } } +
        members.filter { !order.contains($0.key) }
      return self.object(sorted, style)
    }
    guard let last = self.objects.last else {
      let text = objects.joined(separator: Array(",\n  ".utf8))
      patch.replace(self.content, with: Array("\n  ".utf8) + text + [UInt8(ascii: "\n")])
      return patch
    }
    let separator: [UInt8]
    if self.objects.count > 1 {
      separator = Array(
        self.bytes[self.objects[self.objects.count - 2].upperBound..<last.lowerBound])
    } else {
      separator = [UInt8(ascii: ",")] + self.bytes[self.content.lowerBound..<last.lowerBound]
    }
    patch.insert(objects.flatMap { separator + $0 }, at: last.upperBound)
    return patch
  }

  private func object(_ members: [(key: String, literal: [UInt8])], _ style: Style) -> [UInt8] {
    let members = members.map { JSONTableText.literal($0.key) + style.colon + $0.literal }
    return [UInt8(ascii: "{")] + style.open + members.joined(separator: style.separator) +
      style.close + [UInt8(ascii: "}")]
  }

  private func replacements(_ literals: [(key: String, literal: [UInt8])],
                            inObject index: Int) throws -> [(Range<Int>, [UInt8])] {
    let members = self.members(ofObject: index)
    var replacements: [(range: Range<Int>, bytes: [UInt8])] = []
    var added: [(key: String, literal: [UInt8])] = []
    for (key, literal) in literals {
      let found = members.filter { $0.key == key }
      guard found.count <= 1 else {
        throw TableError("An object of the file has the key “\(key)” twice.")
      }
      if let member = found.first {
        replacements.append((member.value, literal))
      } else {
        added.append((key, literal))
      }
    }
    guard !added.isEmpty else {
      return replacements.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }
    guard let style = self.style(ofObject: index) else {
      return [(self.objects[index], self.object(added, self.commonStyle))]
    }
    // The position behind which each key is added; -1 for the start of the object
    var insertions: [Int: [UInt8]] = [:]
    for (key, literal) in added {
      let previous = self.keys(before: key, near: index)
      let position = previous.map { previous in
        members.lastIndex { previous.contains($0.key) } ?? -1
      } ?? members.count - 1
      let member = JSONTableText.literal(key) + style.colon + literal
      insertions[position, default: []] += position < 0 ? member + style.separator :
        style.separator + member
    }
    for (position, bytes) in insertions {
      let place = position < 0 ? members[0].keyRange.lowerBound : members[position].value.upperBound
      replacements.append((place..<place, bytes))
    }
    return replacements.sorted {
      ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound)
    }
  }

  /// Returns a patch that removes objects with the commas and spaces that separate them.
  func patch(removing indices: Set<Int>) -> DataPatch {
    var patch = DataPatch()
    guard indices.count < self.objects.count else {
      patch.remove(self.content)
      return patch
    }
    var index = 0
    while index < self.objects.count {
      guard indices.contains(index) else {
        index += 1
        continue
      }
      let first = index
      while index < self.objects.count && indices.contains(index) {
        index += 1
      }
      if index < self.objects.count {
        patch.remove(self.objects[first].lowerBound..<self.objects[index].lowerBound)
      } else {
        patch.remove(self.objects[first - 1].upperBound..<self.objects[index - 1].upperBound)
      }
    }
    return patch
  }
}

///
/// Finds the ends of the values in a valid JSON file
///
private nonisolated struct JSONScanner {
  private let bytes: UnsafeBufferPointer<UInt8>
  private(set) var index: Int

  init(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int) {
    self.bytes = bytes
    self.index = index
  }

  func isAt(_ character: Unicode.Scalar) -> Bool {
    return self.index < self.bytes.count && self.bytes[self.index] == UInt8(ascii: character)
  }

  mutating func skip(_ character: Unicode.Scalar) -> Bool {
    if self.isAt(character) {
      self.index += 1
      return true
    }
    return false
  }

  mutating func skipSpace() {
    while self.index < self.bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(self.bytes[self.index]) {
      self.index += 1
    }
  }

  private mutating func skipString() {
    self.index += 1
    while self.index < self.bytes.count {
      let byte = self.bytes[self.index]
      self.index += byte == UInt8(ascii: "\\") ? 2 : 1
      if byte == UInt8(ascii: "\"") {
        return
      }
    }
  }

  /// Skips a value and returns its bytes, or nil at the end of the file.
  mutating func value() -> Range<Int>? {
    let start = self.index
    var depth = 0
    while self.index < self.bytes.count {
      switch self.bytes[self.index] {
        case UInt8(ascii: "\""):
          self.skipString()
        case UInt8(ascii: "{"), UInt8(ascii: "["):
          depth += 1
          self.index += 1
          continue
        case UInt8(ascii: "}"), UInt8(ascii: "]"):
          guard depth > 0 else {
            return nil
          }
          depth -= 1
          self.index += 1
        case 0x20, 0x0A, 0x0D, 0x09, UInt8(ascii: ","), UInt8(ascii: ":"):
          guard depth > 0 else {
            return nil
          }
          self.index += 1
          continue
        default:
          // A number or a constant
          while self.index < self.bytes.count, ![
            0x20, 0x0A, 0x0D, 0x09, UInt8(ascii: ","), UInt8(ascii: "}"), UInt8(ascii: "]")
          ].contains(self.bytes[self.index]) {
            self.index += 1
          }
      }
      if depth == 0 {
        return min(self.index, self.bytes.count) > start ?
          start..<min(self.index, self.bytes.count) : nil
      }
    }
    return nil
  }
}
