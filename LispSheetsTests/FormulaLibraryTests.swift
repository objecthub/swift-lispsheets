//
//  FormulaLibraryTests.swift
//  LispSheetsTests
//

import Testing
import LispKit
import LispKitCS
@testable import LispSheets

/// Tests of the spreadsheet functions in `Formula.sld`. The formulas are evaluated in the
/// cell `J1` of this sheet:
///
///     A        B      C      D       E
///     Item     Price  Qty    Sold    Due
///     Pen      1.5    10     true    =date(2026, 1, 31)
///     Book     12     2      false   =date(2026, 3, 1)
///     Lamp     30            true
///     pen      n/a    4
///
@MainActor
struct FormulaLibraryTests {
  let engine: SchemeEngine
  let workbook: CSWorkbook
  let sheet: CSGridSheet

  init() throws {
    self.engine = try SchemeEngine()
    self.workbook = try CSWorkbook(cs: self.engine.cs, env: self.engine.env)
    self.sheet = try self.workbook.addSheet(named: "Data", csv: """
      Item,Price,Qty,Sold,Due
      Pen,1.5,10,true,"=date(2026, 1, 31)"
      Book,12,2,false,"=date(2026, 3, 1)"
      Lamp,30,,true,
      pen,n/a,4,,
      """)
  }

  /// Returns the value of `formula` as the formula writes it, or `error: ` and the message.
  func value(_ formula: String) throws -> String {
    try self.sheet.set("J1", to: formula)
    let result = try self.sheet.result("J1")
    if let error = result.error {
      return "error: " + error.message
    }
    return self.engine.cs.write(result.value ?? .void)
  }

  func check(_ cases: KeyValuePairs<String, String>,
             sourceLocation: SourceLocation = #_sourceLocation) throws {
    for (formula, expected) in cases {
      let actual = try self.value(formula)
      if expected == "error" {
        #expect(actual.hasPrefix("error: "), "\(formula)", sourceLocation: sourceLocation)
      } else {
        #expect(actual == expected, "\(formula)", sourceLocation: sourceLocation)
      }
    }
  }

  @Test func math() throws {
    try self.check([
      "=sum(B2:B5)": "43.5",
      "=sum(C2:C5)": "16",
      "=sum(B*)": "43.5",
      "=sum(C2:C5, 4, [1, 2])": "23",
      "=sum(1 / 3, 1 / 6)": "0.5",
      "=sum()": "0",
      "=product(C2:C5)": "80",
      "=min(B2:B5)": "1.5",
      "=max(B2:B5, 50)": "50.0",
      "=min(3, 2)": "2",
      "=min(A2:A5)": "error: min: there are no numbers",
      "=round-to(2.5)": "3.0",
      "=round-to(-2.5)": "-3.0",
      "=round-to(-0.4)": "0.0",
      "=round-to(1.005, 2)": "1.01",
      "=round-to(1234.5, -2)": "1200.0",
      "=round-to(1250, -2)": "1300",
      "=round-to(2 / 3, 2)": "0.67",
      "=round-to(0.1 + 0.2, 1)": "0.3",
      "=round-up(1.1, 2)": "1.1",
      "=round-up(1.101, 2)": "1.11",
      "=round-up(-1.101, 2)": "-1.11",
      "=round-down(1.15, 2)": "1.15",
      "=round-down(1.159, 2)": "1.15",
      "=round-down(-7.9)": "-7.0",
      "=round-to(1.0e300, 5)": "1e+300",
      "=round-to(12.5, 1.5)": "error: round-to: 1.5 is not an integer",
      "=sum-if(A2:A5, \"pen\", C2:C5)": "14",
      "=sum-if(B2:B5, \">=12\")": "42",
      "=sum-if(B2:B4, x => x < 20)": "13.5",
      "=sum-if(A*, \"pen\", C*)": "14",
      "=sum-if(A2:A5, \"pen\", C2:C4)": "error",
      "=sum-if(A*, \"pen\", C2:C5)": "error"
    ])
  }

