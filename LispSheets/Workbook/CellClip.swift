//
//  CellClip.swift
//  LispSheets
//

import Foundation
import SwiftProtobuf

///
/// Copied cells: a rectangle, whole columns, whole rows, or a whole sheet. A clip does not depend
/// on the workbook that it comes from, so another one can paste it.
///
nonisolated struct CellClip: Hashable, Sendable {

  /// What to paste of the cells
  nonisolated enum Part: Hashable, Sendable {
    case all
    /// Values, and the results of formulas instead of the formulas
    case values
    /// Values and formulas
    case formulas
    /// The styles
    case formatting

    var includesContents: Bool {
      return self != .formatting
    }

    var includesStyles: Bool {
      return self == .all || self == .formatting
    }
  }

  /// What the formula of a copied cell has returned
  nonisolated enum Result: Sendable {
    case value(CellValue)
    /// The cell is shown as an empty one
    case blank
    /// The formula has failed, was not computed, or its result cannot be stored
    case none
  }

  /// Identifies the clip, e.g. to find out whether it consists of the cut cells
  let id: UUID

  /// Where the cells were
  let area: StyleArea

  /// Contains only the copied cells, with their styles, and what belongs to copied columns and
  /// rows. Everything is at its original position.
  var sheet: WorkbookSheet

  /// How the cells of a rectangle look, including the defaults of the sheet and the borders that
  /// they share with their neighbors. Cells without any style are left out.
  private(set) var looks: [CellPosition: CellStyle] = [:]

  /// The results of the formulas
  private(set) var results: [CellPosition: CellValue] = [:]

  /// The formulas without a result that can be pasted
  private(set) var withoutResult: Set<CellPosition> = []

  /// The original rows of the cells with content if a view had hidden rows between them, by the
  /// rows in the clip, which are without gaps. Nil if both are the same.
  var sourceRows: [Int: Int]? = nil

  /// The data of the assets to which the formulas refer (see `AssetReference`), by their names.
  /// Another workbook may not have them.
  var assets: [String: Data] = [:]

  /// Copies the cells in `area`. `result` returns the result of the formula in a cell.
  init(_ sheet: WorkbookSheet,
       area: StyleArea,
       workbookStyle: CellStyle,
       result: (CellPosition) -> Result) {
    self.id = UUID()
    self.area = area
    self.sheet = WorkbookSheet(name: sheet.name)
    self.sheet.cells = sheet.cells.filter { area.contains($0.key) }
    self.sheet.layout.mergedAreas = sheet.layout.mergedAreas.inside(area)
    for (pos, cell) in self.sheet.cells {
      if case .formula = cell.content {
        switch result(pos) {
          case .value(let value):
            self.results[pos] = value
          case .blank:
            break
          case .none:
            self.withoutResult.insert(pos)
        }
      }
    }
    if let columns = area.columns, let rows = area.rows {
      for row in rows {
        for column in columns {
          let pos = CellPosition(column: column, row: row)
          var look = sheet.effectiveStyle(at: pos, workbookStyle: workbookStyle)
          look.borders = nil
          for side in CellBorders.Side.allCases {
            if let edge = sheet.border(side, at: pos, workbookStyle: workbookStyle) {
              look.setBorder(edge, side)
            }
          }
          if !look.isEmpty {
            self.looks[pos] = look
          }
        }
      }
    }
    // The defaults belong to whole columns and rows only
    if area.rows == nil {
      self.sheet.styles.columns = sheet.styles.columns.filter {
        area.columns?.contains($0.key) ?? true
      }
      self.sheet.layout.columnWidths = sheet.layout.columnWidths.filter {
        area.columns?.contains($0.key) ?? true
      }
    }
    if area.columns == nil {
      self.sheet.styles.rows = sheet.styles.rows.filter { area.rows?.contains($0.key) ?? true }
      self.sheet.layout.rowHeights = sheet.layout.rowHeights.filter {
        area.rows?.contains($0.key) ?? true
      }
    }
    if area.columns == nil && area.rows == nil {
      self.sheet.styles.sheet = sheet.styles.sheet
    }
  }

  /// Returns where a cell of the clip was in its sheet.
  func source(of pos: CellPosition) -> CellPosition {
    return CellPosition(column: pos.column, row: self.sourceRows?[pos.row] ?? pos.row)
  }

  /// Returns the content that a cell gets from the one at `pos`.
  func content(at pos: CellPosition, _ part: Part) -> CellContent? {
    let content = self.sheet.cells[pos]?.content
    if part == .values, case .formula = content {
      return self.results[pos].map { .value($0) }
    }
    return content
  }
}

