//
//  WorkbookProcedures.swift
//  LispSheets
//

import Foundation
import LispKit
import LispKitCS
import TabularData
#if os(macOS)
import AppKit
#else
import UIKit
#endif

///
/// The native part of the library `(lispsheets workbook)`, which gives code access to its
/// workbook. `Workbook.sld` contains the rest and exports the procedures. All code of a workbook
/// can use them without importing the library.
///
/// Procedures that write only work while a program runs that may write (see `WorkbookRun`).
///
nonisolated final class WorkbookProcedures: NativeLibrary {

  /// The name of the library that exports the procedures
  static let libraryName = ["lispsheets", "workbook"]

  /// The name of the library that finds the rows of views. The others export its procedures.
  static let viewLibraryName = ["lispsheets", "workbook", "view"]

  /// Writing more cells, or inserting more rows, at once is an error, since it is most likely a
  /// mistake.
  static let maxCells = 1_000_000

  /// Set when the workbook is created
  weak var workbook: EngineWorkbook? = nil

  /// The procedures of `value-equality`. There is one for each type, so code can recognize them.
  private var equalities: [ValueType: Procedure] = [:]

  /// Registers the library with the library manager of `context`. The CS context of `context` has
  /// to be created before the library is imported.
  static func register(in context: Context) throws {
    try context.libraries.register(libraryType: WorkbookProcedures.self)
    try context.registerLibrary(resource: "View")
    try context.registerLibrary(resource: "Workbook")
  }

  required init(in context: Context) throws {
    try super.init(in: context)
  }

  override class var name: [String] {
    return WorkbookProcedures.libraryName + ["native"]
  }

  override func declarations() {
    self.define(Procedure("workbook-sheets", self.workbookSheets))
    self.define(Procedure("workbook-sheet", self.workbookSheet))
    self.define(Procedure("cell-set!", self.cellSet))
    self.define(Procedure("cell-clear!", self.cellClear))
    self.define(Procedure("cell-formula", self.cellFormula))
    self.define(Procedure("cell-formula-set!", self.cellFormulaSet))
    self.define(Procedure("cell-input", self.cellInput))
    self.define(Procedure("cell-input-set!", self.cellInputSet))
    self.define(Procedure("range-set!", self.rangeSet))
    self.define(Procedure("range-clear!", self.rangeClear))
    self.define(Procedure("range-fill!", self.rangeFill))
    self.define(Procedure("range-autofill!", self.rangeAutofill))
    self.define(Procedure("pending-sort-cells", self.pendingSortCells))
    self.define(Procedure("sort-range!", self.sortRange))
    self.define(Procedure("search-range", self.searchRange))
    self.define(Procedure("pending-range-cells", self.pendingRangeCells))
    self.define(Procedure("find-cells", self.findCells))
    self.define(Procedure("range-replace!", self.rangeReplace))
    self.define(Procedure("range-merge!", self.rangeMerge))
    self.define(Procedure("range-unmerge!", self.rangeUnmerge))
    self.define(Procedure("merged-ranges", self.mergedRanges))
    self.define(Procedure("cell-merged-range", self.cellMergedRange))
    self.define(Procedure("rows-insert!", self.rowsInsert))
    self.define(Procedure("rows-delete!", self.rowsDelete))
    self.define(Procedure("columns-insert!", self.columnsInsert))
    self.define(Procedure("columns-delete!", self.columnsDelete))
    self.define(Procedure("rows-move!", self.rowsMove))
    self.define(Procedure("columns-move!", self.columnsMove))
    self.define(Procedure("column-count", self.columnCount))
    self.define(Procedure("row-count", self.rowCount))
    self.define(Procedure("columns-add!", self.columnsAdd))
    self.define(Procedure("rows-add!", self.rowsAdd))
    self.define(Procedure("column-width", self.columnWidth))
    self.define(Procedure("column-width-set!", self.columnWidthSet))
    self.define(Procedure("row-height", self.rowHeight))
    self.define(Procedure("row-height-set!", self.rowHeightSet))
    self.define(Procedure("columns-hide!", self.columnsHide))
    self.define(Procedure("columns-unhide!", self.columnsUnhide))
    self.define(Procedure("hidden-columns", self.hiddenColumns))
    self.define(Procedure("rows-hide!", self.rowsHide))
    self.define(Procedure("rows-unhide!", self.rowsUnhide))
    self.define(Procedure("hidden-rows", self.hiddenRows))
    self.define(Procedure("frozen-columns", self.frozenColumns))
    self.define(Procedure("frozen-columns-set!", self.frozenColumnsSet))
    self.define(Procedure("frozen-rows", self.frozenRows))
    self.define(Procedure("frozen-rows-set!", self.frozenRowsSet))
    self.define(Procedure("cell-style", self.cellStyle))
    self.define(Procedure("cell-effective-style", self.cellEffectiveStyle))
    self.define(Procedure("cell-style-set!", self.cellStyleSet))
    self.define(Procedure("cell-style-update!", self.cellStyleUpdate))
    self.define(Procedure("range-style-update!", self.rangeStyleUpdate))
    self.define(Procedure("table-names", self.tableNames))
    self.define(Procedure("table-invariant-satisfied?", self.tableInvariantSatisfied))
    self.define(Procedure("value-equality", self.valueEquality))
    self.define(Procedure("equal-value-rows", self.equalValueRows))
    self.define(Procedure("table-refresh!", self.tableRefresh))
    self.define(Procedure("asset-names", self.assetNames))
    self.define(Procedure("asset-exists?", self.assetExists))
    self.define(Procedure("read-asset", self.readAsset))
    self.define(Procedure("image-asset", self.imageAsset))
    self.define(Procedure("asset-path", self.assetPath))
    self.define(Procedure("live-asset-path", self.liveAssetPath))
    self.define(Procedure("write-asset!", self.writeAsset))
    self.define(Procedure("delete-asset!", self.deleteAsset))
    self.define(Procedure("view-cell", self.viewCell))
    self.define(Procedure("view-names", self.viewNames))
    self.define(Procedure("view-ranges", self.viewRanges))
    self.define(Procedure("pending-view-cells", self.pendingViewCells))
    self.define(Procedure("check-view-rows", self.checkViewRows))
    self.define(Procedure("shown-view-rows", self.shownViewRows))
    self.define(Procedure("view-failed", self.viewFailed))
    self.define(Procedure("cells-in-rows", self.cellsInRows))
    self.define(Procedure("add-view!", self.addView))
    self.define(Procedure("remove-view!", self.removeView))
    self.define(Procedure("add-command!", self.addCommand))
    self.define(Procedure("commands", self.commands))
    self.define(Procedure("remove-command!", self.removeCommand))
    self.define(Procedure("button", self.button))
    self.define(Procedure("pressed-button", self.pressedButton))
    self.define(Procedure("add-change-handler!", self.addChangeHandler))
    self.define(Procedure("change-handlers", self.changeHandlers))
    self.define(Procedure("remove-change-handler!", self.removeChangeHandler))
  }

  // MARK: - Arguments

  private func failure(_ message: String, _ irritants: Expr...) -> RuntimeError {
    return .custom("error", message, irritants)
  }

  private func engine() throws -> EngineWorkbook {
    guard let workbook = self.workbook else {
      throw self.failure("there is no workbook")
    }
    return workbook
  }

  /// Returns the program that is running if it may write now.
  private func writingRun() throws -> WorkbookRun {
    guard let run = try self.engine().writingRun else {
      throw self.failure("the workbook can only be changed by commands, by change handlers " +
                           "and by the procedure populate of a sheet")
    }
    try run.checkWriting()
    return run
  }

  /// Returns a sheet, or the current one for `#f`.
  private func sheet(_ expr: Expr) throws -> EngineSheet {
    if case .object(let object) = expr, let sheet = object as? EngineSheet {
      return sheet
    }
    guard expr.isFalse else {
      throw RuntimeError.type(expr, expected: [CSSheet.type])
    }
    guard let sheet = try self.engine().engine.cs.currentSheet as? EngineSheet else {
      throw self.failure("there is no current sheet")
    }
    return sheet
  }

  /// The fields of a record of `(lispkit cs)` that describes cells: a cell identifier has three, a
  /// range five. The first one is the sheet.
  private func fields(_ expr: Expr, count: Int) -> (sheet: EngineSheet, coordinates: [Int?])? {
    guard case .record(let record) = expr, case .record = record.kind,
          record.exprs.count == count, case .object(let object) = record.exprs[0],
          let sheet = object as? EngineSheet else {
      return nil
    }
    return (sheet, record.exprs.dropFirst().map { field in
      if case .fixnum(let number) = field {
        return Int(number)
      }
      return nil
    })
  }

  /// The name of a cell, range or column, as a string or symbol
  private func name(_ expr: Expr) -> String? {
    switch expr {
      case .string(let string):
        return string as String
      case .symbol(let symbol):
        return symbol.identifier
      default:
        return nil
    }
  }

  /// The sheet in an identifier or range has to be `sheet` if both are given.
  private func checkedSheet(_ sheet: Expr,
                            _ other: EngineSheet,
                            _ expr: Expr) throws -> EngineSheet {
    if !sheet.isFalse, try self.sheet(sheet) !== other {
      throw self.failure("$0 belongs to the sheet $1", expr, .makeString(other.name))
    }
    return other
  }

  private func cell(_ sheet: Expr, _ cell: Expr) throws -> (EngineSheet, CellPosition) {
    if let (other, coordinates) = self.fields(cell, count: 3),
       let column = coordinates[0], let row = coordinates[1] {
      return (try self.checkedSheet(sheet, other, cell), CellPosition(column: column, row: row))
    }
    guard let reference = self.name(cell).flatMap({ CSReferenceName.parse($0) }),
          reference.isCell, let column = reference.from.column, let row = reference.from.row,
          row <= CellPosition.maxRow else {
      throw self.failure("$0 is not a cell", cell)
    }
    return (try self.sheet(sheet), CellPosition(column: column, row: row))
  }

  /// A range; whole columns have no rows, and whole rows no columns
  private nonisolated struct Area {
    let sheet: EngineSheet
    let columns: ClosedRange<Int>?
    let rows: ClosedRange<Int>?
    /// Is it a single cell given by its name or identifier?
    var isCell = false

    /// The cells, or nil for whole columns or rows
    var cells: CellArea? {
      guard let columns = self.columns, let rows = self.rows else {
        return nil
      }
      return CellArea(columns: columns, rows: rows)
    }

    func contains(_ pos: CellPosition) -> Bool {
      return (self.columns?.contains(pos.column) ?? true) && (self.rows?.contains(pos.row) ?? true)
    }
  }

  private func area(_ sheet: Expr, _ range: Expr) throws -> Area {
    func interval(_ first: Int?, _ second: Int?) -> ClosedRange<Int>? {
      guard let first, let second else {
        return nil
      }
      return min(first, second)...max(first, second)
    }
    if let (other, coordinates) = self.fields(range, count: 5) {
      return Area(sheet: try self.checkedSheet(sheet, other, range),
                  columns: interval(coordinates[0], coordinates[2]),
                  rows: interval(coordinates[1], coordinates[3]))
    } else if self.fields(range, count: 3) != nil {
      let (sheet, pos) = try self.cell(sheet, range)
      return Area(sheet: sheet, columns: pos.column...pos.column, rows: pos.row...pos.row,
                  isCell: true)
    }
    guard let reference = self.name(range).flatMap({ CSReferenceName.parse($0) }) else {
      throw self.failure("$0 is not a range", range)
    }
    let to = reference.to ?? reference.from
    return Area(sheet: try self.sheet(sheet),
                columns: interval(reference.from.column, to.column),
                rows: interval(reference.from.row, to.row),
                isCell: reference.isCell)
  }

  /// Returns the cells of a range for writing. Whole columns and rows are too large.
  private func cells(of area: Area, _ range: Expr) throws -> [CellPosition] {
    guard let cells = area.cells else {
      throw self.failure("$0 has no end", range)
    }
    let (count, overflow) = cells.columns.count.multipliedReportingOverflow(by: cells.rows.count)
    guard !overflow, count <= WorkbookProcedures.maxCells,
          cells.rows.upperBound <= CellPosition.maxRow else {
      throw self.failure("$0 has too many cells", range)
    }
    return cells.rows.flatMap { row in
      cells.columns.map { CellPosition(column: $0, row: row) }
    }
  }

  /// Returns the content for a value. Void makes a cell empty.
  private func content(_ value: Expr) throws -> CellContent? {
    if case .void = value {
      return nil
    }
    do {
      return .value(try CellValue(copying: value))
    } catch let error as CellValue.ValueError {
      throw self.failure(error.localizedDescription)
    }
  }

  /// Returns a column or row, counted from 0. Columns can also have a name.
  private func index(_ expr: Expr, isColumn: Bool) throws -> Int {
    if isColumn, let name = self.name(expr) {
      guard let column = CellPosition.column(named: name) else {
        throw self.failure("$0 is not a column", expr)
      }
      return column
    }
    guard case .fixnum(let number) = expr, number >= 0,
          number <= Int64(isColumn ? CellPosition.maxColumn : CellPosition.maxRow) else {
      throw self.failure(isColumn ? "$0 is not a column" : "$0 is not a row", expr)
    }
    return Int(number)
  }

  // MARK: - Workbook

  private func workbookSheets() throws -> Expr {
    return .makeList(Exprs(try self.engine().sheets.map { .object($0) }))
  }

  private func workbookSheet(_ name: Expr) throws -> Expr {
    let name = try name.asString()
    return try self.engine().sheets.first { $0.name == name }.map { .object($0) } ?? .false
  }

  // MARK: - Cells

  private func cellSet(_ sheet: Expr, _ cell: Expr, _ value: Expr) throws -> Expr {
    let run = try self.writingRun()
    let (sheet, pos) = try self.cell(sheet, cell)
    try run.setContents([pos: try self.content(value)], of: sheet)
    return .void
  }

  private func cellClear(_ sheet: Expr, _ cell: Expr) throws -> Expr {
    return try self.cellSet(sheet, cell, .void)
  }

  /// Returns the content of a cell, including the changes of the running program. Formulas do not
  /// depend on it, since LispKitCS only records the values that they read.
  private func documentContent(_ sheet: Expr, _ cell: Expr) throws -> CellContent? {
    let (sheet, pos) = try self.cell(sheet, cell)
    return sheet.documentContent(at: pos)
  }

  /// Returns the source of a formula without `=`, or `#f` if the cell has no formula.
  private func cellFormula(_ sheet: Expr, _ cell: Expr) throws -> Expr {
    guard case .formula(let source, _) = try self.documentContent(sheet, cell) else {
      return .false
    }
    return .makeString(source)
  }

  /// `(cell-formula-set! sheet cell source [syntax])`; the syntax is `cs` or `lispkit`
  private func cellFormulaSet(_ sheet: Expr,
                              _ cell: Expr,
                              _ source: Expr,
                              _ syntax: Expr?) throws -> Expr {
    let run = try self.writingRun()
    let (sheet, pos) = try self.cell(sheet, cell)
    let prefix: String
    switch syntax.map({ self.name($0) ?? "" }) ?? "cs" {
      case "cs":
        prefix = "="
      case "lispkit":
        prefix = "@="
      default:
        throw self.failure("$0 is not a syntax; use cs or lispkit", syntax ?? .false)
    }
    try run.setContents([pos: try self.content(input: prefix + source.asString())], of: sheet)
    return .void
  }

  /// Returns the text for editing a cell, or `#f` if it is empty or cannot be edited as text.
  private func cellInput(_ sheet: Expr, _ cell: Expr) throws -> Expr {
    return try self.documentContent(sheet, cell)?.input.map { .makeString($0) } ?? .false
  }

  private func cellInputSet(_ sheet: Expr, _ cell: Expr, _ input: Expr) throws -> Expr {
    let run = try self.writingRun()
    let (sheet, pos) = try self.cell(sheet, cell)
    try run.setContents([pos: try self.content(input: input.asString())], of: sheet)
    return .void
  }

  private func content(input: String) throws -> CellContent? {
    do {
      return try CellContent(input: input)
    } catch let error as InputError {
      throw self.failure(error.message)
    }
  }

  // MARK: - Ranges

  /// Returns the elements of a list or vector.
  private func elements(_ expr: Expr) throws -> Exprs {
    if case .vector(let vector) = expr {
      return vector.exprs
    }
    let (elements, rest) = expr.toExprs()
    guard case .null = rest else {
      throw self.failure("$0 is not a list or vector", expr)
    }
    return elements
  }

  /// `(range-set! sheet range rows)`; if `range` is a single cell, it is the first of the cells.
  private func rangeSet(_ sheet: Expr, _ range: Expr, _ values: Expr) throws -> Expr {
    let run = try self.writingRun()
    let area = try self.area(sheet, range)
    let rows = try self.elements(values).map { try self.elements($0) }
    guard let first = area.cells else {
      throw self.failure("$0 has no end", range)
    }
    if !area.isCell {
      guard rows.count == first.rows.count,
            rows.allSatisfy({ $0.count == first.columns.count }) else {
        throw self.failure("the range $0 has $1 rows and $2 columns, but the values do not",
                           range, .makeNumber(first.rows.count), .makeNumber(first.columns.count))
      }
    }
    var contents: [CellPosition: CellContent?] = [:]
    for (rowOffset, row) in rows.enumerated() {
      for (columnOffset, value) in row.enumerated() {
        let pos = CellPosition(column: first.columns.lowerBound + columnOffset,
                               row: first.rows.lowerBound + rowOffset)
        guard pos.column <= CellPosition.maxColumn, pos.row <= CellPosition.maxRow else {
          throw self.failure("the values do not fit into the sheet")
        }
        contents.updateValue(try self.content(value), forKey: pos)
      }
    }
    try run.setContents(contents, of: area.sheet)
    return .void
  }

  private func rangeClear(_ sheet: Expr, _ range: Expr) throws -> Expr {
    let run = try self.writingRun()
    let area = try self.area(sheet, range)
    var contents: [CellPosition: CellContent?] = [:]
    for (pos, cell) in try run.content(of: area.sheet).cells
        where cell.content != nil && area.contains(pos) {
      contents.updateValue(nil, forKey: pos)
    }
    try run.setContents(contents, of: area.sheet)
    return .void
  }

  private func rangeFill(_ sheet: Expr, _ range: Expr, _ value: Expr) throws -> Expr {
    let run = try self.writingRun()
    let area = try self.area(sheet, range)
    let content = try self.content(value)
    let merged = try run.content(of: area.sheet).layout.mergedAreas
    var contents: [CellPosition: CellContent?] = [:]
    for pos in try self.cells(of: area, range) where !merged.isCovered(pos) {
      contents.updateValue(content, forKey: pos)
    }
    try run.setContents(contents, of: area.sheet)
    return .void
  }

  /// Continues the cells of `source` in `range`, which is next to it or contains it.
  private func rangeAutofill(_ sheet: Expr, _ source: Expr, _ range: Expr) throws -> Expr {
    let run = try self.writingRun()
    let (from, to) = (try self.area(sheet, source), try self.area(sheet, range))
    guard from.sheet === to.sheet else {
      throw self.failure("$0 and $1 belong to different sheets", source, range)
    }
    // This throws an error if a range has no end or too many cells
    _ = try self.cells(of: from, source)
    _ = try self.cells(of: to, range)
    guard let first = from.cells, let filled = to.cells,
          let plan = FillPlan(first, filling: filled) else {
      throw self.failure("$1 does not continue $0 in a single direction", source, range)
    }
    try run.fill(plan, of: from.sheet)
    return .void
  }

  // MARK: - Sorting

  /// Returns the arguments of `range-sort!`: exactly the cells of the range, and the columns by
  /// which they are sorted. Each one is the name or number of a column, or a pair of it and
  /// `ascending` or `descending`.
  private func sortArguments(_ sheet: Expr, _ range: Expr, _ columns: Expr) throws
      -> (run: WorkbookRun, sheet: EngineSheet, area: SortArea, columns: [SortColumn]) {
    let run = try self.writingRun()
    let area = try self.area(sheet, range)
    let sortColumns = try self.elements(columns).map { element in
      var (column, isDescending) = (element, false)
      if case .pair(let first, let direction) = element {
        column = first
        switch self.name(direction) {
          case "ascending":
            isDescending = false
          case "descending":
            isDescending = true
          default:
            throw self.failure("$0 is not a direction; use ascending or descending", direction)
        }
      }
      let index = try self.index(column, isColumn: true)
      guard area.columns?.contains(index) ?? true else {
        throw self.failure("the column $0 does not belong to $1", column, range)
      }
      return SortColumn(column: index, isDescending: isDescending)
    }
    guard !sortColumns.isEmpty else {
      throw self.failure("$0 has no columns by which the range could be sorted", columns)
    }
    // Rows behind the last one with content are all empty
    let last = max(0, area.sheet.usedArea?.rows.upperBound ?? 0)
    let rows = area.rows ?? 0...last
    let end = max(rows.lowerBound, min(rows.upperBound, last))
    return (run, area.sheet, SortArea(columns: area.columns, rows: rows.lowerBound...end),
            sortColumns)
  }

  /// Returns the formulas that `range-sort!` needs and that have no result: lists of the arguments
  /// of `cell-ref`.
  private func pendingSortCells(_ sheet: Expr, _ range: Expr, _ columns: Expr) throws -> Expr {
    let (run, sheet, area, columns) = try self.sortArguments(sheet, range, columns)
    run.flush()
    let pending = sheet.pendingCells(for: area, by: columns, in: try run.content(of: sheet))
    return .makeList(Exprs(pending.map {
      Expr.makeList(.object(sheet), .makeNumber($0.column), .makeNumber($0.row))
    }))
  }

  /// Sorts the rows of a range after the formulas that it needs were computed.
  private func sortRange(_ sheet: Expr, _ range: Expr, _ columns: Expr) throws -> Expr {
    let (run, sheet, area, columns) = try self.sortArguments(sheet, range, columns)
    try run.sort(area, by: columns, of: sheet)
    return .void
  }

  // MARK: - Finding and replacing

  /// Returns the document whose cells are searched, including the changes of the running program.
  /// It is only known while a job runs.
  private func document() throws -> Workbook {
    guard let document = try self.engine().currentDocument else {
      throw self.failure("cells cannot be searched now")
    }
    return document
  }

  /// Returns the cells of `range` that are searched. For `#f`, these are all columns, so that
  /// formulas can depend on them.
  private func searchArea(_ sheet: Expr, _ range: Expr) throws -> Area {
    if range.isFalse {
      return Area(sheet: try self.sheet(sheet), columns: 0...CellPosition.maxColumn, rows: nil)
    }
    return try self.area(sheet, range)
  }

  /// Returns the range that is searched as a list of the arguments of `range-ref`, with which a
  /// formula gets to depend on it.
  private func searchRange(_ sheet: Expr, _ range: Expr) throws -> Expr {
    func coordinate(_ value: Int?) -> Expr {
      return value.map { .makeNumber($0) } ?? .false
    }
    let area = try self.searchArea(sheet, range)
    return .makeList(.object(area.sheet),
                     coordinate(area.columns?.lowerBound), coordinate(area.rows?.lowerBound),
                     coordinate(area.columns?.upperBound), coordinate(area.rows?.upperBound))
  }

  /// Returns nil if there is nothing to look for.
  private func search(_ text: Expr, _ options: Arguments) throws -> CellSearch? {
    var result = CellSearch.Options()
    var kind: CellSearch.Kind? = nil
    for option in options {
      let newKind: CellSearch.Kind
      switch self.name(option) {
        case "match-case":
          result.matchesCase = true
          continue
        case "formulas":
          result.includesFormulas = true
          continue
        case "contains":
          newKind = .contains
        case "starts-with":
          newKind = .startsWith
        case "full-word":
          newKind = .fullWord
        case "whole-cell":
          newKind = .wholeCell
        case "regular-expression":
          newKind = .regularExpression
        default:
          throw self.failure("$0 is not an option; use match-case, formulas, and one of " +
                               "contains, starts-with, full-word, whole-cell and " +
                               "regular-expression", option)
      }
      guard kind == nil || kind == newKind else {
        throw self.failure("$0 cannot be combined with another way to compare the text", option)
      }
      kind = newKind
    }
    result.kind = kind ?? .contains
    do {
      return try CellSearch(try text.asString(), result)
    } catch is CellSearch.InvalidExpression {
      throw self.failure("$0 is not a valid regular expression", text)
    }
  }

  /// Returns the cells of a range that match, row by row. Other than in the app, this includes
  /// hidden ones, since the program names exactly the cells that are searched.
  private func matches(_ search: CellSearch,
                       in area: Area,
                       of document: Workbook,
                       states: [CellPosition: CellState]) throws -> [CellSearch.Match] {
    guard let sheet = document[sheet: area.sheet.id] else {
      throw self.failure("the workbook has no sheet $0", .makeString(area.sheet.name))
    }
    let source = CellSearch.Source(sheet: sheet, states: states,
                                   area: StyleArea(columns: area.columns, rows: area.rows))
    let evaluator = self.context.evaluator
    return search.result(in: [source], settings: document.settings, includesHidden: true,
                         isCancelled: { evaluator?.isAbortionRequested() ?? false }).matches
  }

  /// Returns arguments of `cell-ref` for cells.
  private func references(_ cells: [CellPosition], of sheet: EngineSheet) -> Expr {
    return .makeList(Exprs(cells.map {
      Expr.makeList(.object(sheet), .makeNumber($0.column), .makeNumber($0.row))
    }))
  }

  /// Returns the formulas of a range that have no result: lists of the arguments of `cell-ref`.
  private func pendingRangeCells(_ sheet: Expr, _ range: Expr) throws -> Expr {
    let area = try self.searchArea(sheet, range)
    try self.engine().writingRun?.flush()
    return self.references(area.sheet.pendingCells.filter { area.contains($0) }, of: area.sheet)
  }

  /// Returns the cells that match, after the formulas of the range were computed: lists of the
  /// arguments of `cell-id`. What cells show depends on their formats. Formulas do not depend on
  /// these, so they are not computed again when only a format changes.
  private func findCells(_ sheet: Expr,
                         _ range: Expr,
                         _ text: Expr,
                         _ options: Arguments) throws -> Expr {
    let document = try self.document()
    let area = try self.searchArea(sheet, range)
    guard let search = try self.search(text, options) else {
      return .null
    }
    // `range-find` ignores the errors of the formulas, but not this one
    guard try !self.engine().computing.isCircular else {
      throw self.failure("circular reference: the cells that are searched need the result of " +
                           "this formula")
    }
    var states: [CellPosition: CellState] = [:]
    let cells = document[sheet: area.sheet.id]?.cells ?? [:]
    for pos in cells.keys where area.contains(pos) {
      states[pos] = area.sheet.state(at: pos, previous: nil)
    }
    return self.references(try self.matches(search, in: area, of: document, states: states)
                             .map(\.position), of: area.sheet)
  }

  /// Replaces what is found in the contents of cells. `arguments` has the new text and the options.
  /// Returns the number of cells that have changed.
  private func rangeReplace(_ sheet: Expr,
                            _ range: Expr,
                            _ text: Expr,
                            _ arguments: Arguments) throws -> Expr {
    let run = try self.writingRun()
    let area = try self.searchArea(sheet, range)
    guard let replacement = try arguments.first?.asString() else {
      throw self.failure("range-replace! needs the text to insert")
    }
    guard let search = try self.search(text, arguments.dropFirst()) else {
      return .makeNumber(0)
    }
    let cells = try run.content(of: area.sheet).cells
    var contents: [CellPosition: CellContent?] = [:]
    // What cells show does not matter, since only contents can be replaced
    for match in try self.matches(search, in: area, of: run.workbook, states: [:])
        where match.canReplace {
      if let old = cells[match.position]?.content,
         case .content(let new) = search.replacement(in: old, with: replacement), new != old {
        contents.updateValue(new, forKey: match.position)
      }
    }
    if !contents.isEmpty {
      try run.setContents(contents, of: area.sheet)
    }
    return .makeNumber(contents.count)
  }

  // MARK: - Merged cells

  private func rangeMerge(_ sheet: Expr, _ range: Expr, _ direction: Expr?) throws -> Expr {
    let run = try self.writingRun()
    let area = try self.area(sheet, range)
    let mergeDirection: MergeDirection
    switch direction.map({ self.name($0) ?? "" }) ?? "all" {
      case "all":
        mergeDirection = .all
      case "horizontal":
        mergeDirection = .horizontal
      case "vertical":
        mergeDirection = .vertical
      default:
        throw self.failure("$0 is not a direction; use all, horizontal or vertical",
                           direction ?? .false)
    }
    // This throws an error if the range has no end or too many cells
    _ = try self.cells(of: area, range)
    guard let cells = area.cells, cells.columns.upperBound <= CellPosition.maxColumn,
          mergeDirection.applies(to: cells) else {
      throw self.failure("$0 has no cells that could be merged in this way", range)
    }
    try run.merge(cells, mergeDirection, of: area.sheet)
    return .void
  }

  /// Splits all merged cells to which cells of the range belong.
  private func rangeUnmerge(_ sheet: Expr, _ range: Expr) throws -> Expr {
    let run = try self.writingRun()
    let area = try self.area(sheet, range)
    try run.change(area.sheet) { content in
      content.layout.mergedAreas.remove(content.layout.mergedAreas.touching(
        StyleArea(columns: area.columns, rows: area.rows)))
    }
    return .void
  }

  /// Returns the names of the ranges, e.g. `("A1:D1")`.
  private func mergedRanges(_ sheet: Expr) throws -> Expr {
    return .makeList(Exprs(try self.documentSheet(sheet).layout.mergedAreas.areas.map {
      .makeString($0.description)
    }))
  }

  /// Returns the name of a range, or `#f` if the cell is not merged.
  private func cellMergedRange(_ sheet: Expr, _ cell: Expr) throws -> Expr {
    let (engineSheet, pos) = try self.cell(sheet, cell)
    return try self.documentSheet(.object(engineSheet)).layout.mergedAreas[pos].map {
      .makeString($0.description)
    } ?? .false
  }

  // MARK: - Rows and columns

  private func apply(_ sheet: Expr,
                     _ index: Expr,
                     _ count: Expr?,
                     isColumn: Bool,
                     _ change: (Int, Int) -> CSSheetChange) throws -> Expr {
    let run = try self.writingRun()
    let sheet = try self.sheet(sheet)
    let index = try self.index(index, isColumn: isColumn)
    let count = try count?.asInt(above: 1, below: WorkbookProcedures.maxCells + 1) ?? 1
    try run.apply(change(index, count), to: sheet)
    return .void
  }

  private func rowsInsert(_ sheet: Expr, _ row: Expr, _ count: Expr?) throws -> Expr {
    return try self.apply(sheet, row, count, isColumn: false) { .insertRows(at: $0, count: $1) }
  }

  private func rowsDelete(_ sheet: Expr, _ row: Expr, _ count: Expr?) throws -> Expr {
    return try self.apply(sheet, row, count, isColumn: false) { .deleteRows(at: $0, count: $1) }
  }

  private func columnsInsert(_ sheet: Expr, _ column: Expr, _ count: Expr?) throws -> Expr {
    return try self.apply(sheet, column, count, isColumn: true) {
      .insertColumns(at: $0, count: $1)
    }
  }

  private func columnsDelete(_ sheet: Expr, _ column: Expr, _ count: Expr?) throws -> Expr {
    return try self.apply(sheet, column, count, isColumn: true) {
      .deleteColumns(at: $0, count: $1)
    }
  }

  private func move(_ sheet: Expr,
                    _ index: Expr,
                    before target: Expr,
                    _ count: Expr?,
                    isColumn: Bool) throws -> Expr {
    let run = try self.writingRun()
    let sheet = try self.sheet(sheet)
    let index = try self.index(index, isColumn: isColumn)
    let target = try self.index(target, isColumn: isColumn)
    let count = try count?.asInt(above: 1, below: WorkbookProcedures.maxCells + 1) ?? 1
    try run.move(IndexMove(isColumns: isColumn, indices: index...(index + count - 1),
                           target: target), of: sheet)
    return .void
  }

  private func rowsMove(_ sheet: Expr, _ row: Expr, _ target: Expr, _ count: Expr?) throws -> Expr {
    return try self.move(sheet, row, before: target, count, isColumn: false)
  }

  private func columnsMove(_ sheet: Expr,
                           _ column: Expr,
                           _ target: Expr,
                           _ count: Expr?) throws -> Expr {
    return try self.move(sheet, column, before: target, count, isColumn: true)
  }

  private func columnCount(_ sheet: Expr) throws -> Expr {
    return .makeNumber(try self.documentSheet(sheet).layout.columnCount)
  }

  private func rowCount(_ sheet: Expr) throws -> Expr {
    return .makeNumber(try self.documentSheet(sheet).layout.rowCount)
  }

  private func columnsAdd(_ sheet: Expr, _ count: Expr) throws -> Expr {
    let run = try self.writingRun()
    let count = try count.asInt(above: 1, below: SheetLayout.maxColumnCount)
    try run.change(self.sheet(sheet)) { content in
      let last = content.layout.columnCount + count - 1
      try WorkbookRun.grow(&content, toContain: StyleArea(columns: 0...last, rows: nil))
    }
    return .void
  }

  private func rowsAdd(_ sheet: Expr, _ count: Expr) throws -> Expr {
    let run = try self.writingRun()
    let count = try count.asInt(above: 1, below: SheetLayout.maxRowCount)
    try run.change(self.sheet(sheet)) { content in
      let last = content.layout.rowCount + count - 1
      try WorkbookRun.grow(&content, toContain: StyleArea(columns: nil, rows: 0...last))
    }
    return .void
  }

  /// Returns a size in points, or nil for `#f`, the default size.
  private func size(_ expr: Expr) throws -> Double? {
    if expr.isFalse {
      return nil
    }
    let size = try expr.asDouble(coerce: true)
    guard size.isFinite, size >= 0 else {
      throw self.failure("$0 is not a size", expr)
    }
    return size
  }

  private func columnWidth(_ sheet: Expr, _ column: Expr) throws -> Expr {
    let column = try self.index(column, isColumn: true)
    return try self.documentSheet(sheet).layout.columnWidths[column].map { .flonum($0) } ?? .false
  }

  private func columnWidthSet(_ sheet: Expr, _ column: Expr, _ width: Expr) throws -> Expr {
    let run = try self.writingRun()
    let column = try self.index(column, isColumn: true)
    let width = try self.size(width)
    try run.change(self.sheet(sheet)) { content in
      if width != nil {
        try WorkbookRun.grow(&content, toContain: StyleArea(columns: column...column, rows: nil))
      }
      content.layout.columnWidths[column] = width
    }
    return .void
  }

  private func rowHeight(_ sheet: Expr, _ row: Expr) throws -> Expr {
    let row = try self.index(row, isColumn: false)
    return try self.documentSheet(sheet).layout.rowHeights[row].map { .flonum($0) } ?? .false
  }

  private func rowHeightSet(_ sheet: Expr, _ row: Expr, _ height: Expr) throws -> Expr {
    let run = try self.writingRun()
    let row = try self.index(row, isColumn: false)
    let height = try self.size(height)
    try run.change(self.sheet(sheet)) { content in
      if height != nil {
        try WorkbookRun.grow(&content, toContain: StyleArea(columns: nil, rows: row...row))
      }
      content.layout.rowHeights[row] = height
    }
    return .void
  }

  /// Hides columns or rows, or shows them again.
  private func setHidden(_ isHidden: Bool,
                         _ sheet: Expr,
                         _ index: Expr,
                         _ count: Expr?,
                         isColumn: Bool) throws -> Expr {
    let run = try self.writingRun()
    let sheet = try self.sheet(sheet)
    let layout = try run.content(of: sheet).layout
    let first = try self.index(index, isColumn: isColumn)
    let size = isColumn ? layout.columnCount : layout.rowCount
    guard first < size else {
      throw self.failure(isColumn ? "the sheet has no column $0" : "the sheet has no row $0", index)
    }
    let count = try count?.asInt(above: 1, below: size - first + 1) ?? 1
    let range = first...(first + count - 1)
    guard !isHidden || (isColumn ? layout.canHide(columns: range) : layout.canHide(rows: range))
    else {
      throw self.failure("$0 cannot be hidden, since nothing would be visible", index)
    }
    try run.change(sheet) { content in
      switch (isColumn, isHidden) {
        case (true, true):
          content.layout.hiddenColumns.insert(range)
        case (true, false):
          content.layout.hiddenColumns.remove(range)
        case (false, true):
          content.layout.hiddenRows.insert(range)
        case (false, false):
          content.layout.hiddenRows.remove(range)
      }
    }
    return .void
  }

  private func columnsHide(_ sheet: Expr, _ column: Expr, _ count: Expr?) throws -> Expr {
    return try self.setHidden(true, sheet, column, count, isColumn: true)
  }

  private func columnsUnhide(_ sheet: Expr, _ column: Expr, _ count: Expr?) throws -> Expr {
    return try self.setHidden(false, sheet, column, count, isColumn: true)
  }

  private func rowsHide(_ sheet: Expr, _ row: Expr, _ count: Expr?) throws -> Expr {
    return try self.setHidden(true, sheet, row, count, isColumn: false)
  }

  private func rowsUnhide(_ sheet: Expr, _ row: Expr, _ count: Expr?) throws -> Expr {
    return try self.setHidden(false, sheet, row, count, isColumn: false)
  }

  /// Returns a list with the indices.
  private func list(_ indices: IndexRanges) -> Expr {
    return .makeList(Exprs(indices.ranges.joined().map { .makeNumber($0) }))
  }

  private func hiddenColumns(_ sheet: Expr) throws -> Expr {
    return self.list(try self.documentSheet(sheet).layout.hiddenColumns)
  }

  private func hiddenRows(_ sheet: Expr) throws -> Expr {
    return self.list(try self.documentSheet(sheet).layout.hiddenRows)
  }

  private func frozenColumns(_ sheet: Expr) throws -> Expr {
    return .makeNumber(try self.documentSheet(sheet).layout.frozenColumns)
  }

  private func frozenColumnsSet(_ sheet: Expr, _ count: Expr) throws -> Expr {
    let run = try self.writingRun()
    let sheet = try self.sheet(sheet)
    // One column has to remain that can scroll
    let count = try count.asInt(above: 0, below: run.content(of: sheet).layout.columnCount)
    try run.change(sheet) { $0.layout.frozenColumns = count }
    return .void
  }

  private func frozenRows(_ sheet: Expr) throws -> Expr {
    return .makeNumber(try self.documentSheet(sheet).layout.frozenRows)
  }

  private func frozenRowsSet(_ sheet: Expr, _ count: Expr) throws -> Expr {
    let run = try self.writingRun()
    let sheet = try self.sheet(sheet)
    let count = try count.asInt(above: 0, below: run.content(of: sheet).layout.rowCount)
    try run.change(sheet) { $0.layout.frozenRows = count }
    return .void
  }

  /// Layout and styles are only known to the document, and so to programs that may write.
  private func documentSheet(_ sheet: Expr) throws -> WorkbookSheet {
    guard let run = try self.engine().writingRun else {
      throw self.failure("sizes and styles can only be read by commands, by change " +
                           "handlers and by the procedure populate of a sheet")
    }
    return try run.content(of: self.sheet(sheet))
  }

  // MARK: - Styles

  private func cellStyle(_ sheet: Expr, _ cell: Expr) throws -> Expr {
    let (engineSheet, pos) = try self.cell(sheet, cell)
    let style = try self.documentSheet(.object(engineSheet)).cells[pos]?.style ?? CellStyle()
    return StyleCoder(self.context).expr(style)
  }

  private func cellEffectiveStyle(_ sheet: Expr, _ cell: Expr) throws -> Expr {
    let (engineSheet, pos) = try self.cell(sheet, cell)
    let content = try self.documentSheet(.object(engineSheet))
    let workbookStyle = try self.engine().writingRun?.workbook.settings.style ?? CellStyle()
    return StyleCoder(self.context).expr(content.effectiveStyle(at: pos,
                                                                workbookStyle: workbookStyle))
  }

  private func cellStyleSet(_ sheet: Expr, _ cell: Expr, _ style: Expr) throws -> Expr {
    let run = try self.writingRun()
    let (sheet, pos) = try self.cell(sheet, cell)
    var new = CellStyle()
    try StyleCoder(self.context).update(&new, style)
    try run.changeStyles(of: [pos], of: sheet) { $0 = new }
    return .void
  }

  private func cellStyleUpdate(_ sheet: Expr, _ cell: Expr, _ style: Expr) throws -> Expr {
    let run = try self.writingRun()
    let (sheet, pos) = try self.cell(sheet, cell)
    try run.changeStyles(of: [pos], of: sheet) { try StyleCoder(self.context).update(&$0, style) }
    return .void
  }

  /// For whole columns or rows, this changes their default style, and more specific styles that
  /// would hide the new one.
  private func rangeStyleUpdate(_ sheet: Expr, _ range: Expr, _ style: Expr) throws -> Expr {
    let run = try self.writingRun()
    let area = try self.area(sheet, range)
    let coder = StyleCoder(self.context)
    if area.cells != nil {
      try run.changeStyles(of: self.cells(of: area, range), of: area.sheet) {
        try coder.update(&$0, style)
      }
      return .void
    }
    guard let indices = area.columns ?? area.rows,
          indices.count <= WorkbookProcedures.maxCells else {
      throw self.failure("$0 has too many cells", range)
    }
    try run.change(area.sheet) { content in
      let styleArea = StyleArea(columns: area.columns, rows: area.rows)
      try WorkbookRun.grow(&content, toContain: styleArea)
      try content.changeStyles(in: styleArea) {
        try coder.update(&$0, style)
      }
    }
    return .void
  }

  // MARK: - Tables

  private func tableNames(_ sheet: Expr) throws -> Expr {
    return .makeList(Exprs(try self.sheet(sheet).tableNames.map { .makeString($0) }))
  }

  /// Has the table invariant of a loaded table neither failed nor found a violation? False if it is
  /// only checked on request and was not checked since the last change.
  private func tableInvariantSatisfied(_ sheet: Expr, _ name: Expr) throws -> Expr {
    let table = try self.table(name, of: self.sheet(sheet))
    switch table.invariantResult {
      case nil:
        return .makeBoolean(table.definition.requestedTableInvariant == nil)
      case .satisfied:
        return .true
      case .violated, .failed:
        return .false
    }
  }

  /// `(value-equality table name)` returns the procedure that compares values of a column.
  private func valueEquality(_ table: Expr, _ name: Expr) throws -> Expr {
    let type = ValueType(try self.column(name, of: table))
    if let procedure = self.equalities[type] {
      return .procedure(procedure)
    }
    let procedure = Procedure("column-equality", { (value: Expr, other: Expr) -> Expr in
      guard let key = type.key(of: value) else {
        return .false
      }
      return .makeBoolean(key == type.key(of: other))
    })
    self.equalities[type] = procedure
    return .procedure(procedure)
  }

  /// `(equal-value-rows table names columns comparison)` returns the numbers of the rows that have
  /// the same values as another row in the given columns, whose values are in the vectors
  /// `columns`. It takes linear time. Rows with a missing value are ignored. Returns `#f` if it
  /// does not know how to compare the values of one of the columns in this way.
  private func equalValueRows(_ table: Expr,
                              _ names: Expr,
                              _ columns: Expr,
                              _ comparison: Expr) throws -> Expr {
    guard let comparison = self.name(comparison).flatMap(ValueComparison.init) else {
      return .false
    }
    var keys: [[TableValue]?] = []
    var (names, columns) = (names, columns)
    while case .pair(let name, let otherNames) = names,
          case .pair(.vector(let values), let otherColumns) = columns {
      let type = ValueType(try self.column(name, of: table))
      if keys.isEmpty {
        keys = Array(repeating: [], count: values.exprs.count)
      }
      for (row, value) in values.exprs.enumerated() {
        guard let key = comparison.key(of: value, type) else {
          return .false
        }
        if key == .missing {
          keys[row] = nil
        } else {
          keys[row]?.append(key)
        }
      }
      (names, columns) = (otherNames, otherColumns)
    }
    let rows = Dictionary(grouping: keys.indices.filter { keys[$0] != nil }) { keys[$0] }
    return .makeList(Exprs(rows.values.filter { $0.count > 1 }.joined().sorted().map {
      .makeNumber($0)
    }))
  }

  private func column(_ name: Expr, of table: Expr) throws -> AnyColumn {
    guard case .object(let object) = table, let frame = (object as? NativeDataFrame)?.frame else {
      throw RuntimeError.type(table, expected: [NativeDataFrame.type])
    }
    guard let index = self.name(name).flatMap(frame.indexOfColumn) else {
      throw self.failure("the table has no column $0", name)
    }
    return frame.columns[index]
  }

  private func table(_ name: Expr, of sheet: EngineSheet) throws -> EngineTable {
    guard let table = self.name(name).flatMap({ sheet.table($0) }) else {
      throw self.failure("the sheet $0 has no table $1", .makeString(sheet.name), name)
    }
    return table
  }

  /// `(table-refresh! sheet [name])` lets a table, or all tables of a sheet, be loaded again after
  /// the program has ended.
  private func tableRefresh(_ sheet: Expr, _ name: Expr?) throws -> Expr {
    _ = try self.writingRun()
    let sheet = try self.sheet(sheet)
    let table = try name.map { try self.table($0, of: sheet) }
    try self.engine().invalidateTables { other in
      table.map { $0 === other } ?? (other.sheet === sheet)
    }
    return .void
  }

  // MARK: - Assets

  /// Returns the catalog of the assets, including what the running program has changed.
  private func assetCatalog() throws -> AssetCatalog {
    let engine = try self.engine()
    try engine.writingRun?.takeOverFiles()
    return engine.currentAssetCatalog
  }

  private func assetNames() throws -> Expr {
    return .makeList(Exprs(try self.assetCatalog().entries.map { .makeString($0.name) }))
  }

  private func assetExists(_ name: Expr) throws -> Expr {
    return .makeBoolean(try self.assetCatalog()[name.asString()] != nil)
  }

  private func readAsset(_ name: Expr) throws -> Expr {
    return .bytes(MutableBox([UInt8](try self.data(ofAsset: name))))
  }

  /// Returns the image in an asset. It is scaled down if it exceeds one of the limits in points.
  private func imageAsset(_ name: Expr,
                          _ maxWidth: Expr?,
                          _ maxHeight: Expr?) throws -> Expr {
    let limits = CGSize(width: try self.sizeLimit(maxWidth), height: try self.sizeLimit(maxHeight))
    let data = try self.data(ofAsset: name)
    #if os(macOS)
    let image = NSImage(data: data)
    #else
    let image = UIImage(data: data)
    #endif
    guard let image else {
      throw self.failure("the asset $0 is not an image", name)
    }
    return .object(NativeImage(image.limited(to: limits)))
  }

  /// Returns the highest width or height of an image. There is no limit without an argument and
  /// with #f.
  private func sizeLimit(_ expr: Expr?) throws -> CGFloat {
    guard let expr, !expr.isFalse else {
      return .infinity
    }
    let limit = try expr.asDouble(coerce: true)
    guard limit.isFinite, limit > 0 else {
      throw self.failure("the size limit of an image must be greater than 0, but is $0", expr)
    }
    return limit
  }

  private func data(ofAsset name: Expr) throws -> Data {
    let asset = try name.asString()
    guard try self.assetCatalog()[asset] != nil else {
      throw self.failure("there is no asset $0", name)
    }
    return try self.engine().data(ofAsset: asset)
  }

  /// `(asset-path name)` returns the path of a file with the data of an asset. If the running
  /// program may write, what it changes in the file gets into the asset.
  private func assetPath(_ name: Expr) throws -> Expr {
    return .makeString(try self.engine().file(ofAsset: name.asString()).path(percentEncoded: false))
  }

  /// `(live-asset-path name)` returns the path of a file that stays until the programs run again,
  /// and whose changes count at once.
  private func liveAssetPath(_ name: Expr) throws -> Expr {
    return .makeString(try self.engine().liveFile(ofAsset: name.asString())
      .path(percentEncoded: false))
  }

  /// `(write-asset! name content)`, where the content is a bytevector or a string
  private func writeAsset(_ name: Expr, _ content: Expr) throws -> Expr {
    let run = try self.writingRun()
    let data: Data
    var isString = false
    switch content {
      case .bytes(let bytes):
        data = Data(bytes.value)
      case .string:
        data = Data(try content.asString().utf8)
        isString = true
      default:
        throw RuntimeError.type(content, expected: [.byteVectorType, .strType])
    }
    try run.writeAsset(data, name: name.asString(), isString: isString)
    return .void
  }

  private func deleteAsset(_ name: Expr) throws -> Expr {
    try self.writingRun().deleteAsset(name.asString())
    return .void
  }

  // MARK: - Views

  /// Returns the arguments of `cell-ref` for the rows that a view shows, or for `#f` the names of
  /// all views (see `EngineSheet.position(ofView:)`).
  private func viewCell(_ sheet: Expr, _ name: Expr) throws -> Expr {
    let sheet = try self.sheet(sheet)
    try self.engine().writingRun?.flush()
    let pos = try sheet.position(ofView: name.isFalse ? nil : name.asString())
    return .makeList(.object(sheet), .makeNumber(pos.column), .makeNumber(pos.row))
  }

  /// Returns the query of the current sheet that is being computed.
  private func query(_ index: Expr) throws -> (sheet: EngineSheet, name: String?,
                                               source: EngineSheet.ViewSource?) {
    let sheet = try self.sheet(.false)
    guard let query = sheet.viewQuery(try index.asInt()) else {
      throw self.failure("there is no view")
    }
    return (sheet, query.name, query.source)
  }

  private func viewNames(_ index: Expr) throws -> Expr {
    guard case .names(let names) = try self.query(index).source else {
      return .false
    }
    return .makeList(Exprs(names.map { .makeString($0) }))
  }

  /// Returns the view whose rows are being found, and the rows that it is about.
  private func view(_ index: Expr) throws -> (view: EngineView, rows: ClosedRange<Int>?) {
    let (sheet, _, source) = try self.query(index)
    guard case .view(.some(let input)) = source, let content = try self.document()[sheet: sheet.id]
    else {
      throw self.failure("the sheet $0 has no view with this name", .makeString(sheet.name))
    }
    let view = EngineView(input, sheet: sheet)
    return (view, view.dataRows(of: content)?.rows)
  }

  /// Returns the arguments of `range-ref` for what the rows of the view depend on, except for what
  /// its row invariant reads.
  private func viewRanges(_ index: Expr) throws -> Expr {
    func coordinate(_ value: Int?) -> Expr {
      return value.map { .makeNumber($0) } ?? .false
    }
    let (view, rows) = try self.view(index)
    return .makeList(Exprs(view.ranges(for: rows).map { columns, rows in
      .makeList(.object(view.sheet), coordinate(columns?.lowerBound), coordinate(rows?.lowerBound),
                coordinate(columns?.upperBound), coordinate(rows?.upperBound))
    }))
  }

  /// Returns the formulas that have to be computed before the rows can be found.
  private func pendingViewCells(_ index: Expr) throws -> Expr {
    let (view, rows) = try self.view(index)
    try self.engine().writingRun?.flush()
    return self.references(rows.map { view.pendingCells(in: $0) } ?? [], of: view.sheet)
  }

  private func checkCircularView() throws {
    guard try !self.engine().computing.isCircular else {
      throw self.failure("circular reference, since it needs the result of a formula that uses it")
    }
  }

  /// Calls the row invariant for the rows that meet the column filters. The value is described at
  /// `EngineView.checkerSource`.
  private func checkViewRows(_ arguments: Arguments) throws -> (Procedure, Exprs) {
    let (view, rows) = try self.view(arguments.first ?? .false)
    try self.checkCircularView()
    let definition = view.input.definition
    if let error = definition.definitionError {
      throw self.failure("$,0", .makeString(error))
    }
    if let rows, let invariant = definition.activeInvariant {
      return try self.engine().loader.call(of: invariant, rows, view,
                                           skipped: view.skippedRows(rows, invariant))
    }
    let result = rows.map { view.filteredRows($0).map { UInt8($0 ? 1 : 0) } } ?? []
    return (Procedure("rows", { () -> Expr in .pair(.bytes(MutableBox(result)), .false) }), [])
  }

  /// Returns the rows that the view shows after `check-view-rows`. As in the interface, it does not
  /// show those for which the row invariant has failed.
  private func shownViewRows(_ index: Expr, _ result: Expr) throws -> Expr {
    let (_, rows) = try self.view(index)
    try self.checkCircularView()
    guard let rows, case .pair(.bytes(let values), _) = result else {
      return .null
    }
    return .makeList(Exprs(zip(rows, values.value).filter { $1 == 1 }.map { .makeNumber($0.0) }))
  }

  /// Throws the error that has prevented finding the rows of a view.
  private func viewFailed(_ index: Expr, _ error: Expr) throws -> Expr {
    let name = try self.query(index).name ?? ""
    var message = error.description
    if case .error(let error) = error {
      message = error.message
    }
    do {
      // It can also show in the row invariant
      try self.checkCircularView()
    } catch let error as RuntimeError {
      message = error.message
    }
    throw self.failure("the view $0 is not available: $,1", .makeString(name),
                       .makeString(message))
  }

  /// Returns the arguments of `cell-ref` for those cells of a range that are in the given rows. The
  /// range can consist of whole columns or rows.
  private func cellsInRows(_ range: Expr, _ rows: Expr) throws -> Expr {
    let area = try self.area(.false, range)
    guard let columns = area.columns ?? area.sheet.usedArea?.columns else {
      return .null
    }
    var cells: [CellPosition] = []
    for row in rows.toExprs().0 {
      let row = try row.asInt()
      if area.rows?.contains(row) ?? true {
        cells += columns.map { CellPosition(column: $0, row: row) }
      }
    }
    return self.references(cells, of: area.sheet)
  }

  /// `(add-view! name columns procedure [sheet])` replaces a view of a program with the same name.
  private func addView(_ name: Expr,
                       _ columns: Expr,
                       _ procedure: Expr,
                       _ sheet: Expr?) throws -> Expr {
    let engine = try self.engine()
    try engine.checkHooks()
    let title = try name.asString()
    guard !title.allSatisfy(\.isWhitespace) else {
      throw self.failure("$0 cannot be the name of a view", name)
    }
    let sheet = try self.sheet(sheet ?? .false)
    let views = try self.document()[sheet: sheet.id]?.views ?? []
    guard !views.contains(where: { $0.name == title }) else {
      throw self.failure("the sheet $0 already has a view $1, which is not of a program",
                         .makeString(sheet.name), name)
    }
    let (elements, rest) = columns.toExprs()
    guard case .null = rest else {
      throw self.failure("$0 is not a list of columns", columns)
    }
    let indices = try elements.map { try self.index($0, isColumn: true) }
    let predicate = try procedure.asProcedure()
    guard predicate.arityAccepted(indices.count) else {
      throw self.failure("$0 does not accept as many arguments as there are columns: $1", procedure,
                         .makeNumber(indices.count))
    }
    engine.hooks.addView(title, ofSheet: sheet.id, columns: indices, predicate)
    engine.programViewsChanged()
    return .void
  }

  /// `(remove-view! name [sheet])` returns `#f` if there is no view of a program with this name.
  private func removeView(_ name: Expr, _ sheet: Expr?) throws -> Expr {
    let engine = try self.engine()
    try engine.checkHooks()
    let isRemoved = engine.hooks.removeView(try name.asString(),
                                            ofSheet: try self.sheet(sheet ?? .false).id)
    engine.programViewsChanged()
    return .makeBoolean(isRemoved)
  }

  // MARK: - Commands

  /// Returns the identity of a command. Without a sheet, it belongs to the workbook or the sheet to
  /// which the running program belongs.
  private func command(_ name: Expr, _ sheet: Expr?) throws -> WorkbookCommand {
    return WorkbookCommand(name: try name.asString(), sheet: try self.commandSheet(sheet))
  }

  private func commandSheet(_ sheet: Expr?) throws -> SheetID? {
    return try sheet.map { try self.sheet($0).id } ?? self.engine().commandSheet
  }

  /// `(add-command! name procedure [sheet])`
  private func addCommand(_ name: Expr, _ procedure: Expr, _ sheet: Expr?) throws -> Expr {
    try self.engine().checkHooks()
    let title = try name.asString()
    guard !title.allSatisfy(\.isWhitespace) else {
      throw self.failure("$0 cannot be the name of a command", name)
    }
    try self.engine().hooks.add(self.command(name, sheet), procedure.asProcedure())
    return .void
  }

  /// `(commands [sheet])` returns an association list of names and procedures.
  private func commands(_ sheet: Expr?) throws -> Expr {
    let hooks = try self.engine().hooks
    let id = try self.commandSheet(sheet)
    return .makeList(Exprs(hooks.commands.filter { $0.sheet == id }.compactMap { command in
      hooks.procedure(of: command).map { .pair(.makeString(command.name), .procedure($0)) }
    }))
  }

  /// `(remove-command! name [sheet])` returns `#f` if there is no command with this name.
  private func removeCommand(_ name: Expr, _ sheet: Expr?) throws -> Expr {
    try self.engine().checkHooks()
    return .makeBoolean(try self.engine().hooks.remove(self.command(name, sheet)))
  }

  // MARK: - Buttons

  /// `(button title [action [color]])`, where the action is the name of a command or a procedure
  /// without parameters. Without it, the title is the name of the command. The color is written as
  /// in styles; without one or with `#f`, the button is gray.
  private func button(_ title: Expr, _ action: Expr?, _ color: Expr?) throws -> Expr {
    let text = try title.asString()
    guard !text.allSatisfy(\.isWhitespace) else {
      throw self.failure("$0 cannot be the title of a button", title)
    }
    let color = try color.flatMap { try $0.isFalse ? nil : StyleCoder(self.context).color($0) }
    switch action ?? title {
      case .procedure(let procedure):
        return .object(ButtonObject(title: text, action: .procedure(procedure), color: color))
      case .string(let name):
        return .object(ButtonObject(title: text, action: .command(name as String), color: color))
      case let other:
        throw RuntimeError.type(other, expected: [.strType, .procedureType])
    }
  }

  /// Returns the cell with the button that has started the running program as a list of its sheet,
  /// its column and its row; `#f` if there is none. `button-cell` makes an identifier of it.
  private func pressedButton() throws -> Expr {
    let engine = try self.engine()
    guard let (sheet, cell) = engine.pressedButton,
          !(engine.writingRun?.isComputingFormula ?? false) else {
      return .false
    }
    return .makeList(.object(sheet), .makeNumber(cell.column), .makeNumber(cell.row))
  }

  // MARK: - Change handlers

  /// Returns the identity of the new handler.
  private func addChangeHandler(_ sheet: Expr, _ range: Expr, _ procedure: Expr) throws -> Expr {
    try self.engine().checkHooks()
    let area = try self.area(sheet, range)
    let id = try self.engine().hooks.addHandler(
      for: ChangeHandler.Area(sheet: area.sheet.id, columns: area.columns, rows: area.rows),
      range: range, procedure.asProcedure())
    return .makeNumber(id)
  }

  /// `(change-handlers sheet [cell])` returns an association list, which maps the identities of the
  /// handlers to pairs of a range and a procedure.
  private func changeHandlers(_ sheet: Expr, _ cell: Expr?) throws -> Expr {
    var handlers = try self.engine().hooks.handlers
    if let cell {
      let (sheet, pos) = try self.cell(sheet, cell)
      handlers.removeAll { $0.area.sheet != sheet.id || !$0.area.contains(pos) }
    } else {
      let id = try self.sheet(sheet).id
      handlers.removeAll { $0.area.sheet != id }
    }
    return .makeList(Exprs(handlers.map { handler in
      .pair(.makeNumber(handler.id), .pair(handler.range, .procedure(handler.procedure)))
    }))
  }

  /// Returns `#f` if the sheet has no handler with this identity.
  private func removeChangeHandler(_ sheet: Expr, _ id: Expr) throws -> Expr {
    try self.engine().checkHooks()
    let id = try id.asInt()
    return .makeBoolean(try self.engine().hooks.removeHandler(id, ofSheet: self.sheet(sheet).id))
  }
}

