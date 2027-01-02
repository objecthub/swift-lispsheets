//
//  ModifiedTable.swift
//  LispSheets
//

import Foundation

///
/// The rows of a table with the changes of the user that are not saved in its source yet. Formulas
/// and programs do not see these rows.
///
/// An edit only changes its own rows, so its duration hardly depends on the size of the table. Like
/// `TableContent`, this belongs to no interpreter.
///
nonisolated struct ModifiedTable: Sendable {
  typealias Row = TableChanges.Row

  /// The rows of the source that the user has changed
  let base: TableContent

  let table: TableDefinition

  private(set) var changes: TableChanges

  /// The rows with the changes. Deleted rows are missing, and new ones follow at the end.
  private(set) var content: TableContent

  /// The records that are not deleted; nil if these are all
  private var records: [Int]? = nil

  /// Which changed rows satisfy the row invariant? Rows that were not checked since their last
  /// change are missing.
  private var checks: [Row: Bool] = [:]

  /// The error of the row invariant, if it has failed for a changed row
  private(set) var invariantError: (row: Row?, message: String)? = nil

  /// `previous` provides results of the row invariant for rows that are the same.
  init(_ base: TableContent,
       _ table: TableDefinition,
       _ changes: TableChanges,
       previous: ModifiedTable? = nil) {
    self.base = base
    self.table = table
    self.changes = changes
    self.content = base
    if let previous, previous.base == base, previous.table.hasSameContent(as: table) {
      self.checks = previous.checks.filter { previous.changes[$0.key] == changes[$0.key] }
      self.invariantError = previous.invariantError
    }
    self.build()
  }

  private var recordCount: Int {
    return self.records?.count ?? self.base.rowCount
  }

  /// Returns where a row comes from; nil if it does not exist.
  func origin(of row: Int) -> Row? {
    guard row >= 0 && row < self.content.rowCount else {
      return nil
    }
    let count = self.recordCount
    return row < count ? .record(self.records?[row] ?? row) : .added(row - count)
  }

  /// Returns the position of a row; nil if it is deleted.
  func position(of row: Row) -> Int? {
    switch row {
      case .added(let index):
        return self.changes.added.indices.contains(index) ? self.recordCount + index : nil
      case .record(let index):
        guard index < self.base.rowCount else {
          return nil
        }
        guard let records = self.records else {
          return index
        }
        let position = records.partitionIndex { $0 >= index }
        return position < records.count && records[position] == index ? position : nil
    }
  }

  // MARK: - Changes

  private mutating func build() {
    self.content = self.base
    let deleted = self.changes.deleted.filter { $0 < self.base.rowCount }
    self.records = deleted.isEmpty ? nil : self.base.valid.indices.filter { !deleted.contains($0) }
    if !deleted.isEmpty {
      self.content.remove(deleted)
    }
    self.content.addRows(self.changes.added.count)
    for row in self.changes.rows {
      self.show(row, self.columns(self.changes[row].keys))
    }
  }

  /// Replaces the changes. Only the rows that differ are changed, unless rows were added or deleted.
  mutating func update(to changes: TableChanges) {
    let old = self.changes
    guard changes.deleted == old.deleted && changes.added.count >= old.added.count else {
      self = ModifiedTable(self.base, self.table, changes, previous: self)
      return
    }
    self.changes = changes
    self.content.addRows(changes.added.count - old.added.count)
    let rows = Set(old.rows).union(changes.rows).filter { old[$0] != changes[$0] }
    for row in rows {
      self.checks[row] = nil
      if let error = self.invariantError, error.row == nil || error.row == row {
        self.invariantError = nil
      }
      self.show(row, self.columns(Set(old[row].keys).union(changes[row].keys)))
    }
  }

  /// The positions of the columns that have one of the given columns of the source
  private func columns(_ names: some Collection<String>) -> [Int] {
    return self.content.columns.indices.filter { index in
      self.sourceName(ofColumn: index).map { names.contains($0) } ?? false
    }
  }

  /// Returns the name that a column of the table has in the changes.
  func sourceName(ofColumn index: Int) -> String? {
    return self.table.source.changeName(ofColumn: index, self.content)
  }

  private mutating func show(_ row: Row, _ columns: [Int]) {
    guard let position = self.position(of: row) else {
      return
    }
    let values = self.changes[row]
    for column in columns {
      let name = self.sourceName(ofColumn: column) ?? ""
      if let text = values[name] {
        self.content.set(self.table.source.value(ofChange: text), row: position, column: column,
                         from: self.table.source.changeFormat)
      } else if case .record(let index) = row {
        self.content.copy(from: self.base, row: index, to: position, column: column)
      } else {
        self.content.set(.missing, row: position, column: column)
      }
    }
    self.updateValidity(row, position)
  }

  // MARK: - Validity

  /// Is the type of a column chosen by the user? An automatic type follows when the table is saved
  /// and loaded again, so until then, other values are fine.
  private func hasChosenType(_ column: Int) -> Bool {
    let name = self.content.columns[column].name
    return self.table.columns.first { $0.name == name }.map { $0.type != .automatic } ?? false
  }

  private mutating func updateValidity(_ row: Row, _ position: Int) {
    func hasMisfit(_ content: TableContent, _ row: Int) -> Bool {
      return content.misfits.contains { $0.value[row] != nil && self.hasChosenType($0.key) }
    }
    var isValid = !hasMisfit(self.content, position)
    if isValid, case .record(let index) = row, !self.base.valid[index] {
      // It can have too few or too many values. The result of an invariant is only known later.
      isValid = self.changes[row].isEmpty ? false :
        self.table.activeInvariant != nil || self.table.activeTableInvariant != nil ||
          hasMisfit(self.base, index)
    }
    self.content.setValid(isValid && (self.checks[row] ?? true), row: position)
  }

  /// The changed rows for which the row invariant has to be checked
  var uncheckedRows: [Row] {
    return self.table.activeInvariant == nil ? [] : self.changes.rows.filter {
      self.checks[$0] == nil && self.position(of: $0) != nil
    }
  }

  /// Returns only the given rows, for checking them.
  func content(of rows: [Row]) -> TableContent {
    return self.content.selecting(rows.compactMap { self.position(of: $0) })
  }

  /// Sets the results of the row invariant for rows as they were in `checked`. Rows that the user
  /// has changed since are left out.
  mutating func setChecks(_ results: [Row: Bool],
                          _ error: (row: Row?, message: String)?,
                          of checked: TableChanges) {
    var hasError = false
    for (row, isValid) in results where checked[row] == self.changes[row] {
      guard let position = self.position(of: row) else {
        continue
      }
      self.checks[row] = isValid
      self.updateValidity(row, position)
      hasError = hasError || error.map { $0.row == nil || $0.row == row } ?? false
    }
    if hasError {
      self.invariantError = error
    }
  }
}