// MARK: - Where to paste

nonisolated extension CellClip {

  nonisolated enum TargetError: LocalizedError, Equatable {
    case needsColumns
    case needsRows
    case needsSheet
    case doesNotFit

    var errorDescription: String? {
      switch self {
        case .needsColumns:
          return "Whole columns were copied. Select a whole column to paste them."
        case .needsRows:
          return "Whole rows were copied. Select a whole row to paste them."
        case .needsSheet:
          return "A whole sheet was copied. Select all cells to paste it."
        case .doesNotFit:
          return "There are not enough columns for the copied cells."
      }
    }
  }

  /// The cells into which a clip is pasted, once or several times next to each other
  nonisolated struct Target: Hashable, Sendable {
    /// The cells that change
    let area: StyleArea
    /// How far the copies are from the original cells
    let columnOffsets: [Int]
    let rowOffsets: [Int]
  }

  /// Returns where the cells go if the user pastes them into `selection`: they start at its first
  /// cell, and fill it if it is a multiple of the clip and `repeats` is true.
  func target(in selection: StyleArea, repeats: Bool = true) throws -> Target {
    let startsAtTop = (selection.rows?.lowerBound ?? 0) == 0
    let startsAtLeft = (selection.columns?.lowerBound ?? 0) == 0
    switch (self.area.columns, self.area.rows) {
      case (.some, .some):
        break
      case (.some, nil):
        guard startsAtTop else {
          throw TargetError.needsColumns
        }
      case (nil, .some):
        guard startsAtLeft else {
          throw TargetError.needsRows
        }
      case (nil, nil):
        guard startsAtTop && startsAtLeft else {
          throw TargetError.needsSheet
        }
    }
    var (columnCount, rowCount) = (1, 1)
    if repeats, let columns = CellClip.count(of: self.area.columns, in: selection.columns),
       let rows = CellClip.count(of: self.area.rows, in: selection.rows) {
      (columnCount, rowCount) = (columns, rows)
    }
    let (columns, columnOffsets) = CellClip.place(self.area.columns, in: selection.columns,
                                                  columnCount)
    let (rows, rowOffsets) = CellClip.place(self.area.rows, in: selection.rows, rowCount)
    guard (columns?.upperBound ?? 0) <= CellPosition.maxColumn,
          (rows?.upperBound ?? 0) <= CellPosition.maxRow else {
      throw TargetError.doesNotFit
    }
    return Target(area: StyleArea(columns: columns, rows: rows), columnOffsets: columnOffsets,
                  rowOffsets: rowOffsets)
  }

  /// Returns how often the clip fits into the selected columns or rows; nil if they are not a
  /// multiple of it.
  private static func count(of indices: ClosedRange<Int>?, in selected: ClosedRange<Int>?) -> Int? {
    guard let indices, let selected, selected.count > 1 else {
      return 1
    }
    return selected.count % indices.count == 0 ? selected.count / indices.count : nil
  }

  private static func place(_ indices: ClosedRange<Int>?,
                            in selected: ClosedRange<Int>?,
                            _ count: Int) -> (ClosedRange<Int>?, [Int]) {
    guard let indices else {
      return (nil, [0])
    }
    let start = selected?.lowerBound ?? 0
    return (start...(start + count * indices.count - 1),
            (0..<count).map { start + $0 * indices.count - indices.lowerBound })
  }
}

// MARK: - Pasting

