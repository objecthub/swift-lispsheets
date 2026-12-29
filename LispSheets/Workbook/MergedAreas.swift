//
//  MergedAreas.swift
//  LispSheets
//

import Foundation

///
/// The merged cells of a sheet: rectangles that do not overlap, each with at least two cells. The
/// first cell of a rectangle, at the top left, has the content and the style. The others are
/// covered: they are empty, and the user cannot select them.
///
nonisolated struct MergedAreas: Hashable, Sendable {

  /// The rectangles, ordered by their first cells
  private(set) var areas: [CellArea] = []

  /// The number of rows of the highest rectangle, which limits where to look for one
  private var maxRowCount = 0

  init() {}

  /// Areas that are not valid or overlap with previous ones are left out.
  init(_ areas: some Sequence<CellArea>) {
    for area in areas {
      self.insert(area)
    }
  }

  var isEmpty: Bool {
    return self.areas.isEmpty
  }

  /// Returns the merged cell to which `pos` belongs.
  subscript(pos: CellPosition) -> CellArea? {
    guard !self.areas.isEmpty else {
      return nil
    }
    return self.candidates(pos.row...pos.row).first { $0.contains(pos) }
  }

  /// Does `pos` belong to a merged cell without being its first cell?
  func isCovered(_ pos: CellPosition) -> Bool {
    return self[pos].map { $0.first != pos } ?? false
  }

  /// The rectangles that can have cells in `rows`
  private func candidates(_ rows: ClosedRange<Int>) -> ArraySlice<CellArea> {
    let start = self.index { $0.rows.lowerBound > rows.lowerBound - self.maxRowCount }
    let end = self.index { $0.rows.lowerBound > rows.upperBound }
    return self.areas[start..<max(start, end)]
  }

  /// The index of the first rectangle for which `predicate` holds, which must hold for all after it
  private func index(where predicate: (CellArea) -> Bool) -> Int {
    var (low, high) = (0, self.areas.count)
    while low < high {
      let middle = (low + high) / 2
      if predicate(self.areas[middle]) {
        high = middle
      } else {
        low = middle + 1
      }
    }
    return low
  }

  /// Returns the merged cells that have cells in `area`.
  func touching(_ area: StyleArea) -> MergedAreas {
    guard !self.areas.isEmpty else {
      return self
    }
    let candidates = area.rows.map { self.candidates($0) } ?? self.areas[...]
    return MergedAreas(ordered: candidates.filter { area.touches($0) })
  }

  /// Returns the merged cells that are completely in `area`.
  func inside(_ area: StyleArea) -> MergedAreas {
    return MergedAreas(ordered: self.touching(area).areas.filter { area.contains($0) })
  }

  /// Returns the merged cells that belong to `area`, i.e. those whose first cell is in it.
  func starting(in area: StyleArea) -> MergedAreas {
    return MergedAreas(ordered: self.touching(area).areas.filter { area.contains($0.first) })
  }

  private init(ordered areas: [CellArea]) {
    self.areas = areas
    self.updateMaxRowCount()
  }

  private mutating func updateMaxRowCount() {
    self.maxRowCount = self.areas.reduce(0) { max($0, $1.rows.count) }
  }

  /// Returns the smallest rectangle with `area` that does not cut through a merged cell.
  func expanded(_ area: CellArea) -> CellArea {
    var result = area
    while true {
      let new = self.touching(StyleArea(result)).areas.reduce(result) { $0.union($1) }
      if new == result {
        return result
      }
      result = new
    }
  }

  /// Returns false, and changes nothing, if `area` is not valid or overlaps with a merged cell.
  @discardableResult
  mutating func insert(_ area: CellArea) -> Bool {
    guard area.columns.count > 1 || area.rows.count > 1, area.columns.lowerBound >= 0,
          area.rows.lowerBound >= 0, area.columns.upperBound <= CellPosition.maxColumn,
          self.touching(StyleArea(area)).isEmpty else {
      return false
    }
    self.areas.insert(area, at: self.index { $0.first > area.first })
    self.maxRowCount = max(self.maxRowCount, area.rows.count)
    return true
  }

  mutating func remove(_ other: MergedAreas) {
    guard !other.isEmpty else {
      return
    }
    let removed = Set(other.areas)
    self.areas.removeAll { removed.contains($0) }
    self.updateMaxRowCount()
  }
}

