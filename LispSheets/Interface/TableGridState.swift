//
//  TableGridState.swift
//  LispSheets
//

import LispKitCS
import SwiftUI

///
/// What is selected in the table view, which rows it shows, and what the user is typing. Like
/// `CellInput`, this is an object, so that keys which arrive during an update see the new values.
///
@Observable
final class TableGridState {
  let model: WorkbookModel
  let tableID: TableID
  let sheetID: SheetID

  /// Counts the visible rows from 0, and the columns of the table
  var selection = GridSelection(CellPosition(column: 0, row: 0))

  enum VisibleRows: Hashable {
    case all
    case valid
    case invalid
  }

  /// Which rows the user wants to see
  private(set) var visibleRows = VisibleRows.all

  /// These rows; nil for all. Edited rows stay until the user chooses the rows again, so that they do
  /// not disappear during an edit.
  private(set) var filter: [Int]? = nil

  /// The number of rows of the table for which `filter` was made
  @ObservationIgnored private var filteredCount = 0

  /// Why the last action was not possible
  var message: String? = nil

  /// Has the user tried to change a value that cannot be changed? The reason is then shown before all
  /// other messages.
  private(set) var triesToEdit = false

  /// What the user is typing into the active cell; nil if there is no text field
  private(set) var text: String? = nil

  /// The state of the text field on macOS
  let input = CellInput()

  /// Changes when the grid should get the focus back
  private(set) var focusRequest = 0

  var isEditable: Bool

  /// The widths of columns that have none in the document
  @ObservationIgnored private var automaticWidths: [String: CGFloat] = [:]

  init(model: WorkbookModel, table: TableID, sheet: SheetID, isEditable: Bool) {
    self.model = model
    self.tableID = table
    self.sheetID = sheet
    self.isEditable = isEditable
  }

  // MARK: - Rows and columns

  var table: TableDefinition? {
    return self.model.workbook[sheet: self.sheetID]?.tables.first { $0.id == self.tableID }
  }

  var content: TableContent? {
    return self.model.shownContent(ofTable: self.tableID)
  }

  var editor: any TableRowEditor {
    guard self.isEditable, let table = self.table else {
      return ReadOnlyTable(reason: String(localized: "The workbook cannot be edited now."),
                           isTemporary: true)
    }
    return self.model.rowEditor(of: table, ofSheet: self.sheetID)
  }

  /// The number of visible records
  var recordCount: Int {
    let count = self.content?.rowCount ?? 0
    return self.filter.map { rows in rows.count { $0 < count } } ?? count
  }

  /// Is there a line for a new row at the end?
  var hasNewRow: Bool {
    return self.filter == nil && self.content != nil && self.editor.additionObstacle == nil
  }

  /// The number of visible lines
  var lineCount: Int {
    return self.recordCount + (self.hasNewRow ? 1 : 0)
  }

  /// Returns the row of the table in a visible line.
  func row(at line: Int) -> Int {
    return self.filter.map { $0.indices.contains(line) ? $0[line] : Int.max } ?? line
  }

  func show(_ rows: VisibleRows) {
    guard self.commit() else {
      return
    }
    self.visibleRows = rows
    self.updateFilter()
    self.select(GridSelection(CellPosition(column: self.selection.active.column, row: 0)))
  }

  /// Are there rows that the filter shows? Always true without a filter.
  func hasVisibleRows(_ content: TableContent) -> Bool {
    switch self.visibleRows {
      case .all:
        return true
      case .valid:
        return content.valid.contains(true)
      case .invalid:
        return content.valid.contains(false)
    }
  }

  private func updateFilter() {
    let valid = self.content?.valid ?? []
    self.filteredCount = valid.count
    switch self.visibleRows {
      case .all:
        self.filter = nil
      case .valid:
        self.filter = valid.indices.filter { valid[$0] }
      case .invalid:
        self.filter = valid.indices.filter { !valid[$0] }
    }
  }

  /// Has to be called after the table was loaded, since it can have fewer rows or columns.
  func update() {
    if let content = self.content, self.text == nil, !self.hasVisibleRows(content) {
      // The last of these rows was changed
      let pos = self.selection.active
      let row = self.filter?.indices.contains(pos.row) ?? false ? self.row(at: pos.row) : 0
      self.visibleRows = .all
      self.updateFilter()
      self.selection = GridSelection(CellPosition(column: pos.column, row: row))
    }
    if self.filter != nil, let content = self.content, content.rowCount != self.filteredCount {
      self.updateFilter()
    }
    let selection = self.clamped(self.selection)
    if selection != self.selection {
      self.selection = selection
    }
  }

  private func clamped(_ pos: CellPosition) -> CellPosition {
    return CellPosition(column: min(pos.column, max(0, (self.content?.columns.count ?? 1) - 1)),
                        row: min(pos.row, max(0, self.lineCount - 1)))
  }