nonisolated extension TableSource {

  /// Can the rows of the table be changed and saved?
  var isSavable: Bool {
    switch self {
      case .csv, .json:
        return true
      default:
        return false
    }
  }

  fileprivate var changeFormat: TableRows.Format {
    if case .json = self {
      return .tree
    }
    return .text
  }

  /// Returns the name of a column in `TableChanges`: that in the source, or its position if the
  /// source has no names. It is nil if the source does not have the column.
  func changeName(ofColumn index: Int, _ content: TableContent) -> String? {
    guard content.columns.indices.contains(index) else {
      return nil
    }
    let column = content.columns[index]
    if case .csv(_, _, let hasNames) = self {
      guard let field = content.sourceColumns[index] else {
        return nil
      }
      return hasNames ? column.sourceName ?? column.name : TableColumn.placeholderName(field + 1)
    }
    return column.sourceName ?? column.name
  }

  /// Returns the value for a text of `TableChanges`.
  fileprivate func value(ofChange text: String) -> TableValue {
    if case .json = self {
      return (try? TableReader.jsonValue(literal: Array(text.utf8))) ?? .missing
    }
    return text.isEmpty ? .missing : .string(text)
  }

  /// Reads the rows from the data of a file, without the invariants.
  func content(from data: Data, columns: [TableColumn]) throws -> TableContent {
    switch self {
      case .csv(_, let delimiter, let hasNames):
        return try TableContent(try TableReader.csv(data, delimiter: delimiter, hasHeader: hasNames),
                                columns: columns)
      case .json:
        return try TableContent(try TableReader.json(data), columns: columns)
      default:
        throw TableError("The source of the table has no text that can be edited.")
    }
  }
}

nonisolated private extension Array where Element == Int {
  /// Returns the first index whose element satisfies the predicate. All later ones satisfy it, too.
  func partitionIndex(_ predicate: (Int) -> Bool) -> Int {
    var (low, high) = (0, self.count)
    while low < high {
      let middle = (low + high) / 2
      if predicate(self[middle]) {
        high = middle
      } else {
        low = middle + 1
      }
    }
    return low
  }
}