  @Test func statistics() throws {
    try self.check([
      "=count(B1:B5)": "3",
      "=count(A1, B2, C4)": "1",
      "=count-all(C1:C5)": "4",
      "=count-blank(C1:E5)": "4",
      "=count-if(A2:A5, \"PEN\")": "2",
      "=count-if(A2:A5, \"<>pen\")": "2",
      "=count-if(C2:C5, 10)": "1",
      "=count-if(C2:C5, \"<=4\")": "2",
      "=count-if(D2:D5, true)": "2",
      "=count-if(A2:A5, \">c\")": "3",
      "=count-if(E2:E5, date(2026, 3, 1))": "1",
      "=average(B2:B5)": "14.5",
      "=average([1, 2])": "1.5",
      "=average([1, 3])": "2",
      "=average(A2:A5)": "error: average: there are no numbers",
      "=average-if(A2:A5, \"pen\", C2:C5)": "7",
      "=average-if(A2:A5, \"desk\", C2:C5)": "error",
      "=median(C2:C5)": "4",
      "=median([4, 1, 2, 3])": "2.5",
      "=variance([1, 2, 3, 4])": "1.6666666666666667",
      "=stdev([2, 4, 6])": "2.0",
      "=stdev([2])": "error: stdev: at least 2 numbers are needed",
      "=large(B2:B5, 1)": "30",
      "=small(B2:B5, 2)": "12",
      "=large(B2:B5, 4)": "error",
      "=rank(12, B2:B5)": "2",
      "=rank(1.5, B2:B5, true)": "1",
      "=rank(5, [7, 5, 5, 1])": "2",
      "=rank(8, B2:B5)": "error"
    ])
  }

  @Test func logic() throws {
    try self.check([
      "=all-true(D2:D5)": "false",
      "=any-true(D2:D5)": "true",
      "=all-true(B2 > 1, B3 > 1)": "true",
      "=all-true(1)": "error: all-true: 1 is not a boolean",
      "=if-error(1 / 0, \"none\")": "\"none\"",
      "=if-error(B2 + B5, 0)": "0",
      "=if-error(B2, 1 / 0)": "1.5",
      "=if-blank(C4, 7)": "7",
      "=if-blank(C2, 1 / 0)": "10"
    ])
  }

  @Test func text() throws {
    try self.check([
      "=left(A2)": "\"P\"",
      "=left(\"spread\", 3)": "\"spr\"",
      "=left(\"ab\", 5)": "\"ab\"",
      "=right(\"sheet\", 2)": "\"et\"",
      "=right(\"ab\", 5)": "\"ab\"",
      "=mid(\"spreadsheet\", 6, 5)": "\"sheet\"",
      "=mid(\"abc\", 5, 2)": "\"\"",
      "=left(\"abc\", -1)": "error",
      "=left(C2, 1)": "\"1\"",
      "=upper(A2) & lower(A3) & upper(C4)": "\"PENbook\"",
      "=trim(\"  two   words \")": "\"two words\"",
      "=join-text(\", \", A2:A4, C4, 5)": "\"Pen, Book, Lamp, 5\"",
      "=join-text(\"-\", C4)": "\"\"",
      "=substitute(\"a-b-c\", \"-\", \"+\")": "\"a+b+c\"",
      "=substitute(A2, \"P\", \"H\") & A2": "\"HenPen\"",
      "=to-number(\" 12.5 \")": "12.5",
      "=to-number(\"-3\")": "-3",
      "=to-number(\"1/2\")": "error: to-number: \"1/2\" is not a number",
      "=to-number(\"-\")": "error",
      "=to-number(B5)": "error"
    ])
  }

  @Test func dates() throws {
    try self.check([
      "=[year(E2), month(E2), day(E2)]": "[2026, 1, 31]",
      "=weekday(E2)": "6",
      "=weekday(date(2026, 3, 2))": "1",
      "=days-between(E2, E3)": "29",
      "=days-between(E3, E2)": "-29",
      "=days-between(date(2023, 12, 31), date(2025, 1, 1))": "367",
      "=add-months(E2, 1) == date(2026, 2, 28)": "true",
      "=add-months(date(2024, 1, 31), 1) == date(2024, 2, 29)": "true",
      "=add-months(E2, 11) == date(2026, 12, 31)": "true",
      "=add-months(E2, -2) == date(2025, 11, 30)": "true",
      "=date(2026, 2, 30)": "error",
      "=today() <= now()": "true",
      "=days-between(today(), now())": "0"
    ])
  }

  @Test func lookup() throws {
    try self.check([
      "=lookup(\"Book\", A2:A5, B2:B5)": "12",
      "=lookup(\"book\", A*, C*)": "2",
      "=lookup(\"Lamp\", A2:A5, C2:C5)": "{}",
      "=lookup(\"desk\", A2:A5, B2:B5)": "error: lookup: cannot find \"desk\"",
      "=lookup(\"desk\", A2:A5, B2:B5, 0)": "0",
      "=lookup(12, B2:B5, A2:A5)": "\"Book\"",
      "=lookup(C4, C2:C5, A2:A5, \"none\")": "\"none\"",
      "=match-index(\"lamp\", A2:A5)": "2",
      "=match-index(9, [7, 8, 9])": "2",
      "=match-index(9, [7, 8], -1)": "-1",
      "=cell-at(A2:C5, 1, 1)": "12",
      "=cell-at(A2:A5, match-index(30, B2:B5))": "\"Lamp\"",
      "=cell-at(B*, 2)": "12",
      "=cell-at(A2:C5, 4, 0)": "error",
      "=cell-at(A2:C5, -1)": "error"
    ])
  }

