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
  private(set) var values: [[TableValue]]

  /// What the source contains where the value does not fit the type of its column: the values by
  /// their rows, by the positions of the columns. In `values`, they are missing.
  private(set) var misfits: [Int: [Int: TableValue]]

  /// Which column of the source each column comes from, counted from 0; nil if the source has none
  let sourceColumns: [Int?]

  /// Where the rows come from
  private(set) var origins: TableOrigins

  /// Is a row valid? Without invariants, it is if all its values fit the types.
  private(set) var valid: [Bool]

  /// The rows that are only not valid because of the row invariant
  private(set) var failures: [Int] = []

  /// The rows that are only not valid because of the table invariant
  private(set) var violations: [Int] = []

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
    var misfits: [Int: [Int: TableValue]] = [:]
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
      let index = try source.columns.index(of: column, position: position,
                                           isEmpty: source.rows.isEmpty)
      var converted: [TableValue]? = nil
      if column.type == .automatic {
        (column.type, converted) = index.map { source.typedColumn($0) } ?? (.string, nil)
      }
      resolved.append(column)
      sourceColumns.append(index)
      guard let index else {
        values.append(Array(repeating: .missing, count: source.rows.count))
        continue
      }
      values.append(converted ?? source.rows.indices.map { row in
        if let value = source.rows[row][index].converted(to: column.type, from: source.format) {
          return value
        }
        valid[row] = false
        misfits[position, default: [:]][row] = source.rows[row][index]
        return .missing
      })
    }
    self.columns = resolved
    self.misfits = misfits
    self.sourceColumns = sourceColumns
    self.origins = source.origins
    self.values = values
    self.valid = valid
  }

  /// Returns the position of a column.
  func index(of name: String) -> Int? {
    return self.columns.firstIndex { $0.name == name }
  }

  /// What the source contains for a value, also if it does not fit the type of its column
  func original(row: Int, column: Int) -> TableValue {
    return self.misfits[column]?[row] ?? self.values[column][row]
  }

  // MARK: - Edits

  /// Shows an edit of the user until the table is loaded again. `value` is what the source
  /// contains then. A new row follows after the last one.
  mutating func set(_ value: TableValue,
                    row: Int,
                    column: Int,
                    from format: TableRows.Format = .typed) {
    while row >= self.rowCount {
      for index in self.values.indices {
        self.values[index].append(.missing)
      }
      self.valid.append(true)
    }
    let converted = value.converted(to: self.columns[column].type, from: format)
    self.values[column][row] = converted ?? .missing
    self.misfits[column]?[row] = nil
    if converted == nil {
      self.misfits[column, default: [:]][row] = value
      self.valid[row] = false
    } else if self.misfits[column]?.isEmpty ?? false {
      self.misfits[column] = nil
    }
  }

  /// Adds empty rows at the end.
  mutating func addRows(_ count: Int) {
    guard count > 0 else {
      return
    }
    for index in self.values.indices {
      self.values[index].append(contentsOf: repeatElement(.missing, count: count))
    }
    self.valid.append(contentsOf: repeatElement(true, count: count))
  }

  /// Replaces a value by one of another version of the same table.
  mutating func copy(from other: TableContent, row: Int, to newRow: Int, column: Int) {
    self.values[column][newRow] = other.values[column][row]
    if let misfit = other.misfits[column]?[row] {
      self.misfits[column, default: [:]][newRow] = misfit
    } else if self.misfits[column]?.removeValue(forKey: newRow) != nil,
              self.misfits[column]?.isEmpty ?? false {
      self.misfits[column] = nil
    }
  }

  mutating func setValid(_ isValid: Bool, row: Int) {
    self.valid[row] = isValid
  }

  /// Returns a table with only the given rows. All of them are valid.
  func selecting(_ rows: [Int]) -> TableContent {
    var result = self
    result.values = self.values.map { values in rows.map { values[$0] } }
    result.valid = Array(repeating: true, count: rows.count)
    result.failures = []
    result.violations = []
    result.misfits = [:]
    for (column, values) in self.misfits {
      for (index, row) in rows.enumerated() {
        if let value = values[row] {
          result.misfits[column, default: [:]][index] = value
        }
      }
    }
    return result
  }

  /// Shows that the user has deleted rows until the table is loaded again.
  mutating func remove(_ rows: Set<Int>) {
    let kept = self.valid.indices.filter { !rows.contains($0) }
    let positions = Dictionary(uniqueKeysWithValues: kept.enumerated().map { ($1, $0) })
    self.values = self.values.map { values in kept.map { values[$0] } }
    self.valid = kept.map { self.valid[$0] }
    self.failures = self.failures.compactMap { positions[$0] }
    self.violations = self.violations.compactMap { positions[$0] }
    self.misfits = self.misfits.compactMapValues { values in
      let moved = Dictionary(uniqueKeysWithValues: values.compactMap { row, value in
        positions[row].map { ($0, value) }
      })
      return moved.isEmpty ? nil : moved
    }
  }

  /// Notes that the table has other cells after an edit of the user.
  mutating func setArea(_ area: CellArea) {
    if case .cells(_, let hasNames) = self.origins {
      self.origins = .cells(area, hasNames: hasNames)
    }
  }

  /// Notes that the rows are in the data of the given version after an edit of the user.
  mutating func setVersion(_ version: String) {
    self.origins = .records(version: version)
  }

  // MARK: - Validity

  /// Marks the rows as not valid for which `satisfied` is false.
  mutating func restrict(to satisfied: [Bool]) {
    for (row, isSatisfied) in satisfied.enumerated() where !isSatisfied && self.valid[row] {
      self.valid[row] = false
      self.failures.append(row)
    }
  }

  /// Marks the given rows as not valid, since they violate the table invariant.
  mutating func invalidate(_ rows: [Int]) {
    for row in rows where self.valid[row] {
      self.valid[row] = false
      self.violations.append(row)
    }
  }

  /// The table without the results of its invariants
  var withoutInvariants: TableContent {
    var result = self
    for row in self.failures + self.violations {
      result.valid[row] = true
    }
    result.failures = []
    result.violations = []
    return result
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
/// Where the rows of a table come from, so that an edit of a row finds its place in the source
///
nonisolated enum TableOrigins: Hashable, Sendable {

  /// The place of a single row
  nonisolated enum Origin: Hashable, Sendable {
    /// A row of the sheet, counted from 0
    case cells(row: Int)
    /// A record of a file, counted from 0. Neither the line with the names of the columns nor empty
    /// lines count.
    case record(Int)
    /// The values of the columns that identify a row of a database, in the order of `names`
    case key([TableValue], names: [String])
  }

  /// The rows cannot be found in the source, e.g. those of a query or of a program
  case none
  /// The cells from which the rows were read, with the row with the names of the columns
  case cells(CellArea, hasNames: Bool)
  /// The records of a file. `version` is the digest of the data from which they were read, since the
  /// place of a record is only valid for the same data.
  case records(version: String)
  /// Each row of a database has a key
  case keys([[TableValue]], names: [String])

  subscript(row: Int) -> Origin? {
    switch self {
      case .none:
        return nil
      case .cells(let area, let hasNames):
        return .cells(row: area.rows.lowerBound + (hasNames ? 1 : 0) + row)
      case .records:
        return .record(row)
      case .keys(let keys, let names):
        return keys.indices.contains(row) ? .key(keys[row], names: names) : nil
    }
  }
}

///
/// The columns of the source of a table, from which the user can choose
///
nonisolated struct TableSourceColumns: Hashable, Sendable {
  var names: [String]

  /// Are the names made up, since the source has none? Columns are then also found by position.
  var hasPlaceholderNames = false

  /// May names be missing if no row has a value for them?
  var hasOptionalNames = false

  /// Returns the position of the column of the source from which `column` comes, which has the
  /// given position in the table; nil if no row has a value for it. Throws an error if the source
  /// does not have it. `isEmpty` tells that the source has no rows.
  func index(of column: TableColumn, position: Int, isEmpty: Bool = false) throws -> Int? {
    if self.hasPlaceholderNames {
      let index = column.sourceName.map { self.names.firstIndex(of: $0) } ?? position
      if let index, index < self.names.count {
        return index
      } else if isEmpty {
        return nil
      }
      throw TableError("The source has only \(self.names.count) columns.")
    }
    let name = column.sourceName ?? column.name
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

  var columns: TableSourceColumns
  var rows: [[TableValue]]
  var format: Format = .typed
  var origins = TableOrigins.none

  /// The types of the columns, if the source knows them
  var types: [ColumnType]? = nil

  /// Rows with too few or too many values
  var incompleteRows: [Int] = []

  init(names: [String], rows: [[TableValue]], format: Format = .typed) {
    self.columns = TableSourceColumns(names: names)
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
      self.columns.hasPlaceholderNames = true
      self.origins = .cells(area, hasNames: false)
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
    self.origins = .cells(area, hasNames: true)
  }

  /// Creates rows from objects or mappings. The columns are in the order in which their names
  /// appear first.
  init(objects: [[(key: String, value: TableValue)]], format: Format, version: String = "") {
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
    self.columns.hasOptionalNames = true
    self.origins = .records(version: version)
  }

  /// The columns of the source, except for empty ones without a name and for a column `valid?`,
  /// which comes from another table
  fileprivate var automaticColumns: [TableColumn] {
    return self.columns.names.filter { !$0.isEmpty && $0 != TableColumn.validName }.map {
      TableColumn($0, .automatic)
    }
  }

  /// Returns the type of a column. If this needs the values in this type, and all of them fit, they
  /// are also returned, since the conversion takes most of the time.
  fileprivate func typedColumn(_ index: Int) -> (ColumnType, [TableValue]?) {
    if let type = self.types?[index] {
      return (type, nil)
    }
    let all = self.rows.map { $0[index] }
    let values = all.lazy.filter { $0 != .missing }
    if self.format != .typed, values.allSatisfy({ $0.string != nil }) {
      guard !values.isEmpty, !values.contains(where: { $0.hasLeadingZero }) else {
        return (.string, all)
      }
      let candidates: [ColumnType] =
        self.format == .text ? [.integer, .double, .boolean, .date] : [.date]
      for type in candidates {
        if let converted = self.converted(all, to: type) {
          return (type, converted)
        }
      }
      return (.string, all)
    }
    return (self.mostFrequentType(of: values), nil)
  }

  /// Returns nil if one of the values does not fit.
  private func converted(_ values: [TableValue], to type: ColumnType) -> [TableValue]? {
    var result: [TableValue] = []
    for value in values {
      guard let new = value.converted(to: type, from: self.format) else {
        return nil
      }
      if result.isEmpty {
        result.reserveCapacity(values.count)
      }
      result.append(new)
    }
    return result
  }

  private func mostFrequentType(of values: some Sequence<TableValue>) -> ColumnType {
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
        let parts = Calendar.gregorian.dateComponents(
          [.year, .month, .day, .hour, .minute, .second], from: date)
        guard var cellDate = CellDate(parts) else {
          return ""
        }
        if cellDate.time == CellDate.Time(hour: 0, minute: 0) {
          cellDate.time = nil
        }
        return cellDate.text.replacing("T", with: " ")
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
          let date = Calendar.gregorian.date(from: cellDate.components) else {
      return nil
    }
    self = date
  }
}