nonisolated extension WorkbookSheet {

  /// Pastes copied cells. The sheet grows if they do not fit. `relocate` returns the content of a
  /// cell that is copied by a number of columns and rows. `row` returns the real number of a row if
  /// this sheet only has the visible ones. Throws a `MergedCellError` if a merged cell is in the
  /// way.
  mutating func paste(_ clip: CellClip,
                      _ part: CellClip.Part,
                      to target: CellClip.Target,
                      workbookStyle: CellStyle,
                      row realRow: (Int) -> Int = { $0 },
                      relocate: (CellContent, _ columns: Int, _ rows: Int) -> CellContent) throws {
    try self.pasteMergedAreas(clip, part, to: target)
    self.layout.grow(toContain: target.area)
    if let columns = clip.area.columns, let rows = clip.area.rows {
      for rowOffset in target.rowOffsets {
        for columnOffset in target.columnOffsets {
          for row in rows {
            for column in columns {
              let pos = CellPosition(column: column, row: row)
              let new = CellPosition(column: column + columnOffset, row: row + rowOffset)
              if part.includesContents {
                let content = clip.content(at: pos, part)
                let distance = realRow(new.row) - clip.source(of: pos).row
                self.setContent(content.map { relocate($0, columnOffset, distance) }, at: new)
              }
              if part.includesStyles {
                self.setLook(clip.look(at: pos, copiedTo: new, target),
                             own: clip.sheet.cells[pos]?.style, at: new, workbookStyle)
              }
            }
          }
        }
      }
      if part.includesStyles, let area = self.mergedArea(filledBy: target) {
        self.spreadLook(ofMerged: area, workbookStyle: workbookStyle)
      }
      return
    }
    // Empty cells of the clip replace what was there
    for (pos, cell) in self.cells where target.area.contains(pos) {
      if part.includesContents && cell.content != nil {
        self.setContent(nil, at: pos)
      }
      if part.includesStyles && cell.style != nil {
        self.changeStyle(at: pos) { $0 = CellStyle() }
      }
    }
    if part.includesStyles {
      self.pasteDefaults(clip, to: target, includingSizes: part == .all)
    }
    for (pos, cell) in clip.sheet.cells {
      for rowOffset in target.rowOffsets {
        for columnOffset in target.columnOffsets {
          let new = CellPosition(column: pos.column + columnOffset, row: pos.row + rowOffset)
          if part.includesContents, let content = clip.content(at: pos, part) {
            let distance = realRow(new.row) - clip.source(of: pos).row
            self.setContent(relocate(content, columnOffset, distance), at: new)
          }
          if part.includesStyles, let style = cell.style {
            self.changeStyle(at: new) { $0 = style }
          }
        }
      }
    }
    // Whole columns and rows can come from a larger sheet
    self.growToContent()
  }

  /// Pastes the default styles, and also the sizes, of whole columns, rows or a sheet.
  private mutating func pasteDefaults(_ clip: CellClip,
                                      to target: CellClip.Target,
                                      includingSizes: Bool) {
    let (styles, layout) = (clip.sheet.styles, clip.sheet.layout)
    if clip.area.rows == nil {
      let columns = target.area.columns
      self.setColumnStyles(WorkbookSheet.replace(self.styles.columns, columns, with: styles.columns,
                                                 target.columnOffsets), in: columns)
      if includingSizes {
        self.layout.columnWidths = WorkbookSheet.replace(self.layout.columnWidths, columns,
                                                         with: layout.columnWidths,
                                                         target.columnOffsets)
      }
    }
    if clip.area.columns == nil {
      let rows = target.area.rows
      self.setRowStyles(WorkbookSheet.replace(self.styles.rows, rows, with: styles.rows,
                                              target.rowOffsets), in: rows)
      if includingSizes {
        self.layout.rowHeights = WorkbookSheet.replace(self.layout.rowHeights, rows,
                                                       with: layout.rowHeights, target.rowOffsets)
      }
    }
    if clip.area.columns == nil && clip.area.rows == nil {
      self.styles.sheet = styles.sheet
    }
  }

  /// Replaces what belongs to `indices`, or everything if it is nil.
  private static func replace<T>(_ old: [Int: T],
                                 _ indices: ClosedRange<Int>?,
                                 with new: [Int: T],
                                 _ offsets: [Int]) -> [Int: T] {
    var result = old.filter { !(indices?.contains($0.key) ?? true) }
    for (index, value) in new {
      for offset in offsets {
        result[index + offset] = value
      }
    }
    return result
  }

  /// Makes the cells in `area` empty and removes their styles, since they are pasted elsewhere.
  /// Whole columns and rows keep their sizes.
  mutating func removeCells(in area: StyleArea) {
    for (pos, cell) in self.cells where area.contains(pos) && cell.content != nil {
      self.setContent(nil, at: pos)
    }
    self.changeStyles(in: area) { $0 = CellStyle() }
    self.layout.mergedAreas.remove(self.layout.mergedAreas.inside(area))
  }

  mutating func setContent(_ content: CellContent?, at pos: CellPosition) {
    var cell = self.cells[pos] ?? Cell()
    cell.content = content
    self.cells[pos] = cell.isEmpty ? nil : cell
  }

  /// Gives a cell the style with which it looks like the copied cell, although the defaults may be
  /// different here. `own` is the style of the copied cell itself.
  mutating func setLook(_ look: CellStyle,
                        own: CellStyle?,
                        at pos: CellPosition,
                        _ workbookStyle: CellStyle) {
    var defaults = workbookStyle
    for style in [self.styles.sheet, self.styles.columns[pos.column], self.styles.rows[pos.row]] {
      if let style {
        defaults.merge(style)
      }
    }
    // The borders are set below
    var style = CellStyle()
    style.unknown = own?.unknown ?? UnknownFields()
    style.borders = self.cells[pos]?.style?.borders
    func set<T: Equatable>(_ property: WritableKeyPath<CellStyle, T?>) {
      style[keyPath: property] = own?[keyPath: property] ??
        (look[keyPath: property] == defaults[keyPath: property] ? nil : look[keyPath: property])
    }
    set(\.font)
    set(\.size)
    set(\.bold)
    set(\.italic)
    set(\.underline)
    set(\.strikethrough)
    set(\.color)
    set(\.background)
    set(\.align)
    set(\.valign)
    set(\.wrap)
    set(\.format)
    // What the copied cell does not have must not come from the defaults
    style.setAutomatic(defaults.visibleProperties.subtracting(look.ownProperties))
    self.setStyle(style, at: pos)
    for side in CellBorders.Side.allCases {
      self.setBorder(look.borders?[side], side, at: pos, workbookStyle)
    }
  }
}

