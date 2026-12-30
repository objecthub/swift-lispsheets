//
//  GridSelectionTests.swift
//  LispSheetsTests
//

import LispKitCS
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
  }

  @Test func parsesNames() throws {
    func name(_ text: String) -> String? {
      return GridSelection(text).map(\.name)
    }
    #expect(name("b3") == "B3" && name(" $B$3 ") == "B3" && name("B3:B3") == "B3")
    #expect(name("C9:B2") == "B2:C9")
    #expect(name("d:b") == "B:D" && name("B*") == "B:B" && name("B*:D*") == "B:D")
    #expect(name("3:5") == "3:5" && name("*3") == "3:3" && name("*5:*3") == "3:5")
    for text in ["", "B", "3", "B2:", "B2:C", "B:3", "*", "A0", "B2:C3:D4", "ABCD1", "Sales"] {
      #expect(name(text) == nil)
    }
    #expect(name("A9999999999") == nil)
    #expect(GridSelection(try self.position("C3"), .sheet).name == "")
    #expect(GridSelection(try self.position("C3"), .columns).name == "C:C")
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

  @Test func staysWithinTheSheet() throws {
    var layout = SheetLayout()
    layout.columnCount = 3
    layout.rowCount = 5
    func name(_ name: String) throws -> String {
      return try #require(GridSelection(name)).clamped(to: layout).name
    }
    #expect(try name("C5") == "C5" && name("D6") == "C5" && name("B2:Z9") == "B2:C5")
    #expect(try name("B:F") == "B:C" && name("E:F") == "C:C" && name("4:9") == "4:5")
    #expect(GridSelection(try self.position("Z9"), .sheet).clamped(to: layout).kind == .sheet)
    // The arrow keys stop at the end
    let last = GridSelection(try self.position("C5"))
    #expect(last.moved(1, 0).clamped(to: layout) == last)
    #expect(last.extended(0, 1).clamped(to: layout) == last)
  }

  @Test func changesAllSelectedColumns() throws {
    let one = GridSelection(try self.position("C1"), .columns).changes
    #expect(one.map(\.title) == ["Insert Column Before", "Insert Column After", "Delete Column C"])
    #expect(one.map(\.change) == [.insertColumns(at: 2, count: 1), .insertColumns(at: 3, count: 1),
                                  .deleteColumns(at: 2, count: 1)])
    #expect(one.map(\.source) == [2, 2, nil])
    // It does not matter where the user has started to select
    for (start, end) in [("C1", "E1"), ("E1", "C1")] {
      let changes = GridSelection(try self.position(start), .columns)
        .extended(to: try self.position(end)).changes
      #expect(changes.map(\.title) == ["Insert 3 Columns Before", "Insert 3 Columns After",
                                       "Delete Columns C–E"])
      #expect(changes.map(\.change) == [.insertColumns(at: 2, count: 3),
                                        .insertColumns(at: 5, count: 3),
                                        .deleteColumns(at: 2, count: 3)])
      // New ones look like the selected one next to them
      #expect(changes.map(\.source) == [2, 4, nil])
    }
    // Nothing can be inserted after the last possible column
    let last = try #require(GridSelection("ZZY:ZZZ")).changes
    #expect(last.map(\.change.isValid) == [true, false, true])
  }

  @Test func selectsInsertedColumnsAndRows() throws {
    // The active cell stays in its row, which can be anywhere in the sheet
    let columns = GridSelection(try self.position("E7"), .columns)
      .extended(to: try self.position("C1"))
    #expect(columns.changes.map { columns.inserted(by: $0.change)?.name } == ["C:E", "F:H", nil])
    #expect(try columns.inserted(by: .insertColumns(at: 5, count: 3))?.active ==
              self.position("F7"))
    let rows = GridSelection(try self.position("D3"), .rows).extended(to: try self.position("A5"))
    #expect(rows.changes.map { rows.inserted(by: $0.change)?.name } == ["3:5", "6:8", nil])
    #expect(try rows.inserted(by: .insertRows(at: 5, count: 3))?.active == self.position("D6"))
    // Only as many columns as possible are selected
    let last = GridSelection(try self.position("ZZX1"), .columns)
      .extended(to: try self.position("ZZY1"))
    #expect(last.inserted(by: .insertColumns(at: CellPosition.maxColumn, count: 2))?.name ==
              "ZZZ:ZZZ")
  }

  @Test func changesAllSelectedRows() throws {
    let one = GridSelection(try self.position("A3"), .rows).changes
    #expect(one.map(\.title) == ["Insert Row Above", "Insert Row Below", "Delete Row 3"])
    let rows = GridSelection(try self.position("A5"), .rows).extended(to: try self.position("A3"))
    #expect(rows.changes.map(\.title) == ["Insert 3 Rows Above", "Insert 3 Rows Below",
                                          "Delete Rows 3–5"])
    #expect(rows.changes.map(\.change) == [.insertRows(at: 2, count: 3),
                                           .insertRows(at: 5, count: 3),
                                           .deleteRows(at: 2, count: 3)])
    #expect(rows.changes.map(\.source) == [2, 4, nil])
    #expect(GridSelection(try self.position("A3")).changes.isEmpty)
    #expect(GridSelection(try self.position("A3"), .sheet).changes.isEmpty)
  }

  // MARK: - Hidden columns and rows

  @Test func movingSkipsHiddenCells() throws {
    var layout = SheetLayout()
    layout.hiddenColumns = IndexRanges([0...0, 2...4, 25...25])
    layout.hiddenRows = IndexRanges([1...150])
    func moved(_ name: String, _ columns: Int, _ rows: Int) throws -> String {
      return GridSelection(try self.position(name))
        .moved(columns, rows, skippingHiddenOf: layout).name
    }
    #expect(try moved("B1", 1, 0) == "F1" && moved("F1", -1, 0) == "B1")
    #expect(try moved("B1", 0, 1) == "B152" && moved("B152", 0, -1) == "B1")
    // There is nothing visible in this direction
    #expect(try moved("B1", -1, 0) == "B1" && moved("Y1", 1, 0) == "Y1")
    // From a hidden cell
    #expect(try moved("D1", 1, 0) == "F1" && moved("D1", 0, 1) == "D152")
    let selection = GridSelection(try self.position("B1"))
      .extended(1, 0, in: MergedAreas(), skippingHiddenOf: layout)
    #expect(selection.name == "B1:F1")
  }

  @Test func menuItemsForHiddenColumns() throws {
    func titles(_ name: String, _ hidden: [ClosedRange<Int>]) throws -> [String] {
      return try #require(GridSelection(name)).unhideItems(IndexRanges(hidden), count: 26)
        .map(\.title)
    }
    #expect(try titles("F:F", [2...4]) == ["Unhide Columns C–E"])
    #expect(try titles("B:B", [2...4, 9...9]) == ["Unhide Columns C–E", "Unhide All Columns"])
    #expect(try titles("G:G", [2...4]) == ["Unhide All Columns"])
    #expect(try titles("A:Z", [2...2, 4...4, 6...7]) == ["Unhide Columns C–H"])
    #expect(try titles("3:3", [3...3]) == ["Unhide Row 4"])
    #expect(try titles("A:A", []) == [])
    #expect(try titles("C3", [2...4]) == [])
  }

  @Test func rangesOfIndices() {
    var set = IndexRanges([5...6, 1...2, 9...9])
    #expect(set.ranges == [1...2, 5...6, 9...9])
    set.insert(3...4)
    #expect(set.ranges == [1...6, 9...9])
    set.remove(3...3)
    #expect(set.ranges == [1...2, 4...6, 9...9])
    #expect(set.contains(4) && !set.contains(3) && !set.contains(10))
    #expect(set.outside(in: 0...10) == [0, 3, 7, 8, 10])
    #expect(set.firstOutside(from: 4) == 7 && set.firstOutside(from: 3) == 3)
    #expect(set.lastOutside(upTo: 6) == 3 && set.lastOutside(upTo: -1) == nil)
    set.insert(0...0)
    #expect(set.lastOutside(upTo: 2) == nil)
    set.remove(0...20)
    #expect(set.isEmpty)
  }
}