nonisolated extension CellArea {

  /// The cell at the top left
  var first: CellPosition {
    return CellPosition(column: self.columns.lowerBound, row: self.rows.lowerBound)
  }

  func union(_ other: CellArea) -> CellArea {
    return CellArea(columns: min(self.columns.lowerBound, other.columns.lowerBound)...max(
                      self.columns.upperBound, other.columns.upperBound),
                    rows: min(self.rows.lowerBound, other.rows.lowerBound)...max(
                      self.rows.upperBound, other.rows.upperBound))
  }

  /// Is one side of the cell at `pos` at the edge of the area?
  func isEdge(_ side: CellBorders.Side, of pos: CellPosition) -> Bool {
    return pos.neighbor(at: side).map { !self.contains($0) } ?? true
  }
}

nonisolated extension StyleArea {

  init(_ area: CellArea) {
    self.init(columns: area.columns, rows: area.rows)
  }

  init(_ pos: CellPosition) {
    self.init(columns: pos.column...pos.column, rows: pos.row...pos.row)
  }

  /// Are all cells of `area` in this one?
  func contains(_ area: CellArea) -> Bool {
    func contains(_ indices: ClosedRange<Int>?, _ other: ClosedRange<Int>) -> Bool {
      return indices.map { $0.contains(other.lowerBound) && $0.contains(other.upperBound) } ?? true
    }
    return contains(self.columns, area.columns) && contains(self.rows, area.rows)
  }

  /// Is one of the cells of `area` in this one?
  func touches(_ area: CellArea) -> Bool {
    return (self.columns?.overlaps(area.columns) ?? true) &&
      (self.rows?.overlaps(area.rows) ?? true)
  }
}

///
/// Why cells cannot be pasted
///
nonisolated enum MergedCellError: LocalizedError, Equatable {
  /// Only some of the cells of a merged one would be replaced
  case partiallyReplaced(CellArea)
  /// A cell would get content although it is covered
  case covered(CellPosition, CellArea)

  var errorDescription: String? {
    switch self {
      case .partiallyReplaced(let area):
        return "The cells \(area) are merged, and only some of them would be replaced. Unmerge " +
          "them first, or paste somewhere else."
      case .covered(let pos, let area):
        return "The cell \(pos) belongs to the merged cell \(area) and cannot have content of " +
          "its own. Unmerge it first, or paste somewhere else."
    }
  }
}

// MARK: - Merging

///
/// Which cells of a rectangle are merged with each other
///
nonisolated enum MergeDirection: CaseIterable, Sendable {
  /// All cells become a single one
  case all
  /// The cells of each row become one
  case horizontal
  /// The cells of each column become one
  case vertical

  /// Is there anything to merge in `area`?
  func applies(to area: CellArea) -> Bool {
    switch self {
      case .all:
        return area.columns.count > 1 || area.rows.count > 1
      case .horizontal:
        return area.columns.count > 1
      case .vertical:
        return area.rows.count > 1
    }
  }

  /// The merged cells into which `area` is divided
  func areas(of area: CellArea) -> [CellArea] {
    switch self {
      case .all:
        return [area]
      case .horizontal:
        return area.rows.map { CellArea(columns: area.columns, rows: $0...$0) }
      case .vertical:
        return area.columns.map { CellArea(columns: $0...$0, rows: area.rows) }
    }
  }
}

