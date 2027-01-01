//
//  IndexMove.swift
//  LispSheets
//

import Foundation
import LispKitCS

///
/// Columns or rows that leave their place and are inserted somewhere else in the same sheet
///
nonisolated struct IndexMove: Hashable, Sendable {

  /// Are columns moved? Otherwise, these are rows.
  let isColumns: Bool

  /// The columns or rows that are moved
  let indices: ClosedRange<Int>

  /// The column or row before which they are inserted, counted before the move. It is the number of
  /// all of them if they are moved to the end.
  let target: Int

  /// Does everything stay where it is?
  var isEmpty: Bool {
    return self.indices.lowerBound...(self.indices.upperBound + 1) ~= self.target
  }

  /// Where the columns or rows are afterwards
  var newIndices: ClosedRange<Int> {
    let count = self.indices.count
    let first = self.target > self.indices.upperBound ? self.target - count :
      min(self.target, self.indices.lowerBound)
    return first...(first + count - 1)
  }

  /// What the move is called in the menu for undo
  var actionName: String {
    return "Move " + (self.isColumns ? "Column" : "Row") + (self.indices.count == 1 ? "" : "s")
  }

  /// Returns the new index of a column or row.
  func moved(_ index: Int) -> Int {
    guard !self.isEmpty else {
      return index
    }
    if self.indices.contains(index) {
      return index - self.indices.lowerBound + self.newIndices.lowerBound
    } else if index > self.indices.upperBound && index < self.target {
      return index - self.indices.count
    } else if index < self.indices.lowerBound && index >= self.target {
      return index + self.indices.count
    }
    return index
  }

  /// Returns the new bounds of a range, e.g. of a reference. It follows if all of it is moved.
  /// Otherwise, it consists of what stays, and it contains the moved columns or rows if they are
  /// inserted in the middle of it, or at its edge if they came from it. If `joinsStart` is false,
  /// they do not belong to it when they are inserted before its first one.
  func moved(_ range: ClosedRange<Int>, joinsStart: Bool = true) -> ClosedRange<Int> {
    let (lower, upper) = (range.lowerBound, range.upperBound)
    let (first, last) = (self.indices.lowerBound, self.indices.upperBound)
    guard !self.isEmpty else {
      return range
    }
    if first <= lower && upper <= last {
      return self.moved(lower)...self.moved(upper)
    }
    // The first and the last one that stay
    var newLower = self.moved(self.indices.contains(lower) ? last + 1 : lower)
    var newUpper = self.moved(self.indices.contains(upper) ? first - 1 : upper)
    if lower <= first && last <= upper {
      if joinsStart && self.newIndices.upperBound == newLower - 1 {
        newLower = self.newIndices.lowerBound
      } else if self.newIndices.lowerBound == newUpper + 1 {
        newUpper = self.newIndices.upperBound
      }
    }
    return newLower...newUpper
  }

  /// Returns the new number of the first `count` columns or rows that are frozen. The ones that are
  /// inserted among them are frozen, too.
  func moved(frozen count: Int) -> Int {
    guard !self.isEmpty, count > 0 else {
      return count
    }
    let moved = self.indices.clamped(to: 0...max(count - 1, self.indices.lowerBound))
    let left = self.indices.lowerBound < count ? moved.count : 0
    let isInside = self.target < count ||
      self.target == count && self.indices.upperBound < count
    return count - left + (isInside ? self.indices.count : 0)
  }

  /// Moves values that belong to columns or rows.
  func moved<T>(_ values: [Int: T]) -> [Int: T] {
    return Dictionary(uniqueKeysWithValues: values.map { (self.moved($0.key), $0.value) })
  }

  /// Moves indices, e.g. the hidden ones.
  func moved(_ indices: IndexRanges) -> IndexRanges {
    var result = IndexRanges()
    let edges = Set([self.indices.lowerBound, self.indices.upperBound + 1, self.target]).sorted()
    for range in indices.ranges {
      // The parts between the edges stay together
      var start = range.lowerBound
      for edge in edges + [range.upperBound + 1] where start < edge && edge <= range.upperBound + 1 {
        result.insert(self.moved(start)...self.moved(edge - 1))
        start = edge
      }
    }
    return result
  }

  func moved(_ pos: CellPosition) -> CellPosition {
    return self.isColumns ? CellPosition(column: self.moved(pos.column), row: pos.row) :
      CellPosition(column: pos.column, row: self.moved(pos.row))
  }

  func moved(_ area: CellArea, joinsStart: Bool = true) -> CellArea {
    return self.isColumns ?
      CellArea(columns: self.moved(area.columns, joinsStart: joinsStart), rows: area.rows) :
      CellArea(columns: area.columns, rows: self.moved(area.rows, joinsStart: joinsStart))
  }
}

