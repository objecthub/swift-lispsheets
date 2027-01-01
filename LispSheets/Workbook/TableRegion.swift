//
//  TableRegion.swift
//  LispSheets
//

import Foundation

///
/// How tables that consist of cells follow changes of their sheet
///
nonisolated extension WorkbookSheet {

  // MARK: - Names of columns

  /// The name of a column if the user has typed it into the cell. Formulas can compute names, too,
  /// but these only follow when the table is loaded.
  func typedName(at pos: CellPosition) -> String? {
    return WorkbookSheet.typedName(self.cells[pos]?.content)
  }

  private static func typedName(_ content: CellContent?) -> String? {
    guard case .value(let value, _) = content, let name = value.string, !name.isEmpty else {
      return nil
    }
    return name
  }

  /// The names that are typed into the first row of a table, by the columns of the sheet
  private func typedNames(of source: TableSource) -> [Int: String] {
    guard let row = source.nameRow, let area = source.area else {
      return [:]
    }
    return Dictionary(uniqueKeysWithValues: area.columns.compactMap { column in
      self.typedName(at: CellPosition(column: column, row: row)).map { (column, $0) }
    })
  }

  // MARK: - Changing the area

  /// Returns the table with another area. Its columns keep their names and types. `old` is the sheet
  /// before the change, and `moved` returns the new index of a column, or nil if it was deleted.
  func table(_ table: TableDefinition,
             with source: TableSource,
             from old: WorkbookSheet,
             moved: (Int) -> Int? = { $0 }) -> TableDefinition {
    var result = table
    result.source = source
    guard let oldArea = table.source.area, let area = source.area else {
      return result
    }
    // Where the columns of the new area were; the others are new
    var origins: [Int: Int] = [:]
    for column in oldArea.columns {
      if let new = moved(column), area.columns.contains(new) {
        origins[new] = column
      }
    }
    if source.nameRow != nil {
      let oldNames = old.typedNames(of: table.source)
      let kept = Set(origins.values.compactMap { oldNames[$0] })
      let removed = Set(oldNames.values).subtracting(kept)
      guard !table.columns.isEmpty else {
        result.removeColumns(removed)
        return result
      }
      let hasAll = Set(oldNames.values).isSubset(of: table.columns.map(\.name))
      result.removeColumns(removed)
      if hasAll {
        let names = self.typedNames(of: source)
        for column in area.columns where origins[column] == nil {
          if let name = names[column], !result.columns.contains(where: { $0.name == name }) {
            result.columns.append(TableColumn(name, .automatic))
          }
        }
      }
    } else if table.columns.isEmpty || table.columns.count == oldArea.columns.count {
      let columns = table.positionalColumns
      var names = Set(columns.map(\.name))
      result.columns = area.columns.map { column in
        if let origin = origins[column] {
          return columns[origin - oldArea.columns.lowerBound]
        }
        var number = 1
        while !names.insert(TableColumn.placeholderName(number)).inserted {
          number += 1
        }
        return TableColumn(TableColumn.placeholderName(number), .automatic)
      }
    } else {
      // Only the first columns of the area belong to the table
      result.columns = area.columns.compactMap { column in
        origins[column].flatMap { origin in
          let position = origin - oldArea.columns.lowerBound
          return position < table.columns.count ? table.columns[position] : nil
        }
      }
    }
    return self.simplified(result)
  }

  /// Returns the table with or without the names of its columns in the first row. The columns keep
  /// their types.
  func table(_ table: TableDefinition, hasNames: Bool) -> TableDefinition {
    guard case .region(let area, !hasNames) = table.source else {
      return table
    }
    var result = table
    result.source = .region(area, hasNames: hasNames)
    let names = self.typedNames(of: .region(area))
    let positions = Dictionary(uniqueKeysWithValues: area.columns.enumerated().map { ($1, $0) })
    // The widths stay with the columns, too
    let oldColumns = table.positionalColumns
    var widths: [String: Double] = [:]
    for (column, position) in positions {
      let name = names[column]
      let old = !hasNames ? name : position < oldColumns.count ? oldColumns[position].name : nil
      if let old, let width = table.columnWidths[old],
         let new = hasNames ? name : TableColumn.placeholderName(position + 1) {
        widths[new] = width
      }
    }
    result.columnWidths = widths
    guard !table.columns.isEmpty else {
      return result
    }
    if hasNames {
      result.columns = zip(area.columns, table.columns).compactMap { column, old in
        names[column].map { TableColumn($0, old.type) }
      }
    } else {
      result.columns = area.columns.enumerated().map { position, column in
        let old = names[column].flatMap { name in table.columns.first { $0.name == name } }
        return TableColumn(TableColumn.placeholderName(position + 1), old?.type ?? .automatic)
      }
    }
    return self.simplified(result)
  }

  /// Without types or names of its own, a table just has the columns that are in its cells.
  func simplified(_ table: TableDefinition) -> TableDefinition {
    guard let area = table.source.area, table.columns.allSatisfy({
      $0.type == .automatic && $0.unknown == UnknownFields()
    }) else {
      return table
    }
    let names: [String]
    if table.source.nameRow == nil {
      names = (1...area.columns.count).map { TableColumn.placeholderName($0) }
    } else {
      let typed = self.typedNames(of: table.source)
      names = area.columns.compactMap { typed[$0] }
    }
    guard table.columns.map(\.name) == names else {
      return table
    }
    var result = table
    result.columns = []
    return result
  }

  // MARK: - Edits of the user

  /// How tables follow an edit of cells
  struct TableUpdate {
    var tables: [TableDefinition]
    /// New names of columns, which formulas have to follow
    var renames: [Rename] = []

    struct Rename: Hashable {
      let table: String
      let old: String
      let new: String
    }

    func nameChanges(ofSheet sheet: String) -> [NameChange] {
      return self.renames.map {
        NameChange(kind: .column(sheet: sheet, table: $0.table), old: $0.old, new: $0.new)
      }
    }
  }

  /// Could tables follow an edit of these cells? This is quick, since most edits do not concern
  /// them.
  func concernsTables(_ positions: some Sequence<CellPosition>) -> Bool {
    let areas = self.tables.compactMap { table in
      table.source.area.map { (area: $0, nameRow: table.source.nameRow) }
    }
    return !areas.isEmpty && positions.contains { pos in
      areas.contains {
        $0.area.columns.contains(pos.column) &&
          (pos.row == $0.nameRow || pos.row == $0.area.rows.upperBound + 1)
      }
    }
  }

  /// Returns how the tables of this sheet follow an edit of the cells `edited`, of which `content`
  /// returns the new contents; nil if they stay as they are. A table gets the row below it if there
  /// are values now, but no formulas, which are often a total. If a cell with the name of a column
  /// has changed, the column has the new name.
  func tableUpdate(for edited: Set<CellPosition>,
                  content: (CellPosition) -> CellContent?) -> TableUpdate? {
    guard self.concernsTables(edited) else {
      return nil
    }
    var update = TableUpdate(tables: self.tables)
    for index in self.tables.indices {
      self.followNames(ofTableAt: index, edited, content, &update)
      if let area = self.tables[index].source.area {
        let others = update.tables.indices.filter { $0 != index }.compactMap {
          update.tables[$0].source.area
        }
        let rows = self.newRows(below: area, others, edited, content)
        if rows > 0, case .region(_, let hasNames) = self.tables[index].source {
          update.tables[index].source = .region(
            CellArea(columns: area.columns,
                     rows: area.rows.lowerBound...(area.rows.upperBound + rows)),
            hasNames: hasNames)
        }
      }
    }
    return update.tables == self.tables && update.renames.isEmpty ? nil : update
  }

  private func newRows(below area: CellArea,
                       _ others: [CellArea],
                       _ edited: Set<CellPosition>,
                       _ content: (CellPosition) -> CellContent?) -> Int {
    func cells(_ row: Int) -> [CellPosition] {
      return area.columns.map { CellPosition(column: $0, row: row) }
    }
    let last = area.rows.upperBound
    guard cells(last).contains(where: { content($0) != nil }) else {
      return 0
    }
    var count = 0
    while true {
      let row = last + count + 1
      let cells = cells(row)
      guard cells.contains(where: { edited.contains($0) && content($0) != nil }),
            cells.allSatisfy({ self.cells[$0]?.content == nil }),
            !cells.contains(where: { content($0)?.isFormula ?? false }),
            !others.contains(where: {
              $0.rows.contains(row) && $0.columns.overlaps(area.columns)
            }) else {
        return count
      }
      count += 1
    }
  }

  private func followNames(ofTableAt index: Int,
                           _ edited: Set<CellPosition>,
                           _ content: (CellPosition) -> CellContent?,
                           _ update: inout TableUpdate) {
    let table = self.tables[index]
    guard let row = table.source.nameRow, let area = table.source.area else {
      return
    }
    let positions = area.columns.map { CellPosition(column: $0, row: row) }
      .filter { edited.contains($0) }
    guard !positions.isEmpty else {
      return
    }
    let old = self.typedNames(of: table.source)
    var new = old
    for pos in positions {
      new[pos.column] = WorkbookSheet.typedName(content(pos))
    }
    let (oldNames, newNames) = (Set(old.values), Set(new.values))
    var columns = table.columns
    var renames: [String: String] = [:]
    for pos in positions {
      guard old[pos.column] != new[pos.column] else {
        continue
      }
      guard let name = new[pos.column] else {
        // The column no longer exists if nothing is left of it
        if content(pos) == nil, let oldName = old[pos.column], !newNames.contains(oldName),
           area.rows.allSatisfy({ content(CellPosition(column: pos.column, row: $0)) == nil }) {
          columns.removeAll { $0.name == oldName }
        }
        continue
      }
      guard !oldNames.contains(name), new.values.count(where: { $0 == name }) == 1 else {
        continue
      }
      if let oldName = old[pos.column] {
        if !newNames.contains(oldName), old.values.count(where: { $0 == oldName }) == 1 {
          renames[oldName] = name
        }
      } else if !columns.isEmpty, !columns.contains(where: { $0.name == name }) {
        // The user may have deleted the old name before typing the new one
        let missing = columns.filter { !newNames.contains($0.name) }
        let isTyped = area.columns.allSatisfy {
          !(content(CellPosition(column: $0, row: row))?.isFormula ?? false)
        }
        if missing.count == 1, isTyped, positions.count == 1 {
          renames[missing[0].name] = name
        } else if missing.isEmpty {
          columns.append(TableColumn(name, .automatic))
        }
      }
    }
    update.tables[index].columns = columns
    update.tables[index].renameColumns(renames)
    update.renames += renames.sorted { $0.key < $1.key }.map {
      TableUpdate.Rename(table: table.name, old: $0.key, new: $0.value)
    }
  }

  // MARK: - New tables

  /// Returns the cells for a new table. Around a single cell, these are its neighbors. Whole columns
  /// and rows end with the last content. It is nil if the cells are empty.
  func tableArea(in selection: StyleArea) -> CellArea? {
    if selection.count == 1, let column = selection.columns?.lowerBound,
       let row = selection.rows?.lowerBound {
      return self.region(around: CellPosition(column: column, row: row))
    }
    let filled = self.cells.lazy.filter { selection.contains($0.key) && $0.value.content != nil }
      .map(\.key)
    guard let first = filled.first else {
      return nil
    }
    var columns = first.column...first.column
    var rows = first.row...first.row
    for pos in filled {
      columns = min(columns.lowerBound, pos.column)...max(columns.upperBound, pos.column)
      rows = min(rows.lowerBound, pos.row)...max(rows.upperBound, pos.row)
    }
    return CellArea(columns: selection.columns ?? columns, rows: selection.rows ?? rows)
  }

  /// Returns the table that has cells in `area`, except for the one with the given identifier.
  func table(overlapping area: CellArea, except id: TableID? = nil) -> TableDefinition? {
    return self.tables.first { table in
      table.id != id && table.source.area.map {
        $0.columns.overlaps(area.columns) && $0.rows.overlaps(area.rows)
      } ?? false
    }
  }

  /// The table that consists of cells, of which `pos` is one
  func table(at pos: CellPosition) -> TableDefinition? {
    return self.tables.first { $0.source.area?.contains(pos) ?? false }
  }
}

nonisolated extension TableDefinition {

  /// The columns of the area if it has no names
  var positionalColumns: [TableColumn] {
    guard self.columns.isEmpty, let area = self.source.area else {
      return self.columns
    }
    return (1...area.columns.count).map {
      TableColumn(TableColumn.placeholderName($0), .automatic)
    }
  }
}
