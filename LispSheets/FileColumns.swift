//
//  FileColumns.swift
//  LispSheets
//

import Foundation

///
/// Changes of the columns of a CSV or TSV file. They concern all tables that read the file with the
/// same delimiter. Tables with names find their columns by the names in the file, and the others by
/// their positions. Tables with another delimiter do not know these columns and stay as they are.
///
extension WorkbookModel {

  /// Other tables that read the same file
  struct FileUsers: Equatable {
    /// The tables with the same delimiter that have the column, e.g. `Data.Sales`
    var users: [String] = []
    /// The tables with another delimiter
    var strangers: [String] = []
  }

  /// A column of the file of a table that is loaded
  private struct FileColumn {
    let table: TableDefinition
    let asset: String
    let delimiter: String
    let text: DelimitedText
    let version: String
    /// The names in the first record
    let names: [String]
    /// The position of the column in the table, and in the file
    let index: Int
    let field: Int

    /// Returns the field from which another table gets a column.
    func field(of column: TableColumn, position: Int, hasNames: Bool) -> Int? {
      if hasNames {
        return self.names.firstIndex(of: column.sourceName ?? column.name)
      }
      guard let name = column.sourceName else {
        return position
      }
      return (0..<self.text.maxFieldCount).first { TableColumn.placeholderName($0 + 1) == name }
    }
  }

  private func fileColumn(_ name: String,
                          ofTable id: TableID,
                          sheet: SheetID) throws -> FileColumn {
    let table = try self.table(id, ofSheet: sheet)
    guard case .csv(let asset, let delimiter, _) = table.source,
          let content = self.tableState(id).content, case .records(let version) = content.origins,
          let index = content.index(of: name), let field = content.sourceColumns[index] else {
      throw ModelError.tableNotLoaded(table.name)
    }
    guard !(self.workbook.assets[asset]?.isLocked ?? false) else {
      throw ModelError.lockedAsset(asset)
    }
    try self.checkUnmodified(asset: asset)
    guard case .delimited(let text) = try self.fileText(of: table.source, version: version) else {
      throw ModelError.unknownTable
    }
    let names = text.recordCount == 0 ? [] : text.texts(ofRecord: 0).map {
      $0.trimmingCharacters(in: .whitespaces)
    }
    return FileColumn(table: table, asset: asset, delimiter: delimiter, text: text,
                      version: version, names: names, index: index, field: field)
  }

  private static func reads(_ table: TableDefinition, _ asset: String) -> String? {
    guard case .csv(let other, let delimiter, _) = table.source,
          AssetCatalog.key(other) == AssetCatalog.key(asset) else {
      return nil
    }
    return delimiter
  }

  /// Returns which other tables read the file of a table, and have one of its columns. The user gets
  /// to know them before the column is changed.
  func fileUsers(ofColumn name: String, table id: TableID, sheet: SheetID) throws -> FileUsers {
    let column = try self.fileColumn(name, ofTable: id, sheet: sheet)
    var result = FileUsers()
    for sheet in self.workbook.sheets {
      for table in sheet.tables where table.id != id {
        guard let delimiter = WorkbookModel.reads(table, column.asset) else {
          continue
        }
        let name = table.reference(inSheet: sheet.name)
        if delimiter != column.delimiter {
          result.strangers.append(name)
        } else if table.columns.isEmpty || table.columns.enumerated().contains(where: {
          column.field(of: $0.element, position: $0.offset,
                       hasNames: table.source.hasNames) == column.field
        }) {
          result.users.append(name)
        }
      }
    }
    return result
  }

  /// Changes the definitions of all tables that read the file with the same delimiter.
  private func edit(_ column: FileColumn,
                    _ patch: DataPatch,
                    _ actionName: String,
                    _ changes: [NameChange] = [],
                    _ change: (inout TableDefinition) -> Void) throws {
    for sheet in self.workbook.sheets {
      try self.checkUndamaged(.sheet(sheet.id))
    }
    try self.editFile(column.asset, version: column.version, patch, actionName) { workbook in
      for sheet in workbook.sheets.indices {
        for index in workbook.sheets[sheet].tables.indices
            where WorkbookModel.reads(workbook.sheets[sheet].tables[index],
                                      column.asset) == column.delimiter {
          change(&workbook.sheets[sheet].tables[index])
        }
      }
      for change in changes {
        workbook.renameUses(change)
      }
    }
    for change in changes {
      self.findUses(after: change)
    }
  }

  /// Returns all columns of the file for a table that has them without naming them. Their names stay
  /// the same when the file changes.
  private func columns(of table: TableDefinition, _ column: FileColumn) -> [TableColumn] {
    guard table.columns.isEmpty else {
      return table.columns
    }
    let names = table.source.hasNames ? column.names :
      TableReader.placeholderNames(column.text.maxFieldCount)
    return names.filter { !$0.isEmpty && $0 != TableColumn.validName }.map {
      TableColumn($0, .automatic)
    }
  }

