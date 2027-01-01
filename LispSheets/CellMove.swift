//
//  CellMove.swift
//  LispSheets
//

import LispKitCS

///
/// Cells that the user has cut and pasted elsewhere. References to them follow.
///
nonisolated struct CellMove: Hashable, Sendable {
  let source: SheetID
  let area: StyleArea
  let target: SheetID
  let columns: Int
  let rows: Int

  init(source: SheetID, area: StyleArea, target: SheetID, columns: Int, rows: Int) {
    self.source = source
    self.area = area
    self.target = target
    self.columns = columns
    self.rows = rows
  }

  /// Moves a single cell within its sheet, e.g. into the first one of cells that are merged.
  init(movingContentAt source: CellPosition, to target: CellPosition, ofSheet sheet: SheetID) {
    self.init(source: sheet, area: StyleArea(source), target: sheet,
              columns: target.column - source.column, rows: target.row - source.row)
  }

  /// Were all cells moved to which `reference` refers? Otherwise, it stays as it is.
  func contains(_ reference: CSReference) -> Bool {
    func contains(_ indices: ClosedRange<Int>?, _ first: Int?, _ last: Int?) -> Bool {
      guard let indices else {
        return true
      }
      guard let first, let last else {
        return false
      }
      return indices.contains(first) && indices.contains(last)
    }
    let (from, to) = (reference.from, reference.to ?? reference.from)
    return !reference.isInvalid && contains(self.area.columns, from.column, to.column) &&
      contains(self.area.rows, from.row, to.row)
  }

  /// Returns a reference to the cells at their new position. `$` makes no difference.
  func moved(_ reference: CSReference) -> CSReference {
    func moved(_ coordinate: CSReference.Coordinate) -> CSReference.Coordinate {
      var coordinate = coordinate
      coordinate.column = coordinate.column.map { $0 + self.columns }
      coordinate.row = coordinate.row.map { $0 + self.rows }
      return coordinate
    }
    var reference = reference
    reference.from = moved(reference.from)
    reference.to = reference.to.map(moved)
    reference.text = CSReferenceName.text(of: reference)
    return reference
  }
}

nonisolated extension CSFormula {

  /// Returns the source of the formula after cells were moved from the sheet called `source` to the
  /// one called `target`, or nil if it stays the same. All of `moves` happen at once. `sheet` is
  /// the name of the sheet to which the formula belongs, and `newSheet` differs from it if the
  /// formula itself was moved to another sheet. Then, its other references need the name of the old
  /// sheet.
  func source(after moves: [CellMove],
              from source: String,
              to target: String,
              sheet: String,
              newSheet: String) -> String? {
    guard self.relocatable else {
      return nil
    }
    let scalars = Array(self.source.unicodeScalars)
    var result = String.UnicodeScalarView()
    var offset = 0
    for ref in self.references {
      // A reference such as `f().A1` has no name
      guard !ref.reference.isInvalid, let name = ref.inCurrentSheet ? sheet : ref.sheetName else {
        continue
      }
      let move = name == source ? moves.first { $0.contains(ref.reference) } : nil
      let newName = move == nil ? name : target
      let reference = move?.moved(ref.reference) ?? ref.reference
      var start = ref.offset
      var text = reference.text
      if newName != (ref.inCurrentSheet ? newSheet : name) {
        if start > 0 && scalars[start - 1] == "." {
          let old = Array(((ref.sheet ?? "self") + ".").unicodeScalars)
          guard start >= old.count, Array(scalars[(start - old.count)..<start]) == old else {
            continue
          }
          start -= old.count
        }
        let isBarred = start > 0 && scalars[start - 1] == "|"
        text = CSFormula.qualified(text, newName, self.syntax, isBarred: isBarred)
      } else if move == nil {
        continue
      }
      result.append(contentsOf: scalars[offset..<start])
      result.append(contentsOf: text.unicodeScalars)
      offset = ref.offset + ref.length
    }
    result.append(contentsOf: scalars[offset...])
    let new = String(result)
    return new == self.source ? nil : new
  }

  /// Returns a reference to a sheet, e.g. `Data.A1`. Other names than identifiers need quotes. In
  /// LispKit syntax, they surround the whole reference; `isBarred` tells that they are there.
  private static func qualified(_ reference: String,
                                _ sheet: String,
                                _ syntax: CSSyntax,
                                isBarred: Bool) -> String {
    switch syntax {
      case .cs:
        return CodeName.identifier(sheet) + "." + reference
      case .lispkit:
        let name = sheet.replacing("\\", with: "\\\\").replacing("|", with: "\\|")
        let symbol = name + "." + reference
        return isBarred || CodeName.isPlain(sheet) ? symbol : "|" + symbol + "|"
    }
  }
}

