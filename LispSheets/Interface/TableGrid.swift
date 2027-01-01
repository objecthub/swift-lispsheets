//
//  TableGrid.swift
//  LispSheets
//

import LispKitCS
import SwiftUI

///
/// A table: what has to be said about it, its rows, and the buttons that change them
///
struct TableContentView: View {

  /// The space beside the texts above and below the rows
  #if os(macOS)
  static let margin: CGFloat = 12
  #else
  static let margin: CGFloat = 16
  #endif

  let model: WorkbookModel
  let table: TableDefinition
  let sheet: SheetID
  let sheetName: String
  let isEditable: Bool
  @FocusState.Binding var focus: WorkbookView.Field?
  /// Gives the rows the focus
  let requestFocus: () -> Void

  @State private var grid: TableGridState

  init(model: WorkbookModel,
       table: TableDefinition,
       sheet: SheetID,
       sheetName: String,
       isEditable: Bool,
       focus: FocusState<WorkbookView.Field?>.Binding,
       requestFocus: @escaping () -> Void) {
    self.model = model
    self.table = table
    self.sheet = sheet
    self.sheetName = sheetName
    self.isEditable = isEditable
    self._focus = focus
    self.requestFocus = requestFocus
    self._grid = State(initialValue: TableGridState(model: model, table: table.id, sheet: sheet,
                                                    isEditable: isEditable))
  }

  var body: some View {
    let state = self.model.tableState(self.table.id)
    VStack(alignment: .leading, spacing: 0) {
      // Without notes, the rows start at the top
      Group(subviews: self.notes(state)) { notes in
        if !notes.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(notes) { note in
              note
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, TableContentView.margin)
          .padding(.vertical, 8)
          Divider()
        }
      }
      if let content = state.content {
        TableGrid(state: self.grid, content: content, table: self.table, focus: self.$focus,
                  requestFocus: self.requestFocus)
      } else {
        Spacer(minLength: 0)
      }
      Divider()
      TableFooter(state: self.grid, content: state.content, name: self.table.name,
                  reference: self.table.reference(inSheet: self.sheetName))
        .padding(.horizontal, TableContentView.margin)
        .padding(.vertical, 8)
    }
    .onChange(of: self.isEditable) { _, isEditable in
      self.grid.isEditable = isEditable
    }
    .onChange(of: state.content?.rowCount) {
      self.grid.update()
    }
    .onChange(of: state.content?.columns.count) {
      self.grid.update()
    }
    .onDisappear {
      self.grid.commit()
    }
  }

  /// What has to be said about the table
  @ViewBuilder
  private func notes(_ state: TableState) -> some View {
    if let error = state.error {
      self.message(error)
    } else if let error = state.invariantError {
      self.message(String(localized: "The row invariant has failed: \(error)"))
    }
    if let error = state.tableInvariantError {
      self.message(String(localized: "The table invariant has failed: \(error)"))
    } else if state.isViolatedAsWhole {
      Label("The table violates its table invariant",
            systemImage: "exclamationmark.triangle.fill")
        .font(.callout)
        .foregroundStyle(.orange)
    }
    if state.isUnchecked {
      self.note("Invariants are checked when you trust the workbook.")
    }
    if self.table.requestedTableInvariant != nil {
      TableCheckStatus(model: self.model, table: self.table)
        .font(.callout)
    }
    if state.isOutdated {
      HStack {
        self.note("The source has changed.")
        Button("Refresh") {
          Task {
            try? await self.model.refreshTables(self.table.id)
          }
        }
      }
    }
    if state.isPending && state.content == nil {
      self.pendingNote
    }
  }

  @ViewBuilder
  private var pendingNote: some View {
    if !self.model.isTrusted {
      self.note("The table is loaded when you trust the workbook.")
    } else if self.model.activity == .idle {
      self.note("The table is not loaded.")
    } else {
      ProgressView()
        .controlSize(.small)
    }
  }

  private func message(_ text: String) -> some View {
    Text(verbatim: text)
      .font(.callout)
      .foregroundStyle(.red)
      .textSelection(.enabled)
  }

  private func note(_ text: LocalizedStringKey) -> some View {
    Label(text, systemImage: "info.circle")
      .font(.caption)
      .foregroundStyle(.secondary)
  }
}