nonisolated extension StyleColor {

  /// Components that are not between 0 and 1 are replaced with the closest valid value.
  fileprivate init(_ color: LispKit.Color) {
    func byte(_ value: Double) -> UInt8 {
      return value > 0 ? UInt8((min(value, 1) * 255).rounded()) : 0
    }
    self.init(red: byte(Double(color.red)), green: byte(Double(color.green)),
              blue: byte(Double(color.blue)), alpha: byte(Double(color.alpha)))
  }
}

///
/// Converts styles to association lists and back, e.g. `((bold . #t) (color . "#C00000"))`
///
nonisolated struct StyleCoder {
  private let context: Context

  init(_ context: Context) {
    self.context = context
  }

  private func failure(_ message: String, _ irritants: Expr...) -> RuntimeError {
    return .custom("error", message, irritants)
  }

  // MARK: - Reading association lists

  /// Returns the entries of an association list or a hash table.
  private func entries(_ expr: Expr) throws -> [(name: String, value: Expr)] {
    let mappings: [(Expr, Expr)]
    if case .table(let table) = expr {
      mappings = table.mappings
    } else {
      let (elements, rest) = expr.toExprs()
      guard case .null = rest else {
        throw self.failure("$0 is not an association list", expr)
      }
      mappings = try elements.map { element in
        guard case .pair(let key, let value) = element else {
          throw self.failure("$0 is not an association list", expr)
        }
        return (key, value)
      }
    }
    return try mappings.map { (try self.name($0), $1) }
  }

  private func name(_ expr: Expr) throws -> String {
    if case .symbol(let symbol) = expr {
      return symbol.identifier
    }
    return try expr.asString()
  }

  /// Is it the symbol `default`, which removes a property?
  private func isDefault(_ expr: Expr) -> Bool {
    return self.isSymbol(expr, "default")
  }

  /// Is it the symbol `automatic`, which hides the property of a default?
  private func isAutomatic(_ expr: Expr) -> Bool {
    return self.isSymbol(expr, "automatic")
  }

  private func isSymbol(_ expr: Expr, _ name: String) -> Bool {
    if case .symbol(let symbol) = expr {
      return symbol.identifier == name
    }
    return false
  }

  /// The properties that can be `automatic`; borders are handled separately
  private static let properties: [String: StyleProperties] = [
    "font": .font, "size": .size, "bold": .bold, "italic": .italic, "underline": .underline,
    "strikethrough": .strikethrough, "color": .color, "background": .background, "align": .align,
    "valign": .valign, "wrap": .wrap, "format": .format
  ]

  /// Sets the properties in `properties`, and removes those with the value `default`.
  func update(_ style: inout CellStyle, _ properties: Expr) throws {
    for (name, value) in try self.entries(properties) {
      if self.isAutomatic(value), let property = StyleCoder.properties[name] {
        style.setAutomatic(property)
        continue
      }
      let value = self.isDefault(value) ? nil : value
      switch name {
        case "font":
          style.font = try value?.asString()
        case "size":
          style.size = try value.map { try self.number($0, above: 0) }
        case "bold":
          style.bold = try value.map { try self.boolean($0) }
        case "italic":
          style.italic = try value.map { try self.boolean($0) }
        case "underline":
          style.underline = try value.map { try self.boolean($0) }
        case "strikethrough":
          style.strikethrough = try value.map { try self.boolean($0) }
        case "color":
          style.color = try value.map { try self.color($0) }
        case "background":
          style.background = try value.map { try self.color($0) }
        case "align":
          style.align = try value.map { try self.choice($0, CellStyle.Alignment.init(rawValue:)) }
        case "valign":
          style.valign = try value.map {
            try self.choice($0, CellStyle.VerticalAlignment.init(rawValue:))
          }
        case "wrap":
          style.wrap = try value.map { try self.boolean($0) }
        case "format":
          style.format = try value.map { try self.format($0) }
        case "borders":
          try self.updateBorders(&style, value)
        default:
          throw self.failure("$0 is not a property of a style", .makeString(name))
      }
    }
  }

  private func boolean(_ expr: Expr) throws -> Bool {
    switch expr {
      case .true:
        return true
      case .false:
        return false
      default:
        throw self.failure("$0 is not a boolean", expr)
    }
  }

  private func number(_ expr: Expr, above limit: Double) throws -> Double {
    let number = try expr.asDouble(coerce: true)
    guard number.isFinite, number > limit else {
      throw self.failure("$0 is not a valid size", expr)
    }
    return number
  }

  /// A color is a color object of `(lispkit draw)`, or a string with 6 or 8 hexadecimal digits,
  /// with or without `#`.
  func color(_ expr: Expr) throws -> StyleColor {
    switch expr {
      case .object(let object):
        if let color = object as? LispKit.Color {
          return StyleColor(color)
        }
      case .string(let string):
        let text = string as String
        if let color = StyleColor(text.hasPrefix("#") ? text : "#" + text) {
          return color
        }
      default:
        break
    }
    throw self.failure("$0 is not a color; use e.g. \"#C00000\" or a color object", expr)
  }

  private func choice<T>(_ expr: Expr, _ make: (String) -> T?) throws -> T {
    guard let choice = make(try self.name(expr)) else {
      throw self.failure("$0 is not a valid choice", expr)
    }
    return choice
  }

  /// A format is a kind, e.g. `percent`, or a list with the kind and its properties, e.g.
  /// `(number (decimals . 2))`.
  private func format(_ expr: Expr) throws -> ValueFormat {
    guard case .pair(let kind, let properties) = expr else {
      return ValueFormat(try self.choice(expr, ValueFormat.Kind.init(rawValue:)))
    }
    var format = ValueFormat(try self.choice(kind, ValueFormat.Kind.init(rawValue:)))
    for (name, value) in try self.entries(properties) {
      switch name {
        case "decimals":
          format.decimals = try value.asInt(above: 0, below: ValueFormat.maxDecimals + 1)
        case "grouping":
          format.grouping = try self.boolean(value)
        case "currency":
          format.currency = try value.asString()
        case "pattern":
          format.pattern = try value.asString()
        default:
          throw self.failure("$0 is not a property of a format", .makeString(name))
      }
    }
    return format
  }

  /// Borders are given by edge, or for `all` edges: `#t`, or a list with a color and a width in
  /// points.
  private func updateBorders(_ style: inout CellStyle, _ value: Expr?) throws {
    guard let value else {
      style.borders = nil
      return
    }
    var borders = style.borders ?? CellBorders()
    let entries = self.isAutomatic(value) ? [("all", value)] : try self.entries(value)
    for (name, value) in entries {
      var edge: CellBorders.Edge? = nil
      if !self.isDefault(value) {
        var new = CellBorders.Edge()
        if case .true = value {
          // The default border
        } else if self.isAutomatic(value) {
          new.width = 0
        } else {
          for (name, value) in try self.entries(value) {
            switch name {
              case "color":
                new.color = try self.color(value)
              case "width":
                // A border without width hides that of a default
                new.width = try value.asDouble(coerce: true)
                guard new.width.isFinite, new.width >= 0 else {
                  throw self.failure("$0 is not a valid width", value)
                }
              default:
                throw self.failure("$0 is not a property of a border", .makeString(name))
            }
          }
        }
        edge = new
      }
      switch name {
        case "top":
          borders.top = edge
        case "left":
          borders.left = edge
        case "bottom":
          borders.bottom = edge
        case "right":
          borders.right = edge
        case "all":
          borders.top = edge
          borders.left = edge
          borders.bottom = edge
          borders.right = edge
        default:
          throw self.failure("$0 is not an edge of a cell", .makeString(name))
      }
    }
    style.borders = borders == CellBorders() ? nil : borders
  }

  // MARK: - Making association lists

  private func symbol(_ name: String) -> Expr {
    return .symbol(self.context.symbols.intern(name))
  }

  /// Leaves out the entries without a value.
  private func list(_ entries: [(String, Expr?)]) -> Expr {
    return .makeList(Exprs(entries.compactMap { name, value in
      value.map { .pair(self.symbol(name), $0) }
    }))
  }

  func expr(_ style: CellStyle) -> Expr {
    func automatic(_ property: StyleProperties) -> Expr? {
      return style.automatic.contains(property) ? self.symbol("automatic") : nil
    }
    return self.list([
      ("font", style.font.map { .makeString($0) } ?? automatic(.font)),
      ("size", style.size.map { .flonum($0) } ?? automatic(.size)),
      ("bold", style.bold.map { .makeBoolean($0) }),
      ("italic", style.italic.map { .makeBoolean($0) }),
      ("underline", style.underline.map { .makeBoolean($0) }),
      ("strikethrough", style.strikethrough.map { .makeBoolean($0) }),
      ("color", style.color.map { .makeString($0.description) } ?? automatic(.color)),
      ("background",
       style.background.map { .makeString($0.description) } ?? automatic(.background)),
      ("align", style.align.map { self.symbol($0.rawValue) } ?? automatic(.align)),
      ("valign", style.valign.map { self.symbol($0.rawValue) }),
      ("wrap", style.wrap.map { .makeBoolean($0) }),
      ("format", style.format.map { self.expr($0) } ?? automatic(.format)),
      ("borders", style.borders.map { self.expr($0) })
    ])
  }

  private func expr(_ format: ValueFormat) -> Expr {
    return .pair(self.symbol(format.kind.rawValue), self.list([
      ("decimals", format.decimals.map { .makeNumber($0) }),
      ("grouping", format.grouping.map { .makeBoolean($0) }),
      ("currency", format.currency.map { .makeString($0) }),
      ("pattern", format.pattern.map { .makeString($0) })
    ]))
  }

  private func expr(_ borders: CellBorders) -> Expr {
    func expr(_ edge: CellBorders.Edge?) -> Expr? {
      return edge.map { edge in
        self.list([
          ("color", edge.color.map { .makeString($0.description) }),
          ("width", .flonum(edge.width))
        ])
      }
    }
    return self.list([("top", expr(borders.top)), ("left", expr(borders.left)),
                      ("bottom", expr(borders.bottom)), ("right", expr(borders.right))])
  }
}