///
/// What happens to the contents of cells that are merged
///
nonisolated struct MergePlan: Sendable {

  /// The rectangle with all cells
  let area: CellArea

  /// The new merged cells
  let areas: [CellArea]

  /// The first contents that are not yet in the first cells
  private(set) var moved: [(source: CellPosition, target: CellPosition)] = []

  /// The cells that are empty afterwards, including those whose content moves
  private(set) var emptied: [CellPosition] = []

  /// The cells whose content stays
  private(set) var kept: [CellPosition] = []

  /// Merged cells in `area` become part of the new ones as a whole.
  init(_ area: CellArea, _ direction: MergeDirection, in sheet: WorkbookSheet) {
    self.area = sheet.layout.mergedAreas.expanded(area)
    self.areas = direction.areas(of: self.area)
    let contents = Dictionary(grouping: sheet.contents(in: self.area)) { pos in
      switch direction {
        case .all:
          return 0
        case .horizontal:
          return pos.row
        case .vertical:
          return pos.column
      }
    }
    for area in self.areas {
      let key = direction == .all ? 0 :
        direction == .horizontal ? area.first.row : area.first.column
      guard let cells = contents[key], let first = cells.first else {
        continue
      }
      self.kept.append(first)
      if first != area.first {
        self.moved.append((first, area.first))
      }
      self.emptied += cells.filter { $0 != area.first }
    }
  }

  /// The number of cells whose content gets lost
  var lostCount: Int {
    return self.emptied.count - self.moved.count
  }

  func moves(ofSheet id: SheetID) -> [CellMove] {
    return self.moved.map { CellMove(movingContentAt: $0.source, to: $0.target, ofSheet: id) }
  }
}