///
/// The line below the rows with the name of the table, the buttons that change the rows, and why
/// something is not possible
///
private struct TableFooter: View {
  let state: TableGridState
  /// Nil if the table could not be loaded
  let content: TableContent?
  let name: String
  let reference: String

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let content = self.content {
        self.reason
        self.line {
          self.items(content)
        }
      } else {
        self.line {}
      }
    }
    .font(.callout)
  }

  private func line(@ViewBuilder _ items: () -> some View) -> some View {
    HStack(spacing: 12) {
      // On iOS, the name is above the rows
      #if os(macOS)
      Label {
        Text(verbatim: self.name)
          .fontWeight(.semibold)
          .truncationMode(.middle)
          .textSelection(.enabled)
      } icon: {
        Image(systemName: "tablecells")
          .foregroundStyle(.secondary)
      }
      .labelStyle(.titleAndIcon)
      .layoutPriority(1)
      .accessibilityLabel("Table \(self.name)")
      #endif
      items()
      // Only visible if there is enough space
      ViewThatFits(in: .horizontal) {
        Text(verbatim: self.reference)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
        Color.clear
          .frame(width: 0, height: 0)
      }
      .frame(maxWidth: .infinity, alignment: .trailing)
      .layoutPriority(-1)
    }
    .labelStyle(.iconOnly)
    .lineLimit(1)
  }

  /// A problem with the last edit, or why the rows cannot be changed
  @ViewBuilder
  private var reason: some View {
    let editor = self.state.editor
    let obstacle = editor.obstacle
    Group {
      if let message = self.state.message {
        Label {
          Text(verbatim: message)
        } icon: {
          Image(systemName: "exclamationmark.circle")
        }
        .foregroundStyle(.red)
      } else if let reason = obstacle ?? editor.additionObstacle {
        HStack(spacing: 8) {
          Label {
            Text(verbatim: reason)
          } icon: {
            Image(systemName: obstacle == nil ? "info.circle" : "lock")
          }
          .foregroundStyle(.secondary)
          if let asset = editor.lockedAsset {
            Button("Unlock") {
              self.state.unlock(asset)
            }
            .controlSize(.small)
          }
        }
      }
    }
  }

  @ViewBuilder
  private func items(_ content: TableContent) -> some View {
    let editor = self.state.editor
    let obstacle = editor.obstacle
    let addition = editor.additionObstacle
    let invalidCount = content.invalidRows.count
    if obstacle == nil {
      Button {
        self.state.addRow()
      } label: {
        self.symbol("plus", "Add Row")
      }
      .disabled(addition != nil)
      .help(addition ?? "")
      Button {
        Task {
          await self.state.deleteRows()
        }
      } label: {
        self.symbol("minus", "Delete Row")
      }
      .disabled(self.state.selectedRows.isEmpty)
    }
    #if os(iOS)
    self.editMenu
    #endif
    Text(content.rowCount == 1 ? "1 row" : "\(content.rowCount) rows")
      .foregroundStyle(.secondary)
    if invalidCount > 0 || self.state.filter != nil {
      Text("\(invalidCount) not valid")
        .foregroundStyle(.orange)
      Button {
        self.state.showInvalidRows(self.state.filter == nil)
      } label: {
        // On macOS, a button ignores the line limit of its container
        Text(self.state.filter == nil ? "Show Only These" : "Show All")
          .lineLimit(1)
      }
      .buttonStyle(.borderless)
    }
  }

  /// The symbols of both buttons have the same size.
  private func symbol(_ name: String, _ title: LocalizedStringKey) -> some View {
    Label(title, systemImage: name)
      .frame(width: 14, height: 14)
  }

  #if os(iOS)
  private var editMenu: some View {
    Menu("Edit", systemImage: "ellipsis.circle") {
      TableEditItems(state: self.state)
    }
  }
  #endif
}

///
/// What the user can do with the selected values
///
private struct TableEditItems: View {
  let state: TableGridState

  var body: some View {
    self.button("Cut", .cut)
    self.button("Copy", .copy)
    self.button("Paste", .paste(.all))
    self.button("Delete Values", .clear)
    Divider()
    Button(self.state.selectedRows.count > 1 ? "Delete Rows" : "Delete Row") {
      Task {
        await self.state.deleteRows()
      }
    }
    .disabled(self.state.editor.obstacle != nil || self.state.selectedRows.isEmpty)
  }

