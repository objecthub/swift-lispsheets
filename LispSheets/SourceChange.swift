//
//  SourceChange.swift
//  LispSheets
//

import Foundation

///
/// A change of the source of a table after which some of its columns do not exist any more, such as
/// another delimiter. The user has to agree, since the table then gets all columns of its source.
///
nonisolated struct SourceChange: Equatable {
  /// The source before the change
  let old: TableSource
  /// The table after the change
  let table: TableDefinition
  /// The names of the columns of the table that do not exist any more
  let missing: [String]
  /// Are the invariants turned off, since they need columns that do not exist any more?
  let disablesRowInvariant: Bool
  let disablesTableInvariant: Bool

  /// The question for the user
  var title: String {
    switch (self.old, self.table.source) {
      case (.csv(_, let old, _), .csv(_, let new, _)) where old != new:
        return String(localized: "Change the delimiter?")
      case (.csv, .csv):
        return String(localized: "Change “First Row Contains Names”?")
      case (.sqliteTable, .sqliteTable):
        return String(localized: "Change the table of the database?")
      default:
        return String(localized: "Change the source?")
    }
  }

  var message: String {
    var sentences: [String] = []
    if !self.missing.isEmpty {
      var names = self.missing.prefix(3).map { "“\($0)”" }
      if self.missing.count > 3 {
        names.append(String(localized: "\(self.missing.count - 3) more"))
      }
      let list = names.formatted(.list(type: .and))
      sentences.append(self.missing.count == 1 ?
        String(localized: "The column \(list) of the table does not exist after this change.") :
        String(localized: "The columns \(list) of the table do not exist after this change."))
      sentences.append(String(localized: """
        The names, types, order and widths of all columns will be discarded, and the table gets \
        all columns of its source.
        """))
    }
    switch (self.disablesRowInvariant, self.disablesTableInvariant) {
      case (true, true):
        sentences.append(String(localized: """
          Both invariants will be turned off, since they use columns that do not exist any more.
          """))
      case (true, false):
        sentences.append(String(localized: """
          The row invariant will be turned off, since it uses columns that do not exist any more.
          """))
      case (false, true):
        sentences.append(String(localized: """
          The table invariant will be turned off, since it uses columns that do not exist any more.
          """))
      case (false, false):
        break
    }
    return sentences.joined(separator: " ")
  }
}

extension WorkbookModel {

  /// Returns the columns that a source in an asset has. Of a file or query, no more is read than
  /// needed. Returns nil if this is not possible, or for other sources.
  private func sourceColumns(of source: TableSource) -> TableSourceColumns? {
    guard let asset = source.asset, let data = try? self.assets.data(ofAsset: asset) else {
      return nil
    }
    switch source {
      case .csv(_, let delimiter, let hasNames):
        let encoding = self.workbook.assets[asset]?.encoding
        guard let converted = try? data.convertedToUTF8(from: encoding),
              let text = try? DelimitedText(converted.data, delimiter: delimiter,
                                            maxCount: hasNames ? 1 : .max) else {
          return nil
        }
        guard hasNames else {
          return TableSourceColumns(names: TableReader.placeholderNames(text.maxFieldCount),
                                    hasPlaceholderNames: true)
        }
        return text.recordCount == 0 ? nil :
          TableSourceColumns(names: text.texts(ofRecord: 0).map {
            $0.trimmingCharacters(in: .whitespaces)
          })
      case .sqliteTable(_, let name):
        return try? DatabaseReader(data).columns(ofTable: name)
      case .sqliteQuery(_, let query, let parameters):
        return try? DatabaseReader(data).rows(query, parameters: parameters, maxCount: 0).columns
      default:
        return nil
    }
  }

