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
    copy.unknownSource = self.unknownSource
    copy.unknown = self.unknown
    return copy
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
}
