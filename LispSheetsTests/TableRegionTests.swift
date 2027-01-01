//
//  TableRegionTests.swift
//  LispSheetsTests
//

import Foundation
import LispKitCS
import Testing
@testable import LispSheets

/// Tests of tables that consist of cells
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct TableRegionTests {

  private let undoManager = UndoManager()

  nonisolated private static let cells = ["A1": "item", "B1": "amount", "A2": "Pen", "B2": "3",
                                          "A3": "Book", "B3": "20"]

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  private func area(_ name: String) throws -> CellArea {
    return try #require(CellArea(name))
  }

  private func makeModel(_ cells: [String: String] = cells,
                         _ area: String = "A1:B3",
                         columns: [TableColumn] = [],
                         hasNames: Bool = true) async throws -> WorkbookModel {
    var sheet = WorkbookSheet(name: "Data")
    for (pos, input) in cells {
      sheet.setContent(try CellContent(input: input), at: try self.position(pos))
    }
    sheet.tables = [TableDefinition(name: "Sales", columns: columns,
                                    source: .region(try self.area(area), hasNames: hasNames))]
    var workbook = Workbook()
    workbook.sheets = [sheet]
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    model.trust()
    model.undoManager = self.undoManager
    self.undoManager.groupsByEvent = false
    await model.waitUntilIdle()
    return model
  }

  /// Makes a change that is an undo step of its own.
  private func step(_ change: () async throws -> Void) async throws {
    self.undoManager.beginUndoGrouping()
    defer {
      self.undoManager.endUndoGrouping()
    }
    try await change()
  }

  private func set(_ input: String, _ pos: String, _ model: WorkbookModel) async throws {
    try await self.step {
      try model.setCell(input, at: try self.position(pos), sheet: model.workbook.sheets[0].id)
    }
  }

  private func input(_ pos: String, _ model: WorkbookModel) throws -> String? {
    return model.input(at: try self.position(pos), sheet: model.workbook.sheets[0].id)
  }

  private func text(_ pos: String, _ model: WorkbookModel) throws -> String? {
    let state = model.state(of: try self.position(pos), sheet: model.workbook.sheets[0].id)
    return state?.error.map { "error: " + $0 } ?? state?.text
  }

  private func table(_ model: WorkbookModel) -> TableDefinition {
    return model.workbook.sheets[0].tables[0]
  }

  private func content(_ model: WorkbookModel) -> TableContent? {
    return model.tableState(self.table(model).id).content
  }

  // MARK: - Columns

  @Test func columnsHaveAutomaticTypes() async throws {
    let model = try await self.makeModel()
    #expect(self.content(model)?.columns == [TableColumn("item", .string),
                                             TableColumn("amount", .integer)])
    let (id, sheet) = (self.table(model).id, model.workbook.sheets[0].id)
    try await self.step { try model.setType(.double, ofColumn: "amount", table: id, sheet: sheet) }
    await model.waitUntilIdle()
    #expect(self.table(model).columns == [TableColumn("item", .automatic),
                                          TableColumn("amount", .double)])
    #expect(self.content(model)?.columns == [TableColumn("item", .string),
                                             TableColumn("amount", .double)])
    try await self.step {
      try model.setType(.automatic, ofColumn: "amount", table: id, sheet: sheet)
    }
    #expect(self.table(model).columns.isEmpty)
  }

  @Test func marksValuesThatDoNotFit() async throws {
    let model = try await self.makeModel(columns: [TableColumn("amount", .integer)])
    try await self.set("many", "B3", model)
    await model.waitUntilIdle()
    let content = try #require(self.content(model))
    #expect(content.misfits == [0: [1]] && content.sourceColumns == [1])
    #expect(content.invalidRows == [1])
    #expect(self.table(model).column(at: try self.position("B2"), content)?.type == .integer)
    #expect(self.table(model).column(at: try self.position("A2"), content) == nil)
  }

  @Test func regionsNeedNoNames() async throws {
    let model = try await self.makeModel(["A1": "Pen", "B1": "3", "D1": "=self.Sales.column2[0]"],
                                         "A1:B2", hasNames: false)
    #expect(self.content(model)?.columns.map(\.name) == ["column1", "column2"])
    #expect(self.content(model)?.rowCount == 1)
    let (id, sheet) = (self.table(model).id, model.workbook.sheets[0].id)
    try await self.step { try model.renameColumn("column2", to: "price", ofTable: id, sheet: sheet) }
    await model.waitUntilIdle()
    #expect(try self.input("D1", model) == "=self.Sales.price[0]")
    #expect(try self.text("D1", model) == "3")
    // The columns keep their names if another one is inserted
    try await self.step { try await model.apply(.insertColumns(at: 1, count: 1), toSheet: sheet) }
    await model.waitUntilIdle()
    #expect(self.table(model).columns.map(\.name) == ["column1", "column2", "price"])
    #expect(try self.text("E1", model) == "3")
    try await self.step { try model.clearCells(ofSheet: sheet) { $0.column < 3 } }
    await model.waitUntilIdle()
    #expect(self.content(model)?.rowCount == 0)
  }

  @Test func togglesNames() async throws {
    let model = try await self.makeModel(columns: [TableColumn("item", .automatic),
                                                   TableColumn("amount", .double)])
    let (id, sheet) = (self.table(model).id, model.workbook.sheets[0].id)
    try await self.step { try model.setHasNames(false, ofTable: id, sheet: sheet) }
    #expect(self.table(model).columns == [TableColumn("column1", .automatic),
                                          TableColumn("column2", .double)])
    try await self.step { try model.setHasNames(true, ofTable: id, sheet: sheet) }
    #expect(self.table(model).columns == [TableColumn("item", .automatic),
                                          TableColumn("amount", .double)])
  }

  @Test func columnsFollowTheArea() async throws {
    let model = try await self.makeModel(columns: [TableColumn("item", .string),
                                                   TableColumn("amount", .double)])
    let (id, sheet) = (self.table(model).id, model.workbook.sheets[0].id)
    try await self.step { try model.setArea(try self.area("A1:C3"), ofTable: id, sheet: sheet) }
    await model.waitUntilIdle()
    // An empty column has no name yet
    #expect(self.content(model)?.columns.map(\.name) == ["item", "amount"])
    try await self.set("unit", "C1", model)
    #expect(self.table(model).columns.map(\.name) == ["item", "amount", "unit"])
    try await self.step { try await model.apply(.deleteColumns(at: 1, count: 1), toSheet: sheet) }
    #expect(self.table(model).columns.map(\.name) == ["item", "unit"])
    try await self.step { try model.setArea(try self.area("A1:A3"), ofTable: id, sheet: sheet) }
    await model.waitUntilIdle()
    #expect(self.content(model)?.columns.map(\.name) == ["item"])
  }

  // MARK: - Growing

  @Test func growsWithValuesBelow() async throws {
    let model = try await self.makeModel()
    try await self.set("Cup", "A4", model)
    await model.waitUntilIdle()
    #expect(self.table(model).source.area == (try self.area("A1:B4")))
    #expect(self.content(model)?.rowCount == 3)
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(self.table(model).source.area == (try self.area("A1:B3")))
    #expect(try self.input("A4", model) == nil)
    self.undoManager.redo()
    #expect(self.table(model).source.area == (try self.area("A1:B4")))
    #expect(try self.input("A4", model) == "Cup")
    // Neither formulas nor other places belong to the table
    try await self.set("=sum(B2:B4)", "B5", model)
    try await self.set("x", "C2", model)
    try await self.set("x", "A7", model)
    #expect(self.table(model).source.area == (try self.area("A1:B4")))
    // This row is no longer empty
    try await self.set("Total", "A5", model)
    #expect(self.table(model).source.area == (try self.area("A1:B4")))
  }

  @Test func growsWithPastedRows() async throws {
    let model = try await self.makeModel()
    let sheet = model.workbook.sheets[0].id
    try await self.step {
      _ = try await model.paste(text: "Cup\t1\nBag\t2\n\nx\t9",
                                into: StyleArea(try self.area("A4:A4")), ofSheet: sheet)
    }
    #expect(self.table(model).source.area == (try self.area("A1:B5")))
    self.undoManager.undo()
    #expect(self.table(model).source.area == (try self.area("A1:B3")))
  }

  @Test func doesNotGrowIntoOtherTables() async throws {
    let model = try await self.makeModel()
    let sheet = model.workbook.sheets[0].id
    let other = TableDefinition(name: "Other",
                                source: .region(try self.area("B4:C6"), hasNames: false))
    try await self.step { try model.addTable(other, toSheet: sheet) }
    try await self.set("Cup", "A4", model)
    #expect(self.table(model).source.area == (try self.area("A1:B3")))
    var overlapping = other.copy(named: "Third")
    #expect(throws: WorkbookModel.ModelError.overlappingTables("Other")) {
      try model.addTable(overlapping, toSheet: sheet)
    }
    overlapping.source = .region(try self.area("B3:B3"))
    #expect(throws: WorkbookModel.ModelError.overlappingTables("Sales")) {
      try model.addTable(overlapping, toSheet: sheet)
    }
  }

  // MARK: - Names

  @Test func namesInCellsRenameColumns() async throws {
    var cells = TableRegionTests.cells
    cells["D1"] = "=sum(Data.Sales.amount)"
    cells["D2"] = "@=(vector-length (member-ref (member-ref Data 'Sales) 'amount))"
    cells["D3"] = "=(s => s.amount[0])(Data.Sales)"
    let model = try await self.makeModel(cells, columns: [TableColumn("item", .automatic),
                                                          TableColumn("amount", .double)])
    var table = self.table(model)
    table.invariant = TableInvariant(columns: ["amount"], predicate: "a => a > 0")
    try await self.step { try model.setTable(table, ofSheet: model.workbook.sheets[0].id) }
    try await self.set("price", "B1", model)
    await model.waitUntilIdle()
    #expect(self.table(model).columns == [TableColumn("item", .automatic),
                                          TableColumn("price", .double)])
    #expect(self.table(model).invariant?.columns == ["price"])
    #expect(try self.input("D1", model) == "=sum(Data.Sales.price)")
    #expect(try self.input("D2", model)?.contains("'price)") ?? false)
    #expect(try self.text("D1", model) == "23.0")
    #expect(model.leftUses == [.cell(model.workbook.sheets[0].id, try self.position("D3"))])
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(self.table(model) == table)
    #expect(try self.input("B1", model) == "amount")
    #expect(try self.input("D1", model) == "=sum(Data.Sales.amount)")
  }

  @Test func renamesColumnsInCells() async throws {
    let model = try await self.makeModel()
    let (id, sheet) = (self.table(model).id, model.workbook.sheets[0].id)
    try await self.step { try model.renameColumn("amount", to: "price", ofTable: id, sheet: sheet) }
    #expect(try self.input("B1", model) == "price")
    #expect(throws: WorkbookModel.ModelError.duplicateColumnName("item")) {
      try model.renameColumn("price", to: "item", ofTable: id, sheet: sheet)
    }
    #expect(throws: WorkbookModel.ModelError.invalidColumnName("valid?")) {
      try model.renameColumn("price", to: "valid?", ofTable: id, sheet: sheet)
    }
  }

  @Test func namesCanBeDeletedFirst() async throws {
    let model = try await self.makeModel(columns: [TableColumn("item", .string),
                                                   TableColumn("amount", .double)])
    try await self.set("", "B1", model)
    try await self.set("price", "B1", model)
    #expect(self.table(model).columns.map(\.name) == ["item", "price"])
    // Two columns that change their places are not renamed
    let sheet = model.workbook.sheets[0].id
    try await self.step {
      _ = try await model.paste(text: "price\titem", into: StyleArea(try self.area("A1:A1")),
                                ofSheet: sheet)
    }
    #expect(self.table(model).columns.map(\.name) == ["item", "price"])
  }

  private func rename(_ source: String, _ new: String = "x", isOwnSheet: Bool = false,
                      syntax: CSSyntax = .cs) -> String {
    return NameChange(kind: .column(sheet: "Data", table: "Sales"), old: "Q1", new: new)
      .source(from: source, syntax: syntax, isOwnSheet: isOwnSheet)
  }

  @Test func renamesColumnsInFormulas() {
    #expect(self.rename("Data.Sales.Q1[0] + Q1 + Data.Q1 + Data.Other.Q1") ==
              "Data.Sales.x[0] + Q1 + Data.Q1 + Data.Other.Q1")
    #expect(self.rename("self.Sales.Q1 + y.Data.Sales.Q1") == "self.Sales.Q1 + y.Data.Sales.Q1")
    #expect(self.rename("self.Sales.Q1", "a b", isOwnSheet: true) == "self.Sales.`a b`")
    #expect(self.rename("(f Data.Sales.Q1 Q1 (member-ref Data.Sales 'Q1) 'Q1)", syntax: .lispkit) ==
              "(f Data.Sales.x Q1 (member-ref Data.Sales 'x) 'Q1)")
    #expect(self.rename("(member-ref (member-ref Data 'Sales) 'Q1)", syntax: .lispkit) ==
              "(member-ref (member-ref Data 'Sales) 'x)")
    #expect(self.rename("(member-ref (member-ref Data 'Other) 'Q1)", syntax: .lispkit) ==
              "(member-ref (member-ref Data 'Other) 'Q1)")
  }

  // MARK: - Creating and invariants

  @Test func findsCellsForNewTables() async throws {
    let model = try await self.makeModel()
    let sheet = model.workbook.sheets[0].id
    #expect(throws: WorkbookModel.ModelError.overlappingTables("Sales")) {
      try model.newTable(from: GridSelection(try self.position("B2")), sheet: sheet)
    }
    try await self.step { try model.removeTable(self.table(model).id, ofSheet: sheet) }
    #expect(try self.input("A1", model) == "item")
    for selection in ["B2", "A:B", "1:3", "A1:B3"] {
      let table = try model.newTable(from: try #require(GridSelection(selection)), sheet: sheet)
      #expect(table.source == .region(try self.area("A1:B3")))
      #expect(try model.preview(of: table, ofSheet: sheet).columns ==
                [TableColumn("item", .string), TableColumn("amount", .integer)])
    }
    let rows = try model.newTable(from: try #require(GridSelection("A2:B3")), sheet: sheet)
    #expect(rows.source == .region(try self.area("A2:B3"), hasNames: false))
    #expect(throws: TableError.self) {
      try model.newTable(from: GridSelection(try self.position("H9")), sheet: sheet)
    }
  }

  @Test func tableInvariantsFollowEdits() async throws {
    let model = try await self.makeModel()
    let (id, sheet) = (self.table(model).id, model.workbook.sheets[0].id)
    var table = self.table(model)
    table.tableInvariant = WholeTableInvariant(predicate: "t => unique-column-values(t, \"item\")")
    try await self.step { try model.setTable(table, ofSheet: sheet) }
    await model.waitUntilIdle()
    #expect(model.tableState(id).invariantResult == .satisfied)
    // The input is not refused, and the row is added to the table
    try await self.set("Pen", "A4", model)
    await model.waitUntilIdle()
    #expect(self.content(model)?.invalidRows == [0, 2])
    table = self.table(model)
    table.tableInvariant?.isOn = false
    try await self.step { try model.setTable(table, ofSheet: sheet) }
    await model.waitUntilIdle()
    #expect(self.content(model)?.invalidRows == [])
    #expect(model.tableState(id).invariantResult == nil)
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(self.content(model)?.invalidRows == [0, 2])
    self.undoManager.undo()
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(self.table(model).tableInvariant == nil)
    #expect(self.content(model)?.invalidRows == [])
  }

  @Test func findsOldNamesInTableInvariants() async throws {
    let model = try await self.makeModel()
    let (id, sheet) = (self.table(model).id, model.workbook.sheets[0].id)
    var table = self.table(model)
    // It does not contain the name of the table
    table.tableInvariant = WholeTableInvariant(predicate: "t => unique-column-values(t, \"item\")")
    try await self.step { try model.setTable(table, ofSheet: sheet) }
    try await self.step { try model.renameColumn("amount", to: "n", ofTable: id, sheet: sheet) }
    #expect(model.leftUses == [])
    try await self.step { try model.renameColumn("item", to: "name", ofTable: id, sheet: sheet) }
    #expect(model.leftUses == [.tableCode(sheet, id)])
    #expect(self.table(model).tableInvariant == table.tableInvariant)
    await model.waitUntilIdle()
    #expect(model.tableState(id).failure?.contains("item") ?? false)
  }

  @Test func invariantsCanBeOff() async throws {
    let model = try await self.makeModel()
    var table = self.table(model)
    table.invariant = TableInvariant(columns: ["amount"], predicate: "a => a > 5")
    let sheet = model.workbook.sheets[0].id
    try await self.step { try model.setTable(table, ofSheet: sheet) }
    await model.waitUntilIdle()
    #expect(self.content(model)?.invalidRows == [0])
    table.invariant?.isOn = false
    try await self.step { try model.setTable(table, ofSheet: sheet) }
    await model.waitUntilIdle()
    #expect(self.content(model)?.invalidRows == [])
    #expect(try TableDefinition(table.message) == table)
  }
}
