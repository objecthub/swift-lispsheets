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

  /// The rows of the source that the user has changed, as they were loaded
  let loaded: TableContent

  /// These rows without the results of the invariants
  let base: TableContent

  let table: TableDefinition

  /// See `EngineTable.draftVersion`
  private(set) var version: UUID?

  private(set) var changes: TableChanges

  /// The rows with the changes. Deleted rows are missing, and new ones follow at the end.
  private(set) var content: TableContent

  /// The records that are not deleted; nil if these are all
  private var records: [Int]? = nil

  private struct Check {
    var isValid: Bool
    /// Has nothing changed since the check?
    var isCurrent = true
  }

  /// The records that do not satisfy the row invariant; nil if all records have to be checked, since
  /// this was not done when they were loaded
  private(set) var baseFailures: Set<Int>?

  /// Results of the row invariant for the other rows. An outdated result is shown until there is a
  /// new one.
  private var checks: [Row: Check] = [:]

  /// The error of the row invariant, if it has failed for a row that was checked here
  private var checkError: (row: Row?, message: String)? = nil

  /// The same for the records that were checked when they were loaded
  private var baseError: InvariantFailure? = nil

  /// The result of the table invariant, and the rows that violate it. An outdated result is shown
  /// until there is a new one.
  private var tableResult: TableInvariantResult? = nil
  private var violations: Set<Row> = []
  private(set) var isTableChecked = false

  /// Has the user asked for the table invariant?
  private var hasBeenChecked = false

  /// Has the user stopped the checks? They start again after the next edit.
  private var isStopped = false

  /// `state` is that of the saved table if `content` comes from there. Otherwise, `failures` has the
  /// records that do not satisfy the row invariant if they are known. `previous` provides results
  /// for rows that are the same.
  init(_ content: TableContent,
       _ table: TableDefinition,
       _ changes: TableChanges,
       state: TableState?,
       failures: Set<Int>? = nil,
       version: UUID?,
       previous: ModifiedTable? = nil) {
    self.loaded = content
    self.base = content.withoutInvariants
    self.table = table
    self.changes = changes
    self.version = version
    self.content = self.base
    self.baseFailures = table.activeInvariant == nil ? [] :
      state == nil ? failures : Set(content.failures)
    self.baseError = state?.invariantFailure
    if table.requestedTableInvariant == nil, let result = state?.invariantResult {
      self.tableResult = result
      if case .violated(let rows) = result {
        self.violations = Set(rows.map { .record($0) })
      }
    }
    if let previous, previous.version == version, previous.table.hasSameContent(as: table),
       previous.loaded == content {
      self.takeOver(previous)
    }
    self.build()
  }

  private mutating func takeOver(_ previous: ModifiedTable) {
    let changes = self.changes
    self.checks = previous.checks.filter { previous.changes[$0.key] == changes[$0.key] }
    self.checkError = previous.checkError.flatMap { error in
      error.row.map { previous.changes[$0] == changes[$0] } ?? true ? error : nil
    }
    self.hasBeenChecked = previous.hasBeenChecked
    self.isTableChecked = previous.isTableChecked && previous.changes == changes
    if self.isTableChecked || self.table.requestedTableInvariant == nil {
      self.tableResult = previous.tableResult
      self.violations = previous.violations
    }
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
    self.updateValidity()
  }

  /// Replaces the changes. Only the rows that differ are changed, unless rows were added or deleted.
  mutating func update(to changes: TableChanges) {
    let old = self.changes
    guard changes.deleted == old.deleted && changes.added.count >= old.added.count else {
      // The state of the saved table is already known
      var new = self
      new.changes = changes
      new.takeOver(self)
      new.isStopped = false
      new.build()
      self = new
      return
    }
    self.changes = changes
    self.isStopped = false
    self.content.addRows(changes.added.count - old.added.count)
    self.discardTableResult()
    let rows = Set(old.rows).union(changes.rows).filter { old[$0] != changes[$0] }
    for row in rows {
      if changes[row].isEmpty && self.baseFailures != nil {
        // The result for the record as it was loaded counts again
        self.checks[row] = nil
      } else if self.checks[row] != nil {
        self.checks[row]?.isCurrent = false
      } else if case .record(let index) = row, self.baseFailures?.contains(index) ?? false {
        self.checks[row] = Check(isValid: false, isCurrent: false)
      }
      if let error = self.checkError, error.row == nil || error.row == row {
        self.checkError = nil
      }
      self.show(row, self.columns(Set(old[row].keys).union(changes[row].keys)))
      if let position = self.position(of: row) {
        self.updateValidity(row, position)
      }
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

  /// Has a column an automatic type, and no values that determine it? Then it accepts everything
  /// until the table is saved. Its type is text.
  private func isUntyped(_ column: Int) -> Bool {
    let column = self.base.columns[column]
    return column.type == .string && !self.table.columns.contains {
      $0.name == column.name && $0.type != .automatic
    } && self.base.index(of: column.name).map { index in
      self.base.values[index].allSatisfy { $0 == .missing }
    } ?? false
  }

  private mutating func show(_ row: Row, _ columns: [Int]) {
    guard let position = self.position(of: row) else {
      return
    }
    let values = self.changes[row]
    for column in columns {
      let name = self.sourceName(ofColumn: column) ?? ""
      if let text = values[name] {
        // The types of the columns stay the same until the table is saved and loaded again
        var value = self.table.source.value(ofChange: text)
        if value != .missing && value.string == nil && self.isUntyped(column) {
          value = .string(value.text)
        }
        self.content.set(value, row: position, column: column,
                         from: self.table.source.changeFormat)
      } else if case .record(let index) = row {
        self.content.copy(from: self.base, row: index, to: position, column: column)
      } else {
        self.content.set(.missing, row: position, column: column)
      }
    }
  }

  // MARK: - Validity

  /// Do all values of a row fit the types of their columns? A record can also have too few or too
  /// many values.
  private func fitsTypes(_ row: Row, _ position: Int) -> Bool {
    guard !self.content.misfits.contains(where: { $0.value[position] != nil }) else {
      return false
    }
    if case .record(let index) = row, !self.base.valid[index] {
      return self.base.misfits.contains { $0.value[index] != nil }
    }
    return true
  }

  private func satisfiesInvariant(_ row: Row) -> Bool {
    if let check = self.checks[row] {
      return check.isValid
    }
    if case .record(let index) = row {
      return !(self.baseFailures?.contains(index) ?? false)
    }
    return true
  }

  private mutating func updateValidity(_ row: Row, _ position: Int) {
    self.content.setValid(self.fitsTypes(row, position) && self.satisfiesInvariant(row) &&
                            !self.violations.contains(row), row: position)
  }

  /// Sets for all rows whether they are valid.
  private mutating func updateValidity() {
    var positions = Set(self.base.invalidRows.compactMap { self.position(of: .record($0)) })
    for rows in self.content.misfits.values {
      positions.formUnion(rows.keys)
    }
    let rows = (self.baseFailures ?? []).map { Row.record($0) } + self.violations + self.checks.keys +
      self.changes.rows
    positions.formUnion(rows.compactMap { self.position(of: $0) })
    positions.formUnion(self.content.invalidRows)
    for position in positions {
      if let row = self.origin(of: position) {
        self.updateValidity(row, position)
      }
    }
  }

  // MARK: - Checks

  /// The rows for which the row invariant has to be checked
  private var uncheckedRows: [Row] {
    guard self.table.activeInvariant != nil else {
      return []
    }
    let rows = self.baseFailures != nil ? self.changes.rows :
      (0..<self.content.rowCount).compactMap { self.origin(of: $0) }
    return rows.filter { !(self.checks[$0]?.isCurrent ?? false) && self.position(of: $0) != nil }
  }

  /// Do the invariants have to be checked that are checked automatically?
  var needsCheck: Bool {
    return !self.isStopped && (self.table.automaticTableInvariant != nil && !self.isTableChecked ||
                                 !self.uncheckedRows.isEmpty)
  }

  /// Returns the rows for which the row invariant has to be checked, and only their values.
  var unchecked: (rows: [Row], content: TableContent) {
    let rows = self.uncheckedRows
    return (rows, self.content.selecting(rows.compactMap { self.position(of: $0) }))
  }

  /// Sets the results of the row invariant for the rows of `unchecked`.
  mutating func setChecks(_ satisfied: [Bool], _ failure: InvariantFailure?, of rows: [Row]) {
    for (row, isValid) in zip(rows, satisfied) {
      self.checks[row] = Check(isValid: isValid)
      if let position = self.position(of: row) {
        self.updateValidity(row, position)
      }
    }
    if let failure {
      self.checkError = (failure.row.map { rows[$0] }, failure.message)
    }
  }

  /// The rows for the table invariant, which can read the results of the row invariant
  var contentForTableInvariant: TableContent {
    var table = self
    table.violations = []
    table.updateValidity()
    return table.content
  }

  mutating func setTableResult(_ result: TableInvariantResult) {
    self.tableResult = result
    self.violations = []
    if case .violated(let rows) = result {
      self.violations = Set(rows.compactMap { self.origin(of: $0) })
    }
    self.isTableChecked = true
    self.hasBeenChecked = true
    self.updateValidity()
  }

  /// Has to be called when rows have changed. An automatic invariant is checked soon, so its result
  /// stays visible until then.
  private mutating func discardTableResult() {
    self.isTableChecked = false
    if self.table.requestedTableInvariant != nil && self.tableResult != nil {
      self.tableResult = nil
      self.violations = []
      self.updateValidity()
    }
  }

  /// Has to be called if something has changed that the invariants have read.
  mutating func discardChecks(version: UUID?) {
    self.version = version
    self.isStopped = false
    for row in self.checks.keys {
      self.checks[row]?.isCurrent = false
    }
    self.discardTableResult()
  }

  /// Has to be called when the user has stopped the checks.
  mutating func stopChecks() {
    self.isStopped = true
  }

  /// Takes over the results of checks that were made with an earlier version of this table.
  mutating func merge(_ checked: ModifiedTable) {
    guard checked.version == self.version, checked.table.hasSameContent(as: self.table),
          checked.loaded == self.loaded else {
      return
    }
    if checked.changes == self.changes {
      self = checked
      return
    }
    for (row, check) in checked.checks where checked.changes[row] == self.changes[row] {
      self.checks[row] = check
    }
    if let error = checked.checkError,
       error.row.map({ checked.changes[$0] == self.changes[$0] }) ?? true {
      self.checkError = error
    }
    self.updateValidity()
  }

  // MARK: - Interface

  /// The first error of the row invariant, with the position of the row
  private var failure: InvariantFailure? {
    if let error = self.checkError {
      return InvariantFailure(row: error.row.flatMap { self.position(of: $0) },
                              message: error.message)
    }
    guard let error = self.baseError, self.table.activeInvariant != nil else {
      return nil
    }
    guard let index = error.row else {
      return error
    }
    // The error is gone if the row has changed
    return self.changes[.record(index)].isEmpty && self.checks[.record(index)] == nil ?
      self.position(of: .record(index)).map {
        InvariantFailure(row: $0, message: error.message)
      } : nil
  }

  private var shownTableResult: TableInvariantResult? {
    guard self.table.activeTableInvariant != nil, case .violated = self.tableResult,
          !self.violations.isEmpty else {
      return self.table.activeTableInvariant == nil ? nil : self.tableResult
    }
    let rows = self.violations.compactMap { self.position(of: $0) }.sorted()
    return rows.isEmpty ? nil : .violated(rows)
  }

  /// Returns what the interface shows of the table. `state` is that of the saved table.
  func shownState(_ state: TableState) -> TableState {
    var state = state
    state.content = self.content
    state.error = nil
    state.invariantFailure = self.failure
    state.invariantResult = self.shownTableResult
    state.hasBeenChecked = state.hasBeenChecked || self.hasBeenChecked
    return state
  }

  /// The rows with the results of the invariants, as if they had been loaded
  var contentAsLoaded: TableContent {
    var content = self.content
    var satisfied = Array(repeating: true, count: content.rowCount)
    for position in content.invalidRows {
      if let row = self.origin(of: position) {
        content.setValid(self.fitsTypes(row, position), row: position)
        satisfied[position] = self.satisfiesInvariant(row)
      }
    }
    content.restrict(to: satisfied)
    content.invalidate(self.violations.compactMap { self.position(of: $0) })
    return content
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
