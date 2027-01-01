//
//  TableReader.swift
//  LispSheets
//

import Foundation
import LispKit
import YamlKit

///
/// Reads the assets from which tables are loaded. This runs no code of the workbook, so it is also
/// allowed for a workbook that is not trusted. For SQLite, see `DatabaseReader`.
///
nonisolated enum TableReader {

  /// The names of the columns of a file without a header: `column1`, `column2`, …
  static func placeholderNames(_ count: Int) -> [String] {
    return (0..<count).map { TableColumn.placeholderName($0 + 1) }
  }

  /// Returns the source for an asset, or nil if its type is not known. For a database, the caller
  /// has to choose a table.
  static func source(forAsset name: String) -> TableSource? {
    switch (name as NSString).pathExtension.lowercased() {
      case "csv":
        return .csv(asset: name)
      case "tsv", "tab":
        return .csv(asset: name, delimiter: "\t")
      case "json":
        return .json(asset: name)
      case "yaml", "yml":
        return .yaml(asset: name)
      case "sqlite", "sqlite3", "db":
        return .sqliteTable(asset: name, table: "")
      default:
        return nil
    }
  }

  /// Returns the names of the assets from which tables can be read, sorted.
  static func suitableAssets(_ assets: AssetCatalog) -> [String] {
    return assets.entries.map(\.name).filter { TableReader.source(forAsset: $0) != nil }
  }

  // MARK: - CSV

  /// Delimiters that are common. If a file fits several ones equally well, the first one is taken: a
  /// comma is often part of numbers and text, and the others rarely are.
  static let delimiters = ["\t", "|", ";", ","]

  /// How much of a file is read to find its delimiter
  private static let sampleSize = (bytes: 1 << 18, records: 200)

  /// Finds out which delimiter a file has: the one with which nearly all of its first records have
  /// the same number of fields, and more than one. Returns `standard` if there is none.
  static func delimiter(of data: Data, standard: String) -> String {
    var sample = data.prefix(TableReader.sampleSize.bytes)
    if sample.count < data.count, let end = sample.lastIndex(of: UInt8(ascii: "\n")) {
      sample = sample[...end]
    }
    var best: (delimiter: String, share: Double)? = nil
    for delimiter in TableReader.delimiters {
      guard let records = try? TableReader.records(Data(sample), delimiter: delimiter,
                                                   maxCount: TableReader.sampleSize.records) else {
        continue
      }
      var counts: [Int: Int] = [:]
      for record in records {
        counts[record.count, default: 0] += 1
      }
      guard let (fieldCount, count) = counts.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }),
            fieldCount > 1 else {
        continue
      }
      let share = Double(count) / Double(records.count)
      if share >= 0.8 && share > best?.share ?? 0 {
        best = (delimiter, share)
      }
    }
    return best?.delimiter ?? standard
  }

  /// Throws an error if fields cannot be separated by `delimiter`.
  static func checkDelimiter(_ delimiter: String) throws {
    guard delimiter.count == 1 else {
      throw TableError("The delimiter has to be a single character.")
    }
    guard delimiter != "\"" && !delimiter.contains(where: \.isNewline) else {
      throw TableError("Quotation marks and line breaks cannot be delimiters.")
    }
  }

  static func csv(_ data: Data, delimiter: String, hasHeader: Bool) throws -> TableRows {
    var records = try TableReader.records(data, delimiter: delimiter)
    var names: [String]
    if hasHeader {
      guard !records.isEmpty else {
        throw TableError("The file is empty.")
      }
      names = records.removeFirst().map { $0.trimmingCharacters(in: .whitespaces) }
      // Some programs end each line with a delimiter
      while names.last == "", records.allSatisfy({ $0.count < names.count || $0.last == "" }) {
        names.removeLast()
        records = records.map { $0.count > names.count ? Array($0.dropLast()) : $0 }
      }
    } else {
      names = TableReader.placeholderNames(records.map(\.count).max() ?? 0)
    }
    var incomplete: [Int] = []
    let rows = records.enumerated().map { index, record in
      if record.count != names.count {
        incomplete.append(index)
      }
      return names.indices.map { column in
        column < record.count && !record[column].isEmpty ? TableValue.string(record[column])
                                                         : .missing
      }
    }
    var result = TableRows(names: names, rows: rows, format: .text)
    result.columns.hasPlaceholderNames = !hasHeader
    result.origins = .records
    result.incompleteRows = incomplete
    return result
  }

  /// Splits a file into its lines and fields. Fields in quotes can contain delimiters and line
  /// breaks, and `""` for a quote. Empty lines are skipped. Reads at most `maxCount` records.
  private static func records(_ data: Data,
                              delimiter: String,
                              maxCount: Int = .max) throws -> [[String]] {
    try TableReader.checkDelimiter(delimiter)
    // Some characters have several bytes
    let separator = Array(delimiter.utf8)
    let (first, rest) = (separator[0], separator.dropFirst())
    guard var text = String(validating: data, as: UTF8.self) else {
      throw TableError("The file is not UTF-8 encoded.")
    }
    if text.unicodeScalars.first == "\u{FEFF}" {
      text.unicodeScalars.removeFirst()
    }
    let (quote, newline, carriageReturn) = (UInt8(ascii: "\""), UInt8(ascii: "\n"),
                                            UInt8(ascii: "\r"))
    let bytes = Array(text.utf8)
    var records: [[String]] = []
    var record: [String] = []
    var field: [UInt8] = []
    var isQuoted = false
    var index = 0

    func endField() {
      record.append(String(decoding: field, as: UTF8.self))
      field.removeAll(keepingCapacity: true)
    }
    func endRecord() {
      if !record.isEmpty || !field.isEmpty || isQuoted {
        endField()
        records.append(record)
        record.removeAll(keepingCapacity: true)
      }
      isQuoted = false
    }

    while index < bytes.count && records.count < maxCount {
      let byte = bytes[index]
      index += 1
      switch byte {
        case first where rest.isEmpty || bytes[index...].starts(with: rest):
          index += rest.count
          endField()
          isQuoted = false
        case newline, carriageReturn:
          endRecord()
        case quote where field.isEmpty && !isQuoted:
          isQuoted = true
          while true {
            guard index < bytes.count else {
              throw TableError("Row \(records.count + 1) has a quote that is not closed.")
            }
            let byte = bytes[index]
            index += 1
            if byte != quote {
              field.append(byte)
            } else if index < bytes.count && bytes[index] == quote {
              field.append(quote)
              index += 1
            } else {
              break
            }
          }
        default:
          field.append(byte)
      }
    }
    endRecord()
    return records
  }

  // MARK: - JSON

  /// Reads an array of objects.
  static func json(_ data: Data) throws -> TableRows {
    let value: Any
    do {
      value = try JSONSerialization.jsonObject(with: data)
    } catch {
      let reason = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String
      throw TableError("The file is not valid JSON. " + (reason ?? error.localizedDescription))
    }
    guard let rows = value as? [Any] else {
      throw TableError("The file has to contain an array of objects.")
    }
    let objects = try rows.enumerated().map { index, row in
      guard let object = row as? [String: Any] else {
        throw TableError("Element \(index + 1) of the array is not an object.")
      }
      // The order in the file is not known
      return object.sorted { $0.key < $1.key }
        .map { (key: $0.key, value: TableReader.jsonValue($0.value)) }
    }
    return TableRows(objects: objects, format: .tree)
  }

  static func jsonValue(_ data: Data) throws -> TableValue {
    return self.jsonValue(try JSONSerialization.jsonObject(with: data))
  }

  private static func jsonValue(_ value: Any) -> TableValue {
    switch value {
      case is NSNull:
        return .missing
      case let number as NSNumber:
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
          return .boolean(number.boolValue)
        } else if let integer = Int(exactly: number) {
          // JSON has a single type for numbers, so `2.0` is an integer, too
          return .integer(integer)
        }
        return .double(number.doubleValue)
      case let string as String:
        return .string(string)
      case let array as [Any]:
        return .array(array.map { self.jsonValue($0) })
      case let object as [String: Any]:
        return .object(object.mapValues { self.jsonValue($0) })
      default:
        return .unsupported
    }
  }

  // MARK: - YAML

  /// Reads a list of mappings.
  static func yaml(_ data: Data) throws -> TableRows {
    let node: YAMLNode?
    do {
      node = try YAML.parse(data, options: YAML.ParseOptions(resolvesMergeKeys: true))
    } catch {
      throw TableError("The file is not valid YAML. \(error.localizedDescription)")
    }
    guard let node else {
      return TableRows(objects: [], format: .tree)
    }
    guard case .sequence(let sequence) = node else {
      throw TableError("The file has to contain a list of mappings.")
    }
    let objects = try sequence.elements.enumerated().map { index, element in
      guard case .mapping(let mapping) = element else {
        throw TableError("Element \(index + 1) of the list is not a mapping.")
      }
      return try mapping.entries.map { entry in
        (key: try self.yamlKey(entry.key), value: try self.yamlValue(entry.value))
      }
    }
    return TableRows(objects: objects, format: .tree)
  }

  private static func yamlKey(_ node: YAMLNode) throws -> String {
    guard case .scalar(let scalar) = node else {
      throw TableError("Keys have to be text.")
    }
    return scalar.value
  }

  private static func yamlValue(_ node: YAMLNode) throws -> TableValue {
    switch node {
      case .scalar(let scalar):
        switch scalar.tag {
          case .null:
            return .missing
          case .bool:
            return CoreSchema.parseBool(scalar.value).map { .boolean($0) } ?? .unsupported
          case .int:
            // Larger numbers lose their precision
            return CoreSchema.parseInteger(scalar.value, as: Int.self).map { .integer($0) } ??
              Double(scalar.value).map { .double($0) } ?? .unsupported
          case .float:
            return CoreSchema.parseFloat(scalar.value).map { .double($0) } ?? .unsupported
          default:
            return .string(scalar.value)
        }
      case .sequence(let sequence):
        return .array(try sequence.elements.map { try self.yamlValue($0) })
      case .mapping(let mapping):
        var members: [String: TableValue] = [:]
        for entry in mapping.entries {
          members[try self.yamlKey(entry.key)] = try self.yamlValue(entry.value)
        }
        return .object(members)
    }
  }
}
