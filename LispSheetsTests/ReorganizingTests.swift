//
//  ReorganizingTests.swift
//  LispSheetsTests
//

import Foundation
import LispKitCS
import Testing
@testable import LispSheets

/// Tests of renaming, moving and duplicating the parts of a workbook
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct ReorganizingTests {

  private let undoManager = UndoManager()

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  private func makeSheet(_ name: String,
                         _ cells: [String: String],
                         tables: [String] = [],
                         initializer: String = "") throws -> WorkbookSheet {
    var sheet = WorkbookSheet(name: name)
    for (pos, input) in cells {
      sheet.setContent(try CellContent(input: input), at: try self.position(pos))
    }
    sheet.tables = try tables.map {
      TableDefinition(name: $0, source: .region(try #require(CellArea("A1:A3"))))
    }
    sheet.initializer.syntax = .lispkit
    sheet.initializer.source = initializer
    return sheet
  }

  private func makeModel(_ sheets: [WorkbookSheet],
                         change: (inout Workbook) -> Void = { _ in }) async throws
      -> WorkbookModel {
    var workbook = Workbook()
    workbook.sheets = sheets
    change(&workbook)
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    model.undoManager = self.undoManager
    await model.waitUntilIdle()
    return model
  }

  /// Makes a change that is an undo step of its own.
  private func step(_ change: () throws -> Void) rethrows {
    self.undoManager.groupsByEvent = false
    self.undoManager.beginUndoGrouping()
    defer {
      self.undoManager.endUndoGrouping()
    }
    try change()
  }

  private func input(_ pos: String, _ model: WorkbookModel, sheet: Int = 0) throws -> String? {
    return model.input(at: try self.position(pos), sheet: model.workbook.sheets[sheet].id)
  }

  private func text(_ pos: String, _ model: WorkbookModel, sheet: Int = 0) throws -> String? {
    let state = model.state(of: try self.position(pos), sheet: model.workbook.sheets[sheet].id)
    return state?.error.map { "error: " + $0 } ?? state?.text
  }

  // MARK: - Names in formulas

  private func rename(_ source: String, _ old: String, _ new: String,
                      _ syntax: CSSyntax = .cs) -> String {
    return NameChange(kind: .sheet, old: old, new: new)
      .source(from: source, syntax: syntax, isOwnSheet: false)
  }

  @Test func renamesSheetsInFormulas() {
    #expect(self.rename("Data.A1 + sum(Data.B2:C3) + f(Data)", "Data", "X") ==
              "X.A1 + sum(X.B2:C3) + f(X)")
    #expect(self.rename("Data.Sales.amount[0] + x.Data", "Data", "X") ==
              "X.Sales.amount[0] + x.Data")
    #expect(self.rename("Data.A1 + `Data`.A2 + Data2.A1", "Data", "Q1 Data") ==
              "`Q1 Data`.A1 + `Q1 Data`.A2 + Data2.A1")
    #expect(self.rename("`Q1 Data`.A1", "Q1 Data", "Data") == "Data.A1")
    // These names mean something else without quotes
    #expect(self.rename("Data.A1", "Data", "B2") == "`B2`.A1")
    #expect(self.rename("Data.A1", "Data", "if") == "`if`.A1")
    #expect(self.rename("Data.A1", "Data", "a`b") == "`a\\`b`.A1")
    #expect(self.rename("`a\\`b`.A1", "a`b", "Data") == "Data.A1")
    // Texts, symbols and comments stay as they are
    #expect(self.rename("list(\"Data\", 'Data, Data.A1) /* Data */", "Data", "X") ==
              "list(\"Data\", 'Data, X.A1) /* Data */")
    #expect(self.rename("\"ä😀\" & Data.A1", "Data", "Ä") == "\"ä😀\" & `Ä`.A1")
  }

  @Test func renamesSheetsInLispKitSyntax() {
    func rename(_ source: String, _ old: String = "Data", _ new: String = "X") -> String {
      return self.rename(source, old, new, .lispkit)
    }
    #expect(rename("(+ Data.A1 (sum Data.B2:C3) (f Data) Data2.A1)") ==
              "(+ X.A1 (sum X.B2:C3) (f X) Data2.A1)")
    #expect(rename("(+ |Data.A1| Data.$B$3)", "Data", "Q1 Data") ==
              "(+ |Q1 Data.A1| |Q1 Data.$B$3|)")
    #expect(rename("(f |Q1 Data.A1| |Data.#REF|)", "Q1 Data", "X") ==
              "(f |X.A1| |Data.#REF|)")
    #expect(rename("(list \"Data\" 'Data '(Data (Data)) #\\D Data) ; Data\n") ==
              "(list \"Data\" 'Data '(Data (Data)) #\\D X) ; Data\n")
    #expect(rename("(list \"a\\\"Data\" #| Data |# #\\( Data.A1)") ==
              "(list \"a\\\"Data\" #| Data |# #\\( X.A1)")
  }

  @Test func renamesTablesInFormulas() {
    func rename(_ source: String, isOwnSheet: Bool = false, _ syntax: CSSyntax = .cs) -> String {
      return NameChange(kind: .table(sheet: "Data"), old: "Sales", new: "Q1 Sales")
        .source(from: source, syntax: syntax, isOwnSheet: isOwnSheet)
    }
    #expect(rename("Data.Sales.amount + Other.Sales.amount + self.Sales.x + Sales") ==
              "Data.`Q1 Sales`.amount + Other.Sales.amount + self.Sales.x + Sales")
    #expect(rename("sum(self.Sales.Sales)", isOwnSheet: true) == "sum(self.`Q1 Sales`.Sales)")
    #expect(rename("(f (member-ref Data 'Sales) (member-ref Other 'Sales))", .lispkit) ==
              "(f (member-ref Data '|Q1 Sales|) (member-ref Other 'Sales))")
    #expect(rename("(member-ref (current-sheet) 'Sales)", isOwnSheet: true, .lispkit) ==
              "(member-ref (current-sheet) '|Q1 Sales|)")
  }

  @Test func findsMentions() {
    let change = NameChange(kind: .sheet, old: "Data", new: "X")
    for source in ["Data", "(f Data.A1)", "x Data", "\"Data\""] {
      #expect(change.isMentioned(in: source))
    }
    for source in ["", "Data2", "my-Data", "MyData", "data"] {
      #expect(!change.isMentioned(in: source))
    }
  }

  // MARK: - Renaming

  @Test func formulasFollowRenamedSheets() async throws {
    let model = try await self.makeModel([
      self.makeSheet("Data", ["A1": "n", "A2": "1", "A3": "2", "B1": "=Data.A2 + self.A3"],
                     tables: ["Sales"]),
      self.makeSheet("Other", ["A1": "=sum(Data.Sales.n)", "A2": "@=(+ 1 Data.A3)",
                               "A3": "=string-append(\"Data\", \"\")"],
                     initializer: "(define (f) Data.A2)")])
    let original = model.workbook
    #expect(try self.text("A1", model, sheet: 1) == "3")
    try self.step { try model.rename(.sheet(original.sheets[0].id), to: "Q1 Data") }
    await model.waitUntilIdle()
    #expect(self.undoManager.undoActionName == "Rename Sheet")
    #expect(try self.input("B1", model) == "=`Q1 Data`.A2 + self.A3")
    #expect(try self.input("A1", model, sheet: 1) == "=sum(`Q1 Data`.Sales.n)")
    #expect(try self.input("A2", model, sheet: 1) == "@=(+ 1 |Q1 Data.A3|)")
    #expect(try self.text("B1", model) == "3")
    #expect(try self.text("A1", model, sheet: 1) == "3")
    #expect(try self.text("A2", model, sheet: 1) == "3")
    let other = original.sheets[1].id
    #expect(model.leftUses == [.cell(other, try self.position("A3")),
                               .code(.sheetInitializer(other))])
    // The old name is free
    try self.step {
      try model.setCell("=Data.A1", at: try self.position("A4"), sheet: other)
    }
    await model.waitUntilIdle()
    #expect(try self.text("A4", model, sheet: 1)?.hasPrefix("error: ") ?? false)
    self.undoManager.undo()
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(model.workbook == original)
    #expect(try self.text("A1", model, sheet: 1) == "3")
    #expect(try self.text("B1", model) == "3")
  }

  @Test func sheetsCanSwapTheirNames() async throws {
    let model = try await self.makeModel([
      self.makeSheet("A", ["A1": "1", "B1": "=B.A1"]), self.makeSheet("B", ["A1": "2"])])
    let sheets = model.workbook.sheets.map(\.id)
    // The engine gets all names at once
    try model.rename(.sheet(sheets[0]), to: "C")
    try model.rename(.sheet(sheets[1]), to: "A")
    try model.rename(.sheet(sheets[0]), to: "B")
    await model.waitUntilIdle()
    #expect(try self.input("B1", model) == "=A.A1")
    #expect(try self.text("B1", model) == "2")
    try model.setCell("=B.A1", at: try self.position("C1"), sheet: sheets[1])
    await model.waitUntilIdle()
    #expect(try self.text("C1", model, sheet: 1) == "1")
  }

  @Test func formulasFollowRenamedTables() async throws {
    let model = try await self.makeModel([
      self.makeSheet("Data", ["A1": "n", "A2": "1", "A3": "2", "B1": "=sum(self.Sales.n)"],
                     tables: ["Sales"]),
      self.makeSheet("Other", ["B1": "=sum(Data.Sales.n)"])])
    let sheet = model.workbook.sheets[0]
    try self.step { try model.rename(.table(sheet.tables[0].id, sheet.id), to: "Orders") }
    await model.waitUntilIdle()
    #expect(self.undoManager.undoActionName == "Rename Table")
    #expect(try self.input("B1", model) == "=sum(self.Orders.n)")
    #expect(try self.input("B1", model, sheet: 1) == "=sum(Data.Orders.n)")
    #expect(try self.text("B1", model) == "3" && self.text("B1", model, sheet: 1) == "3")
    #expect(model.leftUses.isEmpty)
  }

  @Test func renamesPrograms() async throws {
    let program = WorkbookProgram(name: "Rates", syntax: .lispkit, source: "(define rate 2)")
    let model = try await self.makeModel([]) { workbook in
      workbook.initializer.syntax = .lispkit
      workbook.initializer.source = "(load \"Rates\")"
      workbook.programs = [program, WorkbookProgram(name: "Other")]
    }
    let item = WorkbookItem.code(.program(program.id))
    try model.rename(item, to: "New Rates")
    #expect(model.workbook.programs[0].name == "New Rates" && model.needsRun)
    #expect(model.leftUses == [.code(.program(model.workbook.initializer.id))])
    #expect(throws: WorkbookModel.ModelError.duplicateProgramName("Other")) {
      try model.rename(item, to: "Other")
    }
    #expect(throws: WorkbookModel.ModelError.invalidProgramName(" ")) {
      try model.rename(item, to: " ")
    }
  }

  @Test func librariesHaveTheNameInTheirSource() {
    var workbook = Workbook()
    workbook.libraries = ["(define-library (my lib) (export f))", "(define-library (a))", ""].map {
      WorkbookLibrary(source: $0)
    }
    #expect(workbook.libraries.map { workbook.title(of: .library($0.id)) } ==
              ["Library (my lib)", "Library (a)", "Library ()"])
  }

  @Test func refusesNames() async throws {
    let model = try await self.makeModel([self.makeSheet("A", [:]), self.makeSheet("B", [:])])
    let version = model.version
    let item = WorkbookItem.sheet(model.workbook.sheets[0].id)
    #expect(throws: WorkbookModel.ModelError.duplicateSheetName("B")) {
      try model.rename(item, to: "B")
    }
    #expect(throws: WorkbookModel.ModelError.invalidSheetName("")) {
      try model.rename(item, to: "")
    }
    try model.rename(item, to: "A")
    #expect(model.version == version)
  }

  // MARK: - Moving

  @Test func movesItems() async throws {
    let model = try await self.makeModel([
      self.makeSheet("A", ["A1": "=C.A1"], tables: ["T", "U"]), self.makeSheet("B", [:]),
      self.makeSheet("C", ["A1": "3"])]) { workbook in
      workbook.programs = ["p", "q"].map { WorkbookProgram(name: $0) }
      workbook.libraries = ["(define-library (a))", "(define-library (b))"].map {
        WorkbookLibrary(source: $0)
      }
    }
    let original = model.workbook
    func names() -> [String] {
      return model.workbook.sheets.map(\.name)
    }
    model.move(.sheet(original.sheets[0].id), to: 3)
    #expect(names() == ["B", "C", "A"])
    model.move(.sheet(original.sheets[0].id), to: 0)
    #expect(names() == ["A", "B", "C"])
    model.move(.sheet(original.sheets[2].id), to: 1)
    #expect(names() == ["A", "C", "B"])
    let version = model.version
    model.move(.sheet(original.sheets[2].id), to: 1)
    model.move(.sheet(original.sheets[2].id), to: 2)
    model.move(.code(.program(original.initializer.id)), to: 1)
    #expect(model.version == version)
    model.move(.table(original.sheets[0].tables[1].id, original.sheets[0].id), to: 0)
    #expect(model.workbook.sheets[0].tables.map(\.name) == ["U", "T"])
    model.move(.code(.program(original.programs[0].id)), to: 2)
    #expect(model.workbook.programs.map(\.name) == ["q", "p"])
    model.move(.code(.library(original.libraries[1].id)), to: 0)
    #expect(model.workbook.libraries.map(\.id) == original.libraries.map(\.id).reversed())
    await model.waitUntilIdle()
    #expect(!model.needsRun)
    #expect(try self.text("A1", model) == "3")
  }

  @Test func findsPlacesForDraggedItems() throws {
    var workbook = Workbook()
    workbook.sheets = try [self.makeSheet("A", [:], tables: ["T", "U"]), self.makeSheet("B", [:]),
                           self.makeSheet("C", [:])]
    workbook.programs = ["p", "q"].map { WorkbookProgram(name: $0) }
    let sheets = workbook.sheets.map { WorkbookItem.sheet($0.id) }
    let first = workbook.sheets[0].id
    let tables = workbook.sheets[0].tables.map { WorkbookItem.table($0.id, first) }
    let programs = workbook.programs.map { WorkbookItem.code(.program($0.id)) }
    func index(_ item: WorkbookItem, _ target: WorkbookItem, _ isUpperHalf: Bool = false) -> Int? {
      return workbook.dropIndex(of: item, onto: target, isUpperHalf: isUpperHalf)
    }
    #expect(index(sheets[2], sheets[0], true) == 0 && index(sheets[2], sheets[0]) == 1)
    #expect(index(sheets[2], tables[0], true) == 1)
    #expect(index(sheets[0], sheets[2]) == 3)
    // It would stay there
    #expect(index(sheets[0], sheets[0], true) == nil && index(sheets[0], sheets[1], true) == nil)
    #expect(index(sheets[0], programs[0]) == nil)
    #expect(index(tables[1], tables[0], true) == 0)
    #expect(index(tables[1], .code(.sheetInitializer(first))) == 0)
    #expect(index(tables[1], sheets[1]) == nil)
    #expect(index(programs[1], .code(.program(workbook.initializer.id)), true) == 0)
    #expect(index(.code(.program(workbook.initializer.id)), programs[1]) == nil)
    #expect(index(.code(.sheetInitializer(first)), tables[1]) == nil)
  }

  // MARK: - Duplicating

  @Test func duplicatesSheets() async throws {
    let model = try await self.makeModel([
      self.makeSheet("Data", ["A1": "n", "A2": "1", "A3": "2", "B1": "=f(sum(self.Sales.n))",
                              "B2": "=Data.A2"],
                     tables: ["Sales"], initializer: "(define (f x) (* 10 x))"),
      self.makeSheet("Other", [:])])
    let original = model.workbook
    try self.step { try model.duplicateSheet(original.sheets[0].id) }
    let id = model.workbook.sheets[1].id
    #expect(model.workbook.sheets.map(\.name) == ["Data", "Data_2", "Other"])
    #expect(model.workbook.sheets[1].tables[0].id != original.sheets[0].tables[0].id)
    await model.waitUntilIdle()
    #expect(try self.text("B1", model, sheet: 1) == "30")
    try self.step { try model.setCell("5", at: try self.position("A2"), sheet: id) }
    await model.waitUntilIdle()
    #expect(try self.text("B1", model, sheet: 1) == "70")
    #expect(try self.text("B1", model) == "30")
    // The name still means the original
    #expect(try self.text("B2", model, sheet: 1) == "1")
    try self.step { try model.duplicateSheet(id) }
    #expect(model.workbook.sheets.map(\.name) == ["Data", "Data_2", "Data_3", "Other"])
    self.undoManager.undo()
    self.undoManager.undo()
    self.undoManager.undo()
    #expect(model.workbook == original)
  }

  @Test func duplicatesTables() async throws {
    var data = try self.makeSheet("Data", ["A1": "n", "A2": "1", "A3": "2",
                                           "B1": "=sum(self.Sales_2.n)"], tables: ["Sales", "Other"])
    data.tables[0].source = .program("(make-table '(\"n\") '((1) (2)))", syntax: .lispkit)
    let model = try await self.makeModel([data])
    let original = model.workbook
    let sheet = original.sheets[0].id
    var copy: WorkbookItem? = nil
    try self.step { copy = try model.duplicate(.table(original.sheets[0].tables[0].id, sheet)) }
    let tables = model.workbook.sheets[0].tables
    #expect(tables.map(\.name) == ["Sales", "Sales_2", "Other"])
    #expect(copy == .table(tables[1].id, sheet) && tables[1].id != tables[0].id)
    #expect(tables[1].source == tables[0].source)
    await model.waitUntilIdle()
    #expect(try self.text("B1", model) == "3")
    self.undoManager.undo()
    #expect(model.workbook == original)
    #expect(throws: WorkbookModel.ModelError.unknownTable) {
      try model.duplicate(.table(TableID(), sheet))
    }
    // The copy would have the same cells
    #expect(throws: WorkbookModel.ModelError.overlappingTables("Other")) {
      try model.duplicate(.table(original.sheets[0].tables[1].id, sheet))
    }
  }

  @Test func duplicatesPrograms() async throws {
    let program = WorkbookProgram(name: "Rates", syntax: .lispkit, source: "(define rate 2)")
    let library = WorkbookLibrary(source: """
      (define-library (my tax) (export rate) (import (lispkit base)) (begin (define rate 3)))
      """)
    let model = try await self.makeModel([]) {
      $0.programs = [program, WorkbookProgram(name: "Last")]
      $0.libraries = [library]
    }
    let original = model.workbook
    try self.step { try model.duplicate(.code(.program(program.id))) }
    #expect(model.workbook.programs.map(\.name) == ["Rates", "Rates_2", "Last"])
    #expect(model.workbook.programs[1].id != program.id)
    #expect(model.workbook.programs[1].source == program.source)
    #expect(model.workbook.programs[1].syntax == .lispkit)
    try self.step { try model.duplicate(.code(.library(library.id))) }
    try self.step { try model.duplicate(.code(.library(library.id))) }
    let libraries = model.workbook.libraries
    #expect(libraries.map(\.nameParts) == [["my", "tax"], ["my", "tax_3"], ["my", "tax_2"]])
    #expect(libraries[2].source == library.source.replacing("(my tax)", with: "(my tax_2)"))
    #expect(try model.duplicate(.code(.program(original.initializer.id))) == nil)
    for _ in 1...3 {
      self.undoManager.undo()
    }
    #expect(model.workbook == original)
  }

  @Test(arguments: [
    ("(define-library (budget) (export))", "(define-library (budget_2) (export))"),
    ("; (a)\r\n#| (b)\n |# ( define-library\n(my 1 ))",
     "; (a)\r\n#| (b)\n |# ( define-library\n(my 2 ))"),
    ("(define-library (|my lib|))", "(define-library (|my lib_2|))"),
    ("(define-library (my lib_2))", "(define-library (my lib_3))"),
    ("(define-library my)", "(define-library my)"),
    (String(repeating: ";", count: 1000), String(repeating: ";", count: 1000)),
    ("", "")
  ]) func renamesCopiedLibraries(source: String, copy: String) {
    let library = WorkbookLibrary(source: source)
    #expect(library.copy(among: [library]).source == copy)
  }

  // MARK: - Selecting cells

  @Test func findsCellsByName() throws {
    var workbook = Workbook()
    workbook.sheets = try [self.makeSheet("Data", [:]), self.makeSheet("Q1 Data", [:])]
    let ids = workbook.sheets.map(\.id)
    func find(_ name: String) -> (Int?, String?) {
      let found = workbook.selection(named: name, sheet: ids[0])
      return (found.flatMap { ids.firstIndex(of: $0.0) }, found?.1.name)
    }
    #expect(find("b3") == (0, "B3"))
    #expect(find("`Q1 Data`.B2:C3") == (1, "B2:C3"))
    #expect(find("q1 data!b:b") == (1, "B:B"))
    #expect(find("Nothing.B3") == (nil, nil))
    #expect(find("Data.Sales") == (nil, nil))
    // Only cells that the sheet has
    #expect(find("Z200") == (0, "Z200") && find("AA1") == (nil, nil) && find("A201") == (nil, nil))
    workbook.sheets[1].layout.rowCount = 500
    #expect(find("Q1 Data.A201:B500") == (1, "A201:B500") && find("A201") == (nil, nil))
  }

  @Test func summarizesCells() async throws {
    let model = try await self.makeModel([
      self.makeSheet("Data", ["A1": "Name", "A2": "1", "A3": "=A2 + 2.5", "A4": "2026-12-28",
                              "A5": "=unknown", "B9": "100"])])
    func summary(_ name: String) throws -> CellSummary {
      return model.summary(of: try #require(GridSelection(name)),
                           sheet: model.workbook.sheets[0].id)
    }
    for name in ["A1:A9", "A:A", "A1:A1000"] {
      let summary = try summary(name)
      #expect(summary.count == 5 && summary.sum == 4.5 && summary.average == 2.25)
    }
    #expect(try summary("A1:A1").average == nil && summary("C1:D9").count == 0)
    #expect(try summary("A2:A3") == summary("*2:*3"))
  }

  @Test func limitsLengthOfNumbers() {
    func text(_ number: Double, _ kind: ValueFormat.Kind? = nil, decimals: Int? = nil) -> String {
      var format = kind.map { ValueFormat($0) }
      format?.decimals = decimals
      return ValueFormatter.shared.shortText(number, format, locale: "en_US")
    }
    #expect(text(4.5) == "4.5" && text(0) == "0" && text(2.0 / 3) == "0.6666666667")
    #expect(text(1234567.123456789) == "1234567.12")
    #expect(text(2.46913578e29) == "2.46914E29" && text(-2.46913578e29) == "-2.46914E29")
    #expect(text(1.5e-12) == "1.50000E-12")
    #expect(text(0.25, .percent) == "25%" && text(2, .number, decimals: 30) == "2.00")
    #expect(text(.infinity).count <= ValueFormatter.maxShortLength)
    for exponent in -40...40 {
      for kind in [nil, ValueFormat.Kind.number, .percent, .scientific, .currency] {
        #expect(text(-1.23456789 * pow(10, Double(exponent)), kind).count <=
          ValueFormatter.maxShortLength)
      }
    }
  }
}
