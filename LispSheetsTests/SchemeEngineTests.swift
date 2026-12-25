//
//  SchemeEngineTests.swift
//  LispSheetsTests
//

import Testing
import LispKit
import LispKitCS
@testable import LispSheets

@MainActor
struct SchemeEngineTests {

  @Test func evaluatesScheme() throws {
    let engine = try SchemeEngine()
    let evaluation = engine.evaluate("(define (square x) (* x x)) (map square '(1 2 3))")
    #expect(evaluation.value == "(1 4 9)")
    #expect(evaluation.error == nil)
  }

  @Test func capturesOutput() throws {
    let engine = try SchemeEngine()
    _ = engine.evaluate("(display \"hello\")")
    #expect(engine.console.output == "hello")
  }

  @Test func reportsErrors() throws {
    let engine = try SchemeEngine()
    #expect(engine.evaluate("(car 1)").error != nil)
  }

  /// Formulas in cells can call procedures defined in Scheme.
  @Test func formulasUseSchemeDefinitions() throws {
    let engine = try SchemeEngine()
    _ = engine.evaluate("(define (square x) (* x x))")
    let workbook = try CSWorkbook(cs: engine.cs, env: engine.env)
    let sheet = try workbook.addSheet(named: "Sheet1")
    try sheet.set("A1", to: "7")
    try sheet.set("A2", to: "=square(A1)")
    #expect(try sheet.text("A2") == "49")
    try sheet.set("A1", to: "8")
    #expect(try sheet.text("A2") == "64")
  }

  @Test func evaluatesBothSyntaxes() throws {
    let engine = try SchemeEngine()
    #expect(engine.evaluate("twice(x) := x * 2\ntwice(4)", syntax: .cs).value == "8")
    #expect(engine.evaluate("(twice 5)").value == "10")
  }

  @Test func interpretersAreReleased() throws {
    var engine: SchemeEngine? = try SchemeEngine()
    _ = engine?.evaluate("(define (f x) (f x)) (define table (make-equal-hashtable))")
    weak let context = engine?.context
    #expect(context != nil)
    engine = nil
    #expect(context == nil)
  }
}
