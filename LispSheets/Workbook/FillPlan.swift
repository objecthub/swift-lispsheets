//
//  FillPlan.swift
//  LispSheets
//

import Foundation

///
/// Which cells are filled, and from which ones
///
nonisolated struct FillPlan: Hashable, Sendable {

  nonisolated enum Direction: Hashable, Sendable {
    case down
    case up
    case right
    case left
  }

  /// The cells that are continued
  let source: CellArea
  let direction: Direction
  /// The number of rows or columns that are filled
  let count: Int

  /// `count` has to be positive.
  init(_ source: CellArea, _ direction: Direction, _ count: Int) {
    self.source = source
    self.direction = direction
    self.count = count
  }

  /// Fills the cells of `area` that do not belong to `source`. Returns nil if there are none, or if
  /// they are not all on the same side of it.
  init?(_ source: CellArea, filling area: CellArea) {
    let all = source.union(area)
    let isDown = all.columns == source.columns
    guard isDown || all.rows == source.rows, all != source else {
      return nil
    }
    let (old, new) = isDown ? (source.rows, all.rows) : (source.columns, all.columns)
    let isForward = old.lowerBound == new.lowerBound
    guard isForward || old.upperBound == new.upperBound else {
      return nil
    }
    self.init(source, isDown ? isForward ? .down : .up : isForward ? .right : .left,
              new.count - old.count)
    // Without the source, all other cells have to be there
    guard area == all || area == self.target else {
      return nil
    }
  }

  /// Is every column looked at by itself, rather than every row?
  var isVertical: Bool {
    return self.direction == .down || self.direction == .up
  }

  var isForward: Bool {
    return self.direction == .down || self.direction == .right
  }

  /// The cells that change
  var target: CellArea {
    let old = self.isVertical ? self.source.rows : self.source.columns
    let new = self.isForward ? (old.upperBound + 1)...(old.upperBound + self.count) :
      (old.lowerBound - self.count)...(old.lowerBound - 1)
    return self.isVertical ? CellArea(columns: self.source.columns, rows: new) :
      CellArea(columns: new, rows: self.source.rows)
  }

  /// All cells, which are selected afterwards
  var area: CellArea {
    return self.source.union(self.target)
  }

  // MARK: - Lines

  /// The columns if the cells are filled down or up, and otherwise the rows
  fileprivate var lines: ClosedRange<Int> {
    return self.isVertical ? self.source.columns : self.source.rows
  }

  /// The number of cells of a line that are continued
  fileprivate var length: Int {
    return self.isVertical ? self.source.rows.count : self.source.columns.count
  }

  /// The filled cells of a line; the first one of the source is 0
  fileprivate var indices: Range<Int> {
    return self.isForward ? self.length..<(self.length + self.count) : -self.count..<0
  }

  fileprivate func position(_ line: Int, _ index: Int) -> CellPosition {
    return self.isVertical ? CellPosition(column: line, row: self.source.rows.lowerBound + index) :
      CellPosition(column: self.source.columns.lowerBound + index, row: line)
  }

  /// Returns which cell of the source is repeated at `index`.
  fileprivate func repeated(_ index: Int) -> Int {
    let rest = index % self.length
    return rest < 0 ? rest + self.length : rest
  }

  /// Moves an area by a number of rows or columns, whichever are filled.
  fileprivate func moved(_ area: CellArea, by offset: Int) -> CellArea {
    func moved(_ range: ClosedRange<Int>) -> ClosedRange<Int> {
      return (range.lowerBound + offset)...(range.upperBound + offset)
    }
    return self.isVertical ? CellArea(columns: area.columns, rows: moved(area.rows)) :
      CellArea(columns: moved(area.columns), rows: area.rows)
  }
}

///
/// The commands that fill the selected cells
///
nonisolated enum FillCommand: Hashable, Sendable {
  /// Copies the first row into the others
  case down
  /// Copies the first column into the others
  case right
  /// Continues the first cells with content in the rest of the selection
  case automatic

  var mode: FillMode {
    return self == .automatic ? .series : .copies
  }

  var actionName: String {
    switch self {
      case .down:
        return "Fill Down"
      case .right:
        return "Fill Right"
      case .automatic:
        return "Autofill"
    }
  }
}

