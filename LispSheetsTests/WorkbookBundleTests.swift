//
//  WorkbookBundleTests.swift
//  LispSheetsTests
//

import Foundation
import LispKitCS
import Testing
@testable import LispSheets

/// Tests of reading and writing workbook documents
@MainActor
struct WorkbookBundleTests {

  private struct Assets: AssetStore {
    var data: [String: Data] = [:]

    nonisolated func data(ofAsset name: String) throws -> Data {
      return try #require(self.data[name])
    }
  }

  private static let assets = Assets(data: [
    "Orders.csv": Data("region,amount\nZurich,3\n".utf8),
    "Images/Logo.png": Data([0x89, 0x50, 0x4E, 0x47])
  ])

  /// A workbook that uses every part of the model
  private func makeWorkbook() throws -> Workbook {
    var workbook = Workbook()
    workbook.initializer.source = "load(\"Rates\")\n"
    workbook.programs = [WorkbookProgram(name: "Rates", syntax: .lispkit, source: "(define r 2)")]
    workbook.libraries = [WorkbookLibrary(source: "(define-library (budget tax))")]
    workbook.settings.locale = "de_CH"
    workbook.settings.style.size = 12
    workbook.settings.tableRefresh = .manual
    for name in WorkbookBundleTests.assets.data.keys {
      workbook.assets.set(AssetCatalog.Entry(name: name))
    }
    var data = WorkbookSheet(name: "Data")
    data.initializer.syntax = .lispkit
    data.initializer.source = "(define (populate sheet) #f)"
    data.isPopulated = true
    data.layout.columnWidths = [0: 80.5, 27: 120]
    data.layout.rowHeights = [9: 30]
    data.layout.frozenRows = 1
    data.styles.sheet.font = "Menlo"
    data.styles.columns[1] = CellStyle(align: .right)
    data.styles.rows[0] = CellStyle(background: StyleColor("#DDEBF7"), valign: .middle)
    var format = ValueFormat(.currency)
    format.decimals = 2
    format.grouping = true
    format.currency = "CHF"
    let date = try #require(CellDate(text: "2026-12-25T08:30:00+01:00[Europe/Zurich]"))
    let shadow = CellBorders.Edge(color: StyleColor("#00000080"), width: 0.5)
    let contents: [Cell] = [
      Cell(.text("Line 1\nLine 2 =\"é😀\"")),
      Cell(.datum("(1 2.0 #t)")),
      Cell(.date(date), style: CellStyle(underline: true, strikethrough: false, wrap: true)),
      Cell(.serialized(Data([0, 1, 255]))),
      Cell(.image(asset: "Images/Logo.png")),
      Cell(.formula("sum(self.Sales.amount)", syntax: .cs), style: CellStyle(format: format)),
      Cell(.formula("(* A1 2)", syntax: .lispkit)),
      Cell(style: CellStyle(borders: CellBorders(left: shadow)))
    ]
    for (i, cell) in contents.enumerated() {
      data.cells[CellPosition(column: i % 3, row: i * 10)] = cell
    }
    data.tables = [
      TableDefinition(name: "Sales",
                      columns: [TableColumn("region", .string), TableColumn("amount", .double)],
                      invariant: TableInvariant(columns: ["amount"], predicate: "a => a >= 0"),
                      source: .csv(asset: "Orders.csv"))
    ]
    workbook.sheets = [data, WorkbookSheet(name: "Summary")]
    return workbook
  }

  private func makeBundle(_ workbook: Workbook) throws -> WorkbookBundle {
    var bundle = WorkbookBundle()
    try bundle.update(WorkbookBundle.Part.all(of: workbook), from: workbook,
                      assets: WorkbookBundleTests.assets)
    return bundle
  }

  /// The workbook without the sizes of the assets
  private func withoutSizes(_ workbook: Workbook) -> Workbook {
    var workbook = workbook
    workbook.assets = AssetCatalog(workbook.assets.entries.map {
      AssetCatalog.Entry(name: $0.name)
    })
    return workbook
  }

