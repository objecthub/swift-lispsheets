//
//  GridSelection.swift
//  LispSheets
//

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

  /// The cell where the selection starts. The formula bar shows it, and typing changes it.
  let active: CellPosition

  /// The cell in the opposite corner; for whole columns, it is in the row of the active cell, and
  /// for whole rows in its column
  private(set) var end: CellPosition

  /// Selects `active`, or the columns, the rows or the sheet to which it belongs.
  init(_ active: CellPosition, _ kind: Kind = .cells) {
    self.kind = kind
    self.active = active
    self.end = active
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

  /// The selected columns; nil if all are selected
  var columns: ClosedRange<Int>? {
    switch self.kind {
      case .cells, .columns:
        return min(self.active.column, self.end.column)...max(self.active.column, self.end.column)
      case .rows, .sheet:
        return nil
    }
  }

  /// The selected rows; nil if all are selected
  var rows: ClosedRange<Int>? {
    switch self.kind {
      case .cells, .rows:
        return min(self.active.row, self.end.row)...max(self.active.row, self.end.row)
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

  /// The last column and row that the grid needs for showing both ends
  var last: CellPosition {
    return CellPosition(column: max(self.active.column, self.end.column),
                        row: max(self.active.row, self.end.row))
  }

  var isSingleCell: Bool {
    return self.kind == .cells && self.active == self.end
  }

  func contains(_ pos: CellPosition) -> Bool {
    return (self.columns?.contains(pos.column) ?? true) && (self.rows?.contains(pos.row) ?? true)
  }

  /// Returns the selection from the active cell to `pos`.
  func extended(to pos: CellPosition) -> GridSelection {
    var selection = self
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

  /// Returns the selection of a single cell next to the active one.
  func moved(_ columns: Int, _ rows: Int) -> GridSelection {
    return GridSelection(GridSelection.moved(self.active, columns, rows))
  }

  private static func moved(_ pos: CellPosition, _ columns: Int, _ rows: Int) -> CellPosition {
    return CellPosition(column: min(max(0, pos.column + columns), CellPosition.maxColumn),
                        row: max(0, pos.row + rows))
  }
}
