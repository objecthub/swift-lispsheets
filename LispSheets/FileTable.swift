//
//  FileTable.swift
//  LispSheets
//

import Foundation

///
/// The text of a file from which tables are read, with the places of its records
///
nonisolated enum TableFileText: Sendable {
  case delimited(DelimitedText)
  case json(JSONTableText)

  init(_ data: Data, _ source: TableSource) throws {
    switch source {
      case .csv(_, let delimiter, _):
        self = .delimited(try DelimitedText(data, delimiter: delimiter))
      case .json:
        self = .json(try JSONTableText(data))
      default:
        throw TableError("The source of the table has no text that can be edited.")
    }
  }
}

///
/// A table in a CSV, TSV or JSON file of the assets. An edit replaces only the changed values in the
/// text of the file. All other characters stay as they are.
///
struct FileTable: TableRowEditor {
  let model: WorkbookModel
  let sheet: SheetID
  let table: TableDefinition
  let asset: String
  let content: TableContent

  /// The digest of the data from which the rows were read
  private var version: String {
    if case .records(let version) = self.content.origins {
      return version
    }
    return ""
  }

  private var isJSON: Bool {
    if case .json = self.table.source {
      return true
    }
    return false
  }

  /// The position of the first row among the records of the file
  private var firstRecord: Int {
    return !self.isJSON && self.table.source.hasNames ? 1 : 0
  }

  /// The type that the user has chosen for a column; nil if it is automatic
  private func chosenType(_ column: Int) -> ColumnType? {
    let name = self.content.columns[column].name
    let type = self.table.columns.first { $0.name == name }?.type
    return type == .automatic ? nil : type
  }

  private func key(_ column: Int) -> String {
    return self.content.columns[column].sourceName ?? self.content.columns[column].name
  }

  // MARK: - Obstacles

  var lockedAsset: String? {
    return self.model.workbook.assets[self.asset]?.isLocked ?? false ? self.asset : nil
  }

  var obstacle: String? {
    guard let entry = self.model.workbook.assets[self.asset] else {
      return WorkbookModel.ModelError.unknownAsset(self.asset).localizedDescription
    }
    return entry.isLocked ? WorkbookModel.ModelError.lockedAsset(entry.name).localizedDescription :
      nil
  }

  var additionObstacle: String? {
    return self.obstacle
  }

  func obstacle(at pos: TablePosition) -> String? {
    if let obstacle = self.obstacle {
      return obstacle
    }
    guard self.content.columns.indices.contains(pos.column),
          self.isJSON || self.content.sourceColumns[pos.column] != nil else {
      return String(localized: "The table has no such column.")
    }
    guard self.isJSON else {
      return nil
    }
    let type = pos.row < self.content.rowCount ?
      self.content.original(row: pos.row, column: pos.column).type : nil
    switch type ?? self.content.columns[pos.column].type {
      case .array, .object:
        return String(localized: "Lists and objects can only be changed in the text of the file.")
      default:
        return nil
    }
  }

  // MARK: - Reading

  func input(at pos: TablePosition) -> String {
    guard pos.row < self.content.rowCount, self.content.columns.indices.contains(pos.column) else {
      return ""
    }
    switch try? self.model.fileText(of: self.table.source, version: self.version) {
      case .delimited(let text):
        return self.content.sourceColumns[pos.column].map {
          text.text(record: self.firstRecord + pos.row, field: $0)
        } ?? ""
      case .json(let text):
        guard let literal = text.literal(object: pos.row, key: self.key(pos.column)),
              literal != Array("null".utf8) else {
          return ""
        }
        return JSONTableText.string(literal) ?? String(decoding: literal, as: UTF8.self)
      case nil:
        return self.content.original(row: pos.row, column: pos.column).text
    }
  }

  // MARK: - Changes

