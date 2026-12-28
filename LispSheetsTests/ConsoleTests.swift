//
//  ConsoleTests.swift
//  LispSheetsTests
//

import Foundation
import LispKitCS
import Testing
@testable import LispSheets

/// Tests of the console and of what the editor for code computes
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct ConsoleTests {

  private let undoManager = UndoManager()

  private func makeModel(_ cells: [String: String] = [:],
                         initializer: String = "") async throws -> WorkbookModel {
    var workbook = Workbook()
    workbook.initializer.source = initializer
    workbook.initializer.syntax = .lispkit
    workbook.sheets = [WorkbookSheet(name: "Data"), WorkbookSheet(name: "Other")]
    for (name, input) in cells {
      let pos = try #require(CellPosition(name))
      workbook.sheets[0].cells[pos] = Cell(try CellContent(input: input))
    }
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    model.undoManager = self.undoManager
    await model.waitUntilIdle()
    model.clearLog()
    return model
  }

  /// Evaluates an expression in a sheet, and returns what the console shows after it.
  private func evaluate(_ input: String,
                        _ model: WorkbookModel,
                        _ syntax: CSSyntax = .lispkit,
                        sheet: Int = 0) async -> [ConsoleLog.Entry] {
    model.clearLog()
    await model.evaluate(ConsoleExpression(input: input, syntax: syntax),
                         sheet: model.workbook.sheets[sheet].id)
    await model.waitUntilIdle()
    #expect(model.log.entries.first?.text == "> \(input)\n")
    return Array(model.log.entries.dropFirst())
  }

  private func text(_ name: String, _ model: WorkbookModel) throws -> String? {
    let pos = try #require(CellPosition(name))
    return model.state(of: pos, sheet: model.workbook.sheets[0].id)?.text
  }

  // MARK: - Expressions

  @Test func evaluatesInTheSheet() async throws {
    let model = try await self.makeModel(["A1": "20", "A2": "=A1 + 1"],
                                         initializer: "(define two 2)")
    let version = model.version
    #expect(await self.evaluate("(* two A2)", model).map(\.text) == ["⇒ 42\n"])
    #expect(await self.evaluate("A1 * 2", model, .cs).map(\.text) == ["⇒ 40\n"])
    #expect(await self.evaluate("=A1 * 3", model, .cs).map(\.text) == ["⇒ 60\n"])
    #expect(await self.evaluate("(if #f #f)", model).isEmpty)
    // Reading changes nothing
    #expect(model.version == version && !self.undoManager.canUndo)
    // Definitions stay in the sheet
    _ = await self.evaluate("(define three 3)", model)
    #expect(await self.evaluate("(+ two three)", model).map(\.text) == ["⇒ 5\n"])
    #expect(await self.evaluate("three", model, sheet: 1).map(\.kind) == [.error])
  }

  @Test func evaluatesSeveralExpressions() async throws {
    let model = try await self.makeModel()
    let entries = await self.evaluate("(define x 1) (display \"a\") (+ x 1)", model)
    #expect(entries.map(\.text).joined() == "a\n⇒ 2\n")
    #expect(entries.map(\.kind) == [.output, .value])
  }

  @Test func changesTheDocument() async throws {
    let model = try await self.makeModel(["A1": "1", "B1": "=A1 + 1"])
    let entries = await self.evaluate("""
      (import (lispsheets workbook)) (cell-set! #f "A1" 5)
      """, model)
    #expect(!entries.contains { $0.kind == .error }, "\(model.log.text)")
    #expect(try self.text("B1", model) == "6")
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(try self.text("B1", model) == "2")
  }

  @Test func showsErrors() async throws {
    let model = try await self.makeModel(["A1": "1"])
    for input in ["(unknown)", "(car 1)", "(car", "(begin (cell-set! #f \"A1\" 5) (car 1))"] {
      let entries = await self.evaluate(input, model)
      #expect(entries.map(\.kind) == [.error], "\(input): \(model.log.text)")
      #expect(!model.log.text.contains("call trace"))
      #expect(model.commandError == nil)
      #expect(try self.text("A1", model) == "1")
    }
    #expect(await self.evaluate("1 +", model, .cs).map(\.kind) == [.error])
    // The interpreter still works
    #expect(await self.evaluate("(+ 1 1)", model).map(\.text) == ["⇒ 2\n"])
  }

  @Test func stopsExpressions() async throws {
    let model = try await self.makeModel()
    await model.evaluate(ConsoleExpression(input: "(let loop () (loop))", syntax: .lispkit),
                         sheet: model.workbook.sheets[0].id)
    #expect(model.isWriting)
    model.stop()
    await model.waitUntilIdle()
    #expect(model.log.entries.last?.kind == .note)
    #expect(await self.evaluate("1", model).map(\.text) == ["⇒ 1\n"])
  }

  @Test func readsInput() {
    #expect(ConsoleExpression(input: "  ", syntax: .lispkit).isEmpty)
    #expect(ConsoleExpression(input: " = ", syntax: .cs).isEmpty)
    #expect(ConsoleExpression(input: " =f(“a”) ", syntax: .cs).source == "f(\"a\")")
    #expect(ConsoleExpression(input: "=", syntax: .lispkit).source == "=")
  }

  @Test func remembersInputs() {
    func input(_ text: String, _ syntax: CSSyntax = .lispkit) -> ConsoleExpression {
      return ConsoleExpression(input: text, syntax: syntax)
    }
    var history = InputHistory()
    #expect(history.previous(input("x")) == nil && history.next() == nil)
    for text in ["a", "b", "b"] {
      history.add(input(text))
    }
    history.add(input("b", .cs))
    #expect(history.inputs == [input("a"), input("b"), input("b", .cs)])
    #expect(history.previous(input("draft")) == input("b", .cs))
    #expect(history.previous(input("b", .cs)) == input("b"))
    #expect(history.previous(input("b")) == input("a"))
    #expect(history.previous(input("a")) == nil)
    #expect(history.next() == input("b"))
    #expect(history.next() == input("b", .cs))
    #expect(history.next() == input("draft"))
    #expect(history.next() == nil)
  }

  // MARK: - Log

  @Test func startsNewLines() {
    var log = ConsoleLog()
    log.append(.output, "a")
    log.append(.output, "b")
    log.append(.output, "")
    log.append(.input, "(f)")
    log.append(.value, "1")
    #expect(log.text == "ab\n> (f)\n⇒ 1\n")
    log.clear()
    log.append(.error, "e")
    #expect(log.text == "e\n")
    #expect(log.entries.map(\.id) == [4])
  }

  @Test func separatesRuns() {
    var log = ConsoleLog()
    log.separate()
    #expect(log.entries.isEmpty)
    log.append(.output, "a")
    log.separate()
    log.separate()
    log.append(.output, "b")
    #expect(log.entries.map(\.kind) == [.output, .separator, .output])
    #expect(log.text == "a\n\nb")
  }

  @Test func dropsOldEntries() {
    var log = ConsoleLog()
    let text = String(repeating: "x", count: ConsoleLog.limit / 4)
    for _ in 0..<10 {
      log.append(.output, text)
    }
    #expect(log.entries.map(\.id) == [6, 7, 8, 9])
    log.append(.output, String(repeating: "y", count: 2 * ConsoleLog.limit))
    #expect(log.entries.map(\.id) == [10])
  }

  @Test func keepsTheLogWhenProgramsRunAgain() async throws {
    let model = try await self.makeModel(initializer: "(display \"hello\")")
    _ = await self.evaluate("1", model)
    try await model.runPrograms()
    await model.waitUntilIdle()
    #expect(model.log.entries.map(\.kind) == [.input, .value, .separator, .output])
    #expect(model.log.entries.last?.text == "hello" && model.output == "hello")
  }

  // MARK: - Errors of the workbook

  @Test func findsProblems() async throws {
    let model = try await self.makeModel(["B2": "=unknown", "A1": "=1 / \"a\"", "A2": "=1"],
                                         initializer: "(car 1)")
    #expect(model.problems.count == 0)
    model.findsProblems = true
    #expect(model.problems.count == 3)
    #expect(model.problems.groups.map(\.name) == ["Workbook", "Data"])
    #expect(model.problems.groups.map { $0.problems.map(\.origin) } ==
              [["Initializer"], ["A1", "B2"]])
    let sheet = model.workbook.sheets[0].id
    let pos = try #require(CellPosition("B2"))
    #expect(model.problems.groups.last?.problems.last?.source == .cell(pos, sheet))
    try model.setCell("1", at: pos, sheet: sheet)
    await model.waitUntilIdle()
    #expect(model.problems.count == 2)
  }

  @Test func countsMoreProblemsThanItShows() {
    var group = WorkbookProblems.Group(id: nil, name: "Workbook")
    var problems = WorkbookProblems()
    problems.add(group)
    #expect(problems.groups.isEmpty)
    for row in 0...WorkbookProblems.Group.limit {
      group.add(.cell(CellPosition(column: 0, row: row), SheetID()), "", "")
    }
    problems.add(group)
    #expect(problems.count == WorkbookProblems.Group.limit + 1)
    #expect(problems.groups[0].problems.count == WorkbookProblems.Group.limit)
  }

  @Test func programsPrintInTheirOwnLines() {
    let console = Console()
    console.startLine()
    console.print("a")
    console.print("b")
    #expect(console.takeUnread() == "ab")
    console.startLine()
    console.startLine()
    console.print("c\n")
    console.startLine()
    console.print("d")
    #expect(console.takeUnread() == "\nc\nd")
    #expect(console.output == "abc\nd")
  }

  // MARK: - Code

  @Test func findsLines() {
    #expect(CodeLines("").starts == [0])
    let lines = CodeLines("a\nb\r\n\rc\n")
    #expect(lines.starts == [0, 2, 5, 6, 8])
    #expect([0, 1, 2, 4, 5, 6, 8, 20].map(lines.line) == [0, 0, 1, 1, 2, 3, 4, 4])
  }

  @Test(arguments: [("", "abc"), ("abc", ""), ("abc", "aXc"), ("aaa", "aa"), ("a😀b", "a😁b"),
                    ("a\nb\nc", "a\nc"), ("😀😀", "😀"), ("x", "xyx")])
  func findsChanges(_ old: String, _ new: String) throws {
    let change = try #require(TextChange(from: old, to: new))
    let result = (old as NSString).replacingCharacters(in: change.range, with: change.replacement)
    #expect(result == new)
    #expect(TextChange(from: new, to: new) == nil)
    #expect(change.range.length <= old.utf16.count)
  }

  @Test func indentsNewLines() {
    func indentation(_ text: String, _ bracket: Int?, _ syntax: CSSyntax) -> Int {
      let text = text as NSString
      return CodeIndentation.indentation(in: text, at: text.length, bracket: bracket,
                                         syntax: syntax).count
    }
    #expect(indentation("(define (f x)", 0, .lispkit) == 2)
    #expect(indentation("(let ((x 1)", 5, .lispkit) == 6)
    #expect(indentation("(a)\n  (b", 6, .lispkit) == 4)
    #expect(indentation("  (a)", nil, .lispkit) == 0)
    #expect(indentation("  f(x) := {", 10, .cs) == 4)
    #expect(indentation("  x := 1", nil, .cs) == 2)
    #expect(indentation("", nil, .cs) == 0)
  }

  #if os(macOS)
  @Test func analyzesCode() async throws {
    await CodeAnalyzer.shared.start()
    let options = SchemeEngine.options(.lispkit)
    let analysis = try #require(CodeAnalyzer.shared.analysis(of: "(define x \"a\") ; b", options))
    #expect(analysis.diagnostics.isEmpty)
    #expect(analysis.syntaxClass(atUTF16Offset: 1) == .keyword)
    #expect(analysis.syntaxClass(atUTF16Offset: 11) == .string)
    #expect(analysis.syntaxClass(atUTF16Offset: 17) == .comment)
    let incomplete = try #require(CodeAnalyzer.shared.analysis(of: "f(x) := {",
                                                               SchemeEngine.options(.cs)))
    #expect(incomplete.hasErrors)
  }
  #endif
}