  /// Blanks and text are skipped in ranges, text arguments are errors, and errors in cells
  /// are the result unless they are caught.
  @Test func blanksTextAndErrors() throws {
    try self.check([
      "=sum(C4, 1)": "1",
      "=sum(B5, 1)": "error: sum: \"n/a\" is not a number",
      "=sum(\"1\")": "error: sum: \"1\" is not a number",
      "=sum(D2:D5)": "0",
      "=sum(B5:B5, 1)": "1",
      "=product()": "1",
      "=average([{}, \"x\", 4])": "4"
    ])
    try self.sheet.set("C4", to: "=1 / 0")
    #expect(try self.value("=sum(C2:C5)").hasPrefix("error: "))
    #expect(try self.value("=count(C2:C5)").hasPrefix("error: "))
    #expect(try self.value("=if-error(sum(C2:C5), -1)") == "-1")
    // `cell-at` reads only one cell
    #expect(try self.value("=cell-at(C2:C5, 0)") == "10")
  }

  /// Columns of tables have a single type, so they contain blanks, but no mix of numbers and
  /// text.
  @Test func tableColumns() throws {
    let stock = try self.workbook.addSheet(named: "Stock", csv: """
      Item,Qty
      Pen,10
      Book,2
      Lamp,
      pen,4
      """)
    try stock.defineTable(named: "Items", area: CSArea(columns: 0...1, rows: 0...4))
    try self.check([
      "=sum(Stock.Items.Qty)": "16",
      "=count-blank(Stock.Items.Qty)": "1",
      "=lookup(\"Book\", Stock.Items.Item, Stock.Items.Qty)": "2",
      "=sum-if(Stock.Items.Item, \"pen\", Stock.Items.Qty)": "14"
    ])
  }

  /// These tests use sheets of LispKitCS, where `#=` starts a formula in Scheme syntax.
  @Test func schemeSyntax() throws {
    try self.check([
      "#=(sum B2:B5)": "43.5",
      "#=(sum-if A2:A5 \"pen\" C2:C5)": "14",
      "#=(if-error (/ 1 0) 0)": "0",
      "#=(round-to (average B2:B5 1) 1)": "11.1"
    ])
    let evaluation = self.engine.evaluate("(sum 1 2 (vector 3 4) '(5))")
    #expect(evaluation.value == "15")
  }

  /// Formulas that call the functions are recomputed when the cells of their ranges change.
  @Test func dependencies() throws {
    #expect(try self.value("=sum(C2:C5)") == "16")
    try self.sheet.set("C4", to: "100")
    #expect(try self.sheet.text("J1") == "116")
  }

  /// A script may define a function of the same name; the library itself is not affected.
  @Test func scriptsOverrideFunctions() throws {
    _ = self.engine.evaluate("(define (sum . args) 'mine)")
    try self.check([
      "=sum(1, 2)": "mine",
      "=average([1, 3])": "2"
    ])
  }

  /// Importing `(lispkit base)` in a script brings back its `min`, as documented.
  @Test func importsInScripts() throws {
    _ = self.engine.evaluate("(import (lispkit base))")
    #expect(try self.value("=min(B2:B5)").hasPrefix("error: "))
    #expect(try self.value("=sum(B2:B5)") == "43.5")
    _ = self.engine.evaluate("(import (lispsheets formula))")
    #expect(try self.value("=min(B2:B5)") == "1.5")
  }

  /// The library may only hide the procedures of the default libraries that it extends.
  @Test func hidesOnlyMinAndMax() throws {
    let cs = self.engine.cs
    let defaults = try #require(try cs.makeEnvironment().environment)
    let functions = try cs.makeEnvironment(importing: [FormulaLibrary.name]).environment
    let without = try #require(try cs.makeEnvironment(importing: []).environment)
    let names = try #require(functions).boundSymbols.filter { without.isUndefined($0) }
    #expect(names.count > 40)
    #expect(Set(names.filter { !defaults.isUndefined($0) }.map { $0.identifier }) ==
            ["min", "max"])
  }
}
