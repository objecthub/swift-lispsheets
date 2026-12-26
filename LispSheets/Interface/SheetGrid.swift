//
//  SheetGrid.swift
//  LispSheets
//

import LispKitCS
import SwiftUI
#if os(macOS)
import AppKit
#endif

///
/// The cells of a sheet with the names of the columns and rows. Only the visible cells have
/// views.
///
struct SheetGrid: View {
  let model: WorkbookModel
  let sheet: WorkbookSheet
  let selection: GridSelection
  let isEditable: Bool

  /// Called when the user selects cells, and with true if the user wants to edit the active one
  let select: (GridSelection, Bool) -> Void
  let change: (CSSheetChange) -> Void

  @State private var visible = CGRect.zero
  @State private var scrollPosition = ScrollPosition()
  #if os(macOS)
  /// The cell where the user has started to drag
  @State private var dragStart: CellPosition? = nil
  #else
  @State private var handleDrag: HandleDrag? = nil
  #endif
  @ScaledMetric private var rowHeaderWidth: CGFloat = 48

  private static let headerHeight: CGFloat = 24

  var body: some View {
    let geometry = GridGeometry(self.sheet, selection: self.selection.last)
    let columns = geometry.columns.indices(from: self.visible.minX, to: self.visible.maxX)
    let rows = geometry.rows.indices(from: self.visible.minY, to: self.visible.maxY)
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        Button {
          self.select(GridSelection(self.selection.active, .sheet), false)
        } label: {
          Rectangle()
            .fill(.bar)
        }
        .buttonStyle(.plain)
        .frame(width: self.rowHeaderWidth)
        .accessibilityLabel("Select All Cells")
        self.columnHeaders(columns, geometry)
      }
      .frame(height: SheetGrid.headerHeight)
      HStack(spacing: 0) {
        self.rowHeaders(rows, geometry)
          .frame(width: self.rowHeaderWidth)
        ScrollView([.horizontal, .vertical]) {
          self.cells(columns, rows, geometry)
        }
        .scrollPosition(self.$scrollPosition)
        .defaultScrollAnchor(.topLeading)
        .onScrollGeometryChange(for: CGRect.self) { scroll in
          scroll.visibleRect
        } action: { _, visible in
          self.visible = visible
        }
        // It would extend into the safe area, but the headers do not
        .clipped()
      }
    }
    .onChange(of: self.selection) { old, new in
      if let point = geometry.scrollPoint(from: old, to: new, in: self.visible) {
        self.scrollPosition.scrollTo(point: point)
      }
    }
  }

  // MARK: - Headers

  private func columnHeaders(_ columns: ClosedRange<Int>, _ geometry: GridGeometry) -> some View {
    let row = geometry.rows.firstIndex(startingAt: self.visible.minY)
    // The headers must not make the grid larger
    return Color.clear.overlay(alignment: .topLeading) {
      ZStack(alignment: .topLeading) {
        ForEach(columns, id: \.self) { column in
          let pos = CellPosition(column: column, row: row)
          self.header(CellPosition.columnName(column), selects: GridSelection(pos, .columns),
                      isSelected: self.selection.columns?.contains(column) ?? true,
                      insert: ("Insert Column Before", .insertColumns(at: column, count: 1)),
                      delete: ("Delete Column", .deleteColumns(at: column, count: 1)))
            .frame(width: geometry.columns.size(of: column), height: SheetGrid.headerHeight)
            .offset(x: geometry.columns.offset(of: column) - self.visible.minX)
        }
      }
    }
    .clipped()
    .contentShape(Rectangle())
    .gesture(self.selecting(.columns, geometry))
  }

  private func rowHeaders(_ rows: ClosedRange<Int>, _ geometry: GridGeometry) -> some View {
    let column = geometry.columns.firstIndex(startingAt: self.visible.minX)
    return Color.clear.overlay(alignment: .topLeading) {
      ZStack(alignment: .topLeading) {
        ForEach(rows, id: \.self) { row in
          let pos = CellPosition(column: column, row: row)
          self.header("\(row + 1)", selects: GridSelection(pos, .rows),
                      isSelected: self.selection.rows?.contains(row) ?? true,
                      insert: ("Insert Row Above", .insertRows(at: row, count: 1)),
                      delete: ("Delete Row", .deleteRows(at: row, count: 1)))
            .frame(width: self.rowHeaderWidth, height: geometry.rows.size(of: row))
            .offset(y: geometry.rows.offset(of: row) - self.visible.minY)
        }
      }
    }
    .clipped()
    .contentShape(Rectangle())
    .gesture(self.selecting(.rows, geometry))
  }

  private func header(_ name: String,
                      selects selection: GridSelection,
                      isSelected: Bool,
                      insert: (title: LocalizedStringKey, change: CSSheetChange),
                      delete: (title: LocalizedStringKey, change: CSSheetChange)) -> some View {
    Text(name)
      .font(.caption)
      .foregroundStyle(isSelected ? .primary : .secondary)
      .lineLimit(1)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(isSelected ? AnyShapeStyle(.tint.opacity(0.2)) : AnyShapeStyle(.bar))
      .border(.separator, width: 0.5)
      .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
      .accessibilityAction {
        self.select(selection, false)
      }
      .contextMenu {
        if self.isEditable {
          Button(insert.title) {
            self.change(insert.change)
          }
          Button(delete.title, role: .destructive) {
            self.change(delete.change)
          }
        }
      }
  }

  // MARK: - Selecting

  /// Selects cells, or whole columns or rows if this is the gesture of their names. Dragging
  /// extends the selection on macOS; on iOS, it scrolls.
  private func selecting(_ kind: GridSelection.Kind, _ geometry: GridGeometry) -> some Gesture {
    let tap = SpatialTapGesture().onEnded { tap in
      let pos = self.position(at: tap.location, kind, geometry)
      if SheetGrid.isExtending {
        self.select(GridSelection(self.selection.active, kind).extended(to: pos), false)
      } else {
        let selection = GridSelection(pos, kind)
        // A second tap edits the cell
        self.select(selection, kind == .cells && selection == self.selection)
      }
    }
    #if os(macOS)
    let drag = DragGesture(minimumDistance: 3).onChanged { drag in
      let start = self.dragStart ?? (SheetGrid.isExtending ? self.selection.active :
        self.position(at: drag.startLocation, kind, geometry))
      self.dragStart = start
      let pos = self.position(at: drag.location, kind, geometry)
      self.extend(GridSelection(start, kind).extended(to: pos))
    }.onEnded { _ in
      self.dragStart = nil
    }
    return drag.exclusively(before: tap)
    #else
    return tap
    #endif
  }

  /// Is the Shift key pressed, so that a click extends the selection?
  private static var isExtending: Bool {
    #if os(macOS)
    return NSEvent.modifierFlags.contains(.shift)
    #else
    return false
    #endif
  }

  private func extend(_ selection: GridSelection) {
    if selection != self.selection {
      self.select(selection, false)
    }
  }

  /// Returns the position for a location in the grid or in the names of the columns or rows. Of a
  /// column or row, it is the first cell that is completely visible.
  private func position(at location: CGPoint,
                        _ kind: GridSelection.Kind,
                        _ geometry: GridGeometry) -> CellPosition {
    let (columns, rows) = (geometry.columns, geometry.rows)
    switch kind {
      case .columns:
        return CellPosition(column: columns.index(at: location.x + self.visible.minX),
                            row: rows.firstIndex(startingAt: self.visible.minY))
      case .rows:
        return CellPosition(column: columns.firstIndex(startingAt: self.visible.minX),
                            row: rows.index(at: location.y + self.visible.minY))
      case .cells, .sheet:
        return geometry.position(at: location)
    }
  }

  /// The selected cells, of which only the visible part is drawn, since whole columns can be long
  @ViewBuilder
  private func selectedArea(_ geometry: GridGeometry) -> some View {
    let frame = geometry.frame(of: self.selection)
      .intersection(self.visible.insetBy(dx: -8, dy: -8))
    if !frame.isNull && !self.visible.isEmpty {
      let active = geometry.frame(of: self.selection.active).intersection(frame)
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

  #if os(iOS)
  /// A drag of a handle of the selection
  private struct HandleDrag {
    /// Identifies the drag, since it can also end without a notice
    let location: CGPoint
    /// The center of the cell at the handle when the drag started
    let center: CGPoint
    /// What was visible then; the grid can scroll during the drag
    let visible: CGPoint
  }

  /// The handles for changing where the selection starts and ends
  @ViewBuilder
  private func handles(_ geometry: GridGeometry) -> some View {
    if self.selection.kind != .sheet {
      self.handle(at: self.selection.active, opposite: self.selection.end, geometry) { pos in
        GridSelection(pos, self.selection.kind).extended(to: self.selection.end)
      }
      self.handle(at: self.selection.end, opposite: self.selection.active, isEnd: true,
                  geometry) { pos in
        self.selection.extended(to: pos)
      }
    }
  }

  private func handle(at pos: CellPosition,
                      opposite: CellPosition,
                      isEnd: Bool = false,
                      _ geometry: GridGeometry,
                      moved: @escaping (CellPosition) -> GridSelection) -> some View {
    let frame = geometry.frame(of: pos)
    // Of a single column or row, the start is at the left or top
    let isRight = pos.column == opposite.column ? isEnd : pos.column > opposite.column
    let isBottom = pos.row == opposite.row ? isEnd : pos.row > opposite.row
    let x = self.selection.kind == .rows ? self.visible.midX : isRight ? frame.maxX : frame.minX
    let y = self.selection.kind == .columns ? self.visible.midY :
      isBottom ? frame.maxY : frame.minY
    let size: CGFloat = 28
    return Circle()
      .fill(.tint)
      .stroke(.background, lineWidth: 2)
      .frame(width: 12, height: 12)
      .frame(width: size, height: size)
      .contentShape(Rectangle())
      .offset(x: max(x, 6) - size / 2, y: max(y, 6) - size / 2)
      .highPriorityGesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
        .onChanged { drag in
          let start: HandleDrag
          if let handleDrag = self.handleDrag, handleDrag.location == drag.startLocation {
            start = handleDrag
          } else {
            start = HandleDrag(location: drag.startLocation,
                               center: CGPoint(x: frame.midX, y: frame.midY),
                               visible: self.visible.origin)
            self.handleDrag = start
          }
          let x = start.center.x + drag.translation.width + self.visible.minX - start.visible.x
          let y = start.center.y + drag.translation.height + self.visible.minY - start.visible.y
          self.extend(moved(geometry.position(at: CGPoint(x: x, y: y))))
        }
        .onEnded { _ in
          self.handleDrag = nil
        })
      .accessibilityHidden(true)
  }
  #endif

  // MARK: - Cells

  private func cells(_ columns: ClosedRange<Int>,
                     _ rows: ClosedRange<Int>,
                     _ geometry: GridGeometry) -> some View {
    let settings = self.model.workbook.settings
    return ZStack(alignment: .topLeading) {
      Color.clear
        .frame(width: geometry.size.width, height: geometry.size.height)
      ForEach(rows, id: \.self) { row in
        ForEach(columns, id: \.self) { column in
          let pos = CellPosition(column: column, row: row)
          let frame = geometry.frame(of: pos)
          CellView(position: pos,
                   state: self.model.state(of: pos, sheet: self.sheet.id),
                   status: self.model.status(of: pos, sheet: self.sheet.id),
                   style: self.sheet.effectiveStyle(at: pos, workbookStyle: settings.style),
                   locale: settings.locale,
                   isSelected: self.selection.contains(pos))
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
        }
      }
      self.selectedArea(geometry)
      #if os(iOS)
      if self.isEditable || !self.selection.isSingleCell {
        self.handles(geometry)
      }
      #endif
    }
    .contentShape(Rectangle())
    .gesture(self.selecting(.cells, geometry))
  }
}

