//
//  CellInputTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
import LispKitCS
@testable import LispSheets

/// Tests of what users type into cells, and of changes of rows and columns
@MainActor
struct CellInputTests {

  nonisolated private static let inputs: [(String, CellContent)] = [
    ("Hello", .text("Hello")), (" 1", .text(" 1")), ("inf", .text("inf")), ("1/3", .text("1/3")),
    ("42", .datum("42")), ("-1", .datum("-1")), ("3.5", .datum("3.5")), ("3.0", .datum("3.0")),
    ("true", .datum("#t")), ("false", .datum("#f")), ("'42", .text("42")), ("'=x", .text("=x")),
    ("''", .text("'")), ("'2026-12-25", .text("2026-12-25")), ("'true", .text("true")),
    ("=A1 + 1", .formula("A1 + 1", syntax: .cs)),
    ("#=(+ A1 1)", .formula("(+ A1 1)", syntax: .lispkit)),
    ("2026-12-25", .date(CellDate(year: 2026, month: 12, day: 25))),
    ("2026-13-25", .text("2026-13-25"))
  ]

  @Test(arguments: inputs)
  func inputs(input: String, content: CellContent) throws {
    #expect(try CellContent(input: input) == content)
    #expect(content.input == input)
  }

  @Test func otherInputs() throws {
    #expect(try CellContent(input: "") == nil)
    #expect(try CellContent(input: "1e3") == .datum("1000.0"))
    #expect(try CellContent(input: "TRUE") == .datum("#t"))
    #expect(try CellContent(input: "'plain") == .text("plain"))
  }

  /// Every value that can be typed is read back unchanged, or as a formula that computes it.
  @Test func inputsOfOtherContents() throws {
    #expect(CellContent.text("").input == "'")
    #expect(try CellContent(input: "'") == .text(""))
    #expect(CellContent.datum("(1 2)").input == "#='(1 2)")
    #expect(CellContent.datum("1/3").input == "#='1/3")
    #expect(CellContent.datum("123456789012345678901").input == "#='123456789012345678901")
    #expect(CellContent.image(asset: "x.png").input == nil)
    #expect(CellContent.serialized(Data()).input == nil)
  }

  @Test(arguments: ["=", "=1 +", "=(", "=1 2", "#=", "#=(+ 1", "#=1 2"])
  func syntaxErrors(_ input: String) {
    #expect(throws: FormulaError.self) {
      try CellContent(input: input)
    }
  }

  // MARK: - Rows and columns

  private func makeSheet() -> WorkbookSheet {
    var sheet = WorkbookSheet(name: "Data")
    for i in 0..<4 {
      sheet.cells[CellPosition(column: i, row: i)] = Cell(.datum("\(i)"))
      sheet.layout.rowHeights[i] = Double(i)
      sheet.layout.columnWidths[i] = Double(i)
      sheet.styles.rows[i] = CellStyle(size: Double(i))
    }
    sheet.layout.frozenRows = 2
    sheet.layout.frozenColumns = 3
    sheet.tables = [TableDefinition(name: "T", source: .region(CellArea("B2:C4")!)),
                    TableDefinition(name: "Orders", source: .json(asset: "a.json"))]
    return sheet
  }

  @Test func insertedRows() {
    var sheet = self.makeSheet()
    sheet.apply(.insertRows(at: 1, count: 2))
    #expect(sheet.cells.keys.sorted().map(\.description) == ["A1", "B4", "C5", "D6"])
    #expect(sheet.layout.rowHeights == [0: 0, 3: 1, 4: 2, 5: 3])
    #expect(sheet.styles.rows[5] == CellStyle(size: 3))
    #expect(sheet.layout.columnWidths.count == 4)
    #expect(sheet.layout.frozenRows == 4)
    #expect(sheet.tables[0].source == .region(CellArea("B4:C6")!))
  }

  @Test func deletedColumns() {
    var sheet = self.makeSheet()
    sheet.apply(.deleteColumns(at: 2, count: 2))
    #expect(sheet.cells.keys.sorted().map(\.description) == ["A1", "B2"])
    #expect(sheet.layout.columnWidths == [0: 0, 1: 1])
    #expect(sheet.layout.frozenColumns == 2)
    #expect(sheet.layout.rowHeights.count == 4)
    #expect(sheet.tables[0].source == .region(CellArea("B2:B4")!))
  }

  @Test func tablesDisappearWithTheirColumnNames() {
    var sheet = self.makeSheet()
    sheet.apply(.deleteRows(at: 1, count: 1))
    #expect(sheet.tables.map(\.name) == ["Orders"])
    #expect(sheet.layout.frozenRows == 1)
  }
}
