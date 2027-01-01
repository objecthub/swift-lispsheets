//
//  VisibleRows.swift
//  LispSheets
//

import Foundation

///
/// The rows of a sheet that its active view does not hide, counted from 0 without gaps. Commands
/// such as pasting work on a sheet that only has these rows (see `compacted`), and their changes
/// are then transferred to the sheet of the document (see `expanded`). Rows that the user has
/// hidden are not left out.
///
nonisolated struct VisibleRows: Sendable {

  /// The rows that the view hides
  let hidden: IndexRanges

  /// The index of the first visible row after each range of hidden ones, and how many rows are
  /// hidden up to there
  private let gaps: [(index: Int, count: Int)]

  init(hiding hidden: IndexRanges) {
    self.hidden = hidden
    var gaps: [(index: Int, count: Int)] = []
    var count = 0
    for range in hidden.ranges {
      let index = range.lowerBound - count
      count += range.count
      gaps.append((index, count))
    }
    self.gaps = gaps
  }

  /// Returns the number of the row with an index. Behind the last hidden row, there is no end.
  func row(at index: Int) -> Int {
    var (low, high) = (0, self.gaps.count)
    while low < high {
      let middle = (low + high) / 2
      if self.gaps[middle].index <= index {
        low = middle + 1
      } else {
        high = middle
      }
    }
    return low == 0 ? index : index + self.gaps[low - 1].count
  }

  /// Returns how many visible rows are before `row`.
  func count(before row: Int) -> Int {
    var (low, high) = (0, self.hidden.ranges.count)
    while low < high {
      let middle = (low + high) / 2
      if self.hidden.ranges[middle].lowerBound < row {
        low = middle + 1
      } else {
        high = middle
      }
    }
    guard low > 0 else {
      return row
    }
    let inside = max(0, self.hidden.ranges[low - 1].upperBound - row + 1)
    return row - self.gaps[low - 1].count + inside
  }

  /// Returns the index of a row, or nil if it is hidden.
  func index(of row: Int) -> Int? {
    return self.hidden.contains(row) ? nil : self.count(before: row)
  }

  /// Returns the indices of the visible rows in `rows`, or nil if there are none.
  func indices(of rows: ClosedRange<Int>) -> ClosedRange<Int>? {
    let start = self.count(before: rows.lowerBound)
    let end = self.count(before: rows.upperBound + 1)
    return start < end ? start...(end - 1) : nil
  }

  /// Returns the rows from the first to the last index, including hidden ones between them.
  func rows(at indices: ClosedRange<Int>) -> ClosedRange<Int> {
    return self.row(at: indices.lowerBound)...self.row(at: indices.upperBound)
  }

  // MARK: - Areas

  /// Returns the visible cells of an area of the sheet, or nil if there are none. Whole columns end
  /// where the sheet ends, since a format of them would also apply to the hidden rows.
  func compacted(_ area: StyleArea, rowCount: Int) -> StyleArea? {
    return self.indices(of: area.rows ?? 0...(rowCount - 1)).map {
      StyleArea(columns: area.columns, rows: $0)
    }
  }

  func compacted(_ area: CellArea) -> CellArea? {
    return self.indices(of: area.rows).map { CellArea(columns: area.columns, rows: $0) }
  }

  func expanded(_ area: StyleArea) -> StyleArea {
    return StyleArea(columns: area.columns, rows: area.rows.map { self.rows(at: $0) })
  }

  /// Returns the plan for the visible cells of `plan`, or nil if there is nothing to fill.
  func compacted(_ plan: FillPlan) -> FillPlan? {
    guard let source = self.compacted(plan.source), let target = self.compacted(plan.target) else {
      return nil
    }
    return FillPlan(source, plan.direction, plan.isVertical ? target.rows.count : plan.count)
  }

  func expanded(_ plan: FillPlan) -> FillPlan {
    let source = CellArea(columns: plan.source.columns, rows: self.rows(at: plan.source.rows))
    guard plan.isVertical else {
      return FillPlan(source, plan.direction, plan.count)
    }
    let target = self.rows(at: plan.target.rows)
    return FillPlan(source, plan.direction,
                    plan.isForward ? target.upperBound - source.rows.upperBound :
                      source.rows.lowerBound - target.lowerBound)
  }

  // MARK: - Sheets

  /// Returns a sheet that only has the visible rows.
  func compacted(_ sheet: WorkbookSheet) -> WorkbookSheet {
    var result = sheet
    result.cells = [:]
    for (pos, cell) in sheet.cells {
      if let index = self.index(of: pos.row) {
        result.cells[CellPosition(column: pos.column, row: index)] = cell
      }
    }
    result.layout.rowCount = max(1, self.count(before: sheet.layout.rowCount))
    result.layout.rowHeights = self.compacted(sheet.layout.rowHeights)
    result.layout.hiddenRows = IndexRanges(sheet.layout.hiddenRows.ranges.compactMap {
      self.indices(of: $0)
    })
    result.layout.frozenRows = self.count(before: sheet.layout.frozenRows)
    result.layout.mergedAreas = MergedAreas(sheet.layout.mergedAreas.areas.compactMap {
      self.compacted($0)
    })
    result.styles.rows = self.compacted(sheet.styles.rows)
    return result
  }

  private func compacted<T>(_ values: [Int: T]) -> [Int: T] {
    var result: [Int: T] = [:]
    for (row, value) in values {
      if let index = self.index(of: row) {
        result[index] = value
      }
    }
    return result
  }

  private func expanded<T>(_ values: [Int: T], into old: [Int: T]) -> [Int: T] {
    var result = old.filter { self.hidden.contains($0.key) }
    for (index, value) in values {
      result[self.row(at: index)] = value
    }
    return result
  }

  /// Returns `old` with the changes of a command. `compact` is what the command has made of the
  /// result of `compacted(old)`. Throws an error if a merged cell would contain hidden rows.
  func expanded(_ compact: WorkbookSheet, into old: WorkbookSheet) throws -> WorkbookSheet {
    var result = old
    result.cells = old.cells.filter { self.hidden.contains($0.key.row) }
    for (pos, cell) in compact.cells {
      result.cells[CellPosition(column: pos.column, row: self.row(at: pos.row))] = cell
    }
    result.layout.columnCount = compact.layout.columnCount
    result.layout.columnWidths = compact.layout.columnWidths
    result.layout.rowCount = max(old.layout.rowCount, self.row(at: compact.layout.rowCount - 1) + 1)
    result.layout.rowHeights = self.expanded(compact.layout.rowHeights, into: old.layout.rowHeights)
    result.styles.sheet = compact.styles.sheet
    result.styles.columns = compact.styles.columns
    result.styles.rows = self.expanded(compact.styles.rows, into: old.styles.rows)
    try self.expandMergedAreas(compact, old, &result)
    return result
  }

  private func expandMergedAreas(_ compact: WorkbookSheet,
                                 _ old: WorkbookSheet,
                                 _ result: inout WorkbookSheet) throws {
    let areas = old.layout.mergedAreas.areas
    guard !areas.isEmpty || !compact.layout.mergedAreas.isEmpty else {
      return
    }
    // The areas that have not changed keep their hidden rows
    var new = Set(compact.layout.mergedAreas.areas)
    var kept = areas.filter { area in
      self.compacted(area).map { new.remove($0) != nil } ?? true
    }
    for area in new {
      let rows = self.rows(at: area.rows)
      guard rows.count == area.rows.count else {
        throw HiddenRowsError.mergedCell
      }
      kept.append(CellArea(columns: area.columns, rows: rows))
    }
    result.layout.mergedAreas = MergedAreas(kept)
    for (pos, cell) in result.cells
        where cell.content != nil && cell.content != old.cells[pos]?.content &&
          result.layout.mergedAreas.isCovered(pos) {
      throw HiddenRowsError.mergedCell
    }
  }
}

///
/// Why a command is not possible while the active view hides rows
///
nonisolated enum HiddenRowsError: LocalizedError, Equatable {
  /// Cells cannot be cut, moved or merged if some of them are hidden
  case selection
  /// The place for cells that were cut contains hidden rows
  case target
  /// Whole columns or a whole sheet would be replaced
  case columns
  /// A merged cell would contain hidden rows
  case mergedCell

  var errorDescription: String? {
    switch self {
      case .selection:
        return "The view hides some of the selected rows. Choose “No View” first."
      case .target:
        return "The view hides rows in this place. Choose “No View” first."
      case .columns:
        return "The view hides rows, so whole columns cannot be pasted. Choose “No View” first."
      case .mergedCell:
        return "The view hides rows of a merged cell. Choose “No View” first."
    }
  }
}
