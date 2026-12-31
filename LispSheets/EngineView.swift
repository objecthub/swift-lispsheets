//
//  EngineView.swift
//  LispSheets
//

import Foundation
import LispKit
import LispKitCS

///
/// The active view of a sheet in the interpreter. It finds the rows that the view shows, and
/// finds them again when something changes that this depends on. Until then, it is pending, like a
/// formula.
///
nonisolated final class EngineView {

  /// What the rows depend on besides the contents of cells
  nonisolated struct Input: Hashable, Sendable {
    var definition: SheetView
    let frozenRows: Int
    let mergedAreas: MergedAreas
    /// The names of the columns of tables are a header.
    let tables: [TableDefinition]
    /// Formulas that the user has stopped, which are not computed
    var stopped: Set<CellPosition> = []

    init(_ definition: SheetView, in sheet: WorkbookSheet, stopped: Set<CellPosition> = []) {
      self.definition = definition
      // This has no effect on the filters
      self.definition.name = ""
      self.definition.hiddenColumns = IndexRanges()
      self.definition.hiddenRows = IndexRanges()
      self.definition.filters = definition.filters.mapValues(\.applied)
      self.frozenRows = sheet.layout.frozenRows
      self.mergedAreas = sheet.layout.mergedAreas
      self.tables = sheet.tables
      self.stopped = stopped
    }
  }

  unowned let sheet: EngineSheet
  let input: Input

  /// The rows; nil while the view is pending
  fileprivate(set) var state: ViewState? = nil {
    didSet {
      self.hasChanged = true
    }
  }

  /// The rows that were known last, which stay while the expression has a syntax error
  fileprivate var last: ViewState?

  /// For each row whether the row invariant is true; nil if it is not applied
  fileprivate var satisfied: [Bool]? = nil

  /// What the row invariant has read, except for the arguments
  fileprivate var dependencies: [CSDependency] = []

  /// The columns whose values matter, including those of merged cells in them
  private let columns: Set<Int>

  private var hasChanged = true

  init(_ input: Input, sheet: EngineSheet, previous: EngineView? = nil) {
    self.input = input
    self.sheet = sheet
    self.last = previous?.last
    var columns = input.definition.usedColumns
    for area in input.mergedAreas.areas where columns.contains(where: area.columns.contains) {
      columns.insert(area.columns.lowerBound)
    }
    self.columns = columns
  }

  var isPending: Bool {
    return self.state == nil
  }

  func invalidate() {
    self.state = nil
    self.satisfied = nil
    self.dependencies = []
  }

  /// Forgets the last rows, e.g. after rows were inserted.
  func forgetRows() {
    self.last = nil
    self.invalidate()
  }

  /// Can `changes` have an effect on the rows?
  func isAffected(by changes: EngineChanges) -> Bool {
    guard let state = self.state else {
      return false
    }
    let hasChanged = changes.cells(of: self.sheet).contains { pos in
      // Other cells matter for finding the header and the last row
      self.columns.contains(pos.column) || !(state.rows.map {
        $0.lowerBound < pos.row && pos.row < $0.upperBound
      } ?? false)
    }
    return hasChanged || self.dependencies.contains { changes.affect($0) }
  }

  /// Ends the attempt to find the rows when the user stops it.
  func stop() {
    if self.isPending {
      var state = self.last ?? ViewState()
      state.error = "Finding the rows was stopped."
      self.state = state
    }
  }

  /// Returns the state for the interface if it may have changed since the last call.
  func takeChange(previous: ViewState) -> ViewState? {
    guard self.hasChanged else {
      return nil
    }
    self.hasChanged = false
    if let state = self.state {
      return state
    }
    var state = previous
    state.isPending = true
    return state
  }

  /// Returns the cell whose value a row has in a column. All rows of a merged cell have the same.
  fileprivate func cell(column: Int, row: Int) -> CellPosition {
    let pos = CellPosition(column: column, row: row)
    return self.input.mergedAreas[pos]?.first ?? pos
  }

  // MARK: - Values for the filters

  /// A value of a column, for the list of the filter
  nonisolated struct Entry {
    let value: FilterValue
    let key: SortKey
    /// The first cell with the value
    let position: CellPosition
    var count: Int
  }

  /// Returns the values of a column in the rows that the rest of the view shows.
  func entries(ofColumn column: Int) -> [Entry] {
    guard let rows = self.state?.rows else {
      return []
    }
    let others = self.input.definition.filters.filter { $0.key != column && $0.value.isActive }
    var entries: [FilterValue: Entry] = [:]
    for (index, row) in rows.enumerated() where self.satisfied?[index] ?? true {
      let isShown = others.allSatisfy { column, filter in
        self.sheet.filterValue(at: self.cell(column: column, row: row)).map(filter.shows) ?? true
      }
      let pos = self.cell(column: column, row: row)
      if isShown, let value = self.sheet.filterValue(at: pos) {
        entries[value, default: Entry(value: value, key: self.sheet.sortKey(at: pos),
                                      position: pos, count: 0)].count += 1
      }
    }
    return Array(entries.values)
  }

  /// The names of the columns, by the header
  func columnTitle(_ column: Int, in content: WorkbookSheet) -> String {
    return content.columnTitle(column, header: self.state?.header) {
      self.sheet.state(at: $0, previous: nil)
    }
  }

  // MARK: - Row invariants

  /// Applies `predicate` to the rows for which the bytevector `result` contains 0. This becomes 1
  /// if it is true, and 2 if it fails. Returns a pair with `result` and #f, or a pair with the
  /// first row for which it has failed, and the error.
  static let checkerSource = """
    (lambda (predicate columns result)
      (let ((count (bytevector-length result))
            (failure #f))
        (do ((row 0 (+ row 1)))
            ((= row count) (cons result failure))
          (if (= (bytevector-u8-ref result row) 0)
              (guard (e (#t (bytevector-u8-set! result row 2)
                            (if (not failure) (set! failure (cons row e)))))
                (if (apply predicate (map (lambda (column) (vector-ref column row)) columns))
                    (bytevector-u8-set! result row 1)))))))
    """
}

