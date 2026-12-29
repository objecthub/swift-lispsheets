//
//  MoveTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
import LispKit
import LispKitCS
@testable import LispSheets

/// Tests of moving columns and rows, for the user and for programs
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct MoveTests {

  private let undoManager = UndoManager()

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  private func area(_ name: String) throws -> CellArea {
    return try #require(CellArea(name))
  }

  /// Creates a workbook with the sheets Data and Other from inputs.
  private func makeModel(_ data: [String: String],
                         other: [String: String] = [:],
                         initializer: String = "",
                         _ change: (inout WorkbookSheet) throws -> Void = { _ in })
      async throws -> WorkbookModel {
    var workbook = Workbook()
    var sheets = [WorkbookSheet(name: "Data"), WorkbookSheet(name: "Other")]
    for (index, inputs) in [data, other].enumerated() {
      for (name, input) in inputs {
        sheets[index].cells[try self.position(name)] = Cell(try CellContent(input: input))
      }
    }
    sheets[0].initializer.syntax = .lispkit
    sheets[0].initializer.source = initializer
    try change(&sheets[0])
    workbook.sheets = sheets
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    model.undoManager = self.undoManager
    await model.waitUntilIdle()
    #expect(model.loadError == nil)
    return model
  }

  /// Moves columns such as `B:C` or rows such as `2:3` before the one called `target`.
  private func move(_ model: WorkbookModel, _ name: String, before target: String) async throws {
    let selection = try #require(GridSelection(name))
    let isColumns = selection.kind == .columns
    let index = try #require(isColumns ? CellPosition.column(named: target) :
                               CellPosition.row(named: target))
    let move = IndexMove(isColumns: isColumns, indices: try #require(selection.indices),
                         target: index)
    try await model.move(move, ofSheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
  }

  private func input(_ name: String, _ model: WorkbookModel, sheet: Int = 0) throws -> String? {
    return model.workbook.sheets[sheet].cells[try self.position(name)]?.content?.input
  }

  private func text(_ name: String, _ model: WorkbookModel, sheet: Int = 0) throws -> String? {
    return model.state(of: try self.position(name), sheet: model.workbook.sheets[sheet].id)?.text
  }

  // MARK: - Indices

  /// All moves of some of eight columns
  private nonisolated static let moves = (0..<8).flatMap { first in
    (first..<8).flatMap { last in
      (0...8).map { IndexMove(isColumns: true, indices: first...last, target: $0) }
    }
  }

  @Test func movesIndices() {
    for move in MoveTests.moves {
      // The same with a list
      let staying = Array(0..<8).filter { !move.indices.contains($0) }
      let isEmpty = move.indices.lowerBound...(move.indices.upperBound + 1) ~= move.target
      let order = isEmpty ? Array(0..<8) : staying.filter { $0 < move.target } + move.indices +
        staying.filter { $0 >= move.target }
      #expect((0..<8).map { move.moved($0) } == (0..<8).map { order.firstIndex(of: $0) })
      #expect(Array(move.newIndices) == move.indices.map { move.moved($0) })
      #expect(move.isEmpty == isEmpty)
      let hidden = IndexRanges([0...1, 3...5, 7...7])
      let moved = move.moved(hidden)
      #expect((0..<8).filter { moved.contains($0) } == order.indices.filter {
        hidden.contains(order[$0])
      })
    }
  }

  @Test func movesRanges() {
    for move in MoveTests.moves where !move.isEmpty {
      for lower in 0..<8 {
        for upper in lower..<8 {
          let new = move.moved(lower...upper)
          let range = Set(lower...upper)
          let block = Set(move.indices)
          let staying = range.subtracting(block)
          let cells = Set((0..<8).filter { new.contains(move.moved($0)) })
          if staying.isEmpty {
            #expect(cells == range)
          } else {
            // What stays belongs to it, and the moved columns do as a whole or not at all
            #expect(cells == staying || cells == staying.union(block))
            if block.isSubset(of: range) && move.target >= lower && move.target <= upper + 1 {
              #expect(new == lower...upper)
            }
          }
        }
      }
    }
  }

  @Test(arguments: [
    // first, last, target, frozen before, frozen after
    [4, 4, 1, 2, 3], [4, 4, 2, 2, 2], [4, 5, 0, 2, 4], [0, 0, 5, 2, 1], [0, 0, 2, 2, 2],
    [1, 2, 5, 2, 1], [0, 1, 5, 2, 0], [1, 2, 0, 2, 3], [4, 4, 0, 0, 0], [3, 3, 6, 2, 2]
  ])
  func movesFrozenEdge(_ values: [Int]) {
    let move = IndexMove(isColumns: true, indices: values[0]...values[1], target: values[2])
    #expect(move.moved(frozen: values[3]) == values[4])
  }

  @Test func findsTarget() {
    let axis = GridGeometry.Axis(count: 8, defaultSize: 10, sizes: [:],
                                 hidden: IndexRanges([3...4]))
    // C ends at 30, where F starts
    #expect(axis.target(moving: 0...0, to: 28) == 3)
    #expect(axis.target(moving: 0...0, to: 31) == 3)
    #expect(axis.target(moving: 0...0, to: 36) == 6)
    #expect(axis.target(moving: 0...0, to: 12) == nil)
    #expect(axis.target(moving: 0...0, to: 16) == 2)
    #expect(axis.target(moving: 2...2, to: 32) == nil)
    // Only hidden columns are between the old and the new place
    #expect(axis.target(moving: 5...5, to: 28) == nil)
    #expect(axis.target(moving: 5...5, to: 1) == 0)
    #expect(axis.target(moving: 5...5, forward: false) == 2)
    #expect(axis.target(moving: 2...2, forward: true) == 6)
    #expect(axis.target(moving: 7...7, forward: true) == nil)
    #expect(axis.target(moving: 0...1, forward: false) == nil)
  }

  @Test func selectionFollows() throws {
    let move = IndexMove(isColumns: true, indices: 1...2, target: 6)
    #expect(try #require(GridSelection("B:C")).following(move).name == "E:F")
    let rows = IndexMove(isColumns: false, indices: 4...4, target: 1)
    #expect(try #require(GridSelection("5:5")).following(rows).name == "2:2")
  }

  // MARK: - Formulas

  @Test func formulasFollow() async throws {
    // The examples of the design
    let formulas = ["J1": "=C2", "J2": "=$C$2", "J3": "=D2", "J4": "=sum(C2:C9)",
                    "J5": "=sum(B2:D2)", "J6": "=sum(E2:G2)"]
    let data = formulas.merging(["B2": "1", "C2": "2", "D2": "4", "E2": "8", "F2": "16",
                                 "G2": "32"]) { first, _ in first }
    var model = try await self.makeModel(data, other: ["A1": "=Data.C2 + Data.D2"])
    #expect(try self.text("J5", model) == "7")
    try await self.move(model, "C:C", before: "G")
    #expect(try (1...6).map { try self.input("J\($0)", model) } == [
      "=F2", "=$F$2", "=C2", "=sum(F2:F9)", "=sum(B2:C2)", "=sum(D2:G2)"
    ])
    #expect(try self.input("A1", model, sheet: 1) == "=Data.F2 + Data.C2")
    #expect(try self.text("A1", model, sheet: 1) == "6")
    #expect(try (1...6).map { try self.text("J\($0)", model) } == ["2", "2", "4", "2", "5", "58"])
    model = try await self.makeModel(data)
    try await self.move(model, "C:C", before: "B")
    #expect(try (1...6).map { try self.input("J\($0)", model) } == [
      "=B2", "=$B$2", "=D2", "=sum(B2:B9)", "=sum(B2:D2)", "=sum(E2:G2)"
    ])
    #expect(try self.text("J5", model) == "7")
  }

  @Test func rowsKeepTheirReferences() async throws {
    let model = try await self.makeModel(["A1": "1", "A2": "2", "A3": "4", "B1": "=A1",
                                          "B2": "=B1 + A2", "B3": "=B2 + A3", "C1": "=sum(A*)"])
    try await self.move(model, "3:3", before: "1")
    #expect(try self.input("B1", model) == "=B3 + A1")
    #expect(try self.input("B3", model) == "=B2 + A3")
    #expect(try self.input("C2", model) == "=sum(A*)")
    #expect(try ["B1", "B2", "B3", "C2"].map { try self.text($0, model) } == ["7", "1", "3", "7"])
  }

  // MARK: - Layout and styles

  @Test func layoutMoves() async throws {
    let red = CellStyle(background: StyleColor(red: 255, green: 0, blue: 0))
    let model = try await self.makeModel(["C1": "x"]) { sheet in
      sheet.layout.columnWidths = [2: 50, 5: 70]
      sheet.layout.hiddenColumns = IndexRanges([3...3])
      sheet.layout.frozenColumns = 1
      sheet.styles.columns = [2: red]
      sheet.cells[try self.position("D4")] = Cell(style: red)
    }
    try await self.move(model, "C:D", before: "A")
    let sheet = model.workbook.sheets[0]
    #expect(sheet.layout.columnWidths == [0: 50, 5: 70])
    #expect(sheet.layout.hiddenColumns == IndexRanges([1...1]))
    #expect(sheet.layout.frozenColumns == 3 && sheet.layout.columnCount == 26)
    #expect(sheet.styles.columns == [0: red])
    #expect(sheet.cells[try self.position("B4")]?.style == red)
    #expect(try self.input("A1", model) == "x")
  }

  // MARK: - Merged cells

  /// The cells C1:F1 are merged and have a border around them.
  private func makeMerged(_ data: [String: String] = [:]) async throws -> WorkbookModel {
    let inputs = data.merging(["C1": "Quarters", "J1": "=C1"]) { first, _ in first }
    return try await self.makeModel(inputs) { sheet in
      sheet.layout.mergedAreas = MergedAreas([try self.area("C1:F1")])
      sheet.setBorders(.outside, CellBorders.Edge(color: nil, width: 2),
                       in: StyleArea(try self.area("C1:F1")), workbookStyle: CellStyle())
    }
  }

  private func checkMerged(_ model: WorkbookModel, _ name: String) throws {
    let sheet = model.workbook.sheets[0]
    let area = try self.area(name)
    #expect(sheet.layout.mergedAreas.areas == (area.columns.count > 1 ? [area] : []))
    #expect(sheet.cells[area.first]?.content?.input == "Quarters")
    #expect(try self.input("J1", model) == "=\(area.first)")
    #expect(try self.text("J1", model) == "Quarters")
    for column in area.columns {
      let pos = CellPosition(column: column, row: 0)
      for side in CellBorders.Side.allCases {
        #expect((sheet.border(side, at: pos, workbookStyle: CellStyle()) != nil) ==
                  area.isEdge(side, of: pos), "\(side) of \(pos)")
      }
    }
  }

  @Test(arguments: [
    ["C:C", "F", "C1:F1"], ["F:F", "C", "C1:F1"], ["D:E", "C", "C1:F1"], ["C:C", "I", "C1:E1"],
    ["D:D", "I", "C1:E1"], ["B:B", "E", "B1:F1"], ["C:F", "A", "A1:D1"], ["A:A", "I", "B1:E1"],
    ["C:E", "I", "C1:C1"], ["B:C", "I", "B1:D1"]
  ])
  func mergedCellsAdapt(_ names: [String]) async throws {
    let model = try await self.makeMerged()
    try await self.move(model, names[0], before: names[1])
    try self.checkMerged(model, names[2])
  }

  @Test func refusesToCoverContent() async throws {
    let model = try await self.makeMerged(["B1": "x"])
    let old = model.workbook
    let (pos, area) = (try self.position("B1"), try self.area("C1:F1"))
    await #expect(throws: MoveError.covered(pos, area)) {
      try await self.move(model, "B:B", before: "E")
    }
    #expect(model.workbook == old)
    // It gets only next to the merged cell
    try await self.move(model, "B:B", before: "G")
    #expect(try self.input("F1", model) == "x")
  }

  @Test func refusesToOverlap() async throws {
    let areas = [try self.area("C1:F1"), try self.area("H1:I2")]
    let model = try await self.makeModel([:]) { sheet in
      sheet.layout.mergedAreas = MergedAreas(areas)
    }
    let old = model.workbook
    await #expect(throws: MoveError.self) {
      try await self.move(model, "H:I", before: "E")
    }
    #expect(model.workbook == old)
  }

  // MARK: - Tables

  private func makeTable() async throws -> WorkbookModel {
    return try await self.makeModel(["B2": "name", "C2": "n", "B3": "a", "C3": "1", "B4": "b",
                                     "C4": "2"]) { sheet in
      sheet.tables = [TableDefinition(name: "t", source: .region(try self.area("B2:C4")))]
    }
  }

  @Test(arguments: [
    ["C:C", "B", "B2:C4"], ["C:C", "F", "B2:B4"], ["B:C", "F", "D2:E4"], ["4:4", "3", "B2:C4"],
    ["4:4", "2", "B3:C4"], ["2:4", "9", "B6:C8"], ["9:9", "4", "B2:C5"], ["1:1", "9", "B1:C3"]
  ])
  func tablesAdapt(_ names: [String]) async throws {
    let model = try await self.makeTable()
    try await self.move(model, names[0], before: names[1])
    let area = try self.area(names[2])
    #expect(model.workbook.sheets[0].tables.map(\.source) == [.region(area)])
  }

  @Test func keepsNamesOfTable() async throws {
    let model = try await self.makeTable()
    for (rows, target) in [("2:2", "4"), ("1:2", "9"), ("2:3", "1")] {
      await #expect(throws: MoveError.tableNames("t")) {
        try await self.move(model, rows, before: target)
      }
    }
  }

  // MARK: - Undo and handlers

  @Test func isOneUndoStepWithoutHandlers() async throws {
    let model = try await self.makeModel(["A1": "2", "B1": "=A1 * 2"], initializer: """
      (add-change-handler! #f "A1:C9" (lambda (sheet cells) (cell-set! sheet "D9" "called")))
      """)
    let old = model.workbook
    try await self.move(model, "A:A", before: "D")
    #expect(try self.input("A1", model) == "=C1 * 2")
    #expect(try self.text("A1", model) == "4" && self.text("D9", model) == nil)
    let moved = model.workbook
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(model.workbook == old)
    #expect(try self.text("B1", model) == "4")
    self.undoManager.redo()
    await model.waitUntilIdle()
    #expect(model.workbook == moved)
  }

  @Test func checksPlace() async throws {
    let model = try await self.makeModel(["A1": "2"])
    let id = model.workbook.sheets[0].id
    for (indices, target) in [(0...0, 27), (25...26, 0), (0...0, -1)] {
      await #expect(throws: WorkbookModel.ModelError.invalidChange) {
        try await model.move(IndexMove(isColumns: true, indices: indices, target: target),
                             ofSheet: id)
      }
    }
    // The end of the sheet is a place, too
    try await model.move(IndexMove(isColumns: true, indices: 0...0, target: 26), ofSheet: id)
    #expect(try self.input("Z1", model) == "2")
  }

  // MARK: - Programs

  /// Runs a command that evaluates `body`.
  private func run(_ body: String, _ data: [String: String]) async throws -> WorkbookModel {
    let model = try await self.makeModel(
      data, other: ["A1": "=Data.A1"],
      initializer: "(add-command! \"Test\" (lambda () \(body)))")
    #expect(model.outcome.sheets.values.compactMap(\.error) == [])
    let command = try #require(model.commands.first)
    try await model.runCommand(command, sheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
    return model
  }

  @Test func movesInPrograms() async throws {
    // The program reads a formula that depends on what it has written before the move
    let model = try await self.run("""
      (cell-set! #f "A1" 5)
      (columns-move! #f "A" "D" 2)
      (rows-move! #f 0 2)
      (cell-set! #f "F1" (cell-ref #f 2 1))
      """, ["A1": "1", "B1": "=A1 * 2", "C1": "c"])
    #expect(model.commandError == nil)
    #expect(try ["A2", "B2", "C2", "F1"].map { try self.input($0, model) } == [
      "c", "5", "=B2 * 2", "10"
    ])
    #expect(try self.input("A1", model, sheet: 1) == "=Data.B2")
    #expect(try self.text("A1", model, sheet: 1) == "5")
  }

  @Test(arguments: [
    "(columns-move! #f \"Z\" \"A\" 2)", "(rows-move! #f 0 201)", "(rows-move! #f -1 3)",
    "(columns-move! #f \"A\" \"C\" 0)"
  ])
  func checksArguments(_ body: String) async throws {
    let model = try await self.run(body, ["A1": "1"])
    #expect(model.commandError != nil)
    #expect(try self.input("A1", model) == "1")
  }
}
