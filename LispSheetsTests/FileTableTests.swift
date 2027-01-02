//
//  FileTableTests.swift
//  LispSheetsTests
//

import Foundation
import LispKitCS
import Testing
@testable import LispSheets

/// Tests of editing tables whose rows are in files. Most of them save each edit at once;
/// `TableChangesTests` has those for unsaved changes.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct FileTableTests {

  private let undoManager = UndoManager()

  nonisolated private static let file = "item,amount,note\r\nPen,3,\"a\"\r\nBook,2.50,b\r\n"

  /// Creates a model with a sheet for each table. All read `file`.
  private func makeModel(file: String = file,
                         name: String = "a.csv",
                         formula: String? = nil,
                         initializer: String = "",
                         onRequest: Bool = false,
                         _ tables: [TableDefinition]) async throws -> WorkbookModel {
    var workbook = Workbook()
    workbook.sheets = tables.enumerated().map { index, table in
      var sheet = WorkbookSheet(name: index == 0 ? "Data" : "Data\(index + 1)")
      sheet.tables = [table]
      return sheet
    }
    if let formula {
      workbook.sheets[0].setContent(try CellContent(input: formula), at: self.a1)
    }
    workbook.sheets[0].initializer.syntax = .lispkit
    workbook.sheets[0].initializer.source = initializer
    workbook.settings.tableRefresh = onRequest ? .manual : .automatic
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    try model.addAssets([ImportedFile(path: name, data: Data(file.utf8))])
    try model.setAsset(name, isLocked: false)
    model.trust()
    model.undoManager = self.undoManager
    self.undoManager.groupsByEvent = false
    try await model.refreshTables()
    await model.waitUntilIdle()
    return model
  }

  private let a1 = CellPosition(column: 0, row: 0)

  private func csv(_ name: String = "Sales",
                   _ columns: [TableColumn] = [],
                   delimiter: String = ",",
                   hasHeader: Bool = true) -> TableDefinition {
    return TableDefinition(name: name, columns: columns,
                           source: .csv(asset: "a.csv", delimiter: delimiter, hasHeader: hasHeader))
  }

  private func json(_ columns: [TableColumn] = []) -> TableDefinition {
    return TableDefinition(name: "Sales", columns: columns, source: .json(asset: "a.json"))
  }

  private func step(_ model: WorkbookModel, _ change: () async throws -> Void) async throws {
    self.undoManager.beginUndoGrouping()
    defer {
      self.undoManager.endUndoGrouping()
    }
    try await change()
  }

  private func undo(_ model: WorkbookModel) async {
    self.undoManager.undo()
    await model.waitUntilIdle()
  }

  private func redo(_ model: WorkbookModel) async {
    self.undoManager.redo()
    await model.waitUntilIdle()
  }

  private func table(_ model: WorkbookModel, _ sheet: Int = 0) -> TableDefinition {
    return model.workbook.sheets[sheet].tables[0]
  }

  private func editor(_ model: WorkbookModel, _ sheet: Int = 0) -> any TableRowEditor {
    return model.rowEditor(of: self.table(model, sheet), ofSheet: model.workbook.sheets[sheet].id)
  }

  private func set(_ model: WorkbookModel,
                   sheet: Int = 0,
                   _ inputs: [(Int, Int, TableInput)]) async throws {
    try await self.step(model) {
      try self.editor(model, sheet).set(Dictionary(uniqueKeysWithValues: inputs.map {
        (TablePosition(row: $0.0, column: $0.1), $0.2)
      }))
      try model.saveTable(self.table(model, sheet).id)
    }
  }

  private func delete(_ model: WorkbookModel, _ rows: Set<Int>) async throws {
    try await self.step(model) {
      try await self.editor(model).delete(rows)
      try model.saveTable(self.table(model).id)
    }
  }

  private func text(_ model: WorkbookModel) throws -> String {
    return String(decoding: try model.assets.data(ofAsset: self.table(model).source.asset ?? ""),
                  as: UTF8.self)
  }

  /// The names of the columns with their values, or the error
  private func columns(_ model: WorkbookModel, _ sheet: Int = 0) throws -> [String] {
    let state = model.tableState(self.table(model, sheet).id)
    if let error = state.error {
      return ["error: " + error]
    }
    let content = try #require(state.content)
    return zip(content.columns, content.values).map { column, values in
      column.name + ": " + values.map(\.text).joined(separator: " ")
    }
  }

  // MARK: - CSV

  @Test func editsOnlyChangeTheirBytes() async throws {
    let model = try await self.makeModel(formula: "=self.Sales.amount[0]", [self.csv()])
    let original = model.workbook
    try await self.set(model, [(0, 1, .typed("4.0")), (1, 2, .typed("x, y"))])
    // The new values are visible before the table is loaded again
    #expect(try self.columns(model) == ["item: Pen Book", "amount: 4 2.5", "note: a x, y"])
    await model.waitUntilIdle()
    let edited = "item,amount,note\r\nPen,4.0,\"a\"\r\nBook,2.50,\"x, y\"\r\n"
    #expect(try self.text(model) == edited)
    #expect(model.state(of: self.a1, sheet: model.workbook.sheets[0].id)?.text == "4.0")
    // A row, in the order of the file
    try await self.set(model, [(5, 2, .typed("z")), (5, 0, .typed("Cup")), (6, 0, .typed(""))])
    await model.waitUntilIdle()
    #expect(try self.text(model) == edited + "Cup,,z\r\n")
    try await self.delete(model, [0, 2])
    await model.waitUntilIdle()
    #expect(try self.text(model) == "item,amount,note\r\nBook,2.50,\"x, y\"\r\n")
    #expect(try self.columns(model) == ["item: Book", "amount: 2.5", "note: x, y"])
    await self.undo(model)
    #expect(try self.text(model) == edited + "Cup,,z\r\n")
    await self.undo(model)
    await self.undo(model)
    #expect(try self.text(model) == Self.file)
    #expect(model.workbook.assets == original.assets)
    #expect(try self.columns(model) == ["item: Pen Book", "amount: 3 2.5", "note: a b"])
    for _ in 0..<3 {
      await self.redo(model)
    }
    #expect(try self.text(model) == "item,amount,note\r\nBook,2.50,\"x, y\"\r\n")
  }

  @Test func quickEditsFollowEachOther() async throws {
    let model = try await self.makeModel([self.csv()])
    for number in 1...5 {
      try await self.set(model, [(0, 1, .typed("\(number)")), (1 + number, 0, .typed("n"))])
    }
    await model.waitUntilIdle()
    #expect(try self.text(model) == Self.file.replacing(",3,", with: ",5,") +
              String(repeating: "n,,\r\n", count: 5))
  }

  @Test func chosenTypesMarkOtherValues() async throws {
    let file = "n,d,b,t,when\n1,1.5,TRUE,a,2026-12-25\n"
    let model = try await self.makeModel(file: file, [self.csv("Sales", [
      TableColumn("n", .integer), TableColumn("d", .double), TableColumn("b", .boolean),
      TableColumn("t", .string), TableColumn("when", .date)
    ])])
    try await self.set(model, [(0, 0, .typed("1.5")), (0, 1, .typed("x")), (0, 2, .typed("5")),
                               (0, 4, .typed("soon"))])
    await model.waitUntilIdle()
    #expect(try self.text(model) == "n,d,b,t,when\n1.5,x,5,a,soon\n")
    let content = try #require(model.tableState(self.table(model).id).content)
    #expect(content.misfits.keys.sorted() == [0, 1, 2, 4] && content.valid == [false])
    await self.undo(model)
    #expect(try self.text(model) == file)
    try await self.set(model, [(0, 0, .typed(" 7 ")), (0, 1, .typed("2")),
                               (0, 2, .value(CellValue(false))), (0, 3, .typed("42")),
                               (0, 4, .typed("2027-01-02 08:30"))])
    await model.waitUntilIdle()
    #expect(try self.text(model) == "n,d,b,t,when\n7,2,FALSE,42,2027-01-02 08:30\n")
    #expect(model.tableState(self.table(model).id).content?.misfits.isEmpty ?? false)
  }

  @Test func automaticTypesFollowValues() async throws {
    let model = try await self.makeModel(file: "n\n1\n2\n", [self.csv()])
    #expect(model.tableState(self.table(model).id).content?.columns[0].type == .integer)
    try await self.set(model, [(0, 0, .typed("x"))])
    await model.waitUntilIdle()
    #expect(model.tableState(self.table(model).id).content?.columns[0].type == .string)
    #expect(try self.columns(model) == ["n: x 2"])
  }

  // MARK: - JSON

  @Test func editsJSON() async throws {
    let file = """
      [
        { "n": 1.0, "t": "a", "l": [1, 2] },
        { "n": 2, "b": true }
      ]

      """
    let model = try await self.makeModel(file: file, name: "a.json", [self.json()])
    #expect(try self.columns(model).count == 4)
    let names = try #require(model.tableState(self.table(model).id).content).columns.map(\.name)
    let (b, l, n, t) = (names.firstIndex(of: "b")!, names.firstIndex(of: "l")!,
                        names.firstIndex(of: "n")!, names.firstIndex(of: "t")!)
    #expect(self.editor(model).obstacle(at: TablePosition(row: 0, column: l)) != nil)
    #expect(self.editor(model).input(at: TablePosition(row: 0, column: n)) == "1.0")
    // Clearing keeps the key, and a missing one stays missing
    try await self.set(model, [(0, t, .typed("")), (1, t, .typed("")), (0, n, .typed("1e3")),
                               (1, b, .value(CellValue(false)))])
    await model.waitUntilIdle()
    let edited = file.replacing("1.0", with: "1e3").replacing("\"a\"", with: "null")
      .replacing("true", with: "false")
    #expect(try self.text(model) == edited)
    try await self.set(model, [(2, n, .typed("5")), (2, t, .typed("42")), (1, t, .typed("7"))])
    await model.waitUntilIdle()
    // The column has no text any more, so its numbers are numbers
    #expect(try self.text(model) == edited.replacing("2, \"b\": false }", with:
      "2, \"t\": 7, \"b\": false },\n  { \"n\": 5, \"t\": 42 }"))
    await self.undo(model)
    await self.undo(model)
    #expect(try self.text(model) == file)
    try await self.delete(model, [0, 1])
    await model.waitUntilIdle()
    #expect(try self.text(model) == "[]\n")
    await self.undo(model)
    #expect(try self.text(model) == file)
  }

  @Test func chosenTypesOfJSON() async throws {
    let file = "[{\"n\": 1, \"t\": \"a\", \"d\": \"2026-12-25\"}]"
    let model = try await self.makeModel(file: file, name: "a.json", [self.json([
      TableColumn("n", .integer), TableColumn("t", .string), TableColumn("d", .date)
    ])])
    try await self.set(model, [(0, 0, .typed("x")), (0, 2, .typed("soon"))])
    await model.waitUntilIdle()
    #expect(try self.text(model) == "[{\"n\": \"x\", \"t\": \"a\", \"d\": \"soon\"}]")
    #expect(model.tableState(self.table(model).id).content?.misfits.keys.sorted() == [0, 2])
    try await self.set(model, [(0, 0, .typed("2")), (0, 1, .typed("42")),
                               (0, 2, .typed("2027-01-01"))])
    await model.waitUntilIdle()
    #expect(try self.text(model) == "[{\"n\": 2, \"t\": \"42\", \"d\": \"2027-01-01\"}]")
  }

  // MARK: - Several tables

  @Test(arguments: [false, true]) func otherTablesFollow(onRequest: Bool) async throws {
    let model = try await self.makeModel(formula: "=self.Sales.item[0]", onRequest: onRequest, [
      self.csv(), self.csv("Other", [TableColumn("name", .automatic, sourceName: "item")]),
      self.csv("Lines", delimiter: ";", hasHeader: false)
    ])
    try await self.set(model, sheet: 1, [(0, 0, .typed("Cup"))])
    await model.waitUntilIdle()
    #expect(try self.columns(model)[0] == "item: Cup Book")
    #expect(try self.columns(model, 1) == ["name: Cup Book"])
    #expect(try self.columns(model, 2) ==
              ["column1: item,amount,note Cup,3,\"a\" Book,2.50,b"])
    #expect(model.state(of: self.a1, sheet: model.workbook.sheets[0].id)?.text == "Cup")
    await self.undo(model)
    #expect(try self.columns(model)[0] == "item: Pen Book")
    #expect(try self.columns(model, 1) == ["name: Pen Book"])
  }

  @Test func oldRowsAreNotWritten() async throws {
    let model = try await self.makeModel(onRequest: true, [self.csv()])
    try await self.step(model) {
      try model.replaceAsset("a.csv", with: Data("item,amount,note\nNew,1,x\nPen,3,a\n".utf8))
    }
    await model.waitUntilIdle()
    #expect(try self.columns(model)[0] == "item: Pen Book")
    #expect(throws: WorkbookModel.ModelError.changedFile("a.csv")) {
      try self.editor(model).set([TablePosition(row: 0, column: 0): .typed("Cup")])
    }
    await model.waitUntilIdle()
    try await Task.sleep(for: .milliseconds(50))
    await model.waitUntilIdle()
    #expect(try self.columns(model)[0] == "item: New Pen")
    try await self.set(model, [(1, 0, .typed("Cup"))])
    await model.waitUntilIdle()
    #expect(try self.text(model) == "item,amount,note\nNew,1,x\nCup,3,a\n")
  }

  @Test func programsAreNotOverwritten() async throws {
    let model = try await self.makeModel(initializer: """
      (add-command! "Write"
        (lambda () (write-asset! "a.csv" "item\\nX\\n") (let loop () (loop))))
      """, [self.csv()])
    let command = try #require(model.commands.first)
    try await model.runCommand(command, sheet: model.workbook.sheets[0].id)
    #expect(model.isWriting)
    #expect(throws: WorkbookModel.ModelError.programIsWriting) {
      try self.editor(model).set([TablePosition(row: 0, column: 0): .typed("Cup")])
    }
    model.stop()
    await model.waitUntilIdle()
    #expect(try self.text(model) == Self.file)
  }

  @Test func liveFilesKeepWhatProgramsHaveWritten() async throws {
    self.undoManager.groupsByEvent = false
    self.undoManager.beginUndoGrouping()
    let model = try await self.makeModel(initializer: """
      (define path (live-asset-path "a.csv"))
      (add-command! "Append"
        (lambda ()
          (call-with-output-file path (lambda (port) (write-string "item\\nX\\nY\\n" port)))))
      """, [self.csv()])
    // Adding the file was a change, too
    try await model.runPrograms()
    await model.waitUntilIdle()
    #expect(!model.needsRun)
    try await model.runCommand(try #require(model.commands.first),
                               sheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
    self.undoManager.endUndoGrouping()
    #expect(try self.text(model) == "item\nX\nY\n")
    #expect(try self.columns(model) == ["item: X Y"])
    #expect(!model.needsRun)
    try await self.set(model, [(1, 0, .typed("Z"))])
    await model.waitUntilIdle()
    #expect(try self.text(model) == "item\nX\nZ\n")
    #expect(model.needsRun)
    await self.undo(model)
    #expect(try self.text(model) == "item\nX\nY\n")
  }

  @Test func lockedFilesCannotBeEdited() async throws {
    let model = try await self.makeModel([self.csv()])
    try await self.step(model) {
      try model.setAsset("a.csv", isLocked: true)
    }
    await model.waitUntilIdle()
    let grid = TableGridState(model: model, table: self.table(model).id,
                              sheet: model.workbook.sheets[0].id, isEditable: true)
    #expect(grid.editor.obstacle?.contains("Unlock") ?? false)
    #expect(!grid.editor.isReadOnly)
    // A double click only makes the reason visible
    grid.edit()
    #expect(grid.text == nil && grid.message == nil && grid.triesToEdit)
    #expect(!grid.hasNewRow)
    #expect(throws: (any Error).self) {
      try grid.editor.set([TablePosition(row: 0, column: 0): .typed("Cup")])
    }
    await #expect(throws: (any Error).self) { try await grid.editor.delete([0]) }
    #expect(throws: WorkbookModel.ModelError.lockedAsset("a.csv")) {
      try model.insertFileColumn("x", after: true, "item", ofTable: self.table(model).id,
                                 sheet: model.workbook.sheets[0].id)
    }
    // The text editor follows the same rule, and keeps what the user has typed
    let draft = AssetDraft()
    let entry = try #require(model.workbook.assets["a.csv"])
    draft.set("x", of: entry)
    #expect(throws: WorkbookModel.ModelError.lockedAsset("a.csv")) { try draft.commit(to: model) }
    #expect(draft.hasChanges(of: entry))
    try await self.step(model) {
      try model.setAsset("a.csv", isLocked: false)
    }
    #expect(grid.editor.obstacle == nil && grid.hasNewRow)
    #expect(try self.text(model) == Self.file)
  }

  @Test func yamlHasAReason() async throws {
    let model = try await self.makeModel(file: "- a: 1\n", name: "a.yaml", [
      TableDefinition(name: "Sales", source: .yaml(asset: "a.yaml"))
    ])
    #expect(self.editor(model).obstacle?.contains("comments") ?? false)
  }

  // MARK: - Columns of the file

  private func change(_ model: WorkbookModel,
                      _ action: (TableID, SheetID) throws -> Void) async throws {
    try await self.step(model) {
      try action(self.table(model).id, model.workbook.sheets[0].id)
    }
    await model.waitUntilIdle()
  }

  @Test func insertsColumns() async throws {
    let model = try await self.makeModel([
      self.csv("Sales", [TableColumn("item", .string), TableColumn("amount", .automatic)]),
      self.csv("Other"), self.csv("Places", hasHeader: false)
    ])
    let original = model.workbook
    for name in ["", "item", "note", "valid?"] {
      #expect(throws: WorkbookModel.ModelError.self) {
        try model.insertFileColumn(name, after: true, "item", ofTable: self.table(model).id,
                                   sheet: model.workbook.sheets[0].id)
      }
    }
    try await self.change(model) {
      try model.insertFileColumn("new", after: true, "item", ofTable: $0, sheet: $1)
    }
    #expect(try self.text(model) == "item,new,amount,note\r\nPen,,3,\"a\"\r\nBook,,2.50,b\r\n")
    #expect(try self.columns(model).map { $0.prefix { $0 != ":" } } == ["item", "new", "amount"])
    #expect(try self.columns(model, 1).count == 4)
    // By position, the other columns keep their names
    #expect(try self.columns(model, 2) == [
      "column1: item Pen Book", "column2: amount 3 2.50", "column3: note a b"
    ])
    await self.undo(model)
    #expect(model.workbook == original)
    #expect(try self.text(model) == Self.file)
  }

  @Test func renamesColumns() async throws {
    let model = try await self.makeModel(formula: "=self.Sales.item[0]", [
      self.csv(), self.csv("Other"), self.csv("Own", [
        TableColumn("name", .automatic, sourceName: "item"), TableColumn("amount", .automatic)
      ])
    ])
    let original = model.workbook
    #expect(throws: WorkbookModel.ModelError.duplicateColumnName("note")) {
      try model.renameFileColumn("item", to: "note", ofTable: self.table(model).id,
                                 sheet: model.workbook.sheets[0].id)
    }
    try await self.change(model) {
      try model.renameFileColumn("item", to: "product", ofTable: $0, sheet: $1)
    }
    #expect(try self.text(model) == Self.file.replacing("item", with: "product"))
    #expect(try self.columns(model)[0] == "product: Pen Book")
    #expect(model.input(at: self.a1, sheet: model.workbook.sheets[0].id) ==
              "=self.Sales.product[0]")
    #expect(model.state(of: self.a1, sheet: model.workbook.sheets[0].id)?.text == "Pen")
    #expect(try self.columns(model, 1)[0] == "item: Pen Book")
    #expect(try self.columns(model, 2) == ["name: Pen Book", "amount: 3 2.5"])
    await self.undo(model)
    #expect(model.workbook == original)
    #expect(try self.columns(model)[0] == "item: Pen Book")
  }

  @Test func deletesColumns() async throws {
    let model = try await self.makeModel([
      self.csv(), self.csv("Uses", [TableColumn("amount", .automatic)]),
      self.csv("Without", [TableColumn("note", .automatic)]),
      self.csv("Lines", delimiter: ";"), self.csv("Places", [
        TableColumn("column1", .automatic), TableColumn("third", .automatic, sourceName: "column3")
      ], hasHeader: false)
    ])
    let original = model.workbook
    let users = try model.fileUsers(ofColumn: "amount", table: self.table(model).id,
                                    sheet: model.workbook.sheets[0].id)
    #expect(users.users == ["Data2.Uses"])
    #expect(users.strangers == ["Data4.Lines"])
    try await self.change(model) {
      try model.deleteFileColumn("amount", ofTable: $0, sheet: $1)
    }
    #expect(try self.text(model) == "item,note\r\nPen,\"a\"\r\nBook,b\r\n")
    #expect(try self.columns(model) == ["item: Pen Book", "note: a b"])
    #expect(try self.columns(model, 1).first?.hasPrefix("error: ") ?? false)
    #expect(try self.columns(model, 2) == ["note: a b"])
    #expect(try self.columns(model, 4) == ["column1: item Pen Book", "third: note a b"])
    await self.undo(model)
    #expect(model.workbook == original)
    #expect(try self.columns(model, 1) == ["amount: 3 2.5"])
  }

  @Test func lastColumnsStay() async throws {
    let model = try await self.makeModel(file: "a\n1\n", [self.csv()])
    #expect(throws: WorkbookModel.ModelError.lastFileColumn) {
      try model.deleteFileColumn("a", ofTable: self.table(model).id,
                                 sheet: model.workbook.sheets[0].id)
    }
  }

  // MARK: - Undo

  @Test func undoOnlyKeepsDifferences() async throws {
    let file = "a,b\n" + (0..<5000).map { "\($0),text\n" }.joined()
    let model = try await self.makeModel(file: file, [self.csv()])
    for row in 0..<40 {
      try await self.set(model, [(row, 1, .typed("new"))])
    }
    await model.waitUntilIdle()
    #expect(model.assets.keptSize < 2 * file.utf8.count)
    let last = try self.text(model)
    // Saving between the edits and undo
    let files = WorkbookFiles()
    let root = try files.write(WorkbookSnapshot(workbook: model.workbook,
                                                newAssets: model.newAssets), previous: nil)
    let opened = WorkbookFiles()
    #expect(try opened.read(root).workbook.sheets == model.workbook.sheets)
    #expect(try opened.data(ofAsset: "a.csv") == Data(last.utf8))
    for _ in 0..<40 {
      self.undoManager.undo()
    }
    await model.waitUntilIdle()
    #expect(try self.text(model) == file)
    #expect(model.assets.keptSize < 2 * file.utf8.count)
    let again = try files.write(WorkbookSnapshot(workbook: model.workbook,
                                                 newAssets: model.newAssets), previous: root)
    let second = WorkbookFiles()
    _ = try second.read(again)
    #expect(try second.data(ofAsset: "a.csv") == Data(file.utf8))
    for _ in 0..<40 {
      self.undoManager.redo()
    }
    #expect(try self.text(model) == last)
    await model.waitUntilIdle()
  }

  // MARK: - Table view

  @Test func gridEditsFiles() async throws {
    let model = try await self.makeModel([self.csv()])
    let grid = TableGridState(model: model, table: self.table(model).id,
                              sheet: model.workbook.sheets[0].id, isEditable: true)
    self.undoManager.beginUndoGrouping()
    grid.select(GridSelection(CellPosition(column: 0, row: 1)))
    grid.edit()
    #expect(grid.text == "Book")
    grid.type("Map")
    #expect(grid.commit())
    grid.paste([[.typed("A"), .typed("1")], [.typed("B"), .typed("2")]])
    #expect(grid.message == nil)
    grid.select(GridSelection(CellPosition(column: 2, row: 0)))
    grid.clear()
    grid.addRow()
    grid.type("End")
    #expect(grid.commit())
    try model.saveTable(self.table(model).id)
    self.undoManager.endUndoGrouping()
    await model.waitUntilIdle()
    #expect(try self.text(model) ==
              "item,amount,note\r\nPen,3,\"\"\r\nA,1,b\r\nB,2,\r\nEnd,,\r\n")
    let commands = try #require(grid.commands)
    #expect(commands.allows(.cut) || commands.allows(.paste(.all)))
  }
}
