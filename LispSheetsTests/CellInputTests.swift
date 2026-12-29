//
//  CellInputTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
import LispKit
import LispKitCS
@testable import LispSheets

/// Tests of what users type into cells, and of changes of rows and columns
@MainActor
struct CellInputTests {

  /// Inputs in the standard form, and what a cell shows for them
  @Test(arguments: [
    ("Hello", "Hello"), (" 1", " 1"), ("inf", "inf"), ("1/3", "1/3"), ("-4/5", "-4/5"),
    ("42", "42"), ("-1", "-1"), ("3.5", "3.5"), ("3.0", "3.0"), ("true", "true"),
    ("false", "false"), ("'42", "42"),
    ("'=x", "=x"), ("''", "'"), ("'2026-12-25", "2026-12-25"), ("'true", "true"),
    ("'@home", "@home"), ("'", ""), ("me@home", "me@home"), ("2026-13-25", "2026-13-25"),
    ("2026-02-30", "2026-02-30"), ("@sym", "sym"), ("'3/7", "3/7"), ("@(1 2 3)", "(1 2 3)"),
    ("@ =", "="), ("@ =>", "=>"), ("#\\a", "#\\a"), ("@()", "()"),
    ("@(a \"b c\" (1 . 2))", "(a \"b c\" (1 . 2))"), ("@#u8(1 2)", "#u8(1 2)"),
    ("123456789012345678901", "123456789012345678901"), ("'#t", "#t"),
    ("4 / 5", "4 / 5"), ("1/2/2026", "1/2/2026"), ("5/0", "5/0"), ("#hello", "#hello"),
    ("0x1F", "0x1F"), ("\"x y\"", "\"x y\""), ("[1, 2]", "[1, 2]"), ("1 // one", "1 // one"),
    ("+#t", "+#t"), ("- 5", "- 5"), ("-", "-"), ("#", "#"), ("...", "...")
  ])
  func values(input: String, text: String) throws {
    guard case .value(let value, let typed) = try CellContent(input: input) else {
      Issue.record("not a value")
      return
    }
    #expect(value.text == text)
    #expect(value.input == input)
    #expect(typed == nil)
  }

  /// The text that the user typed is kept if it is not the standard form.
  @Test(arguments: [
    ("1e3", "1000.0"), ("TRUE", "true"), ("'plain", "plain"), ("@|=|", "@ ="), ("@ sym", "@sym"),
    ("@'x", "@(quote x)"), ("@6/14", "3/7"), ("6/14", "3/7"), ("-6/14", "-3/7"), ("4/2", "2"),
    ("@42", "42"), ("+5", "5"), ("−5", "-5"), ("#xFF", "255"), ("-#xFF", "-255"), ("#b101", "5"),
    ("#t", "true"), ("#false", "false"), ("1.50", "1.5"), ("@\"text\"", "text"),
    ("@#t", "true"), ("@( 1  2 )", "@(1 2)")
  ])
  func otherForms(input: String, standard: String) throws {
    let content = try #require(try CellContent(input: input))
    #expect(content.input == input)
    guard case .value(let value, let typed) = content else {
      Issue.record("not a value")
      return
    }
    #expect(typed == input)
    #expect(value.input == standard)
    #expect(try CellContent(input: standard) == .value(value))
  }

  @Test func kindsOfValues() throws {
    func value(_ input: String) throws -> CellValue {
      guard case .value(let value, _) = try CellContent(input: input) else {
        throw InputError(message: "not a value")
      }
      return value
    }
    #expect(try value("'1/3").string == "1/3")
    #expect(try value("1/3").isNumber && value("42").isNumber && value("@1+2i").isNumber)
    #expect(try value("@sym").string == nil)
    #expect(try value("@|=|") == value("@ ="))
    #expect(try value("true") != value("'true"))
    #expect(try value("3") != value("3.0"))
    #expect(try value("1/3") == value("@1/3") && value("#e1.5") == value("3/2"))
    #expect(try value("2i") == value("@+2i") && value("-2i") == value("@-2i"))
    #expect(try value("#t").boolean == true && value("FALSE").boolean == false)
    #expect(try value("'true").boolean == nil && value("0").boolean == nil)
    #expect(try CellContent(input: "") == nil)
  }

