//
//  CellClipTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
import LispKitCS
@testable import LispSheets

/// Tests of copying, cutting and pasting cells
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct CellClipTests {

  private let undoManager = UndoManager()
  private let red = CellStyle(background: StyleColor(red: 255, green: 0, blue: 0))

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  /// Returns the area for a name such as `A1`, `A1:B2`, `B*` or `*3`.
  private func area(_ name: String) throws -> StyleArea {
    let ref = try #require(CSReferenceName.parse(name))
    let to = ref.to ?? ref.from
    func range(_ first: Int?, _ last: Int?) -> ClosedRange<Int>? {
      return first.flatMap { first in last.map { first...$0 } }
    }
    return StyleArea(columns: range(ref.from.column, to.column),
                     rows: range(ref.from.row, to.row))
  }

  private func makeModel(_ cells: [String: String],
                         other: [String: String] = [:],
                         initializer: String = "",
                         _ change: (inout WorkbookSheet) throws -> Void = { _ in })
      async throws -> WorkbookModel {
    func sheet(_ name: String, _ cells: [String: String]) throws -> WorkbookSheet {
      var sheet = WorkbookSheet(name: name)
      for (pos, input) in cells {
        sheet.cells[try self.position(pos)] = Cell(try CellContent(input: input))
      }
      return sheet
    }
    var workbook = Workbook()
    var data = try sheet("Data", cells)
    data.initializer.syntax = .lispkit
    data.initializer.source = initializer
    try change(&data)
    workbook.sheets = [data, try sheet("Q1 Data", other)]
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    model.undoManager = self.undoManager
    await model.waitUntilIdle()
    return model
  }

  private func copy(_ source: String,
                    to target: String,
                    _ model: WorkbookModel) async throws {
    try await self.copy(source, to: target, .all, model)
  }

  private func copy(_ source: String,
                    to target: String,
                    _ part: CellClip.Part,
                    _ model: WorkbookModel) async throws {
    let id = model.workbook.sheets[0].id
    let clip = try model.copyCells(in: self.area(source), ofSheet: id)
    try await model.paste(clip, part, into: self.area(target), ofSheet: id)
    await model.waitUntilIdle()
  }

  private func move(_ source: String,
                    to target: String,
                    sheet: Int = 0,
                    _ model: WorkbookModel) async throws {
    let clip = try model.cutCells(in: self.area(source), ofSheet: model.workbook.sheets[0].id)
    try await model.paste(clip, into: self.area(target), ofSheet: model.workbook.sheets[sheet].id)
    await model.waitUntilIdle()
  }

  private func input(_ name: String, _ model: WorkbookModel, sheet: Int = 0) throws -> String? {
    return model.workbook.sheets[sheet].cells[try self.position(name)]?.content?.input
  }

  private func text(_ name: String, _ model: WorkbookModel, sheet: Int = 0) throws -> String? {
    return model.state(of: try self.position(name), sheet: model.workbook.sheets[sheet].id)?.text
  }

  private func style(_ name: String, _ model: WorkbookModel) throws -> CellStyle {
    return model.workbook.sheets[0].effectiveStyle(at: try self.position(name),
                                                   workbookStyle: model.workbook.settings.style)
  }

  private func undo(_ model: WorkbookModel) async {
    self.undoManager.undo()
    await model.waitUntilIdle()
  }

  // MARK: - Copy

  @Test func copiedFormulasGetShiftedReferences() async throws {
    let model = try await self.makeModel(["A1": "1", "A2": "2", "B1": "=A1 + $A$1",
                                          "C1": "@=(+ A1 $A1)"])
    let original = model.workbook
    try await self.copy("B1:C1", to: "B2", model)
    #expect(try self.input("B2", model) == "=A2 + $A$1")
    #expect(try self.input("C2", model) == "@=(+ A2 $A2)")
    #expect(try self.text("B2", model) == "3")
    #expect(try self.text("C2", model) == "4")
    #expect(self.undoManager.undoActionName == "Paste")
    await self.undo(model)
    #expect(model.workbook == original)
    #expect(!self.undoManager.canUndo)
    try await self.copy("B1", to: "A5", model)
    #expect(try self.input("A5", model) == "=#REF + $A$1")
  }

  @Test func cellsFillTheSelection() async throws {
    let model = try await self.makeModel(["A1": "1", "B1": "2", "A2": "=A1 + 1", "D9": "x"])
    try await self.copy("A2", to: "A3:A5", model)
    #expect(try self.text("A5", model) == "5")
    try await self.copy("A1:B1", to: "D1:G2", model)
    #expect(try self.input("F2", model) == "1")
    #expect(try self.input("G1", model) == "2")
    // Three columns are no multiple of two
    try await self.copy("A1:B1", to: "D8:F9", model)
    #expect(try self.input("E8", model) == "2")
    #expect(try self.input("F8", model) == nil)
    #expect(try self.input("D9", model) == "x")
    // Empty cells replace others
    try await self.copy("C1", to: "D9", model)
    #expect(try self.input("D9", model) == nil)
  }

  @Test func pastesOnlyAPart() async throws {
    let model = try await self.makeModel(["A1": "1", "B1": "=A1 + 1", "B3": "x",
                                          "C1": "=1 / \"a\""]) {
      $0.cells[try self.position("B1")]?.style = self.red
    }
    try await self.copy("B1", to: "B2", .values, model)
    #expect(try self.input("B2", model) == "2")
    #expect(try self.style("B2", model) == CellStyle())
    try await self.copy("B1", to: "B2", .formulas, model)
    #expect(try self.input("B2", model) == "=A2 + 1")
    #expect(try self.style("B2", model) == CellStyle())
    try await self.copy("B1", to: "B3", .formatting, model)
    #expect(try self.input("B3", model) == "x")
    #expect(try self.style("B3", model) == self.red)
    let workbook = model.workbook
    await #expect(throws: WorkbookModel.ModelError.noResult(try self.position("C1"))) {
      try await self.copy("C1", to: "C2", .values, model)
    }
    #expect(model.workbook == workbook)
  }

  @Test func pastedCellsLookLikeTheCopiedOnes() async throws {
    let edge = CellBorders.Edge(width: 2)
    let model = try await self.makeModel(["A1": "1"]) { sheet in
      sheet.styles.columns[0] = self.red
      sheet.styles.rows[4] = CellStyle(bold: true)
      sheet.setBorders(.right, edge, in: try self.area("A1"), workbookStyle: CellStyle())
    }
    // The background comes from the column, and the row must not make the copy bold
    try await self.copy("A1", to: "C5:E5", model)
    for name in ["C5", "D5", "E5"] {
      #expect(try self.style(name, model).background == self.red.background)
      #expect(try self.style(name, model).bold == false)
      // Copies next to each other do not remove the borders that they share
      #expect(model.workbook.sheets[0].border(.right, at: try self.position(name),
                                              workbookStyle: CellStyle()) == edge)
    }
    // The defaults are enough here
    try await self.copy("A1", to: "A2", model)
    #expect(model.workbook.sheets[0].cells[try self.position("A2")]?.style?.background == nil)
  }

  @Test func plainCellsStayPlain() async throws {
    let model = try await self.makeModel(["B1": "1"]) { sheet in
      sheet.styles.columns[0] = CellStyle(size: 20, color: StyleColor("#0000FF"),
                                          background: self.red.background, align: .right)
    }
    // The column has properties that the copied cell does not have
    try await self.copy("B1", to: "A1", model)
    #expect(try self.style("A1", model) == CellStyle())
    #expect(try self.style("A2", model).background == self.red.background)
    // A cell that was reset is also plain elsewhere
    let id = model.workbook.sheets[0].id
    try model.resetStyles(.all, in: self.area("A3"), ofSheet: id)
    #expect(try self.style("A3", model) == CellStyle())
    try await self.copy("A3", to: "A4", model)
    #expect(try self.style("A4", model) == CellStyle())
    try await self.copy("A3", to: "C3", model)
    #expect(model.workbook.sheets[0].cells[try self.position("C3")] == nil)
  }

  @Test func resettingIsOneUndoStep() async throws {
    let model = try await self.makeModel([:])
    let id = model.workbook.sheets[0].id
    func undo() async throws {
      await self.undo(model)
      #expect(try self.style("A1", model).background == self.red.background)
      #expect(model.workbook.sheets[0].cells.isEmpty)
    }
    self.undoManager.groupsByEvent = false
    func step(_ action: () throws -> Void) rethrows {
      self.undoManager.beginUndoGrouping()
      defer {
        self.undoManager.endUndoGrouping()
      }
      try action()
    }
    try step {
      try model.changeStyles(in: self.area("A*"), ofSheet: id) {
        $0.background = self.red.background
      }
    }
    try step { try model.resetStyles(.background, in: self.area("A1"), ofSheet: id) }
    #expect(try self.style("A1", model) == CellStyle())
    #expect(try self.style("A2", model).background == self.red.background)
    try await undo()
    try step { try model.clearStyles(in: self.area("A1"), ofSheet: id) }
    #expect(try self.style("A1", model) == CellStyle())
    try await undo()
  }

  @Test func pastesWholeColumns() async throws {
    let model = try await self.makeModel(["B1": "1", "B7": "=B1", "D3": "old"]) { sheet in
      sheet.styles.columns[1] = self.red
      sheet.layout.columnWidths[1] = 50
    }
    let original = model.workbook
    try await self.copy("B*", to: "D*", model)
    #expect(try self.input("D7", model) == "=D1")
    #expect(try self.input("D3", model) == nil)
    #expect(model.workbook.sheets[0].styles.columns[3] == self.red)
    #expect(model.workbook.sheets[0].layout.columnWidths == [1: 50, 3: 50])
    await self.undo(model)
    #expect(model.workbook == original)
    try await self.copy("B*", to: "D1", .formulas, model)
    #expect(model.workbook.sheets[0].layout.columnWidths == [1: 50])
    #expect(model.workbook.sheets[0].styles.columns[3] == nil)
    await #expect(throws: CellClip.TargetError.needsColumns) {
      try await self.copy("B*", to: "D2", model)
    }
    await #expect(throws: CellClip.TargetError.needsRows) {
      try await self.copy("*1", to: "D2", model)
    }
    try await self.copy("*1", to: "*3:*4", model)
    #expect(try self.input("B4", model) == "1")
  }

  // MARK: - Cut

  @Test func referencesFollowMovedCells() async throws {
    let model = try await self.makeModel(
      ["A1": "1", "A2": "2", "B1": "=A1 + $A$2", "B2": "=sum(A1:A2)", "B3": "=sum(A1:A3)",
       "B4": "@=(+ A1 Data.A2)"],
      other: ["A1": "=Data.A1 + A2", "A2": "5"])
    let original = model.workbook
    try await self.move("A1:A2", to: "D5", model)
    #expect(try self.input("A1", model) == nil)
    #expect(try self.input("D6", model) == "2")
    #expect(try self.input("B1", model) == "=D5 + $D$6")
    #expect(try self.input("B2", model) == "=sum(D5:D6)")
    // Not all cells of the range were moved
    #expect(try self.input("B3", model) == "=sum(A1:A3)")
    #expect(try self.input("B4", model) == "@=(+ D5 Data.D6)")
    #expect(try self.input("A1", model, sheet: 1) == "=Data.D5 + A2")
    #expect(try self.text("B2", model) == "3")
    #expect(try self.text("A1", model, sheet: 1) == "6")
    #expect(model.cut == nil)
    #expect(self.undoManager.undoActionName == "Move Cells")
    await self.undo(model)
    #expect(model.workbook == original)
    #expect(try self.text("B2", model) == "3")
    #expect(!self.undoManager.canUndo)
  }

  @Test func movedFormulasReferToTheSameCells() async throws {
    let model = try await self.makeModel(["A1": "1", "B1": "=A1 + B2", "B2": "2",
                                          "B3": "@=(+ A1 B2)", "C1": "=B1"])
    // Within the sheet, where the old and the new cells overlap
    try await self.move("B1:B3", to: "B2", model)
    #expect(try self.input("B1", model) == nil)
    #expect(try self.input("B2", model) == "=A1 + B3")
    #expect(try self.input("B3", model) == "2")
    #expect(try self.input("C1", model) == "=B2")
    // To another sheet
    try await self.move("B2:B4", to: "A1", sheet: 1, model)
    #expect(try self.input("A1", model, sheet: 1) == "=Data.A1 + A2")
    #expect(try self.input("A3", model, sheet: 1) == "@=(+ Data.A1 A2)")
    #expect(try self.input("C1", model) == "=`Q1 Data`.A1")
    #expect(try self.text("C1", model) == "3")
    #expect(try self.text("A3", model, sheet: 1) == "3")
  }

  @Test func lispkitReferencesToOtherSheets() async throws {
    let model = try await self.makeModel(["A1": "1", "B1": "@=(+ A1 |A1| self.A1 |self.A1|)"])
    try await self.move("A1", to: "C3", sheet: 1, model)
    #expect(try self.input("B1", model) ==
            "@=(+ |Q1 Data.C3| |Q1 Data.C3| |Q1 Data.C3| |Q1 Data.C3|)")
    #expect(try self.text("B1", model) == "4")
  }

  @Test func movesStylesAndTables() async throws {
    let table = TableDefinition(name: "Sales", source: .region(try #require(CellArea("A1:B2"))))
    let model = try await self.makeModel(["A1": "x", "B1": "y", "A2": "1", "B2": "2"]) { sheet in
      sheet.cells[try self.position("A1")]?.style = self.red
      sheet.tables = [table]
    }
    try await self.move("A1:B2", to: "C4", model)
    #expect(try self.style("C4", model) == self.red)
    #expect(try self.style("A1", model) == CellStyle())
    #expect(model.workbook.sheets[0].tables.first?.source ==
            .region(try #require(CellArea("C4:D5"))))
  }

  @Test func pastingBehindTheEndMakesTheSheetLarger() async throws {
    let model = try await self.makeModel(["A1": "1", "B2": "2"])
    let id = model.workbook.sheets[0].id
    let clip = try model.copyCells(in: self.area("A1:B2"), ofSheet: id)
    try await model.paste(clip, into: self.area("Z200"), ofSheet: id)
    #expect(try self.input("AA201", model) == "2")
    #expect(model.workbook.sheets[0].layout.columnCount == 27)
    #expect(model.workbook.sheets[0].layout.rowCount == 201)
    try await model.paste(text: "1\n2\n3", into: self.area("A200"), ofSheet: id)
    #expect(model.workbook.sheets[0].layout.rowCount == 202)
    // A whole column can come from a larger sheet
    try model.addSheet(named: "New")
    let column = try model.copyCells(in: StyleArea(columns: 0...0, rows: nil), ofSheet: id)
    let new = model.workbook.sheets[1].id
    try await model.paste(column, into: StyleArea(columns: 1...1, rows: nil), ofSheet: new)
    #expect(model.workbook.sheets[1].layout.columnCount == 26)
    #expect(model.workbook.sheets[1].layout.rowCount == 202)
  }

  @Test func theCutEndsWhenCellsMove() async throws {
    let model = try await self.makeModel(["A1": "1", "B5": "=A1"])
    let id = model.workbook.sheets[0].id
    var clip = try model.cutCells(in: self.area("A1"), ofSheet: id)
    #expect(model.cut != nil)
    await #expect(throws: WorkbookModel.ModelError.cutNeedsPaste) {
      try await model.paste(clip, .values, into: self.area("C1"), ofSheet: id)
    }
    // Other changes do not matter
    try model.addSheet(named: "New")
    #expect(model.cut != nil)
    try await model.apply(.insertRows(at: 0, count: 1), toSheet: id)
    #expect(model.cut == nil)
    // The cells are now pasted as a copy
    try await model.paste(clip, into: self.area("C1"), ofSheet: id)
    await model.waitUntilIdle()
    #expect(try self.input("A2", model) == "1")
    #expect(try self.input("C1", model) == "1")
    clip = try model.cutCells(in: self.area("A2"), ofSheet: id)
    model.cancelCut()
    #expect(model.cut == nil)
  }

  // MARK: - Change handlers

  @Test func pastingCallsHandlersOnce() async throws {
    let model = try await self.makeModel(["A1": "1", "B1": "2", "D1": "=A1"], initializer: """
      (add-change-handler! #f "A1:C9" (lambda (sheet cells)
        (cell-set! sheet "F1" (map cell-name cells))))
      """)
    let original = model.workbook
    try await self.copy("A1:B1", to: "A2", model)
    #expect(model.commandError == nil)
    #expect(try self.input("F1", model) == "@(\"A2\" \"B2\")")
    await self.undo(model)
    #expect(model.workbook == original)
    #expect(!self.undoManager.canUndo)
    // The formula in D1 follows, but the user has not changed it
    try await self.move("A1", to: "C1", model)
    #expect(try self.input("D1", model) == "=C1")
    #expect(try self.input("F1", model) == "@(\"A1\" \"C1\")")
    await self.undo(model)
    #expect(model.workbook == original)
  }

  @Test func handlersOfBothSheetsRun() async throws {
    let model = try await self.makeModel(["A1": "1"], initializer: """
      (define (handler sheet cells) (cell-set! #f "F1" (map cell-name cells)))
      (add-change-handler! #f "A1" handler)
      (add-change-handler! (cadr (workbook-sheets)) "C3" handler)
      """)
    let original = model.workbook
    try await self.move("A1", to: "C3", sheet: 1, model)
    #expect(model.commandError == nil)
    #expect(try self.input("F1", model) == "@(\"A1\")")
    #expect(try self.input("F1", model, sheet: 1) == "@(\"C3\")")
    await self.undo(model)
    #expect(model.workbook == original)
    #expect(!self.undoManager.canUndo)
  }

  // MARK: - Text and coding

  @Test func readsTextFromOtherApps() async throws {
    #expect(CellClip.rows(of: "a\tb\r\nc\n") == [["a", "b"], ["c"]])
    #expect(CellClip.rows(of: "\"a\nb\"\t\"say \"\"hi\"\"\"") == [["a\nb", "say \"hi\""]])
    // These quotes were not written by a spreadsheet app
    #expect(CellClip.rows(of: "\"a\"\t\"b\" c") == [["\"a\"", "\"b\" c"]])
    #expect(CellClip.rows(of: "a\n\nb") == [["a"], [""], ["b"]])
    let model = try await self.makeModel(["B3": "old"]) {
      $0.cells[try self.position("B2")] = Cell(style: self.red)
    }
    let id = model.workbook.sheets[0].id
    try await model.paste(text: "1.50\t=B2 + 1\n=(\t\n", into: self.area("B2"), ofSheet: id)
    await model.waitUntilIdle()
    #expect(try self.input("B2", model) == "1.50")
    #expect(try self.text("C2", model) == "2.5")
    #expect(try self.input("B3", model) == "'=(")
    #expect(try self.style("B2", model) == self.red)
    await #expect(throws: WorkbookModel.ModelError.noFormatting) {
      try await model.paste(text: "1", .formatting, into: self.area("B2"), ofSheet: id)
    }
  }

  @Test func writesTextForOtherApps() async throws {
    let model = try await self.makeModel(["A1": "1", "B2": "x"])
    let clip = try model.copyCells(in: self.area("A1:C2"), ofSheet: model.workbook.sheets[0].id)
    #expect(clip.text { $0.row == 0 ? "1" : "x\n\"y\"" } == "1\t\t\n\t\"x\n\"\"y\"\"\"\t")
    let column = try model.copyCells(in: self.area("B*"), ofSheet: model.workbook.sheets[0].id)
    #expect(column.text { _ in "x" } == "\nx")
  }

  /// Values and results of formulas are copied as the cells show them, also long ones.
  @Test func otherAppsGetWhatCellsShow() async throws {
    let long = (1...500).map { String($0) }
    let model = try await self.makeModel([
      "A1": "@(1 (hello world) 2)", "A2": "=[1, [2, 3]]", "A3": "#\\a", "A4": "true", "A5": "4/5",
      "A6": "@(" + long.joined(separator: " ") + ")", "A7": "=A6", "A8": "@=A6",
      "A9": "'" + String(repeating: "x", count: 2000)
    ])
    let id = model.workbook.sheets[0].id
    func copied(_ name: String) throws -> String {
      return model.text(of: try model.copyCells(in: self.area(name), ofSheet: id), sheet: id)
    }
    #expect(try copied("A1") == "[1, [hello, world], 2]")
    #expect(try copied("A2") == "[1, [2, 3]]")
    #expect(try copied("A3") == "a")
    #expect(try copied("A4") == "true")
    #expect(try copied("A5") == "4/5")
    #expect(try copied("A6") == "[" + long.joined(separator: ", ") + "]")
    #expect(try copied("A7") == copied("A6"))
    #expect(try copied("A8") == "(" + long.joined(separator: " ") + ")")
    #expect(try copied("A9").count == 2000)
    for name in ["A1", "A2", "A3", "A4", "A5"] {
      #expect(try copied(name) == self.text(name, model))
    }
  }

  @Test func clipsSurviveTheClipboard() async throws {
    let model = try await self.makeModel(["A1": "1.50", "B1": "=A1 * 2", "C1": "=1 / \"a\"",
                                          "A2": "@(1 2 3)"]) {
      $0.cells[try self.position("A1")]?.style = self.red
      $0.styles.columns[0] = CellStyle(bold: true)
      $0.layout.columnWidths[0] = 50
    }
    let id = model.workbook.sheets[0].id
    for name in ["A1:C2", "A*", "*1:*2"] {
      let clip = try model.copyCells(in: self.area(name), ofSheet: id)
      let copy = try CellClip(encoded: try clip.encoded())
      #expect(copy.id == clip.id)
      #expect(copy.area == clip.area)
      #expect(copy.sheet.cells == clip.sheet.cells)
      #expect(copy.sheet.styles == clip.sheet.styles)
      #expect(copy.sheet.layout == clip.sheet.layout)
      #expect(copy.looks == clip.looks)
      #expect(copy.results == clip.results)
      #expect(copy.withoutResult == clip.withoutResult)
    }
    #expect(throws: (any Error).self) {
      try CellClip(encoded: Data([1, 2, 3]))
    }
  }
}
