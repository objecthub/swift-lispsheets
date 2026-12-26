//
//  EngineWorkbookTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
import LispKit
import LispKitCS
@testable import LispSheets

/// Tests of workbooks in the interpreter: environments, programs, libraries, and cells
@MainActor
struct EngineWorkbookTests {

  nonisolated private struct Assets: AssetStore {
    var data: [String: Data] = [:]

    func data(ofAsset name: String) throws -> Data {
      guard let data = self.data[name] else {
        throw CocoaError(.fileNoSuchFile)
      }
      return data
    }
  }

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  private func makeSheet(_ name: String,
                         _ cells: [String: String] = [:],
                         initializer: String = "") throws -> WorkbookSheet {
    var sheet = WorkbookSheet(name: name)
    for (pos, input) in cells {
      sheet.cells[try self.position(pos)] = Cell(try CellContent(input: input))
    }
    sheet.initializer.syntax = .lispkit
    sheet.initializer.source = initializer
    return sheet
  }

  private func makeWorkbook(_ sheets: WorkbookSheet...,
                            initializer: String = "") -> Workbook {
    var workbook = Workbook()
    workbook.sheets = sheets
    workbook.initializer.syntax = .lispkit
    workbook.initializer.source = initializer
    return workbook
  }

  private func run(_ workbook: Workbook,
                   assets: Assets = Assets()) throws -> (EngineWorkbook, EngineWorkbook.Outcome) {
    let engine = try EngineWorkbook(workbook, assets: assets)
    return (engine, engine.run(EvaluationJob(engine: engine.engine)))
  }

  /// Returns the text of a cell, or `error: ` and the message.
  private func text(_ engine: EngineWorkbook, _ sheet: Int, _ name: String) throws -> String {
    let pos = try self.position(name)
    engine.sheets[sheet].compute(pos)
    guard let state = engine.sheets[sheet].state(at: pos, previous: nil) else {
      return ""
    }
    return state.error.map { "error: " + $0 } ?? state.text
  }

  // MARK: - Environments

  @Test func sheetsHaveTheirOwnDefinitions() throws {
    let (engine, outcome) = try self.run(self.makeWorkbook(
      self.makeSheet("First", ["A1": "=f(2)"], initializer: "(define (f x) (* x rate))"),
      self.makeSheet("Second", ["A1": "=f(2)", "A2": "=rate"],
                     initializer: "(define (f x) (+ x rate)) (define rate 5)"),
      self.makeSheet("Third", ["A1": "=f(2)", "A2": "=rate"]),
      initializer: "(define rate 10)"))
    #expect(outcome.initializer?.error == nil)
    #expect(try self.text(engine, 0, "A1") == "20")
    #expect(try self.text(engine, 1, "A1") == "7")
    #expect(try self.text(engine, 1, "A2") == "5")
    #expect(try self.text(engine, 2, "A1").hasPrefix("error: "))
    #expect(try self.text(engine, 2, "A2") == "10")
  }

  @Test func definitionsAndImportsOfTheWorkbookAreShared() throws {
    let (engine, _) = try self.run(self.makeWorkbook(
      self.makeSheet("Data", ["A1": "=sum(1, 2)", "A2": "@=(swap 1 2)", "A3": "@=(box-value)",
                              "A4": "@=(json? 1)"]),
      initializer: """
        (import (lispkit json))
        (define (sum x y) 'mine)
        (define-syntax swap (syntax-rules () ((_ x y) (list y x))))
        (define b (box 1))
        (define (box-value) (unbox b))
        (set-box! b 2)
        """))
    #expect(try self.text(engine, 0, "A1") == "mine")
    #expect(try self.text(engine, 0, "A2") == "(2 1)")
    #expect(try self.text(engine, 0, "A3") == "2")
    #expect(try self.text(engine, 0, "A4") == "#f")
  }

  @Test func initializersReadCells() throws {
    let (engine, outcome) = try self.run(self.makeWorkbook(
      self.makeSheet("Data", ["A1": "7", "A2": "=A1 + offset"],
                     initializer: "(define offset 1) (define own self.A1) (+ Data.A1 own)"),
      self.makeSheet("Other", ["A1": "=Data.A2 * 2"], initializer: "(define offset 100)"),
      initializer: "(define early Data.A1) early"))
    #expect(outcome.initializer == SchemeEngine.Evaluation(value: "7"))
    #expect(outcome.sheets[engine.sheets[0].id] == SchemeEngine.Evaluation(value: "14"))
    #expect(try self.text(engine, 1, "A1") == "16")
  }