///
/// What the interface knows about the rows of the active view of a sheet
///
nonisolated struct ViewState: Hashable, Sendable {

  /// The rows with content below the header, which the view is about
  var rows: ClosedRange<Int>? = nil

  /// The row with the names of the columns, if the content has shown this
  var header: Int? = nil

  /// The rows that the view hides
  var hidden = IndexRanges()

  /// Why the row invariant is not applied, or the filters cannot be
  var error: String? = nil

  /// The number of rows for which the row invariant has failed. They are hidden.
  var failedCount = 0

  /// The first of these errors
  var failure: Failure? = nil

  /// Do the rows need to be found? Until then, these are the last known ones.
  var isPending = false

  nonisolated struct Failure: Hashable, Sendable {
    let row: Int
    let message: String
  }
}

nonisolated extension RowInvariant {

  /// The columns that exist
  var columnIndices: [Int] {
    return self.columns.compactMap { argument in
      if case .column(let column) = argument {
        return column
      }
      return nil
    }
  }
}

// MARK: - Finding the rows

nonisolated extension TableLoader {

  /// Finds the rows of a view if it is pending. It is still pending if `job` was cancelled
  /// meanwhile. If `runsCode` is false, no formula is computed, and no row invariant applied.
  func load(_ view: EngineView, runsCode: Bool = true, _ job: EvaluationJob?) {
    guard view.isPending,
          let content = self.workbook.currentDocument?[sheet: view.sheet.id] else {
      return
    }
    let compute = { (pos: CellPosition) in
      if runsCode && !view.input.stopped.contains(pos) {
        view.sheet.compute(pos, job)
      }
    }
    let definition = view.input.definition
    let area = StyleArea(columns: nil, rows: definition.rows)
    let cellState = { (pos: CellPosition) in
      compute(pos)
      return view.sheet.state(at: pos, previous: nil)
    }
    var found = content.dataRows(in: area, state: cellState)
    if let rows = found?.rows, found?.header == nil, content.layout.frozenRows == 0,
       rows.count > 1, definition.usedColumns.contains(where: {
         content.isHeader(rows.lowerBound, columns: $0...$0, state: cellState)
       }) {
      // Beside the header, there can be something else, e.g. a limit for the row invariant
      found = (rows.lowerBound, (rows.lowerBound + 1)...rows.upperBound)
    }
    var state = ViewState()
    if let found {
      (state.header, state.rows) = (found.header, found.rows)
      self.apply(definition, found.rows, view, &state, runsCode: runsCode, compute, job)
    }
    if !(job?.isCancelled ?? false) {
      view.last = state
      view.state = state
    } else {
      view.invalidate()
    }
  }

  private func apply(_ definition: SheetView,
                     _ rows: ClosedRange<Int>,
                     _ view: EngineView,
                     _ state: inout ViewState,
                     runsCode: Bool,
                     _ compute: (CellPosition) -> Void,
                     _ job: EvaluationJob?) {
    var shown = Array(repeating: true, count: rows.count)
    /// Returns a formula in a column that has no result
    func pendingCell(_ column: Int) -> CellPosition? {
      for row in rows {
        let pos = view.cell(column: column, row: row)
        if view.sheet.isPending(pos) {
          compute(pos)
          if view.sheet.isPending(pos) {
            return pos
          }
        }
      }
      return nil
    }
    func message(_ pos: CellPosition) -> String {
      return runsCode ? "The formula in \(pos) was not computed." :
        "The formula in \(pos) is not computed until you trust the workbook."
    }
    for (column, filter) in definition.filters where filter.isActive {
      if let pos = pendingCell(column) {
        state.error = message(pos)
        continue
      }
      for (index, row) in rows.enumerated() where shown[index] {
        let value = view.sheet.filterValue(at: view.cell(column: column, row: row))
        shown[index] = value.map { filter.shows($0) } ?? true
      }
    }
    if let invariant = definition.activeInvariant, !(job?.isCancelled ?? false) {
      do {
        if let error = definition.definitionError {
          throw TableError(error)
        } else if !runsCode {
          throw TableError("The row invariant is not applied until you trust the workbook.")
        }
        for column in invariant.columnIndices {
          if let pos = pendingCell(column) {
            throw TableError(message(pos))
          }
        }
        let results = try self.check(invariant, rows, view, job)
        view.satisfied = results.values.map { $0 == 1 }
        for (index, value) in results.values.enumerated() where shown[index] {
          shown[index] = value == 1
          state.failedCount += value == 1 || value == 0 ? 0 : 1
        }
        if state.failedCount > 0 {
          // The first failure can be in a row that a filter hides
          state.failure = results.failures.min { $0.row < $1.row }
        }
      } catch let error as InvariantSyntaxError {
        if let last = view.last, last.rows == rows {
          state = last
          state.error = error.message
          return
        }
        state.error = error.message
      } catch let error as RuntimeError {
        state.error = error.message
      } catch {
        state.error = error.localizedDescription
      }
    }
    var index = 0
    while index < shown.count {
      let start = index
      while index < shown.count && !shown[index] {
        index += 1
      }
      if start < index {
        state.hidden.insert((rows.lowerBound + start)...(rows.lowerBound + index - 1))
      }
      index += 1
    }
  }

  /// The expression of a row invariant cannot be read.
  private struct InvariantSyntaxError: Error {
    let message: String
  }

  /// Calls the procedure of a row invariant for all rows. Returns 1 for each row for which it is
  /// true, 0 where it is false, and another number where it has failed.
  private func check(_ invariant: RowInvariant,
                     _ rows: ClosedRange<Int>,
                     _ view: EngineView,
                     _ job: EvaluationJob?) throws -> (values: [UInt8],
                                                       failures: [ViewState.Failure]) {
    let sheet = view.sheet
    let cs = self.workbook.engine.cs
    let options = SchemeEngine.options(invariant.syntax)
    do {
      _ = try cs.makeFormula(invariant.predicate, options: options, in: sheet.env)
    } catch let error as RuntimeError {
      throw InvariantSyntaxError(message: error.message)
    }
    let columns = invariant.columnIndices
    // The procedure is not called with cells that have an error
    var failures: [ViewState.Failure] = []
    var skipped: [UInt8] = Array(repeating: 0, count: rows.count)
    for (index, row) in rows.enumerated() {
      for column in columns {
        if case .error = sheet.filterValue(at: view.cell(column: column, row: row)) {
          skipped[index] = 3
          if failures.isEmpty {
            let pos = view.cell(column: column, row: row)
            failures.append(.init(row: row, message: sheet.state(at: pos, previous: nil)?.error ??
                                    ""))
          }
          break
        }
      }
    }
    // The procedure can read cells and tables, also if it fails
    var dependencies: [CSDependency] = []
    defer {
      view.dependencies = dependencies
    }
    let result = try self.call(in: sheet, &dependencies, job) {
      let predicate = try cs.makeFormula(invariant.predicate, options: options, in: sheet.env)
      // It is checked first, so that not every row has the same error
      let check = Procedure("check-row-invariant", { (value: Expr) throws -> Expr in
        guard case .procedure(let procedure) = value else {
          throw RuntimeError.custom("error", "the value of the expression is not a procedure", [])
        }
        guard procedure.arityAccepted(columns.count) else {
          throw RuntimeError.custom("error", columns.count == 1 ?
                                      "the procedure does not accept 1 argument" :
                                      "the procedure does not accept $0 arguments",
                                    [.makeNumber(columns.count)])
        }
        return value
      })
      let arguments = Procedure("columns", { () -> Expr in
        .makeList(Exprs(columns.map { column in
          .vector(Collection(kind: .immutableVector, exprs: Exprs(rows.map { row in
            (try? sheet.value(at: view.cell(column: column, row: row))) ?? .void
          })))
        }))
      })
      let result = Procedure("rows", { () -> Expr in .bytes(MutableBox(skipped)) })
      let expr = Expr.makeList(self.viewChecker,
                               .makeList(.procedure(check), predicate.expr),
                               .makeList(.procedure(arguments)), .makeList(.procedure(result)))
      let code = try Compiler.compile(expr: .makeList(expr), in: sheet.env, optimize: true)
      return (Procedure(CSContext.topLevelName, code), [])
    }
    guard case .pair(.bytes(let values), let failure) = result else {
      throw TableError("The row invariant could not be checked.")
    }
    if case .pair(.fixnum(let row), let error) = failure {
      let message: String
      if case .error(let error) = error {
        message = error.message
      } else {
        message = error.description
      }
      failures.append(.init(row: rows.lowerBound + Int(row), message: message))
    }
    return (values.value, failures)
  }
}
