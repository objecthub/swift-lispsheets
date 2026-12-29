//
//  CheckboxTests.swift
//  LispSheetsTests
//

import CoreGraphics
import Foundation
import Testing
import LispKitCS
@testable import LispSheets

/// Tests of checkboxes, and of converting text that looks like a value
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct CheckboxTests {

  private let undoManager = UndoManager()

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  private func selection(_ name: String) throws -> GridSelection {
    return try #require(GridSelection(name))
  }

  /// Makes a workbook with a sheet, in which the cells in `checkboxes` have the format.
  private func makeModel(_ cells: [String: String] = [:],
                         checkboxes: String? = nil,
                         initializer: String = "") async throws -> WorkbookModel {
    var sheet = WorkbookSheet(name: "Data")
    for (name, input) in cells {
      sheet.cells[try self.position(name)] = Cell(try CellContent(input: input))
    }
    if let checkboxes {
      sheet.changeStyles(in: try self.selection(checkboxes).styleArea) {
        $0.format = ValueFormat(.checkbox)
      }
    }
    sheet.initializer.syntax = .lispkit
    sheet.initializer.source = initializer
    var workbook = Workbook()
    workbook.sheets = [sheet]
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    model.undoManager = self.undoManager
    await model.waitUntilIdle()
    #expect(model.loadError == nil)
    return model
  }

  private func input(_ name: String, _ model: WorkbookModel) throws -> String? {
    return model.workbook.sheets[0].cells[try self.position(name)]?.content?.input
  }

  private func text(_ name: String, _ model: WorkbookModel) throws -> String? {
    return model.state(of: try self.position(name), sheet: model.workbook.sheets[0].id)?.text
  }

  private func checkbox(_ name: String, _ model: WorkbookModel) throws -> WorkbookModel.Checkbox? {
    return model.checkbox(at: try self.position(name), sheet: model.workbook.sheets[0].id)
  }

  private func toggle(_ name: String, _ model: WorkbookModel) async throws {
    try model.toggleCheckboxes(in: self.selection(name), sheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
  }

  private func insert(_ name: String, _ model: WorkbookModel) async throws {
    try await model.insertCheckboxes(in: self.selection(name).styleArea,
                                     ofSheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
  }

  private func undo(_ model: WorkbookModel) async {
    self.undoManager.undo()
    await model.waitUntilIdle()
  }

  // MARK: - Checkboxes

  @Test func findsCheckboxes() async throws {
    let model = try await self.makeModel(["A1": "true", "A2": "=A1", "A3": "5", "A4": "=1 + 1",
                                          "A6": "'true", "B1": "true"], checkboxes: "A1:A6")
    #expect(try self.checkbox("A1", model) == .value(true))
    #expect(try self.checkbox("A2", model) == .formula)
    #expect(try self.checkbox("A3", model) == nil && self.checkbox("A4", model) == nil)
    #expect(try self.checkbox("A5", model) == .empty)
    #expect(try self.checkbox("A6", model) == nil && self.checkbox("B1", model) == nil)
  }

  @Test func togglesOneCheckbox() async throws {
    let model = try await self.makeModel(["A1": "false", "B1": "=if A1 then 1 else 2"],
                                         checkboxes: "A1:A2")
    #expect(try self.text("B1", model) == "2")
    try await self.toggle("A1", model)
    #expect(try self.input("A1", model) == "true")
    #expect(try self.text("B1", model) == "1")
    #expect(self.undoManager.undoActionName == "Change Checkbox")
    await self.undo(model)
    #expect(try self.input("A1", model) == "false")
    #expect(try self.text("B1", model) == "2")
    try await self.toggle("A2", model)
    #expect(try self.input("A2", model) == "true")
  }

  @Test func togglesSelectedCheckboxes() async throws {
    let model = try await self.makeModel(["A1": "false", "A2": "true", "A3": "false", "A4": "=A1",
                                          "A5": "5", "B1": "false"], checkboxes: "A1:A6")
    try await self.toggle("A1:B6", model)
    #expect(try self.input("A1", model) == "true" && self.input("A2", model) == "true")
    #expect(try self.input("A3", model) == "true" && self.input("A4", model) == "=A1")
    #expect(try self.input("A5", model) == "5" && self.input("A6", model) == nil)
    // It has no format
    #expect(try self.input("B1", model) == "false")
    #expect(self.undoManager.undoActionName == "Change Checkboxes")
    await self.undo(model)
    #expect(try self.input("A1", model) == "false" && self.input("A3", model) == "false")
    #expect(!self.undoManager.canUndo)
  }

  @Test func formulasDoNotChange() async throws {
    let model = try await self.makeModel(["A1": "=1 == 1"], checkboxes: "A1")
    try await self.toggle("A1", model)
    #expect(try self.input("A1", model) == "=1 == 1")
    #expect(!self.undoManager.canUndo)
  }

  @Test func handlersRunAfterToggling() async throws {
    let model = try await self.makeModel(["A1": "false"], checkboxes: "A1", initializer: """
      (add-change-handler! #f "A1" (lambda (sheet cells)
        (cell-set! sheet "B1" (if (cell-ref (car cells)) "on" "off"))))
      """)
    try await self.toggle("A1", model)
    #expect(model.commandError == nil)
    #expect(try self.input("B1", model) == "on")
    await self.undo(model)
    #expect(try self.input("A1", model) == "false" && self.input("B1", model) == nil)
  }

  @Test func insertsCheckboxes() async throws {
    let model = try await self.makeModel(["A1": "true", "A2": "text"])
    let original = model.workbook
    try await self.insert("A1:B2", model)
    #expect(try self.checkbox("A1", model) == .value(true))
    #expect(try self.input("A2", model) == "text")
    #expect(try self.checkbox("B1", model) == .value(false))
    #expect(try self.checkbox("B2", model) == .value(false))
    #expect(self.undoManager.undoActionName == "Insert Checkboxes")
    await self.undo(model)
    #expect(model.workbook == original)
    #expect(!self.undoManager.canUndo)
  }

  /// Whole columns have no end, so they only get the format.
  @Test func insertsCheckboxesIntoColumns() async throws {
    let model = try await self.makeModel(["A1": "true"])
    try await self.insert("A:B", model)
    #expect(try self.checkbox("A1", model) == .value(true))
    #expect(try self.checkbox("B7", model) == .empty)
    #expect(try self.input("B7", model) == nil)
  }

  @Test func insertsOneCheckboxIntoMergedCells() async throws {
    var workbook = Workbook()
    var sheet = WorkbookSheet(name: "Data")
    sheet.layout.mergedAreas = MergedAreas([try #require(CellArea("A1:B2"))])
    workbook.sheets = [sheet]
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    await model.waitUntilIdle()
    try await self.insert("A1:B2", model)
    #expect(try self.input("A1", model) == "false")
    #expect(try self.input("B2", model) == nil)
  }

  @Test func programsSetTheFormat() async throws {
    let model = try await self.makeModel(["A1": "true"], initializer: """
      (add-change-handler! #f "C1" (lambda (sheet cells)
        (range-style-update! sheet "A1:A2" '((format . checkbox)))))
      """)
    try model.setCell("1", at: self.position("C1"), sheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
    #expect(model.commandError == nil)
    #expect(try self.checkbox("A1", model) == .value(true))
  }

  @Test func clicksHitTheBoxOnly() {
    let frame = CGRect(x: 100, y: 50, width: 90, height: 24)
    var style = CellStyle(format: ValueFormat(.checkbox))
    #expect(CheckboxFace.touchArea(in: frame, style: style).contains(CGPoint(x: 145, y: 62)))
    #expect(!CheckboxFace.touchArea(in: frame, style: style).contains(CGPoint(x: 105, y: 62)))
    style.align = .left
    #expect(CheckboxFace.touchArea(in: frame, style: style).contains(CGPoint(x: 110, y: 62)))
    #expect(!CheckboxFace.touchArea(in: frame, style: style).contains(CGPoint(x: 145, y: 62)))
    #expect(frame.contains(CheckboxFace.touchArea(in: frame, style: style)))
  }

  // MARK: - Text that looks like a value

  @Test func convertsText() async throws {
    let model = try await self.makeModel(["A1": "'4/5", "A2": "'true", "A3": "'Hello", "A4": "'42",
                                          "B1": "=A4", "B2": "=\"42\""])
    let id = model.workbook.sheets[0].id
    #expect(try model.hasTextLikeValues(in: self.selection("A1"), sheet: id))
    #expect(try !model.hasTextLikeValues(in: self.selection("A3"), sheet: id))
    #expect(try !model.hasTextLikeValues(in: self.selection("B1:B2"), sheet: id))
    #expect(try model.hasTextLikeValues(in: self.selection("A:A"), sheet: id))
    try model.convertText(in: self.selection("A1:A3"), sheet: id)
    await model.waitUntilIdle()
    #expect(try self.input("A1", model) == "4/5" && self.input("A2", model) == "true")
    #expect(try self.input("A3", model) == "'Hello" && self.input("A4", model) == "'42")
    #expect(try !model.hasTextLikeValues(in: self.selection("A1:A3"), sheet: id))
    #expect(self.undoManager.undoActionName == "Convert to Value")
    await self.undo(model)
    #expect(try self.input("A1", model) == "'4/5" && self.input("A2", model) == "'true")
    #expect(!self.undoManager.canUndo)
  }
}
