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
      guard let text = try? DelimitedText(Data(sample), delimiter: delimiter,
                                          maxCount: TableReader.sampleSize.records) else {
        continue
      }
      var counts: [Int: Int] = [:]
      for record in 0..<text.recordCount {
        counts[text.fieldCount(ofRecord: record), default: 0] += 1
      }
      guard let (fieldCount, count) = counts.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }),
            fieldCount > 1 else {
        continue
      }
      let share = Double(count) / Double(text.recordCount)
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
    let text = try DelimitedText(data, delimiter: delimiter)
    guard !hasHeader || text.recordCount > 0 else {
      throw TableError("The file is empty.")
    }
    let records = (hasHeader ? 1 : 0)..<text.recordCount
    var names: [String]
    // Some programs end each line with a delimiter. This many empty fields at the end are ignored.
    var ignoredCount = 0
    if hasHeader {
      names = text.texts(ofRecord: 0).map { $0.trimmingCharacters(in: .whitespaces) }
      while names.last == "", records.allSatisfy({ record in
        let count = TableReader.fieldCount(ofRecord: record, text, names.count, ignoredCount)
        return count < names.count || count > 0 && text.text(record: record, field: count - 1) == ""
      }) {
        names.removeLast()
        ignoredCount += 1
      }
    } else {
      names = TableReader.placeholderNames(text.maxFieldCount)
    }
    var incomplete: [Int] = []
    let rows = records.map { record in
      let count = TableReader.fieldCount(ofRecord: record, text, names.count, ignoredCount)
      if count != names.count {
        incomplete.append(record - records.lowerBound)
      }
      return names.indices.map { column -> TableValue in
        let field = column < count ? text.text(record: record, field: column) : ""
        return field.isEmpty ? .missing : .string(field)
      }
    }
    var result = TableRows(names: names, rows: rows, format: .text)
    result.columns.hasPlaceholderNames = !hasHeader
    result.origins = .records(version: WorkbookAssets.digest(of: data))
    result.incompleteRows = incomplete
    return result
  }

  /// Returns the number of fields of a record without those at its end that are ignored, of which
  /// there are `ignored` if the record is longer than the `count` columns.
  private static func fieldCount(ofRecord record: Int,
                                 _ text: DelimitedText,
                                 _ count: Int,
                                 _ ignored: Int) -> Int {
    return max(text.fieldCount(ofRecord: record) - ignored,
               min(text.fieldCount(ofRecord: record), count))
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
    return TableRows(objects: objects, format: .tree, version: WorkbookAssets.digest(of: data))
  }

  static func jsonValue(_ data: Data) throws -> TableValue {
    return self.jsonValue(try JSONSerialization.jsonObject(with: data))
  }

  /// Returns the value of a literal, which can also be a number or a string.
  static func jsonValue(literal: [UInt8]) throws -> TableValue {
    return self.jsonValue(try JSONSerialization.jsonObject(with: Data(literal),
                                                           options: .fragmentsAllowed))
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
