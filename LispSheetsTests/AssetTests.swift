//
//  AssetTests.swift
//  LispSheetsTests
//

import Foundation
import LispKitCS
import Testing
@testable import LispSheets

/// Tests of managing the assets of a workbook
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct AssetTests {

  private let undoManager = UndoManager()

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  private func file(_ path: String, _ text: String = "abc") -> ImportedFile {
    return ImportedFile(path: path, data: Data(text.utf8))
  }

  /// The files are not locked, so that programs can change them.
  private func makeModel(_ cells: [String: String] = [:],
                         initializer: String = "",
                         files: [ImportedFile] = []) async throws -> WorkbookModel {
    var workbook = Workbook()
    var sheet = WorkbookSheet(name: "Data")
    sheet.initializer.syntax = .lispkit
    sheet.initializer.source = initializer
    for (pos, input) in cells {
      sheet.cells[try self.position(pos)] = Cell(try CellContent(input: input))
    }
    workbook.sheets = [sheet]
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    for name in try model.addAssets(files) where model.workbook.assets[name] != nil {
      try model.setAsset(name, isLocked: false)
    }
    model.undoManager = self.undoManager
    await model.waitUntilIdle()
    return model
  }

  private func input(_ name: String, _ model: WorkbookModel) throws -> String? {
    return model.workbook.sheets[0].cells[try self.position(name)]?.content?.input
  }

  private func text(_ name: String, _ model: WorkbookModel) throws -> String? {
    let state = model.state(of: try self.position(name), sheet: model.workbook.sheets[0].id)
    return state?.error == nil ? state?.text : nil
  }

  private func undo(_ model: WorkbookModel) async {
    self.undoManager.undo()
    await model.waitUntilIdle()
  }

  /// Makes a change that is an undo step of its own. Otherwise, all changes are one step until the
  /// run loop of the app gets the next event.
  private func step(_ change: () throws -> Void) rethrows {
    self.undoManager.groupsByEvent = false
    self.undoManager.beginUndoGrouping()
    defer {
      self.undoManager.endUndoGrouping()
    }
    try change()
  }

  /// Does the same for changes that programs make later. `change` has to wait for them.
  private func asyncStep<Result>(_ change: () async throws -> Result) async rethrows -> Result {
    self.undoManager.groupsByEvent = false
    self.undoManager.beginUndoGrouping()
    defer {
      self.undoManager.endUndoGrouping()
    }
    return try await change()
  }

  private static let read = "=utf8->string(read-asset(\"a.txt\"))"

  // MARK: - Folders

  @Test func catalogHasFolders() {
    var catalog = AssetCatalog()
    catalog.set(AssetCatalog.Entry(name: "Images/Icons/a.png"))
    catalog.set(AssetCatalog.Entry(name: "images/b10.png"))
    catalog.set(AssetCatalog.Entry(name: "Images/b9.png"))
    catalog.set(AssetCatalog.Entry(name: "a.txt"))
    catalog.addFolder("Data")
    #expect(catalog.folders == ["Data", "Images", "Images/Icons"])
    #expect(catalog.emptyFolders == ["Data"])
    #expect(catalog.tree.map(\.name) == ["Data", "Images", "a.txt"])
    #expect(catalog.tree[1].children?.map(\.name) == ["Icons", "b9.png", "b10.png"])
    #expect(catalog.contains("images/icons") && !catalog.contains("Image"))
    #expect(catalog.entries(at: "Images").count == 3)
    #expect(catalog.file(blocking: "A.txt/b/c")?.name == "a.txt")
    #expect(catalog.file(blocking: "a.txt") == nil)
    // Folders stay when they are empty
    catalog.remove("Images/Icons/a.png")
    #expect(catalog.emptyFolders == ["Data", "Images/Icons"])
    catalog.removeAll(at: "Images")
    #expect(catalog.folders == ["Data"])
    #expect(catalog.entries.map(\.name) == ["a.txt"])
  }

  @Test func emptyFoldersAreSaved() async throws {
    let trust = CodeTrust(defaults: try #require(UserDefaults(suiteName: "test." +
                                                                UUID().uuidString)))
    let document = WorkbookDocument(codeTrust: trust)
    document.start()
    let model = try #require(document.model)
    try model.addAssetFolder("Images/Icons")
    try model.addAssets([self.file("Data/a.txt")])
    try model.removeAsset(at: "Data/a.txt")
    let files = WorkbookFiles()
    let root = try files.write(try document.makeSnapshot(), previous: nil)
    let workbook = try WorkbookFiles().read(root).workbook
    #expect(workbook.assets.folders == ["Data", "Images", "Images/Icons"])
    #expect(workbook == model.workbook.withoutDigests)
  }

  @Test func addsFoldersFromDisk() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let manager = FileManager.default
    try manager.createDirectory(at: folder.appending(path: "Files/Empty"),
                                withIntermediateDirectories: true)
    defer {
      try? manager.removeItem(at: folder)
    }
    try Data("1".utf8).write(to: folder.appending(path: "Files/a.txt"))
    try Data("2".utf8).write(to: folder.appending(path: "Files/.hidden"))
    let files = try ImportedFile.read([folder.appending(path: "Files")])
    let model = try await self.makeModel(files: files)
    #expect(model.workbook.assets.folders == ["Files", "Files/Empty"])
    #expect(model.workbook.assets.entries.map(\.name) == ["Files/a.txt"])
  }

  // MARK: - Adding, replacing and deleting

  @Test func addingChoosesUnusedNames() async throws {
    let model = try await self.makeModel(files: [self.file("a.txt"), self.file("Folder/b.txt")])
    #expect(try model.addAssets([self.file("a.txt")]) == ["a.txt"])
    #expect(!self.undoManager.canUndo)
    #expect(try model.addAssets([self.file("A.txt", "x"), self.file("folder", "x")]) ==
              ["A2.txt", "folder2"])
    #expect(try model.addAssets([self.file("b.txt", "x")], toFolder: "Folder") ==
              ["Folder/b2.txt"])
    #expect(throws: WorkbookModel.ModelError.assetIsNoFolder("a.txt")) {
      try model.addAssets([self.file("a.txt/b.txt")])
    }
    #expect(throws: WorkbookModel.ModelError.duplicateAsset("folder")) {
      try model.addAssetFolder("folder")
    }
    #expect(throws: WorkbookBundle.BundleError.self) {
      try model.addAssets([self.file(".hidden")])
    }
  }

  @Test func formulasFollowReplacedAndDeletedAssets() async throws {
    let model = try await self.makeModel(["A1": AssetTests.read], files: [self.file("a.txt")])
    #expect(try self.text("A1", model) == "abc")
    try self.step {
      try model.replaceAsset("a.txt", with: Data("def".utf8))
    }
    await model.waitUntilIdle()
    #expect(try self.text("A1", model) == "def")
    try self.step {
      try model.removeAsset(at: "a.txt")
    }
    await model.waitUntilIdle()
    #expect(try self.text("A1", model) == nil)
    await self.undo(model)
    #expect(try self.text("A1", model) == "def")
    await self.undo(model)
    #expect(try self.text("A1", model) == "abc")
    #expect(!self.undoManager.canUndo)
  }

  // MARK: - Renaming and moving

  @Test func renamingChangesFormulasAndTables() async throws {
    let initializer = "(define (name) \"A.txt\")"
    let model = try await self.makeModel(
      ["A1": AssetTests.read, "A2": "@=(utf8->string (read-asset \"A.TXT\"))",
       "A3": "=string-append(\"a.txt\", \"\")", "A4": "=sum(self.sales.n)", "A5": "'\"a.txt\""],
      initializer: initializer, files: [self.file("a.txt")])
    let sheet = model.workbook.sheets[0].id
    try self.step {
      try model.importTable(from: Data("n\n1\n2\n".utf8), fileName: "sales.csv", toSheet: sheet)
    }
    let table = try #require(model.workbook.sheets[0].tables.first?.id)
    await model.waitUntilIdle()
    let original = model.workbook
    var uses: [NameUse] = []
    try self.step {
      uses = try model.moveAsset(at: "a.txt", to: "Texts/b.md")
    }
    await model.waitUntilIdle()
    #expect(self.undoManager.undoActionName == "Move File")
    #expect(try self.input("A1", model) == "=utf8->string(read-asset(\"Texts/b.md\"))")
    #expect(try self.input("A2", model) == "@=(utf8->string (read-asset \"Texts/b.md\"))")
    #expect(try self.text("A1", model) == "abc")
    #expect(try self.text("A2", model) == "abc")
    // Only the user can know what these mean
    #expect(uses == [.cell(sheet, try self.position("A3")), .code(.sheetInitializer(sheet))])
    #expect(model.workbook.sheets[0].initializer.source == initializer)
    #expect(model.needsRun)
    await self.undo(model)
    #expect(model.workbook == original)
    #expect(try self.text("A1", model) == "abc")

    // The table stays a CSV table even if the extension changes
    try self.step {
      try model.moveAsset(at: "sales.csv", to: "sales.txt")
    }
    await model.waitUntilIdle()
    #expect(self.undoManager.undoActionName == "Rename File")
    #expect(model.workbook.sheets[0].tables[0].source == .csv(asset: "sales.txt"))
    #expect(model.tableState(table).content?.rowCount == 2)
    #expect(try self.text("A4", model) == "3")
    #expect(model.uses(ofAssets: ["sales.txt"]) == [.table(sheet, table)])
  }

  @Test func foldersCanBeRenamedAndMoved() async throws {
    let model = try await self.makeModel(
      ["A1": "=utf8->string(read-asset(\"Texts/a.txt\"))"],
      files: [self.file("Texts/a.txt"), ImportedFile(path: "Texts/Empty", data: nil),
              ImportedFile(path: "Other", data: nil), self.file("file")])
    let original = model.workbook
    #expect(try model.moveAsset(at: "Texts", to: "Other/New").isEmpty)
    await model.waitUntilIdle()
    #expect(model.workbook.assets.folders == ["Other", "Other/New", "Other/New/Empty"])
    #expect(try self.input("A1", model) == "=utf8->string(read-asset(\"Other/New/a.txt\"))")
    #expect(try self.text("A1", model) == "abc")
    #expect(throws: WorkbookModel.ModelError.folderInItself) {
      try model.moveAsset(at: "Other", to: "Other/New/Other")
    }
    #expect(throws: WorkbookModel.ModelError.duplicateAsset("Other")) {
      try model.moveAsset(at: "Other/New", to: "Other")
    }
    #expect(throws: WorkbookModel.ModelError.assetIsNoFolder("file")) {
      try model.moveAsset(at: "Other/New", to: "file/New")
    }
    #expect(throws: WorkbookModel.ModelError.unknownAsset("Texts")) {
      try model.moveAsset(at: "Texts", to: "X")
    }
    await self.undo(model)
    #expect(model.workbook == original)
    // The names stay valid if only the case changes, but formulas get the new one, too
    #expect(try model.moveAsset(at: "Texts", to: "TEXTS").isEmpty)
    await model.waitUntilIdle()
    #expect(try self.input("A1", model) == "=utf8->string(read-asset(\"TEXTS/a.txt\"))")
    #expect(try self.text("A1", model) == "abc")
  }

  @Test func duplicatesFilesAndFolders() async throws {
    let model = try await self.makeModel(
      files: [self.file("v1.2/a.txt"), self.file("v1.2/In/b.txt", "x"),
              ImportedFile(path: "v1.2/Empty", data: nil)])
    let original = model.workbook
    #expect(try model.duplicateAsset(at: "v1.2/a.txt") == "v1.2/a2.txt")
    #expect(try model.assets.data(ofAsset: "v1.2/a2.txt") == Data("abc".utf8))
    #expect(self.undoManager.undoActionName == "Duplicate File")
    await self.undo(model)
    #expect(model.workbook == original)
    #expect(try model.duplicateAsset(at: "v1.2") == "v1.22")
    #expect(model.workbook.assets.folders ==
              ["v1.2", "v1.2/Empty", "v1.2/In", "v1.22", "v1.22/Empty", "v1.22/In"])
    #expect(try model.assets.data(ofAsset: "v1.22/In/b.txt") == Data("x".utf8))
    #expect(throws: WorkbookModel.ModelError.unknownAsset("x")) {
      try model.duplicateAsset(at: "x")
    }
  }

  @Test func insertsImagesOfAssets() async throws {
    let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJ" +
                                  "AAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
    let model = try await self.makeModel(
      files: [ImportedFile(path: "Images/a.png", data: png), self.file("a.txt")])
    let sheet = model.workbook.sheets[0].id
    let pos = try self.position("B2")
    try model.insertImage(ofAsset: "Images/a.png", at: pos, sheet: sheet)
    await model.waitUntilIdle()
    #expect(try self.input("B2", model) == "=image-asset(\"Images/a.png\")")
    #expect(model.state(of: pos, sheet: sheet)?.error == nil)
    #expect(throws: WorkbookModel.ModelError.noImages) {
      try model.insertImage(ofAsset: "a.txt", at: pos, sheet: sheet)
    }
    await self.undo(model)
    #expect(try self.input("B2", model) == nil)
  }

  @Test func findsNamesInQuotes() {
    let keys: Set<String> = [AssetCatalog.key("Images/a.png"), AssetCatalog.key("x\"y.txt")]
    let isMentioned = { AssetReference.isMentioned(keys, in: $0) }
    #expect(isMentioned("(load-it \"images/A.png\")"))
    #expect(isMentioned("(list #\\\" \"Images/a.png\")"))
    #expect(isMentioned("(f \"x\\\"y.txt\")"))
    #expect(!isMentioned("(f \"a.png\" Images/a.png)"))
    #expect(!isMentioned(nil))
  }

  // MARK: - Locking

  @Test func locksAreSaved() async throws {
    let model = try await self.makeModel(["A1": AssetTests.read],
                                         initializer: "(define (name) \"a.txt\")",
                                         files: [self.file("a.txt"), self.file("Folder/b.txt")])
    // The files were added after the programs had been started
    try await model.runPrograms()
    await model.waitUntilIdle()
    try self.step {
      try model.setAsset("Folder/B.txt", isLocked: true)
    }
    try self.step {
      try model.setAsset("a.txt", isLocked: true)
    }
    #expect(self.undoManager.undoActionName == "Lock File")
    // The data is the same
    #expect(!model.needsRun)
    await self.undo(model)
    #expect(model.workbook.assets["a.txt"]?.isLocked == false)
    // Users can change locked assets, which stay locked
    try self.step {
      try model.replaceAsset("Folder/b.txt", with: Data("new".utf8))
      try model.moveAsset(at: "Folder", to: "Other")
    }
    #expect(model.workbook.assets["Other/b.txt"]?.isLocked == true)
    let snapshot = WorkbookSnapshot(workbook: model.workbook, newAssets: model.newAssets)
    let root = try WorkbookFiles().write(snapshot, previous: nil)
    let workbook = try WorkbookFiles().read(root).workbook
    #expect(workbook == model.workbook.withoutDigests)
    #expect(workbook.assets.entries.filter(\.isLocked).map(\.name) == ["Other/b.txt"])
  }

  @Test(arguments: ["(write-asset! \"a.txt\" \"x\")", "(delete-asset! \"A.txt\")",
                    "(write (quote x) (open-output-file (asset-path \"a.txt\")))"])
  func programsCannotChangeLockedAssets(_ body: String) async throws {
    let model = try await self.makeModel(["A1": AssetTests.read], initializer: self.command(body),
                                         files: [self.file("a.txt")])
    try model.setAsset("a.txt", isLocked: true)
    let original = model.workbook
    try await self.runCommand(model)
    #expect(model.commandError != nil)
    #expect(model.workbook == original)
    #expect(try self.text("A1", model) == "abc")
  }

  @Test func changedCopiesOfLockedAssetsAreIgnored() async throws {
    // A program can replace the file, but this has no effect on the asset
    let model = try await self.makeModel(initializer: self.command("""
      (define path (asset-path "a.txt"))
      (delete-file path)
      (call-with-output-file path (lambda (port) (write-string "new" port)))
      (cell-set! #f "A1" (utf8->string (read-asset "a.txt")))
      """), files: [self.file("a.txt")])
    try model.setAsset("a.txt", isLocked: true)
    try await self.runCommand(model)
    #expect(model.commandError == nil)
    #expect(try self.input("A1", model) == "abc")
    #expect(try model.assets.data(ofAsset: "a.txt") == Data("abc".utf8))
  }

  @Test func consoleNamesLockedLiveFiles() async throws {
    let model = try await self.makeModel(initializer: self.command("""
      (live-asset-path "a.txt") (live-asset-path "A.txt") (write-string "end")
      """), files: [self.file("a.txt")])
    try model.setAsset("a.txt", isLocked: true)
    try await self.runCommand(model)
    #expect(model.commandError == nil)
    let output = model.console.output
    #expect(output.components(separatedBy: "Unlock the asset").count == 2)
    #expect(output.hasSuffix("end"))
  }

  // MARK: - Writing

  private func command(_ body: String) -> String {
    return "(import (lispkit sqlite)) (add-command! \"Test\" (lambda () \(body)))"
  }

  /// Runs the first command as an undo step of its own.
  private func runCommand(_ model: WorkbookModel) async throws {
    #expect(model.outcome.sheets.values.compactMap(\.error) == [])
    let command = try #require(model.commands.first)
    try await self.run(command, model)
  }

  /// See `step`: on macOS, the run loop does not separate the changes of a test.
  private func run(_ command: WorkbookCommand, _ model: WorkbookModel) async throws {
    try await self.asyncStep {
      try await model.runCommand(command, sheet: model.workbook.sheets[0].id)
      await model.waitUntilIdle()
    }
  }

  private func string(_ asset: String, _ model: WorkbookModel) -> String? {
    return (try? model.assets.data(ofAsset: asset)).map { String(decoding: $0, as: UTF8.self) }
  }

  @Test func programsWriteAssets() async throws {
    let model = try await self.makeModel(["A1": AssetTests.read], initializer: self.command("""
      (write-asset! "A.txt" "Zürich")
      (write-asset! "Export/Data/b.bin" (bytevector 1 2 3))
      (delete-asset! "Old/c.txt")
      (cell-set! #f "B1" (cell-ref #f 0 0))
      (cell-set! #f "B2" (asset-names))
      (cell-set! #f "B3" (asset-exists? "old/c.txt"))
      """), files: [self.file("a.txt"), self.file("Old/c.txt")])
    // The files were added after the programs had been started
    try await model.runPrograms()
    await model.waitUntilIdle()
    let original = model.workbook
    try await self.runCommand(model)
    #expect(model.commandError == nil)
    // The program sees what it has written
    #expect(try self.input("B1", model) == "Zürich")
    #expect(try self.input("B2", model) == "@(\"a.txt\" \"Export/Data/b.bin\")")
    #expect(try self.text("A1", model) == "Zürich")
    #expect(model.workbook.assets.entries.map(\.name) == ["a.txt", "Export/Data/b.bin"])
    #expect(model.workbook.assets.folders == ["Export", "Export/Data", "Old"])
    #expect(try model.assets.data(ofAsset: "Export/Data/b.bin") == Data([1, 2, 3]))
    // The program knows that it has changed the asset
    #expect(!model.needsRun)
    let written = model.workbook
    await self.undo(model)
    #expect(model.workbook == original)
    #expect(try self.text("A1", model) == "abc")
    #expect(self.string("Old/c.txt", model) == "abc")
    self.undoManager.redo()
    await model.waitUntilIdle()
    #expect(model.workbook == written)
    #expect(try self.text("A1", model) == "Zürich")
  }

  @Test func writtenAssetsAreSaved() async throws {
    let model = try await self.makeModel(initializer: self.command("""
      (write-asset! "Export/a.txt" "new")
      """))
    try await self.runCommand(model)
    let snapshot = WorkbookSnapshot(workbook: model.workbook, newAssets: model.newAssets)
    let files = WorkbookFiles()
    _ = try files.read(try WorkbookFiles().write(snapshot, previous: nil))
    #expect(try files.data(ofAsset: "Export/a.txt") == Data("new".utf8))
  }

  @Test func failedProgramsWriteNoAssets() async throws {
    let model = try await self.makeModel(["A1": AssetTests.read], initializer: self.command("""
      (write-asset! "a.txt" "new")
      (write-asset! "b.txt" "new")
      (cell-ref #f 0 0)
      (call-with-output-file (asset-path "c.txt") (lambda (port) (write-string "new" port)))
      (error "failed")
      """), files: [self.file("a.txt")])
    let original = model.workbook
    try await self.runCommand(model)
    #expect(model.commandError?.message.contains("failed") == true)
    #expect(model.workbook == original)
    #expect(try self.text("A1", model) == "abc")
    #expect(self.string("a.txt", model) == "abc")
  }

  @Test(arguments: ["(write-asset! \"../a.txt\" \"x\")", "(write-asset! \"a.txt/b.txt\" \"x\")",
                    "(write-asset! \"Folder\" \"x\")", "(write-asset! \"b.txt\" 1)",
                    "(delete-asset! \"b.txt\")", "(delete-asset! \"Folder\")",
                    "(asset-path \".hidden\")", "(asset-path \"Folder\")"])
  func rejectsWrongAssets(_ body: String) async throws {
    let model = try await self.makeModel(
      initializer: self.command(body),
      files: [self.file("a.txt"), ImportedFile(path: "Folder", data: nil)])
    let original = model.workbook
    try await self.runCommand(model)
    #expect(model.commandError != nil)
    #expect(model.workbook == original)
  }

  @Test func formulasAndInitializersCannotWriteAssets() async throws {
    let model = try await self.makeModel(
      ["A1": "@=(write-asset! \"a.txt\" \"x\")", "A2": "@=(delete-asset! \"a.txt\")",
       "A3": "@=(asset-path \"b.txt\")",
       "A4": "@=(call-with-output-file (asset-path \"a.txt\") (lambda (p) (write 1 p)))",
       "A5": "@=(call-with-input-file (asset-path \"a.txt\") read-line)"],
      initializer: "(write-asset! \"a.txt\" \"x\")", files: [self.file("a.txt")])
    let sheet = model.workbook.sheets[0].id
    #expect(model.outcome.sheets[sheet]?.error != nil)
    for name in ["A1", "A2", "A3", "A4"] {
      #expect(model.state(of: try self.position(name), sheet: sheet)?.error != nil)
    }
    #expect(try self.text("A5", model) == "abc")
    #expect(self.string("a.txt", model) == "abc")
    // Formulas get a new copy when the asset changes
    try model.replaceAsset("a.txt", with: Data("def".utf8))
    await model.waitUntilIdle()
    #expect(try self.text("A5", model) == "def")
    try model.moveAsset(at: "a.txt", to: "c.txt")
    await model.waitUntilIdle()
    #expect(try self.input("A5", model) ==
              "@=(call-with-input-file (asset-path \"c.txt\") read-line)")
    #expect(try self.text("A5", model) == "def")
  }

  @Test func programsWithCodeHaveToRunAgain() async throws {
    let model = try await self.makeModel(initializer: self.command("""
      (write-asset! "tools.scm" "(define x 1)")
      """))
    try await self.runCommand(model)
    #expect(model.needsRun)
  }

  // MARK: - Files

  @Test func changedFilesBecomeAssets() async throws {
    let model = try await self.makeModel(["A1": AssetTests.read], initializer: self.command("""
      (define (write-file name text)
        (call-with-output-file (asset-path name) (lambda (port) (write-string text port))))
      (write-file "a.txt" "first")
      (cell-set! #f "B1" (cell-ref #f 0 0))
      (cell-set! #f "B2" (equal? (asset-path "a.txt") (asset-path "A.TXT")))
      (write-file "Export/b.txt" "new")
      (cell-set! #f "B3" (utf8->string (read-asset "Export/b.txt")))
      (asset-path "c.txt")
      (asset-path "d.txt")
      (write-file "e.txt" "file")
      (write-asset! "e.txt" "asset")
      (cell-set! #f "B4" (call-with-input-file (asset-path "e.txt") read-line))
      (write-file "a.txt" "second")
      """), files: [self.file("a.txt"), self.file("c.txt")])
    let original = model.workbook
    let entry = original.assets["c.txt"]
    try await self.runCommand(model)
    #expect(model.commandError == nil)
    #expect(try self.input("B1", model) == "first")
    #expect(try self.input("B2", model) == "true")
    #expect(try self.input("B3", model) == "new")
    #expect(try self.input("B4", model) == "asset")
    #expect(self.string("a.txt", model) == "second")
    #expect(try self.text("A1", model) == "second")
    // Files that the program has not changed or created have no effect
    #expect(model.workbook.assets.entries.map(\.name) ==
              ["a.txt", "c.txt", "e.txt", "Export/b.txt"])
    #expect(model.workbook.assets["c.txt"] == entry)
    await self.undo(model)
    #expect(model.workbook == original)
    #expect(try self.text("A1", model) == "abc")
  }

  /// The program does not close the database, so with a write-ahead log, the changes are not in the
  /// main file.
  @Test(arguments: ["DELETE", "WAL"])
  func changedDatabasesBecomeAssets(_ mode: String) async throws {
    let model = try await self.makeModel(["A1": "=sum(self.items.n)"], initializer: """
      (import (lispkit sqlite))
      (define (run db sql)
        (process-statement (prepare-statement db sql)))
      (define db #f)
      (add-command! "Create" (lambda ()
        (set! db (open-database (asset-path "Shop.sqlite")))
        (run db "PRAGMA journal_mode=\(mode)")
        (run db "CREATE TABLE items (n INTEGER)")
        (run db "INSERT INTO items VALUES (1), (2)")))
      (add-command! "Insert" (lambda ()
        (set! db (open-database (asset-path "Shop.sqlite")))
        (run db "INSERT INTO items VALUES (4)")
        (cell-set! #f "B1" (cell-ref #f 0 0))))
      """)
    let sheet = model.workbook.sheets[0].id
    try await self.runCommand(model)
    #expect(model.commandError == nil)
    let data = try model.assets.data(ofAsset: "Shop.sqlite")
    #expect(try DatabaseReader(data).rows(ofTable: "items").rows.count == 2)
    #expect(model.workbook.assets.entries.map(\.name) == ["Shop.sqlite"])
    try self.step {
      try model.addTable(TableDefinition(name: "items", source: .sqliteTable(asset: "Shop.sqlite",
                                                                            table: "items")),
                         toSheet: sheet)
    }
    await model.waitUntilIdle()
    #expect(try self.text("A1", model) == "3")
    try await self.run(try #require(model.commands.last), model)
    #expect(model.commandError == nil)
    // The program can also read the table with its changes
    #expect(try self.input("B1", model) == "7")
    #expect(try self.text("A1", model) == "7")
    await self.undo(model)
    #expect(try self.text("A1", model) == "3")
  }

  // MARK: - Live files

  /// A workbook that opens its database once. The first command inserts a record, the second one
  /// inserts one and fails.
  private static let liveInitializer = """
    (import (lispkit sqlite))
    (define db (open-database (live-asset-path "Shop.sqlite")))
    (define (run sql)
      (process-statement (prepare-statement db sql)))
    (define (insert n)
      (run (string-append "INSERT INTO items VALUES (" (number->string n) ")")))
    (run "CREATE TABLE IF NOT EXISTS items (n INTEGER)")
    (add-command! "Insert" (lambda () (insert 1)))
    (add-command! "Fail" (lambda ()
      (insert 10)
      (cell-set! #f "B1" "x")
      (error "failed")))
    (add-command! "Read" (lambda ()
      (insert 100)
      (cell-set! #f "B2" (cell-ref #f 0 0))))
    (add-command! "Begin" (lambda ()
      (run "BEGIN EXCLUSIVE")
      (insert 1000)))
    (add-command! "Commit" (lambda () (run "COMMIT")))
    """

  private func total(_ data: Data) throws -> Int {
    return try DatabaseReader(data).rows(ofTable: "items").rows.reduce(0) { sum, row in
      if case .integer(let n) = row[0] {
        return sum + n
      }
      return sum
    }
  }

  private func makeLiveModel() async throws -> WorkbookModel {
    // The initializer changes a live file, which is an undo step
    let model = try await self.asyncStep {
      try await self.makeModel(["A1": "=sum(self.items.n)"],
                               initializer: AssetTests.liveInitializer)
    }
    #expect(model.outcome.sheets.values.compactMap(\.error) == [])
    #expect(model.workbook.assets.entries.map(\.name) == ["Shop.sqlite"])
    try self.step {
      try model.addTable(TableDefinition(name: "items", source: .sqliteTable(asset: "Shop.sqlite",
                                                                            table: "items")),
                         toSheet: model.workbook.sheets[0].id)
    }
    await model.waitUntilIdle()
    return model
  }

  @Test func liveFilesStayBetweenCommands() async throws {
    let model = try await self.makeLiveModel()
    let original = model.workbook
    try await self.run(model.commands[0], model)
    #expect(model.commandError == nil)
    #expect(try self.text("A1", model) == "1")
    #expect(self.undoManager.undoActionName == "Insert")
    // Undo does not change the database
    await self.undo(model)
    #expect(model.workbook == original)
    #expect(try self.text("A1", model) == "1")
    // The database keeps the changes of a program that fails, but the sheet does not
    try await self.run(model.commands[1], model)
    #expect(model.commandError?.message.contains("failed") == true)
    #expect(try self.input("B1", model) == nil)
    #expect(try self.text("A1", model) == "11")
    #expect(self.undoManager.undoActionName == "Fail")
    try await self.run(model.commands[2], model)
    #expect(try self.input("B2", model) == "111")
    await self.undo(model)
    #expect(try self.input("B2", model) == nil)
    #expect(try self.text("A1", model) == "111")
    // The next run of the programs starts with the current content
    try await model.runPrograms()
    await model.waitUntilIdle()
    #expect(try self.text("A1", model) == "111")
    try await self.run(model.commands[0], model)
    #expect(try self.text("A1", model) == "112")
    #expect(try self.total(model.assets.data(ofAsset: "Shop.sqlite")) == 112)
  }

  @Test func liveFilesAreSaved() async throws {
    let trust = CodeTrust(defaults: try #require(UserDefaults(suiteName: "test." +
                                                                UUID().uuidString)))
    let document = WorkbookDocument(codeTrust: trust)
    document.start()
    let model = try #require(document.model)
    model.undoManager = self.undoManager
    var sheet = WorkbookSheet(name: "Data")
    sheet.initializer.syntax = .lispkit
    sheet.initializer.source = AssetTests.liveInitializer
    try await self.asyncStep {
      try model.addSheet(sheet)
      await model.waitUntilIdle()
    }
    #expect(model.outcome.sheets[sheet.id]?.error == nil)
    let files = WorkbookFiles()
    var root: FileWrapper? = nil
    for count in 1...3 {
      try await self.run(try #require(model.commands.first), model)
      root = try files.write(try document.makeSnapshot(), previous: root)
      let other = WorkbookFiles()
      let workbook = try other.read(try #require(root)).workbook
      #expect(workbook == model.workbook.withoutDigests)
      #expect(try self.total(other.data(ofAsset: "Shop.sqlite")) == count)
    }
    // Undoing something else must not bring back an older database
    while self.undoManager.canUndo && model.workbook[sheet: sheet.id] != nil {
      await self.undo(model)
      #expect(try self.total(model.assets.data(ofAsset: "Shop.sqlite")) == 3)
    }
    root = try files.write(try document.makeSnapshot(), previous: root)
    #expect(try self.total(files.data(ofAsset: "Shop.sqlite")) == 3)
  }

  @Test func openTransactionsAreReported() async throws {
    let model = try await self.makeLiveModel()
    model.saveLiveAssets()
    let saved = model.workbook.assets
    try await self.run(model.commands[0], model)
    // Now the database is locked, so even the first change cannot be read
    try await self.run(model.commands[3], model)
    #expect(model.commandError == nil)
    model.saveLiveAssets()
    #expect(model.commandError?.asset == "Shop.sqlite")
    #expect(model.workbook.assets == saved)
    #expect(throws: WorkbookModel.ModelError.self) {
      try model.setAsset("Shop.sqlite", isLocked: true)
    }
    #expect(!model.needsRun)
    // The next command is an undo step, so the system saves the document again
    try await self.run(model.commands[4], model)
    #expect(model.commandError == nil)
    #expect(self.undoManager.undoActionName == "Commit")
    model.saveLiveAssets()
    #expect(model.commandError == nil)
    #expect(model.workbook.assets != saved)
    #expect(try self.total(model.assets.data(ofAsset: "Shop.sqlite")) == 1001)
    #expect(try self.text("A1", model) == "1001")
  }

  @Test func lockingEndsLiveFiles() async throws {
    let model = try await self.makeLiveModel()
    try await self.run(model.commands[0], model)
    try self.step {
      try model.setAsset("Shop.sqlite", isLocked: true)
    }
    await model.waitUntilIdle()
    #expect(model.needsRun)
    // The program still has the old file
    try await self.run(model.commands[0], model)
    #expect(try self.text("A1", model) == "1")
    #expect(try self.total(model.assets.data(ofAsset: "Shop.sqlite")) == 1)
    // Now it gets a file that is only for reading
    try await model.runPrograms()
    await model.waitUntilIdle()
    #expect(model.outcome.sheets.values.compactMap(\.error) == [])
    try await self.run(model.commands[0], model)
    #expect(model.commandError != nil)
    #expect(try self.total(model.assets.data(ofAsset: "Shop.sqlite")) == 1)
  }

  @Test func replacingEndsLiveFiles() async throws {
    let model = try await self.makeLiveModel()
    try await self.run(model.commands[0], model)
    let empty = try await self.makeLiveModel().assets.data(ofAsset: "Shop.sqlite")
    try self.step {
      try model.replaceAsset("Shop.sqlite", with: empty)
    }
    await model.waitUntilIdle()
    #expect(try self.total(model.assets.data(ofAsset: "Shop.sqlite")) == 0)
    #expect(model.needsRun)
    // Undo restores what the live file contained
    await self.undo(model)
    #expect(try self.total(model.assets.data(ofAsset: "Shop.sqlite")) == 1)
    #expect(try self.text("A1", model) == "1")
  }

  @Test(arguments: ["(live-asset-path \"a.txt\") (write-asset! \"a.txt\" \"x\")",
                    "(live-asset-path \"a.txt\") (delete-asset! \"a.txt\")",
                    "(write-asset! \"a.txt\" \"x\") (live-asset-path \"a.txt\")",
                    "(asset-path \"a.txt\") (live-asset-path \"a.txt\")",
                    "(live-asset-path \"a.txt/b.txt\")"])
  func liveFilesExcludeOtherChanges(_ body: String) async throws {
    let model = try await self.makeModel(initializer: self.command(body),
                                         files: [self.file("a.txt")])
    try await self.runCommand(model)
    #expect(model.commandError != nil)
    #expect(self.string("a.txt", model) == "abc")
  }

  @Test func allCodeReadsLiveFiles() async throws {
    let model = try await self.makeModel(
      ["A1": AssetTests.read, "A2": "@=(live-asset-path \"a.txt\")",
       "A3": "@=(call-with-input-file (asset-path \"a.txt\") read-line)"],
      initializer: self.command("""
        (call-with-output-file (live-asset-path "a.txt")
          (lambda (port) (write-string "new" port)))
        (cell-set! #f "B1" (equal? (asset-path "a.txt") (live-asset-path "a.txt")))
        (cell-set! #f "B2" (utf8->string (read-asset "a.txt")))
        (cell-set! #f "B3" (cell-ref #f 0 0))
        """), files: [self.file("a.txt")])
    let sheet = model.workbook.sheets[0].id
    #expect(model.state(of: try self.position("A2"), sheet: sheet)?.error != nil)
    #expect(try self.text("A3", model) == "abc")
    try await self.runCommand(model)
    #expect(model.commandError == nil)
    #expect(try self.input("B1", model) == "true")
    #expect(try self.input("B2", model) == "new")
    #expect(try self.input("B3", model) == "new")
    #expect(try self.text("A1", model) == "new")
    #expect(try self.text("A3", model) == "new")
  }
}
