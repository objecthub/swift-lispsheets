//
//  WorkbookDocumentTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
import UniformTypeIdentifiers
@testable import LispSheets

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct WorkbookDocumentTests {

  private let a1 = CellPosition(column: 0, row: 0)
  private let b1 = CellPosition(column: 1, row: 0)

  private func makeTrust() throws -> CodeTrust {
    return CodeTrust(defaults: try #require(UserDefaults(suiteName: "test." + UUID().uuidString)))
  }

  /// All files below `root` by their paths
  private func files(_ root: FileWrapper, _ path: String = "") -> [String: FileWrapper] {
    var files: [String: FileWrapper] = [:]
    for (name, wrapper) in root.fileWrappers ?? [:] {
      if wrapper.isDirectory {
        files.merge(self.files(wrapper, path + name + "/")) { first, _ in first }
      } else {
        files[path + name] = wrapper
      }
    }
    return files
  }

  @Test func declaresTheFileType() throws {
    let type = UTType.lispSheetsWorkbook
    #expect(type.isDeclared)
    #expect(type.conforms(to: .package))
    #expect(type.preferredFilenameExtension == "lispsheets")
    #expect(UTType(filenameExtension: "lispsheets", conformingTo: .package) == type)
  }

  @Test func savesAndOpensDocuments() async throws {
    let trust = try self.makeTrust()
    let document = WorkbookDocument(codeTrust: trust)
    document.start()
    let model = try #require(document.model)
    let sheet = try #require(model.workbook.sheets.first?.id)
    try model.setCell("5", at: self.a1, sheet: sheet)
    try model.setCell("=A1 + 1", at: self.b1, sheet: sheet)
    await model.waitUntilIdle()
    let snapshot = try document.makeSnapshot()
    let url = FileManager.default.temporaryDirectory
      .appending(path: UUID().uuidString + ".lispsheets")
    defer {
      try? FileManager.default.removeItem(at: url)
    }
    try WorkbookFiles().write(snapshot, previous: nil)
      .write(to: url, options: .atomic, originalContentsURL: nil)

    func open(_ trust: CodeTrust) throws -> WorkbookModel {
      let document = WorkbookDocument(codeTrust: trust)
      let read = try WorkbookFiles().read(FileWrapper(url: url))
      #expect(read == snapshot)
      document.show(read)
      return try #require(document.model)
    }
    // Saving made the user's own code trusted
    let own = try open(trust)
    #expect(own.isTrusted)
    let foreign = try open(try self.makeTrust())
    #expect(!foreign.isTrusted)
    #expect(foreign.state(of: self.b1, sheet: sheet)?.text == "6")
  }

  @Test func savesNewDocumentsBeforeTheyAreShown() throws {
    let snapshot = try WorkbookDocument(codeTrust: self.makeTrust()).makeSnapshot()
    let root = try WorkbookFiles().write(snapshot, previous: nil)
    #expect(try WorkbookFiles().read(root).workbook.sheets.map(\.name) == ["Sheet1"])
  }

  @Test func savingReusesUnchangedFiles() throws {
    var first = WorkbookSheet(name: "First")
    first.cells[self.a1] = Cell(.value(CellValue(1)))
    var second = WorkbookSheet(name: "Second")
    second.cells[self.a1] = Cell(.value(CellValue(2)))
    var snapshot = WorkbookSnapshot(workbook: Workbook())
    snapshot.workbook.sheets = [first, second]
    let files = WorkbookFiles()
    let old = try files.write(snapshot, previous: nil)
    snapshot.workbook.sheets[1].cells[self.a1] = Cell(.value(CellValue(3)))
    let new = try files.write(snapshot, previous: old)
    let oldFiles = self.files(old)
    let newFiles = self.files(new)
    #expect(Set(oldFiles.keys) == Set(newFiles.keys))
    #expect(newFiles.keys.filter { newFiles[$0] !== oldFiles[$0] } ==
              ["sheets/\(second.id)/sheet.pb"])
    // The last version was not saved, so everything that differs from `old` is written
    snapshot.workbook.sheets[0].cells[self.a1] = Cell(.value(CellValue(4)))
    #expect(try WorkbookFiles().read(try files.write(snapshot, previous: old)) == snapshot)
  }

  /// The new files must contain the assets, which are not part of the snapshot.
  @Test func savingInANewPlaceKeepsAssets() throws {
    var bundle = WorkbookBundle()
    try bundle.update([.manifest], from: Workbook())
    try bundle.setData(Data("x".utf8), of: .asset("Notes/x.txt"))
    let files = WorkbookFiles()
    let snapshot = try files.read(bundle.root)
    #expect(try files.data(ofAsset: "notes/X.txt") == Data("x".utf8))
    let copy = WorkbookFiles()
    #expect(try copy.read(try files.write(snapshot, previous: nil)) == snapshot)
    #expect(try copy.data(ofAsset: "Notes/x.txt") == Data("x".utf8))
    #expect(throws: WorkbookBundle.BundleError.missingPart(.asset("y"))) {
      try files.data(ofAsset: "y")
    }
  }

  @Test func changedParts() throws {
    var old = Workbook()
    old.programs = [WorkbookProgram(name: "Rates")]
    old.sheets = [WorkbookSheet(name: "Data")]
    let sheet = old.sheets[0].id
    #expect(WorkbookBundle.Part.changed(from: old, to: old) == [.manifest])
    var new = old
    new.programs[0].source = "1"
    new.libraries = [WorkbookLibrary(source: "(define-library (a))")]
    new.sheets[0].cells[self.a1] = Cell(.value(CellValue("x")))
    new.sheets[0].initializer.source = "2"
    new.assets.set(AssetCatalog.Entry(name: "x.png"))
    #expect(WorkbookBundle.Part.changed(from: old, to: new) == [
      .manifest, .program(old.programs[0].id), .library(new.libraries[0].id), .sheet(sheet),
      .sheetInitializer(sheet), .asset("x.png"),
    ])
    // The source of the initializer is in a file of its own
    new = old
    new.sheets[0].initializer.source = "2"
    #expect(WorkbookBundle.Part.changed(from: old, to: new) == [
      .manifest, .sheetInitializer(sheet)
    ])
    new.assets.set(AssetCatalog.Entry(name: "x.png"))
    #expect(WorkbookBundle.Part.changed(from: new, to: old).contains(.asset("x.png")))
  }

  @Test func reportsProblems() throws {
    var workbook = Workbook()
    workbook.sheets = [WorkbookSheet(name: "Data")]
    let sheet = workbook.sheets[0].id
    var bundle = WorkbookBundle()
    try bundle.update(WorkbookBundle.Part.all(of: workbook), from: workbook)
    try bundle.setData(Data("{".utf8), of: .sheet(sheet))
    let files = WorkbookFiles()
    let document = WorkbookDocument(codeTrust: try self.makeTrust())
    document.show(try files.read(bundle.root))
    #expect(document.problems.map(\.part) == [.sheet(sheet)])
    // The damaged file is kept
    let root = try files.write(document.makeSnapshot(), previous: nil)
    #expect(try WorkbookBundle(root).data(of: .sheet(sheet)) == Data("{".utf8))
  }

  /// The user sees the reason, and the file is not replaced.
  @Test func unreadableDocumentsAreNotReplaced() throws {
    let empty = FileWrapper(directoryWithFileWrappers: [:])
    let document = WorkbookDocument(codeTrust: try self.makeTrust())
    document.show(try WorkbookFiles().open(empty))
    document.start()
    #expect(document.model == nil && document.failure == .notAWorkbook)
    #expect(throws: WorkbookBundle.BundleError.notAWorkbook) {
      try document.makeSnapshot()
    }
  }

  @Test func openWorkbooksStayWhenTheFileBecomesUnreadable() throws {
    let document = WorkbookDocument(codeTrust: try self.makeTrust())
    document.start()
    let workbook = try #require(document.model).workbook
    document.show(WorkbookSnapshot(workbook: Workbook(), failure: .damaged("x")))
    #expect(document.model?.workbook == workbook)
    #expect(try document.makeSnapshot().workbook == workbook)
    let newer = WorkbookBundle.BundleError.newerFormat(version: 99, generator: nil)
    document.show(WorkbookSnapshot(workbook: Workbook(), failure: newer))
    #expect(throws: newer) {
      try document.makeSnapshot()
    }
    document.show(WorkbookSnapshot(workbook: workbook))
    #expect(document.failure == nil)
  }
}
