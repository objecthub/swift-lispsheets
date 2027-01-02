//
//  TableRowEditor.swift
//  LispSheets
//

import Foundation

///
/// A place in the rows of a table. Behind the last row, there is place for new ones.
///
nonisolated struct TablePosition: Hashable, Sendable {
  var row: Int
  /// The position of the column in the table
  var column: Int
}

///
/// What the user puts into a table
///
nonisolated enum TableInput: Hashable, Sendable {
  /// What the user has typed; empty if nothing remains
  case typed(String)
  /// A copied value
  case value(CellValue)
}

///
/// Changes the rows of a table in the place where they come from. The table view does not need to
/// know where that is. What cannot be changed has a reason that the user sees.
///
@MainActor
protocol TableRowEditor {

  /// Why no row can be changed; nil if this is possible
  var obstacle: String? { get }

  /// Why no row can be added at the end
  var additionObstacle: String? { get }

  /// Can no row ever be changed here, so that the user has to go elsewhere?
  var isReadOnly: Bool { get }

  /// Why a single value cannot be changed
  func obstacle(at pos: TablePosition) -> String?

  /// The text for changing a value
  func input(at pos: TablePosition) -> String

  /// Changes values, and adds rows if there are positions behind the last row, as one undo step.
  /// New rows without values are left out. If one of the values cannot be changed, all stay as they
  /// are.
  func set(_ inputs: [TablePosition: TableInput]) throws

  func delete(_ rows: Set<Int>) async throws
}

extension TableRowEditor {
  var isReadOnly: Bool {
    return false
  }
}

nonisolated struct TableEditingError: LocalizedError, Hashable {
  let message: String

  init(_ message: String) {
    self.message = message
  }

  var errorDescription: String? {
    return self.message
  }
}

///
/// A table that can only be changed elsewhere
///
struct ReadOnlyTable: TableRowEditor {
  let reason: String
  /// Could the rows be changed at another time?
  var isTemporary = false

  var isReadOnly: Bool {
    return !self.isTemporary
  }

  var obstacle: String? {
    return self.reason
  }

  var additionObstacle: String? {
    return self.reason
  }

  func obstacle(at pos: TablePosition) -> String? {
    return self.reason
  }

  func input(at pos: TablePosition) -> String {
    return ""
  }

  func set(_ inputs: [TablePosition: TableInput]) throws {
    throw TableEditingError(self.reason)
  }

  func delete(_ rows: Set<Int>) async throws {
    throw TableEditingError(self.reason)
  }
}

///
/// A table in cells of its sheet. Every change is an edit of cells, so formulas, change handlers, the
/// size of the table and undo work in the same way as in the sheet.
///
struct RegionTable: TableRowEditor {
  let model: WorkbookModel
  let sheet: WorkbookSheet
  let table: TableDefinition
  let area: CellArea
  let content: TableContent

  /// The table that the user sees can be older than the document
  private var isCurrent: Bool {
    return self.content.origins == self.table.source.origins
  }

  private var firstRow: Int {
    return self.table.source.firstDataRow ?? 0
  }

  private func position(_ pos: TablePosition) -> CellPosition? {
    guard self.content.sourceColumns.indices.contains(pos.column),
          let column = self.content.sourceColumns[pos.column] else {
      return nil
    }
    return CellPosition(column: self.area.columns.lowerBound + column, row: self.firstRow + pos.row)
  }

  /// Has the user chosen that a column contains text? Then, this is also what the user types.
  private func isText(_ column: Int) -> Bool {
    let name = self.content.columns[column].name
    return self.table.columns.first { $0.name == name }?.type == .string
  }

  var obstacle: String? {
    return self.isCurrent ? nil : WorkbookModel.ModelError.tableNotLoaded(self.table.name)
      .localizedDescription
  }

  var additionObstacle: String? {
    return self.obstacle ?? self.obstacle(addingRows: 1)
  }

  /// A new row is the first empty one of the area, or the one below it.
  private func obstacle(addingRows count: Int) -> String? {
    let first = self.firstRow + self.content.rowCount
    let rows = first...(first + count - 1)
    guard rows.upperBound <= CellPosition.maxRow else {
      return String(localized: "The sheet has no more rows.")
    }
    for row in rows {
      for column in self.area.columns {
        let pos = CellPosition(column: column, row: row)
        if self.sheet.cells[pos]?.content != nil {
          return String(localized: """
            The cell \(pos.description) below the table is not empty. Move it away to make room for \
            new rows.
            """)
        }
      }
    }
    let new = CellArea(columns: self.area.columns, rows: rows)
    if let other = self.sheet.table(overlapping: new, except: self.table.id) {
      return String(localized: "There is no room for new rows above the table “\(other.name)”.")
    }
    if let merged = self.sheet.layout.mergedAreas.touching(StyleArea(new)).areas.first {
      return String(localized: "The merged cell \(merged.description) below the table is in the way.")
    }
    return nil
  }

  func obstacle(at pos: TablePosition) -> String? {
    if let obstacle = self.obstacle {
      return obstacle
    }
    guard let cell = self.position(pos) else {
      return String(localized: "The table has no such column.")
    }
    if pos.row >= self.content.rowCount {
      return self.obstacle(addingRows: pos.row - self.content.rowCount + 1)
    }
    switch self.sheet.cells[cell]?.content {
      case .formula:
        return String(localized: """
          The cell \(cell.description) contains a formula. It can only be changed in the sheet.
          """)
      case .unavailable:
        return CellContent.unavailableMessage
      case .value, nil:
        return self.sheet.layout.mergedAreas.isCovered(cell) ?
          String(localized: "The cell \(cell.description) is covered by a merged cell.") : nil
    }
  }

