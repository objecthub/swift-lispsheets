//
//  SortPlan.swift
//  LispSheets
//

import Foundation
import LispKit

///
/// A column by which rows are sorted
///
nonisolated struct SortColumn: Hashable, Sendable {
  var column: Int

  /// From Z to A instead of from A to Z?
  var isDescending = false
}

///
/// Why cells cannot be sorted
///
nonisolated enum SortError: LocalizedError, Equatable {
  /// A merged cell has several rows
  case mergedRows(CellArea)
  /// Only some of the cells of a merged one would move
  case partlySelected(CellArea)
  /// The names of the columns of a table would move
  case tableNames(String)
  /// The code that computes the values does not run
  case notTrusted(CellPosition)
  /// The formula has no result, e.g. since the user has stopped it
  case notComputed(CellPosition)

  var errorDescription: String? {
    switch self {
      case .mergedRows(let area):
        return "The merged cell \(area) has several rows, so its rows cannot be sorted. Unmerge " +
          "it first."
      case .partlySelected(let area):
        return "Only some of the cells that are merged to \(area) would be sorted. Unmerge them " +
          "first, or select all of them."
      case .tableNames(let name):
        return "The names of the columns of the table “\(name)” would move. Sort only the rows " +
          "below them."
      case .notTrusted(let pos):
        return "The formula in \(pos) is not computed until you trust the code of this " +
          "workbook, so the rows cannot be sorted by it."
      case .notComputed(let pos):
        return "The formula in \(pos) was not computed, so the rows cannot be sorted by it."
    }
  }
}

// MARK: - Order of values

///
/// What the order of a row depends on: the value of one of its cells. The cases are in the order
/// from A to Z.
///
nonisolated enum SortKey {
  /// A real number
  case number(Expr)
  case date(Date)
  /// Strings, symbols and characters
  case text(String)
  case boolean(Bool)
  /// Values without an order, e.g. lists and images
  case other
  case error
  /// Nothing, or a text without characters
  case empty

  init(_ value: Expr) {
    switch value {
      case .void:
        self = .empty
      case .fixnum, .bignum, .rational:
        self = .number(value)
      case .flonum(let number):
        self = number.isNaN ? .other : .number(value)
      case .true:
        self = .boolean(true)
      case .false:
        self = .boolean(false)
      case .string(let string):
        self = string.length == 0 ? .empty : .text(string as String)
      case .symbol(let symbol):
        self = .text(symbol.identifier)
      case .char(let char):
        self = .text(String(utf16CodeUnits: [char], count: 1))
      case .error:
        self = .error
      case .object(let object):
        guard let dateTime = object as? NativeDateTime,
              let date = dateTime.value.date ??
                CellDate(dateTime.value)?.dateTime?.value.date else {
          self = .other
          return
        }
        self = .date(date)
      default:
        self = .other
    }
  }

  private var rank: Int {
    switch self {
      case .number:
        return 0
      case .date:
        return 1
      case .text:
        return 2
      case .boolean:
        return 3
      case .other:
        return 4
      case .error:
        return 5
      case .empty:
        return 6
    }
  }

  /// Is the value one of those that stay at the end in both directions?
  private var isLast: Bool {
    return self.rank > 3
  }

  /// Compares two values for sorting. Text is compared as it is usual in `locale`; upper and lower
  /// case make no difference, and digits in it are numbers.
  func compare(to other: SortKey, isDescending: Bool, locale: Locale) -> ComparisonResult {
    func compare<T: Comparable>(_ first: T, _ second: T) -> ComparisonResult {
      return first < second ? .orderedAscending : second < first ? .orderedDescending : .orderedSame
    }
    let result: ComparisonResult
    switch (self, other) {
      case (.number(let first), .number(let second)):
        switch try? compareNumber(first, with: second) {
          case .less:
            result = .orderedAscending
          case .greater:
            result = .orderedDescending
          default:
            result = .orderedSame
        }
      case (.date(let first), .date(let second)):
        result = compare(first, second)
      case (.text(let first), .text(let second)):
        result = first.compare(second, options: [.caseInsensitive, .numeric], range: nil,
                               locale: locale)
      case (.boolean(let first), .boolean(let second)):
        result = compare(first ? 1 : 0, second ? 1 : 0)
      default:
        result = compare(self.rank, other.rank)
    }
    guard isDescending && !self.isLast && !other.isLast else {
      return result
    }
    switch result {
      case .orderedAscending:
        return .orderedDescending
      case .orderedDescending:
        return .orderedAscending
      case .orderedSame:
        return .orderedSame
    }
  }
}