  private func clamped(_ selection: GridSelection) -> GridSelection {
    let result = GridSelection(self.clamped(selection.start), selection.kind)
    return result.extended(to: self.clamped(selection.end))
  }

  /// Returns the width of a column that has none in the document. It fits the first rows when the
  /// column is shown for the first time, and then stays the same.
  func automaticWidth(ofColumn index: Int, _ content: TableContent) -> CGFloat {
    let name = content.columns[index].name
    if let width = self.automaticWidths[name] {
      return width
    }
    let width = min(max(TableGrid.fittingWidth(ofColumn: index, content, rowCount: 50), 80), 280)
    if content.rowCount > 0 {
      self.automaticWidths[name] = width
    }
    return width
  }

  // MARK: - Selection

  func select(_ selection: GridSelection) {
    self.selection = self.clamped(selection)
    self.message = nil
    self.triesToEdit = false
  }

  func move(_ columns: Int, _ rows: Int, extends: Bool = false) {
    let old = self.selection
    self.select(extends ? old.extended(columns, rows) : old.moved(columns, rows))
  }

  /// Moves to the next or previous value, also to one of the next row.
  func moveByTab(forward: Bool) {
    guard let count = self.content?.columns.count, count > 0 else {
      return
    }
    let active = self.selection.active
    let index = active.row * count + active.column + (forward ? 1 : -1)
    if 0..<(self.lineCount * count) ~= index {
      self.select(GridSelection(CellPosition(column: index % count, row: index / count)))
    }
  }

  /// The selected lines
  var selectedLines: ClosedRange<Int> {
    return self.selection.rows ?? 0...max(0, self.lineCount - 1)
  }

  private var selectedColumns: ClosedRange<Int> {
    return self.selection.columns ?? 0...max(0, (self.content?.columns.count ?? 1) - 1)
  }

  /// The selected rows of the table without the line for a new one
  var selectedRows: Set<Int> {
    let count = self.recordCount
    return Set(self.selectedLines.lazy.filter { $0 < count }.map { self.row(at: $0) })
  }

  private func position(_ pos: CellPosition) -> TablePosition {
    return TablePosition(row: self.row(at: pos.row), column: pos.column)
  }

  // MARK: - Typing

  /// Opens the text field for the active value. If it cannot be changed, nothing happens, and the
  /// reason is visible in the status bar. `text` replaces the value.
  func edit(_ text: String? = nil) {
    guard let content = self.content, self.selection.active.row < self.lineCount,
          content.columns.indices.contains(self.selection.active.column) else {
      return
    }
    let active = self.selection.active
    let pos = self.position(active)
    let editor = self.editor
    guard editor.obstacle(at: pos) == nil else {
      self.triesToEdit = true
      return
    }
    self.selection = GridSelection(active)
    self.message = nil
    let value = text ?? editor.input(at: pos)
    self.input.reset()
    if text != nil {
      self.input.type(value, into: self.target)
      self.input.isReplacing = true
    } else {
      self.input.moveCursor(to: NSRange(location: value.utf16.count, length: 0))
    }
    self.input.place = .cell
    self.input.isFormulaActive = true
    self.text = value
  }

  /// Why the only selected value cannot be changed, although others of the table can
  var valueObstacle: String? {
    guard self.selection.isSingleCell, self.selection.active.row < self.lineCount else {
      return nil
    }
    return self.editor.obstacle(at: self.position(self.selection.active))
  }

  private var target: CellInput.Target {
    return CellInput.Target(sheet: self.sheetID, position: self.selection.active)
  }

  func type(_ text: String) {
    self.text = text
    self.message = nil
    self.input.type(text, into: self.target)
  }

  /// Puts what the user has typed into the table. If this is not possible, the text field stays open
  /// with a message. Returns false then.
  @discardableResult
  func commit() -> Bool {
    guard let text = self.text else {
      return true
    }
    let pos = self.position(self.selection.active)
    let editor = self.editor
    do {
      let old = pos.row < self.content?.rowCount ?? 0 ? editor.input(at: pos) : ""
      if text != old {
        try editor.set([pos: .typed(text)])
      }
    } catch {
      self.message = error.localizedDescription
      return false
    }
    self.endTyping()
    return true
  }

  /// With `wraps`, the value behind the last one of a row is the first one of the next row.
  func commitAndMove(_ columns: Int, _ rows: Int, wraps: Bool = false) {
    if self.commit() {
      if wraps && columns != 0 {
        self.moveByTab(forward: columns > 0)
      } else {
        self.move(columns, rows)
      }
    }
  }

  func cancel() {
    self.message = nil
    self.endTyping()
  }

