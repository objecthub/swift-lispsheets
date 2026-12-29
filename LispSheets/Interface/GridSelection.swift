//
//  GridSelection.swift
//  LispSheets
//

import LispKitCS

///
/// The selected cells of a sheet: a rectangle, whole columns, whole rows, or the whole sheet
///
nonisolated struct GridSelection: Hashable, Sendable {

  nonisolated enum Kind: Sendable {
    case cells
    case columns
    case rows
    case sheet
  }

  let kind: Kind

  /// The cell where the user has started to select
  let start: CellPosition

  /// The cell in the opposite corner; for whole columns, it is in the row of the first one, and for
  /// whole rows in its column
  private(set) var end: CellPosition

  /// The cell that the formula bar shows, and that typing changes. If the selection starts in a
  /// merged cell, this is the first one of its cells (see `adjusted`).
  private(set) var active: CellPosition

  /// The merged cell to which the active cell belongs
  private(set) var activeArea: CellArea? = nil

  /// The selected rectangle if merged cells make it larger than the one from `start` to `end`
  private var grown: CellArea? = nil

  /// Selects `active`, or the columns, the rows or the sheet to which it belongs.
  init(_ active: CellPosition, _ kind: Kind = .cells) {
    self.kind = kind
    self.start = active
    self.end = active
    self.active = active
  }

  /// Selects all cells in `area`.
  init(_ area: StyleArea) {
    let first = CellPosition(column: area.columns?.lowerBound ?? 0, row: area.rows?.lowerBound ?? 0)
    let kind: Kind = area.rows == nil ? area.columns == nil ? .sheet : .columns :
      area.columns == nil ? .rows : .cells
    self.init(first, kind)
    self.end.column = area.columns?.upperBound ?? first.column
    self.end.row = area.rows?.upperBound ?? first.row
  }

  /// Parses what the user types for selecting cells: `B3`, `B2:C9`, whole columns such as `B:D`, or
  /// whole rows such as `3:5`. The references of formulas work, too, e.g. `$B$3` or `B*`.
  init?(_ name: String) {
    let name = name.uppercased().filter { !$0.isWhitespace && $0 != "$" }
    let parts = name.split(separator: ":", omittingEmptySubsequences: false).map { String($0) }
    guard 1...2 ~= parts.count, parts.count == 2 || CellPosition(name) != nil ||
            name.contains("*") else {
      return nil
    }
    let corners = parts.map { part -> (column: Int?, row: Int?) in
      if let pos = CellPosition(part) {
        return (pos.column, pos.row)
      } else if part.hasPrefix("*") {
        return (nil, CellPosition.row(named: part.dropFirst()))
      }
      let part = part.hasSuffix("*") ? part.dropLast() : part[...]
      return (CellPosition.column(named: part), CellPosition.row(named: part))
    }
    func range(_ first: Int?, _ last: Int?) -> ClosedRange<Int>? {
      guard let first, let last else {
        return nil
      }
      return min(first, last)...max(first, last)
    }
    let (first, last) = (corners[0], corners[corners.count - 1])
    let columns = range(first.column, last.column)
    let rows = range(first.row, last.row)
    // `B2:C` is neither a rectangle nor a number of columns
    guard columns != nil || rows != nil,
          (columns == nil) == (first.column == nil && last.column == nil),
          (rows == nil) == (first.row == nil && last.row == nil),
          rows?.upperBound ?? 0 <= CellPosition.maxRow else {
      return nil
    }
    self.init(StyleArea(columns: columns, rows: rows))
  }

  /// The name that selects the same cells; empty for the whole sheet
  var name: String {
    if self.isSingleCell {
      return self.active.description
    } else if let area = self.area {
      return area.description
    } else if let columns = self.columns {
      return CellPosition.columnName(columns.lowerBound) + ":" +
        CellPosition.columnName(columns.upperBound)
    } else if let rows = self.rows {
      return "\(rows.lowerBound + 1):\(rows.upperBound + 1)"
    }
    return ""
  }

  /// The selected columns; nil if all are selected
  var columns: ClosedRange<Int>? {
    switch self.kind {
      case .cells, .columns:
        return self.grown?.columns ??
          min(self.start.column, self.end.column)...max(self.start.column, self.end.column)
      case .rows, .sheet:
        return nil
    }
  }

  /// The selected rows; nil if all are selected
  var rows: ClosedRange<Int>? {
    switch self.kind {
      case .cells, .rows:
        return self.grown?.rows ??
          min(self.start.row, self.end.row)...max(self.start.row, self.end.row)
      case .columns, .sheet:
        return nil
    }
  }

  /// The selected rectangle; nil for whole columns or rows, which have no end
  var area: CellArea? {
    guard let columns = self.columns, let rows = self.rows else {
      return nil
    }
    return CellArea(columns: columns, rows: rows)
  }

  var styleArea: StyleArea {
    return StyleArea(columns: self.columns, rows: self.rows)
  }

  /// The cell at the top left
  var first: CellPosition {
    return CellPosition(column: self.columns?.lowerBound ?? 0, row: self.rows?.lowerBound ?? 0)
  }

  /// Is a single cell selected, which can be a merged one?
  var isSingleCell: Bool {
    return self.kind == .cells &&
      (self.activeArea.map { $0 == self.area } ?? (self.start == self.end))
  }

  /// Can the selected cells be merged?
  var canMerge: Bool {
    return self.kind == .cells && !self.isSingleCell
  }

  /// The ways in which the selected cells can be merged
  var mergeDirections: [MergeDirection] {
    guard self.canMerge, let area = self.area else {
      return []
    }
    return MergeDirection.allCases.filter { $0.applies(to: area) }
  }

  /// Does a merged cell belong to the selection, so that it can be split?
  func canUnmerge(_ merged: MergedAreas) -> Bool {
    return !merged.starting(in: self.styleArea).isEmpty
  }

  /// Is the same selected, regardless of where the user has started?
  func isEquivalent(to other: GridSelection) -> Bool {
    return self.kind == other.kind && self.active == other.active &&
      self.columns == other.columns && self.rows == other.rows
  }

  func contains(_ pos: CellPosition) -> Bool {
    return (self.columns?.contains(pos.column) ?? true) && (self.rows?.contains(pos.row) ?? true)
  }

  /// Returns the selection for a sheet with merged cells. A rectangle grows until it contains all
  /// merged cells that it touches. Whole columns and rows do not grow; a merged cell belongs to the
  /// ones of its first cell.
  func adjusted(to merged: MergedAreas) -> GridSelection {
    var selection = GridSelection(self.start, self.kind)
    selection.end = self.end
    guard !merged.isEmpty else {
      return selection
    }
    if let area = selection.area {
      let expanded = merged.expanded(area)
      selection.grown = expanded == area ? nil : expanded
    }
    var pos = self.start
    while let area = merged[pos] {
      if selection.contains(area.first) {
        selection.activeArea = area
        pos = area.first
        break
      }
      // It belongs to another column or row, so the next cell is the active one
      if self.kind == .columns {
        pos.row = area.rows.upperBound + 1
      } else if area.columns.upperBound < CellPosition.maxColumn {
        pos.column = area.columns.upperBound + 1
      } else {
        break
      }
    }
    selection.active = pos
    return selection
  }

  /// Returns the selection from its start to `pos`. It is not adjusted to merged cells.
  func extended(to pos: CellPosition) -> GridSelection {
    var selection = GridSelection(self.start, self.kind)
    selection.end = self.end
    if self.columns != nil {
      selection.end.column = pos.column
    }
    if self.rows != nil {
      selection.end.row = pos.row
    }
    return selection
  }

  /// Returns the selection after its end was moved.
  func extended(_ columns: Int, _ rows: Int) -> GridSelection {
    return self.extended(to: GridSelection.moved(self.end, columns, rows))
  }

  /// Returns the selection after its end was moved until other cells are selected. Within a merged
  /// cell, a single step would change nothing.
  func extended(_ columns: Int, _ rows: Int, in merged: MergedAreas) -> GridSelection {
    let old = self.adjusted(to: merged)
    var selection = old
    while true {
      let new = selection.extended(columns, rows).adjusted(to: merged)
      if new.end == selection.end || !new.isEquivalent(to: old) {
        return new
      }
      selection = new
    }
  }

  /// Returns the selection of a single cell next to the active one. Through a merged cell, the user
  /// moves in a straight line: below a wide one, the column is the same as above it.
  func moved(_ columns: Int, _ rows: Int) -> GridSelection {
    var pos = self.kind == .cells ? self.start : self.active
    if let area = self.activeArea {
      if columns != 0 {
        pos.column = columns > 0 ? area.columns.upperBound : area.columns.lowerBound
      }
      if rows != 0 {
        pos.row = rows > 0 ? area.rows.upperBound : area.rows.lowerBound
      }
    }
    return GridSelection(GridSelection.moved(pos, columns, rows))
  }

  private static func moved(_ pos: CellPosition, _ columns: Int, _ rows: Int) -> CellPosition {
    return CellPosition(column: min(max(0, pos.column + columns), CellPosition.maxColumn),
                        row: min(max(0, pos.row + rows), CellPosition.maxRow))
  }

  /// Returns the selection without what is behind the end of the sheet, e.g. after rows were
  /// deleted. It is not adjusted to merged cells.
  func clamped(to layout: SheetLayout) -> GridSelection {
    func clamped(_ pos: CellPosition) -> CellPosition {
      return CellPosition(column: min(pos.column, layout.columnCount - 1),
                          row: min(pos.row, layout.rowCount - 1))
    }
    var selection = GridSelection(clamped(self.start), self.kind)
    selection.end = clamped(self.end)
    return selection
  }
}

