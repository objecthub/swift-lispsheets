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

  /// The last row that the user can jump to
  static let maxRow = 1 << 20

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
          rows?.upperBound ?? 0 < GridSelection.maxRow else {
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

  /// The cell at the top left
  var first: CellPosition {
    return CellPosition(column: self.columns?.lowerBound ?? 0, row: self.rows?.lowerBound ?? 0)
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