///
/// A single cell
///
private struct CellView: View {
  let position: CellPosition
  let state: CellState?
  let status: WorkbookModel.Status
  let style: CellStyle
  let locale: String?
  let isSelected: Bool

  var body: some View {
    let text = self.formattedText
    self.text(text)
      .font(self.font)
      .bold(self.style.bold ?? false)
      .italic(self.style.italic ?? false)
      .underline(self.style.underline ?? false)
      .strikethrough(self.style.strikethrough ?? false)
      .foregroundStyle(self.color)
      .lineLimit(self.style.wrap ?? false ? nil : 1)
      .padding(.horizontal, 4)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: self.alignment(text))
      .background(self.style.background.map { Color($0) } ?? .clear)
      .border(.separator.opacity(0.5), width: 0.5)
      .overlay {
        self.borders
      }
      .clipped()
      .accessibilityElement()
      .accessibilityLabel(self.position.description)
      .accessibilityValue(self.state?.error ?? text)
      .accessibilityAddTraits(self.isSelected ? [.isButton, .isSelected] : .isButton)
  }

  /// The text of the value in the format of the cell
  private var formattedText: String {
    if let value = self.state?.value, let format = self.style.format,
       let text = ValueFormatter.shared.text(value, format, locale: self.locale) {
      return text
    }
    return self.state?.text ?? ""
  }

  private func text(_ text: String) -> Text {
    if self.state?.error != nil {
      return Text("#ERROR")
    }
    if text.isEmpty && self.status != .current {
      return Text(self.status == .calculating ? "…" : "?")
    }
    return Text(verbatim: text)
  }

  private var color: AnyShapeStyle {
    if self.status != .current {
      return AnyShapeStyle(.secondary)
    } else if self.state?.error != nil {
      return AnyShapeStyle(.red)
    }
    return self.style.color.map { AnyShapeStyle(Color($0)) } ?? AnyShapeStyle(.primary)
  }

  private var font: Font {
    let size = self.style.size.map { CGFloat($0) } ?? 13
    return self.style.font.map { .custom($0, size: size) } ?? .system(size: size)
  }

  private func alignment(_ text: String) -> Alignment {
    let horizontal: HorizontalAlignment
    let isPlaceholder = self.state?.error != nil || text.isEmpty
    switch isPlaceholder ? .center : self.style.align {
      case .left:
        horizontal = .leading
      case .center:
        horizontal = .center
      case .right:
        horizontal = .trailing
      case nil:
        horizontal = self.isNumber ? .trailing : .leading
    }
    switch self.style.valign {
      case .top:
        return Alignment(horizontal: horizontal, vertical: .top)
      case .bottom:
        return Alignment(horizontal: horizontal, vertical: .bottom)
      case .middle, nil:
        return Alignment(horizontal: horizontal, vertical: .center)
    }
  }

  /// Numbers and dates are aligned to the right. Text is never a number, even if it looks like
  /// one.
  private var isNumber: Bool {
    return self.state?.value != nil
  }

  @ViewBuilder
  private var borders: some View {
    if let borders = self.style.borders {
      ZStack {
        self.border(borders.top, .top)
        self.border(borders.left, .leading)
        self.border(borders.bottom, .bottom)
        self.border(borders.right, .trailing)
      }
    }
  }

  @ViewBuilder
  private func border(_ edge: CellBorders.Edge?, _ alignment: Alignment) -> some View {
    if let edge {
      let isVertical = alignment == .leading || alignment == .trailing
      Rectangle()
        .fill(edge.color.map { AnyShapeStyle(Color($0)) } ?? AnyShapeStyle(.primary))
        .frame(width: isVertical ? edge.width : nil, height: isVertical ? nil : edge.width)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
    }
  }
}

extension Color {
  init(_ color: StyleColor) {
    self.init(.sRGB, red: Double(color.red) / 255, green: Double(color.green) / 255,
              blue: Double(color.blue) / 255, opacity: Double(color.alpha) / 255)
  }
}
