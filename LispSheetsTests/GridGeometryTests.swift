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
    let viewport = GridViewport(geometry, visible: CGRect(x: 0, y: 48, width: 200, height: 100))
    #expect(viewport.scrollPoint(toShow: CellPosition(column: 1, row: 3)) == nil)
    #expect(viewport.scrollPoint(toShow: CellPosition(column: 2, row: 1)) ==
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
    let viewport = GridViewport(geometry, visible: CGRect(x: 0, y: 48, width: 200, height: 100))
    let cell = GridSelection(CellPosition(column: 0, row: 2))
    let extended = cell.extended(to: CellPosition(column: 2, row: 2))
    #expect(viewport.scrollPoint(from: cell, to: extended) == CGPoint(x: 88, y: 48))
    #expect(viewport.scrollPoint(from: extended, to: cell) == nil)
    // The rows of a whole column do not matter
    let column = GridSelection(CellPosition(column: 1, row: 0), .columns)
    #expect(viewport.scrollPoint(from: cell, to: column) == nil)
    let columns = column.extended(1, 0)
    #expect(viewport.scrollPoint(from: column, to: columns) == CGPoint(x: 88, y: 48))
    let sheet = GridSelection(CellPosition(column: 9, row: 9), .sheet)
    #expect(viewport.scrollPoint(from: cell, to: sheet) == nil)
  }

  @Test func theGridHasRoomAfterTheLastCell() {
    var sheet = WorkbookSheet(name: "Data")
    sheet.cells[CellPosition(column: 30, row: 500)] = Cell(.value(CellValue("x")))
    let geometry = GridGeometry(sheet, selection: CellPosition(column: 0, row: 600))
    #expect(geometry.columns.count == 40 && geometry.rows.count == 650)
  }

  // MARK: - Frozen columns and rows

  /// Two frozen columns and one frozen row, scrolled by 300 and 100 points
  private var frozen: GridViewport {
    let geometry = GridGeometry(WorkbookSheet(name: "Data"),
                                selection: CellPosition(column: 0, row: 0))
    return GridViewport(geometry, visible: CGRect(x: 300, y: 100, width: 600, height: 400),
                        frozenColumns: 2, frozenRows: 1)
  }

  @Test func partsOfTheGrid() {
    let viewport = self.frozen
    #expect(viewport.parts == [.cells, .rows, .columns, .corner])
    #expect(viewport.frame(of: .corner) == CGRect(x: 0, y: 0, width: 192, height: 24))
    #expect(viewport.frame(of: .cells) == CGRect(x: 192, y: 24, width: 408, height: 376))
    #expect(viewport.area(of: .rows) == CGRect(x: 492, y: 0, width: 408, height: 24))
    #expect(viewport.area(of: .columns) == CGRect(x: 0, y: 124, width: 192, height: 376))
    #expect(viewport.columns(of: .corner) == 0...1 && viewport.rows(of: .corner) == 0...0)
    #expect(viewport.columns(of: .cells) == 5...9 && viewport.rows(of: .cells) == 5...20)
    #expect(viewport.firstColumn == 0 && viewport.firstRow == 0)
    // Of B1:F1, column B is frozen
    let row = CGRect(x: 96, y: 0, width: 5 * 96, height: 24)
    #expect(viewport.contentFrame(of: row, in: .corner) ==
              CGRect(x: 396, y: 100, width: 96, height: 24))
    #expect(viewport.contentFrame(of: row, in: .rows) ==
              CGRect(x: 492, y: 100, width: 84, height: 24))
    #expect(viewport.contentFrame(of: row, in: .cells).isNull)
    #expect(GridViewport(viewport.geometry, visible: viewport.visible).parts == [.cells])
  }

  @Test func frozenCellsAreNotRepeatedBeyondTheStart() {
    let viewport = GridViewport(self.frozen.geometry,
                                visible: CGRect(x: -50, y: -50, width: 600, height: 400),
                                frozenColumns: 2, frozenRows: 1)
    #expect(viewport.scrollingColumns.lowerBound == 2 && viewport.scrollingRows.lowerBound == 1)
    #expect(viewport.position(at: CGPoint(x: 200, y: 30)) == CellPosition(column: 2, row: 1))
  }

  @Test func positionsWithFrozenCells() {
    let viewport = self.frozen
    #expect(viewport.position(at: CGPoint(x: 100, y: 10)) == CellPosition(column: 1, row: 0))
    #expect(viewport.position(at: CGPoint(x: 200, y: 10)) == CellPosition(column: 5, row: 0))
    #expect(viewport.position(at: CGPoint(x: 10, y: 30)) == CellPosition(column: 0, row: 5))
    #expect(viewport.position(atContent: CGPoint(x: 400, y: 110)) ==
              CellPosition(column: 1, row: 0))
    #expect(viewport.position(atContent: CGPoint(x: 500, y: 130)) ==
              CellPosition(column: 5, row: 5))
    // Frozen cells are where the view shows them, and all others where they are in the content
    #expect(viewport.point(atContent: CGPoint(x: 500, y: 130)) == CGPoint(x: 500, y: 130))
    #expect(viewport.point(atContent: CGPoint(x: 310, y: 105)) == CGPoint(x: 10, y: 5))
  }

  @Test func scrollsBesideFrozenCells() {
    let viewport = self.frozen
    // Frozen cells are always visible, and others can be below them
    #expect(viewport.scrollPoint(toShow: CellPosition(column: 1, row: 0)) == nil)
    #expect(viewport.scrollPoint(toShow: CellPosition(column: 6, row: 6)) == nil)
    #expect(viewport.scrollPoint(toShow: CellPosition(column: 4, row: 6)) ==
              CGPoint(x: 192, y: 100))
    #expect(viewport.scrollPoint(toShow: CellPosition(column: 2, row: 1)) == .zero)
    #expect(viewport.scrollPoint(toShow: CellPosition(column: 0, row: 30)) ==
              CGPoint(x: 300, y: 344))
  }

  @Test func jumpsCenterTheSelection() throws {
    let viewport = self.frozen
    func point(_ name: String) throws -> CGPoint? {
      return viewport.scrollPoint(toCenter: try #require(GridSelection(name)))
    }
    // Already visible: beside the frozen cells, or one of them
    #expect(try point("G10") == nil)
    #expect(try point("A1") == nil)
    // The room beside the frozen cells is 408 x 376 points
    #expect(try point("M51") == CGPoint(x: 1152 - 192 - 156, y: 1200 - 24 - 176))
    // The column is frozen, and only the row matters
    #expect(try point("A51") == CGPoint(x: 300, y: 1000))
    // The ends of the grid
    #expect(try point("C2") == .zero)
    #expect(try point("Z100") == CGPoint(x: 26 * 96 - 600, y: 2400 - 400))
    // Whole columns and rows keep the other direction
    #expect(try point("M:M") == CGPoint(x: 804, y: 100))
    #expect(try point("51:51") == CGPoint(x: 300, y: 1000))
    // The grid has become smaller, so the horizontal offset has to change, too
    let old = GridViewport(viewport.geometry,
                           visible: CGRect(x: 4000, y: 100, width: 600, height: 400),
                           frozenColumns: 2, frozenRows: 1)
    #expect(old.scrollPoint(toCenter: try #require(GridSelection("A51"))) ==
              CGPoint(x: 26 * 96 - 600, y: 1000))
    // There is not enough room for all of it, so the start is visible
    #expect(try point("M51:Z90") == CGPoint(x: 960, y: 1176))
  }

  @Test func countsOfFrozenColumns() {
    let axis = GridGeometry.Axis(count: 10, defaultSize: 20, sizes: [1: 50])
    #expect([-5, 9, 10, 44, 45, 80, 1000].map { axis.count(closestTo: $0) } ==
              [0, 0, 1, 1, 2, 3, 10])
    #expect(axis.frozenCount(3, in: 150) == 3)
    // 70 of 105 points are two thirds, and the third column does not fit
    #expect(axis.frozenCount(3, in: 105) == 2)
    #expect(axis.frozenCount(3, in: 90) == 1)
    #expect(axis.frozenCount(3, in: 0) == 0)
    #expect(axis.frozenCount(100, in: 10_000) == 9)
  }
}