nonisolated extension SheetLayout {

  /// Does the sheet have the columns or rows that are moved, and their new place?
  func permits(_ move: IndexMove) -> Bool {
    let count = move.isColumns ? self.columnCount : self.rowCount
    return move.indices.lowerBound >= 0 && move.indices.upperBound < count &&
      0...count ~= move.target
  }
}

///
/// Why columns or rows cannot be moved
///
nonisolated enum MoveError: LocalizedError, Equatable {
  /// A merged cell would cover a cell with content, which is given with its position before the move
  case covered(CellPosition, CellArea)
  /// Two merged cells would overlap
  case overlapping(CellArea, CellArea)
  /// The names of the columns of a table would move without the table
  case tableNames(String)

  var errorDescription: String? {
    switch self {
      case .covered(let pos, let area):
        return "The merged cell \(area) would cover the content of \(pos). Unmerge it first, or " +
          "move to another place."
      case .overlapping(let first, let second):
        return "The merged cells \(first) and \(second) would overlap. Unmerge one of them " +
          "first, or move to another place."
      case .tableNames(let name):
        return "The names of the columns of the table “\(name)” would move. Move the whole table, " +
          "or only the rows below them."
    }
  }
}

///
/// What happens to a sheet when columns or rows are moved
///
nonisolated struct MovePlan: Sendable {

  let move: IndexMove

  /// The merged cells after the move
  private(set) var mergedAreas = MergedAreas()

  /// The merged cells that become larger or smaller, before and after the move
  private(set) var changedAreas: [(old: CellArea, new: CellArea)] = []

  /// The contents of merged cells that lose their first column or row. They stay in the merged
  /// cell, so they do not go where their old cell goes.
  private var contents: [CellPosition: CellPosition] = [:]

  /// Throws an error if the move is not possible in `sheet`.
  init(_ move: IndexMove, in sheet: WorkbookSheet) throws {
    self.move = move
    for table in sheet.tables where !move.isColumns {
      if case .region(let area, true) = table.source, move.indices.contains(area.rows.lowerBound),
         !move.indices.contains(area.rows.upperBound) {
        throw MoveError.tableNames(table.name)
      }
    }
    var origins: [CellPosition: CellArea] = [:]
    for area in sheet.layout.mergedAreas.areas {
      let new = move.moved(area)
      let last = CellPosition(column: area.columns.upperBound, row: area.rows.upperBound)
      let newLast = CellPosition(column: new.columns.upperBound, row: new.rows.upperBound)
      if move.moved(area.first) != new.first || move.moved(last) != newLast ||
          new.columns.count != area.columns.count || new.rows.count != area.rows.count {
        self.changedAreas.append((area, new))
        if move.moved(area.first) != new.first {
          self.contents[area.first] = new.first
        }
      }
      origins[new.first] = area
      if !self.mergedAreas.insert(new) && (new.columns.count > 1 || new.rows.count > 1) {
        let other = self.mergedAreas.touching(StyleArea(new)).areas.first
        throw MoveError.overlapping(area, other.flatMap { origins[$0.first] } ?? area)
      }
    }
    if !self.changedAreas.isEmpty {
      for pos in sheet.cells.keys.sorted() where sheet.cells[pos]?.content != nil {
        let target = self.target(of: pos)
        if self.mergedAreas.isCovered(target), let area = self.mergedAreas[target] {
          throw MoveError.covered(pos, origins[area.first] ?? area)
        }
      }
    }
  }

  /// Returns where the content of a cell goes.
  func target(of pos: CellPosition) -> CellPosition {
    return self.contents[pos] ?? self.move.moved(pos)
  }

  /// Moves values that belong to the contents of cells, e.g. their results.
  func moved<T>(_ values: [CellPosition: T]) -> [CellPosition: T] {
    return Dictionary(values.map { (self.target(of: $0.key), $0.value) }) { first, _ in first }
  }

  /// Returns a reference to the same cells after the move. `$` makes no difference.
  func moved(_ reference: CSReference) -> CSReference {
    var result = reference
    if reference.isInvalid {
      return reference
    } else if let to = reference.to {
      let path: WritableKeyPath<CSReference.Coordinate, Int?> = self.move.isColumns ? \.column : \.row
      guard let first = reference.from[keyPath: path], let last = to[keyPath: path] else {
        // Whole columns when rows are moved, or whole rows when columns are moved
        return reference
      }
      let range = self.move.moved(min(first, last)...max(first, last))
      result.from[keyPath: path] = first <= last ? range.lowerBound : range.upperBound
      result.to?[keyPath: path] = first <= last ? range.upperBound : range.lowerBound
    } else if let column = reference.from.column, let row = reference.from.row {
      let target = self.target(of: CellPosition(column: column, row: row))
      result.from.column = target.column
      result.from.row = target.row
    } else if self.move.isColumns {
      result.from.column = reference.from.column.map { self.move.moved($0) }
    } else {
      result.from.row = reference.from.row.map { self.move.moved($0) }
    }
    result.text = CSReferenceName.text(of: result)
    return result
  }
}

