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

nonisolated extension TableFileText {

  /// The position of the first row of a table among the records
  static func firstRecord(_ source: TableSource) -> Int {
    if case .csv(_, _, let hasNames) = source {
      return hasNames ? 1 : 0
    }
    return 0
  }

  /// Returns a patch that changes the values of records and adds the new rows. It does not delete
  /// any.
  func patch(_ changes: TableChanges, _ source: TableSource) throws -> DataPatch {
    let records = changes.records.filter { !changes.deleted.contains($0.key) }
    switch self {
      case .delimited(let text):
        let count = source.hasNames ? text.fieldCount(ofRecord: 0) : text.maxFieldCount
        let names = source.hasNames ? text.texts(ofRecord: 0).map {
          $0.trimmingCharacters(in: .whitespaces)
        } : TableReader.placeholderNames(count)
        let fields = Dictionary(names.enumerated().map { ($1, $0) }) { first, _ in first }
        func texts(_ values: [String: String]) throws -> [Int: String] {
          return Dictionary(uniqueKeysWithValues: try values.map { column, text in
            guard let field = fields[column] else {
              throw TableError("The source has no column “\(column)”.")
            }
            return (field, text)
          })
        }
        let first = TableFileText.firstRecord(source)
        return text.patch(Dictionary(uniqueKeysWithValues: try records.map {
          ($0.key + first, try texts($0.value))
        }), adding: try changes.added.map(texts), fieldCount: count)
      case .json(let text):
        func literals(_ values: [String: String]) -> [(key: String, literal: [UInt8])] {
          return values.sorted { $0.key < $1.key }.map { ($0.key, Array($0.value.utf8)) }
        }
        return try text.patch(records.mapValues(literals), adding: changes.added.map(literals))
    }
  }

  /// Returns a patch that deletes records.
  func patch(removing records: Set<Int>, _ source: TableSource) -> DataPatch {
    switch self {
      case .delimited(let text):
        let first = TableFileText.firstRecord(source)
        return text.patch(removing: Set(records.map { $0 + first }))
      case .json(let text):
        return text.patch(removing: records)
    }
  }
}

///
/// New data of a file from which tables are read. The places in `TableFileText` are those in the text
/// with the encoding UTF-8. If the file has another encoding, it is converted before and after the
/// edit.
///
nonisolated struct FileEdit {
  let data: Data
  private let inverse: DataPatch?
  private let file: TextFile?
  private let chosenEncoding: TextEncoding?

  var encoding: TextEncoding {
    return self.file?.encoding ?? .utf8
  }

  /// `patch` gets the data in UTF-8. `encoding` is nil if it has to be detected.
  init(_ data: Data,
       _ name: String,
       _ encoding: TextEncoding?,
       patch: (Data) throws -> DataPatch) throws {
    let (converted, file) = try data.convertedToUTF8(from: encoding)
    let (edited, inverse) = try patch(converted).applied(to: converted)
    self.file = file
    self.chosenEncoding = encoding
    guard let file else {
      self.data = edited
      self.inverse = inverse
      return
    }
    guard file.isLossless(data) else {
      throw WorkbookModel.ModelError.notRewritable(name, file.encoding)
    }
    guard let encoded = file.data(for: String(decoding: edited, as: UTF8.self)) else {
      throw WorkbookModel.ModelError.notEncodable(name, file.encoding)
    }
    self.data = encoded
    self.inverse = nil
  }

  /// Returns the encoding that has to be stored with the new data (see `TextFile`).
  func storedEncoding(_ chosen: TextEncoding?) -> TextEncoding? {
    return self.file.map { $0.storedEncoding(chosen, for: self.data) } ?? chosen
  }

  /// Keeps the new data, and returns its entry of the catalog.
  func add(to assets: WorkbookAssets, name: String, replacing old: String) -> AssetCatalog.Entry {
    var entry = self.inverse.map {
      assets.add(self.data, replacing: old, undoneBy: $0, name: name)
    } ?? assets.add(self.data, name: name)
    entry.encoding = self.storedEncoding(self.chosenEncoding)
    return entry
  }
}

///
/// A table in a CSV, TSV or JSON file of the assets. Edits belong to the workbook until the user saves
/// the table. Then, only the changed values are replaced in the text of the file, and all other
/// characters stay as they are.
///
struct FileTable: TableRowEditor {
  let model: WorkbookModel
  let sheet: SheetID
  let table: TableDefinition
  let asset: String
  /// The rows that the user sees
  let content: TableContent
  /// The rows with their places in the file if there are unsaved changes
  let modified: ModifiedTable?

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

  private var firstRecord: Int {
    return TableFileText.firstRecord(self.table.source)
  }

  /// Returns where a row comes from. New rows follow after the last one.
  private func origin(_ row: Int) -> TableChanges.Row {
    if row >= self.content.rowCount {
      return .added((self.modified?.changes.added.count ?? 0) + row - self.content.rowCount)
    }
    return self.modified?.origin(of: row) ?? .record(row)
  }

  /// The type that the user has chosen for a column; nil if it is automatic
  private func chosenType(_ column: Int) -> ColumnType? {
    let name = self.content.columns[column].name
    let type = self.table.columns.first { $0.name == name }?.type
    return type == .automatic ? nil : type
  }

  private func key(_ column: Int) -> String {
    return self.table.source.changeName(ofColumn: column, self.content) ?? ""
  }