  private func button(_ title: LocalizedStringKey, _ action: CellAction) -> some View {
    Button(title) {
      self.state.perform(action)
    }
    .disabled(!(self.state.commands?.allows(action) ?? false))
  }
}

///
/// The rows of a table. The names of the columns and the numbers of the rows stay visible while the
/// values scroll. Only the visible values have views, so the size of the table does not matter.
///
struct TableGrid: View {

  #if os(macOS)
  static let rowHeight: CGFloat = 24
  #else
  static let rowHeight: CGFloat = 32
  #endif
  static let headerHeight: CGFloat = 38
  static let defaultWidth: CGFloat = 120
  private static let minWidth: CGFloat = 32
  private static let maxWidth: CGFloat = 600

  let state: TableGridState
  let content: TableContent
  let table: TableDefinition
  /// The focus of the whole window. With a state of its own, the grid would not notice when
  /// something else gets the focus.
  @FocusState.Binding var focus: WorkbookView.Field?
  let requestFocus: () -> Void

  @State private var scrollPosition = ScrollPosition()
  @State private var visible = CGRect(x: 0, y: 0, width: 800, height: 600)
  @State private var resizing: (column: Int, width: CGFloat)? = nil
  @State private var renames = false
  /// The column that gets `newName`
  @State private var renamed = ""
  @State private var newName = ""
  @State private var changesFile = false
  @State private var fileAction: FileColumnAction? = nil
  #if os(iOS)
  @FocusState private var isTyping: Bool
  #endif

  // MARK: - Geometry

  private var geometry: GridGeometry {
    var widths: [Int: Double] = [:]
    for (index, column) in self.content.columns.enumerated() {
      widths[index] = self.table.columnWidths[column.name] ??
        Double(self.state.automaticWidth(ofColumn: index, self.content))
    }
    if let resizing = self.resizing {
      widths[resizing.column] = resizing.width
    }
    return GridGeometry(columns: GridGeometry.Axis(count: max(1, self.content.columns.count),
                                                   defaultSize: TableGrid.defaultWidth,
                                                   sizes: widths),
                        rows: GridGeometry.Axis(count: max(1, self.state.lineCount),
                                                defaultSize: TableGrid.rowHeight, sizes: [:]))
  }

  /// The width of the largest number, with space for the sign of an invalid row
  private var numberWidth: CGFloat {
    return CGFloat(max(2, String(self.content.rowCount).count)) * 8 + 28
  }

  private func visibleColumns(_ geometry: GridGeometry) -> [Int] {
    return self.content.columns.isEmpty ? [] :
      Array(geometry.columns.indices(from: self.visible.minX, to: self.visible.maxX))
  }

  private func visibleLines(_ geometry: GridGeometry, _ count: Int) -> [Int] {
    let lines = geometry.rows.indices(from: self.visible.minY, to: self.visible.maxY)
    return count == 0 ? [] : Array(lines.clamped(to: 0...(count - 1)))
  }

  // MARK: - View