// MARK: - Finding the rows

///
/// The cells that are sorted
///
nonisolated struct SortArea: Hashable, Sendable {

  /// The columns whose cells move; nil for whole rows
  let columns: ClosedRange<Int>?

  /// The rows. Hidden ones among them stay where they are.
  let rows: ClosedRange<Int>

  /// The row above that stays, since it is the header; nil if there is none, or if the rows above
  /// are frozen
  var header: Int? = nil

  /// Do frozen rows limit the area? Then, no other row is taken for the header.
  var isBelowFrozenRows = false

  /// What the menu calls the cells, e.g. "Rows 2–48" or "B2:D48"
  var title: String {
    return self.columns.map { CellArea(columns: $0, rows: self.rows).description } ??
      GridSelection.title(.rows, self.rows)
  }
}

nonisolated extension WorkbookSheet {

  /// Returns the cells of `area` that are sorted, or nil if there are not at least two rows.
  /// Frozen rows stay, and empty ones at both ends are left out. Without frozen rows, the first row
  /// stays if it is a header. `hasHeader` tells this; if it is nil, the content decides. `state`
  /// returns what a cell shows.
  func sortArea(in area: StyleArea,
                hasHeader: Bool? = nil,
                state: (CellPosition) -> CellState?) -> SortArea? {
    guard let (header, rows) = self.dataRows(in: area, hasHeader: hasHeader, state: state),
          self.layout.hiddenRows.outside(in: rows).count > 1 else {
      return nil
    }
    return SortArea(columns: area.columns, rows: rows, header: header,
                    isBelowFrozenRows: (area.rows?.lowerBound ?? 0) < self.layout.frozenRows)
  }

  /// Returns the rows of `area` with content below the header, and the header if there is one, by
  /// the same rules as `sortArea`. Nil if there is only a header, or no row at all.
  func dataRows(in area: StyleArea,
                hasHeader: Bool? = nil,
                state: (CellPosition) -> CellState?) -> (header: Int?, rows: ClosedRange<Int>)? {
    var (first, last) = (Int.max, -1)
    for (pos, cell) in self.cells
        where cell.content != nil && pos.row >= self.layout.frozenRows && area.contains(pos) {
      first = min(first, pos.row)
      last = max(last, pos.row)
    }
    // A single row can only be told from a header if there are frozen ones
    guard first < last || first == last && self.layout.frozenRows > 0 && hasHeader != true else {
      return nil
    }
    let staysFirst = hasHeader ?? (self.layout.frozenRows == 0 &&
      self.isHeader(first, columns: area.columns, state: state))
    return (staysFirst ? first : nil, (staysFirst ? first + 1 : first)...last)
  }

  /// Does a row look like the header of the ones below? It holds the names of the columns of a
  /// table, or only text, and there is something else than text directly below one of its cells.
  private func isHeader(_ row: Int,
                        columns: ClosedRange<Int>?,
                        state: (CellPosition) -> CellState?) -> Bool {
    let hasNames = self.tables.contains { table in
      guard case .region(let area) = table.source else {
        return false
      }
      return area.rows.lowerBound == row && columns?.overlaps(area.columns) ?? true
    }
    if hasNames {
      return true
    }
    let header = self.cells.filter { pos, cell in
      pos.row == row && cell.content != nil && columns?.contains(pos.column) ?? true
    }
    let isText = header.allSatisfy { pos, cell in
      if case .value(let value, _) = cell.content {
        return value.string != nil
      }
      return state(pos).map {
        $0.value == nil && $0.boolean == nil && $0.image == nil && $0.button == nil &&
          $0.error == nil && !$0.text.isEmpty
      } ?? false
    }
    return isText && header.keys.contains { pos in
      let below = state(CellPosition(column: pos.column, row: row + 1))
      return below?.value != nil || below?.boolean != nil
    }
  }
}

