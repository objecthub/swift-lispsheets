//
//  RowHeights.swift
//  LispSheets
//

import Observation
import SwiftUI

///
/// The heights of the rows that follow their content. They are not part of the document.
///
/// Measuring text takes time. So a cell is measured only if it can be higher than a default row,
/// and again only if its content, its format or its width has changed. The visible cells are
/// measured at once, and if there are many others, these follow in the background. Until then,
/// their rows keep the last height.
///
@Observable
final class RowHeights {

  /// The height up to which a row follows its content. The user can make it higher.
  nonisolated static let maximum: Double = 400

  /// How many cells are measured at once although they are not visible
  nonisolated static let directCount = 100

  /// How many cells are measured in the background before their rows change
  nonisolated private static let batchSize = 2000

  /// How many heights of texts are remembered, e.g. for moved cells and for undo
  nonisolated private static let maxKnownCount = 100_000

  /// Changes when rows have got other heights in the background
  private var revision = 0

  /// The number of texts that were measured
  @ObservationIgnored private(set) var measuredCount = 0

  /// The last version of the workbook whose changed cells were not reported with `changed`
  @ObservationIgnored private var unreportedVersion = 0

  @ObservationIgnored private var sheets: [SheetID: Sheet] = [:]
  @ObservationIgnored private var known: [Text: Double] = [:]
  @ObservationIgnored private var formats: [CellStyle: Format] = [:]
  @ObservationIgnored private var job: Task<Void, Never>? = nil

  /// A text whose height is known. Of its style, only the font matters.
  private struct Text: Hashable {
    let text: String
    let format: ObjectIdentifier
    let width: CGFloat
    let margin: CGFloat
  }

  /// What the cells with the same style have in common
  private final class Format {
    let style: CellStyle
    let font: PlatformFont
    let wraps: Bool
    /// The height of a line of text
    let lineHeight: Double
    /// Can the format add line breaks to a value?
    let hasBreaks: Bool

    init(_ style: CellStyle) {
      self.style = style
      self.font = CellText.font(for: style)
      self.wraps = style.wrap ?? false
      self.lineHeight = CellText.size(of: "X", self.font, inWidth: .greatestFiniteMagnitude).height
      self.hasBreaks = style.format?.pattern?.contains(where: \.isNewline) ?? false
    }
  }

  /// A text that has to be measured for a cell
  private struct Pending {
    let key: Text
    let block: TextBlock
  }

  /// The rows of a sheet
  private final class Sheet {
    /// What the heights belong to
    var snapshot: SheetSnapshot
    var settings: WorkbookSettings
    /// The widths of the columns, also while the user is changing one
    var columnWidths: [Int: Double]
    var geometry: GridGeometry

    /// Cells that have changed since then
    var changed: Set<CellPosition> = []
    var hasChanged = true

    /// By row and column, the heights of cells that need more than the default
    var cells: [Int: [Int: Double]] = [:]
    /// The heights of the rows with such cells
    var rows: [Int: Double] = [:]
    /// The cells whose height depends on their width
    var wrapped: Set<CellPosition> = []
    var pending: [CellPosition: Pending] = [:]
    /// What the user sees
    var visible = CGRect.zero

    init(_ snapshot: SheetSnapshot, _ settings: WorkbookSettings) {
      self.snapshot = snapshot
      self.settings = settings
      self.columnWidths = snapshot.layout.columnWidths
      self.geometry = GridGeometry(snapshot.value)
    }

    /// Sets the height of a cell. Returns true if the row changes.
    func set(_ height: Double?, at pos: CellPosition) -> Bool {
      let height = height.flatMap { $0 > GridGeometry.defaultRowHeight ? $0 : nil }
      guard self.cells[pos.row]?[pos.column] != height else {
        return false
      }
      self.cells[pos.row, default: [:]][pos.column] = height
      let row = RowHeights.height(of: self.cells[pos.row, default: [:]].values)
      if row == nil {
        self.cells[pos.row] = nil
      }
      guard self.rows[pos.row] != row else {
        return false
      }
      self.rows[pos.row] = row
      return true
    }

    func updateGeometry() {
      var value = self.snapshot.value
      value.layout.columnWidths = self.columnWidths
      self.geometry = GridGeometry(value, automaticHeights: self.rows)
    }

