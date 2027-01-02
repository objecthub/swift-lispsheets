//
//  DelimitedText.swift
//  LispSheets
//

import Foundation

///
/// A CSV or TSV file with the places of its records and fields, so that an edit only replaces the
/// bytes of the changed fields. Fields in quotes can contain delimiters and line breaks, and `""`
/// for a quote. Empty lines are no records.
///
nonisolated struct DelimitedText: Sendable {

  private static let quote = UInt8(ascii: "\"")
  private static let newline = UInt8(ascii: "\n")
  private static let carriageReturn = UInt8(ascii: "\r")

  private let bytes: [UInt8]
  private let delimiter: [UInt8]

  /// Does the delimiter consist of several characters of Unicode? Then, the end of a field and the
  /// delimiter can look like another delimiter.
  private let delimiterScalars: Set<Unicode.Scalar>

  /// Where the text starts, behind a byte order mark
  private let start: Int

  /// The bytes of all fields, including their quotes
  private var fields: [Range<Int>] = []

  /// The position of the first field of each record, and the number of all fields
  private var firstFields = [0]

  /// Where each record ends, including its line end
  private var ends: [Int] = []

  /// Finds at most `maxCount` records.
  init(_ data: Data, delimiter: String, maxCount: Int = .max) throws {
    try TableReader.checkDelimiter(delimiter)
    let bytes = [UInt8](data)
    guard String(validating: bytes, as: UTF8.self) != nil else {
      throw TableError("The file is not UTF-8 encoded.")
    }
    self.bytes = bytes
    self.delimiter = Array(delimiter.utf8)
    let scalars = delimiter.unicodeScalars
    self.delimiterScalars = scalars.count > 1 ? Set(scalars) : []
    self.start = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
    try self.scan(maxCount)
  }

  private mutating func scan(_ maxCount: Int) throws {
    let (quote, newline) = (DelimitedText.quote, DelimitedText.newline)
    let carriageReturn = DelimitedText.carriageReturn
    let (first, length) = (self.delimiter[0], self.delimiter.count)
    var fields: [Range<Int>] = []
    var firstFields = [0]
    var ends: [Int] = []
    try self.bytes.withUnsafeBufferPointer { bytes in
      try self.delimiter.withUnsafeBufferPointer { delimiter in
        let count = bytes.count
        func isDelimiter(at index: Int) -> Bool {
          guard index + length <= count else {
            return false
          }
          for offset in 1..<length where bytes[index + offset] != delimiter[offset] {
            return false
          }
          return true
        }
        var index = self.start
        while index < count && ends.count < maxCount {
          if bytes[index] == newline || bytes[index] == carriageReturn {
            // An empty line
            index += 1
            continue
          }
          var hasMore = true
          while hasMore {
            let start = index
            if index < count && bytes[index] == quote {
              index += 1
              while true {
                guard index < count else {
                  throw TableError("Row \(ends.count + 1) has a quote that is not closed.")
                }
                if bytes[index] != quote {
                  index += 1
                } else if index + 1 < count && bytes[index + 1] == quote {
                  index += 2
                } else {
                  index += 1
                  break
                }
              }
            }
            hasMore = false
            while index < count {
              let byte = bytes[index]
              if byte == first && (length == 1 || isDelimiter(at: index)) {
                hasMore = true
                break
              } else if byte == newline || byte == carriageReturn {
                break
              }
              index += 1
            }
            fields.append(start..<index)
            if hasMore {
              index += length
            }
          }
          if index < count {
            index += bytes[index] == carriageReturn && index + 1 < count &&
              bytes[index + 1] == newline ? 2 : 1
          }
          firstFields.append(fields.count)
          ends.append(index)
        }
      }
    }
    self.fields = fields
    self.firstFields = firstFields
    self.ends = ends
  }

  // MARK: - Reading

  var recordCount: Int {
    return self.ends.count
  }

  func fieldCount(ofRecord record: Int) -> Int {
    return self.firstFields[record + 1] - self.firstFields[record]
  }

  /// The number of fields of the longest record
  var maxFieldCount: Int {
    return (0..<self.recordCount).lazy.map { self.fieldCount(ofRecord: $0) }.max() ?? 0
  }

  private func range(_ record: Int, _ field: Int) -> Range<Int> {
    return self.fields[self.firstFields[record] + field]
  }

  private func isQuoted(_ range: Range<Int>) -> Bool {
    return !range.isEmpty && self.bytes[range.lowerBound] == DelimitedText.quote
  }

  /// The text of a field without its quotes; empty if the record is too short
  func text(record: Int, field: Int) -> String {
    guard field < self.fieldCount(ofRecord: record) else {
      return ""
    }
    let range = self.range(record, field)
    guard self.isQuoted(range) else {
      return self.bytes.withUnsafeBufferPointer {
        String(decoding: UnsafeBufferPointer(rebasing: $0[range]), as: UTF8.self)
      }
    }
    var result: [UInt8] = []
    result.reserveCapacity(range.count)
    var index = range.lowerBound + 1
    while self.bytes[index] != DelimitedText.quote ||
            index + 1 < range.upperBound && self.bytes[index + 1] == DelimitedText.quote {
      result.append(self.bytes[index])
      index += self.bytes[index] == DelimitedText.quote ? 2 : 1
    }
    // What follows the quotes also belongs to the field
    result.append(contentsOf: self.bytes[(index + 1)..<range.upperBound])
    return String(decoding: result, as: UTF8.self)
  }

  func texts(ofRecord record: Int) -> [String] {
    return (0..<self.fieldCount(ofRecord: record)).map { self.text(record: record, field: $0) }
  }

  // MARK: - Writing

  /// Returns a field with quotes if it needs them: for delimiters, quotes, line breaks, and spaces
  /// at its ends, which other apps could remove.
  private func encoded(_ text: String, isQuoted: Bool = false) -> [UInt8] {
    let bytes = Array(text.utf8)
    let isSpace = { (byte: UInt8?) in byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") }
    guard isQuoted || isSpace(bytes.first) || isSpace(bytes.last) || bytes.contains(where: {
      $0 == DelimitedText.quote || $0 == DelimitedText.newline || $0 == DelimitedText.carriageReturn
    }) || self.containsDelimiter(bytes) ||
      text.unicodeScalars.contains(where: self.delimiterScalars.contains) else {
      return bytes
    }
    var result = [DelimitedText.quote]
    for byte in bytes {
      result.append(byte)
      if byte == DelimitedText.quote {
        result.append(byte)
      }
    }
    result.append(DelimitedText.quote)
    return result
  }

  private func containsDelimiter(_ bytes: [UInt8]) -> Bool {
    return bytes.indices.contains {
      bytes[$0] == self.delimiter[0] && bytes[$0...].starts(with: self.delimiter)
    }
  }

  /// Returns a record without its line end. It must not be an empty line.
  private func record(_ texts: [String]) -> [UInt8] {
    let bytes = Array(texts.map { self.encoded($0) }.joined(separator: self.delimiter))
    return bytes.isEmpty ? self.encoded("", isQuoted: true) : bytes
  }

  private func lineEnd(ofRecord record: Int) -> ArraySlice<UInt8> {
    return self.bytes[self.fields[self.firstFields[record + 1] - 1].upperBound..<self.ends[record]]
  }

  /// What ends the lines of the file, as the last one
  private var lineEnd: [UInt8] {
    for record in (0..<self.recordCount).reversed() {
      let end = self.lineEnd(ofRecord: record)
      if !end.isEmpty {
        return Array(end)
      }
    }
    return [DelimitedText.newline]
  }

  /// Returns a patch that changes fields, by their records and positions, and adds records behind
  /// the last one. A record that is too short gets the missing fields. New records have at least
  /// `fieldCount` fields.
  func patch(_ texts: [Int: [Int: String]],
             adding newRecords: [[Int: String]] = [],
             fieldCount: Int = 0) -> DataPatch {
    var patch = DataPatch()
    for (record, texts) in texts.sorted(by: { $0.key < $1.key }) {
      let count = self.fieldCount(ofRecord: record)
      var end = count
      for (field, text) in texts.sorted(by: { $0.key < $1.key })
          where text != self.text(record: record, field: field) {
        guard field < count else {
          let last = self.range(record, count - 1).upperBound
          let delimiters = repeatElement(self.delimiter, count: field - end + 1).joined()
          patch.insert(Array(delimiters) + self.encoded(text), at: last)
          end = field + 1
          continue
        }
        let range = self.range(record, field)
        // An empty line would be no record
        let isOnly = count == 1 && text.isEmpty
        patch.replace(range, with: self.encoded(text, isQuoted: isOnly || self.isQuoted(range)))
      }
    }
    let records = newRecords.map { texts in
      let count = max(fieldCount, (texts.keys.max() ?? 0) + 1)
      return self.record((0..<count).map { texts[$0] ?? "" })
    }
    guard !records.isEmpty else {
      return patch
    }
    let lineEnd = self.lineEnd
    let last = self.recordCount - 1
    if last >= 0 && self.lineEnd(ofRecord: last).isEmpty {
      patch.insert(records.flatMap { lineEnd + $0 }, at: self.ends[last])
    } else {
      patch.insert(records.flatMap { $0 + lineEnd }, at: self.ends.last ?? self.start)
    }
    return patch
  }

  /// Returns a patch that removes records with their line ends. If the file has no line end at its
  /// end, this stays so.
  func patch(removing records: Set<Int>) -> DataPatch {
    var ranges: [Range<Int>] = []
    for record in records.sorted() {
      let start = self.range(record, 0).lowerBound
      if let last = ranges.last, last.upperBound == start {
        ranges[ranges.count - 1] = last.lowerBound..<self.ends[record]
      } else {
        ranges.append(start..<self.ends[record])
      }
    }
    if let last = ranges.last, records.contains(self.recordCount - 1),
       self.lineEnd(ofRecord: self.recordCount - 1).isEmpty {
      var start = last.lowerBound
      if start > self.start {
        start -= self.bytes[start - 1] == DelimitedText.newline && start - 1 > self.start &&
          self.bytes[start - 2] == DelimitedText.carriageReturn ? 2 : 1
      }
      ranges[ranges.count - 1] = start..<last.upperBound
    }
    var patch = DataPatch()
    for range in ranges {
      patch.remove(range)
    }
    return patch
  }

  // MARK: - Columns

  /// Returns a patch that inserts a field at the same position of each record. Records that are too
  /// short stay as they are. `name` is the text of the field in the first record.
  func patch(insertingField field: Int, name: String?) -> DataPatch {
    var patch = DataPatch()
    for record in 0..<self.recordCount where self.fieldCount(ofRecord: record) >= field {
      let text = record == 0 ? self.encoded(name ?? "") : []
      if field < self.fieldCount(ofRecord: record) {
        patch.insert(text + self.delimiter, at: self.range(record, field).lowerBound)
      } else {
        patch.insert(self.delimiter + text, at: self.range(record, field - 1).upperBound)
      }
    }
    return patch
  }

  /// Returns a patch that removes a field from each record. A record stays even if this was its only
  /// field.
  func patch(removingField field: Int) -> DataPatch {
    var patch = DataPatch()
    for record in 0..<self.recordCount where self.fieldCount(ofRecord: record) > field {
      let range = self.range(record, field)
      let count = self.fieldCount(ofRecord: record)
      if count == 1 {
        patch.replace(range, with: self.encoded("", isQuoted: true))
      } else if field > 0 {
        let isEmpty = count == 2 && self.range(record, 0).isEmpty
        patch.replace(self.range(record, field - 1).upperBound..<range.upperBound,
                      with: isEmpty ? self.encoded("", isQuoted: true) : [])
      } else {
        let isEmpty = count == 2 && self.range(record, 1).isEmpty
        patch.replace(range.lowerBound..<self.range(record, 1).lowerBound,
                      with: isEmpty ? self.encoded("", isQuoted: true) : [])
      }
    }
    return patch
  }
}