  @Test func errorsOfInitializersAreReported() throws {
    let (engine, outcome) = try self.run(self.makeWorkbook(
      self.makeSheet("Data", ["A1": "=x"], initializer: "(define x 1) (car 1)"),
      self.makeSheet("Empty", initializer: " \n"),
      initializer: "(car 2)"))
    #expect(outcome.initializer?.error != nil)
    #expect(outcome.sheets[engine.sheets[0].id]?.error != nil)
    #expect(outcome.sheets.count == 1)
    // What was defined before the error is available
    #expect(try self.text(engine, 0, "A1") == "1")
  }

  // MARK: - Programs

  @Test func loadsProgramsByName() throws {
    var workbook = try self.makeWorkbook(
      self.makeSheet("Data", ["A1": "=rate", "A2": "=twice(4)", "A3": "=asset()"],
                     initializer: "(load \"Two\") (load \"code/tools.scm\")"),
      self.makeSheet("Other", ["A1": "=rate", "A2": "=twice(4)"]),
      initializer: "(load \"One\")")
    workbook.programs = [
      WorkbookProgram(name: "One", syntax: .lispkit, source: "(define half 5) (define rate half)"),
      WorkbookProgram(name: "Two", syntax: .cs, source: "twice(x) := x * 2"),
      WorkbookProgram(name: "Never", syntax: .lispkit, source: "(define rate 0)")
    ]
    let assets = Assets(data: ["code/tools.scm": Data("(define (asset) 'loaded)".utf8)])
    let (engine, outcome) = try self.run(workbook, assets: assets)
    #expect(outcome.initializer?.error == nil)
    #expect(outcome.sheets[engine.sheets[0].id]?.error == nil)
    #expect(try self.text(engine, 0, "A1") == "5")
    #expect(try self.text(engine, 0, "A2") == "8")
    #expect(try self.text(engine, 0, "A3") == "loaded")
    #expect(try self.text(engine, 1, "A1") == "5")
    #expect(try self.text(engine, 1, "A2").hasPrefix("error: "))
  }

  @Test func unknownProgramsAreErrors() throws {
    let (_, outcome) = try self.run(self.makeWorkbook(initializer: "(load \"Rates\")"))
    #expect(outcome.initializer?.error?.contains("Rates") == true)
  }

  @Test func cancelledJobsRunNoFurtherPrograms() throws {
    let engine = try EngineWorkbook(self.makeWorkbook(
      self.makeSheet("Data", initializer: "(display 1)"), initializer: "(display 2)"), assets: nil)
    let job = EvaluationJob()
    job.cancel()
    let outcome = engine.run(job)
    #expect(outcome.initializer?.error == "The program was stopped.")
    #expect(outcome.sheets.count == 1)
    #expect(engine.engine.console.output == "")
  }

  // MARK: - Libraries

  @Test func workbooksHaveLibraries() throws {
    var workbook = try self.makeWorkbook(
      self.makeSheet("Data", ["A1": "@=(tax 100)"], initializer: "(import (budget tax))"),
      self.makeSheet("Other", ["A1": "@=(tax 100)"]))
    // The order of the libraries does not matter
    workbook.libraries = [
      WorkbookLibrary(source: """
        (define-library (budget tax)
          (export tax)
          (import (lispkit base) (budget rates))
          (begin (define (tax x) (* x rate))))
        """),
      WorkbookLibrary(source: """
        (define-library (budget rates)
          (export rate)
          (import (lispkit base))
          (begin (define rate 3)))
        """)
    ]
    let (engine, outcome) = try self.run(workbook)
    #expect(outcome.libraries.isEmpty)
    #expect(outcome.sheets[engine.sheets[0].id]?.error == nil)
    #expect(try self.text(engine, 0, "A1") == "300")
    #expect(try self.text(engine, 1, "A1").hasPrefix("error: "))
  }

  @Test func workbooksCanReplaceSRFIs() throws {
    var workbook = self.makeWorkbook(initializer: "(import (srfi 1)) (first '(1 2))")
    workbook.libraries = [WorkbookLibrary(source: """
      (define-library (srfi 1) (export first) (import (lispkit base))
        (begin (define (first x) 'own)))
      """)]
    #expect(try self.run(workbook).1.initializer == SchemeEngine.Evaluation(value: "own"))
  }