    /// Returns the cells in visible rows.
    func visible(among positions: some Sequence<CellPosition>) -> [CellPosition] {
      let frozen = self.snapshot.layout.frozenRows
      let rows = self.geometry.rows.indices(from: self.visible.minY, to: self.visible.maxY)
      return positions.filter { rows.contains($0.row) || $0.row < frozen }
    }
  }

  /// Returns the height of a row for cells with the given heights; nil if it is the default.
  nonisolated static func height<Heights: Sequence<Double>>(of cells: Heights) -> Double? {
    let height = min(cells.max() ?? 0, RowHeights.maximum)
    return height > GridGeometry.defaultRowHeight ? height : nil
  }

  // MARK: - Changes

  /// The workbook has a new version, and it is not known which cells differ.
  func workbookChanged(_ version: Int) {
    self.unreportedVersion = version
  }

  /// Cells show something else or have another content.
  func changed<Positions: Sequence<CellPosition>>(_ positions: Positions, ofSheet id: SheetID) {
    self.sheets[id]?.changed.formUnion(positions)
  }

  func changedAll(ofSheet id: SheetID) {
    self.sheets[id]?.hasChanged = true
  }

  func remove(_ id: SheetID) {
    self.sheets[id] = nil
  }

  func reset() {
    self.sheets = [:]
  }

  // MARK: - Heights

  /// Returns where the cells of a sheet are. While the user changes the width of a column,
  /// `columnWidths` differs from the one in the document. While the user scrolls, rows only change
  /// if the document does.
  func geometry(of snapshot: SheetSnapshot,
                states: [CellPosition: CellState],
                settings: WorkbookSettings,
                columnWidths: [Int: Double]? = nil,
                visible: CGRect = .zero,
                isScrolling: Bool = false) -> GridGeometry {
    // The views have to notice what changes in the background
    _ = self.revision
    let sheet = self.sheets[snapshot.id] ?? Sheet(snapshot, settings)
    self.sheets[snapshot.id] = sheet
    sheet.visible = visible
    if isScrolling && !sheet.hasChanged && sheet.snapshot == snapshot {
      return sheet.geometry
    }
    self.findChanges(sheet, snapshot, settings, columnWidths ?? snapshot.layout.columnWidths)
    if columnWidths != nil {
      // The other rows would have to be measured again and again during the drag
      self.updateVisible(sheet, states)
      return sheet.geometry
    }
    if sheet.hasChanged || !sheet.changed.isEmpty {
      self.update(sheet, states)
    }
    if !sheet.pending.isEmpty {
      self.measureVisible(sheet)
      self.measureInBackground()
    }
    return sheet.geometry
  }

  /// Returns the geometry of a sheet while the user changes the height of a row.
  func geometry(_ geometry: GridGeometry,
                of snapshot: SheetSnapshot,
                withHeight height: Double,
                ofRow row: Int) -> GridGeometry {
    var value = snapshot.value
    value.layout.rowHeights[row] = height
    let heights = self.sheets[snapshot.id]?.rows ?? [:]
    return GridGeometry(columns: geometry.columns,
                        rows: GridGeometry(value, automaticHeights: heights).rows)
  }

  /// Finds the cells whose height can be another one, besides those that were reported.
  private func findChanges(_ sheet: Sheet,
                           _ snapshot: SheetSnapshot,
                           _ settings: WorkbookSettings,
                           _ columnWidths: [Int: Double]) {
    let (old, new) = (sheet.snapshot, snapshot)
    var needsGeometry = false
    if old != new {
      if old.styles != new.styles || old.layout.mergedAreas != new.layout.mergedAreas ||
          old.layout.hiddenColumns != new.layout.hiddenColumns ||
          sheet.settings.style != settings.style || sheet.settings.locale != settings.locale {
        sheet.hasChanged = true
      } else if !sheet.hasChanged, self.unreportedVersion > old.version,
                old.cells != new.cells {
        for (pos, cell) in new.cells where old.cells[pos] != cell {
          sheet.changed.insert(pos)
        }
        for pos in old.cells.keys where new.cells[pos] == nil {
          sheet.changed.insert(pos)
        }
      }
      needsGeometry = old.layout != new.layout
      sheet.snapshot = new
      sheet.settings = settings
    }
    if sheet.columnWidths != columnWidths {
      let columns = Set(sheet.columnWidths.keys).union(columnWidths.keys).filter {
        sheet.columnWidths[$0] != columnWidths[$0]
      }
      let merged = new.layout.mergedAreas
      sheet.changed.formUnion(sheet.wrapped.filter { pos in
        columns.contains(pos.column) || !merged.isEmpty && merged[pos].map { area in
          columns.contains { area.columns.contains($0) }
        } ?? false
      })
      sheet.columnWidths = columnWidths
      needsGeometry = true
    }
    if needsGeometry {
      sheet.updateGeometry()
    }
  }