nonisolated extension WorkbookSheet {

  /// Returns the cells in `area` that have content, row by row.
  func contents(in area: CellArea) -> [CellPosition] {
    return self.cells.filter { $0.value.content != nil && area.contains($0.key) }.keys.sorted()
  }

  /// Merges cells after their contents were moved. The old merged cells were split before.
  mutating func merge(_ plan: MergePlan, workbookStyle: CellStyle) {
    for area in plan.areas {
      self.merge(area, workbookStyle: workbookStyle)
    }
  }

  /// Splits the merged cells that become part of new ones.
  mutating func split(for plan: MergePlan) {
    self.layout.mergedAreas.remove(self.layout.mergedAreas.inside(StyleArea(plan.area)))
  }

  /// Merges the cells in `area`. Only the first cell may have content. All cells get its style. The
  /// borders at the edge stay, and those inside disappear.
  private mutating func merge(_ area: CellArea, workbookStyle: CellStyle) {
    guard self.layout.mergedAreas.insert(area) else {
      return
    }
    let look = self.effectiveStyle(at: area.first, workbookStyle: workbookStyle)
    let looks = WorkbookSheet.looks(look, ofMerged: area) {
      self.border($0, at: $1, workbookStyle: workbookStyle)
    }
    self.setLooks(looks, own: self.cells[area.first]?.style, workbookStyle)
  }

  /// Gives a cell the style of another one, whose content it gets. Its borders stay.
  mutating func copyLook(from source: CellPosition,
                         to target: CellPosition,
                         workbookStyle: CellStyle) {
    var look = self.effectiveStyle(at: source, workbookStyle: workbookStyle)
    look.borders = nil
    for side in CellBorders.Side.allCases {
      look.setBorder(self.border(side, at: target, workbookStyle: workbookStyle), side)
    }
    self.setLook(look, own: self.cells[source]?.style, at: target, workbookStyle)
  }

  /// Returns the looks of the cells of a merged one, which only differ in their borders. `border`
  /// returns those at the edge.
  private static func looks(_ look: CellStyle,
                            ofMerged area: CellArea,
                            border: (CellBorders.Side, CellPosition) -> CellBorders.Edge?)
      -> [(CellPosition, CellStyle)] {
    var looks: [(CellPosition, CellStyle)] = []
    for row in area.rows {
      for column in area.columns {
        let pos = CellPosition(column: column, row: row)
        var look = look
        look.borders = nil
        for side in CellBorders.Side.allCases where area.isEdge(side, of: pos) {
          look.setBorder(border(side, pos), side)
        }
        looks.append((pos, look))
      }
    }
    return looks
  }

  private mutating func setLooks(_ looks: [(CellPosition, CellStyle)],
                                 own: CellStyle?,
                                 _ workbookStyle: CellStyle) {
    for (pos, look) in looks {
      self.setLook(look, own: own, at: pos, workbookStyle)
    }
  }

  /// Gives the covered cells the look of the first one after its style was replaced, e.g. by
  /// pasting. The borders of the first cell surround the merged one.
  mutating func spreadLook(ofMerged area: CellArea, workbookStyle: CellStyle) {
    let look = self.effectiveStyle(at: area.first, workbookStyle: workbookStyle)
    let looks = WorkbookSheet.looks(look, ofMerged: area) { side, _ in
      self.border(side, at: area.first, workbookStyle: workbookStyle)
    }
    self.setLooks(looks, own: self.cells[area.first]?.style, workbookStyle)
  }

  /// Gives the cells of a merged one, or the only cell that is left of it, the look that the merged
  /// cell `area` has in `old`. The borders at its edge come from the first and the last cell.
  mutating func setLook(ofMerged new: CellArea,
                        like area: CellArea,
                        in old: WorkbookSheet,
                        workbookStyle: CellStyle) {
    let last = CellPosition(column: area.columns.upperBound, row: area.rows.upperBound)
    let look = old.effectiveStyle(at: area.first, workbookStyle: workbookStyle)
    let looks = WorkbookSheet.looks(look, ofMerged: new) { side, _ in
      old.border(side, at: side == .top || side == .left ? area.first : last,
                 workbookStyle: workbookStyle)
    }
    self.setLooks(looks, own: old.cells[area.first]?.style, workbookStyle)
  }

  /// Gives the cells their look that were inserted into a merged cell. The borders at the edge
  /// continue those of the cells before.
  mutating func setLook(ofInserted indices: Range<Int>,
                        affectsRows: Bool,
                        inMerged area: CellArea,
                        workbookStyle: CellStyle) {
    let look = self.effectiveStyle(at: area.first, workbookStyle: workbookStyle)
    let own = self.cells[area.first]?.style
    let sides: [CellBorders.Side] = affectsRows ? [.left, .right] : [.top, .bottom]
    for other in affectsRows ? area.columns : area.rows {
      func position(_ index: Int) -> CellPosition {
        return affectsRows ? CellPosition(column: other, row: index) :
          CellPosition(column: index, row: other)
      }
      let previous = position(indices.lowerBound - 1)
      var look = look
      look.borders = nil
      for side in sides where area.isEdge(side, of: previous) {
        look.setBorder(self.border(side, at: previous, workbookStyle: workbookStyle), side)
      }
      for index in indices {
        self.setLook(look, own: own, at: position(index), workbookStyle)
      }
    }
  }

  // MARK: - Pasting

  /// Returns the merged cell into which a single cell is pasted. It stays merged.
  func mergedArea(filledBy target: CellClip.Target) -> CellArea? {
    guard target.area.count == 1, let column = target.area.columns?.lowerBound,
          let row = target.area.rows?.lowerBound else {
      return nil
    }
    let pos = CellPosition(column: column, row: row)
    return self.layout.mergedAreas[pos].flatMap { $0.first == pos ? $0 : nil }
  }

  /// Replaces the merged cells where `clip` is pasted with those of the clip. If only contents or
  /// only styles are pasted, the merged cells stay. Throws an error if this is not possible.
  mutating func pasteMergedAreas(_ clip: CellClip,
                                 _ part: CellClip.Part,
                                 to target: CellClip.Target) throws {
    guard self.mergedArea(filledBy: target) == nil else {
      return
    }
    let old = self.layout.mergedAreas.touching(target.area)
    if part == .all {
      if let area = old.areas.first(where: { !target.area.contains($0) }) {
        throw MergedCellError.partiallyReplaced(area)
      }
      self.layout.mergedAreas.remove(old)
      for area in clip.sheet.layout.mergedAreas.areas {
        for rows in target.rowOffsets {
          for columns in target.columnOffsets {
            self.layout.mergedAreas.insert(CellArea(
              columns: (area.columns.lowerBound + columns)...(area.columns.upperBound + columns),
              rows: (area.rows.lowerBound + rows)...(area.rows.upperBound + rows)))
          }
        }
      }
    } else if part.includesContents && !old.isEmpty {
      for pos in clip.sheet.cells.keys.sorted() where clip.content(at: pos, part) != nil {
        for rows in target.rowOffsets {
          for columns in target.columnOffsets {
            let new = CellPosition(column: pos.column + columns, row: pos.row + rows)
            if let area = old[new], area.first != new {
              throw MergedCellError.covered(new, area)
            }
          }
        }
      }
    }
  }
}
