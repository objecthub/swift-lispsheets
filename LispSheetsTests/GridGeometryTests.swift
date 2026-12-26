//
//  GridGeometryTests.swift
//  LispSheetsTests
//

import CoreGraphics
import Testing
@testable import LispSheets

struct GridGeometryTests {

  @Test func offsetsAndSizes() {
    let axis = GridGeometry.Axis(count: 10, defaultSize: 20, sizes: [1: 50, 4: 0, 5: 10, 99: 7])
    #expect((0...10).map { axis.offset(of: $0) } ==
              [0, 20, 70, 90, 110, 110, 120, 140, 160, 180, 200])
    #expect(axis.size(of: 1) == 50 && axis.size(of: 2) == 20 && axis.size(of: 4) == 0)
    #expect(axis.length == 200)
  }

  @Test func indicesOfOffsets() {
    let axis = GridGeometry.Axis(count: 10, defaultSize: 20, sizes: [1: 50, 4: 0, 5: 10])
    let expected: [(CGFloat, Int)] = [
      (-5, 0), (0, 0), (19, 0), (20, 1), (69, 1), (70, 2), (90, 3), (109, 3), (110, 5), (119, 5),
      (120, 6), (199, 9), (200, 9), (1000, 9),
    ]
    for (offset, index) in expected {
      #expect(axis.index(at: offset) == index, "\(offset)")
    }
    #expect(axis.indices(from: 30, to: 95) == 1...3)
    #expect(axis.indices(from: 0, to: 0) == 0...0)
  }

  @Test func scrollsToTheSelection() {
    let sheet = WorkbookSheet(name: "Data")
    let geometry = GridGeometry(sheet, selection: CellPosition(column: 0, row: 0))
    #expect(geometry.columns.count == 26 && geometry.rows.count == 100)
    let visible = CGRect(x: 0, y: 48, width: 200, height: 100)
    #expect(geometry.scrollPoint(toShow: CellPosition(column: 1, row: 3), in: visible) == nil)
    #expect(geometry.scrollPoint(toShow: CellPosition(column: 2, row: 1), in: visible) ==
              CGPoint(x: 88, y: 24))
    #expect(geometry.position(at: CGPoint(x: 100, y: 30)) == CellPosition(column: 1, row: 1))
  }

  @Test func framesOfSelections() throws {
    let geometry = GridGeometry(WorkbookSheet(name: "Data"),
                                selection: CellPosition(column: 0, row: 0))
    let selection = GridSelection(CellPosition(column: 3, row: 2))
      .extended(to: CellPosition(column: 1, row: 4))
    #expect(geometry.frame(of: selection) == CGRect(x: 96, y: 48, width: 288, height: 72))
    let row = GridSelection(CellPosition(column: 3, row: 2), .rows)
    #expect(geometry.frame(of: row) == CGRect(x: 0, y: 48, width: 26 * 96, height: 24))
    let sheet = GridSelection(CellPosition(column: 3, row: 2), .sheet)
    #expect(geometry.frame(of: sheet) == CGRect(origin: .zero, size: geometry.size))
    #expect(geometry.rows.firstIndex(startingAt: 48) == 2)
    #expect(geometry.rows.firstIndex(startingAt: 49) == 3)
    #expect(geometry.rows.firstIndex(startingAt: 1_000_000) == 99)
  }

  @Test func scrollsToTheMovedEnd() {
    let geometry = GridGeometry(WorkbookSheet(name: "Data"),
                                selection: CellPosition(column: 0, row: 0))
    let visible = CGRect(x: 0, y: 48, width: 200, height: 100)
    let cell = GridSelection(CellPosition(column: 0, row: 2))
    let extended = cell.extended(to: CellPosition(column: 2, row: 2))
    #expect(geometry.scrollPoint(from: cell, to: extended, in: visible) == CGPoint(x: 88, y: 48))
    #expect(geometry.scrollPoint(from: extended, to: cell, in: visible) == nil)
    // The rows of a whole column do not matter
    let column = GridSelection(CellPosition(column: 1, row: 0), .columns)
    #expect(geometry.scrollPoint(from: cell, to: column, in: visible) == nil)
    let columns = column.extended(1, 0)
    #expect(geometry.scrollPoint(from: column, to: columns, in: visible) == CGPoint(x: 88, y: 48))
    let sheet = GridSelection(CellPosition(column: 9, row: 9), .sheet)
    #expect(geometry.scrollPoint(from: cell, to: sheet, in: visible) == nil)
  }

  @Test func theGridHasRoomAfterTheLastCell() {
    var sheet = WorkbookSheet(name: "Data")
    sheet.cells[CellPosition(column: 30, row: 500)] = Cell(.value(CellValue("x")))
    let geometry = GridGeometry(sheet, selection: CellPosition(column: 0, row: 600))
    #expect(geometry.columns.count == 40 && geometry.rows.count == 650)
  }
}
