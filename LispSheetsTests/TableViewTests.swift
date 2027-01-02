//
//  TableViewTests.swift
//  LispSheetsTests
//

import Foundation
import LispKitCS
import Testing
@testable import LispSheets

/// Tests of what the user can change in the table view and in the inspector of a table
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct TableViewTests {

  private let undoManager = UndoManager()

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  /// Creates a model with the sheet `Data` and its table `Sales`, which comes from cells or from the
  /// file `sales.csv`.
  private func makeModel(_ cells: [String: String] = [:],
                         file: String = "",
                         initializer: String = "",
                         _ table: TableDefinition) async throws -> WorkbookModel {
    var sheet = WorkbookSheet(name: "Data")
    for (pos, input) in cells {
      sheet.setContent(try CellContent(input: input), at: try self.position(pos))
    }
    sheet.tables = [table]
    sheet.initializer.syntax = .lispkit
    sheet.initializer.source = initializer
    var workbook = Workbook()
    workbook.sheets = [sheet]
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    if !file.isEmpty {
      try model.addAssets([ImportedFile(path: "sales.csv", data: Data(file.utf8))])
      try model.setAsset("sales.csv", isLocked: false)
    }
    model.trust()
    model.undoManager = self.undoManager
    self.undoManager.groupsByEvent = false
    try await model.refreshTables()
    await model.waitUntilIdle()
    return model
  }

  /// Makes a change that is an undo step of its own, and waits for the table.
  private func step(_ model: WorkbookModel, _ change: () throws -> Void) async throws {
    self.undoManager.beginUndoGrouping()
    defer {
      self.undoManager.endUndoGrouping()
    }
    try change()
    await model.waitUntilIdle()
  }

  private func undo(_ model: WorkbookModel) async {
    self.undoManager.undo()
    await model.waitUntilIdle()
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

  private func content(_ model: WorkbookModel) throws -> TableContent {
    return try #require(model.tableState(self.table(model).id).content)
  }

  /// The names of the columns with their values
  private func columns(_ model: WorkbookModel) throws -> [String] {
    let content = try self.content(model)
    return zip(content.columns, content.values).map { column, values in
      column.name + ": " + values.map(\.text).joined(separator: " ")
    }
  }

  // MARK: - Columns of the source

  private static let file = "item,amount,note\nPen,3,a\nBook,20,b\n"

  @Test func choosesColumnsOfFiles() async throws {
    let model = try await self.makeModel(["A1": "=self.Sales.amount[1]"], file: Self.file,
                                         TableDefinition(name: "Sales",
                                                         source: .csv(asset: "sales.csv")))
    let (id, sheet) = (self.table(model).id, model.workbook.sheets[0].id)
    #expect(try self.text("A1", model) == "20")
    // A new name does not concern the file
    try await self.step(model) {
      try model.renameColumn("amount", to: "units", ofTable: id, sheet: sheet)
    }
    #expect(self.table(model).columns[1] == TableColumn("units", .automatic, sourceName: "amount"))
    #expect(try self.input("A1", model) == "=self.Sales.units[1]")
    #expect(try self.text("A1", model) == "20")
    try await self.step(model) {
      try model.changeColumns(ofTable: id, sheet: sheet) { columns in
        columns.remove(at: 0)
        columns.reverse()
      }
    }
    #expect(try self.columns(model) == ["note: a b", "units: 3 20"])
    try await self.step(model) {
      try model.changeColumns(ofTable: id, sheet: sheet) { columns in
        columns.append(TableColumn("item", .automatic, sourceName: "item"))
      }
    }
    #expect(try self.columns(model) == ["note: a b", "units: 3 20", "item: Pen Book"])
    #expect(self.table(model).columns.map(\.sourceName) == [nil, "amount", nil])
    // Back to the name in the file
    try await self.step(model) {
      try model.renameColumn("units", to: "amount", ofTable: id, sheet: sheet)
    }
    #expect(self.table(model).columns[1].sourceName == nil)
    await self.undo(model)
    await self.undo(model)
    await self.undo(model)
    await self.undo(model)
    #expect(self.table(model).columns.isEmpty)
    #expect(try self.columns(model) == ["item: Pen Book", "amount: 3 20", "note: a b"])
  }

  @Test func choosesColumnsWithoutNames() async throws {
    let source = TableSource.csv(asset: "sales.csv", hasHeader: false)
    let model = try await self.makeModel(file: "Pen,3\nBook,20\n",
                                         TableDefinition(name: "Sales", source: source))
    let (id, sheet) = (self.table(model).id, model.workbook.sheets[0].id)
    try await self.step(model) {
      try model.renameColumn("column2", to: "amount", ofTable: id, sheet: sheet)
    }
    #expect(self.table(model).columns.map(\.sourceName) == [nil, nil])
    try await self.step(model) {
      try model.changeColumns(ofTable: id, sheet: sheet) { $0.remove(at: 0) }
    }
    #expect(self.table(model).columns == [TableColumn("amount", .automatic, sourceName: "column2")])
    #expect(try self.columns(model) == ["amount: 3 20"])
  }

  @Test func missingColumnsCanBeReplaced() async throws {
    let model = try await self.makeModel(file: Self.file, TableDefinition(
      name: "Sales", columns: [TableColumn("item", .string),
                               TableColumn("price", .double, sourceName: "cost")],
      source: .csv(asset: "sales.csv")))
    let (id, sheet) = (self.table(model).id, model.workbook.sheets[0].id)
    let state = model.tableState(id)
    #expect(state.error == "The source has no column “cost”." && state.content == nil)
    #expect(state.sourceColumns?.names == ["item", "amount", "note"])
    try await self.step(model) {
      try model.changeColumns(ofTable: id, sheet: sheet) { $0[1].sourceName = "amount" }
    }
    #expect(try self.columns(model) == ["item: Pen Book", "price: 3 20"])
  }

  @Test func columnsOfTheSourceAreUsedOnce() async throws {
    let model = try await self.makeModel(file: Self.file, TableDefinition(
      name: "Sales", source: .csv(asset: "sales.csv")))
    let (id, sheet) = (self.table(model).id, model.workbook.sheets[0].id)
    #expect(throws: WorkbookModel.ModelError.self) {
      try model.changeColumns(ofTable: id, sheet: sheet) { $0[1].sourceName = "item" }
    }
    #expect(throws: WorkbookModel.ModelError.self) {
      try model.changeColumns(ofTable: id, sheet: sheet) {
        $0.append(TableColumn("again", .automatic, sourceName: "note"))
      }
    }
    #expect(self.table(model).columns.isEmpty)
    // Two columns can change places
    try await self.step(model) {
      try model.changeColumns(ofTable: id, sheet: sheet) {
        $0[0].sourceName = "note"
        $0[2].sourceName = "item"
      }
    }
    #expect(try self.columns(model) == ["item: a b", "amount: 3 20", "note: Pen Book"])
    // A name of another column of the source does not change where the values come from
    try await self.step(model) {
      try model.changeColumns(ofTable: id, sheet: sheet) { $0.remove(at: 1) }
      try model.renameColumn("item", to: "amount", ofTable: id, sheet: sheet)
    }
    #expect(try self.columns(model) == ["amount: a b", "note: Pen Book"])
    #expect(throws: WorkbookModel.ModelError.self) {
      try model.addTable(TableDefinition(name: "Other", columns: [
        TableColumn("item", .automatic), TableColumn("x", .automatic, sourceName: "item")
      ], source: .csv(asset: "sales.csv")), toSheet: sheet)
    }
  }

  @Test func repeatedColumnsOfOlderDocumentsCanBeRepaired() async throws {
    let model = try await self.makeModel(file: Self.file, TableDefinition(
      name: "Sales", columns: [
        TableColumn("item", .automatic), TableColumn("x", .automatic, sourceName: "item"),
        TableColumn("y", .automatic, sourceName: "item")
      ], source: .csv(asset: "sales.csv")))
    let (id, sheet) = (self.table(model).id, model.workbook.sheets[0].id)
    #expect(try self.columns(model) == ["item: Pen Book", "x: Pen Book", "y: Pen Book"])
    try await self.step(model) {
      try model.setType(.string, ofColumn: "item", table: id, sheet: sheet)
      try model.changeColumns(ofTable: id, sheet: sheet) { $0[1].sourceName = "amount" }
    }
    #expect(throws: WorkbookModel.ModelError.self) {
      try model.changeColumns(ofTable: id, sheet: sheet) { $0[2].sourceName = "amount" }
    }
    try await self.step(model) {
      try model.changeColumns(ofTable: id, sheet: sheet) { $0[2].sourceName = "note" }
    }
    #expect(try self.columns(model) == ["item: Pen Book", "x: 3 20", "y: a b"])
  }

  // MARK: - Changes of the source

  private func setSource(_ source: TableSource, _ draft: TableDraft, _ model: WorkbookModel) {
    draft.table.source = source
    draft.commit(to: model, sheet: model.workbook.sheets[0].id)
  }

  @Test func asksBeforeColumnsAreDiscarded() async throws {
    var table = TableDefinition(name: "Sales", columns: [
      TableColumn("units", .double, sourceName: "amount"), TableColumn("item", .automatic)
    ], invariant: TableInvariant(columns: ["units"], predicate: "x => x > 0"),
       tableInvariant: WholeTableInvariant(predicate: "t => unique-column-values(t, \"item\")"),
       source: .csv(asset: "sales.csv"))
    table.columnWidths = ["units": 200]
    let model = try await self.makeModel(file: Self.file, table)
    let sheet = model.workbook.sheets[0].id
    let draft = TableDraft(table)
    self.setSource(.csv(asset: "sales.csv", delimiter: ";"), draft, model)
    let question = try #require(draft.question)
    #expect(question.title == "Change the delimiter?")
    #expect(question.missing == ["units", "item"])
    #expect(question.disablesRowInvariant && question.disablesTableInvariant)
    #expect(self.table(model) == table)
    // Until the user has answered, nothing else gets into the document
    draft.commit(to: model, sheet: sheet)
    #expect(self.table(model) == table)
    draft.answer(false, model, sheet: sheet)
    #expect(draft.question == nil && draft.table == table && self.table(model) == table)
    // The same with a delimiter that the user has typed
    draft.otherDelimiter = "#"
    draft.commit(to: model, sheet: sheet)
    #expect(draft.question != nil)
    draft.answer(false, model, sheet: sheet)
    #expect(draft.otherDelimiter == nil && draft.table == table)

    self.setSource(.csv(asset: "sales.csv", delimiter: ";"), draft, model)
    try await self.step(model) { draft.answer(true, model, sheet: sheet) }
    #expect(draft.question == nil && draft.error == nil)
    #expect(self.table(model).columns.isEmpty && self.table(model).columnWidths.isEmpty)
    #expect(self.table(model).invariant?.isOn == false)
    #expect(self.table(model).invariant?.predicate == "x => x > 0")
    #expect(self.table(model).tableInvariant?.isOn == false)
    #expect(model.tableState(table.id).error == nil)
    #expect(try self.content(model).columns.map(\.name) == ["item,amount,note"])
    await self.undo(model)
    #expect(self.table(model) == table)
    #expect(try self.columns(model) == ["units: 3 20", "item: Pen Book"])
  }

  @Test func doesNotAskIfNothingIsLost() async throws {
    // All columns exist with the right delimiter
    let model = try await self.makeModel(file: Self.file, TableDefinition(
      name: "Sales", columns: [TableColumn("item", .string)],
      source: .csv(asset: "sales.csv", delimiter: ";")))
    let sheet = model.workbook.sheets[0].id
    #expect(model.tableState(self.table(model).id).error != nil)
    let draft = TableDraft(self.table(model))
    try await self.step(model) {
      self.setSource(.csv(asset: "sales.csv"), draft, model)
    }
    #expect(draft.question == nil)
    #expect(try self.columns(model) == ["item: Pen Book"])
    // A table without columns of its own always has those of the source
    try await self.step(model) {
      var table = self.table(model)
      table.columns = []
      try model.setTable(table, ofSheet: sheet)
    }
    let other = TableDraft(self.table(model))
    try await self.step(model) {
      self.setSource(.csv(asset: "sales.csv", delimiter: ";"), other, model)
    }
    #expect(other.question == nil)
    #expect(try self.content(model).columns.count == 1)
  }

  @Test func columnsStayWithoutNamesInTheFile() async throws {
    let table = TableDefinition(name: "Sales", columns: [
      TableColumn("note", .automatic), TableColumn("units", .string, sourceName: "amount")
    ], source: .csv(asset: "sales.csv"))
    let model = try await self.makeModel(file: Self.file, table)
    let draft = TableDraft(table)
    try await self.step(model) {
      self.setSource(.csv(asset: "sales.csv", hasHeader: false), draft, model)
    }
    #expect(draft.question == nil && draft.table == self.table(model))
    #expect(try self.columns(model) == ["note: note a b", "units: amount 3 20"])
    try await self.step(model) {
      self.setSource(.csv(asset: "sales.csv"), draft, model)
    }
    #expect(draft.question == nil && self.table(model) == table)
    #expect(try self.columns(model) == ["note: a b", "units: 3 20"])
  }

  @Test func asksForOtherTablesOfDatabases() async throws {
    let model = try await self.makeModel([:], TableDefinition(
      name: "Sales", columns: [TableColumn("a", .automatic)],
      source: .sqliteTable(asset: "d.sqlite", table: "one")))
    model.undoManager = nil
    try model.addAssets([ImportedFile(path: "d.sqlite", data: try TableReaderTests.database("""
      CREATE TABLE one (a INTEGER, b TEXT); INSERT INTO one VALUES (1, 'x');
      CREATE TABLE two (c INTEGER); INSERT INTO two VALUES (2);
      """))])
    await model.waitUntilIdle()
    #expect(try self.columns(model) == ["a: 1"])
    let draft = TableDraft(self.table(model))
    self.setSource(.sqliteQuery(asset: "d.sqlite", query: "SELECT b, a FROM one"), draft, model)
    #expect(draft.question == nil)
    self.setSource(.sqliteQuery(asset: "d.sqlite", query: "SELECT c FROM two"), draft, model)
    #expect(draft.question?.title == "Change the source?")
    draft.answer(false, model, sheet: model.workbook.sheets[0].id)
    self.setSource(.sqliteTable(asset: "d.sqlite", table: "two"), draft, model)
    #expect(draft.question?.missing == ["a"])
    draft.answer(true, model, sheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
    #expect(try self.columns(model) == ["c: 2"])
  }

  @Test func columnsOfTheSourceReplaceMissingOnes() async throws {
    let model = try await self.makeModel(file: Self.file, TableDefinition(
      name: "Sales", columns: [TableColumn("item", .string), TableColumn("price", .double)],
      invariant: TableInvariant(columns: ["item"], predicate: "x => true"),
      source: .csv(asset: "sales.csv")))
    let (id, sheet) = (self.table(model).id, model.workbook.sheets[0].id)
    #expect(model.tableState(id).error != nil)
    try await self.step(model) { try model.useSourceColumns(ofTable: id, sheet: sheet) }
    #expect(try self.columns(model) == ["item: Pen Book", "amount: 3 20", "note: a b"])
    #expect(self.table(model).invariant?.isOn == true)
    await self.undo(model)
    #expect(self.table(model).columns.count == 2)
  }

  // MARK: - Widths

  @Test func widthsFollowColumns() async throws {
    let model = try await self.makeModel(
      ["A1": "item", "B1": "amount", "A2": "Pen", "B2": "3"],
      TableDefinition(name: "Sales", source: .region(try #require(CellArea("A1:B2")))))
    let (id, sheet) = (self.table(model).id, model.workbook.sheets[0].id)
    let content = try self.content(model)
    try await self.step(model) {
      try model.setColumnWidths(["amount": 150, "item": 50], ofTable: id, sheet: sheet)
    }
    #expect(self.table(model).columnWidths == ["amount": 150, "item": 50])
    #expect(self.table(model).columns.isEmpty && model.tableState(id).content == content)
    try await self.step(model) {
      try model.renameColumn("amount", to: "units", ofTable: id, sheet: sheet)
    }
    #expect(self.table(model).columnWidths == ["units": 150, "item": 50])
    try await self.step(model) { try model.setHasNames(false, ofTable: id, sheet: sheet) }
    #expect(self.table(model).columnWidths == ["column1": 50, "column2": 150])
    try await self.step(model) { try model.setHasNames(true, ofTable: id, sheet: sheet) }
    #expect(self.table(model).columnWidths == ["units": 150, "item": 50])
    try await self.step(model) {
      try model.setArea(try #require(CellArea("A1:A2")), ofTable: id, sheet: sheet)
    }
    #expect(self.table(model).columnWidths == ["item": 50])
    for _ in 0..<5 {
      await self.undo(model)
    }
    #expect(self.table(model).columnWidths.isEmpty)
  }

  // MARK: - Editing cells

  private nonisolated static let cells = [
    "A1": "item", "B1": "amount", "C1": "double", "D1": "beside",
    "A2": "Pen", "B2": "3", "C2": "=B2 * 2", "D2": "x2",
    "A3": "Book", "B3": "20", "C3": "=B3 * 2", "D3": "x3",
    "A4": "Ink", "B4": "7", "C4": "=B4 * 2", "D4": "x4",
    "A5": "Cup", "B5": "1", "C5": "=B5 * 2", "D5": "x5",
    "A7": "total", "B7": "=sum(B2:B5)", "F1": "=B4", "F2": "=B3", "F3": "=sum(B2:B9)",
    "F4": "=self.Sales.amount[1]", "F5": "=A1:D5"
  ]

  private func makeRegion(_ cells: [String: String] = cells,
                          _ area: String = "A1:C5",
                          columns: [TableColumn] = [],
                          hasNames: Bool = true) async throws -> WorkbookModel {
    return try await self.makeModel(cells, TableDefinition(
      name: "Sales", columns: columns,
      source: .region(try #require(CellArea(area)), hasNames: hasNames)))
  }

  private func editor(_ model: WorkbookModel) -> any TableRowEditor {
    return model.rowEditor(of: self.table(model), ofSheet: model.workbook.sheets[0].id)
  }

  private func set(_ model: WorkbookModel, _ inputs: [(Int, Int, String)]) async throws {
    try await self.step(model) {
      try self.editor(model).set(Dictionary(uniqueKeysWithValues: inputs.map {
        (TablePosition(row: $0.0, column: $0.1), .typed($0.2))
      }))
    }
  }

  private func delete(_ model: WorkbookModel, _ rows: Set<Int>) async throws {
    self.undoManager.beginUndoGrouping()
    defer {
      self.undoManager.endUndoGrouping()
    }
    try await self.editor(model).delete(rows)
    await model.waitUntilIdle()
  }

  @Test func editsValues() async throws {
    let model = try await self.makeRegion()
    let editor = self.editor(model)
    #expect(editor.obstacle == nil && editor.input(at: TablePosition(row: 1, column: 1)) == "20")
    #expect(editor.obstacle(at: TablePosition(row: 0, column: 2))?.contains("C2") ?? false)
    // The user sees the edit at once
    self.undoManager.beginUndoGrouping()
    try editor.set([TablePosition(row: 1, column: 1): .typed("30")])
    self.undoManager.endUndoGrouping()
    #expect(try self.content(model).values[1][1] == .integer(30))
    await model.waitUntilIdle()
    #expect(try self.text("C3", model) == "60")
    #expect(try self.columns(model)[2] == "double: 6 60 14 2")
    try await self.set(model, [(1, 1, "many"), (0, 0, "")])
    #expect(try self.content(model).original(row: 1, column: 1) == .string("many"))
    #expect(try self.content(model).invalidRows.contains(1))
    #expect(try self.input("A2", model) == nil)
    await self.undo(model)
    #expect(try self.input("B3", model) == "30" && self.input("A2", model) == "Pen")
    // All or nothing
    await #expect(throws: TableEditingError.self) {
      try await self.set(model, [(0, 0, "a"), (0, 2, "5")])
    }
    await #expect(throws: TableEditingError("Formulas can only be typed into the sheet.")) {
      try await self.set(model, [(0, 1, "=1")])
    }
    #expect(try self.input("A2", model) == "Pen")
  }

  @Test func onlyChosenTypesKeepText() async throws {
    let model = try await self.makeRegion(["A1": "a", "B1": "b", "A2": "x", "B2": "y"], "A1:B2",
                                          columns: [TableColumn("a", .string),
                                                    TableColumn("b", .automatic)])
    try await self.set(model, [(0, 0, "42"), (0, 1, "42")])
    #expect(try self.content(model).columns.map(\.type) == [.string, .integer])
    #expect(try self.input("A2", model) == "'42" && self.input("B2", model) == "42")
    #expect(self.editor(model).input(at: TablePosition(row: 0, column: 0)) == "42")
    try await self.step(model) {
      try self.editor(model).set([TablePosition(row: 0, column: 0): .value(CellValue(7))])
    }
    #expect(try self.input("A2", model) == "'7")
    try await self.set(model, [(0, 0, "=x")])
    #expect(try self.content(model).values[0] == [.string("=x")])
  }

  @Test func addsRows() async throws {
    var cells = Self.cells
    cells["A7"] = nil
    cells["B7"] = nil
    let model = try await self.makeRegion(cells)
    try await self.set(model, [(4, 0, "Mug"), (4, 1, "5")])
    #expect(self.table(model).source.area?.description == "A1:C6")
    #expect(try self.columns(model)[0] == "item: Pen Book Ink Cup Mug")
    // Rows without values are left out
    try await self.set(model, [(5, 0, "a"), (6, 0, ""), (7, 1, "9")])
    #expect(self.table(model).source.area?.description == "A1:C8")
    #expect(try self.input("B8", model) == "9")
    await self.undo(model)
    await self.undo(model)
    #expect(self.table(model).source.area?.description == "A1:C5")
    #expect(try self.input("A6", model) == nil)
  }

  @Test func newRowsNeedRoom() async throws {
    let model = try await self.makeRegion()
    #expect(self.editor(model).additionObstacle == nil)
    try await self.set(model, [(4, 0, "Mug")])
    #expect(self.editor(model).additionObstacle?.contains("A7") ?? false)
    await #expect(throws: TableEditingError.self) { try await self.set(model, [(5, 0, "x")]) }
    #expect(try self.input("A7", model) == "total")
  }

  @Test func deletesRowsOfTheTableOnly() async throws {
    let model = try await self.makeRegion()
    let old = model.workbook
    try await self.delete(model, [1])
    #expect(self.table(model).source.area?.description == "A1:C4")
    #expect(try self.columns(model) == ["item: Pen Ink Cup", "amount: 3 7 1", "double: 6 14 2"])
    // The cells beside and below the table stay
    #expect(try ["D2", "D3", "D4", "D5", "A7"].map { try self.input($0, model) } ==
              ["x2", "x3", "x4", "x5", "total"])
    #expect(try self.input("A5", model) == nil)
    #expect(try ["C3", "B7", "F1", "F2", "F3", "F4"].map { try self.input($0, model) } ==
              ["=B3 * 2", "=sum(B2:B4)", "=B3", "=#REF", "=sum(B2:B9)", "=self.Sales.amount[1]"])
    #expect(try self.text("B7", model) == "11" && self.text("F4", model) == "7")
    await self.undo(model)
    #expect(model.workbook == old)
    try await self.delete(model, [0, 2, 3])
    #expect(try self.columns(model)[0] == "item: Book")
    #expect(try self.text("B7", model) == "20")
  }

  @Test func deletesAllRows() async throws {
    let model = try await self.makeRegion()
    try await self.delete(model, [0, 1, 2, 3])
    #expect(self.table(model).source.area?.description == "A1:C1")
    #expect(try self.content(model).rowCount == 0)
    #expect(self.editor(model).additionObstacle == nil)
    try await self.set(model, [(0, 0, "New")])
    #expect(self.table(model).source.area?.description == "A1:C2")
    #expect(try self.columns(model)[0] == "item: New")
  }

  @Test func refusesToDeleteWhatCannotFollow() async throws {
    var cells = Self.cells
    cells["F5"] = "=A2:D3"
    var model = try await self.makeRegion(cells)
    let old = model.workbook
    await #expect(throws: TableRowRemoval.RemovalError.formula("F5", "A2:D3")) {
      try await self.delete(model, [0])
    }
    #expect(model.workbook == old)
    // The last row is not in the range
    try await self.delete(model, [3])
    #expect(try self.input("F5", model) == "=A2:D3")
    model = try await self.makeRegion()
    self.undoManager.beginUndoGrouping()
    try await model.mergeCells(in: StyleArea(try #require(CellArea("A4:B4"))),
                               ofSheet: model.workbook.sheets[0].id)
    self.undoManager.endUndoGrouping()
    await model.waitUntilIdle()
    await #expect(throws: TableRowRemoval.RemovalError.self) { try await self.delete(model, [0]) }
  }

  @Test func quickEditsFollowEachOther() async throws {
    let model = try await self.makeRegion()
    // Without waiting until the table is loaded again
    self.undoManager.beginUndoGrouping()
    try await self.editor(model).delete([1])
    try await self.editor(model).delete([1])
    try self.editor(model).set([TablePosition(row: 1, column: 1): .typed("5")])
    self.undoManager.endUndoGrouping()
    await model.waitUntilIdle()
    #expect(try self.columns(model) == ["item: Pen Cup", "amount: 3 5", "double: 6 10"])
  }

  @Test func changeHandlersSeeEdits() async throws {
    let model = try await self.makeModel(Self.cells, initializer: """
      (add-change-handler! #f "B1:B9" (lambda (sheet cells) (cell-set! sheet "H1" "changed")))
      """, TableDefinition(name: "Sales", source: .region(try #require(CellArea("A1:C5")),
                                                           hasNames: true)))
    try await self.set(model, [(1, 1, "30")])
    #expect(try self.input("H1", model) == "changed")
    await self.undo(model)
    #expect(try self.input("H1", model) == nil)
    try await self.delete(model, [1])
    #expect(try self.input("H1", model) == "changed")
  }

  @Test func otherSourcesTellWhyTheyCannotBeEdited() async throws {
    let model = try await self.makeModel([:], TableDefinition(
      name: "Sales", source: .program("make-eq-hashtable()", syntax: .cs)))
    let editor = self.editor(model)
    #expect(editor.obstacle != nil)
    #expect(throws: TableEditingError.self) { try editor.set([:]) }
  }

  // MARK: - Grid

  private func grid(_ model: WorkbookModel) -> TableGridState {
    return TableGridState(model: model, table: self.table(model).id,
                          sheet: model.workbook.sheets[0].id, isEditable: true)
  }

  private func select(_ grid: TableGridState, _ column: Int, _ row: Int) {
    grid.select(GridSelection(CellPosition(column: column, row: row)))
  }

  @Test func typesInTheGrid() async throws {
    let model = try await self.makeRegion()
    let grid = self.grid(model)
    #expect(grid.recordCount == 4 && grid.hasNewRow && grid.lineCount == 5)
    self.select(grid, 1, 0)
    grid.edit("9")
    try await self.step(model) { grid.commitAndMove(1, 0, wraps: true) }
    #expect(try self.input("B2", model) == "9")
    #expect(grid.text == nil && grid.selection.active == CellPosition(column: 2, row: 0))
    // A cell with a formula cannot be opened
    grid.edit()
    #expect(grid.text == nil && grid.message == nil && grid.triesToEdit)
    #expect(grid.valueObstacle?.contains("C2") ?? false)
    grid.moveByTab(forward: true)
    #expect(grid.selection.active == CellPosition(column: 0, row: 1) && !grid.triesToEdit)
    // What is not possible stays in the field
    grid.edit("=1")
    #expect(!grid.commit() && grid.text == "=1" && grid.message != nil)
    grid.cancel()
    #expect(grid.text == nil && grid.message == nil)
    // Without a change, there is no undo step
    let old = model.workbook
    grid.edit()
    #expect(grid.text == "Book" && grid.commit() && model.workbook == old)
  }

  @Test func addsAndDeletesRowsInTheGrid() async throws {
    let model = try await self.makeRegion(["A1": "a", "B1": "b", "A2": "x", "B2": "1"], "A1:B2")
    let grid = self.grid(model)
    grid.addRow()
    #expect(grid.text == "" && grid.selection.active == CellPosition(column: 0, row: 1))
    grid.type("y")
    try await self.step(model) { grid.commitAndMove(1, 0, wraps: true) }
    #expect(grid.recordCount == 2 && grid.selection.active == CellPosition(column: 1, row: 1))
    grid.select(GridSelection(CellPosition(column: 0, row: 0), .rows))
    self.undoManager.beginUndoGrouping()
    await grid.deleteRows()
    self.undoManager.endUndoGrouping()
    await model.waitUntilIdle()
    #expect(grid.message == nil && grid.recordCount == 1)
    #expect(try self.columns(model)[0] == "a: y")
  }

  @Test func pastesIntoTheGrid() async throws {
    let model = try await self.makeRegion(["A1": "a", "B1": "b", "A2": "x", "B2": "1"], "A1:B2")
    let grid = self.grid(model)
    self.select(grid, 0, 0)
    try await self.step(model) {
      grid.paste([[.typed("p"), .typed("2")], [.typed("q"), .typed("3")]])
    }
    #expect(grid.message == nil)
    #expect(try self.columns(model) == ["a: p q", "b: 2 3"])
    #expect(self.table(model).source.area?.description == "A1:B3")
    // Nothing is cut off
    let old = model.workbook
    self.select(grid, 1, 0)
    grid.paste([[.typed("p"), .typed("2")]])
    #expect(grid.message != nil && model.workbook == old)
    // A single value fills the selection
    grid.select(GridSelection(CellPosition(column: 1, row: 0))
      .extended(to: CellPosition(column: 1, row: 1)))
    try await self.step(model) { grid.paste([[.typed("7")]]) }
    #expect(try self.columns(model)[1] == "b: 7 7")
    // Copied values keep their types
    grid.select(GridSelection(CellPosition(column: 0, row: 1), .rows))
    let clip = try #require(grid.clip())
    #expect(TableGridState.inputs(of: clip) == [[.value(CellValue("q")), .value(CellValue(7))]])
    try await self.step(model) { grid.clear() }
    #expect(try self.input("A3", model) == nil && self.input("B3", model) == nil)
  }

  @Test func copiesIntoASheet() async throws {
    let model = try await self.makeModel(
      file: "name,number,half,date,flag\na,1,0.5,2026-01-02,true\nb,2,1.5,2026-01-03,false\n",
      TableDefinition(name: "Sales", source: .csv(asset: "sales.csv")))
    let grid = self.grid(model)
    let start = CellPosition(column: 0, row: 0)
    let area = GridSelection(CellPosition(column: 1, row: 0))
      .extended(to: CellPosition(column: 4, row: 1))
    let sheet = model.workbook.sheets[0].id
    for (selection, columns, rows) in [(area, 1...4, 0...1),
                                       (GridSelection(CellPosition(column: 0, row: 1), .rows),
                                        0...4, 1...1),
                                       (GridSelection(CellPosition(column: 2, row: 0), .columns),
                                        2...2, 0...1),
                                       (GridSelection(start, .sheet), 0...4, 0...1)] {
      grid.select(selection)
      #expect(grid.commands?.allows(.copy) == true)
      // As another window gets them
      let clip = try CellClip(encoded: try #require(grid.clip()).encoded())
      self.undoManager.beginUndoGrouping()
      _ = try await model.paste(clip, .all, into: StyleArea(columns: 0...0, rows: 0...0),
                                ofSheet: sheet)
      await model.waitUntilIdle()
      let content = try #require(model.tableState(self.table(model).id).content)
      if columns == 1...4 {
        // Numbers, dates and booleans do not become text
        for (name, input) in [("A1", "1"), ("B1", "0.5"), ("C1", "2026-01-02"), ("D1", "TRUE")] {
          let content = model.workbook.sheets[0].cells[try self.position(name)]?.content
          guard case .value(let value, _) = content,
                case .value(let typed, _) = try CellContent(input: input) else {
            Issue.record("\(name) has no value")
            continue
          }
          #expect(value == typed)
        }
      }
      for column in columns {
        for row in rows {
          let pos = CellPosition(column: column - columns.lowerBound, row: row - rows.lowerBound)
          let value = content.original(row: row, column: column)
          #expect(model.workbook.sheets[0].cells[pos]?.content == value.cellContent)
        }
      }
      self.undoManager.endUndoGrouping()
      await self.undo(model)
    }
  }

  private func check(_ grid: TableGridState,
                     copies: Bool,
                     changes: Bool,
                     pastes: Bool,
                     location: SourceLocation = #_sourceLocation) throws {
    let commands = try #require(grid.commands, sourceLocation: location)
    #expect(commands.allows(.copy) == copies, sourceLocation: location)
    #expect(commands.allows(.cut) == changes, sourceLocation: location)
    #expect(commands.allows(.clear) == changes, sourceLocation: location)
    #expect(commands.allows(.paste(.all)) == pastes, sourceLocation: location)
    #expect(commands.allows(.selectAll), sourceLocation: location)
  }

  @Test func menusKnowWhatIsPossible() async throws {
    let file = try await self.makeModel(
      file: "a,b\n1,2\n", TableDefinition(name: "Sales", source: .csv(asset: "sales.csv")))
    try self.check(self.grid(file), copies: true, changes: true, pastes: true)
    try await self.step(file) {
      try file.setAsset("sales.csv", isLocked: true)
    }
    try self.check(self.grid(file), copies: true, changes: false, pastes: false)
    let model = try await self.makeRegion(
      ["A1": "a", "B1": "b", "A2": "x", "B2": "=1 + 1"], "A1:B2")
    let grid = self.grid(model)
    self.select(grid, 0, 0)
    try self.check(grid, copies: true, changes: true, pastes: true)
    // A formula can only be changed in the sheet
    self.select(grid, 1, 0)
    try self.check(grid, copies: true, changes: false, pastes: false)
    // The line for a new row has nothing to copy
    self.select(grid, 0, 1)
    try self.check(grid, copies: false, changes: false, pastes: true)
    // While the user is typing, the commands belong to the text field
    grid.edit("y")
    #expect(grid.commands == nil)
    grid.cancel()
    grid.isEditable = false
    self.select(grid, 0, 0)
    try self.check(grid, copies: true, changes: false, pastes: false)
    // The same for a sheet of a workbook that cannot be edited
    let sheet = CellCommands(isEditable: false) { _ in }
    #expect(sheet.allows(.copy) && sheet.allows(.selectAll))
    #expect(!sheet.allows(.cut) && !sheet.allows(.clear) && !sheet.allows(.paste(.all)))
  }

  @Test func showsInvalidRowsOnly() async throws {
    let model = try await self.makeRegion(
      ["A1": "a", "A2": "1", "A3": "x", "A4": "3", "A5": "y"], "A1:A5",
      columns: [TableColumn("a", .integer)])
    let grid = self.grid(model)
    grid.show(.invalid)
    grid.select(GridSelection(CellPosition(column: 0, row: 0), .rows)
      .extended(to: CellPosition(column: 0, row: 1)))
    #expect(grid.rowDeletion.count == 2 && grid.rowDeletion.isEnabled)
    grid.select(GridSelection(CellPosition(column: 0, row: 0)))
    #expect(grid.rowDeletion.count == 1)
    #expect(grid.recordCount == 2 && grid.row(at: 1) == 3 && !grid.hasNewRow)
    grid.edit("2")
    try await self.step(model) { _ = grid.commit() }
    #expect(try self.input("A3", model) == "2")
    // The row stays until the filter changes
    #expect(grid.recordCount == 2)
    self.undoManager.beginUndoGrouping()
    await grid.deleteRows()
    self.undoManager.endUndoGrouping()
    await model.waitUntilIdle()
    #expect(grid.recordCount == 1 && grid.row(at: 0) == 2)
    #expect(try self.content(model).original(row: 2, column: 0) == .string("y"))
  }

  @Test func togglesBooleans() async throws {
    let model = try await self.makeRegion(["A1": "a", "A2": "true", "B1": "b", "B2": "1", "B3": "2"],
                                          "A1:B3", columns: [TableColumn("a", .boolean),
                                                             TableColumn("b", .integer)])
    let grid = self.grid(model)
    try await self.step(model) { #expect(grid.toggleByKey()) }
    #expect(try self.input("A2", model) == "false")
    self.select(grid, 0, 1)
    try await self.step(model) { #expect(grid.toggleByKey()) }
    #expect(try self.input("A3", model) == "true")
    self.select(grid, 1, 1)
    #expect(!grid.toggleByKey())
  }
}