  private func endTyping() {
    if self.text != nil {
      self.text = nil
      self.input.reset()
      self.input.isFormulaActive = false
      #if os(macOS)
      // The next key can arrive before the views are updated
      if let grid = self.input.gridView, let window = grid.window {
        window.makeFirstResponder(grid)
      }
      #endif
      self.focusRequest += 1
    }
  }

  // MARK: - Changes

  /// Performs a change, or shows why it is not possible.
  private func attempt(_ action: () throws -> Void) {
    do {
      try action()
      self.message = nil
    } catch {
      self.message = error.localizedDescription
    }
  }

  /// Goes to the line for a new row, which becomes a row when the user types something.
  func addRow() {
    guard self.commit() else {
      return
    }
    guard self.editor.additionObstacle == nil else {
      self.triesToEdit = true
      return
    }
    if self.filter != nil {
      self.show(.all)
    }
    self.select(GridSelection(CellPosition(column: 0, row: self.recordCount)))
    self.edit()
  }

  /// Deletes the rows that the selection touches, for menus
  var rowDeletion: RowDeletion {
    // Not with `selectedRows`, which is slow for the whole table
    let lines = self.selectedLines
    let count = max(0, min(lines.upperBound + 1, self.recordCount) - lines.lowerBound)
    return RowDeletion(count: count, isEnabled: count > 0 && self.editor.obstacle == nil) {
      Task {
        await self.deleteRows()
      }
    }
  }

  func deleteRows() async {
    guard self.commit() else {
      return
    }
    let rows = self.selectedRows
    let line = self.selectedLines.lowerBound
    do {
      try await self.editor.delete(rows)
      self.message = nil
      self.filter = self.filter?.filter { !rows.contains($0) }.map { row in
        row - rows.count { $0 < row }
      }
      self.filteredCount = self.content?.rowCount ?? 0
      self.select(GridSelection(CellPosition(column: self.selection.active.column, row: line),
                                self.selection.kind))
    } catch {
      self.message = error.localizedDescription
    }
  }

  /// The position of a value if it is shown as a checkbox
  func isCheckbox(_ pos: CellPosition) -> Bool {
    guard let content = self.content, content.columns.indices.contains(pos.column),
          pos.row < self.recordCount else {
      return false
    }
    if case .boolean = content.values[pos.column][self.row(at: pos.row)] {
      return true
    }
    return false
  }

  func toggle(_ pos: CellPosition) {
    guard let content = self.content, self.isCheckbox(pos),
          case .boolean(let isOn) = content.values[pos.column][self.row(at: pos.row)] else {
      return
    }
    guard self.editor.obstacle(at: self.position(pos)) == nil else {
      self.triesToEdit = true
      return
    }
    self.attempt {
      try self.editor.set([self.position(pos): .value(CellValue(!isOn))])
    }
  }

  /// Changes the active checkbox with the Space bar. A missing boolean becomes true. Returns false if
  /// the column does not contain booleans.
  func toggleByKey() -> Bool {
    let active = self.selection.active
    if self.isCheckbox(active) {
      self.toggle(active)
      return true
    }
    guard let content = self.content, content.columns.indices.contains(active.column),
          content.columns[active.column].type == .boolean, active.row < self.recordCount,
          case .missing = content.original(row: self.row(at: active.row),
                                           column: active.column),
          self.editor.obstacle(at: self.position(active)) == nil else {
      return false
    }
    self.attempt {
      try self.editor.set([self.position(active): .value(CellValue(true))])
    }
    return true
  }

  // MARK: - Clipboard

  /// What the menus can do with the selected values; nil while the user is typing
  var commands: CellCommands? {
    guard self.text == nil else {
      return nil
    }
    let editor = self.editor
    // A single value can be a formula. If there are more, the editor says what is not possible.
    let isEditable = self.selection.isSingleCell ?
      editor.obstacle(at: self.position(self.selection.active)) == nil : editor.obstacle == nil
    return CellCommands(isEditable: isEditable, hasContent: self.hasSelectedRows,
                        rowDeletion: self.rowDeletion) {
      self.perform($0)
    }
  }

  /// Are there selected rows besides the line for a new one?
  private var hasSelectedRows: Bool {
    return self.selectedLines.lowerBound < self.recordCount &&
      !(self.content?.columns.isEmpty ?? true)
  }

  func perform(_ action: CellAction) {
    switch action {
      case .cut:
        if self.copy() {
          self.clear()
        }
      case .copy:
        _ = self.copy()
      case .paste:
        self.paste()
      case .clear:
        self.clear()
      case .selectAll:
        self.selection = GridSelection(self.selection.active, .sheet)
      default:
        break
    }
  }