nonisolated extension WorkbookSettings {

  /// The language of the names of days and months that continue as a series
  var fillLocale: Locale {
    return self.locale.map { Locale(identifier: $0) } ?? .current
  }
}

///
/// Why cells cannot be filled
///
nonisolated enum FillError: LocalizedError, Equatable {
  /// A merged cell in the filled cells would be replaced
  case mergedCell(CellArea)
  /// Only some cells of the copy of a merged one would fit
  case incompleteCopy(CellArea)
  /// The selection has no content at its start, or no room after it
  case nothingToFill

  var errorDescription: String? {
    switch self {
      case .mergedCell(let area):
        return "The merged cell \(area) is in the way, so nothing was filled. Unmerge it first, " +
          "or fill other cells."
      case .incompleteCopy(let area):
        return "The merged cell \(area) can only be repeated as a whole, but there is no room " +
          "for the last copy. Fill more or fewer cells."
      case .nothingToFill:
        return "Autofill continues the first cells of the selection in the empty rows below " +
          "them, or in the empty columns to the right. Select the cells with content together with the " +
          "empty ones."
    }
  }
}

// MARK: - Finding the cells

nonisolated extension WorkbookSheet {

  /// Returns which cells a command fills if `area` is selected, or nil if there are none. Whole
  /// columns and rows end where the sheet ends.
  func fillPlan(for command: FillCommand, in area: StyleArea) throws -> FillPlan? {
    let columns = area.columns ?? 0...(self.layout.columnCount - 1)
    let rows = area.rows ?? 0...(self.layout.rowCount - 1)
    func plan(rows count: Int) -> FillPlan? {
      let first = CellArea(columns: columns,
                           rows: rows.lowerBound...(rows.lowerBound + count - 1))
      // Merged cells are continued as a whole
      let end = self.layout.mergedAreas.expanded(first).rows.upperBound
      return end >= rows.upperBound ? nil :
        FillPlan(CellArea(columns: columns, rows: rows.lowerBound...end), .down,
                 rows.upperBound - end)
    }
    func plan(columns count: Int) -> FillPlan? {
      let first = CellArea(columns: columns.lowerBound...(columns.lowerBound + count - 1),
                           rows: rows)
      let end = self.layout.mergedAreas.expanded(first).columns.upperBound
      return end >= columns.upperBound ? nil :
        FillPlan(CellArea(columns: columns.lowerBound...end, rows: rows), .right,
                 columns.upperBound - end)
    }
    switch command {
      case .down:
        return plan(rows: 1)
      case .right:
        return plan(columns: 1)
      case .automatic:
        var usedRows: Set<Int> = []
        var usedColumns: Set<Int> = []
        for (pos, cell) in self.cells where cell.content != nil && area.contains(pos) {
          let merged = self.layout.mergedAreas[pos]
          usedRows.formUnion(merged?.rows ?? pos.row...pos.row)
          usedColumns.formUnion(merged?.columns ?? pos.column...pos.column)
        }
        let rowCount = rows.prefix { usedRows.contains($0) }.count
        let columnCount = columns.prefix { usedColumns.contains($0) }.count
        guard rowCount > 0, columnCount > 0,
              let found = plan(rows: rowCount) ?? plan(columns: columnCount) else {
          throw FillError.nothingToFill
        }
        return found
    }
  }

  /// Returns the empty cells below `source` that are next to cells with content: to the left, or to
  /// the right if there are none to the left. Nil if there are no such cells.
  func fillPlan(below source: CellArea) -> FillPlan? {
    func hasContent(_ column: Int, _ row: Int) -> Bool {
      let pos = CellPosition(column: column, row: row)
      return self.cells[self.layout.mergedAreas[pos]?.first ?? pos]?.content != nil
    }
    let start = source.rows.upperBound + 1
    guard start < self.layout.rowCount else {
      return nil
    }
    let hidden = self.layout.hiddenColumns
    let right = hidden.firstOutside(from: source.columns.upperBound + 1)
    let neighbors = [hidden.lastOutside(upTo: source.columns.lowerBound - 1),
                     right < self.layout.columnCount ? right : nil]
    guard let neighbor = neighbors.compactMap({ $0 }).first(where: { hasContent($0, start) }) else {
      return nil
    }
    let count = (start..<self.layout.rowCount).prefix { row in
      hasContent(neighbor, row) && !source.columns.contains { hasContent($0, row) }
    }.count
    return count == 0 ? nil : FillPlan(source, .down, count)
  }
}