// MARK: - Sorting

///
/// Which row goes where when rows are sorted
///
nonisolated struct SortPlan {

  /// The columns whose cells move; nil for whole rows
  let columns: ClosedRange<Int>?

  /// The rows that are sorted, from top to bottom. Hidden ones are not among them.
  let rows: [Int]

  /// The rows whose cells get into `rows`, in the new order
  let sources: [Int]

  /// The new rows of all sorted ones
  private let targets: [Int: Int]

  /// `key` returns the value of a cell. This throws an error if the rows of `sheet` cannot be
  /// sorted. Rows with equal values stay in their order, and empty ones get to the end.
  init(_ area: SortArea,
       by columns: [SortColumn],
       in sheet: WorkbookSheet,
       locale: Locale,
       key: (CellPosition) throws -> SortKey) throws {
    self.columns = area.columns
    self.rows = sheet.layout.hiddenRows.outside(in: area.rows)
    var filled: Set<Int> = []
    for (pos, cell) in sheet.cells
        where cell.content != nil && area.columns?.contains(pos.column) ?? true {
      filled.insert(pos.row)
    }
    let keys = try self.rows.map { row in
      try columns.map { try key(CellPosition(column: $0.column, row: row)) }
    }
    let isFilled = self.rows.map { filled.contains($0) }
    let order = self.rows.indices.sorted { first, second in
      for (index, column) in columns.enumerated() {
        let result = keys[first][index].compare(to: keys[second][index],
                                                isDescending: column.isDescending, locale: locale)
        if result != .orderedSame {
          return result == .orderedAscending
        }
      }
      return isFilled[first] == isFilled[second] ? first < second : isFilled[first]
    }
    let rows = self.rows
    self.sources = order.map { rows[$0] }
    self.targets = Dictionary(uniqueKeysWithValues: zip(self.sources, rows))
    try self.check(sheet)
  }

  private func check(_ sheet: WorkbookSheet) throws {
    guard let first = self.rows.first, let last = self.rows.last else {
      return
    }
    let area = StyleArea(columns: self.columns, rows: first...last)
    for merged in sheet.layout.mergedAreas.touching(area).areas
        where merged.rows.contains(where: { self.targets[$0] != nil }) {
      guard merged.rows.count == 1 else {
        throw SortError.mergedRows(merged)
      }
      guard area.contains(merged) else {
        throw SortError.partlySelected(merged)
      }
    }
    for table in sheet.tables {
      if case .region(let region) = table.source, self.columns?.overlaps(region.columns) ?? true,
         let target = self.targets[region.rows.lowerBound], target != region.rows.lowerBound {
        throw SortError.tableNames(table.name)
      }
    }
  }

  /// Are the rows in the right order already?
  var isEmpty: Bool {
    return self.rows == self.sources
  }

  private func contains(column: Int) -> Bool {
    return self.columns?.contains(column) ?? true
  }

  /// Returns where the content of a cell gets.
  func target(of pos: CellPosition) -> CellPosition {
    guard self.contains(column: pos.column), let row = self.targets[pos.row] else {
      return pos
    }
    return CellPosition(column: pos.column, row: row)
  }

  /// Returns what belongs to cells for their new positions.
  func moved<Value>(_ cells: [CellPosition: Value]) -> [CellPosition: Value] {
    return Dictionary(uniqueKeysWithValues: cells.map { (self.target(of: $0), $1) })
  }

  /// Do cells of `row` belong to those that are sorted, in the columns `first` to `last`? These are
  /// nil for a whole row.
  func contains(row: Int, columns first: Int?, _ last: Int?) -> Bool {
    guard self.targets[row] != nil else {
      return false
    }
    guard let columns = self.columns else {
      return true
    }
    guard let first, let last else {
      return false
    }
    return columns.contains(first) && columns.contains(last)
  }
}