  func clear() {
    var inputs: [TablePosition: TableInput] = [:]
    for row in self.selectedRows {
      for column in self.selectedColumns {
        inputs[TablePosition(row: row, column: column)] = .typed("")
      }
    }
    self.attempt {
      try self.editor.set(inputs)
    }
  }

  /// Returns the selected values as cells, so that sheets can also get them.
  func clip() -> CellClip? {
    guard let content = self.content, !self.selectedRows.isEmpty else {
      return nil
    }
    let (columns, rows) = (self.selectedColumns, self.selectedRows.sorted())
    var sheet = WorkbookSheet(name: "Table")
    for (y, row) in rows.enumerated() {
      for (x, column) in columns.enumerated() {
        sheet.setContent(content.original(row: row, column: column).cellContent,
                         at: CellPosition(column: x, row: y))
      }
    }
    return CellClip(sheet, area: StyleArea(columns: 0...(columns.count - 1),
                                           rows: 0...(rows.count - 1)),
                    workbookStyle: CellStyle()) { _ in .none }
  }

  private func copy() -> Bool {
    guard let clip = self.clip() else {
      return false
    }
    do {
      let text = clip.text { pos in
        guard case .value(let value, _) = clip.sheet.cells[pos]?.content else {
          return ""
        }
        return value.text
      }
      try CellClipboard.write(clip, text: text, images: [])
      self.message = nil
      return true
    } catch {
      self.message = error.localizedDescription
      return false
    }
  }

  private func paste() {
    switch CellClipboard.read() {
      case .cells(let clip):
        self.paste(TableGridState.inputs(of: clip))
      case .text(let text):
        self.paste(CellClip.rows(of: text).map { row in
          row.map { field in
            // Text that only looks like an expression stays text, as in the sheet
            let isText = !CellContent.isFormula(field) && CellContent.isExpression(field) &&
              (try? CellContent(input: field)) == nil
            return isText ? .value(CellValue(field)) : .typed(field)
          }
        })
      case .images:
        self.message = String(localized: "Tables cannot contain images.")
      case nil:
        break
    }
  }

  /// The values of copied cells. Formulas have their results.
  static func inputs(of clip: CellClip) -> [[TableInput]] {
    let used = clip.sheet.cells.filter { $0.value.content != nil }.keys
    let columns = clip.area.columns ?? 0...(used.map(\.column).max() ?? 0)
    let rows = clip.area.rows ?? 0...(used.map(\.row).max() ?? 0)
    return rows.map { row in
      columns.map { column in
        let pos = CellPosition(column: column, row: row)
        guard case .value(let value, _) = clip.content(at: pos, .values) else {
          return .typed("")
        }
        return .value(value)
      }
    }
  }

  /// Puts values into the table, starting at the first selected one. Rows behind the end are new. A
  /// single value fills the selection.
  func paste(_ values: [[TableInput]]) {
    guard let content = self.content, let width = values.map(\.count).max(), width > 0 else {
      return
    }
    let (lines, columns) = (self.selectedLines, self.selectedColumns)
    var inputs: [TablePosition: TableInput] = [:]
    if values.count == 1 && width == 1 {
      for line in lines {
        for column in columns {
          inputs[self.position(CellPosition(column: column, row: line))] = values[0][0]
        }
      }
    } else {
      guard columns.lowerBound + width <= content.columns.count else {
        self.message = String(localized: "The table has not enough columns for the copied values.")
        return
      }
      guard self.filter == nil || lines.lowerBound + values.count <= self.recordCount else {
        self.message = String(localized: "Show all rows to add new ones.")
        return
      }
      for (y, row) in values.enumerated() {
        for (x, value) in row.enumerated() {
          let pos = CellPosition(column: columns.lowerBound + x, row: lines.lowerBound + y)
          inputs[self.position(pos)] = value
        }
      }
    }
    self.attempt {
      try self.editor.set(inputs)
      if values.count > 1 || width > 1 {
        let first = CellPosition(column: columns.lowerBound, row: lines.lowerBound)
        let last = CellPosition(column: first.column + width - 1, row: first.row + values.count - 1)
        self.selection = self.clamped(GridSelection(first).extended(to: last))
      }
    }
  }
}

nonisolated extension TableValue {

  /// The content of a cell with this value; nil if it is missing
  var cellContent: CellContent? {
    switch self {
      case .missing, .unsupported:
        return nil
      case .integer(let number):
        return .value(CellValue(number))
      case .boolean(let value):
        return .value(CellValue(value))
      case .double(let number):
        return (try? CellContent(input: String(number))) ?? .value(CellValue(self.text))
      case .date:
        return (try? CellContent(input: self.text.replacing(" ", with: "T"))) ??
          .value(CellValue(self.text))
      case .string, .data, .array, .object:
        return .value(CellValue(self.text))
    }
  }
}
