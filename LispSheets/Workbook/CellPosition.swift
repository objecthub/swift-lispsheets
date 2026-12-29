//
//  CellPosition.swift
//  LispSheets
//

import Foundation

///
/// The position of a cell. Columns and rows are counted from 0; users see the names of the
/// columns (`A`, `B`, …) and rows counted from 1.
///
nonisolated struct CellPosition: Hashable, Comparable, Sendable, CustomStringConvertible {
  var column: Int
  var row: Int

  /// The last column is `ZZZ`, as in LispKitCS
  static let maxColumn = 26 + 26 * 26 + 26 * 26 * 26 - 1

  /// The last row that a sheet can have
  static let maxRow = (1 << 20) - 1

  init(column: Int, row: Int) {
    self.column = column
    self.row = row
  }

  /// Parses a name such as `B3`.
  init?(_ name: String) {
    let digits = name.drop { !$0.isNumber }
    guard let column = CellPosition.column(named: name[..<digits.startIndex]),
          let row = CellPosition.row(named: digits) else {
      return nil
    }
    self.init(column: column, row: row)
  }

  var description: String {
    return "\(CellPosition.columnName(self.column))\(self.row + 1)"
  }

  /// Positions are ordered by rows
  static func < (lhs: CellPosition, rhs: CellPosition) -> Bool {
    return (lhs.row, lhs.column) < (rhs.row, rhs.column)
  }

  static func columnName(_ column: Int) -> String {
    var letters: [UInt8] = []
    var rest = column + 1
    while rest > 0 {
      letters.append(UInt8(ascii: "A") + UInt8((rest - 1) % 26))
      rest = (rest - 1) / 26
    }
    return String(decoding: letters.reversed(), as: UTF8.self)
  }

  static func column(named name: some StringProtocol) -> Int? {
    guard 1...3 ~= name.utf8.count else {
      return nil
    }
    var column = 0
    for byte in name.utf8 {
      guard UInt8(ascii: "A")...UInt8(ascii: "Z") ~= byte else {
        return nil
      }
      column = column * 26 + Int(byte - UInt8(ascii: "A")) + 1
    }
    return column - 1
  }

  static func row(named name: some StringProtocol) -> Int? {
    guard let first = name.utf8.first, UInt8(ascii: "1")...UInt8(ascii: "9") ~= first,
          let row = Int(name) else {
      return nil
    }
    return row - 1
  }
}

///
/// A rectangle of cells
///
nonisolated struct CellArea: Hashable, Sendable, CustomStringConvertible {
  var columns: ClosedRange<Int>
  var rows: ClosedRange<Int>

  init(columns: ClosedRange<Int>, rows: ClosedRange<Int>) {
    self.columns = columns
    self.rows = rows
  }

  /// Parses the names of two opposite corners, e.g. `A1:D20`.
  init?(_ name: String) {
    let corners = name.split(separator: ":", omittingEmptySubsequences: false)
      .map { CellPosition(String($0)) }
    guard corners.count == 2, let first = corners[0], let second = corners[1] else {
      return nil
    }
    self.init(columns: min(first.column, second.column)...max(first.column, second.column),
              rows: min(first.row, second.row)...max(first.row, second.row))
  }

  var description: String {
    let first = CellPosition(column: self.columns.lowerBound, row: self.rows.lowerBound)
    let last = CellPosition(column: self.columns.upperBound, row: self.rows.upperBound)
    return "\(first):\(last)"
  }

  func contains(_ pos: CellPosition) -> Bool {
    return self.columns.contains(pos.column) && self.rows.contains(pos.row)
  }
}
