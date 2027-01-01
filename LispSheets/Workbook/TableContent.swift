//
//  TableContent.swift
//  LispSheets
//

import Foundation

///
/// The rows of a table with the types of its columns. Like the document, this belongs to no
/// interpreter, so the interface can show it while code runs.
///
nonisolated struct TableContent: Hashable, Sendable {

  let columns: [TableColumn]

  /// The values of each column. All columns have `rowCount` values.
  let values: [[TableValue]]

  /// The rows with values that do not fit the type of a column, by the positions of the columns
  let misfits: [Int: Set<Int>]

  /// Which column of the source each column comes from, counted from 0; nil if the source has none
  let sourceColumns: [Int?]

  /// Is a row valid? Without invariants, it is if all its values fit the types.
  private(set) var valid: [Bool]

  var rowCount: Int {
    return self.valid.count
  }

  /// The positions of the rows that are not valid
  var invalidRows: [Int] {
    return self.valid.indices.filter { !self.valid[$0] }
  }

  /// Converts what a source contains to the types of `columns`. If there are none, the table has
  /// the columns of the source. Columns with an automatic type get the one that fits best. Values
  /// that do not fit the type of their column are missing in the table, and their rows are not
  /// valid.
  init(_ source: TableRows, columns: [TableColumn]) throws {
    let columns = columns.isEmpty ? source.automaticColumns : columns
    var resolved: [TableColumn] = []
    var misfits: [Int: Set<Int>] = [:]
    var sourceColumns: [Int?] = []
    var names: Set<String> = []
    var valid = Array(repeating: true, count: source.rows.count)
    for row in source.incompleteRows {
      valid[row] = false
    }
    var values: [[TableValue]] = []
    for (position, column) in columns.enumerated() {
      var column = column
      guard !column.name.isEmpty else {
        throw TableError("A column has no name.")
      }
      guard names.insert(column.name).inserted else {
        throw TableError("There are two columns “\(column.name)”.")
      }
      guard column.name != TableColumn.validName else {
        throw TableError("The name “\(column.name)” is reserved. Give the column another name.")
      }
      if case .other = column.type {
        throw TableError("The column “\(column.name)” has a type that needs a newer version of " +
                           "LispSheets.")
      }
      let index = try source.index(of: column.name, position: position)
      if column.type == .automatic {
        column.type = index.map { source.type(ofColumn: $0) } ?? .string
      }
      resolved.append(column)
      sourceColumns.append(index)
      guard let index else {
        values.append(Array(repeating: .missing, count: source.rows.count))
        continue
      }
      values.append(source.rows.indices.map { row in
        if let value = source.rows[row][index].converted(to: column.type, from: source.format) {
          return value
        }
        valid[row] = false
        misfits[position, default: []].insert(row)
        return .missing
      })
    }
    self.columns = resolved
    self.misfits = misfits
    self.sourceColumns = sourceColumns
    self.values = values
    self.valid = valid
  }

  /// Returns the position of a column.
  func index(of name: String) -> Int? {
    return self.columns.firstIndex { $0.name == name }
  }

  /// Marks the rows as not valid for which `satisfied` is false.
  mutating func restrict(to satisfied: [Bool]) {
    self.valid = zip(self.valid, satisfied).map { $0 && $1 }
  }

  /// Marks the given rows as not valid.
  mutating func invalidate(_ rows: [Int]) {
    for row in rows {
      self.valid[row] = false
    }
  }
}

///
/// A table cannot be loaded
///
nonisolated struct TableError: LocalizedError, Hashable {
  let message: String

  init(_ message: String) {
    self.message = message
  }

  var errorDescription: String? {
    return self.message
  }
}

