//
//  TableMarks.swift
//  LispSheets
//

import SwiftUI

///
/// What the user can do with the table to which the active cell belongs
///
enum TableCommand {
  /// Selects the table and shows its definition
  case show
  /// Shows the rows of the table
  case open
  /// Chooses the type of a column
  case setType(ColumnType, column: String)
  /// Checks the table invariant
  case check
  /// Gives the table other cells
  case resize(CellArea)
  /// Removes the table. Its cells stay.
  case remove
}

///
/// Where the tables of a sheet are in a part of the grid: a thin line around each, an orange
/// background for values that do not fit the type of their column, and marks at the left for rows
/// that are not valid. The line is orange if a table violates its invariant as a whole. It is above
/// the cells, but below the selection.
///
struct TableMarks: View {
  let model: WorkbookModel
  let tables: [TableDefinition]
  /// The table to which the active cell belongs
  let active: TableID?
  let geometry: GridGeometry
  /// What the part of the grid shows, in coordinates of the sheet
  let area: CGRect
  let rows: ClosedRange<Int>

  @Environment(\.colorScheme) private var colorScheme

  /// The color of lines and tags, which should not draw attention
  static func color(_ scheme: ColorScheme) -> Color {
    return scheme == .dark ? Color(red: 0.435, green: 0.710, blue: 0.694) :
      Color(red: 0.294, green: 0.561, blue: 0.549)
  }

  static func background(_ scheme: ColorScheme) -> Color {
    return scheme == .dark ? Color(red: 0.133, green: 0.227, blue: 0.224) :
      Color(red: 0.890, green: 0.941, blue: 0.937)
  }

  /// The width of the mark of a row that is not valid
  private static let markWidth: CGFloat = 3

  var body: some View {
    if !self.area.isEmpty {
      ForEach(self.tables) { table in
        if let cells = table.source.area {
          let frame = self.geometry.frame(of: StyleArea(cells))
          // The line is not cut off where the part ends
          if !frame.isEmpty, frame.intersects(self.area.insetBy(dx: -2, dy: -2)) {
            self.marks(of: table, cells, frame)
          }
        }
      }
    }
  }

  private func marks(of table: TableDefinition, _ cells: CellArea, _ frame: CGRect) -> some View {
    let state = self.model.tableState(table.id)
    let content = state.content
    let isActive = table.id == self.active
    let color = state.isViolatedAsWhole ? Color.orange : TableMarks.color(self.colorScheme)
    return Canvas { context, _ in
      context.translateBy(x: -self.area.minX, y: -self.area.minY)
      let first = table.source.firstDataRow
      if let content, let first {
        self.drawMisfits(of: content, cells, firstRow: first, &context)
      }
      let width: CGFloat = isActive ? 1.5 : 1
      let line = frame.insetBy(dx: width / 2, dy: width / 2)
      // A very long line would take time to draw
      let visible = line.intersection(self.area.insetBy(dx: -8, dy: -8))
      context.stroke(Path(visible), with: .color(color.opacity(isActive ? 1 : 0.7)),
                     lineWidth: width)
      // The line must not cover them
      if let content, let first {
        self.drawInvalidRows(of: content, cells, firstRow: first, frame, &context)
      }
    }
    .frame(width: self.area.width, height: self.area.height)
    .offset(x: self.area.minX, y: self.area.minY)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  /// The visible rows with records
  private func visibleRows(of content: TableContent,
                           _ cells: CellArea,
                           firstRow: Int) -> ClosedRange<Int>? {
    let last = min(cells.rows.upperBound, firstRow + content.rowCount - 1, self.rows.upperBound)
    let first = max(firstRow, self.rows.lowerBound)
    return first <= last ? first...last : nil
  }

  private func drawMisfits(of content: TableContent,
                           _ cells: CellArea,
                           firstRow: Int,
                           _ context: inout GraphicsContext) {
    guard let visible = self.visibleRows(of: content, cells, firstRow: firstRow) else {
      return
    }
    for (position, rows) in content.misfits {
      guard let index = content.sourceColumns[position],
            cells.columns.count > index else {
        continue
      }
      let column = cells.columns.lowerBound + index
      for row in visible where rows.contains(row - firstRow) {
        context.fill(Path(self.geometry.frame(of: CellPosition(column: column, row: row))),
                     with: .color(.orange.opacity(0.22)))
      }
    }
  }

  private func drawInvalidRows(of content: TableContent,
                               _ cells: CellArea,
                               firstRow: Int,
                               _ frame: CGRect,
                               _ context: inout GraphicsContext) {
    guard let visible = self.visibleRows(of: content, cells, firstRow: firstRow) else {
      return
    }
    for row in visible where !content.valid[row - firstRow] {
      let cell = self.geometry.frame(of: CellPosition(column: cells.columns.lowerBound, row: row))
      context.fill(Path(CGRect(x: frame.minX, y: cell.minY, width: TableMarks.markWidth,
                               height: cell.height)), with: .color(.orange))
    }
  }
}

///
/// The name of a table above its cells. A click selects the table and shows its definition.
///
struct TableTag: View {
  let name: String
  let show: () -> Void