nonisolated extension CellClip {

  /// Returns the look for the copy of the cell at `pos`. Where two copies of the clip meet, they
  /// share an edge, which has a border if one of them has it.
  func look(at pos: CellPosition,
                        copiedTo new: CellPosition,
                        _ target: Target) -> CellStyle {
    var look = self.looks[pos] ?? CellStyle()
    guard target.columnOffsets.count > 1 || target.rowOffsets.count > 1,
          let columns = self.area.columns, let rows = self.area.rows else {
      return look
    }
    func share(_ side: CellBorders.Side, _ isEdge: Bool, _ column: Int, _ row: Int) {
      if isEdge && look.borders?[side] == nil, let neighbor = new.neighbor(at: side),
         target.area.contains(neighbor),
         let edge = self.looks[CellPosition(column: column, row: row)]?.borders?[side.opposite] {
        look.setBorder(edge, side)
      }
    }
    share(.top, pos.row == rows.lowerBound, pos.column, rows.upperBound)
    share(.bottom, pos.row == rows.upperBound, pos.column, rows.lowerBound)
    share(.left, pos.column == columns.lowerBound, columns.upperBound, pos.row)
    share(.right, pos.column == columns.upperBound, columns.lowerBound, pos.row)
    return look
  }
}

// MARK: - Text and images

nonisolated extension CellClip {

  /// Makes cells of text from another app: tabs separate the cells of a row, and line breaks the
  /// rows. Every cell is read as if the user had typed it; if this fails, it contains the text. Nil
  /// if the text is empty.
  init?(text: String) {
    let rows = CellClip.rows(of: text)
    guard let width = rows.map(\.count).max(), !text.isEmpty else {
      return nil
    }
    self.id = UUID()
    self.area = StyleArea(columns: 0...(width - 1), rows: 0...(rows.count - 1))
    self.sheet = WorkbookSheet(name: "Text")
    for (row, fields) in rows.enumerated() {
      for (column, field) in fields.enumerated() where !field.isEmpty {
        let content = try? CellContent(input: CellContent.straightened(field))
        self.sheet.cells[CellPosition(column: column, row: row)] =
          Cell(content ?? .value(CellValue(field)))
      }
    }
  }

  /// Makes cells below each other that show images from another app. Nil if there are none.
  init?(images: [ImageFile]) {
    guard !images.isEmpty else {
      return nil
    }
    self.id = UUID()
    self.area = StyleArea(columns: 0...0, rows: 0...(images.count - 1))
    self.sheet = WorkbookSheet(name: "Images")
    for (row, image) in images.enumerated() {
      let name = image.name.unusedName { name in
        self.assets.contains { AssetCatalog.key($0.key) == AssetCatalog.key(name) }
      }
      self.assets[name] = image.data
      self.sheet.cells[CellPosition(column: 0, row: row)] =
        Cell(AssetReference.formula(forImage: name))
    }
  }

  /// Spreadsheet apps write quotes around a field that contains a tab, a line break or a quote.
  /// Other quotes belong to the text.
  static func rows(of text: String) -> [[String]] {
    let chars = Array(text)
    var rows: [[String]] = []
    var row: [String] = []
    var index = 0
    while true {
      var field = ""
      if let (quoted, end) = CellClip.quotedField(chars, at: index) {
        field = quoted
        index = end
      } else {
        while index < chars.count && chars[index] != "\t" && !chars[index].isNewline {
          field.append(chars[index])
          index += 1
        }
      }
      row.append(field)
      if index < chars.count && chars[index] == "\t" {
        index += 1
        continue
      }
      rows.append(row)
      row = []
      // A line break at the end does not start another row
      index += 1
      if index >= chars.count {
        return rows
      }
    }
  }

  private static func quotedField(_ chars: [Character],
                                  at start: Int) -> (field: String, end: Int)? {
    guard start < chars.count && chars[start] == "\"" else {
      return nil
    }
    var field = ""
    var needsQuotes = false
    var index = start + 1
    while index < chars.count {
      let char = chars[index]
      if char == "\"" {
        guard index + 1 < chars.count && chars[index + 1] == "\"" else {
          let isEnd = index + 1 == chars.count || chars[index + 1] == "\t" ||
            chars[index + 1].isNewline
          return isEnd && needsQuotes ? (field, index + 1) : nil
        }
        needsQuotes = true
        index += 1
      } else if char == "\t" || char.isNewline {
        needsQuotes = true
      }
      field.append(char)
      index += 1
    }
    return nil
  }

  /// Returns the cells as text for other apps. `text` returns what a cell shows. Whole columns and
  /// rows end with the last cell that has content.
  func text(_ text: (CellPosition) -> String) -> String {
    let used = self.sheet.cells.filter { $0.value.content != nil }.keys
    let columns = self.area.columns ?? 0...(used.map(\.column).max() ?? 0)
    let rows = self.area.rows ?? 0...(used.map(\.row).max() ?? 0)
    return rows.map { row in
      columns.map { column in
        let pos = CellPosition(column: column, row: row)
        let field = self.sheet.cells[pos]?.content == nil ? "" : text(pos)
        guard field.contains(where: { $0 == "\t" || $0 == "\"" || $0.isNewline }) else {
          return field
        }
        return "\"" + field.replacing("\"", with: "\"\"") + "\""
      }.joined(separator: "\t")
    }.joined(separator: "\n")
  }
}