  func set(_ inputs: [TablePosition: TableInput]) throws {
    if let obstacle = self.obstacle {
      throw TableEditingError(obstacle)
    }
    let count = self.content.rowCount
    // New rows without values are left out
    let new = Set(inputs.filter { $0.key.row >= count && $0.value != .typed("") }.map(\.key.row))
      .sorted()
    let newRows = Dictionary(uniqueKeysWithValues: new.enumerated().map { ($1, count + $0) })
    var targets: [(pos: TablePosition, input: TableInput)] = []
    for (pos, input) in inputs {
      guard let row = pos.row < count ? pos.row : newRows[pos.row] else {
        continue
      }
      let target = TablePosition(row: row, column: pos.column)
      if let obstacle = self.obstacle(at: target) {
        throw TableEditingError(obstacle)
      }
      targets.append((target, input))
    }
    // The first problem is the one that the user finds first
    targets.sort { ($0.pos.row, $0.pos.column) < ($1.pos.row, $1.pos.column) }
    let (patch, values): (DataPatch, [TablePosition: TableValue])
    switch try self.model.fileText(of: self.table.source, version: self.version) {
      case .delimited(let text):
        (patch, values) = try self.patch(targets, in: text, addedCount: new.count)
      case .json(let text):
        (patch, values) = try self.patch(targets, in: text, addedCount: new.count)
    }
    let version = try self.model.editFile(
      self.asset, version: self.version, patch,
      !new.isEmpty ? new.count == 1 ? "Add Row" : "Add Rows" : "Edit Table")
    let format: TableRows.Format = self.isJSON ? .tree : .text
    self.model.showEdit(ofTable: self.table.id, self.content.origins) { content in
      for (pos, value) in values.sorted(by: { $0.key.row < $1.key.row }) {
        content.set(value, row: pos.row, column: pos.column, from: format)
      }
      content.setVersion(version)
    }
  }

  private typealias Targets = [(pos: TablePosition, input: TableInput)]

  private func patch(_ targets: Targets,
                     in text: DelimitedText,
                     addedCount: Int) throws -> (DataPatch, [TablePosition: TableValue]) {
    var texts: [Int: [Int: String]] = [:]
    var added = Array(repeating: [Int: String](), count: addedCount)
    var values: [TablePosition: TableValue] = [:]
    for (pos, input) in targets {
      guard let field = self.content.sourceColumns[pos.column] else {
        continue
      }
      let record = self.firstRecord + pos.row
      if case .value(let value) = input, self.hasValue(value, at: pos) {
        continue
      }
      var new = try self.text(of: input, column: pos.column)
      if self.content.columns[pos.column].type == .boolean, case .value = input {
        new = self.booleanText(new, column: pos.column, text)
      }
      if pos.row < self.content.rowCount {
        texts[record, default: [:]][field] = new
      } else {
        added[pos.row - self.content.rowCount][field] = new
      }
      values[pos] = new.isEmpty ? .missing : .string(new)
    }
    let fieldCount = self.table.source.hasNames ? text.fieldCount(ofRecord: 0) : text.maxFieldCount
    return (text.patch(texts, adding: added, fieldCount: fieldCount), values)
  }

  private func patch(_ targets: Targets,
                     in text: JSONTableText,
                     addedCount: Int) throws -> (DataPatch, [TablePosition: TableValue]) {
    let null = Array("null".utf8)
    var literals: [Int: [(key: String, literal: [UInt8])]] = [:]
    var added = Array(repeating: [(key: String, literal: [UInt8])](), count: addedCount)
    var values: [TablePosition: TableValue] = [:]
    for (pos, input) in targets {
      if case .value(let value) = input, self.hasValue(value, at: pos) {
        continue
      }
      let key = self.key(pos.column)
      let new = try self.literal(of: input, column: pos.column)
      values[pos] = try new.map { try TableReader.jsonValue(literal: $0) } ?? .missing
      if pos.row >= self.content.rowCount {
        if let new {
          added[pos.row - self.content.rowCount].append((key, new))
        }
      } else {
        // A key without a value stays, since other apps can expect it
        let old = text.literal(object: pos.row, key: key)
        if let new = new ?? old.map({ _ in null }), new != old {
          literals[pos.row, default: []].append((key, new))
        }
      }
    }
    return (try text.patch(literals, adding: added), values)
  }