///
/// What the source of a table contains, before it is converted to the types of the columns
///
nonisolated struct TableRows: Hashable, Sendable {

  /// How a source writes values for which it has no type
  nonisolated enum Format: Hashable, Sendable {
    /// Every value has its type, e.g. in cells
    case typed
    /// JSON and YAML: dates and data are text
    case tree
    /// Everything is text
    case text
    /// Dates are text, and booleans are 0 and 1
    case database
  }

  var names: [String]
  var rows: [[TableValue]]
  var format: Format = .typed

  /// Are the names made up, since the source has none? Its columns are then found by position.
  var hasPlaceholderNames = false

  /// May names be missing if no row has a value for them?
  var hasOptionalNames = false

  /// The types of the columns, if the source knows them
  var types: [ColumnType]? = nil

  /// Rows with too few or too many values
  var incompleteRows: [Int] = []

  init(names: [String], rows: [[TableValue]], format: Format = .typed) {
    self.names = names
    self.rows = rows
    self.format = format
  }

  /// Creates rows from cells of a sheet, of which `value` returns the values. Empty rows at the end
  /// are left out, so an area can have space for more. An empty column needs no name; it does not
  /// belong to the table.
  init(region area: CellArea,
       hasNames: Bool,
       contents: some Collection<CellPosition>,
       value: (CellPosition) throws -> TableValue) throws {
    let last = contents.lazy.filter { area.contains($0) }.map(\.row).max()
    guard last != nil || !hasNames else {
      throw TableError("The cells \(area) are empty.")
    }
    var rows = try last.map { last in
      try (area.rows.lowerBound...last).map { row in
        try area.columns.map { try value(CellPosition(column: $0, row: row)) }
      }
    } ?? []
    guard hasNames else {
      self.init(names: (1...area.columns.count).map { TableColumn.placeholderName($0) }, rows: rows)
      self.hasPlaceholderNames = true
      return
    }
    let first = rows.removeFirst()
    let names = first.map { $0.string ?? "" }
    for (index, name) in names.enumerated() where name.isEmpty {
      guard first[index] == .missing, names.contains(where: { !$0.isEmpty }),
            rows.allSatisfy({ $0[index] == .missing }) else {
        let pos = CellPosition(column: area.columns.lowerBound + index, row: area.rows.lowerBound)
        throw TableError("The cell \(pos) has to contain the name of a column.")
      }
    }
    self.init(names: names, rows: rows)
  }

  /// Creates rows from objects or mappings. The columns are in the order in which their names
  /// appear first.
  init(objects: [[(key: String, value: TableValue)]], format: Format) {
    var positions: [String: Int] = [:]
    var names: [String] = []
    for object in objects {
      for (key, _) in object where positions[key] == nil {
        positions[key] = names.count
        names.append(key)
      }
    }
    self.init(names: names, rows: objects.map { object in
      var row = Array(repeating: TableValue.missing, count: names.count)
      for (key, value) in object {
        if let position = positions[key] {
          row[position] = value
        }
      }
      return row
    }, format: format)
    self.hasOptionalNames = true
  }

  fileprivate func index(of name: String, position: Int) throws -> Int? {
    if self.hasPlaceholderNames {
      guard position < self.names.count || self.rows.isEmpty else {
        throw TableError("The source has only \(self.names.count) columns.")
      }
      return position < self.names.count ? position : nil
    }
    let indices = self.names.indices.filter { self.names[$0] == name }
    guard indices.count <= 1 else {
      throw TableError("The source has two columns “\(name)”.")
    }
    guard let index = indices.first else {
      if self.hasOptionalNames {
        return nil
      }
      throw TableError("The source has no column “\(name)”.")
    }
    return index
  }

  /// The columns of the source, except for empty ones without a name and for a column `valid?`,
  /// which comes from another table
  fileprivate var automaticColumns: [TableColumn] {
    return self.names.filter { !$0.isEmpty && $0 != TableColumn.validName }.map {
      TableColumn($0, .automatic)
    }
  }

  fileprivate func type(ofColumn index: Int) -> ColumnType {
    return self.types?[index] ?? self.inferredType(ofColumn: index)
  }

  private func inferredType(ofColumn index: Int) -> ColumnType {
    let values = self.rows.lazy.map { $0[index] }.filter { $0 != .missing }
    if self.format != .typed, values.allSatisfy({ $0.string != nil }) {
      guard !values.isEmpty else {
        return .string
      }
      let candidates: [ColumnType] =
        self.format == .text ? [.integer, .double, .boolean, .date] : [.date]
      return candidates.first { type in
        values.allSatisfy { !$0.hasLeadingZero && $0.converted(to: type, from: self.format) != nil }
      } ?? .string
    }
    // The type of most values, so that the others are marked
    var counts: [ColumnType: Int] = [:]
    for value in values {
      if let type = value.type {
        counts[type, default: 0] += 1
      }
    }
    if let doubles = counts[.double] {
      counts[.double] = doubles + (counts.removeValue(forKey: .integer) ?? 0)
    }
    let order: [ColumnType] = [.integer, .double, .boolean, .string, .date, .data, .array, .object]
    let highest = counts.values.max()
    return order.first { counts[$0] != nil && counts[$0] == highest } ?? .string
  }
}

