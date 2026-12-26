//
//  SheetGrid.swift
//  LispSheets
//

import LispKitCS
import SwiftUI

///
/// The cells of a sheet with the names of the columns and rows. Only the visible cells have
/// views.
///
struct SheetGrid: View {
  let model: WorkbookModel
  let sheet: WorkbookSheet
  let selection: CellPosition
  let isEditable: Bool

  /// Called when the user selects a cell, and with true if the user wants to edit it
  let select: (CellPosition, Bool) -> Void
  let change: (CSSheetChange) -> Void

  @State private var visible = CGRect.zero
  @State private var scrollPosition = ScrollPosition()
  @ScaledMetric private var rowHeaderWidth: CGFloat = 48

  private static let headerHeight: CGFloat = 24

  var body: some View {
    let geometry = GridGeometry(self.sheet, selection: self.selection)
    let columns = geometry.columns.indices(from: self.visible.minX, to: self.visible.maxX)
    let rows = geometry.rows.indices(from: self.visible.minY, to: self.visible.maxY)
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        Rectangle()
          .fill(.bar)
          .frame(width: self.rowHeaderWidth)
          .accessibilityHidden(true)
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
    .onChange(of: self.selection) {
      if let point = geometry.scrollPoint(toShow: self.selection, in: self.visible) {
        self.scrollPosition.scrollTo(point: point)
      }
    }
  }

  // MARK: - Headers

  private func columnHeaders(_ columns: ClosedRange<Int>, _ geometry: GridGeometry) -> some View {
    // The headers must not make the grid larger
    Color.clear.overlay(alignment: .topLeading) {
      ZStack(alignment: .topLeading) {
        ForEach(columns, id: \.self) { column in
          self.header(CellPosition.columnName(column), isSelected: column == self.selection.column,
                      insert: ("Insert Column Before", .insertColumns(at: column, count: 1)),
                      delete: ("Delete Column", .deleteColumns(at: column, count: 1)))
            .frame(width: geometry.columns.size(of: column), height: SheetGrid.headerHeight)
            .offset(x: geometry.columns.offset(of: column) - self.visible.minX)
        }
      }
    }
    .clipped()
  }

  private func rowHeaders(_ rows: ClosedRange<Int>, _ geometry: GridGeometry) -> some View {
    Color.clear.overlay(alignment: .topLeading) {
      ZStack(alignment: .topLeading) {
        ForEach(rows, id: \.self) { row in
          self.header("\(row + 1)", isSelected: row == self.selection.row,
                      insert: ("Insert Row Above", .insertRows(at: row, count: 1)),
                      delete: ("Delete Row", .deleteRows(at: row, count: 1)))
            .frame(width: self.rowHeaderWidth, height: geometry.rows.size(of: row))
            .offset(y: geometry.rows.offset(of: row) - self.visible.minY)
        }
      }
    }
    .clipped()
  }

  private func header(_ name: String,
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

  // MARK: - Cells

  private func cells(_ columns: ClosedRange<Int>,
                     _ rows: ClosedRange<Int>,
                     _ geometry: GridGeometry) -> some View {
    let settings = self.model.workbook.settings
    let selected = geometry.frame(of: self.selection)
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
                   isSelected: pos == self.selection)
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
        }
      }
      Rectangle()
        .strokeBorder(.tint, lineWidth: 2)
        .frame(width: selected.width, height: selected.height)
        .offset(x: selected.minX, y: selected.minY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    .contentShape(Rectangle())
    .gesture(SpatialTapGesture().onEnded { tap in
      let pos = geometry.position(at: tap.location)
      // A second tap edits the cell
      self.select(pos, pos == self.selection)
    })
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
