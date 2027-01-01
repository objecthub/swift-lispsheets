//
//  SheetChange.swift
//  LispSheets
//

import Foundation
import LispKitCS

///
/// Inserting and deleting rows and columns
///
nonisolated extension WorkbookSheet {

  /// Moves the cells, sizes, styles, tables and views of the sheet. The formulas are not changed
  /// here, since finding their references needs the interpreter. A table disappears together
  /// with the row of its column names, and a column of a table with its definition. Cells that
  /// are inserted into a merged one belong to it. If
  /// `source` is not nil, inserted rows or columns look like this one, which is counted before the
  /// change.
  mutating func apply(_ change: CSSheetChange,
                      likeIndex source: Int? = nil,
                      workbookStyle: CellStyle = CellStyle()) {
    if !self.views.isEmpty {
      let name = change.affectsRows ? { _ in "" } : self.namesForDeletion()
      for index in self.views.indices {
        self.views[index].apply(change, columnName: name)
      }
    }
    let old = self
    self.cells = change.moved(self.cells)
    if change.affectsRows {
      self.layout.rowCount = self.layout.count(after: change)
      self.layout.rowHeights = change.moved(self.layout.rowHeights)
      self.layout.hiddenRows = self.layout.hiddenRows.moved(by: change)
      self.layout.frozenRows = change.adjusted(count: self.layout.frozenRows)
      self.styles.rows = change.moved(self.styles.rows)
    } else {
      self.layout.columnCount = self.layout.count(after: change)
      self.layout.columnWidths = change.moved(self.layout.columnWidths)
      self.layout.hiddenColumns = self.layout.hiddenColumns.moved(by: change)
      self.layout.frozenColumns = change.adjusted(count: self.layout.frozenColumns)
      self.styles.columns = change.moved(self.styles.columns)
    }
    self.layout.showSomething()
    if let source, change.isInsertion {
      self.copyLook(ofIndex: source, toInserted: change)
    }
    self.moveMergedAreas(change, workbookStyle: workbookStyle)
    self.tables = self.tables.compactMap { table in
      guard case .region(let area, let hasNames) = table.source else {
        return table
      }
      if hasNames && change.affectsRows && change.adjusted(area.rows.lowerBound) == nil {
        return nil
      }
      guard let moved = CSArea(columns: area.columns, rows: area.rows).adjusted(for: change) else {
        return nil
      }
      let source = TableSource.region(CellArea(columns: moved.columns, rows: moved.rows),
                                      hasNames: hasNames)
      return self.table(table, with: source, from: old) {
        change.affectsRows ? $0 : change.adjusted($0)
      }
    }
  }

  /// Gives inserted rows or columns the format and size of the one at `source`. This includes the
  /// formats of its cells, but neither contents nor merged cells.
  private mutating func copyLook(ofIndex source: Int, toInserted change: CSSheetChange) {
    guard let old = change.adjusted(source) else {
      return
    }
    let inserted = change.index..<(change.index + change.count)
    // Neighbors share an edge, so the border of `source` towards the inserted ones is also at their
    // opposite side. The one at its other side stays there, e.g. a line above a header.
    let (first, last): (CellBorders.Side, CellBorders.Side) =
      change.affectsRows ? (.top, .bottom) : (.left, .right)
    let edge = source < change.index ? last : first
    func copy(_ style: CellStyle) -> CellStyle? {
      var copy = style
      copy.setBorder(style.borders?[edge], edge.opposite)
      return copy.isEmpty ? nil : copy
    }
    if change.affectsRows {
      let style = self.styles.rows[old].flatMap(copy)
      for row in inserted {
        self.styles.rows[row] = style
        self.layout.rowHeights[row] = self.layout.rowHeights[old]
      }
    } else {
      let style = self.styles.columns[old].flatMap(copy)
      for column in inserted {
        self.styles.columns[column] = style
        self.layout.columnWidths[column] = self.layout.columnWidths[old]
      }
    }
    for (pos, cell) in self.cells where (change.affectsRows ? pos.row : pos.column) == old {
      guard let style = cell.style.flatMap(copy) else {
        continue
      }
      for index in inserted {
        let new = change.affectsRows ? CellPosition(column: pos.column, row: index) :
          CellPosition(column: index, row: pos.row)
        self.cells[new] = Cell(style: style)
      }
    }
  }

  private mutating func moveMergedAreas(_ change: CSSheetChange, workbookStyle: CellStyle) {
    let old = self.layout.mergedAreas.areas
    self.layout.mergedAreas = MergedAreas()
    for area in old {
      guard let moved = CSArea(columns: area.columns, rows: area.rows).adjusted(for: change) else {
        continue
      }
      let new = CellArea(columns: moved.columns, rows: moved.rows)
      // It can have only one cell now
      if self.layout.mergedAreas.insert(new) &&
          (new.columns.count > area.columns.count || new.rows.count > area.rows.count) {
        let indices = change.affectsRows ? new.rows : new.columns
        self.setLook(ofInserted: (change.index..<(change.index + change.count))
                       .clamped(to: indices.lowerBound..<(indices.upperBound + 1)),
                     affectsRows: change.affectsRows, inMerged: new, workbookStyle: workbookStyle)
      }
    }
  }
}

