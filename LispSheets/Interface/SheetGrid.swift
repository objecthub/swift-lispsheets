//
//  SheetGrid.swift
//  LispSheets
//

import LispKitCS
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

///
/// Where the user has left the sheets, so that they look the same when they are shown again
///
final class ScrollOrigins {
  var points: [SheetID: CGPoint] = [:]
}

///
/// The cells of a sheet with the names of the columns and rows. Only the visible cells have
/// views.
///
struct SheetGrid: View {
  let model: WorkbookModel
  let sheet: SheetSnapshot
  let selection: GridSelection
  let origins: ScrollOrigins

  /// Changes when the user has jumped to the selection, which then gets into the center
  let jump: Int

  /// Knows which cells the find bar has found
  let finder: CellFinder

  /// What the user is typing into a cell
  let editor: CellEditor?

  /// The formula that the user is typing into a cell of any sheet
  let formula: FormulaSelection?

  let isEditable: Bool

  /// Is the user typing a formula into a cell of any sheet? Everything that would have to finish it
  /// first is disabled, except for selecting cells.
  let isTypingFormula: Bool

  /// Called when the user selects cells, and with true if the user wants to edit the active one
  let select: (GridSelection, Bool) -> Void

  /// Called when the user inserts or deletes columns or rows. The selection is the one after
  /// inserting them, and nil if they are deleted.
  let change: (GridSelection.ChangeItem, GridSelection?) -> Void

  /// Called when the user drags the names of selected columns or rows to another place
  let move: (IndexMove) -> Void

  /// Called when the user fills cells with the square at the corner of the selection
  let fill: (FillPlan, FillMode) -> Void

  /// Called when the user changes the sizes of columns or rows; nil is the default size
  let resize: (GridSelection.Kind, [Int: Double?]) -> Void

  /// Called when rows should follow their content (true) or keep the given heights (false)
  let setAutomaticHeight: (Bool, [Int: Double]) -> Void

  /// Called when the user changes the number of the first columns or rows that do not scroll
  let freeze: (GridSelection.Kind, Int) -> Void

  /// Called when the user hides columns or rows (true) or wants to see them again (false)
  let setHidden: (GridSelection.Kind, ClosedRange<Int>, Bool) -> Void

  /// Called when the user wants to add columns or rows at the end
  let add: (GridSelection.Kind) -> Void

  /// Called when the user chooses an item of the menu of cells, which are then selected
  let perform: (CellAction, GridSelection) -> Void

  /// Called when the user chooses an item of the menu Sort. The selection stays.
  let sort: (SortMenu.Command) -> Void

  /// Called when the user chooses an item of the menu Filter
  let filter: (FilterMenu.Command) -> Void

  /// The column whose panel for the filter is open
  @Binding var filteredColumn: Int?

  /// Called when the user presses the button in a cell
  let press: (CellPosition) -> Void

  /// Called when the user clicks the checkbox in a cell
  let toggle: (CellPosition) -> Void

  /// Called when the user drops files, images or an asset onto a cell
  let drop: ([NSItemProvider], CellPosition) -> Void

  /// The cell over which something is dragged
  @State private var dropTarget: CellPosition? = nil
  @State private var visible = CGRect.zero
  /// The size of the content in the scroll view. After a change, it is the old one until the next
  /// layout.
  @State private var contentSize = CGSize.zero
  /// Has the grid still to scroll to the selection after a jump?
  @State private var isJumping = false
  /// Where to scroll once the content has grown
  @State private var nextOrigin: CGPoint? = nil
  /// Meanwhile, rows do not change what is above the visible ones
  @State private var isScrolling = false
  @State private var scrollPosition = ScrollPosition()
  #if os(macOS)
  /// The cell where the user has started to drag
  @State private var dragStart: CellPosition? = nil
  /// The button on which the mouse is held down
  @GestureState private var heldButton: CellPosition? = nil
  #else
  /// The button that was tapped a moment ago
  @State private var tappedButton: CellPosition? = nil
  /// When the user has lifted a finger that was held on a control; `distantFuture` until then
  @State private var holdEnd = Date.distantPast
  @State private var handleDrag: HandleDrag? = nil
  #endif
  /// The column or row whose size the user is changing
  @State private var resizing: Resizing? = nil
  /// The columns or rows that the user is about to freeze. It is nil again when the drag ends, also
  /// if it is cancelled.
  @GestureState private var freezing: Freezing? = nil
  /// The drag of the corner of a table
  @State private var resizingTable: TableResizing? = nil
  /// The drag that moves the selected columns or rows
  @State private var moving: Moving? = nil
  #if os(macOS)
  /// The drag of the square at the corner of the selection
  @State private var filling: Filling? = nil
  @State private var escapeKey = EscapeKeyMonitor()
  #endif
  @ScaledMetric private var rowHeaderWidth: CGFloat = 48

  private static let headerHeight: CGFloat = 24

  #if os(macOS)
  private static let addButtonSize = CGSize(width: 36, height: 24)
  #else
  private static let addButtonSize = CGSize(width: 44, height: 44)
  #endif

  /// The visible part of the grid. As many of the frozen columns and rows are fixed as fit.
  private var viewport: GridViewport {
    let layout = self.sheet.layout
    let heights = self.model.rowHeights
    var columnWidths: [Int: Double]? = nil
    if let resizing = self.resizing, resizing.kind == .columns {
      columnWidths = layout.columnWidths
      columnWidths?[resizing.index] = resizing.size
    }
    var geometry = heights.geometry(of: self.sheet,
                                    states: self.model.states[self.sheet.id] ?? [:],
                                    settings: self.model.workbook.settings,
                                    columnWidths: columnWidths, visible: self.visible,
                                    isScrolling: self.isScrolling)
    // Their number must not change during a drag of a border, since this would end the drag
    let fixedColumns = columnWidths == nil ? geometry.columns :
      GridGeometry(self.sheet.value).columns
    let fixedRows = geometry.rows
    if let resizing = self.resizing, resizing.kind == .rows {
      geometry = heights.geometry(geometry, of: self.sheet, withHeight: resizing.size,
                                  ofRow: resizing.index)
    }
    return GridViewport(geometry, visible: self.visible,
                        frozenColumns: fixedColumns.frozenCount(layout.frozenColumns,
                                                                in: self.visible.width),
                        frozenRows: fixedRows.frozenCount(layout.frozenRows,
                                                          in: self.visible.height))
  }