// MARK: - Filling

nonisolated extension WorkbookSheet {

  /// Fills cells. Their styles are copied, as when pasting. `relocate` returns the content of a
  /// cell that is copied by a number of columns and rows, and `row` the real number of a row if
  /// this sheet only has the visible ones. Throws a `FillError`, and changes nothing, if a merged
  /// cell is in the way.
  mutating func fill(_ plan: FillPlan,
                     _ mode: FillMode,
                     locale: Locale,
                     workbookStyle: CellStyle,
                     row: (Int) -> Int = { $0 },
                     relocate: (CellContent, _ columns: Int, _ rows: Int) -> CellContent) throws {
    let merged = try self.mergedAreas(filledBy: plan)
    let clip = CellClip(self, area: StyleArea(plan.source), workbookStyle: workbookStyle) { _ in
      .none
    }
    // The source and its copies share edges
    let copies = CellClip.Target(area: StyleArea(plan.area),
                                 columnOffsets: plan.isVertical ? [0] : [0, plan.length],
                                 rowOffsets: plan.isVertical ? [0, plan.length] : [0])
    let names = FillNames(locale)
    self.layout.grow(toContain: StyleArea(plan.target))
    for area in merged {
      self.layout.mergedAreas.insert(area)
    }
    for line in plan.lines {
      let contents = (0..<plan.length).map {
        clip.sheet.cells[plan.position(line, $0)]?.content
      }
      let series = FillSeries(contents, mode, names: names)
      for index in plan.indices {
        let repeated = plan.repeated(index)
        let (pos, new) = (plan.position(line, repeated), plan.position(line, index))
        self.setContent(series?[index] ?? contents[repeated].map {
          relocate($0, new.column - pos.column, row(new.row) - row(pos.row))
        }, at: new)
        self.setLook(clip.look(at: pos, copiedTo: new, copies),
                     own: clip.sheet.cells[pos]?.style, at: new, workbookStyle)
      }
    }
  }

  /// Returns the content of the last cell that is filled, i.e. the one that is the farthest from
  /// the source, and the cell that has its style.
  func lastFilled(_ plan: FillPlan,
                  _ mode: FillMode,
                  locale: Locale,
                  row: (Int) -> Int = { $0 },
                  relocate: (CellContent, _ columns: Int, _ rows: Int) -> CellContent)
      -> (content: CellContent?, styled: CellPosition) {
    let line = plan.lines.upperBound
    let index = plan.isForward ? plan.indices.upperBound - 1 : plan.indices.lowerBound
    let contents = (0..<plan.length).map { self.cells[plan.position(line, $0)]?.content }
    let repeated = plan.repeated(index)
    let (pos, new) = (plan.position(line, repeated), plan.position(line, index))
    let content = FillSeries(contents, mode, names: FillNames(locale))?[index] ??
      contents[repeated].map {
        relocate($0, new.column - pos.column, row(new.row) - row(pos.row))
      }
    return (content, pos)
  }

  /// Returns the merged cells that the filled cells get.
  private func mergedAreas(filledBy plan: FillPlan) throws -> [CellArea] {
    let target = StyleArea(plan.target)
    var copies: [CellArea] = []
    for area in self.layout.mergedAreas.inside(StyleArea(plan.source)).areas {
      var offset = plan.isForward ? plan.length : -plan.length
      while true {
        let copy = plan.moved(area, by: offset)
        guard target.touches(copy) else {
          break
        }
        guard target.contains(copy) else {
          throw FillError.incompleteCopy(area)
        }
        copies.append(copy)
        offset += plan.isForward ? plan.length : -plan.length
      }
    }
    let new = Set(copies)
    if let area = self.layout.mergedAreas.touching(target).areas.first(where: {
      !new.contains($0)
    }) {
      throw FillError.mergedCell(area)
    }
    return copies
  }
}
