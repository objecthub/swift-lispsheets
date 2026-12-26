//
//  GridSelectionTests.swift
//  LispSheetsTests
//

import Testing
@testable import LispSheets

struct GridSelectionTests {

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  private func area(_ selection: GridSelection) -> String? {
    return selection.area?.description
  }

  @Test func selectsRectangles() throws {
    let cell = GridSelection(try self.position("C3"))
    #expect(cell.isSingleCell && self.area(cell) == "C3:C3")
    // The active cell can be any corner
    let selection = cell.extended(to: try self.position("B5"))
    #expect(!selection.isSingleCell && self.area(selection) == "B3:C5")
    #expect(selection.active == cell.active)
    #expect(selection.contains(try self.position("B4")))
    #expect(!selection.contains(try self.position("D4")))
    #expect(!selection.contains(try self.position("B6")))
    #expect(try selection.last == self.position("C5"))
  }

  @Test func selectsColumnsRowsAndTheSheet() throws {
    let pos = try self.position("C3")
    let column = GridSelection(pos, .columns)
    #expect(column.columns == 2...2 && column.rows == nil && column.area == nil)
    #expect(!column.isSingleCell)
    #expect(column.contains(try self.position("C999")))
    #expect(!column.contains(try self.position("D3")))
    #expect(column.extended(to: try self.position("A9")).columns == 0...2)
    #expect(column.extended(0, 1) == column)
    let rows = GridSelection(pos, .rows).extended(5, 2)
    #expect(rows.rows == 2...4 && rows.columns == nil && rows.end.column == 2)
    #expect(rows.contains(try self.position("ZZ5")))
    #expect(!rows.contains(try self.position("C6")))
    let sheet = GridSelection(pos, .sheet)
    #expect(sheet.contains(try self.position("ZZ999")) && sheet.active == pos)
    #expect(sheet.extended(1, 1) == sheet)
  }

  @Test func movesWithinTheSheet() throws {
    let selection = GridSelection(try self.position("A1"))
    #expect(selection.moved(-1, -1) == selection)
    #expect(try selection.moved(1, 2) == GridSelection(self.position("B3")))
    #expect(self.area(selection.extended(2, 1).extended(-1, 0)) == "A1:B2")
    // Moving starts at the active cell and selects a single cell
    #expect(self.area(selection.extended(2, 2).moved(1, 0)) == "B1:B1")
    let last = GridSelection(CellPosition(column: CellPosition.maxColumn, row: 0))
    #expect(last.moved(1, 0) == last)
  }
}