nonisolated extension GridSelection {

  /// An item of the menu of column names and row numbers
  nonisolated struct ChangeItem: Hashable {
    let title: String
    let change: CSSheetChange
  }

  /// Returns what is selected after `change` was made: the inserted columns or rows. It is nil if
  /// some are deleted, since the selection then stays where it is.
  func inserted(by change: CSSheetChange) -> GridSelection? {
    guard change.isInsertion, change.isValid else {
      return nil
    }
    // The other coordinate stays, so that the active cell is still a visible one
    var (first, last) = (self.start, self.start)
    if change.affectsRows {
      first.row = change.index
      last.row = change.index + change.count - 1
    } else {
      first.column = change.index
      last.column = min(change.index + change.count - 1, CellPosition.maxColumn)
    }
    return GridSelection(first, change.affectsRows ? .rows : .columns).extended(to: last)
  }

  /// The ways to insert and delete columns or rows if whole ones are selected. As many are inserted
  /// as are selected, and all selected ones are deleted.
  var changes: [ChangeItem] {
    switch self.kind {
      case .columns:
        guard let columns = self.columns else {
          return []
        }
        let (first, count) = (columns.lowerBound, columns.count)
        let names = (CellPosition.columnName(first), CellPosition.columnName(columns.upperBound))
        let new = count == 1 ? "Column" : "\(count) Columns"
        let old = count == 1 ? "Column \(names.0)" : "Columns \(names.0)–\(names.1)"
        return [
          ChangeItem(title: "Insert \(new) Before",
                     change: .insertColumns(at: first, count: count)),
          ChangeItem(title: "Insert \(new) After",
                     change: .insertColumns(at: first + count, count: count)),
          ChangeItem(title: "Delete \(old)", change: .deleteColumns(at: first, count: count))
        ]
      case .rows:
        guard let rows = self.rows else {
          return []
        }
        let (first, count) = (rows.lowerBound, rows.count)
        let new = count == 1 ? "Row" : "\(count) Rows"
        let old = count == 1 ? "Row \(first + 1)" : "Rows \(first + 1)–\(rows.upperBound + 1)"
        return [
          ChangeItem(title: "Insert \(new) Above", change: .insertRows(at: first, count: count)),
          ChangeItem(title: "Insert \(new) Below",
                     change: .insertRows(at: first + count, count: count)),
          ChangeItem(title: "Delete \(old)", change: .deleteRows(at: first, count: count))
        ]
      case .cells, .sheet:
        return []
    }
  }
}
