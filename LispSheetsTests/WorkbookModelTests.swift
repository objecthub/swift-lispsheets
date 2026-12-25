//
//  WorkbookModelTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
import LispKit
import LispKitCS
@testable import LispSheets

/// Tests of evaluation in the background, stopping, and trust. A test that hangs because
/// something is not stopped fails after a minute.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct WorkbookModelTests {

  static let endless = "(let loop () (loop))"

  private func position(_ name: String) throws -> WorkbookModel.Position {
    let ref = try #require(CSReferenceName.parse(name))
    return WorkbookModel.Position(column: try #require(ref.from.column),
                                  row: try #require(ref.from.row))
  }

  private func makeModel(_ cells: [(String, String)] = []) async throws -> WorkbookModel {
    let model = WorkbookModel(engine: try SchemeEngine(), codeTrust: try self.makeTrust())
    try await model.addSheet(named: "Sheet1")
    for (name, input) in cells {
      try await model.setCell(input, at: self.position(name), sheet: 0)
    }
    return model
  }

  private func makeTrust() throws -> CodeTrust {
    return CodeTrust(defaults: try #require(UserDefaults(suiteName: "test." + UUID().uuidString)))
  }

  private func text(_ name: String, _ model: WorkbookModel) throws -> String? {
    return model.sheets[0].cells[try self.position(name)]?.text
  }

  private func status(_ name: String, _ model: WorkbookModel) throws -> WorkbookModel.Status {
    return model.status(of: try self.position(name), sheet: 0)
  }

  private func wait(until condition: () throws -> Bool) async throws {
    while try !condition() {
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  // MARK: - Jobs

  @Test func jobsRunOffTheMainThread() async throws {
    let engine = try SchemeEngine()
    let result = Box()
    await EvaluationJob(engine: engine).run { _ in
      result.set(Thread.isMainThread ? "main" : engine.evaluate("(+ 1 2)").value)
    }
    #expect(result.value == "3")
  }

  @Test func jobsCancelledBeforeTheyRunEnd() async throws {
    let engine = try SchemeEngine()
    let job = EvaluationJob(engine: engine)
    job.cancel()
    // The work does not check `isCancelled`: repeating the abort stops it nevertheless
    await job.run { _ in
      _ = engine.evaluate(WorkbookModelTests.endless)
    }
    #expect(engine.evaluate("(+ 1 2)").value == "3")
  }

  /// Aborts that arrive when an evaluation starts or ends must not affect the next job.
  @Test func cancellingAtAnyTimeKeepsTheEngineUsable() async throws {
    let engine = try SchemeEngine()
    for i in 0..<200 {
      let job = EvaluationJob(engine: engine)
      DispatchQueue.global().asyncAfter(deadline: .now() + .microseconds(i * 10)) {
        job.cancel()
      }
      await job.run { job in
        for _ in 0..<20 where !job.isCancelled {
          _ = engine.evaluate("(+ 1 2)")
        }
      }
    }
    #expect(engine.evaluate("(+ 1 2)").value == "3")
  }

  // MARK: - Scripts and formulas

  @Test func computesFormulas() async throws {
    let model = try await self.makeModel([("A1", "7"), ("A2", "=square(A1)")])
    model.script = "(define (square x) (* x x)) (display \"defined\")"
    try await model.runScript()
    await model.waitUntilIdle()
    #expect(try self.text("A2", model) == "49")
    #expect(model.console == "defined")
    #expect(model.evaluation?.error == nil)
    try await model.setCell("8", at: self.position("A1"), sheet: 0)
    await model.waitUntilIdle()
    #expect(try self.text("A2", model) == "64")
    #expect(model.sheets[0].cells[try self.position("A2")]?.dependencies == ["Sheet1.A1"])
  }

  @Test func reportsErrors() async throws {
    let model = try await self.makeModel([("A1", "=1 / 0")])
    await model.waitUntilIdle()
    #expect(model.sheets[0].cells[try self.position("A1")]?.error != nil)
    await #expect(throws: (any Error).self) {
      try await model.setCell("=1 +", at: self.position("A1"), sheet: 0)
    }
    #expect(model.sheets[0].cells[try self.position("A1")]?.input == "=1 / 0")
  }

  @Test func formulasFollowInsertedRows() async throws {
    let model = try await self.makeModel([("A1", "7"), ("A2", "=A1 + 1")])
    try await model.apply(.insertRows(at: 0, count: 1), toSheet: 0)
    await model.waitUntilIdle()
    #expect(model.sheets[0].cells[try self.position("A1")] == nil)
    #expect(model.sheets[0].cells[try self.position("A3")]?.input == "=A2 + 1")
    #expect(try self.text("A3", model) == "8")
  }

  @Test func stopsScripts() async throws {
    let model = try await self.makeModel([("A1", "=1 + 1")])
    model.script = "(display \"started\") " + WorkbookModelTests.endless
    try await model.runScript()
    #expect(model.activity == .runningScript)
    // The output appears while the script runs
    try await self.wait { model.console == "started" }
    model.stop()
    #expect(model.isStopping)
    await model.waitUntilIdle()
    #expect(model.evaluation?.error == "The script was stopped.")
    #expect(try self.text("A1", model) == "2")
  }

  @Test func changesWaitForScripts() async throws {
    let model = try await self.makeModel()
    model.script = WorkbookModelTests.endless
    try await model.runScript()
    let position = try self.position("A1")
    let change = Task {
      try await model.setCell("5", at: position, sheet: 0)
    }
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.activity == .runningScript)
    #expect(try self.text("A1", model) == nil)
    model.stop()
    try await change.value
    #expect(try self.text("A1", model) == "5")
  }

  @Test func stoppedFormulasAreSkipped() async throws {
    let model = try await self.makeModel([("A1", "#=" + WorkbookModelTests.endless)])
    #expect(model.activity == .calculating)
    // The change interrupts the endless formula, which is then computed again
    try await model.setCell("=1 + 2", at: self.position("A2"), sheet: 0)
    #expect(model.activity == .calculating)
    #expect(try self.status("A2", model) == .calculating)
    try await Task.sleep(for: .milliseconds(100))
    model.stop()
    await model.waitUntilIdle()
    #expect(try self.status("A1", model) == .stopped)
    #expect(try self.status("A2", model) == .notCalculated)
    // The next recalculation skips the stopped formula and reaches the other one
    try await model.setCell("=A2 * 2", at: self.position("A3"), sheet: 0)
    await model.waitUntilIdle()
    #expect(try self.status("A1", model) == .stopped)
    #expect(try self.text("A2", model) == "3")
    #expect(try self.text("A3", model) == "6")
    // Changing the formula computes it
    try await model.setCell("=4", at: self.position("A1"), sheet: 0)
    await model.waitUntilIdle()
    #expect(try self.text("A1", model) == "4")
  }

  @Test func releasedModelsStopTheirJob() async throws {
    let engine = try SchemeEngine()
    var model: WorkbookModel? = WorkbookModel(engine: engine, codeTrust: try self.makeTrust())
    weak var released = model
    model?.script = WorkbookModelTests.endless
    try await model?.runScript()
    try await self.wait { engine.context.evaluator.isRunning() }
    model = nil
    try await self.wait { released == nil && !engine.context.evaluator.isRunning() }
  }

  // MARK: - Trust

  private static let foreign = WorkbookModel.Contents(
    sheets: [(name: "Data", csv: "1,=A1 + 1\n")],
    script: "(display \"ran\")")

  @Test func codeFromFilesNeedsTrust() async throws {
    let model = try WorkbookModel(engine: try SchemeEngine(),
                                  opening: WorkbookModelTests.foreign,
                                  codeTrust: try self.makeTrust())
    #expect(!model.isTrusted && model.activity == .idle)
    #expect(model.code == ["(display \"ran\")", "Data.B1: =A1 + 1"])
    #expect(try self.text("A1", model) == "1")
    #expect(try self.status("B1", model) == .needsTrust)
    await #expect(throws: WorkbookModel.ModelError.notTrusted) {
      try await model.runScript()
    }
    await #expect(throws: WorkbookModel.ModelError.notTrusted) {
      try await model.recalculate()
    }
    // Changes are possible, but compute nothing
    try await model.setCell("5", at: self.position("A1"), sheet: 0)
    #expect(model.activity == .idle)
    #expect(try self.status("B1", model) == .needsTrust)
    #expect(model.console == "")
    model.trust()
    await model.waitUntilIdle()
    #expect(model.console == "ran")
    #expect(try self.text("B1", model) == "6")
  }

  @Test func trustIsRememberedForTheSameCode() async throws {
    let trust = try self.makeTrust()
    func open(_ contents: WorkbookModel.Contents) throws -> WorkbookModel {
      return try WorkbookModel(engine: try SchemeEngine(), opening: contents, codeTrust: trust)
    }
    let first = try open(WorkbookModelTests.foreign)
    first.trust()
    await first.waitUntilIdle()
    let second = try open(WorkbookModelTests.foreign)
    #expect(second.isTrusted)
    await second.waitUntilIdle()
    #expect(second.console == "ran")
    var changed = WorkbookModelTests.foreign
    changed.script += " (display \"more\")"
    #expect(try !open(changed).isTrusted)
    changed = WorkbookModelTests.foreign
    changed.sheets[0].csv = "1,=A1 + 2\n"
    #expect(try !open(changed).isTrusted)
    // Values are no code
    changed.sheets[0].csv = "2,=A1 + 1\n"
    let third = try open(changed)
    #expect(third.isTrusted)
    // The user's own changes are remembered when the workbook is saved
    third.script = "(display \"mine\")"
    changed.script = third.script
    #expect(try !open(changed).isTrusted)
    third.rememberTrust()
    #expect(try open(changed).isTrusted)
  }

  @Test func workbooksWithoutCodeNeedNoTrust() throws {
    let contents = WorkbookModel.Contents(sheets: [(name: "Data", csv: "1,2\n")])
    let model = try WorkbookModel(engine: try SchemeEngine(), opening: contents,
                                  codeTrust: try self.makeTrust())
    #expect(model.isTrusted)
  }
}

/// A result that a job hands to the test
nonisolated private final class Box: @unchecked Sendable {
  private(set) var value: String? = nil

  func set(_ value: String?) {
    self.value = value
  }
}