  var body: some View {
    let geometry = self.geometry
    let lineCount = self.state.lineCount
    let columns = self.visibleColumns(geometry)
    let lines = self.visibleLines(geometry, lineCount)
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        Rectangle()
          .fill(SheetGrid.headerFill)
          .frame(width: self.numberWidth)
          .overlay(alignment: .trailing) {
            self.columnLine
          }
          .onTapGesture {
            self.state.perform(.selectAll)
            self.requestFocus()
          }
          .accessibilityLabel("Select All")
        self.header(geometry, columns)
      }
      .frame(height: TableGrid.headerHeight)
      Divider()
      HStack(spacing: 0) {
        self.numbers(geometry, lines)
          .frame(width: self.numberWidth)
        ScrollView([.horizontal, .vertical]) {
          self.cells(geometry, lines, columns)
        }
        .scrollPosition(self.$scrollPosition)
        .defaultScrollAnchor(.topLeading)
        .onScrollGeometryChange(for: CGRect.self) { scroll in
          let (rect, insets) = (scroll.visibleRect, scroll.contentInsets)
          return CGRect(x: rect.minX + insets.leading, y: rect.minY + insets.top,
                        width: max(0, rect.width - insets.leading - insets.trailing),
                        height: max(0, rect.height - insets.top - insets.bottom))
        } action: { _, visible in
          self.visible = visible
        }
        .background(SheetGrid.outside)
        .clipped()
      }
    }
    .focusable()
    .focusEffectDisabled()
    .focused(self.$focus, equals: .table)
    .modifier(GridCommands(key: \.tableCommands, commands: self.state.commands,
                           isOtherFocused: self.focus != nil && self.focus != .table))
    .modifier(TableKeys(state: self.state))
    .onChange(of: self.state.focusRequest) {
      self.requestFocus()
    }
    .onChange(of: self.state.selection) { old, new in
      self.scroll(to: new.end == old.end ? new.active : new.end, geometry)
    }
    .onChange(of: self.visible.size) {
      // The keyboard of iOS can cover the value
      if self.state.text != nil {
        self.scroll(to: self.state.selection.active, geometry)
      }
    }
    .onAppear {
      #if os(macOS)
      // With the arrow keys, the user can go through the sidebar
      if self.focus != .sidebar && self.focus != .itemName {
        self.requestFocus()
      }
      #endif
    }
    .alert("Rename Column", isPresented: self.$renames) {
      TextField("Name", text: self.$newName)
      Button("Cancel", role: .cancel) {}
      Button("Rename") {
        self.attempt {
          try self.state.model.renameColumn(self.renamed, to: self.newName, ofTable: self.table.id,
                                            sheet: self.state.sheetID)
        }
      }
    } message: {
      Text("Formulas that use the column follow.")
    }
    .alert(self.fileAction?.title ?? "", isPresented: self.$changesFile,
           presenting: self.fileAction) { action in
      if action.kind != .delete {
        TextField("Name", text: Binding {
          self.fileAction?.name ?? ""
        } set: {
          self.fileAction?.name = $0
        })
      }
      Button("Cancel", role: .cancel) {}
      Button(action.button, role: action.kind == .delete ? .destructive : nil) {
        self.attempt {
          try self.fileAction?.perform(in: self.state.model, table: self.table.id,
                                       sheet: self.state.sheetID)
        }
      }
    } message: { action in
      Text(verbatim: action.message)
    }
  }

  private func attempt(_ action: () throws -> Void) {
    do {
      try action()
      self.state.message = nil
    } catch {
      self.state.message = error.localizedDescription
    }
  }

  private func scroll(to pos: CellPosition, _ geometry: GridGeometry) {
    let frame = geometry.frame(of: pos)
    let area = self.visible
    guard area.width > 0 && area.height > 0 else {
      return
    }
    // If the value is larger than the view, its start is visible
    let x = min(max(area.minX, frame.maxX - area.width), frame.minX)
    let y = min(max(area.minY, frame.maxY - area.height), frame.minY)
    if x != area.minX || y != area.minY {
      self.scrollPosition.scrollTo(point: CGPoint(x: x, y: y))
    }
  }

  private var columnLine: some View {
    Rectangle()
      .fill(.separator)
      .frame(width: 1)
  }

  // MARK: - Header

  private func header(_ geometry: GridGeometry, _ columns: [Int]) -> some View {
    ZStack(alignment: .topLeading) {
      Rectangle()
        .fill(SheetGrid.headerFill)
      ForEach(columns, id: \.self) { index in
        let width = geometry.columns.size(of: index)
        let x = geometry.columns.offset(of: index) - self.visible.minX
        self.columnMenu(index)
          .frame(width: width, height: TableGrid.headerHeight)
          .overlay(alignment: .trailing) {
            self.columnLine
          }
          .offset(x: x)
        self.resizeHandle(index, width)
          .frame(width: 10, height: TableGrid.headerHeight)
          .offset(x: x + width - 5)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .clipped()
  }

  private func columnMenu(_ index: Int) -> some View {
    let column = self.content.columns[index]
    let type = self.table.columns.first { $0.name == column.name }?.type ?? .automatic
    return Menu {
      Picker("Type", selection: Binding { type } set: { type in
        self.attempt {
          try self.state.model.setType(type, ofColumn: column.name, table: self.table.id,
                                       sheet: self.state.sheetID)
        }
      }) {
        ColumnTypeItems(type: type)
      }
      .pickerStyle(.inline)
      .disabled(!self.state.isEditable)
      Divider()
      Button("Rename…") {
        self.newName = column.name
        self.renamed = column.name
        self.renames = true
      }
      .disabled(!self.state.isEditable)
      Button("Fit Width") {
        self.fitWidth(index)
      }
      .disabled(!self.state.isEditable)
      if !self.table.source.isRegion {
        Divider()
        Button("Remove from Table") {
          self.attempt {
            try self.state.model.changeColumns(ofTable: self.table.id, sheet: self.state.sheetID) {
              $0.removeAll { $0.name == column.name }
            }
          }
        }
        .disabled(!self.state.isEditable || self.content.columns.count < 2)
        FileColumnMenu(state: self.state, table: self.table, column: column) { action in
          self.fileAction = action
          self.changesFile = true
        }
      }
    } label: {
      let alignment: HorizontalAlignment = column.type.isNumber ? .trailing :
        column.type == .boolean ? .center : .leading
      VStack(alignment: alignment, spacing: 1) {
        Text(verbatim: column.name)
          .font(.callout.weight(.semibold))
        Text(column.type.title)
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      .lineLimit(1)
      .padding(.horizontal, 6)
      .frame(maxWidth: .infinity, maxHeight: .infinity,
             alignment: Alignment(horizontal: alignment, vertical: .center))
      .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
  }

  private func resizeHandle(_ index: Int, _ width: CGFloat) -> some View {
    let drag = DragGesture(minimumDistance: 1, coordinateSpace: .global)
      .onChanged { value in
        let start = self.table.columnWidths[self.content.columns[index].name].map { CGFloat($0) } ??
          self.state.automaticWidth(ofColumn: index, self.content)
        self.resizing = (index, max(TableGrid.minWidth, start + value.translation.width))
      }
      .onEnded { _ in
        if let resizing = self.resizing {
          self.setWidth(resizing.width.rounded(), index)
        }
        self.resizing = nil
      }
    return ResizeHandle(isColumn: true, isDragged: self.resizing?.column == index)
      .highPriorityGesture(drag.simultaneously(with: TapGesture(count: 2).onEnded {
        self.fitWidth(index)
      }), isEnabled: self.state.isEditable)
      .accessibilityHidden(true)
  }

  private func setWidth(_ width: CGFloat, _ index: Int) {
    self.attempt {
      try self.state.model.setColumnWidths([self.content.columns[index].name: Double(width)],
                                           ofTable: self.table.id, sheet: self.state.sheetID)
    }
  }

  private func fitWidth(_ index: Int) {
    self.setWidth(TableGrid.fittingWidth(ofColumn: index, self.content), index)
  }

  /// Returns the width for the name and the values of a column. Only the longest texts are measured,
  /// since this is slow.
  static func fittingWidth(ofColumn index: Int,
                           _ content: TableContent,
                           rowCount: Int = .max) -> CGFloat {
    let column = content.columns[index]
    let texts = (0..<min(rowCount, content.rowCount)).map { row in
      TableGridRow.text(content.original(row: row, column: index))
    }
    let longest = texts.sorted { $0.utf16.count > $1.utf16.count }.prefix(100)
    func width(_ text: String, _ font: PlatformFont) -> CGFloat {
      return (text as NSString).size(withAttributes: [.font: font]).width
    }
    // The rows have the same font. Its size depends on the platform and on the settings.
    let font = PlatformFont.preferredFont(forTextStyle: .callout)
    let header = width(column.name, .systemFont(ofSize: font.pointSize, weight: .semibold))
    let values = longest.map { width($0, font) }.max() ?? 0
    return min(max(header, values, TableGrid.minWidth).rounded(.up) + 16, TableGrid.maxWidth)
  }

  // MARK: - Numbers

  private func numbers(_ geometry: GridGeometry, _ lines: [Int]) -> some View {
    let selected = self.state.selectedLines
    let recordCount = self.state.recordCount
    return ZStack(alignment: .topLeading) {
      Rectangle()
        .fill(SheetGrid.headerFill)
      ForEach(lines, id: \.self) { line in
        let row = self.state.row(at: line)
        HStack(spacing: 2) {
          if line < recordCount && !self.content.valid[row] {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
              .accessibilityLabel("Not valid")
          }
          Spacer(minLength: 0)
          if line < recordCount {
            Text(verbatim: "\(row)")
          } else {
            Image(systemName: "plus")
              .accessibilityLabel("New row")
          }
        }
        .font(.caption)
        .foregroundStyle(selected.contains(line) ? .primary : .secondary)
        .padding(.horizontal, 6)
        .frame(width: self.numberWidth, height: TableGrid.rowHeight)
        .background(selected.contains(line) ? Color.accentColor.opacity(0.2) : .clear)
        .contentShape(Rectangle())
        .onTapGesture {
          self.selectRow(line)
        }
        .offset(y: geometry.rows.offset(of: line) - self.visible.minY)
      }
    }
    .frame(maxHeight: .infinity, alignment: .topLeading)
    .clipped()
    .overlay(alignment: .trailing) {
      self.columnLine
    }
  }

  private func selectRow(_ line: Int) {
    guard self.state.commit() else {
      return
    }
    let pos = CellPosition(column: 0, row: line)
    let old = self.state.selection
    self.state.select(self.isShiftPressed && old.kind == .rows ? old.extended(to: pos) :
                        GridSelection(pos, .rows))
    self.requestFocus()
  }

  private var isShiftPressed: Bool {
    #if os(macOS)
    return NSEvent.modifierFlags.contains(.shift)
    #else
    return false
    #endif
  }

  // MARK: - Values

  private func cells(_ geometry: GridGeometry, _ lines: [Int], _ columns: [Int]) -> some View {
    let recordCount = self.state.recordCount
    let (first, last) = (columns.first ?? 0, columns.last ?? 0)
    let frames = columns.map { column in
      TableGridRow.Column(index: column, x: geometry.columns.offset(of: column),
                          width: geometry.columns.size(of: column))
    }
    return ZStack(alignment: .topLeading) {
      Rectangle()
        .fill(.background)
      ForEach(lines, id: \.self) { line in
        Group {
          if line < recordCount {
            let row = self.state.row(at: line)
            TableGridRow(values: columns.map { self.content.original(row: row, column: $0) },
                         misfits: Set((first...last).filter {
                           self.content.misfits[$0]?[row] != nil
                         }),
                         columns: frames, types: columns.map { self.content.columns[$0].type },
                         isValid: self.content.valid[row])
              .equatable()
          } else {
            Text("New row")
              .font(.callout)
              .foregroundStyle(.tertiary)
              .padding(.horizontal, 6)
              .frame(height: TableGrid.rowHeight)
          }
        }
        .offset(y: geometry.rows.offset(of: line))
      }
      ForEach(frames, id: \.index) { column in
        self.columnLine
          .frame(height: CGFloat(lines.count) * TableGrid.rowHeight)
          .offset(x: column.x + column.width - 1,
                  y: geometry.rows.offset(of: lines.first ?? 0))
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
      if self.state.lineCount > 0 {
        self.selectionFrame(geometry)
      }
      self.field(geometry)
    }
    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
    .contentShape(Rectangle())
    #if os(macOS)
    .gesture(self.selectionGesture(geometry))
    .overlay {
      ContextMenuArea { point in
        self.contextMenu(at: geometry.position(at: point))
      }
    }
    #else
    .onTapGesture { point in
      self.tap(point, geometry, clickCount: 1)
    }
    #endif
  }

  private func selectionFrame(_ geometry: GridGeometry) -> some View {
    let selection = self.state.selection
    let frame = geometry.frame(of: selection)
    let active = geometry.frame(of: selection.active)
    return ZStack(alignment: .topLeading) {
      if !selection.isSingleCell {
        Rectangle()
          .fill(.tint.opacity(0.12))
          .frame(width: frame.width, height: frame.height)
          .offset(x: frame.minX, y: frame.minY)
      }
      Rectangle()
        .strokeBorder(.tint, lineWidth: 2)
        .frame(width: active.width, height: active.height)
        .offset(x: active.minX, y: active.minY)
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  #if os(macOS)
  private func selectionGesture(_ geometry: GridGeometry) -> some Gesture {
    return DragGesture(minimumDistance: 0)
      .onChanged { value in
        let pos = geometry.position(at: value.location)
        if value.translation == .zero {
          self.tap(value.location, geometry, clickCount: NSApp.currentEvent?.clickCount ?? 1)
        } else if self.state.text == nil, pos != self.state.selection.end {
          self.state.select(self.state.selection.extended(to: pos))
        }
      }
  }

  /// Selects what was clicked, unless it is a part of the selection.
  private func contextMenu(at pos: CellPosition) -> TableEditItems {
    let selection = self.state.selection
    if self.state.commit() && !((selection.rows?.contains(pos.row) ?? true) &&
                                 (selection.columns?.contains(pos.column) ?? true)) {
      self.state.select(GridSelection(pos))
    }
    return TableEditItems(state: self.state)
  }
  #endif

  /// Selects a value. A click into a checkbox changes it. A double click, or another tap on iOS,
  /// opens the text field.
  private func tap(_ point: CGPoint, _ geometry: GridGeometry, clickCount: Int) {
    let pos = geometry.position(at: point)
    guard self.state.lineCount > 0, self.state.commit() else {
      return
    }
    let old = self.state.selection
    self.requestFocus()
    if self.isShiftPressed {
      self.state.select(old.extended(to: pos))
      return
    }
    self.state.select(GridSelection(pos))
    if self.state.isCheckbox(pos) {
      if CheckboxFace.touchArea(in: geometry.frame(of: pos), style: CellStyle()).contains(point) {
        self.state.toggle(pos)
      }
      return
    }
    #if os(macOS)
    let opens = clickCount == 2
    #else
    let opens = old == GridSelection(pos)
    #endif
    if opens {
      self.state.edit()
    }
  }

  // MARK: - Text field

  @ViewBuilder
  private func field(_ geometry: GridGeometry) -> some View {
    if let text = self.state.text {
      let pos = self.state.selection.active
      let frame = geometry.frame(of: pos)
      let isNumber = self.content.columns.indices.contains(pos.column) &&
        self.content.columns[pos.column].type.isNumber
      #if os(macOS)
      let font = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: .regular) - 1)
      CellTextField(input: self.state.input, place: .cell, isEditable: true,
                    look: CellTextField.Look(font: font, padding: CGSize(width: 6, height: 4),
                                             alignment: isNumber ? .right : .left),
                    actions: self.fieldActions)
        .frame(width: frame.width, height: frame.height)
        .background(.background)
        .overlay {
          Rectangle()
            .strokeBorder(.tint, lineWidth: 2)
            .allowsHitTesting(false)
        }
        .offset(x: frame.minX, y: frame.minY)
      #else
      TextField("Value", text: Binding { self.state.text ?? text } set: { self.state.type($0) })
        .focused(self.$isTyping)
        .multilineTextAlignment(isNumber ? .trailing : .leading)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .onSubmit {
          self.state.commitAndMove(0, 1)
        }
        .onChange(of: self.isTyping) { _, isTyping in
          if !isTyping {
            self.state.commit()
          }
        }
        .onAppear {
          self.isTyping = true
        }
        .padding(.horizontal, 6)
        .frame(width: frame.width, height: frame.height)
        .background(.background)
        .overlay {
          Rectangle()
            .strokeBorder(.tint, lineWidth: 2)
            .allowsHitTesting(false)
        }
        .offset(x: frame.minX, y: frame.minY)
      #endif
    }
  }

  #if os(macOS)
  private var fieldActions: CellTextField.Actions {
    let state = self.state
    return CellTextField.Actions(
      text: { state.text ?? "" },
      change: { text in
        if text != state.text {
          state.type(text)
        }
      },
      commit: { columns, rows in
        state.commitAndMove(columns, rows, wraps: true)
      },
      cancel: { state.cancel() },
      arrow: { columns, rows, extends in
        guard state.input.arrowsEndInput && !extends else {
          return false
        }
        state.commitAndMove(columns, rows)
        return true
      },
      toggleDollars: {},
      references: { [] },
      began: {},
      ended: {
        Task {
          // What cannot be in the table stays in the field, with a message
          if !state.input.isFormulaActive {
            state.commit()
          }
        }
      })
  }
  #endif
}

///
/// The keys of the table view while there is no text field. They are the same as in a sheet.
///
private struct TableKeys: ViewModifier {
  let state: TableGridState

  func body(content: Content) -> some View {
    content
      .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .tab, .backTab, .return],
                  phases: [.down, .repeat]) { press in
        guard self.state.text == nil,
              press.modifiers.isDisjoint(with: [.command, .option, .control]) else {
          return .ignored
        }
        let extends = press.modifiers.contains(.shift)
        switch press.key {
          case .tab, .backTab:
            self.state.moveByTab(forward: !extends && press.key != .backTab)
          case .return:
            self.state.edit()
          case .upArrow:
            self.state.move(0, -1, extends: extends)
          case .downArrow:
            self.state.move(0, 1, extends: extends)
          case .leftArrow:
            self.state.move(-1, 0, extends: extends)
          default:
            self.state.move(1, 0, extends: extends)
        }
        return .handled
      }
      // F2
      .onKeyPress(keys: [KeyEquivalent("\u{F705}")]) { _ in
        guard self.state.text == nil else {
          return .ignored
        }
        self.state.edit()
        return .handled
      }
      // The Delete key of a Mac sends U+007F, which is not `.delete`
      .onKeyPress(keys: [.delete, .deleteForward, "\u{7F}"]) { _ in
        guard self.state.text == nil else {
          return .ignored
        }
        self.state.clear()
        return .handled
      }
      .onKeyPress(characters: .alphanumerics.union(.punctuationCharacters).union(.symbols)
        .union(.whitespaces).subtracting(["\t"])) { press in
        guard self.state.text == nil,
              press.modifiers.isDisjoint(with: [.command, .control]) else {
          return .ignored
        }
        if press.characters == " " && self.state.toggleByKey() {
          return .handled
        }
        self.state.edit(press.characters)
        return .handled
      }
  }
}

///
/// The visible values of one row
///
private struct TableGridRow: View, Equatable {

  nonisolated struct Column: Hashable {
    let index: Int
    let x: CGFloat
    let width: CGFloat
  }

  let values: [TableValue]
  /// The columns whose values do not have their type
  let misfits: Set<Int>
  let columns: [Column]
  let types: [ColumnType]
  let isValid: Bool

  /// The beginning of a value as text
  static func text(_ value: TableValue) -> String {
    return String(value.text.prefix(CellState.maxLength))
  }

  nonisolated static func == (left: TableGridRow, right: TableGridRow) -> Bool {
    return left.isValid == right.isValid && left.columns == right.columns &&
      left.misfits == right.misfits && left.types == right.types && left.values == right.values
  }

  var body: some View {
    ZStack(alignment: .topLeading) {
      ForEach(Array(self.columns.enumerated()), id: \.element.index) { position, column in
        self.value(self.values[position], self.types[position],
                   isMisfit: self.misfits.contains(column.index))
          .frame(width: column.width, height: TableGrid.rowHeight)
          .offset(x: column.x)
      }
    }
    .frame(height: TableGrid.rowHeight, alignment: .topLeading)
    .background(alignment: .bottomLeading) {
      if let first = self.columns.first, let last = self.columns.last {
        ZStack(alignment: .bottom) {
          Rectangle()
            .fill(self.isValid ? .clear : Color.orange.opacity(0.08))
          Divider()
        }
        .frame(width: last.x + last.width - first.x)
        .offset(x: first.x)
      }
    }
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder
  private func value(_ value: TableValue, _ type: ColumnType, isMisfit: Bool) -> some View {
    if case .boolean(let isOn) = value, !isMisfit {
      CheckboxFace(isOn: isOn, size: CheckboxFace.size(for: CellStyle()), isEnabled: true)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      let isNumber = type.isNumber && !isMisfit
      let text = Text(verbatim: TableGridRow.text(value))
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isNumber ? .trailing : .leading)
      if isMisfit {
        text
          .background(Color.orange.opacity(0.35))
          .help(Text("Not a value of type \(Text(type.title)). Formulas see a missing value."))
      } else {
        text
      }
    }
  }
}
