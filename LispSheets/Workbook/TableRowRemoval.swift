//
//  TableRowRemoval.swift
//  LispSheets
//

import Foundation
import LispKitCS

///
/// What happens to a sheet when rows of a table in its cells are deleted: the cells of the table
/// below them move up. In contrast to deleting rows of the sheet, the cells beside and below the
/// table stay where they are. The table gets smaller, and the cells at its old end become empty.
///
nonisolated struct TableRowRemoval: Hashable, Sendable {

  nonisolated enum RemovalError: LocalizedError, Hashable {
    case mergedCells(CellArea)
    case hiddenRows
    /// The formula in a cell has a reference that cannot follow
    case formula(String, String)

    var errorDescription: String? {
      switch self {
        case .mergedCells(let area):
          return "The merged cell \(area) is in the way. Unmerge it first."
        case .hiddenRows:
          return "The view of the sheet hides some of these rows. Show all rows of the sheet first."
        case .formula(let cell, let reference):
          return "The formula in \(cell) refers to \(reference). Only some of these cells belong " +
            "to the table and would move. Change the formula first, or delete the rows in the sheet."
      }
    }
  }

  /// A reference that cannot follow, since only some of its cells move
  nonisolated struct Conflict: Error {
    let reference: String
  }

  /// The cells of the table, with the names of its columns
  let area: CellArea

  /// The deleted rows of the sheet in ascending order
  let rows: [Int]

  /// `rows` must not be empty and have to be in the area.
  init(_ rows: Set<Int>, of area: CellArea) {
    self.area = area
    self.rows = rows.sorted()
  }

  private var first: Int {
    return self.rows[0]
  }

  private var last: Int {
    return self.area.rows.upperBound
  }

  /// The cells whose contents change
  var changedArea: CellArea {
    return CellArea(columns: self.area.columns, rows: self.first...self.last)
  }

  /// The cells of the table afterwards. A single row always remains.
  var remainingArea: CellArea {
    let start = self.area.rows.lowerBound
    return CellArea(columns: self.area.columns,
                    rows: start...max(start, self.last - self.rows.count))
  }

  /// The number of deleted rows before `row`
  private func count(before row: Int) -> Int {
    var (low, high) = (0, self.rows.count)
    while low < high {
      let middle = (low + high) / 2
      if self.rows[middle] < row {
        low = middle + 1
      } else {
        high = middle
      }
    }
    return low
  }

  /// Returns where a cell goes; nil if it is deleted.
  func target(of pos: CellPosition) -> CellPosition? {
    guard self.changedArea.contains(pos) else {
      return pos
    }
    let count = self.count(before: pos.row)
    return count < self.rows.count && self.rows[count] == pos.row ? nil :
      CellPosition(column: pos.column, row: pos.row - count)
  }

  /// Returns a reference to the same cells after the change. `$` makes no difference. A range gets
  /// smaller if some of its rows are deleted. It can also contain cells beside the table, as long as
  /// it contains all cells that move.
  func moved(_ reference: CSReference) throws -> CSReference {
    guard !reference.isInvalid, let row1 = reference.from.row,
          let row2 = (reference.to ?? reference.from).row else {
      // Whole columns contain all cells
      return reference
    }
    let (start, end) = (min(row1, row2), max(row1, row2))
    var columns = 0...Int.max
    if let column1 = reference.from.column, let column2 = (reference.to ?? reference.from).column {
      columns = min(column1, column2)...max(column1, column2)
    }
    guard columns.overlaps(self.area.columns), start <= self.last, end >= self.first else {
      return reference
    }
    let (startsInside, endsInside) = (start > self.first, end < self.last)
    guard self.area.columns.contains(columns.lowerBound),
          self.area.columns.contains(columns.upperBound) else {
      if startsInside || endsInside {
        throw Conflict(reference: reference.text)
      }
      return reference
    }
    let newStart = startsInside ? start - self.count(before: start) : start
    let newEnd = end <= self.last ? end - self.count(before: end + 1) : end
    guard newStart <= newEnd else {
      return .invalid
    }
    var result = reference
    result.from.row = row1 <= row2 ? newStart : newEnd
    result.to?.row = row1 <= row2 ? newEnd : newStart
    result.text = CSReferenceName.text(of: result)
    return result
  }
}

nonisolated extension WorkbookSheet {

  /// Deletes rows of a table. The formulas are not changed here. Throws an error if merged cells are
  /// in the way.
  mutating func apply(_ removal: TableRowRemoval, toTable id: TableID) throws {
    let changed = removal.changedArea
    if let merged = self.layout.mergedAreas.touching(StyleArea(changed)).areas.first {
      throw TableRowRemoval.RemovalError.mergedCells(merged)
    }
    let old = self.cells.filter { changed.contains($0.key) }
    for pos in old.keys {
      self.cells[pos] = nil
    }
    for (pos, cell) in old {
      if let target = removal.target(of: pos) {
        self.cells[target] = cell
      }
    }
    for index in self.tables.indices where self.tables[index].id == id {
      if case .region(_, let hasNames) = self.tables[index].source {
        self.tables[index].source = .region(removal.remainingArea, hasNames: hasNames)
      }
    }
  }
}