  var body: some View {
    let viewport = self.viewport
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        Button {
          self.select(GridSelection(self.selection.active, .sheet), false)
        } label: {
          Rectangle()
            .fill(SheetGrid.headerFill)
        }
        .buttonStyle(.plain)
        .frame(width: self.rowHeaderWidth)
        .accessibilityLabel("Select All Cells")
        self.columnHeaders(viewport)
      }
      .frame(height: SheetGrid.headerHeight)
      HStack(spacing: 0) {
        self.rowHeaders(viewport)
          .frame(width: self.rowHeaderWidth)
        ScrollView([.horizontal, .vertical]) {
          self.content(viewport)
        }
        .scrollPosition(self.$scrollPosition)
        .defaultScrollAnchor(.topLeading)
        .contentMargins(.leading, viewport.frozenSize.width, for: .scrollIndicators)
        .contentMargins(.top, viewport.frozenSize.height, for: .scrollIndicators)
        .onScrollGeometryChange(for: CGRect.self) { scroll in
          // The scroll view extends below the inspector, where the cells are not visible
          let (rect, insets) = (scroll.visibleRect, scroll.contentInsets)
          return CGRect(x: rect.minX + insets.leading, y: rect.minY + insets.top,
                        width: max(0, rect.width - insets.leading - insets.trailing),
                        height: max(0, rect.height - insets.top - insets.bottom))
        } action: { _, visible in
          self.visible = visible
        }
        .onScrollGeometryChange(for: CGSize.self) { scroll in
          scroll.contentSize
        } action: { _, size in
          self.contentSize = size
        }
        .onScrollPhaseChange { _, phase in
          self.isScrolling = phase != .idle
        }
        .overlay(alignment: .topLeading) {
          self.frozenCells(viewport)
        }
        .overlay(alignment: .topLeading) {
          self.editedCell(viewport)
        }
        // What is behind the end of the sheet looks different from its cells
        .background(SheetGrid.outside)
        // It would extend into the safe area, but the headers do not
        .clipped()
      }
    }
    .overlay(alignment: .topLeading) {
      self.edges(viewport)
    }
    #if os(macOS)
    .overlay(alignment: .topLeading) {
      self.fillLabel(viewport)
    }
    #endif
    // They can change at once, and only one of them can scroll
    .onChange(of: Target(selection: self.selection, jump: self.jump, rows: viewport.geometry.rows,
                         frozenRows: viewport.frozenRows,
                         isResizing: self.resizing?.kind == .rows)) { old, new in
      self.scroll(from: old, to: new, viewport)
    }
    .onChange(of: self.contentSize) {
      if let origin = self.nextOrigin {
        self.nextOrigin = nil
        self.scrollPosition.scrollTo(point: origin)
      }
      self.scrollAfterJump(viewport)
    }
    .onChange(of: self.visible.size) {
      self.scrollAfterJump(viewport)
      // On iOS, the keyboard can cover the cell
      self.scrollToEditor(viewport)
    }
    .onChange(of: self.editor?.position) {
      self.scrollToEditor(viewport)
    }
    .onChange(of: self.formula?.inserted) { old, new in
      if let new, let point = viewport.scrollPoint(from: old ?? new, to: new) {
        self.scrollPosition.scrollTo(point: point)
      }
    }
    .task(id: self.isDragging) {
      while self.isDragging && !Task.isCancelled {
        self.scrollWhileMoving()
        #if os(macOS)
        self.updateFilling()
        #endif
        self.scrollWhileResizingTable()
        try? await Task.sleep(for: .milliseconds(16))
      }
    }
    #if os(macOS)
    .onChange(of: self.isDragging) { _, isDragging in
      if isDragging {
        self.escapeKey.start {
          self.moving?.isCancelled = true
          self.filling?.isCancelled = true
          self.resizingTable?.isCancelled = true
        }
      } else {
        self.escapeKey.stop()
      }
    }
    #endif
    .onAppear {
      if let point = self.origins.points[self.sheet.id] {
        self.scrollPosition.scrollTo(point: point)
      }
    }
    .onDisappear {
      self.moving = nil
      self.resizingTable = nil
      #if os(macOS)
      self.filling = nil
      self.escapeKey.stop()
      #endif
      self.origins.points[self.sheet.id] = self.visible.origin
    }
  }

  /// What the grid has to show
  private struct Target: Equatable {
    let selection: GridSelection
    let jump: Int
    let rows: GridGeometry.Axis
    let frozenRows: Int
    /// Is the user dragging the border of a row? The grid must not move then.
    let isResizing: Bool
  }

  /// Scrolls to the selection if it has changed. If rows have got other heights, what is visible
  /// stays in place.
  private func scroll(from old: Target, to new: Target, _ viewport: GridViewport) {
    var viewport = viewport
    if !new.isResizing {
      var origin = viewport.origin(keepingRows: old.rows, frozenRows: old.frozenRows)
      let room = self.isEditable ? SheetGrid.addButtonSize.height : 0
      origin.y = min(origin.y, max(self.visible.minY, viewport.geometry.size.height + room -
                                     self.visible.height))
      viewport = viewport.scrolled(to: origin)
    }
    if new.selection != old.selection || new.jump != old.jump {
      self.isJumping = new.jump != old.jump
    }
    if self.isJumping {
      self.scrollAfterJump(viewport)
    } else {
      self.scroll(toNew: viewport.origin(selecting: new.selection, after: old.selection))
    }
  }

  /// Scrolls to a point that can be behind the end of the old content. The scroll view cannot go
  /// there before it knows the new size.
  private func scroll(toNew origin: CGPoint) {
    self.nextOrigin = nil
    if origin.y > self.visible.minY &&
        origin.y + self.visible.height > self.contentSize.height + 1 {
      self.nextOrigin = origin
    } else {
      self.scroll(to: origin)
    }
  }

  /// Scrolls to the selection after a jump. The selected columns or rows can be new ones at the
  /// end, but the scroll view cannot scroll there before it knows the new size. So this is called
  /// again when the size has changed.
  private func scrollAfterJump(_ viewport: GridViewport) {
    guard self.isJumping, !self.visible.isEmpty else {
      return
    }
    if let point = viewport.scrollPoint(toCenter: self.selection) {
      // There can be a difference due to rounding
      guard point.x == 0 || point.x + self.visible.width <= self.contentSize.width + 1,
            point.y == 0 || point.y + self.visible.height <= self.contentSize.height + 1 else {
        return
      }
      self.scrollPosition.scrollTo(point: point)
    } else {
      self.scroll(toNew: viewport.visible.origin)
    }
    self.isJumping = false
  }

  // MARK: - Typing in cells

  /// Does choosing cells insert a reference into a formula instead of selecting them?
  private var isInserting: Bool {
    return self.formula?.isInserting ?? false
  }

  /// Can the user change the sheet and its cells now?
  private var canChange: Bool {
    return self.isEditable && !self.isTypingFormula
  }

  /// What the user extends with the Shift key or by dragging a handle: the selected cells, or those
  /// of the reference that was inserted last. Nil if there is no such reference yet.
  private var extensibleSelection: GridSelection? {
    return self.isInserting ? self.formula?.inserted : self.selection
  }

  /// The cells to which the formula refers that the user is typing
  @ViewBuilder
  private func referencedAreas(_ area: CGRect, _ geometry: GridGeometry) -> some View {
    if let formula = self.formula, !self.visible.isEmpty {
      ForEach(formula.areas.indices, id: \.self) { index in
        let reference = formula.areas[index]
        let frame = geometry.frame(of: reference.area).intersection(area.insetBy(dx: -8, dy: -8))
        if !frame.isEmpty {
          let color = ReferenceColors.color(reference.color)
          let isInserted = reference.area == formula.inserted?.styleArea
          Rectangle()
            .strokeBorder(color, style: StrokeStyle(lineWidth: 2, dash: isInserted ? [6, 4] : []))
            .background(color.opacity(0.1))
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
    }
  }

  /// Scrolls to the cell into which the user types. Afterwards, the user can scroll away from it.
  private func scrollToEditor(_ viewport: GridViewport) {
    if let editor = self.editor, !self.visible.isEmpty, !self.isJumping,
       let point = viewport.scrollPoint(toShow: editor.position) {
      self.scrollPosition.scrollTo(point: point)
    }
  }

  /// The text that the user types, on top of its cell and of the ones next to it. It is above the
  /// scroll view, since the text field would lose the focus if it moved from one part of the grid
  /// to another.
  @ViewBuilder
  private func editedCell(_ viewport: GridViewport) -> some View {
    if let editor = self.editor {
      let cell = self.frame(of: editor.position, viewport.geometry)
      let isFrozenColumn = editor.position.column < viewport.frozenColumns
      let isFrozenRow = editor.position.row < viewport.frozenRows
      // Cells that scroll are not visible on top of the frozen ones
      let start = CGPoint(x: isFrozenColumn ? 0 : viewport.frozenSize.width,
                          y: isFrozenRow ? 0 : viewport.frozenSize.height)
      let origin = CGPoint(x: cell.minX - (isFrozenColumn ? 0 : self.visible.minX),
                           y: cell.minY - (isFrozenRow ? 0 : self.visible.minY))
      let style = CellEditor.style(for: editor.text, in: self.sheet.value.effectiveStyle(
        at: editor.position, workbookStyle: self.model.workbook.settings.style))
      let font = CellText.font(for: style)
      let alignment = self.alignment(of: editor, style)
      let layout = CellEditorLayout(
        cell: cell.size, room: CGSize(width: self.visible.width - origin.x,
                                      height: self.visible.height - origin.y),
        roomBefore: origin.x - start.x, wraps: style.wrap ?? false,
        horizontal: alignment, alignment: style.valign) { width in
          // The last line can be empty
          CellText.size(of: editor.text.isEmpty || editor.text.last?.isNewline ?? false ?
                          editor.text + " " : editor.text, font, inWidth: width)
        }
      ZStack(alignment: .topLeading) {
        // Hidden cells have no size
        if !cell.isEmpty {
          self.editorContent(editor, style, layout, alignment)
            .frame(width: layout.size.width, height: layout.size.height)
            .background(style.background.map { AnyShapeStyle(Color($0)) } ??
                          AnyShapeStyle(.background))
            .overlay {
              Rectangle()
                .strokeBorder(.tint, lineWidth: 2)
                .allowsHitTesting(false)
            }
            #if os(macOS)
            .overlay {
              if let resume = editor.resume {
                Color.clear
                  .contentShape(Rectangle())
                  .onTapGesture(perform: resume)
              }
            }
            #endif
            .offset(x: origin.x - start.x + layout.offset, y: origin.y - start.y)
        }
      }
      .frame(width: max(0, self.visible.width - start.x),
             height: max(0, self.visible.height - start.y), alignment: .topLeading)
      .clipped()
      .offset(x: start.x, y: start.y)
    }
  }

  /// The text is where the value of the cell was before. A formula starts at the left, whatever its
  /// result is.
  private func alignment(of editor: CellEditor, _ style: CellStyle) -> HorizontalAlignment {
    if CellContent.isFormula(editor.text) {
      return .leading
    }
    return CellText.alignment(of: self.model.state(of: editor.position, sheet: self.sheet.id),
                              style)
  }

  @ViewBuilder
  private func editorContent(_ editor: CellEditor,
                             _ style: CellStyle,
                             _ layout: CellEditorLayout,
                             _ alignment: HorizontalAlignment) -> some View {
    #if os(macOS)
    if let field = editor.field {
      field(CellTextField.Look(font: CellText.font(for: style),
                               color: style.color.map { NSColor(Color($0)) } ?? .textColor,
                               padding: CGSize(width: CellText.padding, height: layout.inset),
                               alignment: alignment == .center ? .center :
                                 alignment == .trailing ? .right : .left,
                               wraps: true))
    } else {
      CellMirror(text: editor.text, references: editor.references, style: style,
                 inset: layout.inset, alignment: alignment)
    }
    #else
    CellMirror(text: editor.text, references: editor.references, style: style,
               inset: layout.inset, alignment: alignment)
    #endif
  }

  // MARK: - Headers

  private func columnHeaders(_ viewport: GridViewport) -> some View {
    let width = viewport.frozenSize.width
    return HStack(spacing: 0) {
      if viewport.frozenColumns > 0 {
        self.columnHeaders(viewport.columns(of: .corner), from: 0, viewport)
          .frame(width: width)
          // The other names must not get its clicks
          .zIndex(1)
      }
      self.columnHeaders(viewport.scrollingColumns, from: self.visible.minX + width, viewport)
    }
    .clipped()
    .contentShape(Rectangle())
    .gesture(self.namesGesture(.columns, viewport))
  }

  /// The names of some columns; `start` is the offset at the left.
  private func columnHeaders(_ columns: ClosedRange<Int>,
                             from start: CGFloat,
                             _ viewport: GridViewport) -> some View {
    let axis = viewport.geometry.columns
    let filters = self.model.activeView(ofSheet: self.sheet.id)?.filters ?? [:]
    // The headers must not make the grid larger
    return Color.clear.overlay(alignment: .topLeading) {
      ZStack(alignment: .topLeading) {
        ForEach(axis.hidden.outside(in: columns), id: \.self) { column in
          let pos = CellPosition(column: column, row: viewport.firstRow)
          self.header(CellPosition.columnName(column), selects: GridSelection(pos, .columns),
                      isSelected: self.selection.columns?.contains(column) ?? true,
                      isNameVisible: filters[column] == nil ||
                        axis.size(of: column) >= SheetGrid.minWidthForFunnel,
                      freeze: ("Freeze up to Column \(CellPosition.columnName(column))",
                               column + 1),
                      unfreeze: "Unfreeze Columns")
            .frame(width: axis.size(of: column), height: SheetGrid.headerHeight)
            .offset(x: axis.offset(of: column) - start)
        }
        ForEach(axis.hidden.outside(in: columns).filter { filters[$0] != nil },
                id: \.self) { column in
          self.funnel(column, isActive: filters[column]?.isActive ?? false)
            // If there is not enough space, it takes the place of the letter
            // The handle for the size is at the edge
            .padding(.horizontal, 5)
            .frame(width: axis.size(of: column), height: SheetGrid.headerHeight,
                   alignment: axis.size(of: column) >= SheetGrid.minWidthForFunnel ? .trailing :
                     .center)
            .offset(x: axis.offset(of: column) - start)
        }
        if self.isEditable && columns.upperBound == axis.lastVisible {
          self.addButton(.columns)
            .disabled(self.isTypingFormula)
            .offset(x: axis.length - start)
        }
        ForEach(axis.hidden.outside(in: columns), id: \.self) { column in
          if self.hasResizeHandle(.columns, column) {
            self.resizeHandle(.columns, column, size: axis.size(of: column))
              .offset(x: axis.offset(of: column + 1) - start -
                        self.resizeHandleInset(isLastFrozen: column == viewport.frozenColumns - 1))
          }
        }
        ForEach(self.hiddenRanges(.columns, columns, viewport), id: \.self) { range in
          self.hiddenMarker(.columns, range, viewport)
            .offset(x: self.markerOffset(.columns, range, viewport) - start)
        }
      }
    }
    .clipped()
    .contentShape(Rectangle())
  }

  /// The width of a column that has space for its letter and the funnel
  private static let minWidthForFunnel: CGFloat = 64

  private func funnel(_ column: Int, isActive: Bool) -> some View {
    FunnelButton(model: self.model, sheet: self.sheet, column: column, isActive: isActive,
                 isEditable: self.canChange, isOpen: Binding {
      self.filteredColumn == column
    } set: { isOpen in
      if isOpen {
        self.filteredColumn = column
      } else if self.filteredColumn == column {
        self.filteredColumn = nil
      }
    })
  }

  private func rowHeaders(_ viewport: GridViewport) -> some View {
    let height = viewport.frozenSize.height
    return VStack(spacing: 0) {
      if viewport.frozenRows > 0 {
        self.rowHeaders(viewport.rows(of: .corner), from: 0, viewport)
          .frame(height: height)
          .zIndex(1)
      }
      self.rowHeaders(viewport.scrollingRows, from: self.visible.minY + height, viewport)
    }
    .clipped()
    .contentShape(Rectangle())
    .gesture(self.namesGesture(.rows, viewport))
  }

  private func rowHeaders(_ rows: ClosedRange<Int>,
                          from start: CGFloat,
                          _ viewport: GridViewport) -> some View {
    let axis = viewport.geometry.rows
    let isFiltered = self.model.activeViews[self.sheet.id] != nil
    return Color.clear.overlay(alignment: .topLeading) {
      ZStack(alignment: .topLeading) {
        ForEach(axis.hidden.outside(in: rows), id: \.self) { row in
          let pos = CellPosition(column: viewport.firstColumn, row: row)
          self.header("\(row + 1)", selects: GridSelection(pos, .rows),
                      isSelected: self.selection.rows?.contains(row) ?? true,
                      isFiltered: isFiltered,
                      freeze: ("Freeze up to Row \(String(row + 1))", row + 1),
                      unfreeze: "Unfreeze Rows")
            .frame(width: self.rowHeaderWidth, height: axis.size(of: row))
            .offset(y: axis.offset(of: row) - start)
        }
        if self.isEditable && rows.upperBound == axis.lastVisible {
          self.addButton(.rows)
            .disabled(self.isTypingFormula)
            .offset(y: axis.length - start)
        }
        ForEach(axis.hidden.outside(in: rows), id: \.self) { row in
          if self.hasResizeHandle(.rows, row) {
            self.resizeHandle(.rows, row, size: axis.size(of: row))
              .offset(x: self.rowHeaderWidth - self.rowHandleWidth,
                      y: axis.offset(of: row + 1) - start -
                        self.resizeHandleInset(isLastFrozen: row == viewport.frozenRows - 1))
          }
        }
        ForEach(self.hiddenRanges(.rows, rows, viewport), id: \.self) { range in
          self.hiddenMarker(.rows, range, viewport)
            .offset(y: self.markerOffset(.rows, range, viewport) - start)
        }
      }
    }
    .clipped()
    .contentShape(Rectangle())
  }

  #if os(macOS)
  static let outside = Color(nsColor: .underPageBackgroundColor)
  #else
  static let outside = Color(uiColor: .secondarySystemBackground)
  #endif

  /// The background of the names of columns and the numbers of rows, here and in the table view. A
  /// material would be white in a white window.
  static let headerFill: Color = {
    #if os(macOS)
    return Color(nsColor: NSColor(name: nil) { appearance in
      let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      return NSColor(white: isDark ? 0.17 : 0.955, alpha: 1)
    })
    #else
    return Color(uiColor: UIColor { traits in
      UIColor(white: traits.userInterfaceStyle == .dark ? 0.13 : 0.955, alpha: 1)
    })
    #endif
  }()

  /// The button after the last name for adding columns or rows
  private func addButton(_ kind: GridSelection.Kind) -> some View {
    let isColumn = kind == .columns
    return Button {
      self.add(kind)
    } label: {
      Image(systemName: "plus")
        .font(.caption.bold())
    }
    .buttonStyle(HeaderButtonStyle())
    .frame(width: isColumn ? SheetGrid.addButtonSize.width : self.rowHeaderWidth,
           height: isColumn ? SheetGrid.headerHeight : SheetGrid.addButtonSize.height)
    .help(isColumn ? "Add columns at the end of the sheet" : "Add rows at the end of the sheet")
    .accessibilityLabel(isColumn ? "Add Columns" : "Add Rows")
  }

  private func header(_ name: String,
                      selects selection: GridSelection,
                      isSelected: Bool,
                      isNameVisible: Bool = true,
                      isFiltered: Bool = false,
                      freeze: (title: LocalizedStringKey, count: Int),
                      unfreeze: LocalizedStringKey) -> some View {
    Text(isNameVisible ? name : "")
      .font(.caption)
      .foregroundStyle(isFiltered ? AnyShapeStyle(.blue) :
                         isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
      .lineLimit(1)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(isSelected ? AnyShapeStyle(.tint.opacity(0.2)) :
                    AnyShapeStyle(SheetGrid.headerFill))
      .border(.separator, width: 0.5)
      .accessibilityLabel(Text(verbatim: name))
      .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
      .accessibilityAction {
        self.select(selection, false)
      }
      .accessibilityActions {
        ForEach([false, true], id: \.self) { forward in
          if let move = self.step(selection, forward: forward) {
            Button(selection.kind == .columns ? forward ? "Move Right" : "Move Left" :
                     forward ? "Move Down" : "Move Up") {
              self.move(move)
            }
          }
        }
      }
      #if os(macOS)
      .pointerStyle(self.canMove(selection) ? self.isMoving ? .grabActive : .grabIdle : nil)
      #endif
      .contextMenu {
        // The menu of a selected column or row is about all selected ones
        let target = self.isSelected(selection) ? self.selection : selection
        self.menu(for: target)
        if self.isEditable {
          Group {
            Divider()
            ForEach(target.changes, id: \.change) { item in
              Button(item.title, role: item.change.isInsertion ? nil : .destructive) {
                self.change(item, target.inserted(by: item.change))
              }
              // Something has to remain, and the size of a sheet has a limit
              .disabled(!self.sheet.layout.permits(item.change))
            }
            if let column = selection.columns?.lowerBound, selection.kind == .columns {
              Divider()
              self.sortMenu(for: column, self.selection)
            }
            Divider()
            if target.kind == .rows {
              let isAutomatic = self.sheet.layout.hasAutomaticHeight(target)
              Toggle("Automatic Height", isOn: Binding {
                isAutomatic
              } set: { _ in
                self.setAutomaticHeight(!isAutomatic, self.sheet.layout.resizableRows(in: target))
              })
            }
            if let indices = target.indices {
              Button("Hide \(GridSelection.title(target.kind, indices))") {
                self.setHidden(target.kind, indices, true)
              }
              .disabled(!self.canHide(target.kind, indices))
            }
            ForEach(self.unhideItems(target), id: \.self) { item in
              Button(item.title) {
                self.setHidden(target.kind, item.indices, false)
              }
            }
            Divider()
            let frozen = self.frozenCount(selection.kind)
            if freeze.count != frozen {
              Button(freeze.title) {
                self.freeze(selection.kind, freeze.count)
              }
            }
            if frozen > 0 {
              Button(unfreeze) {
                self.freeze(selection.kind, 0)
              }
            }
          }
          .disabled(self.isTypingFormula)
        }
      }
  }

  /// Is this column or row one of the selected whole ones?
  private func isSelected(_ header: GridSelection) -> Bool {
    let (selected, own) = header.kind == .columns ? (self.selection.columns, header.columns) :
      (self.selection.rows, header.rows)
    return self.selection.kind == header.kind && own.map {
      selected?.contains($0.lowerBound) ?? false
    } ?? false
  }

  private var mergedAreas: MergedAreas {
    return self.sheet.layout.mergedAreas
  }

  /// `cell` is the one to which the commands for sorting and filtering belong.
  private func menu(for selection: GridSelection, cell: CellPosition? = nil) -> CellMenu {
    let selection = selection.adjusted(to: self.mergedAreas)
    return CellMenu(isEditable: self.isEditable, isTypingFormula: self.isTypingFormula,
                    hasCut: self.model.cut != nil,
                    mergeDirections: selection.mergeDirections,
                    canUnmerge: selection.canUnmerge(self.mergedAreas),
                    canFill: !selection.isSingleCell,
                    hasTextLikeValues: {
                      self.model.hasTextLikeValues(in: selection, sheet: self.sheet.id)
                    }, sortMenu: cell.map { self.sortMenu(for: $0.column, selection) },
                    filterMenu: cell.map { cell in
                      FilterMenu(cell: cell, label: {
                        self.model.filterLabel(at: $0, sheet: self.sheet.id)
                      }, perform: self.filter)
                    },
                    tableMenu: self.tableMenu(for: selection, cell: cell),
                    perform: { action in
                      self.perform(action, selection)
                    })
  }

  /// The items for the table to which the selection belongs, or for a new one if several cells are
  /// selected
  private func tableMenu(for selection: GridSelection, cell: CellPosition?) -> TableMenu? {
    let pos = cell ?? selection.active
    let table = self.sheet.value.table(at: pos) ?? selection.area.flatMap {
      self.sheet.value.table(overlapping: $0)
    }
    guard table != nil || !selection.isSingleCell else {
      return nil
    }
    return TableMenu(table: table.map { table in
      TableMenu.Table(id: table.id, name: table.name,
                      column: table.column(at: pos, self.model.tableState(table.id).content),
                      isCheckedOnRequest: table.requestedTableInvariant != nil,
                      canCheck: self.model.isTrusted)
    }, isEditable: self.isEditable) { action in
      self.perform(action, selection)
    }
  }

  /// The commands for sorting by `column`: the rows of the sheet, and the cells of `selection` if
  /// it contains the column and several rows. A single whole column is no selection to be sorted,
  /// since this would tear the rows apart.
  private func sortMenu(for column: Int, _ selection: GridSelection) -> SortMenu {
    let selected = selection.adjusted(to: self.mergedAreas).styleArea
    let isSelection = selected.rows?.count ?? 2 > 1 && selected.columns?.contains(column) ?? true &&
      (selection.kind != .columns || selected.columns?.count ?? 0 > 1) && selection.kind != .sheet
    return SortMenu(column: column, selection: isSelection ? selected : nil, areas: { selection in
      let areas = [StyleArea(columns: nil, rows: nil)] + (selection.map { [$0] } ?? [])
      let found = areas.compactMap { self.model.sortArea(in: $0, ofSheet: self.sheet.id) }
      return found.count == 2 && found[0] == found[1] ? [found[0]] : found
    }, perform: self.sort)
  }

  // MARK: - Hidden columns and rows

  #if os(macOS)
  /// The size of the area that can be clicked
  private static let markerSize: CGFloat = 16
  #else
  private static let markerSize: CGFloat = 28
  #endif

  private func canHide(_ kind: GridSelection.Kind, _ indices: ClosedRange<Int>) -> Bool {
    return kind == .columns ? self.sheet.layout.canHide(columns: indices) :
      self.sheet.layout.canHide(rows: indices)
  }

  private func unhideItems(_ selection: GridSelection) -> [GridSelection.UnhideItem] {
    let layout = self.sheet.layout
    return selection.kind == .columns ?
      selection.unhideItems(layout.hiddenColumns, count: layout.columnCount) :
      selection.unhideItems(self.sheet.ownHiddenRows, count: layout.rowCount)
  }

  /// Is the marker of hidden columns or rows among the frozen names? If all frozen ones are hidden,
  /// there is no room.
  private func hasFrozenMarker(_ kind: GridSelection.Kind,
                               _ range: ClosedRange<Int>,
                               _ viewport: GridViewport) -> Bool {
    return kind == .columns ?
      range.lowerBound < viewport.frozenColumns && viewport.frozenSize.width > 0 :
      range.lowerBound < viewport.frozenRows && viewport.frozenSize.height > 0
  }

  /// Returns what is hidden between the names of `visible` and next to them.
  private func hiddenRanges(_ kind: GridSelection.Kind,
                            _ visible: ClosedRange<Int>,
                            _ viewport: GridViewport) -> [ClosedRange<Int>] {
    let axis = kind == .columns ? viewport.geometry.columns : viewport.geometry.rows
    let frozen = kind == .columns ? viewport.frozenColumns : viewport.frozenRows
    // The markers are not for rows that filters hide
    let own = kind == .columns ? axis.hidden : self.sheet.ownHiddenRows
    return axis.hidden.ranges(touching: (visible.lowerBound - 1)...(visible.upperBound + 1))
      .compactMap { hidden in
        let ranges = own.ranges(touching: hidden)
        guard let first = ranges.first, let last = ranges.last else {
          return nil
        }
        return max(first.lowerBound, hidden.lowerBound)...min(last.upperBound, hidden.upperBound)
      }
      .filter {
        self.hasFrozenMarker(kind, $0, viewport) == (visible.lowerBound < frozen)
      }
  }

  /// Returns where the marker of hidden columns or rows starts, as an offset in the sheet. It is
  /// centered on the border between the names. At the edge of the frozen ones, it is beside the
  /// slider, and at the end of the sheet before the button for adding.
  private func markerOffset(_ kind: GridSelection.Kind,
                            _ range: ClosedRange<Int>,
                            _ viewport: GridViewport) -> CGFloat {
    let axis = kind == .columns ? viewport.geometry.columns : viewport.geometry.rows
    let edge = kind == .columns ? viewport.frozenSize.width : viewport.frozenSize.height
    let border = axis.offset(of: range.upperBound + 1)
    if abs(border - edge) < 0.5 {
      return self.hasFrozenMarker(kind, range, viewport) ?
        border - SheetGrid.sliderInset - SheetGrid.markerSize :
        border - SheetGrid.sliderInset + SheetGrid.sliderSize
    }
    return border - (range.upperBound == axis.count - 1 ? SheetGrid.markerSize :
                       SheetGrid.markerSize / 2)
  }

  /// The marker shows where columns or rows are hidden. A click shows them again. Since it covers
  /// the border between two names, dragging it changes the size of the column or row before it.
  private func hiddenMarker(_ kind: GridSelection.Kind,
                            _ range: ClosedRange<Int>,
                            _ viewport: GridViewport) -> some View {
    let isColumn = kind == .columns
    let axis = isColumn ? viewport.geometry.columns : viewport.geometry.rows
    let title = "Unhide \(GridSelection.title(kind, range))"
    let active = isColumn ? self.selection.active.column : self.selection.active.row
    let previous = axis.hidden.lastOutside(upTo: range.lowerBound - 1)
    let drag = self.resizeDrag(kind, previous ?? 0, size: axis.size(of: previous ?? 0),
                               minimumDistance: 3)
    let tap = TapGesture().onEnded {
      self.setHidden(kind, range, false)
    }
    return HiddenMarker(isColumn: isColumn, isActive: range.contains(active))
      .frame(width: SheetGrid.markerSize,
             height: isColumn ? SheetGrid.headerHeight : SheetGrid.markerSize)
      .contentShape(Rectangle())
      .highPriorityGesture(drag.exclusively(before: tap),
                           including: previous == nil ? .subviews : .all)
      // Before the first column or row, there is nothing to resize
      .highPriorityGesture(tap, including: previous == nil ? .all : .subviews)
      .contextMenu {
        Button(title) {
          self.setHidden(kind, range, false)
        }
      }
      .help(title)
      .allowsHitTesting(self.canChange)
      .accessibilityElement()
      .accessibilityLabel(title)
      .accessibilityAddTraits(.isButton)
      .accessibilityAction {
        if self.canChange {
          self.setHidden(kind, range, false)
        }
      }
  }

  // MARK: - Resizing

  /// A drag of the border between two names
  private struct Resizing {
    let kind: GridSelection.Kind
    let index: Int
    /// Identifies the drag, since it can also end without a notice
    let location: CGPoint
    /// The size when the drag started
    let start: CGFloat
    var size: Double
  }

  #if os(macOS)
  private static let resizeHandleSize: CGFloat = 8
  #else
  private static let resizeHandleSize: CGFloat = 28
  #endif

  /// On iOS, the handle of a row is high. So it only covers the right half of the number, and
  /// dragging the other half moves the row.
  private var rowHandleWidth: CGFloat {
    #if os(macOS)
    return self.rowHeaderWidth
    #else
    return self.rowHeaderWidth / 2
    #endif
  }

  /// How far a handle starts before the border. The slider for freezing is on the border of the
  /// last frozen column or row and covers the end of its handle. If the handle was completely
  /// before the slider, it would be in the middle of a row, where users click to select it.
  private func resizeHandleInset(isLastFrozen: Bool) -> CGFloat {
    return isLastFrozen ? SheetGrid.resizeHandleSize : SheetGrid.resizeHandleSize / 2
  }

  /// A handle is on top of the names. On iOS, where it has to be large, only the last selected
  /// column or row has one, so that the others can still be tapped.
  private func hasResizeHandle(_ kind: GridSelection.Kind, _ index: Int) -> Bool {
    #if os(macOS)
    return self.isEditable
    #else
    let indices = kind == .columns ? self.selection.columns : self.selection.rows
    return self.isEditable && self.selection.kind == kind && index == indices.flatMap {
      (kind == .columns ? self.sheet.layout.hiddenColumns : self.sheet.layout.hiddenRows)
        .lastOutside(upTo: $0.upperBound)
    }
    #endif
  }

  /// The drag that changes the size of a column or row
  private func resizeDrag(_ kind: GridSelection.Kind,
                          _ index: Int,
                          size: CGFloat,
                          minimumDistance: CGFloat) -> some Gesture {
    let isColumn = kind == .columns
    let drag = DragGesture(minimumDistance: minimumDistance, coordinateSpace: .global)
    return drag.onChanged { drag in
      let change = isColumn ? drag.translation.width : drag.translation.height
      let isSameDrag = self.resizing.map {
        $0.kind == kind && $0.index == index && $0.location == drag.startLocation
      } ?? false
      guard isSameDrag || abs(change) >= 2 else {
        self.resizing = nil
        return
      }
      var resizing = self.resizing
      if !isSameDrag {
        resizing = Resizing(kind: kind, index: index, location: drag.startLocation, start: size,
                            size: size)
      }
      if let start = resizing?.start {
        // Something has to remain that the user can drag again
        resizing?.size = max(isColumn ? 12 : 8, (start + change).rounded())
      }
      self.resizing = resizing
    }.onEnded { _ in
      if let resizing = self.resizing {
        self.resize(kind, Dictionary(uniqueKeysWithValues: self.resizedIndices(kind, index).map {
          ($0, resizing.size)
        }))
      }
      self.resizing = nil
    }
  }

  private func resizeHandle(_ kind: GridSelection.Kind,
                            _ index: Int,
                            size: CGFloat) -> some View {
    let isColumn = kind == .columns
    let width = isColumn ? SheetGrid.resizeHandleSize : self.rowHandleWidth
    let height = isColumn ? SheetGrid.headerHeight : SheetGrid.resizeHandleSize
    // It starts immediately, since a single tap must not reach the names below the handle: it would
    // change the selection, which may contain several columns
    let drag = self.resizeDrag(kind, index, size: size, minimumDistance: 0)
    let taps = TapGesture(count: 2).onEnded {
      if isColumn {
        self.fitColumns(Set(self.resizedIndices(kind, index)))
      } else {
        self.setAutomaticHeight(true, self.resizedIndices(kind, index))
      }
    }
    return ResizeHandle(isColumn: isColumn,
                        isDragged: self.resizing.map { $0.kind == kind && $0.index == index } ??
                          false)
      .frame(width: width, height: height)
      .highPriorityGesture(drag.simultaneously(with: taps))
      .accessibilityHidden(true)
  }

  /// If the column or row belongs to a selection of whole ones, all visible ones of them change.
  private func resizedIndices(_ kind: GridSelection.Kind, _ index: Int) -> [Int] {
    let indices = kind == .columns ? self.selection.columns : self.selection.rows
    if self.selection.kind == kind, let indices, indices.contains(index) {
      let layout = self.sheet.layout
      return (kind == .columns ? layout.hiddenColumns : layout.hiddenRows).outside(in: indices)
    }
    return [index]
  }

  /// Makes rows follow their content, or fixes them at their current height.
  private func setAutomaticHeight(_ isAutomatic: Bool, _ rows: [Int]) {
    let axis = self.viewport.geometry.rows
    self.setAutomaticHeight(isAutomatic, Dictionary(uniqueKeysWithValues: rows.map {
      ($0, Double(axis.size(of: $0)))
    }))
  }

  /// Fits columns to the content of their cells. Empty ones get the default width. Cells that are
  /// merged across several columns do not count.
  private func fitColumns(_ columns: Set<Int>) {
    let settings = self.model.workbook.settings
    var widths: [Int: Double?] = [:]
    for column in columns {
      widths.updateValue(nil, forKey: column)
    }
    for (pos, cell) in self.sheet.cells where cell.content != nil {
      let merged = self.mergedAreas[pos]
      guard columns.contains(pos.column), merged.map({ $0.first == pos }) ?? true,
            merged?.columns.count ?? 1 == 1 else {
        continue
      }
      let style = self.sheet.value.effectiveStyle(at: pos, workbookStyle: settings.style)
      let old = widths[pos.column].flatMap { $0 } ?? 0
      let width: Double
      if style.wrap ?? false {
        // Such text fits into any width, so the column does not become smaller than it is
        width = self.sheet.layout.columnWidths[pos.column] ?? GridGeometry.defaultColumnWidth
      } else {
        width = CellText(self.model.state(of: pos, sheet: self.sheet.id), style: style,
                         locale: settings.locale).width
      }
      widths.updateValue(max(old, width), forKey: pos.column)
    }
    self.resize(.columns, widths)
  }

  // MARK: - Freezing

  /// A drag of one of the two sliders
  private struct Freezing: Equatable {
    let kind: GridSelection.Kind
    let count: Int
  }

  #if os(macOS)
  private static let sliderSize: CGFloat = 8
  /// How far the area for dragging starts before the edge, on which the slider is centered
  private static let sliderInset: CGFloat = 3
  #else
  private static let sliderSize: CGFloat = 28
  /// Most of the area is behind the edge, so that there is room for the handle that changes the
  /// size of the last frozen column or row
  private static let sliderInset: CGFloat = 8
  #endif

  /// Returns the number of columns or rows that are frozen in the document. If they do not fit,
  /// fewer of them are fixed.
  private func frozenCount(_ kind: GridSelection.Kind) -> Int {
    return kind == .columns ? self.sheet.layout.frozenColumns : self.sheet.layout.frozenRows
  }

  /// The lines at the edges of the frozen cells, and the sliders that move them
  private func edges(_ viewport: GridViewport) -> some View {
    ZStack(alignment: .topLeading) {
      Color.clear
        .allowsHitTesting(false)
      self.edge(.rows, viewport)
      self.edge(.columns, viewport)
      self.movedNames(viewport)
      if self.isEditable {
        self.slider(.rows, viewport)
        self.slider(.columns, viewport)
      }
    }
    .clipped()
  }

  @ViewBuilder
  private func edge(_ kind: GridSelection.Kind, _ viewport: GridViewport) -> some View {
    let isColumn = kind == .columns
    let header = isColumn ? self.rowHeaderWidth : SheetGrid.headerHeight
    let size = isColumn ? viewport.frozenSize.width : viewport.frozenSize.height
    if (isColumn ? viewport.frozenColumns : viewport.frozenRows) > 0 {
      self.line(isColumn: isColumn, at: header + size, width: 1, .gray)
    }
    if let freezing = self.freezing, freezing.kind == kind {
      let axis = isColumn ? viewport.geometry.columns : viewport.geometry.rows
      self.line(isColumn: isColumn, at: header + axis.offset(of: freezing.count), width: 2, .tint)
    }
  }

  private func line(isColumn: Bool,
                    at offset: CGFloat,
                    width: CGFloat,
                    _ style: some ShapeStyle) -> some View {
    Rectangle()
      .fill(style)
      .frame(width: isColumn ? width : nil, height: isColumn ? nil : width)
      .offset(x: isColumn ? offset - width / 2 : 0, y: isColumn ? 0 : offset - width / 2)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }

  private func slider(_ kind: GridSelection.Kind, _ viewport: GridViewport) -> some View {
    let isColumn = kind == .columns
    let axis = isColumn ? viewport.geometry.columns : viewport.geometry.rows
    let fixed = isColumn ? viewport.frozenColumns : viewport.frozenRows
    let length = isColumn ? self.visible.width : self.visible.height
    let edge = axis.offset(of: fixed)
    let dragged = self.freezing.flatMap { $0.kind == kind ? $0.count : nil }
    let count = dragged ?? fixed
    let inset = SheetGrid.sliderInset
    let offset = (isColumn ? self.rowHeaderWidth : SheetGrid.headerHeight) +
      axis.offset(of: count) - inset
    func newCount(_ drag: DragGesture.Value) -> Int {
      let change = isColumn ? drag.translation.width : drag.translation.height
      return axis.frozenCount(axis.count(closestTo: edge + change), in: length)
    }
    let drag = DragGesture(minimumDistance: 2, coordinateSpace: .global)
      .updating(self.$freezing) { drag, freezing, _ in
        freezing = Freezing(kind: kind, count: newCount(drag))
      }
      .onChanged { _ in
        // The frozen cells are the first ones, so these have to be visible
        if (isColumn ? self.visible.minX : self.visible.minY) > 0 {
          self.scrollPosition.scrollTo(point: CGPoint(x: isColumn ? 0 : self.visible.minX,
                                                      y: isColumn ? self.visible.minY : 0))
        }
      }
      .onEnded { drag in
        let count = newCount(drag)
        // Dragging it back to where it was keeps the columns and rows that do not fit
        if count != fixed {
          self.freeze(kind, count)
        }
      }
    // The slider covers names, which can still be selected
    let tap = SpatialTapGesture().onEnded { tap in
      let distance = (isColumn ? tap.location.x : tap.location.y) - inset
      if fixed == 0 && distance < 0 {
        self.select(GridSelection(self.selection.active, .sheet), false)
      } else {
        self.tap(at: CGPoint(x: isColumn ? edge + distance : 0, y: isColumn ? 0 : edge + distance),
                 kind, viewport)
      }
    }
    return FreezeSlider(isColumn: isColumn, inset: inset, isDragged: dragged != nil)
      .frame(width: isColumn ? SheetGrid.sliderSize : self.rowHeaderWidth,
             height: isColumn ? SheetGrid.headerHeight : SheetGrid.sliderSize)
      .gesture(drag.exclusively(before: tap))
      .offset(x: isColumn ? offset : 0, y: isColumn ? 0 : offset)
      .accessibilityElement()
      .accessibilityLabel(isColumn ? "Frozen Columns" : "Frozen Rows")
      .accessibilityValue("\(fixed)")
      .accessibilityAdjustableAction { direction in
        // A step freezes or unfreezes a visible column or row
        let next = direction == .increment ? axis.firstVisible(from: fixed) + 1 :
          axis.hidden.lastOutside(upTo: fixed - 1) ?? 0
        let count = axis.frozenCount(next, in: length)
        if count != fixed {
          self.freeze(kind, count)
        }
      }
  }

  // MARK: - Moving

  /// A drag of the names of the selected columns or rows
  private struct Moving {
    let kind: GridSelection.Kind
    let indices: ClosedRange<Int>
    /// Identifies the drag, since it can also end without a notice
    let start: CGPoint
    /// How far the pointer is behind the start of the first column or row
    let distance: CGFloat
    /// Where the pointer is in the view, along the names
    var location: CGFloat
    /// Has the user pressed Escape? The drag goes on until the mouse button is released.
    var isCancelled = false
  }

  /// How close to the edge of the view the pointer has to be for scrolling
  private static let scrollMargin: CGFloat = 24

  private var isMoving: Bool {
    return self.moving.map { !$0.isCancelled } ?? false
  }

  /// Does the user drag something that has to scroll the grid?
  private var isDragging: Bool {
    #if os(macOS)
    return self.isMoving || self.isFilling || self.isResizingTable
    #else
    return self.isMoving || self.isResizingTable
    #endif
  }

  /// Is this column or row a selected one, and is there another place for the selection?
  private func canMove(_ header: GridSelection) -> Bool {
    let layout = self.sheet.layout
    let count = header.kind == .columns ? layout.columnCount : layout.rowCount
    return self.canChange && !self.isInserting && self.isSelected(header) &&
      self.selection.indices.map { $0.count < count && $0.upperBound < count } ?? false
  }

  /// Returns the move by one place for VoiceOver. It is about all selected columns or rows if the
  /// one of `header` is selected.
  private func step(_ header: GridSelection, forward: Bool) -> IndexMove? {
    let selection = self.isSelected(header) ? self.selection : header
    let geometry = self.viewport.geometry
    let axis = header.kind == .columns ? geometry.columns : geometry.rows
    guard self.canChange, let indices = selection.indices, indices.upperBound < axis.count,
          let target = axis.target(moving: indices, forward: forward) else {
      return nil
    }
    return IndexMove(isColumns: header.kind == .columns, indices: indices, target: target)
  }

  /// Handles a drag that moves the selected columns or rows. Returns false if it does not start at
  /// the name of one of them.
  private func dragNames(_ drag: DragGesture.Value,
                         _ kind: GridSelection.Kind,
                         _ viewport: GridViewport) -> Bool {
    guard kind == .columns || kind == .rows else {
      return false
    }
    let isColumn = kind == .columns
    let location = isColumn ? drag.location.x : drag.location.y
    if self.moving?.start == drag.startLocation {
      self.moving?.location = location
      return true
    }
    self.moving = nil
    let header = GridSelection(self.position(at: drag.startLocation, kind, viewport), kind)
    guard !SheetGrid.isExtending, self.canMove(header), let indices = self.selection.indices,
          SheetGrid.isInside(viewport.point(at: drag.startLocation), kind, viewport) else {
      return false
    }
    let axis = isColumn ? viewport.geometry.columns : viewport.geometry.rows
    let point = viewport.point(at: drag.startLocation)
    self.moving = Moving(kind: kind, indices: indices, start: drag.startLocation,
                         distance: (isColumn ? point.x : point.y) -
                           axis.offset(of: indices.lowerBound), location: location)
    return true
  }

  private func dropNames(_ drag: DragGesture.Value) {
    if let moving = self.moving, moving.start == drag.startLocation, !moving.isCancelled,
       let target = self.target(of: moving, self.viewport) {
      self.move(IndexMove(isColumns: moving.kind == .columns, indices: moving.indices,
                          target: target))
    }
    self.moving = nil
  }

  /// Returns the column or row before which the moved ones are inserted, or nil if nothing changes.
  private func target(of moving: Moving, _ viewport: GridViewport) -> Int? {
    let isColumn = moving.kind == .columns
    let length = isColumn ? self.visible.width : self.visible.height
    // Outside of the view, it is the last visible place
    let location = max(0, min(moving.location, length - 1))
    let point = viewport.point(at: CGPoint(x: isColumn ? location : 0, y: isColumn ? 0 : location))
    let axis = isColumn ? viewport.geometry.columns : viewport.geometry.rows
    return axis.target(moving: moving.indices, to: isColumn ? point.x : point.y)
  }

  /// Scrolls if the user drags names to the edge of the view.
  private func scrollWhileMoving() {
    guard let moving = self.moving else {
      return
    }
    let isColumn = moving.kind == .columns
    let offset = self.scrollOffset(isColumn: isColumn, moving.location,
                                   from: isColumn ? moving.start.x : moving.start.y)
    self.scroll(to: CGPoint(x: isColumn ? offset : self.visible.minX,
                            y: isColumn ? self.visible.minY : offset))
  }

  private func scroll(to point: CGPoint) {
    if point != self.visible.origin {
      self.scrollPosition.scrollTo(point: point)
    }
  }

  /// Returns the next offset in one direction if the user has dragged something from `start` to
  /// `location`. It is the current one unless this is close to the edge of the view.
  private func scrollOffset(isColumn: Bool,
                            _ location: CGFloat,
                            from start: CGFloat) -> CGFloat {
    let viewport = self.viewport
    let frozen = isColumn ? viewport.frozenSize.width : viewport.frozenSize.height
    let length = isColumn ? self.visible.width : self.visible.height
    let offset = isColumn ? self.visible.minX : self.visible.minY
    let end = (isColumn ? self.contentSize.width : self.contentSize.height) - length
    // A drag can start at the edge, so the direction matters, too
    if location > length - SheetGrid.scrollMargin && location > start {
      let distance = location - length + SheetGrid.scrollMargin
      return min(offset + min(16, 2 + distance / 4), max(offset, end))
    } else if location < frozen + SheetGrid.scrollMargin && location < start &&
                (frozen == 0 || location >= frozen) {
      let distance = frozen + SheetGrid.scrollMargin - location
      return max(offset - min(16, 2 + distance / 4), min(offset, 0))
    }
    return offset
  }

  /// The columns or rows that the user drags, and a line where they will be inserted
  @ViewBuilder
  private func movedNames(_ viewport: GridViewport) -> some View {
    if let moving = self.moving, !moving.isCancelled {
      let isColumn = moving.kind == .columns
      let axis = isColumn ? viewport.geometry.columns : viewport.geometry.rows
      let header = isColumn ? self.rowHeaderWidth : SheetGrid.headerHeight
      let length = isColumn ? self.visible.width : self.visible.height
      let size = axis.offset(of: moving.indices.upperBound + 1) -
        axis.offset(of: moving.indices.lowerBound)
      let start = max(0, moving.location - moving.distance)
      let end = min(length, moving.location - moving.distance + size)
      if start < end {
        Rectangle()
          .fill(.tint.opacity(0.2))
          .strokeBorder(.tint, lineWidth: 1)
          .overlay(alignment: .topLeading) {
            Text(GridSelection.title(moving.kind, moving.indices))
              .font(.caption.bold())
              .foregroundStyle(.white)
              .fixedSize()
              .padding(.horizontal, 6)
              .padding(.vertical, 2)
              .background(.tint, in: RoundedRectangle(cornerRadius: 4))
              .padding(2)
          }
          .frame(width: isColumn ? end - start : nil, height: isColumn ? nil : end - start)
          .offset(x: isColumn ? header + start : 0, y: isColumn ? 0 : header + start)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
      if let target = self.target(of: moving, viewport) {
        let frozen = isColumn ? viewport.frozenSize.width : viewport.frozenSize.height
        let offset = axis.offset(of: target)
        let scrolled = offset - (isColumn ? self.visible.minX : self.visible.minY)
        self.line(isColumn: isColumn,
                  at: header + (offset <= frozen ? offset : max(frozen, scrolled)), width: 4, .tint)
      }
    }
  }

  #if os(macOS)
  // MARK: - Filling

  /// A drag of the square at the corner of the selection. The locations are points of the view, so
  /// that the grid can scroll during the drag.
  private struct Filling {
    let source: CellArea
    /// Identifies the drag, since it can also end without a notice
    let id: CGPoint
    let start: CGPoint
    var location: CGPoint
    /// Is the Option key pressed?
    var mode: FillMode
    /// Has the user pressed Escape? The drag goes on until the mouse button is released.
    var isCancelled = false
  }

  /// The size of the square, and of the area around it that can be dragged
  private static let fillHandleSize: CGFloat = 7
  private static let fillHandleArea: CGFloat = 13

  private var isFilling: Bool {
    return self.filling.map { !$0.isCancelled } ?? false
  }

  private static var fillMode: FillMode {
    return NSEvent.modifierFlags.contains(.option) ? .opposite : .series
  }

  /// Returns which cells the drag is going to fill, or nil if there are none.
  private func fillPlan(_ viewport: GridViewport) -> FillPlan? {
    guard let filling = self.filling, !filling.isCancelled else {
      return nil
    }
    // Outside of the view, it is the last visible cell
    let location = CGPoint(x: max(0, min(filling.location.x, self.visible.width - 1)),
                           y: max(0, min(filling.location.y, self.visible.height - 1)))
    return viewport.geometry.fillPlan(from: filling.source, to: viewport.point(at: location))
  }

  /// Scrolls if the user drags the square to the edge of the view, and notices the Option key while
  /// the mouse does not move.
  private func updateFilling() {
    guard let filling = self.filling, !filling.isCancelled else {
      return
    }
    if filling.mode != SheetGrid.fillMode {
      self.filling?.mode = SheetGrid.fillMode
    }
    // Along the edge, the mouse does not move in an exact line
    let (x, y) = (filling.location.x - filling.start.x, filling.location.y - filling.start.y)
    self.scroll(to: CGPoint(
      x: abs(x) < 8 ? self.visible.minX :
        self.scrollOffset(isColumn: true, filling.location.x, from: filling.start.x),
      y: abs(y) < 8 ? self.visible.minY :
        self.scrollOffset(isColumn: false, filling.location.y, from: filling.start.y)))
  }

  private func dropFilling(_ drag: DragGesture.Value) {
    if let filling = self.filling, filling.id == drag.startLocation,
       let plan = self.fillPlan(self.viewport) {
      self.fill(plan, filling.mode)
    }
    self.filling = nil
  }

  /// The square at the corner of the selected cells. Dragging it fills the cells next to them, and
  /// a double-click the ones below, as far as the column beside them has content. If there are
  /// frozen cells, it is above them instead of in the scrolled content, like the handles on iOS.
  @ViewBuilder
  private func fillHandle(_ viewport: GridViewport) -> some View {
    if self.isEditable, self.editor == nil, self.formula == nil, self.selection.kind == .cells,
       let area = self.selection.area {
      let frame = viewport.geometry.frame(of: StyleArea(area))
      let isFrozen = !viewport.frozenParts.isEmpty
      let isFrozenColumn = area.columns.upperBound < viewport.frozenColumns
      let isFrozenRow = area.rows.upperBound < viewport.frozenRows
      // Where the corner is in the view
      let corner = CGPoint(x: frame.maxX - 1 - (isFrozenColumn ? 0 : self.visible.minX),
                           y: frame.maxY - 1 - (isFrozenRow ? 0 : self.visible.minY))
      let isCovered = !isFrozenColumn && corner.x < viewport.frozenSize.width ||
        !isFrozenRow && corner.y < viewport.frozenSize.height
      // Hidden cells have no size. The view has to stay until the end of a drag.
      let isVisible = !frame.isEmpty && !(isFrozen && isCovered)
      let origin = isFrozen ? .zero : self.visible.origin
      let size = SheetGrid.fillHandleArea
      let drag = DragGesture(minimumDistance: 2, coordinateSpace: .global).onChanged { drag in
        if self.filling?.id != drag.startLocation {
          self.filling = Filling(source: area, id: drag.startLocation, start: corner,
                                 location: corner, mode: SheetGrid.fillMode)
        }
        if let start = self.filling?.start {
          self.filling?.location = CGPoint(x: start.x + drag.translation.width,
                                           y: start.y + drag.translation.height)
        }
      }.onEnded { drag in
        self.dropFilling(drag)
      }
      // A gesture for two clicks would let the grid select a cell while it waits for the second one
      let click = TapGesture().onEnded {
        if NSApp.currentEvent?.clickCount == 2,
           let plan = self.model.fillPlan(below: area, ofSheet: self.sheet.id) {
          self.fill(plan, SheetGrid.fillMode)
        }
      }
      Rectangle()
        .fill(.tint)
        .stroke(.background, lineWidth: 1)
        .frame(width: SheetGrid.fillHandleSize, height: SheetGrid.fillHandleSize)
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .pointerStyle(.rectSelection)
        // A single click must not select the cell below the square
        .highPriorityGesture(drag.exclusively(before: click))
        .offset(x: corner.x + origin.x - size / 2, y: corner.y + origin.y - size / 2)
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(isVisible || self.isFilling)
        .accessibilityHidden(true)
    }
  }

  /// Shows which cells get filled.
  @ViewBuilder
  private func filledArea(_ area: CGRect, _ viewport: GridViewport) -> some View {
    if let plan = self.fillPlan(viewport) {
      let frame = viewport.geometry.frame(of: StyleArea(plan.target))
        .intersection(area.insetBy(dx: -8, dy: -8))
      if !frame.isEmpty && !self.visible.isEmpty {
        Rectangle()
          .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
          .background(.tint.opacity(0.08))
          .frame(width: frame.width, height: frame.height)
          .offset(x: frame.minX, y: frame.minY)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
  }

  /// Shows what the last filled cell will contain, next to the pointer and always inside the view.
  @ViewBuilder
  private func fillLabel(_ viewport: GridViewport) -> some View {
    if let filling = self.filling, let plan = self.fillPlan(viewport),
       let text = self.model.preview(of: plan, filling.mode, ofSheet: self.sheet.id) {
      let size = self.visible.size
      let x = max(0, min(filling.location.x, size.width))
      let y = max(0, min(filling.location.y, size.height))
      let (isRight, isBottom) = (x > size.width / 2, y > size.height / 2)
      Text(verbatim: text)
        .font(.caption)
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
        .overlay {
          RoundedRectangle(cornerRadius: 4)
            .strokeBorder(.separator)
        }
        .frame(maxWidth: 240, alignment: isRight ? .trailing : .leading)
        .frame(width: size.width, height: size.height,
               alignment: Alignment(horizontal: isRight ? .trailing : .leading,
                                    vertical: isBottom ? .bottom : .top))
        .offset(x: self.rowHeaderWidth + (isRight ? x - size.width - 12 : x + 16),
                y: SheetGrid.headerHeight + (isBottom ? y - size.height - 12 : y + 16))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }
  #endif

  // MARK: - Tables

  /// A drag of the corner of a table. The locations are points of the view, so that the grid can
  /// scroll during the drag.
  private struct TableResizing {
    let table: TableDefinition
    /// Identifies the drag, since it can also end without a notice
    let id: CGPoint
    let start: CGPoint
    var location: CGPoint
    /// Has the user pressed Escape? The drag goes on until the mouse button is released.
    var isCancelled = false
  }

  #if os(macOS)
  private static let tableHandleArea: CGFloat = 13
  #else
  private static let tableHandleArea: CGFloat = 32
  #endif

  private var isResizingTable: Bool {
    return self.resizingTable.map { !$0.isCancelled } ?? false
  }

  /// The table to which the active cell belongs
  private var activeTable: TableDefinition? {
    return self.sheet.value.table(at: self.selection.active)
  }

  /// Returns the cells that the table is going to have after the drag, or nil if they are the same.
  /// It keeps the names of its columns and at least one row for a record.
  private func resizedArea(_ viewport: GridViewport) -> CellArea? {
    guard let resizing = self.resizingTable, !resizing.isCancelled,
          let old = resizing.table.source.area, let firstRow = resizing.table.source.firstDataRow,
          self.sheet.tables.contains(where: { $0.id == resizing.table.id }) else {
      return nil
    }
    // Outside of the view, it is the last visible cell
    let point = viewport.point(at: CGPoint(
      x: max(0, min(resizing.location.x, self.visible.width - 1)),
      y: max(0, min(resizing.location.y, self.visible.height - 1))))
    let geometry = viewport.geometry
    let column = max(old.columns.lowerBound, geometry.columns.count(closestTo: point.x) - 1)
    let row = max(firstRow, geometry.rows.count(closestTo: point.y) - 1)
    let area = CellArea(columns: old.columns.lowerBound...column, rows: old.rows.lowerBound...row)
    return area == old ? nil : area
  }

  /// Scrolls if the user drags the corner of a table to the edge of the view.
  private func scrollWhileResizingTable() {
    guard let resizing = self.resizingTable, !resizing.isCancelled else {
      return
    }
    // Along the edge, the pointer does not move in an exact line
    let (location, start) = (resizing.location, resizing.start)
    self.scroll(to: CGPoint(
      x: abs(location.x - start.x) < 8 ? self.visible.minX :
        self.scrollOffset(isColumn: true, location.x, from: start.x),
      y: abs(location.y - start.y) < 8 ? self.visible.minY :
        self.scrollOffset(isColumn: false, location.y, from: start.y)))
  }

  /// The name of the table with the active cell, and the handle for changing its area. Like the
  /// square for filling cells, they are above the frozen cells if there are any.
  @ViewBuilder
  private func tableControls(_ viewport: GridViewport) -> some View {
    let isIdle = self.editor == nil && self.formula == nil && !self.isTypingFormula
    if isIdle, let table = self.resizingTable?.table ?? self.activeTable,
       let area = table.source.area {
      let frame = viewport.geometry.frame(of: StyleArea(area))
      let isFrozen = !viewport.frozenParts.isEmpty
      let origin = isFrozen ? CGPoint.zero : self.visible.origin
      if !frame.isEmpty {
        // At the top of the sheet, there is only room beside the table
        let isBeside = frame.minY < TableTag.height
        let tag = self.viewPoint(CGPoint(x: isBeside ? frame.maxX : frame.minX,
                                         y: isBeside ? frame.minY : frame.minY - TableTag.height),
                                 of: CellPosition(column: isBeside ? area.columns.upperBound :
                                                    area.columns.lowerBound,
                                                  row: area.rows.lowerBound), viewport)
        if !(isFrozen && tag.isCovered) {
          TableTag(name: table.name) {
            self.perform(.table(table.id, .show), self.selection)
          }
          .offset(x: tag.point.x + origin.x, y: tag.point.y + origin.y)
        }
        if self.isEditable {
          self.tableHandle(table, area, frame, viewport)
        }
      }
    }
  }

  /// Returns where a point at the edge of a cell is in the view, and whether frozen cells cover it.
  private func viewPoint(_ point: CGPoint,
                         of pos: CellPosition,
                         _ viewport: GridViewport) -> (point: CGPoint, isCovered: Bool) {
    let isFrozenColumn = pos.column < viewport.frozenColumns
    let isFrozenRow = pos.row < viewport.frozenRows
    let point = CGPoint(x: point.x - (isFrozenColumn ? 0 : self.visible.minX),
                        y: point.y - (isFrozenRow ? 0 : self.visible.minY))
    return (point, !isFrozenColumn && point.x < viewport.frozenSize.width ||
              !isFrozenRow && point.y < viewport.frozenSize.height)
  }

  private func tableHandle(_ table: TableDefinition,
                           _ area: CellArea,
                           _ frame: CGRect,
                           _ viewport: GridViewport) -> some View {
    let isFrozen = !viewport.frozenParts.isEmpty
    let last = CellPosition(column: area.columns.upperBound, row: area.rows.upperBound)
    let corner = self.viewPoint(CGPoint(x: frame.maxX - 1, y: frame.maxY - 1), of: last, viewport)
    // The selection has a handle of its own there
    let hasOther = self.selection.columns?.upperBound == last.column &&
      self.selection.rows?.upperBound == last.row
    let isVisible = !hasOther && !(isFrozen && corner.isCovered)
    let origin = isFrozen ? CGPoint.zero : self.visible.origin
    let size = SheetGrid.tableHandleArea
    return TableHandle()
      .frame(width: size, height: size)
      .contentShape(Rectangle())
      #if os(macOS)
      .pointerStyle(.frameResize(position: .bottomTrailing))
      #endif
      .highPriorityGesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
        .onChanged { drag in
          if self.resizingTable?.id != drag.startLocation {
            self.resizingTable = TableResizing(table: table, id: drag.startLocation,
                                               start: corner.point, location: corner.point)
          }
          if let start = self.resizingTable?.start {
            self.resizingTable?.location = CGPoint(x: start.x + drag.translation.width,
                                                   y: start.y + drag.translation.height)
          }
        }
        .onEnded { drag in
          if let resizing = self.resizingTable, resizing.id == drag.startLocation,
             let area = self.resizedArea(self.viewport) {
            self.perform(.table(resizing.table.id, .resize(area)), self.selection)
          }
          self.resizingTable = nil
        })
      .offset(x: corner.point.x + origin.x - size / 2, y: corner.point.y + origin.y - size / 2)
      .opacity(isVisible ? 1 : 0)
      .allowsHitTesting(isVisible || self.isResizingTable)
      .accessibilityHidden(true)
  }

  /// Shows which cells the table is going to have.
  @ViewBuilder
  private func resizedTable(_ area: CGRect, _ viewport: GridViewport) -> some View {
    if let cells = self.resizedArea(viewport) {
      let frame = viewport.geometry.frame(of: StyleArea(cells))
        .intersection(area.insetBy(dx: -8, dy: -8))
      if !frame.isEmpty && !self.visible.isEmpty {
        Rectangle()
          .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
          .frame(width: frame.width, height: frame.height)
          .offset(x: frame.minX, y: frame.minY)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
  }

  // MARK: - Selecting

  /// Selects cells, or whole columns or rows if this is the gesture of their names. Dragging
  /// extends the selection on macOS; on iOS, it scrolls.
  private func selecting(_ kind: GridSelection.Kind, _ viewport: GridViewport) -> some Gesture {
    let tap = SpatialTapGesture().onEnded { tap in
      self.tap(at: tap.location, kind, viewport)
    }
    #if os(macOS)
    let drag = DragGesture(minimumDistance: 3).onChanged { drag in
      if self.dragStart == nil && self.dragNames(drag, kind, viewport) {
        return
      }
      let extended = SheetGrid.isExtending ? self.extensibleSelection?.start : nil
      let start = self.dragStart ?? extended ??
        self.position(at: drag.startLocation, kind, viewport)
      self.dragStart = start
      let pos = self.position(at: drag.location, kind, viewport)
      self.extend(GridSelection(start, kind).extended(to: pos))
    }.onEnded { drag in
      self.dragStart = nil
      self.dropNames(drag)
    }
    return drag.exclusively(before: tap)
    #else
    return tap
    #endif
  }

  /// The gesture of the names of columns or rows. Dragging selected ones moves them.
  private func namesGesture(_ kind: GridSelection.Kind,
                            _ viewport: GridViewport) -> some Gesture {
    #if os(macOS)
    return self.selecting(kind, viewport)
    #else
    let drag = DragGesture(minimumDistance: 6).onChanged { drag in
      _ = self.dragNames(drag, kind, viewport)
    }.onEnded { drag in
      self.dropNames(drag)
    }
    return drag.exclusively(before: self.selecting(kind, viewport))
    #endif
  }

  private func tap(at location: CGPoint,
                   _ kind: GridSelection.Kind,
                   _ viewport: GridViewport) {
    let point = kind == .cells ? viewport.point(atContent: location) : viewport.point(at: location)
    guard SheetGrid.isInside(point, kind, viewport) else {
      return
    }
    let pos = self.position(at: location, kind, viewport)
    if SheetGrid.isExtending, let start = self.extensibleSelection?.start {
      self.select(GridSelection(start, kind).extended(to: pos), false)
    } else if self.isInserting || kind == .cells &&
                (self.isTypingFormula || SheetGrid.isSelectingControls) {
      // While the user is typing a formula, buttons and checkboxes are normal cells
      self.select(GridSelection(pos, kind), false)
    } else if kind == .cells && self.useControl(at: pos, location, viewport) {
      return
    } else {
      let selection = GridSelection(pos, kind)
      // A second tap edits the cell
      let isSelected = selection.adjusted(to: self.mergedAreas).isEquivalent(to: self.selection)
      self.select(selection, kind == .cells && isSelected)
    }
  }

  /// Is the Shift key pressed, so that a click extends the selection?
  private static var isExtending: Bool {
    #if os(macOS)
    return NSEvent.modifierFlags.contains(.shift)
    #else
    return false
    #endif
  }

  // MARK: - Controls in cells

  /// Is the Option key pressed, so that a click selects a cell instead of using its control?
  private static var isSelectingControls: Bool {
    #if os(macOS)
    return NSEvent.modifierFlags.contains(.option)
    #else
    return false
    #endif
  }

  /// Can the user press the button in a cell? Nil if the cell has none. Of a merged cell, `pos` is
  /// the first one.
  private func buttonStatus(at pos: CellPosition) -> WorkbookModel.ButtonStatus? {
    let status = self.model.buttonStatus(at: pos, sheet: self.sheet.id)
    return status == nil || self.isEditable ? status : .unavailable
  }

  /// Handles a click on a cell with a control. Returns false if the click selects the cell, as it
  /// does for a button that cannot be used: the user can then see why in the formula bar.
  private func useControl(at pos: CellPosition,
                          _ location: CGPoint,
                          _ viewport: GridViewport) -> Bool {
    let pos = self.mergedAreas[pos]?.first ?? pos
    #if os(iOS)
    if self.holdEnd.timeIntervalSinceNow > -0.3 {
      // The finger was held to select the cell
      return true
    }
    #endif
    if self.isCheckbox(pos, at: location, viewport) {
      self.toggle(pos)
      return true
    }
    switch self.buttonStatus(at: pos) {
      case .ready:
        #if os(iOS)
        self.tappedButton = pos
        Task {
          try? await Task.sleep(for: .milliseconds(150))
          self.tappedButton = nil
        }
        #endif
        self.press(pos)
        return true
      case .busy:
        return true
      case .unavailable, nil:
        return false
    }
  }

  /// Is there a checkbox that the user can change at a location in the scrolled content? The rest
  /// of its cell only selects the cell.
  private func isCheckbox(_ pos: CellPosition,
                          at location: CGPoint,
                          _ viewport: GridViewport) -> Bool {
    guard self.isEditable,
          case .value = self.model.checkbox(at: pos, sheet: self.sheet.id) else {
      return false
    }
    let style = self.sheet.value.effectiveStyle(at: pos,
                                                workbookStyle: self.model.workbook.settings.style)
    let frame = self.frame(of: pos, viewport.geometry)
    return CheckboxFace.touchArea(in: frame, style: style)
      .contains(viewport.point(atContent: location))
  }

  private func isPressed(_ pos: CellPosition) -> Bool {
    #if os(macOS)
    return self.heldButton == pos
    #else
    return self.tappedButton == pos
    #endif
  }

  #if os(macOS)
  /// Finds the button on which the mouse is held down. A drag selects cells instead.
  private func holding(_ viewport: GridViewport) -> some Gesture {
    DragGesture(minimumDistance: 0).updating(self.$heldButton) { drag, held, _ in
      let pos = viewport.position(atContent: drag.startLocation)
      let button = self.mergedAreas[pos]?.first ?? pos
      let isClick = hypot(drag.translation.width, drag.translation.height) < 3 &&
        !SheetGrid.isExtending && !SheetGrid.isSelectingControls && !self.isInserting &&
        !self.isTypingFormula
      held = isClick && self.buttonStatus(at: button) == .ready ? button : nil
    }
  }
  #else
  /// Holding a finger on a button or checkbox selects its cell.
  private func holding(_ viewport: GridViewport) -> HoldGesture {
    return HoldGesture { location in
      guard !self.isInserting && !self.isTypingFormula else {
        return
      }
      let pos = viewport.position(atContent: location)
      let first = self.mergedAreas[pos]?.first ?? pos
      if self.buttonStatus(at: first) != nil || self.isCheckbox(first, at: location, viewport) {
        self.holdEnd = .distantFuture
        if !self.selection.contains(pos) {
          self.select(GridSelection(pos), false)
        }
      }
    } ended: {
      if self.holdEnd == .distantFuture {
        self.holdEnd = Date()
      }
    }
  }
  #endif

  private func extend(_ selection: GridSelection) {
    let old = self.extensibleSelection
    if !(old.map { selection.adjusted(to: self.mergedAreas).isEquivalent(to: $0) } ?? false) {
      self.select(selection, false)
    }
  }

  /// Is there a cell at a point of the sheet, or a column or row? Its end can be visible.
  private static func isInside(_ point: CGPoint,
                               _ kind: GridSelection.Kind,
                               _ viewport: GridViewport) -> Bool {
    let size = viewport.geometry.size
    return (kind == .rows || point.x < size.width) && (kind == .columns || point.y < size.height)
  }

  /// Returns the position for a location in the scrolled content or in the names of the columns or
  /// rows. Of a column or row, it is the first cell that is completely visible.
  private func position(at location: CGPoint,
                        _ kind: GridSelection.Kind,
                        _ viewport: GridViewport) -> CellPosition {
    switch kind {
      case .columns:
        return CellPosition(column: viewport.position(at: location).column, row: viewport.firstRow)
      case .rows:
        return CellPosition(column: viewport.firstColumn, row: viewport.position(at: location).row)
      case .cells, .sheet:
        return viewport.position(atContent: location)
    }
  }

  /// The selected cells in a part of the grid that shows `area`. Only what is visible is drawn,
  /// since whole columns can be long.
  @ViewBuilder
  private func selectedArea(_ area: CGRect, _ geometry: GridGeometry) -> some View {
    let frame = geometry.frame(of: self.selection)
      .intersection(area.insetBy(dx: -8, dy: -8))
    // Hidden cells have no size
    if !frame.isEmpty && !self.visible.isEmpty {
      let active = self.frame(of: self.selection.active, geometry).intersection(frame)
      ZStack {
        if !self.selection.isSingleCell {
          // The active cell keeps its color
          Path { path in
            path.addRect(CGRect(origin: .zero, size: frame.size))
            if !active.isNull {
              path.addRect(active.offsetBy(dx: -frame.minX, dy: -frame.minY))
            }
          }
          .fill(.tint.opacity(0.15), style: FillStyle(eoFill: true))
        }
        Rectangle()
          .strokeBorder(.tint, lineWidth: 2)
      }
      .frame(width: frame.width, height: frame.height)
      .offset(x: frame.minX, y: frame.minY)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }

  /// Returns the frame of a cell, which can be a merged one.
  private func frame(of pos: CellPosition, _ geometry: GridGeometry) -> CGRect {
    return geometry.frame(of: self.mergedAreas[pos].map { StyleArea($0) } ?? StyleArea(pos))
  }

  /// Shows which cells Paste is going to move.
  @ViewBuilder
  private func cutArea(_ area: CGRect, _ geometry: GridGeometry) -> some View {
    if let cut = self.model.cut, cut.sheet == self.sheet.id {
      let frame = geometry.frame(of: cut.area).intersection(area.insetBy(dx: -8, dy: -8))
      if !frame.isEmpty && !self.visible.isEmpty {
        ZStack {
          // The gaps have to be visible on top of the selection, too
          Rectangle()
            .strokeBorder(.background, lineWidth: 2)
          Rectangle()
            .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
        }
        .frame(width: frame.width, height: frame.height)
        .offset(x: frame.minX, y: frame.minY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      }
    }
  }

  #if os(iOS)
  /// Opens the menu of the selected cells after a long press
  @ViewBuilder
  private func menuArea(_ viewport: GridViewport) -> some View {
    ForEach(viewport.parts, id: \.self) { part in
      let frame = viewport.contentFrame(of: viewport.geometry.frame(of: self.selection), in: part)
      if !frame.isNull && !frame.isEmpty {
        Color.clear
          .contentShape(Rectangle())
          .frame(width: frame.width, height: frame.height)
          .contextMenu {
            self.menu(for: self.selection, cell: self.selection.active)
          }
          .offset(x: frame.minX, y: frame.minY)
          .accessibilityHidden(true)
      }
    }
  }

  /// A drag of a handle of the selection
  private struct HandleDrag {
    /// Identifies the drag, since it can also end without a notice
    let location: CGPoint
    /// The center of the cell at the handle when the drag started, as a point of the view, since
    /// the grid can scroll during the drag
    let center: CGPoint
  }

  /// The handles for changing where the selection starts and ends. If there are frozen cells, the
  /// handles are above them instead of in the scrolled content. They cannot move from one to the
  /// other, since this would end the drag.
  @ViewBuilder
  private func handles(_ viewport: GridViewport) -> some View {
    if let selection = self.extensibleSelection, selection.kind != .sheet {
      let (start, end) = SheetGrid.handleCells(of: selection)
      self.handle(of: selection.kind, at: start, opposite: end, viewport) { pos in
        GridSelection(pos, selection.kind).extended(to: selection.end)
      }
      self.handle(of: selection.kind, at: end, opposite: start, isEnd: true, viewport) { pos in
        selection.extended(to: pos)
      }
    }
  }

  /// The cells in the two corners with handles. With merged cells, they can be further apart than
  /// where the user has started and ended to select.
  private static func handleCells(
      of selection: GridSelection) -> (start: CellPosition, end: CellPosition) {
    var (start, end) = (selection.start, selection.end)
    if let columns = selection.columns {
      let isForward = start.column <= end.column
      start.column = isForward ? columns.lowerBound : columns.upperBound
      end.column = isForward ? columns.upperBound : columns.lowerBound
    }
    if let rows = selection.rows {
      let isForward = start.row <= end.row
      start.row = isForward ? rows.lowerBound : rows.upperBound
      end.row = isForward ? rows.upperBound : rows.lowerBound
    }
    return (start, end)
  }

  private func handle(of kind: GridSelection.Kind,
                      at pos: CellPosition,
                      opposite: CellPosition,
                      isEnd: Bool = false,
                      _ viewport: GridViewport,
                      moved: @escaping (CellPosition) -> GridSelection) -> some View {
    let frame = viewport.geometry.frame(of: pos)
    let isFrozen = !viewport.frozenParts.isEmpty
    // Where the cell is in the view. The handles of whole columns and rows are in the middle.
    let isFrozenColumn = kind != .rows && pos.column < viewport.frozenColumns
    let isFrozenRow = kind != .columns && pos.row < viewport.frozenRows
    let scrolled = CGPoint(x: isFrozenColumn ? 0 : self.visible.minX,
                           y: isFrozenRow ? 0 : self.visible.minY)
    // Of a single column or row, the start is at the left or top
    let isRight = pos.column == opposite.column ? isEnd : pos.column > opposite.column
    let isBottom = pos.row == opposite.row ? isEnd : pos.row > opposite.row
    let x = kind == .rows ? self.visible.midX : isRight ? frame.maxX : frame.minX
    let y = kind == .columns ? self.visible.midY :
      isBottom ? frame.maxY : frame.minY
    let isCovered = !isFrozenColumn && x - scrolled.x < viewport.frozenSize.width ||
      !isFrozenRow && y - scrolled.y < viewport.frozenSize.height
    let origin = isFrozen ? scrolled : .zero
    let size: CGFloat = 28
    return Circle()
      .fill(.tint)
      .stroke(.background, lineWidth: 2)
      .frame(width: 12, height: 12)
      .frame(width: size, height: size)
      .contentShape(Rectangle())
      .offset(x: max(x - origin.x, 6) - size / 2, y: max(y - origin.y, 6) - size / 2)
      .opacity(isFrozen && isCovered ? 0 : 1)
      .allowsHitTesting(!(isFrozen && isCovered))
      .highPriorityGesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
        .onChanged { drag in
          let start: HandleDrag
          if let handleDrag = self.handleDrag, handleDrag.location == drag.startLocation {
            start = handleDrag
          } else {
            start = HandleDrag(location: drag.startLocation,
                               center: CGPoint(x: frame.midX - scrolled.x,
                                               y: frame.midY - scrolled.y))
            self.handleDrag = start
          }
          let point = CGPoint(x: start.center.x + drag.translation.width,
                              y: start.center.y + drag.translation.height)
          self.extend(moved(viewport.position(at: point)))
        }
        .onEnded { _ in
          self.handleDrag = nil
        })
      .accessibilityHidden(true)
  }
  #endif

  // MARK: - Cells

  /// The content of the scroll view. It gets all clicks, drags and drops, also those on frozen
  /// cells, so that the grid can be scrolled everywhere.
  private func content(_ viewport: GridViewport) -> some View {
    let size = viewport.geometry.size
    // After the last cells, there is room next to the buttons for adding columns and rows
    let room = self.isEditable ? SheetGrid.addButtonSize : .zero
    return ZStack(alignment: .topLeading) {
      Color.clear
        .frame(width: size.width + room.width, height: size.height + room.height)
      Rectangle()
        .fill(.background)
        .frame(width: size.width, height: size.height)
      self.cells(.cells, viewport)
      #if os(macOS)
      ContextMenuArea { location in
        let pos = viewport.position(at: location)
        // Behind the end of the sheet, the menu is about the selected cells
        let isSelected = self.selection.contains(pos) ||
          !SheetGrid.isInside(viewport.point(at: location), .cells, viewport)
        return self.menu(for: isSelected ? self.selection : GridSelection(pos),
                         cell: self.selection.contains(pos) || !isSelected ? pos :
                           self.selection.active)
      }
      .frame(width: self.visible.width, height: self.visible.height)
      .offset(x: self.visible.minX, y: self.visible.minY)
      .accessibilityHidden(true)
      if viewport.frozenParts.isEmpty {
        self.tableControls(viewport)
        self.fillHandle(viewport)
      }
      #else
      self.menuArea(viewport)
      if viewport.frozenParts.isEmpty {
        self.tableControls(viewport)
      }
      if self.hasHandles && viewport.frozenParts.isEmpty {
        self.handles(viewport)
      }
      #endif
    }
    .contentShape(Rectangle())
    .gesture(self.selecting(.cells, viewport))
    #if os(macOS)
    .simultaneousGesture(self.holding(viewport))
    #else
    .gesture(self.holding(viewport))
    #endif
    .onDrop(of: CellDrop.types,
            delegate: CellDrop(viewport: viewport, isEditable: self.canChange,
                               target: self.$dropTarget, drop: self.drop))
  }

  #if os(iOS)
  private var hasHandles: Bool {
    return self.isEditable || !self.selection.isSingleCell
  }
  #endif

  /// The frozen cells, which cover the scrolled ones
  private func frozenCells(_ viewport: GridViewport) -> some View {
    ZStack(alignment: .topLeading) {
      ForEach(viewport.frozenParts, id: \.self) { part in
        let frame = viewport.frame(of: part)
        let area = viewport.area(of: part)
        Color.clear
          .overlay(alignment: .topLeading) {
            self.cells(part, viewport)
              .offset(x: -area.minX, y: -area.minY)
          }
          .frame(width: frame.width, height: frame.height)
          .background(.background)
          .clipped()
          .offset(x: frame.minX, y: frame.minY)
      }
      .allowsHitTesting(false)
      if !viewport.frozenParts.isEmpty {
        self.tableControls(viewport)
      }
      #if os(iOS)
      if self.hasHandles && !viewport.frozenParts.isEmpty {
        self.handles(viewport)
      }
      #else
      if !viewport.frozenParts.isEmpty {
        self.fillHandle(viewport)
      }
      #endif
    }
  }

  /// The visible cells of a part of the grid, in coordinates of the sheet
  private func cells(_ part: GridViewport.Part, _ viewport: GridViewport) -> some View {
    let settings = self.model.workbook.settings
    let geometry = viewport.geometry
    let area = viewport.area(of: part)
    let columns = viewport.columns(of: part)
    let rows = viewport.rows(of: part)
    let visibleColumns = geometry.columns.hidden.outside(in: columns)
    let merged = self.mergedAreas.touching(StyleArea(columns: columns, rows: rows))
    return ZStack(alignment: .topLeading) {
      ForEach(geometry.rows.hidden.outside(in: rows), id: \.self) { row in
        ForEach(visibleColumns, id: \.self) { column in
          let pos = CellPosition(column: column, row: row)
          if merged[pos] == nil {
            self.cell(pos, name: pos.description, geometry.frame(of: pos), settings)
          }
        }
      }
      // Each has its full size, also where only some of its cells are visible. So the parts of the
      // grid fit together.
      ForEach(merged.areas, id: \.self) { area in
        let frame = geometry.frame(of: StyleArea(area))
        if !frame.isEmpty {
          self.cell(area.first, name: String(localized: "\(area.description), merged"), frame,
                    settings)
        }
      }
      BorderLayer(sheet: self.sheet, workbookStyle: settings.style, geometry: geometry,
                  columns: columns, rows: rows)
      if self.sheet.tables.contains(where: \.source.isRegion) {
        TableMarks(model: self.model, tables: self.sheet.tables, active: self.activeTable?.id,
                   geometry: geometry, area: area, rows: rows)
      }
      self.selectedArea(area, geometry)
      self.cutArea(area, geometry)
      self.referencedAreas(area, geometry)
      #if os(macOS)
      self.filledArea(area, viewport)
      #endif
      self.resizedTable(area, viewport)
      if let target = self.dropTarget {
        let frame = self.frame(of: target, geometry)
        Rectangle()
          .strokeBorder(.tint, lineWidth: 3)
          .frame(width: frame.width, height: frame.height)
          .offset(x: frame.minX, y: frame.minY)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
  }

  @ViewBuilder
  private func cell(_ pos: CellPosition,
                    name: String,
                    _ frame: CGRect,
                    _ settings: WorkbookSettings) -> some View {
    let status = self.buttonStatus(at: pos)
    let state = self.model.state(of: pos, sheet: self.sheet.id)
    // Only booleans can be checkboxes, so most cells need no further look
    let checkbox = state?.boolean == nil ? nil : self.model.checkbox(at: pos, sheet: self.sheet.id)
    let canToggle = self.isEditable && checkbox != nil && checkbox != .formula
    let view = CellView(name: name,
                        state: state,
                        status: self.model.status(of: pos, sheet: self.sheet.id),
                        style: self.sheet.value.effectiveStyle(at: pos,
                                                               workbookStyle: settings.style),
                        locale: settings.locale,
                        isSelected: self.selection.contains(pos),
                        isEnabled: checkbox == nil ? status == nil || status == .ready : canToggle,
                        isPressed: self.isPressed(pos),
                        highlight: self.finder.highlight(of: pos, sheet: self.sheet.id),
                        isCurrentMatch: self.selection.active == pos)
      .frame(width: frame.width, height: frame.height)
      .offset(x: frame.minX, y: frame.minY)
    if canToggle && !self.isTypingFormula {
      view
        .accessibilityAction {
          self.toggle(pos)
        }
    } else if status == nil {
      view
    } else {
      view
        .accessibilityAction {
          if status == .ready && !self.isTypingFormula {
            self.press(pos)
          }
        }
        .accessibilityAction(named: "Select Cell") {
          self.select(GridSelection(pos), false)
        }
    }
  }
}

#if os(macOS)
///
/// Tells when the user presses Escape during a drag, whichever view has the focus
///
@MainActor
private final class EscapeKeyMonitor {
  private var monitor: Any? = nil

  func start(_ action: @escaping () -> Void) {
    self.stop()
    self.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard event.keyCode == 53 else {
        return event
      }
      action()
      return nil
    }
  }

  func stop() {
    if let monitor = self.monitor {
      NSEvent.removeMonitor(monitor)
    }
    self.monitor = nil
  }
}
#endif

///
/// Finds the cell onto which files, images or an asset are dropped
///
private struct CellDrop: DropDelegate {
  static let types: [UTType] = [.lispSheetsAsset, .fileURL, .image]

  let viewport: GridViewport
  let isEditable: Bool
  @Binding var target: CellPosition?
  let drop: ([NSItemProvider], CellPosition) -> Void

  func validateDrop(info: DropInfo) -> Bool {
    return self.isEditable && info.hasItemsConforming(to: CellDrop.types)
  }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    let pos = self.viewport.position(atContent: info.location)
    if pos != self.target {
      self.target = pos
    }
    return DropProposal(operation: .copy)
  }

  func dropExited(info: DropInfo) {
    self.target = nil
  }

  func performDrop(info: DropInfo) -> Bool {
    self.target = nil
    self.drop(info.itemProviders(for: CellDrop.types),
              self.viewport.position(atContent: info.location))
    return true
  }
}

#if os(macOS)
///
/// Opens a menu that depends on where the user clicks. The modifier `contextMenu` cannot do this,
/// and one for each visible cell makes scrolling slower.
///
struct ContextMenuArea<Content: View>: NSViewRepresentable {

  final class MenuView: NSView {
    var content: ((CGPoint) -> Content)? = nil

    override var isFlipped: Bool {
      return true
    }

    /// All other events belong to the views below.
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let event = NSApp.currentEvent, event.type == .rightMouseDown ||
              event.type == .leftMouseDown && event.modifierFlags.contains(.control) else {
        return nil
      }
      return super.hitTest(point)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      return self.content.map {
        NSHostingMenu(rootView: $0(self.convert(event.locationInWindow, from: nil)))
      }
    }
  }

  let content: (CGPoint) -> Content

  func makeNSView(context: Context) -> MenuView {
    return MenuView()
  }

  func updateNSView(_ view: MenuView, context: Context) {
    view.content = self.content
  }
}
#endif

///
/// Shows where the user can drag the border between two names. On macOS, it is visible while the
/// pointer is over it.
///
struct ResizeHandle: View {
  let isColumn: Bool
  let isDragged: Bool

  #if os(macOS)
  @State private var isHovered = false
  #endif

  var body: some View {
    #if os(macOS)
    Rectangle()
      .fill(.tint)
      .frame(width: self.isColumn ? 3 : nil, height: self.isColumn ? nil : 3)
      .opacity(self.isHovered || self.isDragged ? 1 : 0)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle())
      // It needs the shape, since the line is not visible before
      .pointerStyle(self.isColumn ? .columnResize : .rowResize)
      .onHover { isHovered in
        self.isHovered = isHovered
      }
    #else
    Capsule()
      .fill(.tint)
      .frame(width: self.isColumn ? 4 : 20, height: self.isColumn ? 16 : 4)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle())
    #endif
  }
}

///
/// A button that looks like a header, and that shows when the pointer is over it and when it is
/// pressed
///
private struct HeaderButtonStyle: ButtonStyle {

  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    let isPressed = configuration.isPressed
    configuration.label
      .foregroundStyle(.tint)
      .opacity(isPressed ? 0.5 : 1)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background {
        Rectangle()
          .fill(.primary.opacity(isPressed ? 0.2 : self.isHovered ? 0.08 : 0))
      }
      .background(SheetGrid.headerFill)
      .border(.separator, width: 0.5)
      .contentShape(Rectangle())
      .onHover { isHovered in
        self.isHovered = isHovered
      }
      // It reacts to the click at once, and fades when the button is released
      .animation(isPressed ? nil : .easeOut(duration: 0.2), value: isPressed)
  }
}

///
/// Shows that columns or rows are hidden between two names
///
private struct HiddenMarker: View {
  let isColumn: Bool
  /// Is the active cell a hidden one?
  let isActive: Bool

  @State private var isHovered = false

  var body: some View {
    let isHighlighted = self.isHovered || self.isActive
    let shape = RoundedRectangle(cornerRadius: 4)
    Arrows()
      .fill(isHighlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
      .rotationEffect(self.isColumn ? .zero : .degrees(90))
      .frame(width: 10, height: 10)
      .frame(width: 14, height: 14)
      .background(isHighlighted ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: shape)
      // The border between the names must not be visible through it
      .background(.background, in: shape)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .onHover { isHovered in
        self.isHovered = isHovered
      }
  }

  /// Two triangles that point to the left and to the right
  private struct Arrows: Shape {
    nonisolated func path(in rect: CGRect) -> Path {
      return Path { path in
        for direction in [CGFloat(-1), 1] {
          let x = rect.midX + direction
          path.move(to: CGPoint(x: x, y: rect.minY + 1))
          path.addLine(to: CGPoint(x: x, y: rect.maxY - 1))
          path.addLine(to: CGPoint(x: x + direction * (rect.width / 2 - 1), y: rect.midY))
          path.closeSubpath()
        }
      }
    }
  }
}

///
/// Shows where the user can drag the edge of the frozen columns or rows
///
private struct FreezeSlider: View {
  let isColumn: Bool
  /// How far the view starts before the edge
  let inset: CGFloat
  let isDragged: Bool

  @State private var isHovered = false

  var body: some View {
    let isActive = self.isHovered || self.isDragged
    let start = self.inset - 2
    Capsule()
      .fill(isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
      // The line at the edge must not be visible through it
      .background(.background, in: Capsule())
      .frame(width: self.isColumn ? 4 : nil, height: self.isColumn ? nil : 4)
      .padding(self.isColumn ? .vertical : .horizontal, 2)
      .padding(self.isColumn ? .leading : .top, start)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .contentShape(Rectangle())
      #if os(macOS)
      .pointerStyle(self.isColumn ? .columnResize : .rowResize)
      #endif
      .onHover { isHovered in
        self.isHovered = isHovered
      }
  }
}

///
/// A single cell
///
private struct CellView: View {
  /// What VoiceOver calls the cell
  let name: String
  let state: CellState?
  let status: WorkbookModel.Status
  let style: CellStyle
  let locale: String?
  let isSelected: Bool
  /// Can the user use the control in the cell?
  let isEnabled: Bool
  let isPressed: Bool
  /// Has the find bar found the cell?
  let highlight: CellFinder.Highlight?
  /// Is it the one that the user is looking at, if it was found?
  let isCurrentMatch: Bool

  var body: some View {
    let text = CellText(self.state, style: self.style, locale: self.locale)
    let alignment = self.alignment(text.text)
    self.content(text, alignment)
      .font(self.font)
      .bold(self.style.bold ?? false)
      .italic(self.style.italic ?? false)
      .underline(self.style.underline ?? false)
      .strikethrough(self.style.strikethrough ?? false)
      .foregroundStyle(self.color)
      .lineLimit(self.style.wrap ?? false ? nil : 1)
      // The frame aligns the text as a whole, and this its lines
      .multilineTextAlignment(alignment.horizontal == .center ? .center :
                                alignment.horizontal == .trailing ? .trailing : .leading)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
      .background {
        self.highlightView
      }
      .background(self.style.background.map { Color($0) } ?? .clear)
      .overlay(alignment: .topLeading) {
        if self.state?.looksLikeValue ?? false {
          TextMarker()
        }
      }
      .clipped()
      .accessibilityElement()
      .accessibilityLabel(text.isButton ? text.text : self.name)
      .accessibilityValue(self.accessibilityValue(text))
      .accessibilityAddTraits(self.isSelected ? [.isButton, .isSelected] : .isButton)
      .accessibilityAddTraits(text.checkbox != nil ? .isToggle : [])
  }

  /// All found cells are yellow, and the current one is orange. If nothing can be replaced, there is
  /// only a frame.
  @ViewBuilder
  private var highlightView: some View {
    let color = self.isCurrentMatch ? Color.orange.opacity(0.7) : Color.yellow.opacity(0.45)
    switch self.highlight {
      case .content:
        color
      case .shownText:
        Rectangle()
          .strokeBorder(color, lineWidth: self.isCurrentMatch ? 5 : 3)
      case nil:
        EmptyView()
    }
  }

  private func accessibilityValue(_ text: CellText) -> String {
    if text.isButton {
      return self.name
    } else if let error = self.state?.error {
      return error
    } else if let isOn = text.checkbox {
      return isOn ? String(localized: "Checked") : String(localized: "Unchecked")
    } else if text.image != nil {
      return String(localized: "Image")
    } else if self.state?.looksLikeValue ?? false {
      return String(localized: "\(text.text), text")
    }
    return text.text
  }

  @ViewBuilder
  private func content(_ text: CellText, _ alignment: Alignment) -> some View {
    if let image = text.image {
      Image(decorative: image.image, scale: 1)
        .resizable()
        .interpolation(.high)
        .aspectRatio(image.size, contentMode: .fit)
        // It is not enlarged
        .frame(maxWidth: image.size.width, maxHeight: image.size.height, alignment: alignment)
        .opacity(self.status == .current ? 1 : 0.5)
        .padding(CellText.imagePadding)
    } else if text.isButton {
      ButtonFace(title: Text(verbatim: text.text), alignment: alignment,
                 color: self.state?.button?.color.map { Color($0) }, isEnabled: self.isEnabled,
                 isPressed: self.isPressed)
    } else if let isOn = text.checkbox {
      CheckboxFace(isOn: isOn, size: CheckboxFace.size(for: self.style),
                   isEnabled: self.isEnabled)
    } else if self.state?.error == nil && !(self.style.wrap ?? false),
              let lines = CellText.lines(of: text.text) {
      LinesLayout(alignment: alignment.horizontal) {
        ForEach(lines.indices, id: \.self) { index in
          // An empty line has the height of the others
          Text(verbatim: lines[index].isEmpty ? " " : lines[index])
        }
      }
      .padding(.horizontal, CellText.padding)
    } else {
      self.text(text.text)
        .padding(.horizontal, CellText.padding)
    }
  }

  private func text(_ text: String) -> Text {
    if self.state?.error != nil {
      return Text(verbatim: CellText.error)
    }
    if text.isEmpty && self.status != .current {
      return Text(self.status == .calculating ? "…" : "?")
    }
    return Text(verbatim: text)
  }

  private var color: AnyShapeStyle {
    if self.status != .current && self.state?.button == nil {
      return AnyShapeStyle(.secondary)
    } else if self.state?.error != nil {
      return AnyShapeStyle(.red)
    }
    return self.style.color.map { AnyShapeStyle(Color($0)) } ?? AnyShapeStyle(.primary)
  }

  private var font: Font {
    let size = self.style.size.map { CGFloat($0) } ?? CellText.defaultFontSize
    return self.style.font.map { .custom($0, size: size) } ?? .system(size: size)
  }

  private func alignment(_ text: String) -> Alignment {
    // Images are in the center, too, but they can be aligned
    let isPlaceholder = self.state?.image == nil && (self.state?.error != nil || text.isEmpty)
    let horizontal = isPlaceholder ? .center : CellText.alignment(of: self.state, self.style)
    switch self.style.valign {
      case .top:
        return Alignment(horizontal: horizontal, vertical: .top)
      case .bottom:
        return Alignment(horizontal: horizontal, vertical: .bottom)
      case .middle, nil:
        return Alignment(horizontal: horizontal, vertical: .center)
    }
  }
}

///
/// Puts lines below each other. If there is not enough space, the last ones are not visible.
///
private struct LinesLayout: Layout {
  let alignment: HorizontalAlignment

  func sizeThatFits(proposal: ProposedViewSize,
                    subviews: Subviews,
                    cache: inout ()) -> CGSize {
    let line = ProposedViewSize(width: proposal.width, height: nil)
    let sizes = subviews.map { $0.sizeThatFits(line) }
    let size = CGSize(width: sizes.map(\.width).max() ?? 0,
                      height: sizes.map(\.height).reduce(0, +))
    return CGSize(width: size.width, height: min(size.height, proposal.height ?? .infinity))
  }

  func placeSubviews(in bounds: CGRect,
                     proposal: ProposedViewSize,
                     subviews: Subviews,
                     cache: inout ()) {
    let line = ProposedViewSize(width: bounds.width, height: nil)
    var y = bounds.minY
    for subview in subviews {
      let size = subview.sizeThatFits(line)
      let space = bounds.width - size.width
      let x = self.alignment == .center ? space / 2 : self.alignment == .trailing ? space : 0
      subview.place(at: CGPoint(x: bounds.minX + x, y: y), proposal: line)
      y += size.height
    }
  }
}

///
/// The borders of the visible cells, and gray lines at the edges without a border. Two neighbors
/// share an edge, so its line is drawn once, half of it in each cell.
///
private struct BorderLayer: View {
  let sheet: SheetSnapshot
  let workbookStyle: CellStyle
  let geometry: GridGeometry
  let columns: ClosedRange<Int>
  let rows: ClosedRange<Int>

  @Environment(\.displayScale) private var displayScale

  var body: some View {
    let first = self.geometry.frame(of: CellPosition(column: self.columns.lowerBound,
                                                     row: self.rows.lowerBound))
    let last = self.geometry.frame(of: CellPosition(column: self.columns.upperBound,
                                                    row: self.rows.upperBound))
    let area = first.union(last)
    let merged = self.sheet.layout.mergedAreas.touching(StyleArea(columns: self.columns,
                                                                  rows: self.rows))
    Canvas { context, _ in
      context.translateBy(x: -area.minX, y: -area.minY)
      // Lines with the same style are filled together, since a transparent color, such as the
      // default one, would be darker where they overlap
      var lines: [CellBorders.Edge: Path] = [:]
      var grid = Path()
      let columns = self.geometry.columns.hidden.outside(in: self.columns)
      let rows = self.geometry.rows.hidden.outside(in: self.rows)
      for row in rows {
        for column in columns {
          let pos = CellPosition(column: column, row: row)
          let frame = self.geometry.frame(of: pos)
          let mergedArea = merged[pos]
          for side in CellBorders.Side.allCases {
            // The other sides belong to the cells before
            if side == .bottom || side == .right || side == .top && row == rows.first ||
                side == .left && column == columns.first {
              guard let edgePos = self.edgePosition(side, of: pos, in: mergedArea) else {
                continue
              }
              if let edge = self.border(side, at: edgePos) {
                lines[edge, default: Path()].addRect(self.line(side, of: frame, width: edge.width))
              } else {
                grid.addRect(self.gridLine(side, of: frame))
              }
            }
          }
        }
      }
      context.fill(grid, with: .style(.separator.opacity(0.5)))
      // The order must not depend on what is visible
      for (edge, path) in lines.sorted(by: { BorderLayer.isBelow($0.key, $1.key) }) {
        context.fill(path, with: edge.color.map { .color(Color($0)) } ?? .color(.primary))
      }
    }
    .frame(width: area.width, height: area.height)
    .offset(x: area.minX, y: area.minY)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  /// Returns the next visible cell at one side, or nil at the edge of the sheet.
  private func visibleNeighbor(_ side: CellBorders.Side, of pos: CellPosition) -> CellPosition? {
    let (columns, rows) = (self.geometry.columns, self.geometry.rows)
    var pos = pos
    switch side {
      case .left, .top:
        let previous = side == .left ? columns.hidden.lastOutside(upTo: pos.column - 1) :
          rows.hidden.lastOutside(upTo: pos.row - 1)
        guard let previous else {
          return nil
        }
        if side == .left {
          pos.column = previous
        } else {
          pos.row = previous
        }
      case .right:
        pos.column = columns.hidden.firstOutside(from: pos.column + 1)
      case .bottom:
        pos.row = rows.hidden.firstOutside(from: pos.row + 1)
    }
    return pos.column < columns.count && pos.row < rows.count ? pos : nil
  }

  /// Returns the cell that has the border at one side of a visible cell. In a merged cell, it is
  /// the one at the edge, which can be hidden. It is nil if the side is within the merged cell.
  private func edgePosition(_ side: CellBorders.Side,
                            of pos: CellPosition,
                            in merged: CellArea?) -> CellPosition? {
    guard let merged else {
      return pos
    }
    if let neighbor = self.visibleNeighbor(side, of: pos), merged.contains(neighbor) {
      return nil
    }
    var pos = pos
    switch side {
      case .left:
        pos.column = merged.columns.lowerBound
      case .right:
        pos.column = merged.columns.upperBound
      case .top:
        pos.row = merged.rows.lowerBound
      case .bottom:
        pos.row = merged.rows.upperBound
    }
    return pos
  }

  /// Returns the border at one side of a cell. If the next cell is hidden, it can also be the one
  /// of the visible cell behind it, since both are at the same place.
  private func border(_ side: CellBorders.Side, at pos: CellPosition) -> CellBorders.Edge? {
    if let edge = self.sheet.value.border(side, at: pos, workbookStyle: self.workbookStyle) {
      return edge
    }
    guard let neighbor = self.visibleNeighbor(side, of: pos), neighbor != pos.neighbor(at: side)
    else {
      return nil
    }
    return self.sheet.value.border(side.opposite, at: neighbor, workbookStyle: self.workbookStyle)
  }

  /// Where lines cross, the wider one is on top.
  private static func isBelow(_ edge: CellBorders.Edge, _ other: CellBorders.Edge) -> Bool {
    func order(_ edge: CellBorders.Edge) -> (Double, UInt8, UInt8, UInt8, UInt8) {
      let color = edge.color ?? StyleColor(red: 0, green: 0, blue: 0, alpha: 0)
      return (edge.width, color.alpha, color.red, color.green, color.blue)
    }
    return order(edge) < order(other)
  }

  /// Moves a coordinate to the next pixel, so that lines are sharp.
  private func aligned(_ coordinate: CGFloat) -> CGFloat {
    return (coordinate * self.displayScale).rounded() / self.displayScale
  }

  /// Returns the gray line at one side of a cell. At the top and left of the sheet, only half of it
  /// is visible, since the names have a line, too.
  private func gridLine(_ side: CellBorders.Side, of frame: CGRect) -> CGRect {
    switch side {
      case .top, .bottom:
        let y = self.aligned((side == .top ? frame.minY : frame.maxY) - 0.5)
        return CGRect(x: frame.minX, y: y, width: frame.width, height: 1)
      case .left, .right:
        let x = self.aligned((side == .left ? frame.minX : frame.maxX) - 0.5)
        return CGRect(x: x, y: frame.minY, width: 1, height: frame.height)
    }
  }

  /// Returns the line at one side of a cell. It is longer than the cell, so that corners are
  /// closed, and it does not leave the sheet at the top and left.
  private func line(_ side: CellBorders.Side, of frame: CGRect, width: CGFloat) -> CGRect {
    let half = width / 2
    func start(_ center: CGFloat) -> CGFloat {
      return max(0, self.aligned(center - half))
    }
    switch side {
      case .top, .bottom:
        return CGRect(x: frame.minX - half, y: start(side == .top ? frame.minY : frame.maxY),
                      width: frame.width + width, height: width)
      case .left, .right:
        return CGRect(x: start(side == .left ? frame.minX : frame.maxX), y: frame.minY - half,
                      width: width, height: frame.height + width)
    }
  }
}

extension Color {
  init(_ color: StyleColor) {
    self.init(.sRGB, red: Double(color.red) / 255, green: Double(color.green) / 255,
              blue: Double(color.blue) / 255, opacity: Double(color.alpha) / 255)
  }
}