nonisolated extension Workbook {

  /// Inserts or deletes rows or columns of a sheet. `sources` are the new sources of the formulas
  /// of all sheets that refer to moved cells. Inserted ones look like the one at `source`.
  mutating func apply(_ change: CSSheetChange,
                      likeIndex source: Int? = nil,
                      toSheet id: SheetID,
                      sources: [SheetID: [CellPosition: String]]) {
    for index in self.sheets.indices {
      if self.sheets[index].id == id {
        self.sheets[index].apply(change, likeIndex: source,
                                 workbookStyle: self.settings.style)
      }
      for (pos, source) in sources[self.sheets[index].id] ?? [:] {
        if case .formula(_, let syntax) = self.sheets[index].cells[pos]?.content {
          self.sheets[index].cells[pos]?.content = .formula(source, syntax: syntax)
        }
      }
    }
  }
}

nonisolated extension CSSheetChange {

  /// Can the change be applied to a sheet? This also depends on its size (see
  /// `SheetLayout.permits`).
  var isValid: Bool {
    return self.index >= 0 && self.count >= 1 &&
      (self.affectsRows || self.index <= CellPosition.maxColumn)
  }

  /// What the change is called in the menu for undo
  var actionName: String {
    return (self.isInsertion ? "Insert " : "Delete ") +
      (self.affectsRows ? "Row" : "Column") + (self.count == 1 ? "" : "s")
  }

  /// Returns the new position of a cell, or nil if the cell is deleted.
  func adjusted(_ pos: CellPosition) -> CellPosition? {
    return self.adjusted(column: pos.column, row: pos.row).map {
      CellPosition(column: $0.column, row: $0.row)
    }
  }

  /// Moves values that belong to cells.
  func moved<T>(_ values: [CellPosition: T]) -> [CellPosition: T] {
    var moved: [CellPosition: T] = [:]
    for (pos, value) in values {
      if let new = self.adjusted(pos) {
        moved[new] = value
      }
    }
    return moved
  }

  /// Moves values that belong to the changed rows or columns.
  func moved<T>(_ values: [Int: T]) -> [Int: T] {
    var moved: [Int: T] = [:]
    for (index, value) in values {
      if let new = self.adjusted(index) {
        moved[new] = value
      }
    }
    return moved
  }

  /// Returns the new number of the first `count` rows or columns, e.g. of the frozen ones.
  func adjusted(count: Int) -> Int {
    if self.isInsertion {
      return self.index < count ? count + self.count : count
    }
    return count - max(0, min(count, self.index + self.count) - self.index)
  }
}
