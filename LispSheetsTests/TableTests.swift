//
//  TableTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
import LispKit
import LispKitCS
@testable import LispSheets

/// Tests of tables in the interpreter and in the model
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct TableTests {

  nonisolated private struct Assets: AssetStore {
    var data: [String: Data] = [:]

    init(_ texts: [String: String] = [:]) {
      self.data = texts.mapValues { Data($0.utf8) }
    }

    func data(ofAsset name: String) throws -> Data {
      guard let data = self.data[name] else {
        throw CocoaError(.fileNoSuchFile)
      }
      return data
    }
  }

  private static let sales = "region,amount,units\nNorth,10,2\nSouth,-5,1\nWest,x,3\n"
  private static let salesColumns = [TableColumn("region", .string), TableColumn("amount", .double),
                                     TableColumn("units", .integer)]

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  private func makeSheet(_ name: String,
                         _ cells: [String: String] = [:],
                         tables: [TableDefinition] = [],
                         initializer: String = "") throws -> WorkbookSheet {
    var sheet = WorkbookSheet(name: name)
    for (pos, input) in cells {
      sheet.cells[try self.position(pos)] = Cell(try CellContent(input: input))
    }
    sheet.tables = tables
    sheet.initializer.syntax = .lispkit
    sheet.initializer.source = initializer
    return sheet
  }

  private func makeWorkbook(_ sheets: WorkbookSheet...) -> Workbook {
    var workbook = Workbook()
    workbook.sheets = sheets
    return workbook
  }

  private func run(_ workbook: Workbook,
                   _ assets: [String: String] = [:]) throws -> EngineWorkbook {
    let engine = try EngineWorkbook(workbook, assets: Assets(assets))
    _ = engine.run(EvaluationJob(engine: engine.engine))
    return engine
  }

  /// Returns the text of a cell of the first sheet, or `error: ` and the message.
  private func text(_ engine: EngineWorkbook, _ name: String) throws -> String {
    let pos = try self.position(name)
    engine.sheets[0].compute(pos)
    guard let state = engine.sheets[0].state(at: pos, previous: nil) else {
      return ""
    }
    return state.error.map { "error: " + $0 } ?? state.text
  }

  private func load(_ engine: EngineWorkbook, _ name: String) throws -> TableState {
    let table = try #require(engine.sheets.lazy.compactMap { $0.table(name) }.first)
    engine.loader.load(table, nil)
    return try #require(table.takeChange(previous: nil))
  }

  private func region(_ name: String) throws -> TableSource {
    return .region(try #require(CellArea(name)))
  }

  @Test(arguments: [([2026, 12, 25], "2026-12-25"), ([2026, 1, 2, 3, 4, 5], "2026-01-02 03:04:05"),
                    ([2026, 7, 1, 0, 0, 1], "2026-07-01 00:00:01"),
                    ([33, 4, 3, 15, 0, 0], "0033-04-03 15:00:00"), ([12026, 1, 1], "12026-01-01"),
                    ([-43, 3, 15], "0044-03-15")])
  func textsOfDates(_ parts: [Int], _ text: String) throws {
    var components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
    if parts.count > 3 {
      (components.hour, components.minute, components.second) = (parts[3], parts[4], parts[5])
    }
    let date = try #require(Calendar(identifier: .gregorian).date(from: components))
    #expect(TableValue.date(date).text == text)
  }

  // MARK: - Tables in formulas

  @Test func formulasReadTables() throws {
    let engine = try self.run(self.makeWorkbook(
      self.makeSheet("Data", [
        "A1": "=sum(self.Sales.amount)", "A2": "=table-size(Data.Sales)",
        "A3": "=self.Sales.valid?[2]", "A4": "=self.Sales.region[0]", "A5": "=self.Nothing",
        "A7": "=sum(self.Sales.units) + A1"
      ], tables: [
        TableDefinition(name: "Sales", columns: TableTests.salesColumns, source: .csv(asset: "s"))
      ])), ["s": TableTests.sales])
    #expect(try self.text(engine, "A7") == "11.0")
    #expect(try self.text(engine, "A1") == "5.0")
    #expect(try self.text(engine, "A2") == "3")
    #expect(try self.text(engine, "A3") == "false")
    #expect(try self.text(engine, "A4") == "North")
    #expect(try self.text(engine, "A5").hasPrefix("error: "))
  }

  @Test @MainActor func namesAreQuotedInReferences() throws {
    let table = TableDefinition(name: "Sales", source: .csv(asset: "s"))
    #expect(table.reference(inSheet: "Data") == "Data.Sales")
    let reference = table.reference(inSheet: "Q1 Data")
    #expect(reference == "`Q1 Data`.Sales")
    let engine = try self.run(self.makeWorkbook(
      self.makeSheet("Q1 Data", ["A1": "=table-size(\(reference))"], tables: [table])),
      ["s": TableTests.sales])
    #expect(try self.text(engine, "A1") == "3")
  }

  @Test func invariantsMarkRows() throws {
    func state(_ predicate: String, _ syntax: CSSyntax = .cs, columns: [String] = ["amount"],
               initializer: String = "") throws -> TableState {
      let invariant = TableInvariant(columns: columns, predicate: predicate, syntax: syntax)
      let engine = try self.run(self.makeWorkbook(
        self.makeSheet("Data", ["C1": "0", "C2": "=C1 + self.Limits.low[0]"], tables: [
          TableDefinition(name: "Sales", columns: TableTests.salesColumns, invariant: invariant,
                          source: .csv(asset: "s")),
          TableDefinition(name: "Limits", source: .csv(asset: "limits"))
        ], initializer: initializer)), ["s": TableTests.sales, "limits": "low\n-7\n"])
      return try self.load(engine, "Sales")
    }
    // The third row is not valid because `x` is no number
    #expect(try state("a => a >= 0").content?.valid == [true, false, false])
    #expect(try state("(lambda (a) (or (not a) (< a 0)))", .lispkit).content?.valid ==
              [false, true, false])
    #expect(try state("(a, u) => a * u > -10", columns: ["amount", "units"]).content?.valid ==
              [true, true, false])
    // Its error would be about the third row, for which it is not called
    #expect(try state("positive?", .lispkit).invariantError == nil)
    #expect(try state("(lambda (a) (or (positive? a) (car a)))", .lispkit).invariantError?
              .hasSuffix("(row 1)") ?? false)
    #expect(try state("ok?", .lispkit, initializer: "(define (ok? x) #t)").content?.valid ==
              [true, true, false])
    // Reads a formula that needs a table which is not loaded
    #expect(try state("a => a > C2").content?.valid == [true, true, false])
    let broken = try state("a =>")
    #expect(broken.content?.valid == [false, false, false] && broken.invariantError != nil)
    #expect(try state("a => true", columns: ["nothing"]).error != nil)
  }

  // MARK: - Table invariants

  private func checked(_ predicate: String,
                       _ syntax: CSSyntax = .cs,
                       columns: [TableColumn] = [],
                       rows: String = "name,n\nAnn,1\nBob,2\nann,2\n,x\nBob,4\n,5\n",
                       invariant: TableInvariant? = nil,
                       cells: [String: String] = [:],
                       initializer: String = "") throws -> TableState {
    let engine = try self.run(self.makeWorkbook(
      self.makeSheet("Data", cells, tables: [
        TableDefinition(name: "People", columns: columns, invariant: invariant,
                        tableInvariant: WholeTableInvariant(predicate: predicate, syntax: syntax),
                        source: .csv(asset: "p"))
      ], initializer: initializer)), ["p": rows])
    return try self.load(engine, "People")
  }

  private let people = [TableColumn("name", .string), TableColumn("n", .integer)]

  @Test func tableInvariantsCheckWholeTables() throws {
    let fits = [true, true, true, false, true, true]
    func result(_ predicate: String,
                _ syntax: CSSyntax = .cs,
                cells: [String: String] = [:]) throws -> TableInvariantResult? {
      let state = try self.checked(predicate, syntax, columns: self.people, cells: cells)
      if case .violated(let rows) = state.invariantResult {
        #expect(state.content?.valid == fits.indices.map { fits[$0] && !rows.contains($0) })
      } else {
        // An error marks no rows
        #expect(state.content?.valid == fits)
      }
      #expect(state.isViolatedAsWhole == (state.invariantResult == .violated([])))
      return state.invariantResult
    }
    #expect(try result("t => true") == .satisfied)
    #expect(try result("t => []") == .satisfied)
    #expect(try result("t => table-size(t) < 6") == .violated([]))
    #expect(try result("t => [4, 0, 4]") == .violated([0, 4]))
    #expect(try result("(lambda (t) (= (table-size t) 6))", .lispkit) == .satisfied)
    // The column `valid?` has the results so far
    #expect(try result("t => [i for i from 0 below table-size(t) if not(t.valid?[i])]") ==
              .violated([3]))
    #expect(try result("t => table-size(t) == C1", cells: ["C1": "=3 * 2"]) == .satisfied)
    for predicate in ["t => [6]", "t => [-1]", "t => 1", "t => \"x\"", "t => [\"x\"]", "t => {}",
                      "t => 1 :: 2", "t => 1 / 0", "3", "t =>", "nothing",
                      "t => table-size(self.People) > 0"] {
      guard case .failed(let message) = try result(predicate) else {
        Issue.record("\(predicate) has not failed")
        continue
      }
      #expect(!message.isEmpty)
    }
  }

  @Test func tableInvariantsFollowRowInvariants() throws {
    let rows = TableInvariant(columns: ["n"], predicate: "n => (n || 0) > 1")
    let state = try self.checked("t => if t.valid?[0] then true else [1]", columns: self.people,
                                 invariant: rows)
    #expect(state.invariantError == nil && state.invariantResult == .violated([1]))
    #expect(state.content?.valid == [false, false, true, false, true, true])
  }

  /// The result of `unique-column-values` with the given arguments as a table invariant: no rows if
  /// it is satisfied, and nil if it fails
  private func repeated(_ arguments: String,
                        _ rows: String,
                        _ types: [ColumnType] = [],
                        _ syntax: CSSyntax = .cs) throws -> [Int]? {
    let names = rows.prefix { $0 != "\n" }.split(separator: ",").map(String.init)
    let code = syntax == .cs ? "t => unique-column-values(t, \(arguments))"
                             : "(lambda (t) (unique-column-values t \(arguments)))"
    switch try self.checked(code, syntax, columns: zip(names, types).map { TableColumn($0, $1) },
                            rows: rows).invariantResult {
      case .satisfied:
        return []
      case .violated(let rows) where !rows.isEmpty:
        return rows
      default:
        return nil
    }
  }

  @Test func findsRepeatedValues() throws {
    let people = "name,n\nAnn,1\nBob,2\nann,2\n,x\nBob,4\n,5\n"
    for column in ["\"name\"", "'name", "0", "[\"name\"]"] {
      #expect(try self.repeated(column, people) == [1, 4])
    }
    #expect(try self.repeated("1", people, [.string, .integer]) == [1, 2])
    #expect(try self.repeated("[\"name\", \"n\"]", people) == [])
    #expect(try self.repeated("[0, 1]", "a,b\nx,1\nX,1\nx,1\nx,2\n,1\n,1\n") == [0, 2])
    for arguments in ["\"x\"", "9", "-1", "[]", "0, 'ignore-case", "0, \"x\"", "0, true",
                      "0, string=?, 1"] {
      #expect(try self.repeated(arguments, people) == nil)
    }
    let table = TableDefinition(name: "T", source: try self.region("A1:A4"))
    let engine = try self.run(self.makeWorkbook(self.makeSheet("Data", [
      "A1": "n", "A2": "1", "A3": "2", "A4": "1",
      "B1": "@=(unique-column-values (table-ref (current-sheet) 'T) 'n)",
      "B2": "@=(unique-column-values (table-ref (current-sheet) 'T) 'n <)",
      "B3": "@=(unique-column-values (table-ref (current-sheet) 'T) 'n (lambda (x y) #f))",
      "B4": """
        ={
          same := column-equality(self.T, "n")
          numbers := self.T.n
          length([i for i from 1 below table-size(self.T) if not(same(numbers[i - 1], numbers[i]))])
        }
        """
    ], tables: [table])))
    #expect(try self.text(engine, "B1") == "(0 2)")
    #expect(try self.text(engine, "B2") == "(0 1)")
    #expect(try self.text(engine, "B3") == "#t")
    #expect(try self.text(engine, "B4") == "2")
  }

  @Test func typesDetermineRepeatedValues() throws {
    let values: [(ColumnType, [String], [Int])] = [
      (.integer, ["1", "01", "2", ""], [0, 1]),
      (.double, ["0.0", "-0.0", "1", "1.0", "1e0", "1.5"], [0, 1, 2, 3, 4]),
      (.boolean, ["true", "false", "TRUE", ""], [0, 2]),
      (.string, ["a", "A", "1", "1.0", "a"], [0, 4]),
      // The same point in time in different time zones
      (.date, ["2026-01-02T12:00:00Z", "2026-01-02T13:00:00+01:00", "2026-01-02T12:00:01Z"],
       [0, 1]),
      (.data, ["AQI=", "AQM=", "AQI="], [0, 2]),
      (.array, ["[1,[2,null]]", "[1,2]", "[1.0,[2,null]]", "[2,1]"], [0, 2]),
      (.object, [#"{"a":1,"b":{"c":2,"d":3}}"#, #"{"a":1}"#, #"{"b":{"d":3,"c":2},"a":1}"#,
                 #"{"a":1,"b":{"c":2}}"#], [0, 2])
    ]
    for (type, values, rows) in values {
      let quoted = values.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
      let text = "x,y\n" + quoted.map { $0 + ",1\n" }.joined()
      #expect(try self.repeated("0", text, [type]) == rows, "\(type)")
      #expect(try self.repeated("[1, 0]", text, [type]) == rows, "\(type)")
      #expect(try self.repeated("'x (lambda (a b) #t)", text, [type], .lispkit)
                == values.indices.filter { !values[$0].isEmpty }, "\(type)")
      // The procedure for the type agrees, also if it is called for each pair of rows, and for
      // values that come from rows
      for same in ["column-equality(t, 0)", "(a, b) => column-equality(t, 'x)(a, b)"] {
        #expect(try self.repeated("0, \(same)", text, [type]) == rows, "\(type)")
      }
      let pairs = """
        t => {
          same := column-equality(t, "x")
          [i for i from 0 below table-size(t)
             if [j for j from 0 below table-size(t)
                   if j != i and t[i][0] != void() and same(t[i][0], t.x[j])] != []]
        }
        """
      let state = try self.checked(pairs, columns: [TableColumn("x", type)], rows: text)
      #expect(state.invariantResult == .violated(rows), "\(type)")
    }
  }

  @Test func comparesValuesOfColumns() throws {
    let rows = "s,i,d,b,e\na,1,1,true,2026-01-02\n,,,,\nb,2,2.5,false,2026-01-03\n"
    let types: [ColumnType] = [.string, .integer, .double, .boolean, .date]
    let columns = zip(["s", "i", "d", "b", "e"], types).map { TableColumn($0, $1) }
    for (code, isTrue) in [
      ("(eq? (column-equality t 's) (column-equality t \"s\"))", true),
      ("(eq? (column-equality t 1) (column-equality t 2))", true),
      ("(eq? (column-equality t 0) (column-equality t 1))", false),
      // Missing values
      ("((column-equality t 0) (void) #f)", true), ("((column-equality t 0) #f \"a\")", false),
      ("((column-equality t 1) (data-frame-ref t 1 'i) (data-frame-ref t 1 'i (void)))", true),
      ("((column-equality t 3) #f (void))", false), ("((column-equality t 3) #f #f)", true),
      ("((column-equality t 3) (data-frame-ref t 2 'b) #f)", true),
      // Values of other types
      ("((column-equality t 0) 1 1)", false), ("((column-equality t 1) \"a\" \"a\")", false),
      ("((column-equality t 1) 1 1.0)", true), ("((column-equality t 2) 0.0 -0.0)", true),
      ("((column-equality t 4) t car)", false),
      ("((column-equality t 4) (data-frame-ref t 0 'e) (data-frame-ref t 0 'e))", true),
      ("((column-equality t 4) (data-frame-ref t 0 'e) (data-frame-ref t 2 'e))", false)
    ] {
      let state = try self.checked("(lambda (t) \(code))", .lispkit, columns: columns, rows: rows,
                                   initializer: "(import (lispkit data-frame))")
      #expect(state.invariantResult == (isTrue ? .satisfied : .violated([])), "\(code)")
    }
    for code in ["(column-equality t 9)", "(column-equality t 'x)", "(column-equality t '(0 1))",
                 "(column-equality 1 0)"] {
      let state = try self.checked("(lambda (t) (procedure? \(code)))", .lispkit, columns: columns,
                                   rows: rows)
      #expect(state.tableInvariantError != nil, "\(code)")
    }
  }

  @Test func comparesValuesWithProcedures() throws {
    let names = "a,b,n\nAnn,x,1\nANN,X,1\nBob,x,2\nÄnn,y,2\nänn,z,2\nstraße,,1\nSTRASSE,,1\n"
    // Like `string-ci=?` itself, this does not regard ß as ss
    #expect(try self.repeated("0, string-ci=?", names) == [0, 1, 3, 4])
    #expect(try self.repeated("0, (a, b) => string-ci=?(a, b)", names) == [0, 1, 3, 4])
    #expect(try self.repeated("'a string-ci=?", names, [], .lispkit) == [0, 1, 3, 4])
    #expect(try self.repeated("[0, 1], string-ci=?", names) == [0, 1])
    #expect(try self.repeated("[0, 1], (a, b) => string-ci=?(a, b)", names) == [0, 1])
    #expect(try self.repeated("1, string=?", names) == [0, 2])
    #expect(try self.repeated("1, equal?", names) == [0, 2])
    let prices = "price\n1\n1.006\n1.012\n2\n\n3\n"
    // 1 and 1.012 are not close, but both are close to 1.006
    #expect(try self.repeated("\"price\", (a, b) => abs(a - b) < 0.01", prices) == [0, 1, 2])
    #expect(try self.repeated("'price (lambda (a b) (< (abs (- a b)) 0.01))", prices, [], .lispkit)
              == [0, 1, 2])
    #expect(try self.repeated("0, (a, b) => false", prices) == [])
    #expect(try self.repeated("0 =", "x\n1\n1.0\n2.5\n", [], .lispkit) == [0, 1])
    #expect(try self.repeated("0, equal?", "x\n0.0\n-0.0\n2.5\n2.5\n") == [2, 3])
    for arguments in ["0, string-ci=?", "0, string=?", "0, (a, b) => 1 / 0", "0, a => true",
                      "[0, 0], string-ci=?"] {
      #expect(try self.repeated(arguments, prices) == nil)
    }
    #expect(try self.repeated("0 =", names, [], .lispkit) == nil)
  }

  @Test func findsRepeatedValuesInLargeTables() throws {
    // These would take very long if each row was compared with all others
    let many = "x,n\n" + (0..<20_000).map { "v\($0),\($0)\n" }.joined() + "V7,7\n"
    #expect(try self.repeated("0", many) == [])
    #expect(try self.repeated("0, string-ci=?", many) == [7, 20_000])
    #expect(try self.repeated("0, string=?", many) == [])
    #expect(try self.repeated("1 =", many, [], .lispkit) == [7, 20_000])
    #expect(try self.repeated("1, equal?", many) == [7, 20_000])
    #expect(try self.repeated("1, column-equality(t, 1)", many) == [7, 20_000])
  }

  @Test func comparingAllRowsCanBeCancelled() throws {
    let workbook = try self.makeWorkbook(self.makeSheet("Data", tables: [
      TableDefinition(name: "T", tableInvariant: WholeTableInvariant(
        predicate: "t => unique-column-values(t, 0, (a, b) => a == b)"), source: .csv(asset: "t"))
    ]))
    let rows = "n\n" + (0..<50_000).map { "\($0)\n" }.joined()
    let engine = try EngineWorkbook(workbook, assets: Assets(["t": rows]))
    let job = EvaluationJob(engine: engine.engine)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
      job.cancel()
    }
    let table = try #require(engine.sheets[0].table("T"))
    let duration = ContinuousClock().measure {
      engine.loader.load(table, job)
    }
    #expect(duration < .seconds(10))
    #expect(table.invariantResult == nil)
  }

  @Test func mergesResultsOfInvariants() throws {
    let results = [
      "": "true", "true": "true", "[], true": "true", "false": "false", "true, false, []": "false",
      "[3, 1], false, [2, 1]": "[1, 2, 3]", "[5]": "[5]", "[2], true": "[2]"
    ]
    let cells = Dictionary(uniqueKeysWithValues: results.keys.sorted().enumerated().map {
      ("A\($0 + 1)", "=merge-invariant-results(\($1))")
    })
    let engine = try self.run(self.makeWorkbook(self.makeSheet("Data", cells.merging([
      "B1": "=merge-invariant-results(1)", "B2": "=merge-invariant-results([\"x\"])",
      "B3": "@=(merge-invariant-results '(1 0) #f)"
    ]) { old, _ in old })))
    for (index, arguments) in results.keys.sorted().enumerated() {
      #expect(try self.text(engine, "A\(index + 1)") == results[arguments])
    }
    #expect(try self.text(engine, "B1").hasPrefix("error: "))
    #expect(try self.text(engine, "B2").hasPrefix("error: "))
    #expect(try self.text(engine, "B3") == "(0 1)")
    let merged = "t => merge-invariant-results(unique-column-values(t, 0), table-size(t) < 3)"
    #expect(try self.checked(merged, columns: self.people).invariantResult == .violated([1, 4]))
  }

  @Test func regionsBecomeTables() throws {
    let engine = try self.run(self.makeWorkbook(
      self.makeSheet("Data", [
        "A1": "item", "B1": "price", "A2": "Tea", "B2": "2.5", "A3": "Mate", "B3": "=B2 * 2",
        "A4": "Water", "B4": "=1 / 0", "A5": "Milk", "B5": "free",
        "D1": "=table-size(self.Items)", "D2": "=self.Items.price[1]",
        "D3": "=self.Items.valid?[2]"
      ], tables: [TableDefinition(name: "Items", source: self.region("A1:B20"))])))
    #expect(try self.text(engine, "D1") == "4")
    #expect(try self.text(engine, "D2") == "5" || self.text(engine, "D2") == "5.0")
    #expect(try self.text(engine, "D3") == "false")
    let content = try #require(try self.load(engine, "Items").content)
    #expect(content.columns == [TableColumn("item", .string), TableColumn("price", .double)])
    #expect(content.valid == [true, true, false, false])
  }

  @Test func programsMakeTables() throws {
    let engine = try self.run(self.makeWorkbook(
      self.makeSheet("Data", ["A1": "2", "B1": "=self.Second.x[1]", "B2": "=self.Bad"], tables: [
        // The first table needs the second one, which is loaded later
        TableDefinition(name: "Second", source: .program(
          "table-filter(self.First, r => r[0] > A1)", syntax: .cs)),
        TableDefinition(name: "First", source: .program("""
          (define rows '((1) (3) (4)))
          (make-table '("x") rows)
          """, syntax: .lispkit)),
        TableDefinition(name: "Bad", source: .program("1 + 1", syntax: .cs))
      ])))
    #expect(try self.text(engine, "B1") == "4")
    #expect(try self.text(engine, "B2").contains("not a table"))
    let content = try #require(try self.load(engine, "Second").content)
    // The column `valid?` of the first table is not a column of the second one
    #expect(content.columns == [TableColumn("x", .integer)])
    #expect(content.values == [[.integer(3), .integer(4)]])
  }

  @Test func programsUseDefinitionsOfInitializers() throws {
    var workbook = try self.makeWorkbook(self.makeSheet(
      "Data", ["A1": "2", "B1": "=sum(self.Squares.x)", "B2": "=sum(self.Multiples.z)"],
      tables: [
        TableDefinition(name: "Squares", source: .program("squares", syntax: .cs)),
        TableDefinition(name: "Multiples", source: .program("multiples(A1)", syntax: .cs))
      ], initializer: """
        (define (multiples n)
          (make-table '("z") (map (lambda (i) (list (* i n))) '(1 2 3))))
        """))
    workbook.initializer.syntax = .lispkit
    workbook.initializer.source = """
      (define squares (make-table '("x") (map (lambda (i) (list (* i i))) '(1 2 3))))
      """
    let engine = try self.run(workbook)
    #expect(try self.text(engine, "B1") == "14")
    #expect(try self.text(engine, "B2") == "12")
  }

  @Test func reportsCircularReferences() throws {
    let engine = try self.run(self.makeWorkbook(
      self.makeSheet("Data", ["A1": "x", "A2": "=table-size(self.Loop)",
                              "B1": "=table-size(self.P)"],
                     tables: [
        TableDefinition(name: "Loop", source: self.region("A1:A2")),
        TableDefinition(name: "P", source: .program("self.Q", syntax: .cs)),
        TableDefinition(name: "Q", source: .program("self.P", syntax: .cs))
      ])))
    #expect(try self.load(engine, "Loop").content?.valid == [false])
    #expect(try self.text(engine, "A2").contains("circular"))
    #expect(try self.text(engine, "B1").contains("circular"))
  }

  /// A formula that hides the error of a table that is not loaded must not keep its result.
  @Test func ignoresResultsWithoutTheTable() throws {
    let engine = try self.run(self.makeWorkbook(
      self.makeSheet("Data", ["A1": "=if-error(table-size(self.Sales), -1)", "A2": "=A1 + 1",
                              "A3": "=if-error(A2, -1) + if-error(A1, -1)"],
                     tables: [TableDefinition(name: "Sales", source: .csv(asset: "s"))])),
      ["s": TableTests.sales])
    #expect(try self.text(engine, "A3") == "7")
    #expect(try self.text(engine, "A1") == "3")
  }

  @Test func initializersCannotReadTables() throws {
    let workbook = try self.makeWorkbook(self.makeSheet(
      "Data", ["A1": "=table-size(self.Sales)"],
      tables: [TableDefinition(name: "Sales", source: .csv(asset: "s"))],
      initializer: "(define n (table-size (table-ref (current-sheet) \"Sales\")))"))
    let engine = try EngineWorkbook(workbook, assets: Assets(["s": TableTests.sales]))
    let outcome = engine.run(EvaluationJob(engine: engine.engine))
    #expect(outcome.sheets[workbook.sheets[0].id]?.error?.contains("Data.Sales") ?? false)
    #expect(try self.text(engine, "A1") == "3")
  }

  @Test func changesReachTables() throws {
    let workbook = try self.makeWorkbook(self.makeSheet(
      "Data", ["A1": "n", "A2": "1", "B1": "=sum(self.Numbers.n)", "B2": "=sum(self.Doubled.n)"],
      tables: [
        TableDefinition(name: "Numbers", source: self.region("A1:A9")),
        TableDefinition(name: "Doubled", source: .program(
          "table-append(self.Numbers, self.Numbers)", syntax: .cs))
      ]))
    let engine = try self.run(workbook)
    let id = workbook.sheets[0].id
    #expect(try self.text(engine, "B2") == "2")
    let a3 = try self.position("A3")
    engine.sheets[0].set(try CellContent(input: "4"), at: a3)
    engine.invalidate([id: [a3]])
    #expect(try self.text(engine, "B1") == "5" && self.text(engine, "B2") == "10")
    // If tables are only loaded on request, they keep their rows, except for those from regions
    engine.refreshesTables = false
    engine.sheets[0].set(try CellContent(input: "5"), at: a3)
    engine.invalidate([id: [a3]])
    #expect(try self.text(engine, "B1") == "6" && self.text(engine, "B2") == "10")
    #expect(!(engine.sheets[0].table("Numbers")?.isOutdated ?? true))
    #expect(engine.sheets[0].table("Doubled")?.isOutdated ?? false)
    engine.invalidateTables { _ in true }
    #expect(try self.text(engine, "B1") == "6" && self.text(engine, "B2") == "12")
  }

  // MARK: - Model

  private func makeTrust() throws -> CodeTrust {
    return CodeTrust(defaults: try #require(UserDefaults(suiteName: "test." + UUID().uuidString)))
  }

  private func text(_ model: WorkbookModel, _ name: String) throws -> String? {
    return model.state(of: try self.position(name), sheet: model.workbook.sheets[0].id)?.text
  }

  @Test func importsFiles() async throws {
    let model = WorkbookModel(codeTrust: try self.makeTrust())
    let undo = UndoManager()
    undo.groupsByEvent = false
    model.undoManager = undo
    func change<T>(_ change: () throws -> T) rethrows -> T {
      undo.beginUndoGrouping()
      defer {
        undo.endUndoGrouping()
      }
      return try change()
    }
    let sheet = try change { try model.addSheet(named: "Sheet1") }
    try change {
      try model.setCell("=sum(self.sales_2026.amount)", at: self.position("A1"), sheet: sheet)
    }
    let id = try change {
      try model.importTable(from: Data("amount\n1\n2\n".utf8), fileName: "sales 2026.csv",
                            toSheet: sheet)
    }
    await model.waitUntilIdle()
    #expect(model.workbook.sheets[0].tables.map(\.name) == ["sales_2026"])
    #expect(model.workbook.assets.entries.map(\.name) == ["sales 2026.csv"])
    #expect(model.tableState(id).content?.rowCount == 2)
    #expect(try self.text(model, "A1") == "3")
    try change { try model.removeTable(id, ofSheet: sheet, includingAsset: true) }
    await model.waitUntilIdle()
    #expect(model.workbook.assets.entries.isEmpty && model.newAssets.isEmpty)
    #expect(model.state(of: try self.position("A1"), sheet: sheet)?.error != nil)
    undo.undo()
    await model.waitUntilIdle()
    #expect(try self.text(model, "A1") == "3")
    #expect(model.newAssets.count == 1)
    #expect(throws: WorkbookModel.ModelError.self) {
      try model.importTable(from: Data(), fileName: "notes.txt", toSheet: sheet)
    }
    #expect(throws: WorkbookModel.ModelError.self) {
      try model.addTable(TableDefinition(name: "sales_2026", source: .json(asset: "x")),
                         toSheet: sheet)
    }
    #expect(throws: WorkbookModel.ModelError.self) {
      try model.addTable(TableDefinition(name: "A1", source: .json(asset: "x")), toSheet: sheet)
    }
  }

  @Test func findsAssetsForTables() {
    let names = ["b.tsv", "Data/a.CSV", "c.tab", "d.json", "e.yml", "f.yaml", "g.sqlite", "h.db",
                 "notes.txt", "image.png", "csv", "Data.csv/readme"]
    let assets = AssetCatalog(names.map { AssetCatalog.Entry(name: $0) })
    #expect(TableReader.suitableAssets(assets) ==
              ["b.tsv", "c.tab", "d.json", "Data/a.CSV", "e.yml", "f.yaml", "g.sqlite", "h.db"])
    #expect(TableReader.suitableAssets(AssetCatalog()).isEmpty)
  }

  /// The user adds files to the assets first, and then makes tables from them.
  @Test func makesTablesFromAssets() async throws {
    let model = WorkbookModel(codeTrust: try self.makeTrust())
    let undo = UndoManager()
    undo.groupsByEvent = false
    model.undoManager = undo
    func change<T>(_ change: () throws -> T) async throws -> T {
      undo.beginUndoGrouping()
      let result = Result { try change() }
      undo.endUndoGrouping()
      await model.waitUntilIdle()
      return try result.get()
    }
    let sheet = try await change { try model.addSheet(named: "Sheet1") }
    let file = ImportedFile(path: "sales 2026.tsv", data: Data("name\tamount\nA\t1\nB\t2\n".utf8))
    _ = try await change { try model.addAssets([file], toFolder: "Data") }
    let path = "Data/sales 2026.tsv"
    try await change { try model.setAsset(path, isLocked: true) }
    let assets = model.workbook.assets

    // Neither a folder nor a lock matters, and the file is not copied
    let id = try await change { try model.addTable(fromAsset: path, toSheet: sheet) }
    #expect(undo.undoActionName == "Add Table")
    #expect(model.workbook.assets == assets)
    let table = try #require(model.workbook.sheets[0].tables.first)
    #expect(table.id == id && table.name == "sales_2026")
    #expect(table.source == .csv(asset: path, delimiter: "\t"))
    #expect(model.tableState(id).content?.columns.map(\.name) == ["name", "amount"])
    #expect(model.tableState(id).content?.rowCount == 2)

    // Another table can use the same file, and differ in how it reads it
    let other = try await change { try model.addTable(fromAsset: path, toSheet: sheet) }
    #expect(model.workbook.sheets[0].tables.map(\.name) == ["sales_2026", "sales_20262"])
    var changed = model.workbook.sheets[0].tables[1]
    changed.source = .csv(asset: path, delimiter: ",", hasHeader: false)
    try await change { try model.setTable(changed, ofSheet: sheet) }
    #expect(model.tableState(other).content?.rowCount == 3)
    #expect(model.tableState(other).content?.columns.count == 1)
    #expect(model.tableState(id).content?.rowCount == 2)
    #expect(!model.isOnlyUser(table))

    // Both follow the file
    _ = try await change { try model.moveAsset(at: "Data", to: "Files") }
    _ = try await change { try model.moveAsset(at: "Files/sales 2026.tsv", to: "s.tsv") }
    #expect(model.workbook.sheets[0].tables.map(\.source.asset) == ["s.tsv", "s.tsv"])
    #expect(model.tableState(id).content?.rowCount == 2)
    try await change {
      try model.replaceAsset("s.tsv", with: Data("name\tamount\nA\t1\n".utf8))
    }
    #expect(model.tableState(id).content?.rowCount == 1)
    #expect(model.tableState(other).content?.rowCount == 2)

    // Without the file, the tables say so until it is back
    #expect(model.uses(ofAssets: ["s.tsv"]) == [.table(sheet, id), .table(sheet, other)])
    try await change { try model.removeAsset(at: "s.tsv") }
    #expect(model.tableState(id).error?.contains("s.tsv") ?? false)
    undo.undo()
    await model.waitUntilIdle()
    #expect(model.tableState(id).error == nil)
    #expect(model.tableState(id).content?.rowCount == 1)

    // The file stays if its tables are deleted
    try await change { try model.removeTable(id, ofSheet: sheet, includingAsset: false) }
    try await change { try model.removeTable(other, ofSheet: sheet, includingAsset: false) }
    #expect(model.workbook.sheets[0].tables.isEmpty)
    #expect(model.workbook.assets["s.tsv"] != nil)
  }

  @Test func findsDelimitersOfNewTables() async throws {
    let model = WorkbookModel(codeTrust: try self.makeTrust())
    let sheet = try model.addSheet(named: "Sheet1")
    let data = Data("name;price\nA;1,5\n".utf8)
    _ = try model.addAssets([ImportedFile(path: "a.csv", data: data)], toFolder: "")
    try model.addTable(fromAsset: "a.csv", toSheet: sheet)
    let id = try model.importTable(from: Data("a|b\n1|2\n".utf8), fileName: "b.tsv", toSheet: sheet)
    #expect(model.workbook.sheets[0].tables.map(\.source) ==
              [.csv(asset: "a.csv", delimiter: ";"), .csv(asset: "b.tsv", delimiter: "|")])
    // The delimiter belongs to the table, and a new file does not change it
    try model.replaceAsset("b.tsv", with: Data("a,b\n1,2\n".utf8))
    await model.waitUntilIdle()
    #expect(model.workbook.sheets[0].tables[1].source == .csv(asset: "b.tsv", delimiter: "|"))
    #expect(model.tableState(id).content?.columns.map(\.name) == ["a,b"])
  }

  @Test func explainsUnsuitableAssets() async throws {
    let model = WorkbookModel(codeTrust: try self.makeTrust())
    let sheet = try model.addSheet(named: "Sheet1")
    // An empty file is a database without tables
    _ = try model.addAssets([ImportedFile(path: "empty.sqlite", data: Data()),
                             ImportedFile(path: "bad.json", data: Data("{".utf8)),
                             ImportedFile(path: "notes.txt", data: Data("x".utf8))], toFolder: "")
    #expect(throws: WorkbookModel.ModelError.unknownFileType("notes.txt")) {
      try model.addTable(fromAsset: "notes.txt", toSheet: sheet)
    }
    #expect(throws: WorkbookModel.ModelError.unknownAsset("x.csv")) {
      try model.addTable(fromAsset: "x.csv", toSheet: sheet)
    }
    #expect(model.workbook.sheets[0].tables.isEmpty)
    let bad = try model.addTable(fromAsset: "bad.json", toSheet: sheet)
    let empty = try model.addTable(fromAsset: "empty.sqlite", toSheet: sheet)
    await model.waitUntilIdle()
    #expect(model.tableState(bad).error != nil)
    #expect(model.tableState(empty).error?.contains("The database has no tables.") ?? false)
  }

  @Test func savesAssets() async throws {
    let trust = try self.makeTrust()
    let document = WorkbookDocument(codeTrust: trust)
    document.start()
    let model = try #require(document.model)
    let sheet = try #require(model.workbook.sheets.first?.id)
    let data = Data(TableTests.sales.utf8)
    let id = try model.importTable(from: data, fileName: "Sales.csv", toSheet: sheet)
    let files = WorkbookFiles()
    let root = try files.write(try document.makeSnapshot(), previous: nil)
    #expect(try files.data(ofAsset: "Sales.csv") == data)

    // The opened document can remove the file, save, and bring it back
    let opened = WorkbookFiles()
    let snapshot = try opened.read(root)
    #expect(snapshot.workbook == model.workbook.withoutDigests)
    let other = WorkbookModel(opening: snapshot.workbook, assets: opened, codeTrust: trust)
    let undo = UndoManager()
    other.undoManager = undo
    await other.waitUntilIdle()
    #expect(other.tableState(id).content?.rowCount == 3)
    try other.removeTable(id, ofSheet: sheet, includingAsset: true)
    let without = try opened.write(WorkbookSnapshot(workbook: other.workbook,
                                                    newAssets: other.newAssets), previous: root)
    #expect(try WorkbookFiles().read(without).workbook.assets.entries.isEmpty)
    undo.undo()
    let restored = try opened.write(WorkbookSnapshot(workbook: other.workbook,
                                                     newAssets: other.newAssets), previous: without)
    #expect(try WorkbookFiles().read(restored).workbook == snapshot.workbook)
    await other.waitUntilIdle()
    #expect(other.tableState(id).content?.rowCount == 3)
  }

  @Test func untrustedWorkbooksShowFilesOnly() async throws {
    let program = TableDefinition(name: "Program", source: .program("make-table([\"x\"], [[1]])",
                                                                    syntax: .cs))
    let checked = TableDefinition(name: "Checked", columns: TableTests.salesColumns,
                                  invariant: TableInvariant(columns: ["amount"],
                                                            predicate: "a => a >= 0"),
                                  source: .csv(asset: "s"))
    let workbook = try self.makeWorkbook(
      self.makeSheet("Data", ["A1": "=table-size(self.Checked)"], tables: [program, checked]))
    let model = WorkbookModel(opening: workbook, assets: Assets(["s": TableTests.sales]),
                              codeTrust: try self.makeTrust())
    await model.waitUntilIdle()
    #expect(!model.isTrusted && model.code.count == 3)
    #expect(model.tableState(program.id).isPending)
    #expect(model.tableState(checked.id).isUnchecked)
    #expect(model.tableState(checked.id).content?.valid == [true, true, false])
    #expect(try self.text(model, "A1") == "")
    model.trust()
    await model.waitUntilIdle()
    #expect(model.tableState(program.id).content?.rowCount == 1)
    #expect(model.tableState(checked.id).content?.valid == [true, false, false])
    #expect(try self.text(model, "A1") == "3")
  }

  @Test func tableInvariantsNeedTrust() async throws {
    let table = TableDefinition(name: "T", tableInvariant: WholeTableInvariant(
      predicate: "t => false"), source: .csv(asset: "s"))
    let model = WorkbookModel(
      opening: try self.makeWorkbook(self.makeSheet("Data", tables: [table])),
      assets: Assets(["s": TableTests.sales]), codeTrust: try self.makeTrust())
    await model.waitUntilIdle()
    #expect(!model.isTrusted && model.code.count == 1)
    let state = model.tableState(table.id)
    #expect(state.isUnchecked && state.invariantResult == nil && state.content?.rowCount == 3)
    model.trust()
    await model.waitUntilIdle()
    #expect(model.tableState(table.id).isViolatedAsWhole)
    #expect(!model.tableState(table.id).isUnchecked)
  }

  @Test func editsDefinitions() async throws {
    let model = WorkbookModel(codeTrust: try self.makeTrust())
    let sheet = try model.addSheet(named: "Sheet1")
    for (name, input) in ["A1": "n", "A2": "1", "B1": "m", "B2": "x",
                          "D1": "=table-columns(self.T)", "D2": "=table-size(self.T)"] {
      try model.setCell(input, at: self.position(name), sheet: sheet)
    }
    var table = TableDefinition(name: "T", source: try self.region("A1:A2"))
    try model.addTable(table, toSheet: sheet)
    await model.waitUntilIdle()
    #expect(model.tableState(table.id).content?.columns.map(\.name) == ["n"])
    table.source = try self.region("A1:B2")
    try model.setTable(table, ofSheet: sheet)
    await model.waitUntilIdle()
    #expect(model.tableState(table.id).content?.columns.map(\.name) == ["n", "m"])
    #expect(try self.text(model, "D1")?.contains("m") ?? false)
    // The region follows its cells
    try await model.apply(.insertRows(at: 0, count: 2), toSheet: sheet)
    await model.waitUntilIdle()
    #expect(model.workbook.sheets[0].tables[0].source == (try self.region("A3:B4")))
    #expect(model.tableState(table.id).content?.rowCount == 1)
    #expect(try self.text(model, "D4") == "1")
    let copy = TableDefinition(name: "Copy", source: .program("self.T", syntax: .cs))
    try model.addTable(copy, toSheet: sheet)
    await model.waitUntilIdle()
    model.setTableRefresh(.manual)
    try model.setCell("2", at: self.position("A4"), sheet: sheet)
    await model.waitUntilIdle()
    #expect(model.tableState(table.id).content?.values.first == [.integer(2)])
    #expect(model.tableState(copy.id).isOutdated)
    #expect(model.tableState(copy.id).content?.values.first == [.integer(1)])
    try await model.refreshTables(copy.id)
    await model.waitUntilIdle()
    #expect(model.tableState(copy.id).content?.values.first == [.integer(2)])
  }

  @Test func stopsTables() async throws {
    let model = WorkbookModel(codeTrust: try self.makeTrust())
    let sheet = try model.addSheet(named: "Sheet1")
    let table = TableDefinition(name: "T", source: .program("(let loop () (loop))",
                                                            syntax: .lispkit))
    try model.addTable(table, toSheet: sheet)
    while model.activity != .calculating {
      try await Task.sleep(for: .milliseconds(5))
    }
    try await Task.sleep(for: .milliseconds(100))
    model.stop()
    await model.waitUntilIdle()
    #expect(model.tableState(table.id).error?.contains("stopped") ?? false)
    // Other changes do not start it again
    try model.setCell("=if-error(table-size(self.T), 7)", at: self.position("A1"), sheet: sheet)
    await model.waitUntilIdle()
    #expect(try self.text(model, "A1") == "7")
  }
}