  @Test func invalidLibrariesAreReported() throws {
    var workbook = Workbook()
    workbook.libraries = [
      "(define-library (lispkit base) (export))", "(define-library (scheme base) (export))",
      "(define-library (lispsheets x) (export))", "(define x 1)", "(define-library (a)", "1",
      "(define-library (ok) (export)) 2", "(define-library (twice))", "(define-library (twice))",
      "  "
    ].map { WorkbookLibrary(source: $0) }
    let errors = try self.run(workbook).1.libraries
    #expect(Set(errors.keys) == Set(workbook.libraries.enumerated()
      .filter { $0.offset != 7 && $0.offset != 9 }.map(\.element.id)))
  }

  // MARK: - Cells

  @Test func contentsOfCells() throws {
    var sheet = WorkbookSheet(name: "Data")
    let table = HashTable(capacity: 5, mutable: true, equiv: .equal)
    table.add(key: .makeNumber(1), mapsTo: .makeString("one"))
    let contents: [CellContent?] = [
      try CellContent(input: "'=x"), try CellContent(input: "@1/3"),
      try CellContent(input: "@(1 #t \"a\")"), try CellContent(input: "@sym"),
      try CellContent(input: "2026-07-01T08:30:00+02:00[Europe/Zurich]"),
      .value(try CellValue(copying: .table(table))), .formula("1 +", syntax: .cs),
      .unavailable(UnknownFields())
    ]
    for (row, content) in contents.enumerated() {
      sheet.cells[CellPosition(column: 0, row: row)] = Cell(content)
      sheet.cells[CellPosition(column: 1, row: row)] =
        Cell(.formula("(list A\(row + 1))", syntax: .lispkit))
    }
    for (pos, source) in ["C1": "(date-time-hour A5)", "C2": "(hashtable-ref A6 1 (lambda () #f))",
                          "C3": "(eq? A4 'sym)", "C4": "(eq? (caddr A3) (caddr A3))"] {
      sheet.cells[try self.position(pos)] = Cell(.formula(source, syntax: .lispkit))
    }
    let (engine, _) = try self.run(self.makeWorkbook(sheet))
    #expect(try self.text(engine, 0, "A1") == "=x")
    #expect(try self.text(engine, 0, "A5") == "2026-07-01 08:30")
    #expect(try self.text(engine, 0, "B2") == "(1/3)")
    #expect(try self.text(engine, 0, "B3") == "((1 #t a))")
    #expect(try self.text(engine, 0, "B4") == "(sym)")
    for name in ["A7", "B7", "A8", "B8"] {
      #expect(try self.text(engine, 0, name).hasPrefix("error: "), "\(name)")
    }
    #expect(try self.text(engine, 0, "C1") == "8")
    #expect(try self.text(engine, 0, "C2") == "one")
    // Symbols are those of the interpreter, and everything else is a copy
    #expect(try self.text(engine, 0, "C3") == "#t")
    #expect(try self.text(engine, 0, "C4") == "#f")
  }

  /// The document stays as it is when a formula changes a value that it got from a cell.
  @Test func formulasCannotChangeValues() throws {
    var sheet = try self.makeSheet("Data", [
      "A2": "@=(let ((v A1)) (vector-set! v 0 9) (vector-ref v 0))", "A3": "@=(vector-ref A1 0)"
    ])
    let a1 = try self.position("A1")
    let vector = Expr.vector(Collection(kind: .vector, exprs: [.makeNumber(1)]))
    sheet.cells[a1] = Cell(.value(try CellValue(copying: vector)))
    let (engine, _) = try self.run(self.makeWorkbook(sheet))
    #expect(try self.text(engine, 0, "A2") == "9")
    #expect(try self.text(engine, 0, "A3") == "1")
    #expect(try self.text(engine, 0, "A1") == "#[1]")
    #expect(sheet.cells[a1] == Cell(.value(try CellValue(copying: vector))))
  }

  @Test func formulasSeeTheStructureOfValues() throws {
    var sheet = try self.makeSheet("Data", [
      "A2": "@=(let ((v A1)) (eq? v (vector-ref v 0)))",
      "A3": "@=(let ((v A1)) (vector-set! v 1 7) (vector-ref (vector-ref v 0) 1))",
      "A4": "@=(vector-ref A1 1)"
    ])
    let vector = Collection(kind: .vector, exprs: [.null, .makeNumber(1)])
    vector.exprs[0] = .vector(vector)
    sheet.cells[try self.position("A1")] = Cell(.value(try CellValue(copying: .vector(vector))))
    vector.exprs = []
    let (engine, _) = try self.run(self.makeWorkbook(sheet))
    #expect(try self.text(engine, 0, "A2") == "#t")
    #expect(try self.text(engine, 0, "A3") == "7")
    #expect(try self.text(engine, 0, "A4") == "1")
    #expect(try self.text(engine, 0, "A1") == "#[#<cycle>, 1]")
    for _ in 0..<3 {
      _ = engine.engine.evaluate("(import (lispkit debug)) (gc)")
    }
    engine.invalidateFormulas()
    #expect(try self.text(engine, 0, "A3") == "7")
  }

  @Test func changesInvalidateDependentFormulas() throws {
    let (engine, _) = try self.run(self.makeWorkbook(
      self.makeSheet("Data", ["A1": "1", "A2": "2", "B1": "=A1 + 1", "B2": "=sum(A*)", "B3": "=7"]),
      self.makeSheet("Other", ["A1": "=Data.B1 * 10"])))
    #expect(try self.text(engine, 1, "A1") == "20")
    for name in ["B2", "B3"] {
      _ = try self.text(engine, 0, name)
    }
    _ = engine.sheets.map { $0.takeChanges() }
    let a1 = try self.position("A1")
    engine.sheets[0].set(.value(CellValue(5)), at: a1)
    engine.invalidate([engine.sheets[0].id: [a1]])
    #expect(engine.sheets[0].takeChanges() ==
              [a1, try self.position("B1"), try self.position("B2")])
    #expect(engine.sheets[0].pendingCells == [try self.position("B1"), try self.position("B2")])
    #expect(engine.sheets[1].pendingCells == [a1])
    #expect(try self.text(engine, 1, "A1") == "60")
    #expect(try self.text(engine, 0, "B2") == "7")
  }

  @Test func circularReferencesAreErrors() throws {
    let (engine, _) = try self.run(self.makeWorkbook(
      self.makeSheet("Data", ["A1": "=Other.A1"]), self.makeSheet("Other", ["A1": "=Data.A1"])))
    #expect(try self.text(engine, 0, "A1").contains("circular reference"))
  }

  /// Values that only cells refer to must survive a garbage collection.
  @Test func cellsKeepTheirValues() throws {
    var sheet = WorkbookSheet(name: "Data")
    sheet.cells[try self.position("A1")] = Cell(try CellContent(input: "@#(1 (2 #(3)))"))
    sheet.cells[try self.position("A2")] = Cell(.formula("(vector 1 (vector 2))",
                                                         syntax: .lispkit))
    sheet.cells[try self.position("A3")] = Cell(.formula("(vector-ref '#(4 5) 1)",
                                                         syntax: .lispkit))
    let (engine, _) = try self.run(self.makeWorkbook(sheet))
    #expect(try self.text(engine, 0, "A2") == "#(1 #(2))")
    for _ in 0..<3 {
      _ = engine.engine.evaluate("(import (lispkit debug)) (gc)")
    }
    #expect(try self.text(engine, 0, "A1").contains("3"))
    #expect(try self.text(engine, 0, "A2") == "#(1 #(2))")
    #expect(try self.text(engine, 0, "A3") == "5")
  }

  // MARK: - Sheets

  @Test func addedAndRemovedSheets() throws {
    let (engine, _) = try self.run(self.makeWorkbook(
      self.makeSheet("Data", ["A1": "=New.A1", "A2": "=shared"]), initializer: "(define shared 3)"))
    #expect(try self.text(engine, 0, "A1").hasPrefix("error: "))
    let new = try self.makeSheet("New", ["A1": "=shared + Data.A2"], initializer: "(define x 1) x")
    try engine.addSheet(new)
    let evaluation = engine.runInitializer(of: engine.sheets[1], EvaluationJob())
    #expect(evaluation == SchemeEngine.Evaluation(value: "1"))
    engine.invalidateFormulas()
    #expect(try self.text(engine, 0, "A1") == "6")
    engine.removeSheet(new.id)
    engine.invalidateFormulas()
    #expect(try self.text(engine, 0, "A1").hasPrefix("error: "))
    // Another sheet can take its place
    try engine.addSheet(self.makeSheet("New", ["A1": "8"]))
    engine.invalidateFormulas()
    #expect(try self.text(engine, 0, "A1") == "8")
  }

  @Test func formulasFollowMovedCells() throws {
    let (engine, _) = try self.run(self.makeWorkbook(
      self.makeSheet("Data", ["A1": "7", "A2": "=A1 + 1", "A3": "x"]),
      self.makeSheet("Other", ["A1": "7", "A2": "=A1 + Data.A2", "A3": "@=(list Data.A1)"])))
    let sources = engine.apply(.insertRows(at: 1, count: 2), toSheet: engine.sheets[0].id)
    #expect(sources[engine.sheets[0].id] == [:])
    #expect(sources[engine.sheets[1].id] == [try self.position("A2"): "A1 + Data.A4"])
    #expect(try self.text(engine, 0, "A4") == "8")
    #expect(try self.text(engine, 0, "A5") == "x")
    #expect(try self.text(engine, 0, "A2") == "")
    #expect(try self.text(engine, 1, "A2") == "15")
  }
}
