//
//  TableDefinition.swift
//  LispSheets
//

import Foundation
@preconcurrency import LispKitCS

///
/// A table of a sheet. This is only its definition; its rows come from the source. Programs
/// see it as a data frame of `(lispkit data-frame)`.
///
nonisolated struct TableDefinition: Identifiable, Hashable, Sendable {
  let id: TableID

  /// Unique in its sheet. In the sheet `Data`, formulas refer to the table `Sales` as
  /// `Data.Sales`.
  var name: String
  var columns: [TableColumn]
  /// The widths of columns that the user has changed in the table view, by the names of the columns.
  /// They are not a part of `columns`, which is empty if the table has all columns of its source.
  var columnWidths: [String: Double] = [:]
  /// The row invariant
  var invariant: TableInvariant?
  var tableInvariant: WholeTableInvariant?
  var source: TableSource
  /// Unknown content of the source
  var unknownSource = UnknownFields()
  var unknown = UnknownFields()

  init(id: TableID = TableID(),
       name: String,
       columns: [TableColumn] = [],
       invariant: TableInvariant? = nil,
       tableInvariant: WholeTableInvariant? = nil,
       source: TableSource) {
    self.id = id
    self.name = name
    self.columns = columns
    self.invariant = invariant
    self.tableInvariant = tableInvariant
    self.source = source
  }

  /// The row invariant if it is on and not empty
  var activeInvariant: TableInvariant? {
    return self.invariant.flatMap { $0.isOn && !$0.isEmpty ? $0 : nil }
  }

  /// The table invariant if it is on and not empty
  var activeTableInvariant: WholeTableInvariant? {
    return self.tableInvariant.flatMap { $0.isOn && !$0.isEmpty ? $0 : nil }
  }

  /// The table invariant if it is checked each time the table is loaded
  var automaticTableInvariant: WholeTableInvariant? {
    return self.activeTableInvariant.flatMap { $0.isOnRequest ? nil : $0 }
  }

  /// The table invariant if it is only checked when the user asks for it
  var requestedTableInvariant: WholeTableInvariant? {
    return self.activeTableInvariant.flatMap { $0.isOnRequest ? $0 : nil }
  }

  /// Does checking the rows run code when the table is loaded?
  var hasAutomaticInvariants: Bool {
    return self.activeInvariant != nil || self.automaticTableInvariant != nil
  }

  /// Returns a copy with a new identifier.
  func copy(named name: String) -> TableDefinition {
    var copy = TableDefinition(name: name, columns: self.columns, invariant: self.invariant,
                               tableInvariant: self.tableInvariant, source: self.source)
    copy.columnWidths = self.columnWidths
    copy.unknownSource = self.unknownSource
    copy.unknown = self.unknown
    return copy
  }

  /// Do both tables have the same rows if their sources are the same? Only how the table view shows
  /// them can be different.
  func hasSameContent(as other: TableDefinition) -> Bool {
    var table = self
    table.columnWidths = other.columnWidths
    return table == other
  }

  // MARK: - Columns

  /// Gives columns new names, also in the row invariant. Their sources stay the same: a column of a
  /// file or database remembers how it is called there.
  mutating func renameColumns(_ renames: [String: String]) {
    for index in self.columns.indices {
      if let name = renames[self.columns[index].name] {
        self.columns[index].name = name
      }
    }
    if let columns = self.invariant?.columns {
      self.invariant?.columns = columns.map { renames[$0] ?? $0 }
    }
    self.columnWidths = Dictionary(self.columnWidths.map { (renames[$0.key] ?? $0.key, $0.value) }) {
      first, _ in first
    }
  }

  /// Removes columns from the table, but not from its source.
  mutating func removeColumns(_ names: Set<String>) {
    self.columns.removeAll { names.contains($0.name) }
    self.columnWidths = self.columnWidths.filter { !names.contains($0.key) }
  }
}

nonisolated struct TableColumn: Hashable, Sendable {

  /// The app computes a column of this name for every table, so sources cannot use it
  static let validName = "valid?"

  /// What a column of a source without names is called. They are counted from 1.
  static func placeholderName(_ number: Int) -> String {
    return "column\(number)"
  }

  var name: String
  var type: ColumnType

  /// The name of the column in the file or database, or in the result of a program; nil if it is
  /// the same. If a file has no names, these are `column1`, `column2` and so on, and for nil, the
  /// column is found by its position. Columns of cells have none: the cell with their name is where
  /// they come from.
  var sourceName: String?
  var unknown = UnknownFields()

  init(_ name: String, _ type: ColumnType, sourceName: String? = nil) {
    self.name = name
    self.type = type
    self.sourceName = sourceName
  }

  /// Returns columns that all know the name of their source, so that their order can change.
  static func withSourceNames(_ columns: [TableColumn], hasNames: Bool) -> [TableColumn] {
    return columns.enumerated().map { position, column in
      var column = column
      column.sourceName = column.sourceName ??
        (hasNames ? column.name : TableColumn.placeholderName(position + 1))
      return column
    }
  }

  /// Returns the columns of the source that several columns use, and how many.
  static func repeatedSources(_ columns: [TableColumn], hasNames: Bool) -> [String: Int] {
    let names = TableColumn.withSourceNames(columns, hasNames: hasNames).compactMap(\.sourceName)
    return Dictionary(names.map { ($0, 1) }, uniquingKeysWith: +).filter { $0.value > 1 }
  }

  /// Returns columns without the source names that are not needed.
  static func withoutSourceNames(_ columns: [TableColumn], hasNames: Bool) -> [TableColumn] {
    return columns.enumerated().map { position, column in
      var column = column
      if column.sourceName == (hasNames ? column.name : TableColumn.placeholderName(position + 1)) {
        column.sourceName = nil
      }
      return column
    }
  }
}

