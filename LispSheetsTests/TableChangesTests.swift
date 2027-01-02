//
//  TableChangesTests.swift
//  LispSheetsTests
//

import Foundation
import LispKitCS
import SwiftUI
import Testing
@testable import LispSheets

/// Tests of the changes of tables that are not saved in their files yet
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct TableChangesTests {

  private let undoManager = UndoManager()

  nonisolated private static let file = "item,amount\nPen,3\nBook,2\nCup,5\n"

  private func workbook(_ tables: [TableDefinition], formula: String? = nil) throws -> Workbook {
    var workbook = Workbook()
    var sheet = WorkbookSheet(name: "Data")
    sheet.tables = tables
    if let formula {
      sheet.setContent(try CellContent(input: formula), at: self.a1)
    }
    workbook.sheets = [sheet]
    return workbook
  }

  private let a1 = CellPosition(column: 0, row: 0)

  private func makeModel(file: String = file,
                         name: String = "a.csv",
                         formula: String? = nil,
                         initializer: String = "",
                         trusts: Bool = true,
                         _ tables: [TableDefinition]) async throws -> WorkbookModel {
    var workbook = try self.workbook(tables, formula: formula)
    workbook.sheets[0].initializer.syntax = .lispkit
    workbook.sheets[0].initializer.source = initializer
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    try model.addAssets([ImportedFile(path: name, data: Data(file.utf8))])
    try model.setAsset(name, isLocked: false)
    if trusts {
      model.trust()
    }
    model.undoManager = self.undoManager
    self.undoManager.groupsByEvent = false
    try await model.refreshTables()
    await model.waitUntilIdle()
    return model
  }

  private func csv(_ name: String = "Sales",
                   _ columns: [LispSheets.TableColumn] = [],
                   invariant: TableInvariant? = nil,
                   hasHeader: Bool = true) -> TableDefinition {
    return TableDefinition(name: name, columns: columns, invariant: invariant,
                           source: .csv(asset: "a.csv", hasHeader: hasHeader))
  }

  private func step(_ change: () async throws -> Void) async throws {
    self.undoManager.beginUndoGrouping()
    defer {
      self.undoManager.endUndoGrouping()
    }
    try await change()
  }

  private func table(_ model: WorkbookModel, _ index: Int = 0) -> TableDefinition {
    return model.workbook.sheets[0].tables[index]
  }

  private func editor(_ model: WorkbookModel, _ index: Int = 0) -> any TableRowEditor {
    return model.rowEditor(of: self.table(model, index), ofSheet: model.workbook.sheets[0].id)
  }

  private func grid(_ model: WorkbookModel, _ index: Int = 0) -> TableGridState {
    return TableGridState(model: model, table: self.table(model, index).id,
                          sheet: model.workbook.sheets[0].id, isEditable: true)
  }

  private func set(_ model: WorkbookModel,
                   _ row: Int,
                   _ column: Int,
                   _ text: String,
                   table index: Int = 0) async throws {
    try await self.step {
      try self.editor(model, index).set([TablePosition(row: row, column: column): .typed(text)])
    }
  }

  private func text(_ model: WorkbookModel, _ name: String = "a.csv") throws -> String {
    return String(decoding: try model.assets.data(ofAsset: name), as: UTF8.self)
  }

  /// The rows that the user sees
  private func rows(_ model: WorkbookModel, _ index: Int = 0) -> [String] {
    guard let content = model.shownContent(ofTable: self.table(model, index).id) else {
      return ["nothing"]
    }
    return (0..<content.rowCount).map { row in
      content.columns.indices.map { content.original(row: row, column: $0).text }
        .joined(separator: " ")
    }
  }

  private func valid(_ model: WorkbookModel) -> [Bool]? {
    return model.shownContent(ofTable: self.table(model).id)?.valid
  }

  /// Saves the document and opens it again, as after a crash or on another device. `change` can
  /// change the files meanwhile.
  private func reopen(_ model: WorkbookModel,
                      _ change: (inout WorkbookBundle) throws -> Void = { _ in }) async throws
    -> WorkbookModel {
    let root = try WorkbookFiles().write(
      WorkbookSnapshot(workbook: model.savedWorkbook, newAssets: model.newAssets), previous: nil)
    var bundle = try WorkbookBundle(root)
    try change(&bundle)
    let files = WorkbookFiles()
    let snapshot = try files.read(bundle.root)
    #expect(snapshot.problems.map(\.description) == [])
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let opened = WorkbookModel(snapshot.workbook, assets: files,
                               codeTrust: CodeTrust(defaults: defaults))
    opened.trust()
    self.undoManager.removeAllActions()
    opened.undoManager = self.undoManager
    await opened.waitUntilIdle()
    // An older version of a file is read in the background
    for _ in 0..<100 where self.rows(opened) == ["nothing"] && opened.changeErrors.isEmpty {
      try await Task.sleep(for: .milliseconds(20))
    }
    return opened
  }

  // MARK: - Editing

  @Test func editsDoNotChangeTheFile() async throws {
    let model = try await self.makeModel(formula: "=self.Sales.amount[0]", [self.csv()])
    let id = self.table(model).id
    try await self.set(model, 0, 1, "7")
    try await self.set(model, 3, 0, "Lamp")
    try await self.step { try await self.editor(model).delete([1]) }
    try await self.set(model, 2, 1, "9")
    await model.waitUntilIdle()
    #expect(model.isModified(id))
    #expect(self.rows(model) == ["Pen 7", "Cup 5", "Lamp 9"])
    #expect(self.editor(model).input(at: TablePosition(row: 1, column: 0)) == "Cup")
    #expect(self.editor(model).input(at: TablePosition(row: 2, column: 1)) == "9")
    // Formulas see the saved rows
    #expect(try self.text(model) == Self.file)
    #expect(model.tableState(id).content?.rowCount == 3)
    #expect(model.state(of: self.a1, sheet: model.workbook.sheets[0].id)?.text == "3")
    try await self.step { try model.saveTable(id) }
    #expect(self.rows(model) == ["Pen 7", "Cup 5", "Lamp 9"])
    await model.waitUntilIdle()
    #expect(!model.isModified(id))
    #expect(try self.text(model) == "item,amount\nPen,7\nCup,5\nLamp,9\n")
    #expect(self.rows(model) == ["Pen 7", "Cup 5", "Lamp 9"])
    #expect(model.state(of: self.a1, sheet: model.workbook.sheets[0].id)?.text == "7")
  }

  @Test func undoOfEachStep() async throws {
    let model = try await self.makeModel([self.csv()])
    let id = self.table(model).id
    let original = model.workbook
    try await self.set(model, 0, 1, "7")
    try await self.step { try await self.editor(model).delete([0, 2]) }
    let edited = self.rows(model)
    #expect(edited == ["Book 2"])
    try await self.step { try model.saveTable(id) }
    await model.waitUntilIdle()
    self.undoManager.undo()
    #expect(model.isModified(id))
    #expect(self.rows(model) == edited)
    #expect(try self.text(model) == Self.file)
    await model.waitUntilIdle()
    #expect(self.rows(model) == edited)
    self.undoManager.undo()
    #expect(self.rows(model) == ["Pen 7", "Book 2", "Cup 5"])
    self.undoManager.undo()
    #expect(!model.isModified(id) && model.workbook == original)
    #expect(self.rows(model) == ["Pen 3", "Book 2", "Cup 5"])
    for _ in 0..<3 {
      self.undoManager.redo()
    }
    await model.waitUntilIdle()
    #expect(!model.isModified(id))
    #expect(try self.text(model) == "item,amount\nBook,2\n")
    // Discarding is a step, too
    try await self.set(model, 0, 1, "8")
    try await self.step { model.discardChanges(ofTable: id) }
    #expect(self.rows(model) == ["Book 2"] && !model.isModified(id))
    self.undoManager.undo()
    #expect(self.rows(model) == ["Book 8"] && model.isModified(id))
    await model.waitUntilIdle()
  }

  @Test func oldValuesAreNoChange() async throws {
    let model = try await self.makeModel([self.csv()])
    try await self.set(model, 0, 1, "7")
    #expect(model.isModified(self.table(model).id))
    try await self.set(model, 0, 1, "3")
    #expect(!model.isModified(self.table(model).id))
    await model.waitUntilIdle()
  }

  @Test func changesOfJSON() async throws {
    let file = "[{\"n\": 1, \"t\": \"a\"}, {\"n\": 2}]"
    let model = try await self.makeModel(file: file, name: "a.json", [
      TableDefinition(name: "Sales", source: .json(asset: "a.json"))
    ])
    let id = self.table(model).id
    try await self.set(model, 0, 1, "")
    try await self.set(model, 1, 1, "x")
    try await self.set(model, 2, 0, "3")
    #expect(self.rows(model) == ["1 ", "2 x", "3 "])
    #expect(self.editor(model).input(at: TablePosition(row: 1, column: 1)) == "x")
    #expect(self.editor(model).input(at: TablePosition(row: 0, column: 1)) == "")
    let opened = try await self.reopen(model)
    #expect(self.rows(opened) == ["1 ", "2 x", "3 "])
    for model in [model, opened] {
      try await self.step {
        try model.saveTable(id)
      }
      await model.waitUntilIdle()
      #expect(try self.text(model, "a.json") ==
                "[{\"n\": 1, \"t\": null}, {\"n\": 2, \"t\": \"x\"}, {\"n\": 3}]")
    }
  }

  @Test func columnsWithoutNames() async throws {
    let model = try await self.makeModel(file: "1,a\n2,b\n", [
      self.csv("Sales", [LispSheets.TableColumn("text", .automatic, sourceName: "column2")], hasHeader: false)
    ])
    try await self.set(model, 1, 0, "x")
    let opened = try await self.reopen(model)
    #expect(self.rows(opened) == ["a", "x"])
    try await self.step { try opened.saveTable(self.table(opened).id) }
    await opened.waitUntilIdle()
    #expect(try self.text(opened) == "1,a\n2,x\n")
    await model.waitUntilIdle()
  }

  // MARK: - Documents

  @Test func changesSurviveSavingTheDocument() async throws {
    let model = try await self.makeModel([self.csv()])
    let id = self.table(model).id
    try await self.set(model, 0, 0, "Ink")
    try await self.set(model, 3, 0, "Lamp")
    try await self.step { try await self.editor(model).delete([1]) }
    let opened = try await self.reopen(model)
    #expect(opened.isModified(id))
    #expect(self.rows(opened) == ["Ink 3", "Cup 5", "Lamp "])
    #expect(try self.text(opened) == Self.file)
    #expect(!opened.hasNewerFile(self.table(opened)))
    try await self.step { try opened.saveTable(id) }
    await opened.waitUntilIdle()
    #expect(try self.text(opened) == "item,amount\nInk,3\nCup,5\nLamp,\n")
    let again = try await self.reopen(opened)
    #expect(!again.isModified(id))
    #expect(self.rows(again) == ["Ink 3", "Cup 5", "Lamp "])
    await model.waitUntilIdle()
  }

  @Test func savingAgainOnlyWritesWhatIsNew() async throws {
    let model = try await self.makeModel([self.csv()])
    try await self.set(model, 0, 0, "Ink")
    let files = WorkbookFiles()
    func write(_ previous: FileWrapper?) throws -> FileWrapper {
      return try files.write(WorkbookSnapshot(workbook: model.savedWorkbook,
                                              newAssets: model.newAssets), previous: previous)
    }
    func file(_ root: FileWrapper, _ folder: String) -> FileWrapper? {
      return root.fileWrappers?[folder]?.fileWrappers?.values.first
    }
    let first = try write(nil)
    try await self.set(model, 1, 0, "Map")
    let second = try write(first)
    #expect(file(first, "assets") === file(second, "assets"))
    #expect(file(first, "edits") !== file(second, "edits"))
    try await self.step { try model.saveTable(self.table(model).id) }
    let third = try write(second)
    #expect(file(third, "edits") == nil)
    #expect(file(third, "assets")?.regularFileContents ==
              Data("item,amount\nInk,3\nMap,2\nCup,5\n".utf8))
    await model.waitUntilIdle()
  }

  @Test func changesOfDeletedTablesDisappear() async throws {
    let model = try await self.makeModel([self.csv()])
    let table = self.table(model)
    try await self.set(model, 0, 0, "Ink")
    try await self.step { try model.removeTable(table.id, ofSheet: model.workbook.sheets[0].id) }
    #expect(model.workbook.tableChanges.isEmpty)
    self.undoManager.undo()
    #expect(model.isModified(table.id))
    await model.waitUntilIdle()
    #expect(self.rows(model).first == "Ink 3")
  }

  @Test func damagedChangesAreKept() async throws {
    let model = try await self.makeModel([self.csv()])
    let id = self.table(model).id
    try await self.set(model, 0, 0, "Ink")
    let root = try WorkbookFiles().write(
      WorkbookSnapshot(workbook: model.savedWorkbook, newAssets: model.newAssets), previous: nil)
    var bundle = try WorkbookBundle(root)
    try bundle.setData(Data([0xff, 0xff]), of: .tableChanges(id))
    let (workbook, problems) = try bundle.workbook()
    #expect(problems.map(\.part) == [.tableChanges(id)])
    #expect(workbook.tableChanges.isEmpty)
    try bundle.update([.tableChanges(id)], from: workbook)
    #expect(try bundle.data(of: .tableChanges(id)) == Data([0xff, 0xff]))
    await model.waitUntilIdle()
  }

  // MARK: - Newer files

  @Test func programsCanChangeTheFile() async throws {
    let model = try await self.makeModel(initializer: """
      (add-command! "Write" (lambda () (write-asset! "a.csv" "item,amount\\nNew,1\\n")))
      """, [self.csv()])
    let id = self.table(model).id
    try await self.set(model, 1, 0, "Map")
    try await self.step {
      try await model.runCommand(try #require(model.commands.first),
                                 sheet: model.workbook.sheets[0].id)
      await model.waitUntilIdle()
    }
    #expect(model.commandError == nil)
    #expect(try self.text(model) == "item,amount\nNew,1\n")
    #expect(self.rows(model) == ["Pen 3", "Map 2", "Cup 5"])
    #expect(model.hasNewerFile(self.table(model)))
    #expect(throws: WorkbookModel.ModelError.newerFile("a.csv")) { try model.saveTable(id) }
    // The version that the user has changed is still known later
    let opened = try await self.reopen(model)
    #expect(self.rows(opened) == ["Pen 3", "Map 2", "Cup 5"])
    #expect(opened.hasNewerFile(self.table(opened)))
    try await self.step { try opened.saveTable(id, replacesNewer: true) }
    await opened.waitUntilIdle()
    #expect(try self.text(opened) == "item,amount\nPen,3\nMap,2\nCup,5\n")
    self.undoManager.undo()
    await opened.waitUntilIdle()
    #expect(try self.text(opened) == "item,amount\nNew,1\n")
    #expect(self.rows(opened) == ["Pen 3", "Map 2", "Cup 5"])
    try await self.step { opened.discardChanges(ofTable: id) }
    await opened.waitUntilIdle()
    #expect(self.rows(opened) == ["New 1"])
  }

  @Test func deletedFilesComeBack() async throws {
    let model = try await self.makeModel(initializer: """
      (add-command! "Delete" (lambda () (delete-asset! "a.csv")))
      """, [self.csv()])
    let id = self.table(model).id
    try await self.set(model, 1, 0, "Map")
    try await self.step {
      try await model.runCommand(try #require(model.commands.first),
                                 sheet: model.workbook.sheets[0].id)
      await model.waitUntilIdle()
    }
    #expect(model.workbook.assets["a.csv"] == nil)
    #expect(self.rows(model) == ["Pen 3", "Map 2", "Cup 5"])
    #expect(throws: WorkbookModel.ModelError.newerFile("a.csv")) { try model.saveTable(id) }
    try await self.step { try model.saveTable(id, replacesNewer: true) }
    await model.waitUntilIdle()
    #expect(try self.text(model) == "item,amount\nPen,3\nMap,2\nCup,5\n")
    #expect(self.rows(model) == ["Pen 3", "Map 2", "Cup 5"])
  }

  @Test func lostVersionsCanOnlyBeDiscarded() async throws {
    let model = try await self.makeModel([self.csv()])
    let id = self.table(model).id
    try await self.set(model, 1, 0, "Map")
    // Another app replaces the file while the workbook is closed
    let opened = try await self.reopen(model) {
      try $0.setData(Data("item,amount\nNew,1\n".utf8), of: .asset("a.csv"))
    }
    #expect(opened.changeErrors[id] != nil)
    #expect(throws: (any Error).self) { try opened.saveTable(id, replacesNewer: true) }
    try await self.step { opened.discardChanges(ofTable: id) }
    await opened.waitUntilIdle()
    #expect(self.rows(opened) == ["New 1"] && opened.changeErrors.isEmpty)
    await model.waitUntilIdle()
  }

  @Test func otherDevicesCanChangeTheFile() async throws {
    let model = try await self.makeModel([self.csv()])
    let id = self.table(model).id
    try await self.set(model, 1, 0, "Map")
    var workbook = model.workbook
    workbook.assets.set(AssetCatalog.Entry(name: "a.csv", size: 1, digest: "0"))
    model.reload(workbook)
    #expect(model.workbook.tableChanges[id]?.data == Data(Self.file.utf8))
    await model.waitUntilIdle()
  }

  // MARK: - Invariants

  @Test func onlyEditedRowsAreChecked() async throws {
    let invariant = TableInvariant(columns: ["amount"], predicate: "n => n > 2")
    let model = try await self.makeModel([self.csv(invariant: invariant)])
    #expect(self.valid(model) == [true, false, true])
    try await self.set(model, 0, 1, "1")
    try await self.set(model, 1, 1, "9")
    try await self.set(model, 3, 1, "0")
    await model.waitUntilIdle()
    #expect(self.valid(model) == [false, true, true, false])
    self.undoManager.undo()
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(self.valid(model) == [false, false, true])
    // Invalid rows can be saved
    try await self.step { try model.saveTable(self.table(model).id) }
    await model.waitUntilIdle()
    #expect(self.valid(model) == [false, false, true])
    try await self.set(model, 2, 0, "x")
    try await self.set(model, 2, 1, "")
    await model.waitUntilIdle()
    #expect(self.valid(model)?[2] == false)
    let id = self.table(model).id
    #expect(model.shownState(ofTable: id).invariantFailure?.row == 2)
    // The position of the error follows, and it is gone with the row
    try await self.step { try await self.editor(model).delete([0]) }
    #expect(model.shownState(ofTable: id).invariantFailure?.row == 1)
    try await self.step { try await self.editor(model).delete([1]) }
    await model.waitUntilIdle()
    #expect(model.shownState(ofTable: id).invariantFailure == nil)
  }

  private func violating(_ model: WorkbookModel, _ index: Int = 0) -> TableInvariantResult? {
    return model.shownState(ofTable: self.table(model, index).id).invariantResult
  }

  private static let unique = #"table => unique-column-values(table, "item")"#

  private func tableInvariant(_ predicate: String,
                              isOnRequest: Bool = false) -> WholeTableInvariant {
    var invariant = WholeTableInvariant(predicate: predicate)
    invariant.isOnRequest = isOnRequest
    return invariant
  }

  @Test func tableInvariantReadsUnsavedRows() async throws {
    var table = self.csv(invariant: TableInvariant(columns: ["amount"], predicate: "n => n > 1"))
    table.tableInvariant = self.tableInvariant(Self.unique)
    let model = try await self.makeModel([table])
    #expect(self.violating(model) == .satisfied)
    try await self.set(model, 2, 0, "Pen")
    try await self.set(model, 1, 1, "0")
    await model.waitUntilIdle()
    #expect(self.violating(model) == .violated([0, 2]))
    #expect(self.valid(model) == [false, false, false])
    // The saved table stays as it is
    #expect(model.tableState(table.id).content?.valid == [true, true, true])
    try await self.step { try await self.editor(model).delete([0]) }
    await model.waitUntilIdle()
    #expect(self.violating(model) == .satisfied && self.valid(model) == [false, true])
    try await self.set(model, 2, 0, "Book")
    await model.waitUntilIdle()
    #expect(self.violating(model) == .violated([0, 2]))
    try await self.step { try model.saveTable(table.id) }
    #expect(self.valid(model) == [false, true, false])
    await model.waitUntilIdle()
    #expect(self.valid(model) == [false, true, false])
    #expect(self.violating(model) == .violated([0, 2]))
    // The amount of the new row is missing, so it stays invalid
    try await self.set(model, 2, 0, "Lamp")
    await model.waitUntilIdle()
    #expect(self.valid(model) == [false, true, false] && self.violating(model) == .satisfied)
  }

  @Test func invariantsCanChangeWhileModified() async throws {
    let model = try await self.makeModel([self.csv()])
    let sheet = model.workbook.sheets[0].id
    try await self.set(model, 0, 0, "Book")
    try await self.set(model, 3, 1, "1")
    let edited = self.rows(model)
    let draft = TableDraft(self.table(model))
    try await self.step {
      draft.table.invariant = TableInvariant(columns: ["amount"], predicate: "n => n > 2")
      draft.commit(to: model, sheet: sheet)
    }
    #expect(draft.error == nil && self.rows(model) == edited)
    await model.waitUntilIdle()
    // Also rows that the user has not changed
    #expect(self.rows(model) == edited && self.valid(model) == [true, false, true, false])
    draft.update(self.table(model))
    try await self.step {
      draft.table.tableInvariant = self.tableInvariant(Self.unique)
      draft.commit(to: model, sheet: sheet)
    }
    await model.waitUntilIdle()
    #expect(self.violating(model) == .violated([0, 1]))
    #expect(self.valid(model) == [false, false, true, false])
    self.undoManager.undo()
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(self.rows(model) == edited && self.valid(model) == [true, true, true, true])
    #expect(self.violating(model) == nil && model.isModified(self.table(model).id))
  }

  @Test func onlyInvariantsCanChangeWhileModified() async throws {
    let model = try await self.makeModel([self.csv()])
    try await self.set(model, 0, 0, "Ink")
    var table = self.table(model)
    table.columns = [LispSheets.TableColumn("item", .string)]
    #expect(throws: WorkbookModel.ModelError.self) {
      try model.setTable(table, ofSheet: model.workbook.sheets[0].id)
    }
    await model.waitUntilIdle()
  }

  @Test func valuesThatDoNotFitAreNotCheckedByRowInvariants() async throws {
    let model = try await self.makeModel([
      self.csv(invariant: TableInvariant(columns: ["amount"], predicate: "n => n > 2"))
    ])
    let id = self.table(model).id
    try await self.set(model, 0, 1, "many")
    await model.waitUntilIdle()
    // No error about a missing value: the entry is marked
    #expect(self.valid(model) == [false, false, true])
    #expect(model.shownState(ofTable: id).invariantError == nil)
    try await self.set(model, 0, 1, "1")
    await model.waitUntilIdle()
    #expect(self.valid(model) == [false, false, true])
    #expect(model.shownContent(ofTable: id)?.misfits.values.allSatisfy(\.isEmpty) ?? false)
    try await self.set(model, 0, 1, "9")
    await model.waitUntilIdle()
    #expect(self.valid(model) == [true, false, true])
  }

  @Test func changedInvariantsCheckOlderVersions() async throws {
    let model = try await self.makeModel(initializer: """
      (add-command! "Write" (lambda () (write-asset! "a.csv" "item,amount\\nNew,9\\n")))
      """, [self.csv(invariant: TableInvariant(columns: ["amount"], predicate: "n => n > 2"))])
    try await self.set(model, 0, 0, "Ink")
    try await self.step {
      try await model.runCommand(try #require(model.commands.first),
                                 sheet: model.workbook.sheets[0].id)
      await model.waitUntilIdle()
    }
    #expect(self.rows(model) == ["Ink 3", "Book 2", "Cup 5"])
    #expect(self.valid(model) == [true, false, true])
    try await self.step {
      var table = self.table(model)
      table.invariant?.predicate = "n => n < 4"
      try model.setTable(table, ofSheet: model.workbook.sheets[0].id)
    }
    await model.waitUntilIdle()
    #expect(self.rows(model) == ["Ink 3", "Book 2", "Cup 5"])
    #expect(self.valid(model) == [true, true, false])
  }

  @Test func checksOnRequestReadUnsavedRows() async throws {
    var table = self.csv()
    table.tableInvariant = self.tableInvariant(Self.unique, isOnRequest: true)
    let model = try await self.makeModel([table])
    try await self.set(model, 0, 0, "Book")
    await model.waitUntilIdle()
    #expect(self.violating(model) == nil)
    try await model.checkTable(table.id)
    await model.waitUntilIdle()
    #expect(!model.isChecking(table.id) && self.violating(model) == .violated([0, 1]))
    #expect(self.valid(model) == [false, false, true])
    try await self.set(model, 0, 0, "Ink")
    #expect(self.violating(model) == nil && self.valid(model) == [true, true, true])
    #expect(model.shownState(ofTable: table.id).hasBeenChecked)
    await model.waitUntilIdle()
  }

  @Test func checksFollowCells() async throws {
    let model = try await self.makeModel(formula: "4", [
      self.csv(invariant: TableInvariant(columns: ["amount"], predicate: "n => n > Data.A1"))
    ])
    try await self.set(model, 0, 1, "6")
    await model.waitUntilIdle()
    #expect(self.valid(model) == [true, false, true])
    try await self.step {
      try model.setCell("7", at: self.a1, sheet: model.workbook.sheets[0].id)
    }
    await model.waitUntilIdle()
    #expect(self.valid(model) == [false, false, false])
  }

  @Test(arguments: ["table => false", "table => 5"]) func wholeTables(predicate: String) async throws {
    var table = self.csv()
    table.tableInvariant = self.tableInvariant(predicate)
    let model = try await self.makeModel([table])
    try await self.set(model, 0, 0, "Ink")
    await model.waitUntilIdle()
    // No row is marked
    let state = model.shownState(ofTable: table.id)
    #expect(self.valid(model) == [true, true, true])
    #expect(state.isViolatedAsWhole != (state.tableInvariantError != nil))
  }

  @Test func emptyColumnsAcceptEverything() async throws {
    for (name, file) in [("a.csv", "a,b\n1,\n"), ("a.json", #"[{"a": 1, "b": null}]"#)] {
      let model = try await self.makeModel(file: file, name: name, [
        TableDefinition(name: "Sales", source: name == "a.csv" ? .csv(asset: name) :
                          .json(asset: name))
      ])
      try await self.set(model, 0, 1, "5")
      try await self.set(model, 1, 1, "x")
      #expect(self.valid(model) == [true, true] && self.rows(model) == ["1 5", " x"])
      try await self.step { try model.saveTable(self.table(model).id) }
      await model.waitUntilIdle()
      #expect(self.rows(model) == ["1 5", " x"])
    }
  }

  @Test func automaticTypesFollowAfterSaving() async throws {
    let model = try await self.makeModel([self.csv()])
    try await self.set(model, 0, 1, "many")
    await model.waitUntilIdle()
    #expect(self.rows(model)[0] == "Pen many")
    // The type stays until then
    #expect(self.valid(model) == [false, true, true])
    try await self.set(model, 3, 1, "7")
    #expect(model.shownContent(ofTable: self.table(model).id)?.columns[1].type == .integer)
    try await self.step { try model.saveTable(self.table(model).id) }
    await model.waitUntilIdle()
    #expect(model.shownContent(ofTable: self.table(model).id)?.columns[1].type == .string)
    #expect(self.valid(model) == [true, true, true, true])
  }

  // MARK: - Locks and other tables

  @Test func onlyOneTableOfAFileIsModified() async throws {
    let model = try await self.makeModel([self.csv(), self.csv("Other")])
    #expect(self.editor(model, 1).obstacle == nil)
    try await self.set(model, 0, 0, "Ink")
    #expect(self.editor(model).obstacle == nil)
    #expect(self.editor(model, 1).obstacle?.contains("Data.Sales") ?? false)
    #expect(self.rows(model, 1)[0] == "Pen 3")
    let error = WorkbookModel.ModelError.modifiedTable("Data.Sales")
    #expect(throws: error) { try model.replaceAsset("a.csv", with: Data()) }
    #expect(throws: error) { try model.setAsset("a.csv", isLocked: true) }
    #expect(throws: error) { try model.removeAsset(at: "a.csv") }
    #expect(throws: error) {
      try model.insertFileColumn("x", after: true, "item", ofTable: self.table(model).id,
                                 sheet: model.workbook.sheets[0].id)
    }
    // Moving the file keeps the changes
    try await self.step { try model.moveAsset(at: "a.csv", to: "Files/b.csv") }
    await model.waitUntilIdle()
    #expect(self.rows(model)[0] == "Ink 3")
    try await self.step { try model.saveTable(self.table(model).id) }
    await model.waitUntilIdle()
    #expect(try self.text(model, "Files/b.csv") == Self.file.replacing("Pen", with: "Ink"))
    #expect(self.editor(model, 1).obstacle == nil && self.rows(model, 1)[0] == "Ink 3")
  }

  @Test(arguments: [true, false]) func lockingAsksFirst(saves: Bool) async throws {
    let model = try await self.makeModel([self.csv()])
    let dialogs = model.tableDialogs
    func lock() {
      dialogs.perform("Lock?", model.modifiedTables(ofAssetsAt: "a.csv")) {
        try model.setAsset("a.csv", isLocked: true)
      }
    }
    try await self.set(model, 0, 0, "Ink")
    lock()
    #expect(model.workbook.assets["a.csv"]?.isLocked == false)
    let question = try #require(dialogs.question)
    try await self.step {
      if saves {
        dialogs.save(question, model)
      } else {
        dialogs.discard(question, model)
      }
    }
    await model.waitUntilIdle()
    #expect(dialogs.error == nil && dialogs.conflict == nil)
    #expect(model.workbook.assets["a.csv"]?.isLocked == true)
    #expect(try self.text(model) == (saves ? Self.file.replacing("Pen", with: "Ink") : Self.file))
  }

  @Test func newFilesAreLocked() async throws {
    let model = try await self.makeModel(initializer: """
      (add-command! "Write" (lambda () (write-asset! "b.csv" "x") (write-asset! "b.csv" "y")))
      (add-command! "Change" (lambda () (write-asset! "c.txt" "y")))
      """, [self.csv()])
    let sheet = model.workbook.sheets[0].id
    try await self.step {
      try model.addAssets([ImportedFile(path: "c.txt", data: Data("x".utf8))])
      try model.importTable(from: Data("a\n1\n".utf8), fileName: "d.csv", toSheet: sheet)
      for command in model.commands {
        try await model.runCommand(command, sheet: sheet)
        await model.waitUntilIdle()
      }
    }
    #expect(model.workbook.assets.entries.filter(\.isLocked).map(\.name).sorted() ==
              ["c.txt", "d.csv"])
    #expect(model.commandError?.message.contains("unlock") ?? false)
    #expect(try self.text(model, "b.csv") == "y" && self.text(model, "c.txt") == "x")
    // Adding and locking are one step
    self.undoManager.undo()
    #expect(model.workbook.assets.entries.map(\.name) == ["a.csv"])
    await model.waitUntilIdle()
  }

  // MARK: - Table view

  @Test func filtersKeepEditedRows() async throws {
    let model = try await self.makeModel([self.csv("Sales", [
      LispSheets.TableColumn("item", .string), LispSheets.TableColumn("amount", .integer)
    ])])
    try await self.step {
      try model.replaceAsset("a.csv", with: Data("item,amount\na,1\nb,x\nc,2\nd,y\n".utf8))
    }
    await model.waitUntilIdle()
    let grid = self.grid(model)
    grid.show(.invalid)
    #expect(grid.filter == [1, 3] && !grid.hasNewRow)
    try await self.step {
      grid.select(GridSelection(CellPosition(column: 1, row: 0)))
      grid.edit()
      grid.type("5")
      #expect(grid.commit())
    }
    #expect(grid.filter == [1, 3])
    grid.show(.valid)
    #expect(grid.filter == [0, 1, 2])
    // Without such rows, the filter ends, but not while the user is typing
    grid.show(.invalid)
    #expect(grid.filter == [3])
    try await self.step {
      grid.select(GridSelection(CellPosition(column: 1, row: 0)))
      grid.edit()
      grid.type("6")
      grid.update()
      #expect(grid.filter == [3])
      #expect(grid.commit())
    }
    grid.update()
    #expect(grid.visibleRows == .all && grid.filter == nil && grid.hasNewRow)
    #expect(grid.selection.active == CellPosition(column: 1, row: 3))
    await model.waitUntilIdle()
  }
}
