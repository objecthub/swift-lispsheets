//
//  DatabaseReader.swift
//  LispSheets
//

import Foundation
import LispKit
import SQLite3

///
/// Reads tables from an SQLite database that is an asset. The database is opened for reading only.
/// SQLite reads it from the memory, unless a program has a file for the asset.
///
nonisolated final class DatabaseReader {

  /// Stops a query that takes too long
  nonisolated private final class Interruption {
    let isCancelled: () -> Bool

    init(_ isCancelled: @escaping () -> Bool) {
      self.isCancelled = isCancelled
    }
  }

  private var database: OpaquePointer? = nil
  private let interruption: Interruption

  /// The positions of the versions for writing and for reading in the header of a database
  private static let versionOffsets = [18, 19]

  /// Reads a database from the memory.
  init(_ data: Data, isCancelled: @escaping () -> Bool = { false }) throws {
    self.interruption = Interruption(isCancelled)
    guard sqlite3_open_v2(":memory:", &self.database, SQLITE_OPEN_READWRITE,
                          nil) == SQLITE_OK else {
      throw self.error()
    }
    self.setInterruption()
    // An empty file is an empty database
    guard !data.isEmpty else {
      return
    }
    guard let memory = sqlite3_malloc64(sqlite3_uint64(data.count)) else {
      throw TableError("There is not enough memory for the database.")
    }
    let buffer = UnsafeMutableRawBufferPointer(start: memory, count: data.count)
    data.copyBytes(to: buffer)
    // A database with a write-ahead log can only be a file. The data is complete without the log,
    // so the versions can be those of a database that does not use one.
    if data.count > 100 {
      for offset in DatabaseReader.versionOffsets where buffer[offset] == 2 {
        buffer[offset] = 1
      }
    }
    // SQLite also frees the memory if this fails
    guard sqlite3_deserialize(self.database, "main", memory.assumingMemoryBound(to: UInt8.self),
                              sqlite3_int64(data.count), sqlite3_int64(data.count),
                              UInt32(SQLITE_DESERIALIZE_FREEONCLOSE |
                                       SQLITE_DESERIALIZE_READONLY)) == SQLITE_OK else {
      throw self.error()
    }
  }

  /// Reads a database from a file that a program may use at the same time.
  init(file: URL, isCancelled: @escaping () -> Bool = { false }) throws {
    self.interruption = Interruption(isCancelled)
    guard sqlite3_open_v2(file.path(percentEncoded: false), &self.database, SQLITE_OPEN_READONLY,
                          nil) == SQLITE_OK else {
      throw self.error()
    }
    self.setInterruption()
  }

  private func setInterruption() {
    sqlite3_progress_handler(self.database, 10_000, { context in
      let interruption = context.map {
        Unmanaged<Interruption>.fromOpaque($0).takeUnretainedValue()
      }
      return interruption?.isCancelled() ?? false ? 1 : 0
    }, Unmanaged.passUnretained(self.interruption).toOpaque())
  }

  deinit {
    sqlite3_close_v2(self.database)
  }

  private func error() -> TableError {
    return TableError("SQLite: " + String(cString: sqlite3_errmsg(self.database)))
  }

  /// The names of the tables and views of the database
  func tableNames() throws -> [String] {
    let rows = try self.rows("""
      SELECT name FROM sqlite_master
        WHERE type IN ('table', 'view') AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' ORDER BY name
      """)
    return rows.rows.compactMap { $0.first?.string }
  }

  /// Returns the rows of a table or view.
  func rows(ofTable name: String) throws -> TableRows {
    guard !name.isEmpty else {
      throw TableError(try self.tableNames().isEmpty ? "The database has no tables." :
                                                       "Choose a table of the database.")
    }
    let table = DatabaseReader.quoted(name)
    let keys = try self.keyColumns(ofTable: name)
    guard !keys.isEmpty else {
      return try self.rows("SELECT * FROM " + table)
    }
    var result = try self.rows("SELECT " + keys.map { DatabaseReader.quoted($0) + ", " }.joined() +
                                 "* FROM " + table)
    result.columns.names.removeFirst(keys.count)
    result.origins = .keys(result.rows.map { Array($0.prefix(keys.count)) }, names: keys)
    result.rows = result.rows.map { Array($0.dropFirst(keys.count)) }
    return result
  }

  private static func quoted(_ name: String) -> String {
    return "\"" + name.replacing("\"", with: "\"\"") + "\""
  }

  /// Returns the columns that identify a row of a table: the one with the number that SQLite gives
  /// each row, or the primary key if the table has no such numbers. Views have no such columns.
  private func keyColumns(ofTable name: String) throws -> [String] {
    let info = try self.rows("""
      SELECT type, wr FROM pragma_table_list WHERE schema = 'main' AND name = ? COLLATE NOCASE
      """, parameters: [CellValue(name)])
    guard let row = info.rows.first, row[0] == .string("table") else {
      return []
    }
    let columns = try self.rows("SELECT name, pk FROM pragma_table_xinfo(?)",
                                parameters: [CellValue(name)]).rows
    let names = columns.compactMap { $0[0].string }
    guard row[1] != .integer(0) else {
      // A column can have the name that SQLite uses for the number
      return ["rowid", "_rowid_", "oid"].first { key in
        !names.contains { $0.lowercased() == key }
      }.map { [$0] } ?? []
    }
    return columns.compactMap { column -> (name: String, position: Int)? in
      guard let name = column[0].string, case .integer(let position) = column[1], position > 0 else {
        return nil
      }
      return (name, position)
    }.sorted { $0.position < $1.position }.map(\.name)
  }

  /// Returns the columns of a table or view without reading its rows.
  func columns(ofTable name: String) throws -> TableSourceColumns {
    return try self.rows("SELECT * FROM " + DatabaseReader.quoted(name), maxCount: 0).columns
  }

  /// Returns the result of a query, a single statement that changes nothing. It has no more than
  /// `maxCount` rows.
  func rows(_ query: String,
            parameters: [CellValue] = [],
            maxCount: Int = .max) throws -> TableRows {
    var statement: OpaquePointer? = nil
    defer {
      sqlite3_finalize(statement)
    }
    let rest = try query.withCString { start in
      var end: UnsafePointer<CChar>? = nil
      guard sqlite3_prepare_v2(self.database, start, -1, &statement, &end) == SQLITE_OK else {
        throw self.error()
      }
      return end.map { String(cString: $0) } ?? ""
    }
    guard let statement else {
      throw TableError("There is no query.")
    }
    guard rest.allSatisfy({ $0.isWhitespace || $0 == ";" }) else {
      throw TableError("The query has to be a single statement.")
    }
    guard sqlite3_stmt_readonly(statement) != 0, sqlite3_column_count(statement) > 0 else {
      throw TableError("The query has to be a SELECT statement.")
    }
    let count = Int(sqlite3_bind_parameter_count(statement))
    guard count == parameters.count else {
      throw TableError("The query has \(count) parameters, but there are \(parameters.count) " +
                         "values for them.")
    }
    for (index, parameter) in parameters.enumerated() {
      try self.bind(parameter, to: Int32(index + 1), of: statement)
    }
    let columns = 0..<sqlite3_column_count(statement)
    let names = columns.map { column in
      sqlite3_column_name(statement, column).map { String(cString: $0) } ?? ""
    }
    var rows: [[TableValue]] = []
    while rows.count < maxCount {
      switch sqlite3_step(statement) {
        case SQLITE_ROW:
          rows.append(columns.map { DatabaseReader.value(statement, $0) })
        case SQLITE_DONE:
          return TableRows(names: names, rows: rows, format: .database)
        default:
          throw self.error()
      }
    }
    return TableRows(names: names, rows: rows, format: .database)
  }

  private static func value(_ statement: OpaquePointer, _ column: Int32) -> TableValue {
    switch sqlite3_column_type(statement, column) {
      case SQLITE_INTEGER:
        return .integer(Int(sqlite3_column_int64(statement, column)))
      case SQLITE_FLOAT:
        return .double(sqlite3_column_double(statement, column))
      case SQLITE_TEXT:
        guard let text = sqlite3_column_text(statement, column) else {
          return .unsupported
        }
        return .string(String(decoding: UnsafeBufferPointer(
          start: text, count: Int(sqlite3_column_bytes(statement, column))), as: UTF8.self))
      case SQLITE_BLOB:
        // Empty blobs have no pointer
        return .data(sqlite3_column_blob(statement, column).map {
          Data(bytes: $0, count: Int(sqlite3_column_bytes(statement, column)))
        } ?? Data())
      default:
        return .missing
    }
  }

  private func bind(_ parameter: CellValue, to index: Int32, of statement: OpaquePointer) throws {
    // SQLite makes a copy
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    let result = try parameter.withExpr { expr, _ in
      switch expr {
        case .void, .null:
          return sqlite3_bind_null(statement, index)
        case .true, .false:
          return sqlite3_bind_int64(statement, index, expr.isTrue ? 1 : 0)
        case .fixnum(let number):
          return sqlite3_bind_int64(statement, index, number)
        case .bignum, .rational, .flonum:
          return sqlite3_bind_double(statement, index, try expr.asDouble(coerce: true))
        case .bytes(let bytes):
          return bytes.value.withUnsafeBytes {
            sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), transient)
          }
        default:
          guard let text = parameter.string ?? parameter.date?.text else {
            throw TableError("Parameter \(index) of the query cannot be used in SQL.")
          }
          return sqlite3_bind_text(statement, index, text, -1, transient)
      }
    }
    guard result == SQLITE_OK else {
      throw self.error()
    }
  }
}