  @Environment(\.colorScheme) private var colorScheme

  static let height: CGFloat = 18
  private static let maxWidth: CGFloat = 200

  var body: some View {
    Button(action: self.show) {
      Label {
        Text(verbatim: self.name)
          .lineLimit(1)
      } icon: {
        Image(systemName: "tablecells")
      }
      .font(.caption)
      .foregroundStyle(TableMarks.color(self.colorScheme))
      .padding(.horizontal, 6)
      .frame(height: TableTag.height)
      .background(TableMarks.background(self.colorScheme),
                  in: UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .frame(maxWidth: TableTag.maxWidth, alignment: .leading)
    .fixedSize()
    .help("Select the table and show its definition")
    .accessibilityLabel("Table \(self.name)")
  }
}

///
/// The corner of a table, which the user can drag
///
struct TableHandle: View {
  @Environment(\.colorScheme) private var colorScheme

  private static let size: CGFloat = 8

  var body: some View {
    Path { path in
      path.move(to: CGPoint(x: TableHandle.size, y: 0))
      path.addLine(to: CGPoint(x: TableHandle.size, y: TableHandle.size))
      path.addLine(to: CGPoint(x: 0, y: TableHandle.size))
      path.closeSubpath()
    }
    .fill(TableMarks.color(self.colorScheme))
    .frame(width: TableHandle.size, height: TableHandle.size)
    // Inside of the corner
    .offset(x: -TableHandle.size / 2, y: -TableHandle.size / 2)
  }
}

///
/// The items for tables in the menu of cells
///
struct TableMenu: View {

  /// The table to which the cells belong
  struct Table {
    let id: TableID
    let name: String
    /// The column of the active cell if its type can be changed
    let column: TableColumn?
    /// Is its table invariant only checked on request?
    let isCheckedOnRequest: Bool
    let canCheck: Bool
  }

  /// Nil if the selected cells can become a table
  let table: Table?
  let isEditable: Bool
  let perform: (CellAction) -> Void

  var body: some View {
    if let table = self.table {
      Divider()
      Menu("Table “\(table.name)”") {
        Button("Select Table") {
          self.perform(.table(table.id, .show))
        }
        Button("Open Table") {
          self.perform(.table(table.id, .open))
        }
        if table.isCheckedOnRequest {
          Button("Check Table Invariant") {
            self.perform(.table(table.id, .check))
          }
          .disabled(!table.canCheck)
        }
        if self.isEditable {
          if let column = table.column {
            Picker("Type of “\(column.name)”", selection: Binding { column.type } set: { type in
              self.perform(.table(table.id, .setType(type, column: column.name)))
            }) {
              ColumnTypeItems(type: column.type)
            }
            .pickerStyle(.menu)
          }
          Divider()
          Button("Remove Table", role: .destructive) {
            self.perform(.table(table.id, .remove))
          }
        }
      }
    } else if self.isEditable {
      Divider()
      Button("New Table from Selection…", systemImage: "tablecells") {
        self.perform(.newTable)
      }
    }
  }
}

extension TableDefinition {

  /// Returns what is known about the column of a cell. Its type is automatic unless the user has
  /// chosen one.
  func column(at pos: CellPosition, _ content: TableContent?) -> TableColumn? {
    guard let area = self.source.area, area.contains(pos), let content else {
      return nil
    }
    let index = pos.column - area.columns.lowerBound
    guard let position = content.sourceColumns.firstIndex(of: index) else {
      return nil
    }
    let name = content.columns[position].name
    return self.columns.first { $0.name == name } ?? TableColumn(name, .automatic)
  }
}