  func input(at pos: TablePosition) -> String {
    guard self.isCurrent, let cell = self.position(pos) else {
      return ""
    }
    if self.isText(pos.column), case .value(let value, _) = self.sheet.cells[cell]?.content,
       let text = value.string {
      return text
    }
    return self.model.input(at: cell, sheet: self.sheet.id) ?? ""
  }

  /// Returns the content of a cell for an input. Only a column with the type Text that the user has
  /// chosen keeps everything as text. Otherwise, e.g. `42` is a number, so that it can change the
  /// automatic type of the column.
  private func cellContent(_ input: TableInput, column: Int) throws -> CellContent? {
    let isText = self.isText(column)
    switch input {
      case .typed(let text) where text.isEmpty:
        return nil
      case .typed(let text) where isText:
        return .value(CellValue(text))
      case .typed(let text):
        guard !CellContent.isFormula(text) else {
          throw TableEditingError(String(localized: "Formulas can only be typed into the sheet."))
        }
        return try CellContent(input: text)
      case .value(let value):
        return .value(isText && value.string == nil ? CellValue(value.displayText()) : value)
    }
  }

  func set(_ inputs: [TablePosition: TableInput]) throws {
    if let obstacle = self.obstacle {
      throw TableEditingError(obstacle)
    }
    let count = self.content.rowCount
    // New rows follow without gaps, since an empty row would end the table
    let new = Set(inputs.filter { $0.key.row >= count && $0.value != .typed("") }.map(\.key.row))
      .sorted()
    if !new.isEmpty, let obstacle = self.obstacle(addingRows: new.count) {
      throw TableEditingError(obstacle)
    }
    let newRows = Dictionary(uniqueKeysWithValues: new.enumerated().map { ($1, count + $0) })
    var contents: [CellPosition: CellContent?] = [:]
    var values: [(pos: TablePosition, value: TableValue)] = []
    for (pos, input) in inputs {
      var target = pos
      if pos.row >= count {
        guard let row = newRows[pos.row] else {
          continue
        }
        target.row = row
      } else if let obstacle = self.obstacle(at: pos) {
        throw TableEditingError(obstacle)
      }
      guard let cell = self.position(target) else {
        throw TableEditingError(String(localized: "The table has no such column."))
      }
      let content = try self.cellContent(input, column: target.column)
      contents.updateValue(content, forKey: cell)
      if case .value(let value, _) = content {
        values.append((target, value.withExpr { expr, _ in TableValue(expr) }))
      } else {
        values.append((target, .missing))
      }
    }
    guard !contents.isEmpty else {
      return
    }
    try self.model.setContents(contents, sheet: self.sheet.id, new.isEmpty ? "Edit Table" :
                                 new.count == 1 ? "Add Row" : "Add Rows")
    let area = self.model.workbook[sheet: self.sheet.id]?.tables
      .first { $0.id == self.table.id }?.source.area
    self.model.showEdit(ofTable: self.table.id, self.content.origins) { content in
      for (pos, value) in values {
        content.set(value, row: pos.row, column: pos.column)
      }
      if let area {
        content.setArea(area)
      }
    }
  }

  func delete(_ rows: Set<Int>) async throws {
    if let obstacle = self.obstacle {
      throw TableEditingError(obstacle)
    }
    let existing = rows.filter { $0 < self.content.rowCount }
    try await self.model.deleteRows(Set(existing.map { self.firstRow + $0 }), ofTable: self.table.id,
                                    self.content.origins, sheet: self.sheet.id)
  }
}

extension WorkbookModel {

  /// Returns what changes the rows of a table.
  func rowEditor(of table: TableDefinition, ofSheet id: SheetID) -> any TableRowEditor {
    switch table.source {
      case .region(let area, _):
        guard let sheet = self.workbook[sheet: id],
              let content = self.tableState(table.id).content else {
          return ReadOnlyTable(reason: String(localized: "The table is not loaded."),
                               isTemporary: true)
        }
        return RegionTable(model: self, sheet: sheet, table: table, area: area, content: content)
      case .csv(let asset, _, _), .json(let asset):
        guard let content = self.shownContent(ofTable: table.id) else {
          return ReadOnlyTable(reason: String(localized: "The table is not loaded."),
                               isTemporary: true)
        }
        return FileTable(model: self, sheet: id, table: table, asset: asset, content: content,
                         modified: self.modifiedTables[table.id])
      case .yaml:
        return ReadOnlyTable(reason: String(localized: """
          Tables from YAML files cannot be edited, since the file could lose its comments and its \
          layout.
          """))
      case .sqliteTable:
        return ReadOnlyTable(reason: String(localized: """
          Tables of databases cannot be edited in this version.
          """))
      case .sqliteQuery:
        return ReadOnlyTable(reason: String(localized: "Results of a query cannot be edited."))
      case .program:
        return ReadOnlyTable(reason: String(localized: "Results of a program cannot be edited."))
      case .other:
        return ReadOnlyTable(reason: String(localized: """
          The source of this table needs a newer version of LispSheets.
          """))
    }
  }
}