///
/// The column types of `(lispkit data-frame)`
///
nonisolated enum ColumnType: Hashable, Sendable {
  /// The type that fits the values best. The content of a table never has it.
  case automatic
  case integer
  case double
  case boolean
  case string
  case date
  case data
  case array
  case object
  /// A type that this version of the app does not know, with its number in the format
  case other(Int)
}

///
/// A predicate that every row of a table should satisfy
///
nonisolated struct TableInvariant: Hashable, Sendable {
  /// The rest is kept while it is off.
  var isOn = true
  /// The names of the columns whose values the predicate receives
  var columns: [String]
  /// For example `(amount, units) => amount >= 0 and units > 0`
  var predicate: String
  var syntax: CSSyntax
  var unknown = UnknownFields()

  init(columns: [String], predicate: String, syntax: CSSyntax = .cs) {
    self.columns = columns
    self.predicate = predicate
    self.syntax = syntax
  }

  /// Is there no expression?
  var isEmpty: Bool {
    return self.predicate.allSatisfy(\.isWhitespace)
  }
}

///
/// A predicate that a table as a whole should satisfy, e.g. that all names are different
///
nonisolated struct WholeTableInvariant: Hashable, Sendable {
  /// The rest is kept while it is off.
  var isOn = true
  /// Is it only checked when the user asks for it, rather than each time the table is loaded?
  var isOnRequest = false
  /// It receives the table and returns true, false, or a list of the rows that violate the
  /// invariant, e.g. `table => unique-column-values(table, "Name")`.
  var predicate: String
  var syntax: CSSyntax
  var unknown = UnknownFields()

  init(predicate: String, syntax: CSSyntax = .cs) {
    self.predicate = predicate
    self.syntax = syntax
  }

  /// Is there no expression?
  var isEmpty: Bool {
    return self.predicate.allSatisfy(\.isWhitespace)
  }
}

nonisolated enum TableSource: Hashable, Sendable {
  /// A CSV file, or a TSV file if the delimiter is a tab
  case csv(asset: String, delimiter: String = ",", hasHeader: Bool = true)
  /// An array of objects
  case json(asset: String)
  /// A list of mappings
  case yaml(asset: String)
  case sqliteTable(asset: String, table: String)
  case sqliteQuery(asset: String, query: String, parameters: [CellValue] = [])
  /// An area of the sheet. Without names in its first row, its columns are found by position.
  case region(CellArea, hasNames: Bool = true)
  /// Code whose last value is a data frame
  case program(String, syntax: CSSyntax)
  /// A source that this version of the app does not know. Its content is `unknownSource`.
  case other

  /// The asset that the table comes from
  var asset: String? {
    switch self {
      case .csv(let asset, _, _), .json(let asset), .yaml(let asset), .sqliteTable(let asset, _),
           .sqliteQuery(let asset, _, _):
        return asset
      case .region, .program, .other:
        return nil
    }
  }

  /// The cells with the rows, and the names of the columns if they are there
  var area: CellArea? {
    if case .region(let area, _) = self {
      return area
    }
    return nil
  }

  /// The row of the sheet with the names of the columns
  var nameRow: Int? {
    if case .region(let area, true) = self {
      return area.rows.lowerBound
    }
    return nil
  }

  /// The first row of the sheet that can hold a record
  var firstDataRow: Int? {
    return self.area.map { $0.rows.lowerBound + (self.nameRow == nil ? 0 : 1) }
  }

  var isRegion: Bool {
    return self.area != nil
  }

  /// Where the rows of a table in cells are
  var origins: TableOrigins {
    if case .region(let area, let hasNames) = self {
      return .cells(area, hasNames: hasNames)
    }
    return .none
  }

  /// Have the columns of the source names? Otherwise, they are found by their position.
  var hasNames: Bool {
    switch self {
      case .csv(_, _, let hasHeader):
        return hasHeader
      case .region(_, let hasNames):
        return hasNames
      default:
        return true
    }
  }
}
