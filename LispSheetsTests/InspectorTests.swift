//
//  InspectorTests.swift
//  LispSheetsTests
//

import Foundation
import LispKitCS
import Testing
@testable import LispSheets

/// Tests of what the user edits in the inspector and in the editor for text files
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct InspectorTests {

  private let undoManager = UndoManager()

  private func makeModel(_ table: TableDefinition? = nil,
                         files: [String: Data] = [:]) async throws -> WorkbookModel {
    var workbook = Workbook()
    var sheet = WorkbookSheet(name: "Data")
    sheet.tables = table.map { [$0] } ?? []
    workbook.sheets = [sheet]
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    try model.addAssets(files.map { ImportedFile(path: $0.key, data: $0.value) })
    model.undoManager = self.undoManager
    await model.waitUntilIdle()
    return model
  }

  private func makeTable() throws -> TableDefinition {
    return TableDefinition(name: "Sales", source: .region(try #require(CellArea("A1:B9"))))
  }

  @Test func appliesValidDefinitions() async throws {
    let model = try await self.makeModel(try self.makeTable())
    let sheet = model.workbook.sheets[0]
    let draft = TableDraft(sheet.tables[0])
    let version = model.version
    draft.commit(to: model, sheet: sheet.id)
    #expect(model.version == version)
    draft.table.name = "Orders"
    draft.region = "a1 : c4"
    draft.commit(to: model, sheet: sheet.id)
    #expect(draft.error == nil && draft.region == "A1:C4")
    #expect(model.workbook.sheets[0].tables[0].name == "Orders")
    #expect(model.workbook.sheets[0].tables[0].source == .region(try #require(CellArea("A1:C4"))))
    // Undo changes the document, and the draft follows
    self.undoManager.undo()
    draft.update(model.workbook.sheets[0].tables[0])
    #expect(draft.table.name == "Sales" && draft.region == "A1:B9")
  }

  @Test func delimitersCanBeTyped() throws {
    let model = WorkbookModel(codeTrust: CodeTrust(defaults: try #require(
      UserDefaults(suiteName: "test." + UUID().uuidString))))
    let sheet = try model.addSheet(named: "Sheet1")
    try model.importTable(from: Data("a,b\n1,2\n".utf8), fileName: "a.csv", toSheet: sheet)
    let draft = TableDraft(model.workbook.sheets[0].tables[0])
    #expect(draft.otherDelimiter == nil)
    func commit() -> TableSource {
      draft.commit(to: model, sheet: sheet)
      return model.workbook.sheets[0].tables[0].source
    }
    // The field is still empty
    draft.otherDelimiter = ""
    #expect(commit() == .csv(asset: "a.csv") && draft.error == nil)
    for invalid in ["::", "\""] {
      draft.otherDelimiter = invalid
      #expect(commit() == .csv(asset: "a.csv") && draft.error != nil)
    }
    draft.otherDelimiter = "§"
    #expect(commit() == .csv(asset: "a.csv", delimiter: "§") && draft.error == nil)
    #expect(TableDraft(model.workbook.sheets[0].tables[0]).otherDelimiter == "§")
    // Choosing one in the menu
    draft.otherDelimiter = nil
    draft.table.source = .csv(asset: "a.csv", delimiter: "|")
    #expect(commit() == .csv(asset: "a.csv", delimiter: "|") && draft.error == nil)
  }

  @Test func keepsWhatIsNotValid() async throws {
    let model = try await self.makeModel(try self.makeTable())
    let sheet = model.workbook.sheets[0]
    let draft = TableDraft(sheet.tables[0])
    draft.region = "somewhere"
    draft.commit(to: model, sheet: sheet.id)
    #expect(draft.error != nil && draft.region == "somewhere")
    draft.region = "A1:B9"
    // Until it has a predicate, a new invariant is not part of the table
    draft.table.invariant = TableInvariant(columns: ["a"], predicate: " ")
    draft.commit(to: model, sheet: sheet.id)
    #expect(draft.error == nil && draft.table.invariant != nil)
    #expect(model.workbook.sheets[0].tables == sheet.tables)
    draft.table.tableInvariant = WholeTableInvariant(predicate: "")
    draft.commit(to: model, sheet: sheet.id)
    #expect(draft.error == nil && draft.table.tableInvariant != nil)
    #expect(model.workbook.sheets[0].tables == sheet.tables)
  }

  @Test func findsAssetsWithText() async throws {
    let model = try await self.makeModel(files: [
      "a.csv": Data("x,y\n1,ü\n".utf8), "b.txt": Data([0xff, 0xfe, 0x41]),
      "c.bin": Data([0x41, 0, 0x42]), "d.svg": Data("<svg/>".utf8),
      "e.txt": Data(repeating: 0x41, count: WorkbookModel.maxTextSize + 1), "f": Data()
    ])
    #expect(model.text(ofAsset: "a.csv") == "x,y\n1,ü\n")
    #expect(model.text(ofAsset: "f") == "")
    for name in ["b.txt", "c.bin", "d.svg", "e.txt", "missing.txt"] {
      #expect(model.text(ofAsset: name) == nil)
    }
  }

  @Test func editsTextOfAssets() async throws {
    let model = try await self.makeModel(files: ["a.txt": Data("one\r\n".utf8)])
    try model.setAsset("a.txt", isLocked: true)
    let draft = AssetDraft()
    var entry = try #require(model.workbook.assets["a.txt"])
    #expect(draft.text(of: entry, in: model) == "one\r\n")
    draft.set("one\r\ntwo", of: entry)
    #expect(draft.text(of: entry, in: model) == "one\r\ntwo")
    #expect(model.text(ofAsset: "a.txt") == "one\r\n")
    try draft.commit(to: model)
    entry = try #require(model.workbook.assets["a.txt"])
    #expect(!draft.hasChanges(of: entry) && entry.isLocked)
    #expect(draft.text(of: entry, in: model) == "one\r\ntwo")
    #expect(model.text(ofAsset: "a.txt") == "one\r\ntwo")
    self.undoManager.undo()
    entry = try #require(model.workbook.assets["a.txt"])
    #expect(draft.text(of: entry, in: model) == "one\r\n")
    // What was typed into a file that is deleted meanwhile is dropped
    draft.set("three", of: entry)
    try model.removeAsset(at: "a.txt")
    try draft.commit(to: model)
    #expect(model.workbook.assets["a.txt"] == nil)
  }
}