nonisolated extension WorkbookSheet {

  /// Moves the cells as `plan` says. `formulas` are the new sources of the formulas that change,
  /// for their old positions. The cells take their styles along, but the borders stay where they
  /// are. Whole rows also take their heights and default styles along.
  mutating func sort(_ plan: SortPlan,
                     formulas: [CellPosition: String],
                     workbookStyle: CellStyle) {
    let old = self
    var moved: [(source: CellPosition, target: CellPosition)] = []
    for pos in old.cells.keys {
      let target = plan.target(of: pos)
      if target != pos {
        moved.append((pos, target))
      }
    }
    for (pos, _) in moved {
      let borders = WorkbookSheet.style(nil, borders: old.cells[pos]?.style?.borders)
      self.cells[pos] = borders.map { Cell(style: $0) }
    }
    for (source, target) in moved {
      guard var cell = old.cells[source] else {
        continue
      }
      if let formula = formulas[source], case .formula(_, let syntax) = cell.content {
        cell.content = .formula(formula, syntax: syntax)
      }
      cell.style = WorkbookSheet.style(cell.style, borders: old.cells[target]?.style?.borders)
      self.cells[target] = cell.isEmpty ? nil : cell
    }
    if let columns = plan.columns {
      self.keepLooks(of: old, plan, columns, workbookStyle)
    } else {
      for (source, target) in zip(plan.sources, plan.rows) where source != target {
        self.layout.rowHeights[target] = old.layout.rowHeights[source]
        self.styles.rows[target] = WorkbookSheet.style(old.styles.rows[source],
                                                       borders: old.styles.rows[target]?.borders)
      }
    }
    self.moveMergedCells(plan, workbookStyle)
  }

  /// Returns `style` with other borders, or nil if it is empty.
  private static func style(_ style: CellStyle?, borders: CellBorders?) -> CellStyle? {
    var style = style ?? CellStyle()
    style.borders = borders
    return style.isEmpty ? nil : style
  }

  /// If the default styles of the rows differ, cells that leave their row need more properties
  /// themselves to look the same.
  private mutating func keepLooks(of old: WorkbookSheet,
                                  _ plan: SortPlan,
                                  _ columns: ClosedRange<Int>,
                                  _ workbookStyle: CellStyle) {
    let defaults = Set(plan.rows.map {
      WorkbookSheet.style(old.styles.rows[$0], borders: nil) ?? CellStyle()
    })
    guard defaults.count > 1 else {
      return
    }
    for (row, target) in zip(plan.sources, plan.rows) where row != target {
      for column in columns {
        let source = CellPosition(column: column, row: row)
        let target = CellPosition(column: column, row: target)
        var look = old.effectiveStyle(at: source, workbookStyle: workbookStyle)
        look.borders = nil
        for side in CellBorders.Side.allCases {
          look.setBorder(old.border(side, at: target, workbookStyle: workbookStyle), side)
        }
        self.setLook(look, own: old.cells[source]?.style, at: target, workbookStyle)
      }
    }
  }

  private mutating func moveMergedCells(_ plan: SortPlan, _ workbookStyle: CellStyle) {
    let moved = self.layout.mergedAreas.areas.filter { plan.target(of: $0.first) != $0.first }
    self.layout.mergedAreas.remove(MergedAreas(moved))
    for area in moved {
      let row = plan.target(of: area.first).row
      let target = CellArea(columns: area.columns, rows: row...row)
      self.layout.mergedAreas.insert(target)
      // There are no borders inside of a merged cell
      let hasInnerBorder = target.columns.dropFirst().contains {
        self.border(.left, at: CellPosition(column: $0, row: row),
                    workbookStyle: workbookStyle) != nil
      }
      if hasInnerBorder {
        self.setBorders(.vertical, nil, in: StyleArea(target), workbookStyle: workbookStyle)
      }
    }
  }
}