// MARK: - Coding

nonisolated extension CellClip {

  /// The clip on the clipboard. Its cells have the format of a workbook document.
  private struct Message: Codable {
    var version = 1
    let id: UUID
    /// The first and the last column; nil for whole rows
    let columns: [Int]?
    let rows: [Int]?
    let sheet: Data
    /// A sheet that consists of the looks
    let looks: Data
    /// A sheet that consists of the results
    let results: Data
    let withoutResult: [String]
    /// Older versions of the app do not know the assets
    let assets: [String: Data]?
    let sourceRows: [Int: Int]?
  }

  func encoded() throws -> Data {
    var looks = WorkbookSheet(name: self.sheet.name)
    looks.cells = self.looks.mapValues { Cell(style: $0) }
    var results = WorkbookSheet(name: self.sheet.name)
    results.cells = self.results.mapValues { Cell(.value($0)) }
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    return try encoder.encode(Message(
      id: self.id,
      columns: self.area.columns.map { [$0.lowerBound, $0.upperBound] },
      rows: self.area.rows.map { [$0.lowerBound, $0.upperBound] },
      sheet: self.sheet.message.serializedData(),
      looks: looks.message.serializedData(),
      results: results.message.serializedData(),
      withoutResult: self.withoutResult.map(\.description),
      assets: self.assets,
      sourceRows: self.sourceRows))
  }

  /// Throws an error for a clip of a newer version of the app or if the data is damaged.
  init(encoded data: Data) throws {
    func sheet(_ data: Data) throws -> WorkbookSheet {
      return try WorkbookSheet(id: SheetID(), ProtoSheet(serializedBytes: data))
    }
    func range(_ bounds: [Int]?) throws -> ClosedRange<Int>? {
      guard let bounds else {
        return nil
      }
      guard bounds.count == 2, 0 <= bounds[0], bounds[0] <= bounds[1] else {
        throw CocoaError(.coderReadCorrupt)
      }
      return bounds[0]...bounds[1]
    }
    let message = try PropertyListDecoder().decode(Message.self, from: data)
    guard message.version == 1 else {
      throw CocoaError(.coderReadCorrupt)
    }
    self.id = message.id
    self.area = StyleArea(columns: try range(message.columns), rows: try range(message.rows))
    self.sheet = try sheet(message.sheet)
    self.looks = try sheet(message.looks).cells.compactMapValues(\.style)
    for (pos, cell) in try sheet(message.results).cells {
      if case .value(let value, _) = cell.content {
        self.results[pos] = value
      }
    }
    self.withoutResult = Set(message.withoutResult.compactMap { CellPosition($0) })
    self.assets = message.assets ?? [:]
    self.sourceRows = message.sourceRows
  }
}