  /// The regular files of a tree by their paths
  private func files(_ root: FileWrapper, path: String = "") -> [String: FileWrapper] {
    var files: [String: FileWrapper] = [:]
    for (name, wrapper) in root.fileWrappers ?? [:] {
      if wrapper.isDirectory {
        files.merge(self.files(wrapper, path: path + name + "/")) { first, _ in first }
      } else {
        files[path + name] = wrapper
      }
    }
    return files
  }

  /// Returns `bundle` with a file added or replaced, or removed if `data` is nil.
  private func replacing(_ path: String,
                         with data: Data?,
                         in bundle: WorkbookBundle) throws -> WorkbookBundle {
    let wrapper = data.map { FileWrapper(regularFileWithContents: $0) }
    return try WorkbookBundle(self.replacing(path.split(separator: "/")[...], with: wrapper,
                                             in: bundle.root))
  }

  private func replacing(_ path: ArraySlice<Substring>,
                         with wrapper: FileWrapper?,
                         in folder: FileWrapper) -> FileWrapper {
    var wrappers = folder.fileWrappers ?? [:]
    let name = String(path[path.startIndex])
    if path.count == 1 {
      wrappers[name] = wrapper
    } else {
      wrappers[name] = self.replacing(path.dropFirst(), with: wrapper,
                                      in: wrappers[name] ??
                                        FileWrapper(directoryWithFileWrappers: [:]))
    }
    return FileWrapper(directoryWithFileWrappers: wrappers)
  }

  private func text(_ part: WorkbookBundle.Part, _ bundle: WorkbookBundle) throws -> String {
    return String(decoding: try bundle.data(of: part), as: UTF8.self)
  }

  // MARK: - Round trips

  @Test func roundTripInMemory() throws {
    let workbook = try self.makeWorkbook()
    let (read, problems) = try WorkbookBundle(self.makeBundle(workbook).root).workbook()
    #expect(problems.isEmpty)
    #expect(self.withoutSizes(read) == workbook)
    #expect(read.assets["orders.CSV"]?.size == 23)
  }

