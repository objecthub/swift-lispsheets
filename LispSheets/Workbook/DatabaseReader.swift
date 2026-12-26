//
//  DatabaseReader.swift
//  LispSheets
//

import Foundation
import LispKit
import SQLite3

///
/// Reads tables from an SQLite database that is an asset. The database is never changed: SQLite
/// works on a temporary copy, which is opened for reading only.
///
nonisolated final class DatabaseReader {

  /// Stops a query that takes too long
  nonisolated private final class Interruption {
    let isCancelled: () -> Bool

    init(_ isCancelled: @escaping () -> Bool) {
      self.isCancelled = isCancelled
    }
  }

  private let url: URL
  private var database: OpaquePointer? = nil
  private let interruption: Interruption

  init(_ data: Data, isCancelled: @escaping () -> Bool = { false }) throws {
    self.interruption = Interruption(isCancelled)
    self.url = FileManager.default.temporaryDirectory
      .appending(path: "LispSheets-\(UUID().uuidString).sqlite", directoryHint: .notDirectory)
    try data.write(to: self.url)
    // `immutable` also allows reading databases that use a write-ahead log
    guard sqlite3_open_v2(self.url.absoluteString + "?immutable=1", &self.database,
                          SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
      throw self.error()
    }
    sqlite3_progress_handler(self.database, 10_000, { context in
      let interruption = context.map {
        Unmanaged<Interruption>.fromOpaque($0).takeUnretainedValue()
      }
      return interruption?.isCancelled() ?? false ? 1 : 0
    }, Unmanaged.passUnretained(self.interruption).toOpaque())
  }

  deinit {
    sqlite3_close_v2(self.database)
    try? FileManager.default.removeItem(at: self.url)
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
      throw TableError("Choose a table of the database.")
    }
    return try self.rows("SELECT * FROM \"" + name.replacing("\"", with: "\"\"") + "\"")
  }

  /// Returns the result of a query, a single statement that changes nothing.
  func rows(_ query: String, parameters: [CellValue] = []) throws -> TableRows {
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
    while true {
      switch sqlite3_step(statement) {
        case SQLITE_ROW:
          rows.append(columns.map { DatabaseReader.value(statement, $0) })
        case SQLITE_DONE:
          return TableRows(names: names, rows: rows, format: .database)
        default:
          throw self.error()
      }
    }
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