///
/// The types of columns as far as they determine which values are the same
///
nonisolated private enum ValueType {
  case number
  case boolean
  case string
  case date
  case data
  case array
  case object

  init(_ column: AnyColumn) {
    switch ObjectIdentifier(column.wrappedElementType) {
      case ObjectIdentifier(Int.self), ObjectIdentifier(Double.self):
        self = .number
      case ObjectIdentifier(Bool.self):
        self = .boolean
      case ObjectIdentifier(Date.self):
        self = .date
      case ObjectIdentifier(Data.self):
        self = .data
      case ObjectIdentifier([Any?].self):
        self = .array
      case ObjectIdentifier([String: Any?].self):
        self = .object
      default:
        self = .string
    }
  }

  /// Returns a key for a value as code sees it: two values of a column are the same if and only if
  /// their keys are equal. Returns nil if the value does not have this type.
  func key(of value: Expr) -> TableValue? {
    switch (self, value) {
      case (_, .void):
        return .missing
      case (.boolean, .true), (.boolean, .false):
        return .boolean(value.isTrue)
      case (_, .false):
        // The procedures of `(lispkit data-frame)` use it for missing values
        return .missing
      case (.number, .fixnum), (.number, .flonum), (.string, .string), (.date, .object),
           (.data, .bytes):
        return ValueType.key(ofContent: value)
      case (.array, .null), (.array, .pair):
        return ValueType.elements(value).map { .array($0) }
      case (.object, .null):
        return .object([:])
      case (.object, .pair):
        return ValueType.members(value).map { .object($0) }
      default:
        return nil
    }
  }

  /// Returns a key for a value whose type is not known, e.g. an element of an array.
  private static func key(ofContent value: Expr) -> TableValue? {
    switch value {
      case .void:
        return .missing
      case .true, .false:
        return .boolean(value.isTrue)
      case .fixnum(let number):
        return .integer(Int(number))
      case .flonum(let number):
        return Int(exactly: number).map { .integer($0) } ?? .double(number)
      case .string(let text):
        return .string(text as String)
      case .object(let object):
        return (object as? NativeDateTime)?.value.date.map { .date($0) }
      case .bytes(let bytes):
        return .data(Data(bytes.value))
      case .null, .pair:
        // For code, an empty object is the same as an empty array
        return ValueType.members(value).flatMap { $0.isEmpty ? nil : .object($0) } ??
               ValueType.elements(value).map { .array($0) }
      default:
        return nil
    }
  }

  private static func elements(_ list: Expr) -> [TableValue]? {
    var (list, elements): (Expr, [TableValue]) = (list, [])
    while case .pair(let value, let rest) = list {
      guard let element = ValueType.key(ofContent: value) else {
        return nil
      }
      elements.append(element)
      list = rest
    }
    return list.isNull ? elements : nil
  }

  /// The members of an object, which is an association list with symbols as keys
  private static func members(_ list: Expr) -> [String: TableValue]? {
    var (list, members): (Expr, [String: TableValue]) = (list, [:])
    while case .pair(.pair(.symbol(let name), let value), let rest) = list {
      guard let member = ValueType.key(ofContent: value) else {
        return nil
      }
      members[name.identifier] = member
      list = rest
    }
    return list.isNull ? members : nil
  }
}

///
/// Comparisons of the values of a column that do not need to compare all pairs of values, since two
/// values are the same if they have the same key
///
nonisolated private enum ValueComparison: String {
  /// By the type of the column
  case type
  case stringIgnoringCase = "string-ci=?"
  case string = "string=?"
  case number = "="
  case equal = "equal?"

  /// Returns nil if the procedure fails for such a value, or if it is not known to be the same as
  /// the comparison of keys. Then, the procedure itself has to be called.
  func key(of value: Expr, _ type: ValueType) -> TableValue? {
    guard let key = type.key(of: value), key != .missing else {
      return type.key(of: value)
    }
    switch (self, key) {
      case (.type, _), (.string, .string), (.number, .integer), (.number, .double):
        return key
      case (.stringIgnoringCase, .string(let text)):
        // Like in LispKit
        return .string(text.lowercased())
      case (.equal, .boolean), (.equal, .data):
        return key
      case (.equal, .integer):
        // 0.0 and -0.0 are different for `equal?`
        if case .fixnum = value {
          return key
        }
        return nil
      case (.equal, .string(let text)):
        // Unlike `string=?`, it distinguishes different encodings of the same character
        return .data(Data(text.utf8))
      default:
        return nil
    }
  }
}