  @Test(arguments: ["4/5", "true", "FALSE", "#t", "1e5", "-1", "2026-12-25", "#xFF", "#\\a"])
  func looksLikeValue(text: String) {
    #expect(CellValue(text).looksLikeValue)
  }

  @Test(arguments: ["", "Hello", "1/2/2026", "'42", "=A1", "@sym", "trueish", "5 apples", "#hello",
                    "\"x\""])
  func looksLikeText(text: String) {
    #expect(!CellValue(text).looksLikeValue)
  }

  @Test func onlyTextLooksLikeValue() {
    #expect(!CellValue(5).looksLikeValue && !CellValue(true).looksLikeValue)
  }

  /// Long literals cannot be edited as text, because generating and parsing them takes long.
  /// This does not apply to strings and to what the user typed.
  @Test func longValues() throws {
    func list(_ count: Int, _ element: Expr = .makeNumber(1)) throws -> CellValue {
      return try CellValue(copying: (0..<count).reduce(Expr.null) { list, _ in
        .pair(element, list)
      })
    }
    // The literal of n digits has 2n + 1 characters, and `@` is not part of it
    let count = CellValue.maxLiteralLength / 2
    #expect(try list(count - 1).input?.count == 2 * count)
    #expect(try list(count).input == nil)
    #expect(try list(count - 1, .makeNumber(10)).input == nil)
    #expect(try list(count / 4, .pair(.makeNumber(1), .null)).input?.count == count + 2)
    #expect(try list(count, .pair(.makeNumber(1), .null)).input == nil)
    #expect(try list(2, .makeString(String(repeating: "x", count: count))).input == nil)
    #expect(try list(10_000).input == nil)
    let string = String(repeating: "1 ", count: 10_000)
    #expect(CellValue(string).input == string)
    #expect(CellValue("=" + string).input == "'=" + string)
    let typed = "@(" + String(repeating: "1 ", count: count) + ")"
    #expect(try CellContent(input: typed)?.input == typed)
    // A vector that contains itself
    let vector = Collection(kind: .vector, exprs: [])
    vector.exprs = [.vector(vector), .vector(vector)]
    #expect(try CellValue(copying: .vector(vector)).hasLongLiteral)
    vector.exprs = []
  }