  /// Does a row have a copied value already, maybe in another notation?
  private func hasValue(_ value: CellValue, at pos: TablePosition) -> Bool {
    guard pos.row < self.content.rowCount else {
      return false
    }
    let old = self.content.values[pos.column][pos.row]
    return old != .missing &&
      old == value.tableValue.converted(to: self.content.columns[pos.column].type, from: .typed)
  }

  func delete(_ rows: Set<Int>) async throws {
    if let obstacle = self.obstacle {
      throw TableEditingError(obstacle)
    }
    let existing = rows.filter { $0 < self.content.rowCount }
    guard !existing.isEmpty else {
      return
    }
    let patch: DataPatch
    switch try self.model.fileText(of: self.table.source, version: self.version) {
      case .delimited(let text):
        patch = text.patch(removing: Set(existing.map { self.firstRecord + $0 }))
      case .json(let text):
        patch = text.patch(removing: existing)
    }
    let version = try self.model.editFile(self.asset, version: self.version, patch,
                                          existing.count == 1 ? "Delete Row" : "Delete Rows")
    self.model.showEdit(ofTable: self.table.id, self.content.origins) { content in
      content.remove(existing)
      content.setVersion(version)
    }
  }

  // MARK: - Values

  /// The error for a value that does not fit the type that the user has chosen for a column
  private func error(_ text: String, _ type: ColumnType, _ column: Int) -> TableEditingError {
    let name = self.content.columns[column].name
    switch type {
      case .integer:
        return TableEditingError(String(localized: """
          “\(text)” is not an integer, but the column “\(name)” only has integers.
          """))
      case .double:
        return TableEditingError(String(localized: """
          “\(text)” is not a number, but the column “\(name)” only has numbers.
          """))
      case .boolean:
        return TableEditingError(String(localized: """
          “\(text)” is neither true nor false, but the column “\(name)” only has these values.
          """))
      case .date:
        return TableEditingError(String(localized: """
          “\(text)” is not a date such as 2026-12-25 or 2026-12-25 08:30, but the column “\(name)” \
          only has dates.
          """))
      default:
        return TableEditingError(String(localized: """
          “\(text)” does not fit the type of the column “\(name)”.
          """))
    }
  }

  /// Returns what a CSV file gets for an input: what the user has typed, if it can be read as the
  /// type that the user has chosen. An automatic type follows the values.
  private func text(of input: TableInput, column: Int) throws -> String {
    let chosen = self.chosenType(column)
    let text: String
    switch input {
      case .typed(let typed):
        // Spaces only matter in text
        let trimmed = typed.trimmingCharacters(in: .whitespaces)
        let isText = (chosen ?? self.content.columns[column].type) == .string
        text = isText ? typed : trimmed
      case .value(let value):
        let value = value.tableValue
        guard let new = (chosen.flatMap { value.converted(to: $0, from: .typed) } ?? value).fileText
        else {
          throw TableEditingError(String(localized: "Files cannot contain this value."))
        }
        text = new
    }
    if let chosen, !text.isEmpty,
       TableValue.string(text).converted(to: chosen, from: .text) == nil {
      throw self.error(text, chosen, column)
    }
    return text
  }

  /// Returns a boolean in the case of the other values of the column, e.g. `TRUE`.
  private func booleanText(_ text: String, column: Int, _ file: DelimitedText) -> String {
    guard let row = self.content.values[column].firstIndex(where: { $0 != .missing }),
          let field = self.content.sourceColumns[column] else {
      return text
    }
    let other = file.text(record: self.firstRecord + row, field: field)
      .trimmingCharacters(in: .whitespaces)
    return other == other.uppercased() ? text.uppercased() :
      other == other.capitalized ? text.capitalized : text
  }