nonisolated extension CSFormula {

  /// Returns the source of the formula after columns or rows of the sheet called `name` were moved,
  /// or nil if it stays the same. `isInSheet` tells whether the formula belongs to this sheet.
  func source(after plan: MovePlan, ofSheet name: String, isInSheet: Bool) -> String? {
    return self.source(ofSheet: name, isInSheet: isInSheet) { plan.moved($0) }
  }

  /// Returns the source of the formula with other references to the sheet called `name`, or nil if it
  /// stays the same. `isInSheet` tells whether the formula belongs to this sheet.
  func source(ofSheet name: String,
              isInSheet: Bool,
              _ moved: (CSReference) throws -> CSReference) rethrows -> String? {
    guard self.relocatable else {
      return nil
    }
    let scalars = Array(self.source.unicodeScalars)
    var result = String.UnicodeScalarView()
    var offset = 0
    for ref in self.references where ref.inCurrentSheet ? isInSheet : ref.sheetName == name {
      let reference = try moved(ref.reference)
      if reference != ref.reference {
        result.append(contentsOf: scalars[offset..<ref.offset])
        result.append(contentsOf: reference.text.unicodeScalars)
        offset = ref.offset + ref.length
      }
    }
    guard offset > 0 else {
      return nil
    }
    result.append(contentsOf: scalars[offset...])
    return String(result)
  }
}

// MARK: - Moving in the document

nonisolated extension WorkbookSheet {

  /// Moves the columns or rows with their cells, sizes and styles. Merged cells, tables and views
  /// adapt. The formulas are not changed here.
  mutating func move(_ plan: MovePlan, workbookStyle: CellStyle) {
    let (old, move) = (self, plan.move)
    self.cells = Dictionary(uniqueKeysWithValues: old.cells.map { (move.moved($0.key), $0.value) })
    if move.isColumns {
      self.layout.columnWidths = move.moved(old.layout.columnWidths)
      self.layout.hiddenColumns = move.moved(old.layout.hiddenColumns)
      self.layout.frozenColumns = move.moved(frozen: old.layout.frozenColumns)
      self.styles.columns = move.moved(old.styles.columns)
    } else {
      self.layout.rowHeights = move.moved(old.layout.rowHeights)
      self.layout.hiddenRows = move.moved(old.layout.hiddenRows)
      self.layout.frozenRows = move.moved(frozen: old.layout.frozenRows)
      self.styles.rows = move.moved(old.styles.rows)
    }
    self.layout.mergedAreas = plan.mergedAreas
    for (area, new) in plan.changedAreas {
      // The content stays in the merged cell, even if its first cell leaves
      let content = old.cells[area.first]?.content
      self.setContent(nil, at: move.moved(area.first))
      self.setContent(content, at: new.first)
      self.setLook(ofMerged: new, like: area, in: old, workbookStyle: workbookStyle)
    }
    for (index, table) in old.tables.enumerated() {
      if case .region(let area, let hasNames) = table.source {
        // A row that is inserted before the table is not a part of it
        let source = TableSource.region(move.moved(area, joinsStart: move.isColumns),
                                        hasNames: hasNames)
        self.tables[index] = self.table(table, with: source, from: old) {
          move.isColumns ? move.moved($0) : $0
        }
      }
    }
    for index in self.views.indices {
      self.views[index].apply(move)
    }
  }
}

nonisolated extension Workbook {

  /// Moves columns or rows of a sheet. `sources` are the new sources of the formulas of all sheets
  /// that refer to moved cells, for their old positions.
  mutating func move(_ plan: MovePlan,
                     ofSheet id: SheetID,
                     sources: [SheetID: [CellPosition: String]]) {
    for index in self.sheets.indices {
      for (pos, source) in sources[self.sheets[index].id] ?? [:] {
        if case .formula(_, let syntax) = self.sheets[index].cells[pos]?.content {
          self.sheets[index].cells[pos]?.content = .formula(source, syntax: syntax)
        }
      }
      if self.sheets[index].id == id {
        self.sheets[index].move(plan, workbookStyle: self.settings.style)
      }
    }
  }
}