// MARK: - Sorting

nonisolated extension SortPlan {

  /// Returns the reference of a formula that moves by a number of rows. Relative references to
  /// sorted rows move with it, as if it was copied. All others stay: those to cells that are not
  /// sorted, and ranges that contain all sorted rows. In a range such as `C$2:C5`, which grows from
  /// row to row, only the relative end moves.
  func moved(_ reference: CSReference, byRows count: Int) -> CSReference {
    let (from, to) = (reference.from, reference.to ?? reference.from)
    if reference.isInvalid {
      return reference
    }
    if reference.to != nil, from.rowAbsolute == to.rowAbsolute, let start = from.row,
       let end = to.row, let first = self.rows.first, let last = self.rows.last,
       min(start, end) <= first && max(start, end) >= last {
      return reference
    }
    func moved(_ coordinate: CSReference.Coordinate) -> CSReference.Coordinate {
      var coordinate = coordinate
      if let row = coordinate.row, !coordinate.rowAbsolute,
         self.contains(row: row, columns: from.column, to.column) {
        coordinate.row = row + count
      }
      return coordinate
    }
    var reference = reference
    reference.from = moved(from)
    reference.to = reference.to.map(moved)
    guard reference.from != from || reference.to.map({ $0 != to }) ?? false else {
      return reference
    }
    guard reference.from.row ?? 0 >= 0 && reference.to?.row ?? 0 >= 0 else {
      return .invalid
    }
    reference.text = CSReferenceName.text(of: reference)
    return reference
  }
}

nonisolated extension CSFormula {

  /// Returns the source of the formula in `row` after sorting, or nil if it stays the same. `sheet`
  /// is the name of the sheet that is sorted, to which the formula belongs.
  func source(sortedBy plan: SortPlan, from row: Int, to target: Int, sheet: String) -> String? {
    guard self.relocatable else {
      return nil
    }
    let scalars = Array(self.source.unicodeScalars)
    var result = String.UnicodeScalarView()
    var offset = 0
    for ref in self.references where ref.inCurrentSheet || ref.sheetName == sheet {
      let reference = plan.moved(ref.reference, byRows: target - row)
      guard reference != ref.reference else {
        continue
      }
      var start = ref.offset
      var text = reference.text
      if reference.isInvalid && self.syntax == .lispkit {
        // LispKit ends a symbol at `#`, so `#REF` needs bars around it and the name of the sheet
        if start > 0 && scalars[start - 1] == "." {
          start -= (ref.sheet ?? "self").unicodeScalars.count + 1
        }
        if start == 0 || scalars[start - 1] != "|" {
          text = "|" + String(String.UnicodeScalarView(scalars[start..<ref.offset])) + text + "|"
        } else {
          start = ref.offset
        }
      }
      result.append(contentsOf: scalars[offset..<start])
      result.append(contentsOf: text.unicodeScalars)
      offset = ref.offset + ref.length
    }
    result.append(contentsOf: scalars[offset...])
    let new = String(result)
    return new == self.source ? nil : new
  }
}

nonisolated extension WorkbookSheet {

  /// Moves the tables whose region was moved within this sheet.
  mutating func moveTables(_ move: CellMove) {
    for (index, table) in self.tables.enumerated() {
      guard case .region(let area, let hasNames) = table.source,
            move.area.contains(CellPosition(column: area.columns.lowerBound,
                                            row: area.rows.lowerBound)),
            move.area.contains(CellPosition(column: area.columns.upperBound,
                                            row: area.rows.upperBound)) else {
        continue
      }
      self.tables[index].source = .region(CellArea(
        columns: (area.columns.lowerBound + move.columns)...(
          area.columns.upperBound + move.columns),
        rows: (area.rows.lowerBound + move.rows)...(area.rows.upperBound + move.rows)),
                                          hasNames: hasNames)
    }
  }
}