  @Test func dates() throws {
    let day = try CellValue(copying: .object(#require(
      CellDate(year: 2026, month: 12, day: 25).dateTime)))
    guard case .value(day, let input) = try CellContent(input: "2026-12-25") else {
      Issue.record("not a date")
      return
    }
    #expect(input == "2026-12-25")
    #expect(day.text == "2026-12-25")
    let content = try CellContent(input: "2026-07-01T08:30:00+02:00[Europe/Zurich]")
    guard case .value(let value, nil) = content else {
      Issue.record("not a date")
      return
    }
    #expect(value.text == "2026-07-01 08:30")
    // Literals of LispKit CS
    guard case .value(let zoned, _) =
            try CellContent(input: "#date[2026-07-01T08:30 Europe/Zurich]"),
          case .value(let local, _) = try CellContent(input: "#date[2026-12-25]") else {
      Issue.record("not a date")
      return
    }
    #expect(zoned == value)
    #expect(local == day)
    #expect(try CellContent(input: "#date[2026-12-25]")?.input == "#date[2026-12-25]")
    #expect(try CellContent(input: "#date[2026-02-30]") ==
              .value(CellValue("#date[2026-02-30]")))
  }

  @Test func formulas() throws {
    #expect(try CellContent(input: "=A1 + 1") == .formula("A1 + 1", syntax: .cs))
    #expect(try CellContent(input: "@=(+ A1 1)") == .formula("(+ A1 1)", syntax: .lispkit))
    #expect(CellContent.formula("(+ A1 1)", syntax: .lispkit).input == "@=(+ A1 1)")
    #expect(CellContent.straightened("@(“a” ‘b)") == "@(\"a\" 'b)")
    #expect(CellContent.straightened("“a”") == "“a”")
    #expect(CellContent.unavailable(UnknownFields()).input == nil)
  }

  @Test(arguments: ["=", "=1 +", "=(", "=1 2", "@=", "@=(+ 1", "@=1 2", "@", "@(1", "@1 2", "@)"])
  func syntaxErrors(_ input: String) {
    #expect(throws: InputError.self) {
      try CellContent(input: input)
    }
  }

  // MARK: - Rows and columns

  private func makeSheet() -> WorkbookSheet {
    var sheet = WorkbookSheet(name: "Data")
    for i in 0..<4 {
      sheet.cells[CellPosition(column: i, row: i)] = Cell(.value(CellValue(i)))
      sheet.layout.rowHeights[i] = Double(i)
      sheet.layout.columnWidths[i] = Double(i)
      sheet.styles.rows[i] = CellStyle(size: Double(i))
    }
    sheet.layout.frozenRows = 2
    sheet.layout.frozenColumns = 3
    sheet.tables = [TableDefinition(name: "T", source: .region(CellArea("B2:C4")!)),
                    TableDefinition(name: "Orders", source: .json(asset: "a.json"))]
    return sheet
  }

  @Test func insertedRows() {
    var sheet = self.makeSheet()
    sheet.apply(.insertRows(at: 1, count: 2))
    #expect(sheet.cells.keys.sorted().map(\.description) == ["A1", "B4", "C5", "D6"])
    #expect(sheet.layout.rowHeights == [0: 0, 3: 1, 4: 2, 5: 3])
    #expect(sheet.styles.rows[5] == CellStyle(size: 3))
    #expect(sheet.layout.columnWidths.count == 4)
    #expect(sheet.layout.frozenRows == 4)
    #expect(sheet.tables[0].source == .region(CellArea("B4:C6")!))
  }

  @Test func deletedColumns() {
    var sheet = self.makeSheet()
    sheet.apply(.deleteColumns(at: 2, count: 2))
    #expect(sheet.cells.keys.sorted().map(\.description) == ["A1", "B2"])
    #expect(sheet.layout.columnWidths == [0: 0, 1: 1])
    #expect(sheet.layout.frozenColumns == 2)
    #expect(sheet.layout.rowHeights.count == 4)
    #expect(sheet.tables[0].source == .region(CellArea("B2:B4")!))
  }

  @Test func hiddenColumnsAndRowsMove() {
    var sheet = WorkbookSheet(name: "Data")
    sheet.layout.hiddenColumns = IndexRanges([2...4])
    sheet.layout.hiddenRows = IndexRanges([1...1, 5...8])
    // Inserted ones are visible
    sheet.apply(.insertColumns(at: 3, count: 2))
    #expect(sheet.layout.hiddenColumns.ranges == [2...2, 5...6])
    sheet.apply(.insertColumns(at: 2, count: 1))
    #expect(sheet.layout.hiddenColumns.ranges == [3...3, 6...7])
    // The ranges become neighbors
    sheet.apply(.deleteRows(at: 2, count: 4))
    #expect(sheet.layout.hiddenRows.ranges == [1...4])
    // Something has to be visible
    sheet.layout.hiddenRows = IndexRanges([1...199])
    sheet.apply(.deleteRows(at: 0, count: 1))
    #expect(sheet.layout.rowCount == 199 && sheet.layout.hiddenRows.isEmpty)
  }

  @Test func tablesDisappearWithTheirColumnNames() {
    var sheet = self.makeSheet()
    sheet.apply(.deleteRows(at: 1, count: 1))
    #expect(sheet.tables.map(\.name) == ["Orders"])
    #expect(sheet.layout.frozenRows == 1)
  }
}