  /// Updates only the visible rows. Lower ones can become visible by this.
  private func updateVisible(_ sheet: Sheet, _ states: [CellPosition: CellState]) {
    if sheet.hasChanged {
      self.update(sheet, states)
    }
    while true {
      let positions = sheet.visible(among: sheet.changed)
      if !positions.isEmpty {
        let rest = sheet.changed.subtracting(positions)
        sheet.changed = Set(positions)
        self.update(sheet, states)
        sheet.changed = rest
      }
      let pending = sheet.visible(among: sheet.pending.keys)
      if positions.isEmpty && pending.isEmpty {
        return
      }
      self.measure(pending, sheet)
    }
  }

  /// Finds the heights of the changed cells, or what has to be measured for this.
  private func update(_ sheet: Sheet, _ states: [CellPosition: CellState]) {
    var hasNewHeight = false
    if sheet.hasChanged {
      sheet.changed = Set(states.keys)
      for (row, cells) in sheet.cells {
        for column in cells.keys {
          sheet.changed.insert(CellPosition(column: column, row: row))
        }
      }
      sheet.pending = [:]
      sheet.wrapped = []
      sheet.hasChanged = false
    }
    // Most cells have no format of their own
    var columnFormats: [Int: Format] = [:]
    let styles = sheet.snapshot.styles
    for pos in sheet.changed {
      sheet.pending[pos] = nil
      sheet.wrapped.remove(pos)
      guard let state = states[pos], let width = self.width(of: pos, sheet) else {
        hasNewHeight = sheet.set(nil, at: pos) || hasNewHeight
        continue
      }
      let format: Format
      if styles.rows[pos.row] == nil && sheet.snapshot.cells[pos]?.style == nil {
        format = columnFormats[pos.column] ?? self.format(at: pos, sheet)
        columnFormats[pos.column] = format
      } else {
        format = self.format(at: pos, sheet)
      }
      switch self.need(state, format, width, locale: sheet.settings.locale) {
        case .height(let height):
          hasNewHeight = sheet.set(height, at: pos) || hasNewHeight
        case .text(let text):
          sheet.pending[pos] = text
      }
      if format.wraps || state.image != nil {
        sheet.wrapped.insert(pos)
      }
    }
    sheet.changed = []
    if hasNewHeight {
      sheet.updateGeometry()
    }
  }

  private func format(at pos: CellPosition, _ sheet: Sheet) -> Format {
    let look = sheet.snapshot.value.effectiveStyle(at: pos, workbookStyle: sheet.settings.style)
    // Nothing else has an effect on the height, so e.g. trying out colors measures nothing
    let style = CellStyle(font: look.font, size: look.size, bold: look.bold, italic: look.italic,
                          wrap: look.wrap, format: look.format)
    if let format = self.formats[style] {
      return format
    }
    let format = Format(style)
    self.formats[style] = format
    return format
  }

  /// Returns the width of a cell, which can be a merged one. It is nil if the cell has no effect on
  /// its row: if it is hidden, or merged across several rows.
  private func width(of pos: CellPosition, _ sheet: Sheet) -> CGFloat? {
    let layout = sheet.snapshot.layout
    let merged = layout.mergedAreas.isEmpty ? nil : layout.mergedAreas[pos]
    guard merged?.rows.count ?? 1 == 1 else {
      return nil
    }
    let columns = layout.hiddenColumns.outside(in: merged?.columns ?? pos.column...pos.column)
    return columns.isEmpty ? nil : columns.reduce(0) {
      $0 + (sheet.columnWidths[$1].map { CGFloat($0) } ?? GridGeometry.defaultColumnWidth)
    }
  }

  /// What a cell needs
  private enum Need {
    /// Nil is the default height
    case height(Double?)
    case text(Pending)
  }