///
/// A value in a table
///
nonisolated enum TableValue: Hashable, Sendable {
  case missing
  case integer(Int)
  case double(Double)
  case boolean(Bool)
  case string(String)
  case date(Date)
  case data(Data)
  case array([TableValue])
  case object([String: TableValue])
  /// A value of the source that a table cannot hold, e.g. the error of a formula
  case unsupported

  /// The type of a column with such values; nil if there is none
  var type: ColumnType? {
    switch self {
      case .missing, .unsupported:
        return nil
      case .integer:
        return .integer
      case .double:
        return .double
      case .boolean:
        return .boolean
      case .string:
        return .string
      case .date:
        return .date
      case .data:
        return .data
      case .array:
        return .array
      case .object:
        return .object
    }
  }

  var string: String? {
    guard case .string(let string) = self else {
      return nil
    }
    return string
  }

  /// Is this text such as `007`, which is a code rather than a number?
  fileprivate var hasLeadingZero: Bool {
    let digits = self.string?.drop { $0 == "-" || $0 == "+" } ?? ""
    return digits.count > 1 && digits.first == "0" && digits.dropFirst().first?.isNumber ?? false
  }

  /// Returns the value for a column of the given type, or nil if it does not fit. A missing value
  /// fits every type.
  func converted(to type: ColumnType, from format: TableRows.Format) -> TableValue? {
    if self == .missing || self.type == type {
      return self
    }
    switch (type, self) {
      case (.integer, .double(let number)):
        return Int(exactly: number).map { .integer($0) }
      case (.double, .integer(let number)):
        return .double(Double(number))
      case (.boolean, .integer(let number)) where format == .database && 0...1 ~= number:
        return .boolean(number == 1)
      case (_, .string(let text)) where format != .typed:
        return TableValue.parse(text.trimmingCharacters(in: .whitespaces), type, format)
      default:
        return nil
    }
  }

  private static func parse(_ text: String,
                            _ type: ColumnType,
                            _ format: TableRows.Format) -> TableValue? {
    switch type {
      case .integer where format == .text:
        return Int(text).map { .integer($0) }
      case .double where format == .text:
        // `Double` would also accept e.g. `nan`, which may be a name
        let isNumber = text.utf8.allSatisfy {
          UInt8(ascii: "0")...UInt8(ascii: "9") ~= $0 || ".+-eE".utf8.contains($0)
        }
        return isNumber ? Double(text).map { .double($0) } : nil
      case .boolean where format == .text:
        switch text.lowercased() {
          case "true":
            return .boolean(true)
          case "false":
            return .boolean(false)
          default:
            return nil
        }
      case .date:
        return Date(tableText: text).map { .date($0) }
      case .data where format != .database:
        return Data(base64Encoded: text).map { .data($0) }
      case .array where format != .tree, .object where format != .tree:
        // Such a value can only be in a text as JSON
        guard let value = try? TableReader.jsonValue(Data(text.utf8)), value.type == type else {
          return nil
        }
        return value
      default:
        return nil
    }
  }

  /// What the interface shows
  var text: String {
    switch self {
      case .missing, .unsupported:
        return ""
      case .integer(let number):
        return String(number)
      case .double(let number):
        return Int(exactly: number).map { String($0) } ?? String(number)
      case .boolean(let value):
        return value ? "true" : "false"
      case .string(let string):
        return string
      case .date(let date):
        let calendar = Calendar(identifier: .gregorian)
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second],
                                            from: date)
        let day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0,
                         parts.day ?? 0)
        guard parts.hour != 0 || parts.minute != 0 || parts.second != 0 else {
          return day
        }
        return day + String(format: " %02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0,
                            parts.second ?? 0)
      case .data(let data):
        return "\(data.count) bytes"
      case .array(let values):
        return "[" + values.map(\.text).joined(separator: ", ") + "]"
      case .object(let members):
        return "{" + members.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.text)" }
          .joined(separator: ", ") + "}"
    }
  }
}

nonisolated extension Date {

  /// Parses a date in ISO 8601 format, e.g. `2026-12-25` or `2026-12-25 08:30`. Without a zone, it
  /// is in the zone of the device.
  fileprivate init?(tableText text: String) {
    // Most other texts are recognized quickly
    guard let first = text.first, first.isNumber || first == "-" else {
      return nil
    }
    var text = text
    if let space = text.firstIndex(of: " ") {
      text.replaceSubrange(space...space, with: "T")
    }
    guard let cellDate = CellDate(text: text), cellDate.exists,
          let date = Calendar(identifier: .gregorian).date(from: cellDate.components) else {
      return nil
    }
    self = date
  }
}