  /// Adapts the columns of a table whose source the user has changed. If some of them do not exist
  /// any more, this returns a change that needs the consent of the user.
  func adapt(_ table: TableDefinition,
             from old: TableDefinition) -> (table: TableDefinition, change: SourceChange?) {
    guard table.source != old.source, !table.source.isRegion,
          let source = self.sourceColumns(of: table.source) else {
      return (table, nil)
    }
    var table = table
    var missing: [String] = []
    if case .csv(let asset, let delimiter, let hasNames) = table.source,
       case .csv(_, delimiter, let hadNames) = old.source, hasNames != hadNames {
      // The columns stay the same. They are found by the names in the file or by their positions.
      let names = hasNames ? source.names : self.sourceColumns(
        of: .csv(asset: asset, delimiter: delimiter))?.names ?? []
      let columns = TableColumn.withSourceNames(table.columns, hasNames: hadNames).compactMap {
        column -> TableColumn? in
        var column = column
        column.sourceName = WorkbookModel.otherName(of: column.sourceName ?? "", names,
                                                    isPosition: hasNames)
        if column.sourceName == nil {
          missing.append(column.name)
        }
        return column.sourceName == nil ? nil : column
      }
      if missing.isEmpty {
        table.columns = TableColumn.withoutSourceNames(columns, hasNames: hasNames)
      }
    } else {
      missing = table.columns.enumerated().filter { position, column in
        (try? source.index(of: column, position: position)) == nil
      }.map(\.element.name)
    }
    let change = self.reset(table, to: source, missing: missing, from: old)
    return change.missing.isEmpty && !change.disablesRowInvariant &&
      !change.disablesTableInvariant ? (table, nil) : (table, change)
  }

  /// Returns the name of a column of a file by its position, or the other way round.
  private static func otherName(of name: String, _ names: [String], isPosition: Bool) -> String? {
    guard isPosition else {
      return names.firstIndex(of: name).map { TableColumn.placeholderName($0 + 1) }
    }
    guard let index = names.indices.first(where: {
      TableColumn.placeholderName($0 + 1) == name
    }), !names[index].isEmpty, names[index] != TableColumn.validName,
          names.count(where: { $0 == names[index] }) == 1 else {
      return nil
    }
    return names[index]
  }

  /// Gives a table all columns of its source if some of its own are missing. Invariants that need
  /// columns that do not exist any more are turned off.
  private func reset(_ table: TableDefinition,
                     to source: TableSourceColumns,
                     missing: [String],
                     from old: TableDefinition) -> SourceChange {
    var table = table
    let oldColumns = old.columns.isEmpty ? self.tableState(old.id).content?.columns ?? [] :
      old.columns
    let oldNames = oldColumns.map(\.name)
    if !missing.isEmpty {
      table.columns = []
      table.columnWidths = [:]
    }
    let names = Set(table.columns.isEmpty ? source.names : table.columns.map(\.name))
    let usesMissing = table.activeInvariant.map { !names.isSuperset(of: $0.columns) } ?? false
    if usesMissing {
      table.invariant?.isOn = false
    }
    // The names of columns are strings in the code
    let tableUsesMissing = table.activeTableInvariant.map { invariant in
      oldNames.contains { !names.contains($0) && invariant.predicate.contains("\"\($0)\"") }
    } ?? false
    if tableUsesMissing {
      table.tableInvariant?.isOn = false
    }
    return SourceChange(old: old.source, table: table, missing: missing,
                        disablesRowInvariant: usesMissing, disablesTableInvariant: tableUsesMissing)
  }

  /// Gives a table all columns of its source instead of its own, which the source does not have any
  /// more, for example since the file was replaced.
  func useSourceColumns(ofTable id: TableID, sheet: SheetID) throws {
    let table = try self.table(id, ofSheet: sheet)
    guard let source = self.tableState(id).sourceColumns else {
      throw ModelError.tableNotLoaded(table.name)
    }
    try self.setTable(self.reset(table, to: source, missing: table.columns.map(\.name),
                                 from: table).table, ofSheet: sheet)
  }
}
