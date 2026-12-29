//
//  FormulaTextTests.swift
//  LispSheetsTests
//

import Foundation
import LispKitCS
import Testing
@testable import LispSheets

/// Tests of where a formula contains references, and where another one fits
struct FormulaTextTests {

  /// Returns the formula for a text in which `^` is the cursor.
  private func formula(_ marked: String) throws -> (FormulaText, Int) {
    let parts = marked.components(separatedBy: "^")
    let formula = try #require(FormulaText(parts.joined(), sheet: "Main"))
    return (formula, parts[0].utf16.count)
  }

  @Test(arguments: ["", "12", "Text", "'=A1", "@A1"])
  func otherTextIsNoFormula(_ text: String) {
    #expect(FormulaText(text, sheet: "Main") == nil)
  }

  @Test(arguments: [
    "=^", "=f(1, -^", "=A1 + ^", "=sum(^", "=sum(A1, ^)", "=-^", "=[^", "=A1 > ^",
    "=if A1 > 0 then ^", "=if ^", "=not ^", "=\"ü😀\" & ^",
    "@=^", "@=(^", "@=(+ ^", "@=(+ A1 ^", "@=(+ A1 ^)", "@=(+ (f 1) ^", "@=(+ \"a)\" ^"
  ])
  func acceptsReference(_ marked: String) throws {
    let (formula, offset) = try self.formula(marked)
    #expect(formula.insertion(at: offset) == FormulaText.Insertion(
      range: NSRange(location: offset, length: 0), prefix: ""))
  }

  @Test(arguments: [
    "^=", "=A1^", "=A1+B1^", "=sum^", "=sum(A1)^", "=1^", "=^A1", "=A^1", "=\"a, ^\"", "=\"a, ^",
    "=Data.^", "=true^", "=(^ A1)",
    "=B*^", "=a+^", "=\"a)*^", "=`A1*^",
    "@^=", "@=A1 ^", "@=(+^", "@=(+ A1^", "@=(+ ^A1)", "@=(f \"a ^", "@=(+ 1 2) ^", "@=(f '^",
    "@=(f ; a ^"
  ])
  func refusesReference(_ marked: String) throws {
    let (formula, offset) = try self.formula(marked)
    #expect(formula.insertion(at: offset) == nil)
  }

  /// Operators of CS need spaces.
  @Test(arguments: [
    ("=A1+^", "=A1 + X"), ("=A1 +^", "=A1 + X"), ("=A1+ ^", nil), ("=2*^", "=2 * X"),
    ("=f(A1)/^", "=f(A1) / X"), ("=f(A1)/^)", "=f(A1) / X)"), ("=A1<=^", "=A1 <= X"),
    ("=Data.A1*^", "=Data.A1 * X"), ("=if^", "=if X"), ("=A1 *^ + B1", "=A1 * X + B1")
  ] as [(String, String?)])
  func addsSpaces(_ marked: String, _ expected: String?) throws {
    let (formula, offset) = try self.formula(marked)
    let result = formula.insertion(at: offset).map {
      (formula.text as NSString).replacingCharacters(in: $0.range, with: $0.prefix + "X")
    }
    #expect(result == expected)
  }

  private func found(_ text: String) throws -> [String] {
    let formula = try #require(FormulaText(text, sheet: "Main"))
    return formula.references.map {
      let name = (text as NSString).substring(with: $0.range)
      return "\(name) \($0.sheet ?? "-") \($0.color)"
    }
  }

  @Test(arguments: [
    ("=A1 + B2", ["A1 - 0", "B2 - 1"]),
    ("=A1 + B2 * $A$1", ["A1 - 0", "B2 - 1", "$A$1 - 0"]),
    ("=\"😀\" & sum(B2:B9", ["B2:B9 - 0"]),
    ("=Data.A1 + A1 + self.A1 + Main.A1",
     ["Data.A1 Data 0", "A1 - 1", "self.A1 - 1", "Main.A1 - 1"]),
    ("=`Q1 Data`.B2", ["`Q1 Data`.B2 Q1 Data 0"]),
    ("=x.Data.A1 + \"A1\" + a1", []),
    ("=sum(B*) + sum(*3)", ["B* - 0", "*3 - 1"]),
    ("=#REF + A1", ["A1 - 0"]),
    ("@=(+ A1 Data.B2 |Q1 Data.C3|)", ["A1 - 0", "Data.B2 Data 1", "|Q1 Data.C3| Q1 Data 2"]),
    ("@=(f 'A1 '(A1 B2) \"A1\" C1 ; D1", ["C1 - 0"])
  ])
  func findsReferences(_ text: String, _ expected: [String]) throws {
    #expect(try self.found(text) == expected)
  }

  @Test func normalizesAreas() throws {
    let formula = try #require(FormulaText("=C3:A1", sheet: "Main"))
    #expect(formula.references.first?.area == StyleArea(columns: 0...2, rows: 0...2))
  }

  @Test(arguments: [
    ("=sum(B2:B9", "=sum(B2:B9)"), ("=f([1, (2", "=f([1, (2)])"), ("=A1", "=A1"),
    ("=f(\")\"", "=f(\")\")"), ("=f(\"a", "=f(\"a"), ("=f(1))", "=f(1))"),
    ("@=(+ 1 (f A1", "@=(+ 1 (f A1))"), ("@=(f \"a", "@=(f \"a")
  ])
  func addsClosingBrackets(_ text: String, _ expected: String) throws {
    #expect(try #require(FormulaText(text, sheet: "Main")).closed == expected)
  }

  @Test func namesSelections() {
    let cell = GridSelection(CellPosition(column: 1, row: 1))
    let range = cell.extended(to: CellPosition(column: 0, row: 8))
    func name(_ selection: GridSelection,
              _ sheet: String? = nil,
              lispkit: Bool = false) -> String? {
      return FormulaText.name(of: selection, sheet: sheet, syntax: lispkit ? .lispkit : .cs)
    }
    #expect(name(cell) == "B2")
    #expect(name(range) == "A2:B9")
    #expect(name(GridSelection(CellPosition(column: 1, row: 0), .columns)) == "B*")
    #expect(name(GridSelection(CellPosition(column: 0, row: 2), .rows)) == "*3")
    #expect(name(GridSelection(CellPosition(column: 0, row: 0), .sheet)) == nil)
    #expect(name(cell, "Data") == "Data.B2")
    #expect(name(cell, "Q1 Data") == "`Q1 Data`.B2")
    #expect(name(cell, "A1") == "`A1`.B2")
    #expect(name(range, "Data", lispkit: true) == "Data.A2:B9")
    #expect(name(cell, "Q1 Data", lispkit: true) == "|Q1 Data.B2|")
  }

  @Test(arguments: [
    ("=A1", ["$A$1", "A$1", "$A1", "A1"]),
    ("=A1:B2", ["$A$1:$B$2", "A$1:B$2", "$A1:$B2", "A1:B2"]),
    ("=B*", ["$B*", "B*", "$B*", "B*"]),
    ("=Data.A1", ["$A$1", "A$1", "$A1", "A1"])
  ])
  func togglesDollars(_ text: String, _ expected: [String]) throws {
    var text = text
    for name in expected {
      let formula = try #require(FormulaText(text, sheet: "Main"))
      let toggled = try #require(formula.togglingDollars(at: text.utf16.count))
      #expect(toggled.name == name)
      text = (text as NSString).replacingCharacters(in: toggled.range, with: toggled.name)
    }
  }
}