  /// Gives the columns of a table without names new positions in the file.
  private func movePositions(of table: inout TableDefinition,
                             _ column: FileColumn,
                             _ move: (Int) -> Int?) {
    table.columns = self.columns(of: table, column).enumerated().compactMap { position, old in
      var new = old
      if let field = column.field(of: old, position: position, hasNames: false) {
        guard let field = move(field) else {
          return nil
        }
        new.sourceName = TableColumn.placeholderName(field + 1)
      }
      return new
    }
  }

  private func checkName(_ name: String, notIn names: [String]) throws {
    guard !name.isEmpty, name != TableColumn.validName else {
      throw ModelError.invalidColumnName(name)
    }
    guard !names.contains(name) else {
      throw ModelError.duplicateColumnName(name)
    }
  }

  /// Inserts an empty column into the file, before or after one of a table. Without names in the
  /// file, only the table gets the name.
  func insertFileColumn(_ name: String,
                        after isAfter: Bool,
                        _ neighbor: String,
                        ofTable id: TableID,
                        sheet: SheetID) throws {
    let column = try self.fileColumn(neighbor, ofTable: id, sheet: sheet)
    let name = name.trimmingCharacters(in: .whitespaces)
    let hasNames = column.table.source.hasNames
    try self.checkName(name, notIn: self.columns(of: column.table, column).map(\.name) +
                         (hasNames ? column.names : []))
    let field = column.field + (isAfter ? 1 : 0)
    let patch = column.text.patch(insertingField: field, name: hasNames ? name : nil)
    try self.edit(column, patch, "Insert Column") { table in
      if !table.source.hasNames {
        self.movePositions(of: &table, column) { $0 < field ? $0 : $0 + 1 }
      }
      if table.id == id && !table.columns.isEmpty {
        let new = TableColumn(name, .automatic, sourceName: hasNames ? nil :
                                TableColumn.placeholderName(field + 1))
        table.columns = TableColumn.withSourceNames(table.columns, hasNames: hasNames)
        table.columns.insert(new, at: column.index + (isAfter ? 1 : 0))
      }
      table.columns = TableColumn.withoutSourceNames(table.columns,
                                                     hasNames: table.source.hasNames)
    }
  }

  /// Renames a column in the file. In this table, it gets the same name unless it already has one of
  /// its own, and formulas follow. Other tables keep their names.
  func renameFileColumn(_ name: String,
                        to newName: String,
                        ofTable id: TableID,
                        sheet sheetID: SheetID) throws {
    let column = try self.fileColumn(name, ofTable: id, sheet: sheetID)
    let newName = newName.trimmingCharacters(in: .whitespaces)
    guard column.table.source.hasNames, let sheet = self.workbook[sheet: sheetID] else {
      throw ModelError.invalidColumnName(newName)
    }
    let old = column.names[column.field]
    guard newName != old else {
      return
    }
    try self.checkName(newName, notIn: column.names)
    var changes: [NameChange] = []
    if name == old {
      try self.checkName(newName, notIn: self.columns(of: column.table, column).map(\.name))
      changes.append(NameChange(kind: .column(sheet: sheet.name, table: column.table.name),
                                old: old, new: newName))
    }
    let patch = column.text.patch([0: [column.field: newName]])
    try self.edit(column, patch, "Rename Column", changes) { table in
      guard table.source.hasNames else {
        return
      }
      if table.id != id {
        table.columns = self.columns(of: table, column)
      }
      table.columns = TableColumn.withSourceNames(table.columns, hasNames: true).map { column in
        var column = column
        if column.sourceName == old {
          column.sourceName = newName
        }
        return column
      }
      if table.id == id && name == old {
        table.renameColumns([old: newName])
      }
      table.columns = TableColumn.withoutSourceNames(table.columns, hasNames: true)
    }
  }

  /// Deletes a column from the file and from the table. Other tables that have it then show that it
  /// is missing.
  func deleteFileColumn(_ name: String, ofTable id: TableID, sheet: SheetID) throws {
    let column = try self.fileColumn(name, ofTable: id, sheet: sheet)
    let count = column.text.maxFieldCount
    guard count > 1, self.columns(of: column.table, column).count > 1 else {
      throw count > 1 ? ModelError.lastTableColumn : ModelError.lastFileColumn
    }
    let patch = column.text.patch(removingField: column.field)
    try self.edit(column, patch, "Delete Column") { table in
      let isAutomatic = table.columns.isEmpty
      if table.id == id {
        table.removeColumns([name])
      }
      if !table.source.hasNames {
        let isRemoved = isAutomatic || table.id == id
        self.movePositions(of: &table, column) { field in
          if field == column.field {
            // No column has this position any more
            return isRemoved ? nil : count - 1
          }
          return field < column.field ? field : field - 1
        }
        table.columns = TableColumn.withoutSourceNames(table.columns, hasNames: false)
      }
    }
  }
}
