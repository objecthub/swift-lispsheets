//
//  MergedCellTests.swift
//  LispSheetsTests
//

import CoreGraphics
import Foundation
import Testing
import LispKitCS
@testable import LispSheets

/// Tests of merged cells in the model, for the user and for programs
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct MergedCellTests {

  private let undoManager = UndoManager()
  private let red = CellStyle(background: StyleColor(red: 255, green: 0, blue: 0))
  private let line = CellBorders.Edge(color: nil, width: 1)

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  private func area(_ name: String) throws -> CellArea {
    return try #require(CellArea(name))
  }

  /// Returns the area for a name such as `A1`, `A1:B2`, `B:C` or `3:3`.
  private func styleArea(_ name: String) throws -> StyleArea {
    return try #require(GridSelection(name)).styleArea
  }

  private func merged(_ names: [String]) throws -> MergedAreas {
    return MergedAreas(try names.map { try self.area($0) })
  }

  private func names(_ sheet: WorkbookSheet) -> [String] {
    return sheet.layout.mergedAreas.areas.map(\.description)
  }

  private func names(_ model: WorkbookModel) -> [String] {
    return self.names(model.workbook.sheets[0])
  }

  private func makeSheet(_ cells: [String: String],
                         merged: [String] = []) throws -> WorkbookSheet {
    var sheet = WorkbookSheet(name: "Data")
    for (pos, input) in cells {
      sheet.cells[try self.position(pos)] = Cell(try CellContent(input: input))
    }
    sheet.layout.mergedAreas = try self.merged(merged)
    return sheet
  }

  private func makeModel(_ cells: [String: String] = [:],
                         merged: [String] = [],
                         initializer: String = "",
                         _ change: (inout WorkbookSheet) throws -> Void = { _ in })
      async throws -> WorkbookModel {
    var workbook = Workbook()
    var sheet = try self.makeSheet(cells, merged: merged)
    sheet.initializer.syntax = .lispkit
    sheet.initializer.source = initializer
    try change(&sheet)
    workbook.sheets = [sheet, WorkbookSheet(name: "Other")]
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

  private func background(_ name: String, _ sheet: WorkbookSheet) throws -> StyleColor? {
    return sheet.effectiveStyle(at: try self.position(name), workbookStyle: CellStyle()).background
  }

  private func border(_ side: CellBorders.Side,
                      _ name: String,
                      _ sheet: WorkbookSheet) throws -> CellBorders.Edge? {
    return sheet.border(side, at: try self.position(name), workbookStyle: CellStyle())
  }

  private func merge(_ name: String, _ model: WorkbookModel) async throws {
    try await model.mergeCells(in: self.styleArea(name), ofSheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
  }

  private func copy(_ source: String,
                    to target: String,
                    _ model: WorkbookModel,
                    _ part: CellClip.Part = .all,
                    cuts: Bool = false) async throws {
    let id = model.workbook.sheets[0].id
    let source = try self.styleArea(source)
    let clip = cuts ? try model.cutCells(in: source, ofSheet: id) :
      try model.copyCells(in: source, ofSheet: id)
    try await model.paste(clip, part, into: self.styleArea(target), ofSheet: id)
    await model.waitUntilIdle()
  }

  /// Makes a change that is an undo step of its own. Otherwise, all changes are one step until the
  /// run loop of the app gets the next event.
  private func step(_ change: () throws -> Void) rethrows {
    self.undoManager.groupsByEvent = false
    self.undoManager.beginUndoGrouping()
    defer {
      self.undoManager.endUndoGrouping()
    }
    try change()
  }

  private func undo(_ model: WorkbookModel) async {
    self.undoManager.undo()
    await model.waitUntilIdle()
  }

  // MARK: - Areas

  @Test func findsMergedCells() throws {
    let merged = try self.merged(["B2:C9", "E1:F1", "A20:D20"])
    #expect(merged.areas.map(\.description) == ["E1:F1", "B2:C9", "A20:D20"])
    #expect(try merged[self.position("C9")] == self.area("B2:C9"))
    #expect(try merged[self.position("C10")] == nil && merged[self.position("D2")] == nil)
    #expect(try merged.isCovered(self.position("F1")) && !merged.isCovered(self.position("E1")))
    func names(_ areas: MergedAreas) -> [String] {
      return areas.areas.map(\.description)
    }
    #expect(try names(merged.touching(self.styleArea("C:E"))) == ["E1:F1", "B2:C9", "A20:D20"])
    #expect(try names(merged.inside(self.styleArea("B:D"))) == ["B2:C9"])
    #expect(try names(merged.starting(in: self.styleArea("A9:C20"))) == ["A20:D20"])
    #expect(try names(merged.touching(self.styleArea("A9:B9"))) == ["B2:C9"])
  }

  @Test func leavesOutInvalidAreas() throws {
    var merged = try self.merged(["B2:C3", "C3:D4", "F1:F1"])
    #expect(merged.areas.map(\.description) == ["B2:C3"])
    let overlaps = try merged.insert(self.area("A1:B2"))
    #expect(!overlaps)
    merged.remove(merged)
    #expect(merged.isEmpty)
  }

  @Test func expandsAreas() throws {
    // The first merged cell makes the area touch the second one
    let merged = try self.merged(["B2:C3", "A3:A6", "F1:G1"])
    #expect(try merged.expanded(self.area("C1:D2")).description == "B1:D3")
    #expect(try merged.expanded(self.area("A2:B2")).description == "A2:C6")
    #expect(try merged.expanded(self.area("D8:E9")).description == "D8:E9")
  }

  // MARK: - File

  @Test func areStoredInTheFile() throws {
    let sheet = try self.makeSheet(["A1": "x"], merged: ["A1:D1", "B3:B4"])
    var message = sheet.message
    #expect(message.mergedAreas == ["A1:D1", "B3:B4"])
    // Another app may have written areas that make no sense
    message.mergedAreas += ["foo", "D1:E1", "G1:G1"]
    message.mergedAreas.insert("A7", at: 0)
    #expect(try self.names(WorkbookSheet(id: sheet.id, message)) == ["A1:D1", "B3:B4"])
  }

  // MARK: - Rows and columns

  @Test func growWithInsertedCells() throws {
    var sheet = try self.makeSheet([:], merged: ["B2:C3"])
    try sheet.changeStyles(in: self.styleArea("B2:C3")) { $0 = self.red }
    try sheet.setBorders(.outside, self.line, in: self.styleArea("B2:C3"),
                         workbookStyle: CellStyle())
    sheet.apply(.insertRows(at: 2, count: 2))
    #expect(self.names(sheet) == ["B2:C5"])
    #expect(try self.background("C4", sheet) == self.red.background)
    #expect(try self.border(.left, "B3", sheet) == self.line)
    #expect(try self.border(.right, "C4", sheet) == self.line)
    #expect(try self.border(.top, "B3", sheet) == nil)
    // At the edge, new cells are outside
    sheet.apply(.insertRows(at: 1, count: 1))
    sheet.apply(.insertRows(at: 6, count: 1))
    #expect(self.names(sheet) == ["B3:C6"])
    sheet.apply(.insertColumns(at: 2, count: 1))
    #expect(self.names(sheet) == ["B3:D6"])
  }

  @Test func insertedRowsKeepTheLookOfMergedCells() throws {
    var sheet = try self.makeSheet([:], merged: ["B2:C3"])
    try sheet.changeStyles(in: self.styleArea("B2:C3")) { $0 = self.red }
    try sheet.setBorders(.outside, self.line, in: self.styleArea("B2:C3"),
                         workbookStyle: CellStyle())
    // Inside, the new cells belong to the merged one
    var inside = sheet
    inside.apply(.insertRows(at: 2, count: 1), likeIndex: 1)
    #expect(self.names(inside) == ["B2:C4"])
    #expect(try self.background("C3", inside) == self.red.background)
    #expect(try self.border(.top, "B3", inside) == nil)
    #expect(try self.border(.bottom, "B3", inside) == nil)
    #expect(try self.border(.right, "C3", inside) == self.line)
    // Outside, only the format is copied
    sheet.apply(.insertRows(at: 3, count: 1), likeIndex: 2)
    #expect(self.names(sheet) == ["B2:C3"])
    #expect(try self.background("B4", sheet) == self.red.background)
  }

  @Test func shrinkWithDeletedCells() throws {
    var sheet = try self.makeSheet(["B2": "x"], merged: ["B2:D3", "F2:F3"])
    sheet.apply(.deleteColumns(at: 2, count: 1))
    #expect(self.names(sheet) == ["B2:C3", "E2:E3"])
    sheet.apply(.deleteRows(at: 2, count: 1))
    // Only one cell is left of the second one
    #expect(self.names(sheet) == ["B2:C2"])
    // The content disappears with the first cell
    sheet.apply(.deleteColumns(at: 1, count: 1))
    #expect(self.names(sheet) == [] && sheet.cells.values.allSatisfy { $0.content == nil })
  }

  // MARK: - Merging

  @Test func mergesCells() async throws {
    let model = try await self.makeModel(["A1": "1", "C1": "3", "A5": "=sum(A1:C1)"]) {
      $0.cells[try self.position("A1")]?.style = self.red
    }
    let original = model.workbook
    let id = original.sheets[0].id
    let loss = try #require(try model.lossOfMerging(self.styleArea("A1:C2"), ofSheet: id))
    #expect(try loss.kept == self.position("A1") && loss.clearedCount == 1)
    try await self.merge("A1:C2", model)
    #expect(self.names(model) == ["A1:C2"])
    #expect(try self.input("A1", model) == "1" && self.input("C1", model) == nil)
    #expect(try self.text("A5", model) == "1")
    #expect(try self.background("C2", model.workbook.sheets[0]) == self.red.background)
    #expect(self.undoManager.undoActionName == "Merge Cells")
    await self.undo(model)
    #expect(model.workbook == original)
    #expect(try self.text("A5", model) == "4")
    #expect(!self.undoManager.canUndo)
  }

  @Test func keepsTheFirstContent() async throws {
    let model = try await self.makeModel(["B1": "=A5", "B2": "2", "A5": "7", "C5": "=B1 + 1"]) {
      $0.cells[try self.position("B1")]?.style = self.red
    }
    try await self.merge("A1:B2", model)
    // Formulas follow the content, which itself does not change
    #expect(try self.input("A1", model) == "=A5" && self.input("B2", model) == nil)
    #expect(try self.input("C5", model) == "=A1 + 1" && self.text("C5", model) == "8")
    #expect(try self.background("A1", model.workbook.sheets[0]) == self.red.background)
  }

  @Test func mergesOnlyRectangles() async throws {
    let model = try await self.makeModel(merged: ["B2:C3"])
    await #expect(throws: WorkbookModel.ModelError.cannotMerge) {
      try await self.merge("B:B", model)
    }
    // A merged cell becomes part of the new one
    try await self.merge("A1:B2", model)
    #expect(self.names(model) == ["A1:C3"])
    #expect(try model.lossOfMerging(self.styleArea("A1:C3"),
                                    ofSheet: model.workbook.sheets[0].id) == nil)
  }

  @Test func mergesRowsAndColumns() async throws {
    let model = try await self.makeModel(["B1": "1", "C1": "2", "B2": "3", "A3": "4",
                                          "E1": "=B1 + B2"])
    let original = model.workbook
    let id = original.sheets[0].id
    let area = try self.styleArea("A1:C3")
    let loss = try #require(model.lossOfMerging(area, .horizontal, ofSheet: id))
    #expect(loss.kept == nil && loss.clearedCount == 1)
    try await model.mergeCells(in: area, .horizontal, ofSheet: id)
    await model.waitUntilIdle()
    #expect(self.names(model) == ["A1:C1", "A2:C2", "A3:C3"])
    #expect(try self.input("A1", model) == "1" && self.input("C1", model) == nil)
    #expect(try self.input("A2", model) == "3" && self.input("A3", model) == "4")
    // Both references of the same formula follow
    #expect(try self.input("E1", model) == "=A1 + A2" && self.text("E1", model) == "4")
    await self.undo(model)
    #expect(model.workbook == original)
    #expect(!self.undoManager.canUndo)
    try await model.mergeCells(in: area, .vertical, ofSheet: id)
    await model.waitUntilIdle()
    #expect(self.names(model) == ["A1:A3", "B1:B3", "C1:C3"])
    #expect(try self.input("A1", model) == "4" && self.input("B1", model) == "1")
    #expect(try self.input("B2", model) == nil && self.input("C1", model) == "2")
  }

  @Test func mergedCellsAreDividedIntoRows() async throws {
    let model = try await self.makeModel(["A1": "1", "C2": "2"], merged: ["A1:B2"])
    try await model.mergeCells(in: self.styleArea("A1:C1"), .horizontal,
                               ofSheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
    #expect(self.names(model) == ["A1:C1", "A2:C2"])
    #expect(try self.input("A1", model) == "1" && self.input("A2", model) == "2")
  }

  @Test func offersOnlyUsefulDirections() throws {
    let merged = try self.merged(["F1:G2"])
    #expect(try self.selection("A1:B2", merged).mergeDirections == [.all, .horizontal, .vertical])
    #expect(try self.selection("A1:B1", merged).mergeDirections == [.all, .horizontal])
    #expect(try self.selection("A1:A2", merged).mergeDirections == [.all, .vertical])
    for name in ["A1", "F1", "A:B"] {
      #expect(try self.selection(name, merged).mergeDirections == [])
    }
  }

  @Test func bordersInsideDisappear() async throws {
    let model = try await self.makeModel {
      try $0.setBorders(.all, self.line, in: self.styleArea("A1:B2"), workbookStyle: CellStyle())
    }
    try await self.merge("A1:B2", model)
    let sheet = model.workbook.sheets[0]
    #expect(try self.border(.right, "A1", sheet) == nil && self.border(.top, "B2", sheet) == nil)
    #expect(try self.border(.right, "B2", sheet) == self.line)
    #expect(try self.border(.left, "A2", sheet) == self.line)
  }

  @Test func unmergesCells() async throws {
    let model = try await self.makeModel(["A1": "1"], merged: ["A1:B2", "D1:D2", "A4:B4"])
    let id = model.workbook.sheets[0].id
    // Whole columns only have the merged cells that start there
    try self.step {
      try model.unmergeCells(in: self.styleArea("B:D"), ofSheet: id)
    }
    #expect(self.names(model) == ["A1:B2", "A4:B4"])
    try self.step {
      try model.unmergeCells(in: self.styleArea("A1:C9"), ofSheet: id)
    }
    #expect(self.names(model) == [])
    #expect(try self.input("A1", model) == "1")
    await self.undo(model)
    #expect(self.names(model) == ["A1:B2", "A4:B4"])
  }

  @Test func handlersRunForContentsOnly() async throws {
    let model = try await self.makeModel(["B1": "1", "B2": "2"], initializer: """
      (add-change-handler! #f "A1:C9" (lambda (sheet cells)
        (cell-set! sheet "F1" (map cell-name cells))))
      """)
    try await self.merge("B4:C4", model)
    #expect(try self.input("F1", model) == nil)
    try await self.merge("A1:B2", model)
    #expect(model.commandError == nil)
    #expect(try self.input("F1", model) == "@(\"A1\" \"B1\" \"B2\")")
  }

  // MARK: - Copying

  @Test func copiesMergedCells() async throws {
    let model = try await self.makeModel(["A1": "1"], merged: ["A1:B1"])
    try await self.copy("A1:B1", to: "D3", model)
    #expect(self.names(model) == ["A1:B1", "D3:E3"])
    #expect(try self.input("D3", model) == "1")
    // Only complete ones are copied with columns
    try await self.copy("A:A", to: "G1:G1", model)
    #expect(self.names(model) == ["A1:B1", "D3:E3"])
    try await self.copy("A:B", to: "G1", model)
    #expect(self.names(model) == ["A1:B1", "G1:H1", "D3:E3"])
  }

  @Test func movesMergedCells() async throws {
    let model = try await self.makeModel(["A1": "1", "A9": "=A1"], merged: ["A1:B1"])
    let original = model.workbook
    try await self.copy("A1:B1", to: "B1", model, cuts: true)
    #expect(self.names(model) == ["B1:C1"])
    #expect(try self.input("A9", model) == "=B1")
    await self.undo(model)
    #expect(model.workbook == original)
  }

  @Test func replacesMergedCellsOnlyAsAWhole() async throws {
    let model = try await self.makeModel(["F1": "1", "F2": "2", "G1": "3", "G2": "4"],
                                         merged: ["A1:B2"])
    let original = model.workbook
    let area = try self.area("A1:B2")
    await #expect(throws: MergedCellError.partiallyReplaced(area)) {
      try await self.copy("F1:G2", to: "B2", model)
    }
    await #expect(throws: MergedCellError.covered(try self.position("B1"), area)) {
      try await self.copy("F1:G2", to: "A1", model, .values)
    }
    #expect(model.workbook == original)
    try await self.copy("F1:G2", to: "A1", model)
    #expect(self.names(model) == [])
    #expect(try self.input("B2", model) == "4")
  }

  @Test func singleCellsFillMergedOnes() async throws {
    let model = try await self.makeModel(["F1": "1"], merged: ["A1:B2"]) {
      $0.cells[try self.position("F1")]?.style = self.red
    }
    try await self.copy("F1", to: "A1:B2", model)
    #expect(self.names(model) == ["A1:B2"])
    #expect(try self.input("A1", model) == "1" && self.input("B2", model) == nil)
    #expect(try self.background("B2", model.workbook.sheets[0]) == self.red.background)
  }

  // MARK: - Programs

  /// Runs a command that evaluates `body`.
  private func run(_ body: String,
                   _ cells: [String: String] = [:],
                   merged: [String] = []) async throws -> WorkbookModel {
    let model = try await self.makeModel(
      cells, merged: merged, initializer: "(add-command! \"Test\" (lambda () \(body)))")
    #expect(model.outcome.sheets.values.compactMap(\.error) == [])
    try await model.runCommand(try #require(model.commands.first),
                               sheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
    return model
  }

  @Test func programsMergeCells() async throws {
    let model = try await self.run("""
      (range-merge! #f "A1:B2")
      (range-merge! #f "D1:D2")
      (range-unmerge! #f "D2")
      (range-merge! #f "A4:C4")
      (cell-set! #f "F1" (merged-ranges #f))
      (cell-set! #f "F2" (list (cell-merged-range #f "B2") (cell-merged-range #f "D1")))
      """, ["B1": "1", "B2": "2", "D9": "=B1"])
    #expect(model.commandError == nil)
    #expect(self.names(model) == ["A1:B2", "A4:C4"])
    #expect(try self.input("A1", model) == "1" && self.input("B2", model) == nil)
    #expect(try self.input("D9", model) == "=A1" && self.text("D9", model) == "1")
    #expect(try self.input("F1", model) == "@(\"A1:B2\" \"A4:C4\")")
    #expect(try self.input("F2", model) == "@(\"A1:B2\" #f)")
  }

  @Test(arguments: [
    "(cell-set! #f \"B1\" 1)", "(cell-formula-set! #f \"B1\" \"1\")",
    "(cell-input-set! #f \"B1\" \"1\")", "(range-set! #f \"A1\" '((1 2)))"
  ])
  func programsCannotWriteToCoveredCells(_ code: String) async throws {
    let model = try await self.run(code, merged: ["A1:B1"])
    let message = try #require(model.commandError?.message)
    #expect(message.contains("B1") && message.contains("A1:B1"))
    #expect(try self.input("A1", model) == nil && self.input("B1", model) == nil)
  }

  @Test func programsMergeRowsAndColumns() async throws {
    let model = try await self.run("""
      (range-merge! #f "A1:B2" 'horizontal)
      (range-merge! #f "D1:E2" 'vertical)
      """, ["B1": "1", "B2": "2", "F9": "=B1 + B2"], merged: ["A1:A2"])
    #expect(model.commandError == nil)
    #expect(self.names(model) == ["A1:B1", "D1:D2", "E1:E2", "A2:B2"])
    #expect(try self.input("F9", model) == "=A1 + A2" && self.text("F9", model) == "3")
  }

  @Test(arguments: [
    "(range-merge! #f \"A1\")", "(range-merge! #f \"A*\")",
    "(range-merge! #f \"A1:A2\" 'horizontal)", "(range-merge! #f \"A1:B2\" 'diagonal)"
  ])
  func programsMergeOnlyRectangles(_ code: String) async throws {
    let model = try await self.run(code)
    #expect(model.commandError != nil)
    #expect(self.names(model) == [])
  }

  @Test func programsFillAndClearMergedCells() async throws {
    let model = try await self.run("""
      (range-fill! #f "A1:B2" 5)
      (cell-clear! #f "B1")
      """, merged: ["A1:B1"])
    #expect(model.commandError == nil)
    #expect(try self.input("A1", model) == "5" && self.input("B1", model) == nil)
    #expect(try self.input("B2", model) == "5")
  }

  // MARK: - Selecting

  private func selection(_ name: String, _ merged: MergedAreas) throws -> GridSelection {
    return try #require(GridSelection(name)).adjusted(to: merged)
  }

  @Test func selectsMergedCells() throws {
    let merged = try self.merged(["B2:D3"])
    let cell = try self.selection("C3", merged)
    #expect(try cell.active == self.position("B2") && cell.isSingleCell && !cell.canMerge)
    #expect(cell.name == "B2" && cell.area?.description == "B2:D3" && cell.canUnmerge(merged))
    #expect(try cell.isEquivalent(to: self.selection("B2", merged)))
    let area = try self.selection("A1:B2", merged)
    #expect(area.name == "A1:D3" && area.canMerge && !area.isSingleCell)
    #expect(try area.active == self.position("A1"))
    // Merged cells that were split no longer matter
    #expect(area.adjusted(to: MergedAreas()).name == "A1:B2")
  }

  @Test func wholeColumnsDoNotGrow() throws {
    let merged = try self.merged(["A1:C2", "B5:C5"])
    let column = try self.selection("B:B", merged)
    #expect(column.columns == 1...1)
    // The first merged cell belongs to column A
    #expect(try column.active == self.position("B3") && column.canUnmerge(merged))
    #expect(try self.selection("A:A", merged).active == self.position("A1"))
    #expect(try !self.selection("C:C", merged).canUnmerge(merged))
    let row = try self.selection("2:2", merged)
    #expect(try row.rows == 1...1 && row.active == self.position("D2"))
  }

  @Test func movesAcrossMergedCells() throws {
    let merged = try self.merged(["A2:E3"])
    let title = try self.selection("C1", merged).moved(0, 1).adjusted(to: merged)
    #expect(try title.active == self.position("A2"))
    // The column is the same as before
    #expect(title.moved(0, 1).name == "C4" && title.moved(0, -1).name == "C1")
    #expect(title.moved(1, 0).name == "F2" && title.moved(-1, 0).name == "A2")
  }

  @Test func extendsAcrossMergedCells() throws {
    let merged = try self.merged(["B2:D4"])
    var selection = try self.selection("A2", merged).extended(1, 0, in: merged)
    #expect(selection.name == "A2:D4")
    // One step is enough to get out of the merged cell
    selection = selection.extended(1, 0, in: merged)
    #expect(selection.name == "A2:E4")
    selection = selection.extended(-1, 0, in: merged)
    #expect(selection.name == "A2:D4")
    selection = selection.extended(-1, 0, in: merged)
    #expect(selection.name == "A2")
    #expect(selection.extended(-1, 0, in: merged).name == "A2")
  }

  @Test func scrollsToMergedCells() throws {
    var sheet = WorkbookSheet(name: "Data")
    sheet.layout.mergedAreas = try self.merged(["B1:D2", "A200:A300"])
    let geometry = GridGeometry(sheet)
    let selection = try self.selection("C1", sheet.layout.mergedAreas)
    #expect(geometry.frame(of: selection) == CGRect(x: 96, y: 0, width: 288, height: 48))
    let old = try self.selection("A1", sheet.layout.mergedAreas)
    let viewport = GridViewport(geometry, visible: CGRect(x: 0, y: 0, width: 300, height: 100))
    #expect(viewport.scrollPoint(from: old, to: selection) == CGPoint(x: 84, y: 0))
    // Scrolling further would hide the first column that is not frozen
    let frozen = GridViewport(geometry, visible: CGRect(x: 0, y: 0, width: 300, height: 100),
                              frozenColumns: 2)
    #expect(frozen.scrollPoint(from: old, to: selection) == nil)
  }
}