  @Test func roundTripOnDisk() throws {
    let workbook = try self.makeWorkbook()
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkbookBundleTests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.removeItem(at: folder)
    }
    let first = folder.appendingPathComponent("First.lispsheets")
    try self.makeBundle(workbook).root.write(to: first, originalContentsURL: nil)
    // Change a cell and save the workbook in a new place, as the system does
    var bundle = try WorkbookBundle(FileWrapper(url: first))
    var (read, problems) = try bundle.workbook()
    #expect(problems.isEmpty)
    #expect(self.withoutSizes(read) == workbook)
    read.sheets[1].cells[CellPosition(column: 0, row: 0)] = Cell(.text("new"))
    try bundle.update([.cells(read.sheets[1].id)], from: read)
    let second = folder.appendingPathComponent("Second.lispsheets")
    try bundle.root.write(to: second, originalContentsURL: first)
    let (again, moreProblems) = try WorkbookBundle(FileWrapper(url: second)).workbook()
    #expect(moreProblems.isEmpty)
    #expect(again == read)
    #expect(try Data(contentsOf: second.appendingPathComponent("assets/Images/Logo.png")) ==
              WorkbookBundleTests.assets.data["Images/Logo.png"])
  }

  @Test func emptyWorkbook() throws {
    let workbook = Workbook()
    let (read, problems) = try WorkbookBundle(self.makeBundle(workbook).root).workbook()
    #expect(problems.isEmpty)
    #expect(read == workbook)
  }

  @Test func layout() throws {
    var workbook = try self.makeWorkbook()
    workbook.sheets.removeLast()
    let sheet = "sheets/\(workbook.sheets[0].id)/"
    #expect(Set(self.files(try self.makeBundle(workbook).root).keys) == [
      "workbook.json", "programs/\(workbook.initializer.id).lcs",
      "programs/\(workbook.programs[0].id).scm", "libraries/\(workbook.libraries[0].id).sld",
      sheet + "sheet.json", sheet + "cells.jsonl", sheet + "styles.json", sheet + "tables.json",
      sheet + "initializer.scm", "assets/Orders.csv", "assets/Images/Logo.png"
    ])
  }

  @Test func readsTheFormatOfTheDesign() throws {
    var bundle = WorkbookBundle()
    try bundle.setData(Data("""
      {
        "format": { "version": 1, "minimumReader": 1 },
        "generator": "LispSheets 1.0",
        "initializer": { "id": "p-7f3a", "name": "Initializer", "syntax": "cs" },
        "programs": [ { "id": "p-c81d", "name": "Rates", "syntax": "lispkit" } ],
        "libraries": [ "l-2b9e" ],
        "sheets": [ "s-91c2" ],
        "settings": { "locale": "de_CH", "style": { "size": 12 } }
      }
      """.utf8), of: .manifest)
    let id = try #require(SheetID("s-91c2"))
    try bundle.setData(Data("load(\"Rates\")".utf8), of: .program(#require(ProgramID("p-7f3a"))))
    try bundle.setData(Data("(define r 2)".utf8), of: .program(#require(ProgramID("p-c81d"))))
    try bundle.setData(Data("(define-library (a))".utf8),
                       of: .library(#require(LibraryID("l-2b9e"))))
    try bundle.setData(Data("""
      { "name": "Data", "isPopulated": false,
        "initializer": { "id": "p-1", "name": "Initializer", "syntax": "cs" } }
      """.utf8), of: .sheetInfo(id))
    try bundle.setData(Data(), of: .sheetInitializer(id))
    try bundle.setData(Data(#"{ "a": { "bold": true }, "b": { "size": 9 } }"#.utf8),
                       of: .styles(id))
    try bundle.setData(Data("""
      {"r":1,"c":{"A":{"t":"Region","s":"a"},"B":{"t":"Total","s":"a"}}}
      {"r":2,"c":{"A":{"t":"Zurich"},"B":{"f":"sum(self.Sales.amount)","s":"b"}}}
      {"r":3,"c":{"A":{"x":"3.0"},"B":{"f":"(* B2 2)","l":"lispkit"}}}
      """.utf8), of: .cells(id))
    try bundle.setData(Data("""
      [ { "id": "t-04be", "name": "Sales",
          "columns": [ { "name": "region", "type": "string" },
                       { "name": "amount", "type": "double" } ],
          "invariant": { "columns": ["amount"], "syntax": "cs", "predicate": "a => a >= 0" },
          "source": { "kind": "sqlite", "asset": "Shop.sqlite",
                      "query": "SELECT region, amount FROM orders" } } ]
      """.utf8), of: .tables(id))
    let (workbook, problems) = try WorkbookBundle(bundle.root).workbook()
    #expect(problems.isEmpty)
    #expect(workbook.programs[0].source == "(define r 2)")
    let sheet = try #require(workbook[sheet: id])
    #expect(sheet.cells[CellPosition(column: 1, row: 1)] ==
              Cell(.formula("sum(self.Sales.amount)", syntax: .cs), style: CellStyle(size: 9)))
    #expect(sheet.tables[0].source == .sqliteQuery(asset: "Shop.sqlite",
                                                   query: "SELECT region, amount FROM orders"))
  }

  // MARK: - Partial writes

  @Test func onlyChangedFilesAreReplaced() throws {
    var workbook = try self.makeWorkbook()
    var bundle = try self.makeBundle(workbook)
    let before = self.files(bundle.root)
    // Saving everything again changes nothing
    try bundle.update(WorkbookBundle.Part.all(of: workbook), from: workbook,
                      assets: WorkbookBundleTests.assets)
    var after = self.files(bundle.root)
    #expect(before.keys == after.keys)
    #expect(before.allSatisfy { after[$0.key] === $0.value })
    let id = workbook.sheets[1].id
    workbook.sheets[1].cells[CellPosition(column: 0, row: 0)] = Cell(.datum("1"))
    let original = bundle
    try bundle.update([.cells(id)], from: workbook)
    after = self.files(bundle.root)
    #expect(before.filter { after[$0.key] !== $0.value }.map(\.key) == ["sheets/\(id)/cells.jsonl"])
    // The bundle is a value
    #expect(self.files(original.root).allSatisfy { before[$0.key] === $0.value })
  }

  @Test func unlistedChangesAreNotWritten() throws {
    var workbook = try self.makeWorkbook()
    var bundle = try self.makeBundle(workbook)
    workbook.programs[0].source = "changed"
    try bundle.update([], from: workbook)
    #expect(try self.text(.program(workbook.programs[0].id), bundle) == "(define r 2)")
    try bundle.update([.program(workbook.programs[0].id)], from: workbook)
    #expect(try self.text(.program(workbook.programs[0].id), bundle) == "changed")
  }

  @Test func addedAndRemovedItems() throws {
    var workbook = try self.makeWorkbook()
    var bundle = try self.makeBundle(workbook)
    let removed = workbook.sheets.removeFirst()
    bundle.setResults(SheetResults(), ofSheet: removed.id)
    let program = workbook.programs.removeFirst()
    let library = workbook.libraries.removeFirst()
    workbook.sheets.append(WorkbookSheet(name: "New"))
    workbook.programs.append(WorkbookProgram(name: "Other", source: "1"))
    try bundle.update([], from: workbook)
    let paths = self.files(bundle.root).keys
    for id in [removed.id.name, program.id.name, library.id.name] {
      #expect(!paths.contains { $0.contains(id) })
    }
    let (read, problems) = try WorkbookBundle(bundle.root).workbook()
    #expect(problems.isEmpty)
    #expect(self.withoutSizes(read) == workbook)
  }

  @Test func changedSyntaxRenamesTheFile() throws {
    var workbook = try self.makeWorkbook()
    var bundle = try self.makeBundle(workbook)
    workbook.programs[0].syntax = .cs
    workbook.sheets[0].initializer.syntax = .cs
    let id = workbook.sheets[0].id
    try bundle.update([.program(workbook.programs[0].id), .sheetInfo(id), .sheetInitializer(id)],
                      from: workbook)
    #expect(!self.files(bundle.root).keys.contains { $0.hasSuffix(".scm") })
    #expect(self.withoutSizes(try WorkbookBundle(bundle.root).workbook().workbook) == workbook)
  }

  @Test func assetsAreAddedRenamedAndRemoved() throws {
    var workbook = try self.makeWorkbook()
    var bundle = try self.makeBundle(workbook)
    var assets = Assets()
    // The case of a name changes
    workbook.assets.set(AssetCatalog.Entry(name: "ORDERS.csv"))
    assets.data["ORDERS.csv"] = Data("x".utf8)
    workbook.assets.remove("Images/Logo.png")
    try bundle.update([.asset("Orders.csv"), .asset("images/logo.png")], from: workbook,
                      assets: assets)
    let paths = self.files(bundle.root).keys.filter { $0.hasPrefix("assets/") }
    #expect(paths == ["assets/ORDERS.csv"])
    #expect(try self.text(.asset("orders.csv"), bundle) == "x")
  }

  @Test func foldersOfAssetsIgnoreCase() throws {
    var workbook = try self.makeWorkbook()
    var bundle = try self.makeBundle(workbook)
    workbook.assets.set(AssetCatalog.Entry(name: "images/Icon.png"))
    let assets = Assets(data: ["images/Icon.png": Data([1]), "Images": Data(),
                               "orders.csv/a": Data()])
    try bundle.update([.asset("images/Icon.png")], from: workbook, assets: assets)
    let paths = self.files(bundle.root).keys.filter { $0.hasPrefix("assets/") }
    #expect(Set(paths) == ["assets/Orders.csv", "assets/Images/Logo.png",
                           "assets/Images/Icon.png"])
    let (read, problems) = try WorkbookBundle(bundle.root).workbook()
    #expect(problems.isEmpty)
    #expect(read.assets["images/icon.png"]?.size == 1)
    // A name cannot be used for a file and for a folder
    for name in ["Images", "orders.csv/a"] {
      workbook.assets.set(AssetCatalog.Entry(name: name))
      #expect(throws: WorkbookBundle.BundleError.invalidAssetName(name)) {
        try bundle.update([.asset(name)], from: workbook, assets: assets)
      }
    }
    // Unless the old asset is removed at the same time
    workbook.assets.remove("Orders.csv")
    try bundle.update([.asset("Orders.csv"), .asset("orders.csv/a")], from: workbook,
                      assets: assets)
    #expect(try bundle.data(of: .asset("orders.csv/a")).isEmpty)
  }

  @Test func failedUpdateChangesNothing() throws {
    var workbook = try self.makeWorkbook()
    var bundle = try self.makeBundle(workbook)
    let before = self.files(bundle.root)
    workbook.settings.locale = "fr_CH"
    workbook.assets.set(AssetCatalog.Entry(name: "../evil"))
    #expect(throws: WorkbookBundle.BundleError.invalidAssetName("../evil")) {
      try bundle.update([.asset("../evil")], from: workbook, assets: WorkbookBundleTests.assets)
    }
    #expect(self.files(bundle.root).allSatisfy { before[$0.key] === $0.value })
    #expect(try bundle.manifest().settings.locale == "de_CH")
  }

  // MARK: - Unknown content

  @Test func unknownContentIsKept() throws {
    let workbook = try self.makeWorkbook()
    let id = workbook.sheets[0].id
    var bundle = try self.makeBundle(workbook)
    func add(_ member: String, to part: WorkbookBundle.Part) throws {
      let text = try self.text(part, bundle)
      let start = try #require(text.firstIndex(of: "{"))
      let changed = text[...start] + member + "," + text[text.index(after: start)...]
      try bundle.setData(Data(changed.utf8), of: part)
    }
    try add(#""future": [1.0, {"b": 1, "a": 2}]"#, to: .manifest)
    try add(#""future": true"#, to: .sheetInfo(id))
    try add(#""future": "x""#, to: .tables(id))
    let cells = try self.text(.cells(id), bundle)
      .replacingOccurrences(of: #"{"t":"#, with: #"{"future":1,"t":"#)
    try bundle.setData(Data(cells.utf8), of: .cells(id))
    let format = try self.text(.manifest, bundle)
      .replacingOccurrences(of: #""version": 1"#, with: #""hint": "y", "version": 7"#)
    try bundle.setData(Data(format.utf8), of: .manifest)
    bundle = try self.replacing("sheets/\(id)/charts.json", with: Data("[]".utf8), in: bundle)
    bundle = try self.replacing("future/a.bin", with: Data([1]), in: bundle)

    let (read, problems) = try bundle.workbook()
    #expect(problems.isEmpty)
    try bundle.update(WorkbookBundle.Part.all(of: read), from: read,
                      assets: WorkbookBundleTests.assets)
    #expect(try WorkbookBundle(bundle.root).workbook().workbook == read)
    let manifest = try JSONValue(parsing: bundle.data(of: .manifest)).object
    #expect(manifest?["future"]?.compactText == #"[1.0,{"b":1,"a":2}]"#)
    #expect(manifest?["format"]?.object?["hint"] == .string("y"))
    #expect(manifest?["format"]?.object?["version"] == JSONValue(1))
    #expect(try self.text(.sheetInfo(id), bundle).contains(#""future": true"#))
    #expect(try self.text(.tables(id), bundle).contains(#""future": "x""#))
    #expect(try self.text(.cells(id), bundle).contains(#""future":1"#))
    let files = self.files(bundle.root)
    #expect(files["sheets/\(id)/charts.json"]?.regularFileContents == Data("[]".utf8))
    #expect(files["future/a.bin"]?.regularFileContents == Data([1]))
  }

  // MARK: - Damaged documents

  @Test func newerFormatsAreRefused() throws {
    let bundle = try self.makeBundle(Workbook())
    let text = try self.text(.manifest, bundle)
      .replacingOccurrences(of: #""minimumReader": 1"#, with: #""minimumReader": 2"#)
      .replacingOccurrences(of: WorkbookManifest.generatorName, with: "LispSheets 9.1")
    let error = WorkbookBundle.BundleError.newerFormat(version: 2, generator: "LispSheets 9.1")
    #expect(throws: error) {
      try self.replacing("workbook.json", with: Data(text.utf8), in: bundle)
    }
  }

  @Test func damagedManifestsAreRefused() throws {
    let bundle = try self.makeBundle(Workbook())
    #expect(throws: WorkbookBundle.BundleError.notAWorkbook) {
      try self.replacing("workbook.json", with: nil, in: bundle)
    }
    #expect(throws: WorkbookBundle.BundleError.notAWorkbook) {
      try WorkbookBundle(FileWrapper(regularFileWithContents: Data()))
    }
    #expect(throws: WorkbookBundle.BundleError.self) {
      try self.replacing("workbook.json", with: Data("{".utf8), in: bundle)
    }
    // Identifiers are used as file names
    let text = #"{"format":{"version":1,"minimumReader":1},"initializer":{"id":"p-1","name":"","# +
      #""syntax":"cs"},"programs":[],"libraries":[],"sheets":["../x"]}"#
    #expect(throws: WorkbookBundle.BundleError.self) {
      try self.replacing("workbook.json", with: Data(text.utf8), in: bundle)
    }
  }

  @Test func damagedPartsAreKept() throws {
    let workbook = try self.makeWorkbook()
    let id = workbook.sheets[0].id
    let garbage = Data([0x7B, 0xFF])
    let parts: [WorkbookBundle.Part] = [.sheetInfo(id), .cells(id), .styles(id), .tables(id),
                                        .sheetInitializer(id), .program(workbook.programs[0].id),
                                        .library(workbook.libraries[0].id)]
    for part in parts {
      var bundle = try self.makeBundle(workbook)
      try bundle.setData(garbage, of: part)
      var (read, problems) = try bundle.workbook()
      #expect(problems.map(\.part) == [part])
      #expect(read.damagedParts == [part])
      // The rest is available
      #expect(read.sheets[1] == workbook.sheets[1])
      #expect(read.sheets[0].isPopulated)
      read.sheets[1].name = "Changed"
      try bundle.update(WorkbookBundle.Part.all(of: read), from: read,
                        assets: WorkbookBundleTests.assets)
      #expect(try bundle.data(of: part) == garbage)
      let again = try WorkbookBundle(bundle.root).workbook()
      #expect(again.problems.map(\.part) == [part])
      #expect(again.workbook.sheets[1].name == "Changed")
      if part != .sheetInfo(id) {
        #expect(throws: (any Error).self) {
          if case .program = part { throw JSONError("") }
          if case .library = part { throw JSONError("") }
          _ = try bundle.sheet(id)
        }
      }
      // The user decides to replace the damaged part
      read.damagedParts = []
      try bundle.update([part], from: read)
      #expect(try WorkbookBundle(bundle.root).workbook().problems.isEmpty)
    }
  }

  @Test func stylesAreNotLostWhenTheirFileIsDamaged() throws {
    let workbook = try self.makeWorkbook()
    let id = workbook.sheets[0].id
    var bundle = try self.makeBundle(workbook)
    let styles = try bundle.data(of: .styles(id))
    try bundle.setData(Data("?".utf8), of: .styles(id))
    var read = try bundle.workbook().workbook
    let new = CellPosition(column: 5, row: 5)
    read.sheets[0].cells[new] = Cell(style: CellStyle(bold: true))
    try bundle.update([.cells(id)], from: read)
    #expect(try bundle.sheetIgnoringStyles(id).cells[new]?.style == CellStyle(bold: true))
    // When the file is repaired, all cells have their styles again
    try bundle.setData(styles, of: .styles(id))
    var expected = workbook.sheets[0]
    expected.cells[new] = Cell(style: CellStyle(bold: true))
    #expect(try bundle.sheet(id) == expected)
  }

  @Test func missingParts() throws {
    let workbook = try self.makeWorkbook()
    let id = workbook.sheets[0].id
    var bundle = try self.makeBundle(workbook)
    bundle.remove(.cells(id))
    bundle.remove(.program(workbook.programs[0].id))
    let (read, problems) = try bundle.workbook()
    #expect(Set(problems) == [
      WorkbookBundle.BundleProblem(part: .cells(id), kind: .missing),
      WorkbookBundle.BundleProblem(part: .program(workbook.programs[0].id), kind: .missing)
    ])
    #expect(read.damagedParts.isEmpty)
    #expect(throws: WorkbookBundle.BundleError.missingPart(.cells(id))) {
      try bundle.sheet(id)
    }
  }

  @Test func unusableAssets() throws {
    var bundle = try self.makeBundle(Workbook())
    bundle = try self.replacing("assets/a:b", with: Data(), in: bundle)
    bundle = try self.replacing("assets/A.csv", with: Data(), in: bundle)
    bundle = try self.replacing("assets/a.csv", with: Data(), in: bundle)
    bundle = try self.replacing("assets/.DS_Store", with: Data(), in: bundle)
    let link = FileWrapper(symbolicLinkWithDestinationURL: URL(fileURLWithPath: "/etc/passwd"))
    bundle = try WorkbookBundle(self.replacing(["assets", "link"], with: link, in: bundle.root))
    let (read, problems) = try bundle.workbook()
    // Either of the files with equal names can be the one that is used
    let used = try #require(read.assets.entries.first).name
    #expect(read.assets.entries.count == 1)
    #expect(["A.csv", "a.csv"].contains(used))
    #expect(Set(problems) == [
      WorkbookBundle.BundleProblem(part: .asset("a:b"), kind: .unusableName),
      WorkbookBundle.BundleProblem(part: .asset(used == "A.csv" ? "a.csv" : "A.csv"),
                                   kind: .unusableName),
      WorkbookBundle.BundleProblem(part: .asset("link"), kind: .symbolicLink)
    ])
    #expect(self.files(bundle.root)["assets/link"] == nil)
  }

  // MARK: - Results

  @Test func resultsAreACache() throws {
    let workbook = try self.makeWorkbook()
    let id = workbook.sheets[0].id
    var bundle = try self.makeBundle(workbook)
    #expect(bundle.results(ofSheet: id) == nil)
    let results = SheetResults(cells: [CellPosition(column: 1, row: 1): .value("12.50")])
    bundle.setResults(results, ofSheet: id)
    #expect(try WorkbookBundle(bundle.root).results(ofSheet: id) == results)
    #expect(bundle.parts.contains(.results(id)))
    try bundle.setData(Data("?".utf8), of: .results(id))
    #expect(bundle.results(ofSheet: id) == nil)
    #expect(try bundle.workbook().problems.isEmpty)
  }

  // MARK: - Size

  @Test func largeSheets() throws {
    var workbook = Workbook()
    var sheet = WorkbookSheet(name: "Large")
    for row in 0..<10_000 {
      for column in 0..<10 {
        sheet.cells[CellPosition(column: column, row: row)] =
          Cell(.datum(String(row * column)), style: column == 0 ? CellStyle(bold: true) : nil)
      }
    }
    workbook.sheets = [sheet]
    let read = try WorkbookBundle(self.makeBundle(workbook).root).sheet(sheet.id)
    #expect(read == sheet)
  }
}

private extension WorkbookBundle {

  /// Reads a sheet whose styles are damaged.
  func sheetIgnoringStyles(_ id: SheetID) throws -> WorkbookSheet {
    return try #require(try self.workbook().workbook[sheet: id])
  }
}