  /// Returns what a JSON file gets for an input, or nil for no value. In a column with an automatic
  /// type, the value gets the type of the others if it can. Without others, it is read as in a sheet.
  private func literal(of input: TableInput, column: Int) throws -> [UInt8]? {
    let chosen = self.chosenType(column)
    let type: ColumnType? = chosen ?? (self.content.columns[column].type != .string ||
      self.content.values[column].contains { $0 != .missing } ? self.content.columns[column].type :
        nil)
    let text: String
    switch input {
      case .typed(""):
        return nil
      case .typed(let typed):
        text = typed
      case .value(let value):
        let value = value.tableValue
        if value == .missing {
          return nil
        }
        guard let plain = value.fileText else {
          throw TableEditingError(String(localized: "Files cannot contain this value."))
        }
        if let type, let converted = value.converted(to: type, from: .typed),
           let literal = converted.jsonLiteral {
          return literal
        }
        if type == nil, let literal = value.jsonLiteral {
          return literal
        }
        text = plain
    }
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    let number = JSONTableText.isNumber(trimmed) ? Array(trimmed.utf8) :
      TableValue.string(trimmed).converted(to: .double, from: .text)?.jsonLiteral
    let boolean = TableValue.string(trimmed).converted(to: .boolean, from: .text)?.jsonLiteral
    switch type {
      case .string:
        return JSONTableText.literal(text)
      case .integer:
        if let number, try TableReader.jsonValue(literal: number).type == .integer {
          return number
        }
      case .double:
        if let number {
          return number
        }
      case .boolean:
        if let boolean {
          return boolean
        }
      case .date, .data:
        // These are text in the file
        let isValid = TableValue.string(trimmed).converted(to: type ?? .string, from: .tree) != nil
        if isValid || chosen == nil {
          return JSONTableText.literal(isValid ? trimmed : text)
        }
      default:
        break
    }
    if let chosen {
      throw self.error(text, chosen, column)
    }
    return number ?? boolean ?? JSONTableText.literal(text)
  }
}

extension CellValue {
  /// The value as tables have it
  var tableValue: TableValue {
    return self.withExpr { expr, _ in TableValue(expr) }
  }
}

nonisolated extension TableValue {

  /// How a text file contains the value; nil if it cannot
  var fileText: String? {
    switch self {
      case .missing:
        return ""
      case .double(let number):
        return number.isFinite ? self.text : nil
      case .integer, .boolean, .string:
        return self.text
      case .date:
        return self.text.replacing(" ", with: "T")
      case .data(let data):
        return data.base64EncodedString()
      case .array, .object:
        return self.jsonLiteral.map { String(decoding: $0, as: UTF8.self) }
      case .unsupported:
        return nil
    }
  }

  /// How a JSON file contains the value; nil if it cannot
  var jsonLiteral: [UInt8]? {
    switch self {
      case .missing:
        return Array("null".utf8)
      case .integer, .double, .boolean:
        return self.fileText.map { Array($0.utf8) }
      case .string, .date, .data:
        return self.fileText.map { JSONTableText.literal($0) }
      case .array(let values):
        let literals = values.compactMap(\.jsonLiteral)
        return literals.count < values.count ? nil :
          [UInt8(ascii: "[")] + literals.joined(separator: Array(", ".utf8)) + [UInt8(ascii: "]")]
      case .object(let members):
        let literals = members.sorted { $0.key < $1.key }.compactMap { key, value in
          value.jsonLiteral.map { JSONTableText.literal(key) + Array(": ".utf8) + $0 }
        }
        return literals.count < members.count ? nil :
          [UInt8(ascii: "{")] + literals.joined(separator: Array(", ".utf8)) + [UInt8(ascii: "}")]
      case .unsupported:
        return nil
    }
  }
}