  private func need(_ state: CellState,
                    _ format: Format,
                    _ width: CGFloat,
                    locale: String?) -> Need {
    let margin = CellText.margin(isButton: state.button != nil && state.error == nil)
    guard state.image != nil || format.wraps || format.hasBreaks ||
            format.lineHeight.rounded(.up) + margin > GridGeometry.defaultRowHeight ||
            state.text.contains(where: \.isNewline) else {
      return .height(nil)
    }
    let text = CellText(state, style: format.style, locale: locale)
    if let height = text.fixedHeight(inWidth: width) {
      return .height(height)
    }
    let block = text.block(inWidth: width, format.font)
    if block.text.isEmpty {
      return .height(nil)
    }
    let key = Text(text: block.text, format: ObjectIdentifier(format), width: block.width,
                   margin: block.margin)
    return self.known[key].map { .height($0) } ?? .text(Pending(key: key, block: block))
  }

  // MARK: - Measuring

  /// Measures the visible cells, or all if there are only a few. Lower rows can become visible by
  /// this.
  private func measureVisible(_ sheet: Sheet) {
    while true {
      let positions = sheet.pending.count <= RowHeights.directCount ? Array(sheet.pending.keys) :
        sheet.visible(among: sheet.pending.keys)
      if positions.isEmpty {
        return
      }
      self.measure(positions, sheet)
    }
  }

  private func measure(_ positions: [CellPosition], _ sheet: Sheet) {
    self.set(positions.compactMap { pos in
      sheet.pending[pos].map { (pos, $0, self.known[$0.key] ?? $0.block.height) }
    }, sheet)
  }

  /// Remembers measured heights. Returns true if rows have changed.
  @discardableResult
  private func set(_ heights: [(CellPosition, Pending, Double)], _ sheet: Sheet) -> Bool {
    if self.known.count > RowHeights.maxKnownCount {
      self.known = [:]
    }
    var hasNewHeight = false
    for (pos, text, height) in heights {
      if self.known.updateValue(height, forKey: text.key) == nil {
        self.measuredCount += 1
      }
      // The cell can have changed in the meantime
      if sheet.pending[pos]?.key == text.key {
        sheet.pending[pos] = nil
        hasNewHeight = sheet.set(height, at: pos) || hasNewHeight
      }
    }
    if hasNewHeight {
      sheet.updateGeometry()
    }
    return hasNewHeight
  }

  /// Measures the other cells, those next to the visible ones first.
  private func measureInBackground() {
    guard self.job == nil else {
      return
    }
    self.job = Task { [weak self] in
      while let (id, texts) = self?.nextTexts() {
        for start in stride(from: 0, to: texts.count, by: RowHeights.batchSize) {
          let batch = texts[start..<min(start + RowHeights.batchSize, texts.count)]
          let blocks = batch.map(\.1.block)
          let heights = await Task.detached(priority: .userInitiated) {
            blocks.map(\.height)
          }.value
          guard let self else {
            return
          }
          if let sheet = self.sheets[id],
             self.set(zip(batch, heights).map { ($0.0, $0.1, $1) }, sheet) {
            self.revision += 1
          }
        }
      }
      self?.job = nil
    }
  }

  private func nextTexts() -> (SheetID, [(CellPosition, Pending)])? {
    guard let (id, sheet) = self.sheets.first(where: { !$0.value.pending.isEmpty }) else {
      return nil
    }
    let row = sheet.geometry.rows.index(at: sheet.visible.midY)
    return (id, sheet.pending.map { ($0.key, $0.value) }.sorted {
      abs($0.0.row - row) < abs($1.0.row - row)
    })
  }

  /// Is something being measured in the background?
  var isMeasuring: Bool {
    return self.job != nil
  }
}

// MARK: - Rows with an automatic height

nonisolated extension SheetLayout {

  /// Returns which of the rows that are selected in `selection` can get another height. Hidden ones
  /// are left out.
  func resizableRows(in selection: GridSelection) -> [Int] {
    let rows = selection.rows ?? 0...(self.rowCount - 1)
    return rows.lowerBound >= self.rowCount ? [] :
      self.hiddenRows.outside(in: rows.lowerBound...min(rows.upperBound, self.rowCount - 1))
  }

  /// Do all selected rows follow their content?
  func hasAutomaticHeight(_ selection: GridSelection) -> Bool {
    return !self.rowHeights.keys.contains {
      $0 < self.rowCount && !self.hiddenRows.contains($0) && selection.rows?.contains($0) ?? true
    }
  }
}