  // MARK: - Obstacles

  var obstacle: String? {
    guard self.modified == nil else {
      return nil
    }
    guard let entry = self.model.workbook.assets[self.asset] else {
      return WorkbookModel.ModelError.unknownAsset(self.asset).localizedDescription
    }
    guard !entry.isLocked else {
      return String(localized: "Unlock “\(entry.name)” to edit the table.")
    }
    return self.model.modifiedTables(ofAssetsAt: self.asset).first.map {
      let name = self.model.fullName(ofTable: $0)
      return String(localized: """
        \(name) has unsaved changes in the same file. Save or discard them to edit this table.
        """)
    }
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

  /// Returns what the file or the unsaved changes contain for a value: the text of a field, or a
  /// literal. It is nil if there is none.
  private func text(at pos: TablePosition, in file: TableFileText) -> String? {
    guard pos.row < self.content.rowCount else {
      return nil
    }
    let origin = self.origin(pos.row)
    return self.modified?.changes[origin][self.key(pos.column)] ??
      self.savedText(origin, pos.column, in: file)
  }

  private func savedText(_ row: TableChanges.Row, _ column: Int, in file: TableFileText) -> String? {
    guard case .record(let index) = row else {
      return nil
    }
    switch file {
      case .delimited(let text):
        return self.content.sourceColumns[column].map {
          text.text(record: self.firstRecord + index, field: $0)
        }
      case .json(let text):
        return text.literal(object: index, key: self.key(column)).map {
          String(decoding: $0, as: UTF8.self)
        }
    }
  }

  func input(at pos: TablePosition) -> String {
    guard pos.row < self.content.rowCount, self.content.columns.indices.contains(pos.column) else {
      return ""
    }
    let file = self.modified.map { try? self.model.text(of: $0.changes, self.table) } ??
      (try? self.model.fileText(of: self.table.source, version: self.version))
    guard let file else {
      return self.content.original(row: pos.row, column: pos.column).text
    }
    guard let text = self.text(at: pos, in: file) else {
      return ""
    }
    return !self.isJSON ? text : text == "null" ? "" : JSONTableText.string(Array(text.utf8)) ?? text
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
    let file = try self.model.textForEditing(self.table, version: self.version)
    var changes = self.modified?.changes ?? TableChanges(base: self.version)
    for _ in new {
      changes.addRow()
    }
    for (pos, input) in targets {
      if case .value(let value) = input, self.hasValue(value, at: pos) {
        continue
      }
      let origin = self.origin(pos.row)
      let saved = self.savedText(origin, pos.column, in: file)
      var text: String?
      if self.isJSON {
        // A key without a value stays, since other apps can expect it
        text = try self.literal(of: input, column: pos.column).map {
          String(decoding: $0, as: UTF8.self)
        } ?? saved.map { _ in "null" }
      } else {
        text = try self.text(of: input, column: pos.column)
        if self.content.columns[pos.column].type == .boolean, case .value = input {
          text = self.booleanText(text ?? "", column: pos.column, file)
        }
        if case .added = origin, text == "" {
          text = nil
        }
      }
      if let text, text != saved {
        do {
          try self.model.checkEncoding(of: text, self.table)
        } catch {
          throw TableEditingError(error.localizedDescription)
        }
      }
      changes.set(text == saved ? nil : text, row: origin, column: self.key(pos.column))
    }
    self.model.setChanges(changes, ofTable: self.table.id, !new.isEmpty ?
                            new.count == 1 ? "Add Row" : "Add Rows" : "Edit Table")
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
    _ = try self.model.textForEditing(self.table, version: self.version)
    var changes = self.modified?.changes ?? TableChanges(base: self.version)
    changes.delete(Set(existing.map { self.origin($0) }))
    self.model.setChanges(changes, ofTable: self.table.id,
                          existing.count == 1 ? "Delete Row" : "Delete Rows")
  }

  // MARK: - Values

  /// Returns what a CSV file gets for an input: what the user has typed. If it does not fit the type
  /// of the column, the table marks it.
  private func text(of input: TableInput, column: Int) throws -> String {
    let chosen = self.chosenType(column)
    switch input {
      case .typed(let typed):
        // Spaces only matter in text
        let trimmed = typed.trimmingCharacters(in: .whitespaces)
        let isText = (chosen ?? self.content.columns[column].type) == .string
        return isText ? typed : trimmed
      case .value(let value):
        let value = value.tableValue
        guard let new = (chosen.flatMap { value.converted(to: $0, from: .typed) } ?? value).fileText
        else {
          throw TableEditingError(String(localized: "Files cannot contain this value."))
        }
        return new
    }
  }

  /// Returns a boolean in the case of the other values of the column, e.g. `TRUE`.
  private func booleanText(_ text: String, column: Int, _ file: TableFileText) -> String {
    guard let row = self.content.values[column].firstIndex(where: { $0 != .missing }),
          let other = self.text(at: TablePosition(row: row, column: column), in: file)?
            .trimmingCharacters(in: .whitespaces) else {
      return text
    }
    return other == other.uppercased() ? text.uppercased() :
      other == other.capitalized ? text.capitalized : text
  }

  /// Returns what a JSON file gets for an input, or nil for no value. The value gets the type of the
  /// column if it can. If not, or if an automatic column has no values, it is read as in a sheet.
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
        return JSONTableText.literal(isValid ? trimmed : text)
      default:
        break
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
