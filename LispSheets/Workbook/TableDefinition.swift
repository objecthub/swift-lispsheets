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
  var invariant: TableInvariant?
  var source: TableSource
  /// Unknown content of the source
  var unknownSource = UnknownFields()
  var unknown = UnknownFields()

  init(id: TableID = TableID(),
       name: String,
       columns: [TableColumn] = [],
       invariant: TableInvariant? = nil,
       source: TableSource) {
    self.id = id
    self.name = name
    self.columns = columns
    self.invariant = invariant
    self.source = source
  }

  /// Returns a copy with a new identifier.
  func copy(named name: String) -> TableDefinition {
    var copy = TableDefinition(name: name, columns: self.columns, invariant: self.invariant,
                               source: self.source)
    copy.unknownSource = self.unknownSource
    copy.unknown = self.unknown
    return copy
  }
}

nonisolated struct TableColumn: Hashable, Sendable {

  /// The app computes a column of this name for every table, so sources cannot use it
  static let validName = "valid?"

  var name: String
  var type: ColumnType
  var unknown = UnknownFields()

  init(_ name: String, _ type: ColumnType) {
    self.name = name
    self.type = type
  }
}

///
/// The column types of `(lispkit data-frame)`
///
nonisolated enum ColumnType: Hashable, Sendable {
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
  /// An area of the sheet, whose first row holds the names of the columns
  case region(CellArea)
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

  var isRegion: Bool {
    if case .region = self {
      return true
    }
    return false
  }
}
