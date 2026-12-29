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
    data.layout.hiddenColumns = IndexRanges([2...4, 7...7])
    data.layout.hiddenRows = IndexRanges([3...3])
    data.styles.sheet.font = "Menlo"
    data.styles.columns[1] = CellStyle(align: .right)
    data.styles.rows[0] = CellStyle(background: StyleColor("#DDEBF7"), valign: .middle)
    var format = ValueFormat(.currency)
    format.decimals = 2
    format.grouping = true
    format.currency = "CHF"
    let date = try CellContent(input: "2026-12-25T08:30:00+01:00[Europe/Zurich]")
    let shadow = CellBorders.Edge(color: StyleColor("#00000080"), width: 0.5)
    let contents: [Cell] = [
      Cell(.value(CellValue("Line 1\nLine 2 =\"é😀\""))),
      Cell(try CellContent(input: "@(1 2.0 #t)")),
      Cell(date, style: CellStyle(underline: true, strikethrough: false, wrap: true)),
      Cell(try CellContent(input: "@#u8(0 1 255)")),
      Cell(try CellContent(input: "1e3")),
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
    read.sheets[1].cells[CellPosition(column: 0, row: 0)] = Cell(.value(CellValue("new")))
    try bundle.update([.sheet(read.sheets[1].id)], from: read)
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
      "workbook.pb", "programs/\(workbook.initializer.id).lcs",
      "programs/\(workbook.programs[0].id).scm", "libraries/\(workbook.libraries[0].id).sld",
      sheet + "sheet.pb", sheet + "initializer.scm", "assets/Orders.csv", "assets/Images/Logo.png"
    ])
  }

  /// Documents of the first version must stay readable. These bytes must never be changed.
  @Test func readsTheFirstVersionOfTheFormat() throws {
    let manifest = "CAEQARoEVGVzdCINCgRwLTdmEgVTdGFydCoPCgRwLWM4EgVSYXRlcxgBOgRzLTkxQgcKBWRlX0NI"
    let sheet = "CgREYXRhEAEaEgoDcC0xEgtJbml0aWFsaXplcloCGAFiGBILEAAaB0oFVG90YWwSCQgBIgUKAzEr" +
      "MWIoCAESJBoiaiAKAhgFCgNSAWEKCioICgIYAhICGAYKCTEAAAAAAAAEQA=="
    var bundle = WorkbookBundle()
    try bundle.setData(#require(Data(base64Encoded: manifest)), of: .manifest)
    let id = try #require(SheetID("s-91"))
    try bundle.setData(Data("load(\"Rates\")".utf8), of: .program(#require(ProgramID("p-7f"))))
    try bundle.setData(Data("(define r 2)".utf8), of: .program(#require(ProgramID("p-c8"))))
    try bundle.setData(#require(Data(base64Encoded: sheet)), of: .sheet(id))
    try bundle.setData(Data(), of: .sheetInitializer(id))
    let (workbook, problems) = try WorkbookBundle(bundle.root).workbook()
    #expect(problems.isEmpty)
    #expect(workbook.settings.locale == "de_CH")
    #expect(workbook.programs.map(\.name) == ["Rates"])
    #expect(workbook.programs[0].source == "(define r 2)")
    let data = try #require(workbook[sheet: id])
    #expect(data.name == "Data" && data.isPopulated)
    #expect(data.cells == [
      CellPosition(column: 0, row: 0): Cell(.value(CellValue("Total")),
                                            style: CellStyle(bold: true)),
      CellPosition(column: 1, row: 0): Cell(.formula("1+1", syntax: .cs)),
      CellPosition(column: 0, row: 1): Cell(try CellContent(input: "@(-3 a 1/3 2.5)"))
    ])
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
    workbook.sheets[1].cells[CellPosition(column: 0, row: 0)] = Cell(.value(CellValue(1)))
    let original = bundle
    try bundle.update([.sheet(id)], from: workbook)
    after = self.files(bundle.root)
    #expect(before.filter { after[$0.key] !== $0.value }.map(\.key) == ["sheets/\(id)/sheet.pb"])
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
    try bundle.update([.program(workbook.programs[0].id), .sheet(id), .sheetInitializer(id)],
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
    // Field 1000 with the value 7, which no message has
    let field = Data([0xC0, 0x3E, 0x07])
    for part in [WorkbookBundle.Part.manifest, .sheet(id)] {
      try bundle.setData(bundle.data(of: part) + field, of: part)
    }
    bundle = try self.replacing("sheets/\(id)/charts.json", with: Data("[]".utf8), in: bundle)
    bundle = try self.replacing("future/a.bin", with: Data([1]), in: bundle)

    let (read, problems) = try bundle.workbook()
    #expect(problems.isEmpty)
    try bundle.update(WorkbookBundle.Part.all(of: read), from: read,
                      assets: WorkbookBundleTests.assets)
    #expect(try WorkbookBundle(bundle.root).workbook().workbook == read)
    for part in [WorkbookBundle.Part.manifest, .sheet(id)] {
      #expect(try bundle.data(of: part).suffix(3) == field)
    }
    let files = self.files(bundle.root)
    #expect(files["sheets/\(id)/charts.json"]?.regularFileContents == Data("[]".utf8))
    #expect(files["future/a.bin"]?.regularFileContents == Data([1]))
  }

  // MARK: - Damaged documents

  @Test func newerFormatsAreRefused() throws {
    let bundle = try self.makeBundle(Workbook())
    var message = try ProtoWorkbook(reading: bundle.data(of: .manifest))
    message.version = 2
    message.minimumReader = 2
    message.generator = "LispSheets 9.1"
    let error = WorkbookBundle.BundleError.newerFormat(version: 2, generator: "LispSheets 9.1")
    #expect(throws: error) {
      try self.replacing("workbook.pb", with: message.data, in: bundle)
    }
    // A newer version that this one can read
    message.minimumReader = 1
    _ = try self.replacing("workbook.pb", with: message.data, in: bundle)
  }

  @Test func damagedManifestsAreRefused() throws {
    let bundle = try self.makeBundle(Workbook())
    #expect(throws: WorkbookBundle.BundleError.notAWorkbook) {
      try self.replacing("workbook.pb", with: nil, in: bundle)
    }
    #expect(throws: WorkbookBundle.BundleError.notAWorkbook) {
      try WorkbookBundle(FileWrapper(regularFileWithContents: Data()))
    }
    // Identifiers are used as file names
    var message = try ProtoWorkbook(reading: bundle.data(of: .manifest))
    message.sheets = ["../x"]
    for data in [Data("{".utf8), Data(), message.data] {
      #expect(throws: WorkbookBundle.BundleError.self) {
        try self.replacing("workbook.pb", with: data, in: bundle)
      }
    }
  }

  @Test func damagedPartsAreKept() throws {
    let workbook = try self.makeWorkbook()
    let id = workbook.sheets[0].id
    let garbage = Data([0x7B, 0xFF])
    let parts: [WorkbookBundle.Part] = [.sheet(id), .sheetInitializer(id),
                                        .program(workbook.programs[0].id),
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
      if WorkbookBundle.Part.all(ofSheet: id).contains(part) {
        #expect(throws: WorkbookBundle.BundleError.self) {
          try bundle.sheet(id)
        }
      }
      // The user decides to replace the damaged part
      read.damagedParts = []
      try bundle.update([part], from: read)
      #expect(try WorkbookBundle(bundle.root).workbook().problems.isEmpty)
    }
  }

  @Test func missingParts() throws {
    let workbook = try self.makeWorkbook()
    let id = workbook.sheets[0].id
    var bundle = try self.makeBundle(workbook)
    bundle.remove(.sheet(id))
    bundle.remove(.program(workbook.programs[0].id))
    let (read, problems) = try bundle.workbook()
    #expect(Set(problems) == [
      WorkbookBundle.BundleProblem(part: .sheet(id), kind: .missing),
      WorkbookBundle.BundleProblem(part: .program(workbook.programs[0].id), kind: .missing)
    ])
    #expect(read.damagedParts.isEmpty)
    #expect(throws: WorkbookBundle.BundleError.missingPart(.sheet(id))) {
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
          Cell(.value(CellValue(row * column)), style: column == 0 ? CellStyle(bold: true) : nil)
      }
    }
    sheet.growToContent()
    workbook.sheets = [sheet]
    let read = try WorkbookBundle(self.makeBundle(workbook).root).sheet(sheet.id)
    #expect(read == sheet)
  }
}
