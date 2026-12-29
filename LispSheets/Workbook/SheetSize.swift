//
//  SheetSize.swift
//  LispSheets
//

import LispKitCS

///
/// The number of columns and rows of a sheet. It changes only when the user or a program adds,
/// inserts or deletes some, or puts something behind the last ones.
///
nonisolated extension SheetLayout {
  static let defaultColumnCount = 26
  static let defaultRowCount = 200
  static let maxColumnCount = CellPosition.maxColumn + 1
  static let maxRowCount = CellPosition.maxRow + 1

  /// Are all cells of `area` in the sheet? Of whole columns and rows, only their indices matter.
  func contains(_ area: StyleArea) -> Bool {
    return area.columns?.upperBound ?? 0 < self.columnCount &&
      area.rows?.upperBound ?? 0 < self.rowCount
  }

  /// Adds the columns and rows that are missing for `area`, as far as this is possible.
  mutating func grow(toContain area: StyleArea) {
    if let last = area.columns?.upperBound, last >= self.columnCount {
      self.columnCount = min(last, CellPosition.maxColumn) + 1
    }
    if let last = area.rows?.upperBound, last >= self.rowCount {
      self.rowCount = min(last, CellPosition.maxRow) + 1
    }
  }

  /// Returns the number of rows or columns after they were inserted or deleted.
  func count(after change: CSSheetChange) -> Int {
    let count = change.affectsRows ? self.rowCount : self.columnCount
    return change.isInsertion ? max(count, change.index) + change.count :
      change.adjusted(count: count)
  }

  /// Can rows or columns be inserted or deleted? One of them has to remain, and there must not be
  /// too many.
  func permits(_ change: CSSheetChange) -> Bool {
    let limit = change.affectsRows ? SheetLayout.maxRowCount : SheetLayout.maxColumnCount
    return change.isValid && 1...limit ~= self.count(after: change)
  }
}

nonisolated extension WorkbookSheet {

  /// Makes the sheet large enough for the contents of all cells and for all merged cells.
  mutating func growToContent() {
    for (pos, cell) in self.cells where cell.content != nil {
      self.layout.grow(toContain: StyleArea(pos))
    }
    for area in self.layout.mergedAreas.areas {
      self.layout.grow(toContain: StyleArea(area))
    }
  }
}
