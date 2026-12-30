//
//  RowHeightTests.swift
//  LispSheetsTests
//

import CoreGraphics
import Foundation
import LispKit
import LispKitCS
import SwiftUI
import Testing
@testable import LispSheets

/// Tests of rows whose height follows their content
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct RowHeightTests {

  private let undoManager = UndoManager()
  private let lines = "One\nTwo\nThree"
  private let long = "This text is much longer than the width of a column"

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  private func area(_ name: String) throws -> StyleArea {
    return try #require(GridSelection(name)).styleArea
  }

  /// Makes a workbook with a sheet. Undo needs a group for each step, since no events end them.
  private func makeModel(_ cells: [String: String] = [:],
                         _ change: (inout WorkbookSheet) throws -> Void = { _ in }
  ) async throws -> WorkbookModel {
    var sheet = WorkbookSheet(name: "Data")
    for (name, input) in cells {
      sheet.cells[try self.position(name)] = Cell(try CellContent(input: input))
    }
    try change(&sheet)
    var workbook = Workbook()
    workbook.sheets = [sheet]
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    self.undoManager.groupsByEvent = false
    model.undoManager = self.undoManager
    await model.waitUntilIdle()
    return model
  }

  private func step(_ change: () throws -> Void) rethrows {
    self.undoManager.beginUndoGrouping()
    defer {
      self.undoManager.endUndoGrouping()
    }
    try change()
  }

  private func geometry(_ model: WorkbookModel,
                        columnWidths: [Int: Double]? = nil,
                        visible: CGRect = CGRect(x: 0, y: 0, width: 500, height: 480),
                        isScrolling: Bool = false) -> GridGeometry {
    let sheet = model.workbook.sheets[0]
    return model.rowHeights.geometry(of: model.snapshot(ofSheet: sheet.id)!,
                                     states: model.states[sheet.id] ?? [:],
                                     settings: model.workbook.settings,
                                     columnWidths: columnWidths, visible: visible,
                                     isScrolling: isScrolling)
  }

  /// The height of a row, counted from 1
  private func height(_ row: Int, _ model: WorkbookModel) -> Double {
    return Double(self.geometry(model).rows.size(of: row - 1))
  }

  private func waitUntilMeasured(_ model: WorkbookModel) async {
    _ = self.geometry(model)
    while model.rowHeights.isMeasuring {
      try? await Task.sleep(for: .milliseconds(5))
    }
  }

  private func text(_ text: String, _ style: CellStyle = CellStyle()) -> CellText {
    return CellText(CellState(text: text), style: style, locale: nil)
  }

  // MARK: - What counts

  @Test func limits() {
    #expect(RowHeights.height(of: []) == nil)
    #expect(RowHeights.height(of: [10, 24]) == nil)
    #expect(RowHeights.height(of: [10, 60, 30]) == 60)
    #expect(RowHeights.height(of: [1000, 30]) == RowHeights.maximum)
  }

  @Test func followsLineBreaks() async throws {
    let model = try await self.makeModel(["A1": "x", "B2": self.lines, "C2": "One\nTwo"])
    #expect(self.height(1, model) == 24 && self.height(3, model) == 24)
    #expect(self.height(2, model) == self.text(self.lines).height(inWidth: 96))
    let id = model.workbook.sheets[0].id
    try self.step { try model.setCell("x", at: self.position("B2"), sheet: id) }
    #expect(self.height(2, model) == self.text("One\nTwo").height(inWidth: 96))
    try self.step { try model.setCell("x", at: self.position("C2"), sheet: id) }
    #expect(self.height(2, model) == 24)
    self.undoManager.undo()
    self.undoManager.undo()
    #expect(self.height(2, model) == self.text(self.lines).height(inWidth: 96))
    let many = Array(repeating: "x", count: 100).joined(separator: "\n")
    try self.step { try model.setCell(many, at: self.position("A1"), sheet: id) }
    #expect(self.height(1, model) == RowHeights.maximum)
  }

  @Test func followsWrappingAndWidths() async throws {
    let model = try await self.makeModel(["A1": self.long])
    let id = model.workbook.sheets[0].id
    #expect(self.height(1, model) == 24)
    try self.step { try model.changeStyles(in: self.area("A1"), ofSheet: id) { $0.wrap = true } }
    let wrapped = self.height(1, model)
    #expect(wrapped == self.text(self.long, CellStyle(wrap: true)).height(inWidth: 96))
    #expect(wrapped > 40)
    // While the user drags the border, and at the end
    #expect(self.geometry(model, columnWidths: [0: 60]).rows.size(of: 0) > wrapped)
    #expect(self.height(1, model) == wrapped)
    try self.step { try model.setColumnWidths([0: 600], ofSheet: id) }
    #expect(self.height(1, model) == 24)
    self.undoManager.undo()
    #expect(self.height(1, model) == wrapped)
    // The formats of columns, sheets and workbooks count, too
    try self.step { try model.clearStyles(in: self.area("A1"), ofSheet: id) }
    #expect(self.height(1, model) == 24)
    let column = StyleArea(columns: 0...0, rows: nil)
    try self.step { try model.changeStyles(in: column, ofSheet: id) { $0.wrap = true } }
    #expect(self.height(1, model) == wrapped)
  }

  @Test func followsDefaultsOfTheWorkbook() async throws {
    var workbook = Workbook()
    workbook.settings.style.wrap = true
    workbook.sheets = [WorkbookSheet(name: "Data")]
    workbook.sheets[0].cells[try self.position("A1")] = Cell(try CellContent(input: self.long))
    let model = WorkbookModel(workbook)
    await model.waitUntilIdle()
    #expect(self.height(1, model) > 40)
  }

  @Test func followsTheFont() async throws {
    let model = try await self.makeModel(["A1": "x", "B1": "", "A2": "#t"])
    let id = model.workbook.sheets[0].id
    try self.step { try model.changeStyles(in: self.area("A1"), ofSheet: id) { $0.size = 40 } }
    #expect(self.height(1, model) == self.text("x", CellStyle(size: 40)).height(inWidth: 96))
    // A checkbox follows the size of the font
    try self.step {
      try model.changeStyles(in: self.area("A2"), ofSheet: id) {
        $0.size = 40
        $0.format = ValueFormat(.checkbox)
      }
    }
    #expect(self.height(2, model) == 45)
    // Without content, the font has no effect
    try self.step { try model.setCell("", at: self.position("A1"), sheet: id) }
    #expect(self.height(1, model) == 24)
  }

  @Test func followsImages() throws {
    #if os(macOS)
    let native = NSImage(size: CGSize(width: 200, height: 100), flipped: false) { _ in true }
    #else
    let native = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 100)).image { _ in }
    #endif
    let picture = try #require(CellImage(NativeImage(native)))
    let sheet = WorkbookSheet(name: "Data")
    let snapshot = SheetSnapshot(value: sheet, model: UUID(), version: 0)
    let states = [CellPosition(column: 0, row: 1): CellState(image: picture)]
    let heights = RowHeights()
    let settings = WorkbookSettings()
    func height(_ width: Double) -> CGFloat {
      return heights.geometry(of: snapshot, states: states, settings: settings,
                              columnWidths: [0: width],
                              visible: CGRect(x: 0, y: 0, width: 500, height: 480)).rows.size(of: 1)
    }
    #expect(height(300) == 104)
    #expect(height(104) == 54)
    // Images need no measuring
    #expect(heights.measuredCount == 0)
  }

  @Test func mergedAndHiddenCells() async throws {
    let model = try await self.makeModel(["A1": self.lines, "A4": self.long, "D6": self.lines]) {
      $0.changeStyles(in: try self.area("A4")) { $0.wrap = true }
      $0.layout.mergedAreas = MergedAreas([
        CellArea(columns: 0...0, rows: 0...1), CellArea(columns: 0...2, rows: 3...3)
      ])
    }
    let id = model.workbook.sheets[0].id
    // It has several rows
    #expect(self.height(1, model) == 24 && self.height(2, model) == 24)
    func wrapped(_ width: CGFloat) -> Double {
      return max(24, self.text(self.long, CellStyle(wrap: true)).height(inWidth: width))
    }
    #expect(self.height(4, model) == wrapped(3 * 96))
    try self.step { try model.setHidden(true, columns: 1...2, ofSheet: id) }
    #expect(self.height(4, model) == wrapped(96) && wrapped(96) > wrapped(3 * 96))
    try self.step { try model.setHidden(true, columns: 0...0, ofSheet: id) }
    #expect(self.height(4, model) == 24)
    #expect(self.height(6, model) > 24)
    try self.step { try model.setHidden(true, columns: 3...3, ofSheet: id) }
    #expect(self.height(6, model) == 24)
  }

  @Test func followsResults() async throws {
    let formula = "=if A1 > 1 then \"a\\nb\\nc\" else \"x\""
    let model = try await self.makeModel(["A1": "1", "B1": formula])
    let id = model.workbook.sheets[0].id
    let state = try #require(model.state(of: self.position("B1"), sheet: id))
    #expect(state.error == nil && state.text == "x")
    #expect(self.height(1, model) == 24)
    try self.step { try model.setCell("2", at: self.position("A1"), sheet: id) }
    await model.waitUntilIdle()
    #expect(self.height(1, model) == self.text("a\nb\nc").height(inWidth: 96))
  }

  @Test func rowsMoveWithTheirHeights() async throws {
    let model = try await self.makeModel(["A2": self.lines, "A3": "x"])
    let id = model.workbook.sheets[0].id
    let height = self.height(2, model)
    let count = model.rowHeights.measuredCount
    self.undoManager.beginUndoGrouping()
    try await model.apply(.insertRows(at: 0, count: 2), toSheet: id)
    self.undoManager.endUndoGrouping()
    await model.waitUntilIdle()
    #expect(self.height(4, model) == height && self.height(2, model) == 24)
    self.undoManager.beginUndoGrouping()
    try await model.move(IndexMove(isColumns: false, indices: 3...3, target: 0), ofSheet: id)
    self.undoManager.endUndoGrouping()
    await model.waitUntilIdle()
    #expect(self.height(1, model) == height && self.height(4, model) == 24)
    #expect(model.rowHeights.measuredCount == count)
  }

  // MARK: - Fixed and automatic heights

  @Test func switches() async throws {
    let model = try await self.makeModel(["A1": self.lines, "A3": self.lines]) {
      $0.layout.rowHeights = [0: 30, 1: 80]
      $0.layout.hiddenRows.insert(3...3)
    }
    let id = model.workbook.sheets[0].id
    let automatic = self.text(self.lines).height(inWidth: 96)
    #expect(self.height(1, model) == 30 && self.height(3, model) == automatic)
    let rows = GridSelection(CellPosition(column: 0, row: 0), .rows)
      .extended(to: CellPosition(column: 0, row: 4))
    func layout() -> SheetLayout {
      return model.workbook.sheets[0].layout
    }
    #expect(layout().resizableRows(in: rows) == [0, 1, 2, 4])
    // Only some are automatic, so all of them become automatic
    #expect(!layout().hasAutomaticHeight(rows))
    #expect(layout().hasAutomaticHeight(GridSelection(CellPosition(column: 0, row: 2), .rows)))
    func change(_ isAutomatic: Bool) throws {
      let axis = self.geometry(model).rows
      try self.step {
        try model.setAutomaticHeight(isAutomatic, ofRows: Dictionary(
          uniqueKeysWithValues: layout().resizableRows(in: rows).map {
            ($0, Double(axis.size(of: $0)))
          }), ofSheet: id)
      }
    }
    try change(true)
    #expect(layout().rowHeights.isEmpty && layout().hasAutomaticHeight(rows))
    #expect(self.undoManager.undoActionName == "Automatic Row Heights")
    #expect(self.height(1, model) == automatic && self.height(2, model) == 24)
    try change(false)
    #expect(layout().rowHeights == [0: automatic, 1: 24, 2: automatic, 4: 24])
    #expect(self.undoManager.undoActionName == "Fixed Row Heights")
    try self.step { try model.setCell("x", at: self.position("A1"), sheet: id) }
    #expect(self.height(1, model) == automatic)
    self.undoManager.undo()
    self.undoManager.undo()
    #expect(layout().rowHeights.isEmpty)
    self.undoManager.undo()
    #expect(layout().rowHeights == [0: 30, 1: 80] && self.height(1, model) == 30)
    self.undoManager.redo()
    #expect(self.height(1, model) == automatic)
  }

  @Test func theDocumentDoesNotChange() async throws {
    let model = try await self.makeModel(["A1": self.lines])
    let (workbook, version) = (model.workbook, model.version)
    #expect(self.height(1, model) > 24)
    #expect(model.workbook == workbook && model.version == version)
    #expect(model.workbook.sheets[0].layout.rowHeights.isEmpty && !self.undoManager.canUndo)
    // A row that is automatic already does not become a step
    let id = model.workbook.sheets[0].id
    try model.setAutomaticHeight(true, ofRows: [0: 50], ofSheet: id)
    #expect(model.version == version && !self.undoManager.canUndo)
  }

  // MARK: - Measuring

  @Test func measuresOnlyWhatHasChanged() async throws {
    var cells: [String: String] = [:]
    for row in 1...50 {
      cells["A\(row)"] = "\(row) " + self.long
      cells["B\(row)"] = "Plain \(row)"
    }
    let model = try await self.makeModel(cells) {
      $0.changeStyles(in: StyleArea(columns: 0...0, rows: nil)) { $0.wrap = true }
    }
    let id = model.workbook.sheets[0].id
    func measured(_ change: () throws -> Void) rethrows -> Int {
      let count = model.rowHeights.measuredCount
      try self.step(change)
      _ = self.geometry(model)
      return model.rowHeights.measuredCount - count
    }
    // Plain text in one line is never measured
    #expect(measured {} == 50)
    #expect(measured {} == 0)
    for y in [CGFloat(0), 500, 900] {
      let visible = CGRect(x: 0, y: y, width: 500, height: 480)
      _ = self.geometry(model, visible: visible, isScrolling: true)
      #expect(measured { _ = self.geometry(model, visible: visible) } == 0)
    }
    #expect(try measured { try model.setCell("y", at: self.position("B3"), sheet: id) } == 0)
    #expect(try measured {
      try model.setCell("New " + self.long, at: self.position("A3"), sheet: id)
    } == 1)
    #expect(try measured { try model.setColumnWidths([1: 40], ofSheet: id) } == 0)
    #expect(try measured {
      try model.changeStyles(in: self.area("A1:B50"), ofSheet: id) {
        $0.color = StyleColor(red: 255, green: 0, blue: 0)
      }
    } == 0)
    #expect(try measured {
      try model.changeStyles(in: self.area("A7"), ofSheet: id) { $0.bold = true }
    } == 1)
    #expect(try measured { try model.setColumnWidths([0: 70], ofSheet: id) } == 50)
    let count = model.rowHeights.measuredCount
    self.undoManager.undo()
    _ = self.geometry(model)
    #expect(model.rowHeights.measuredCount == count)
  }

  @Test func measuresHiddenCellsLater() async throws {
    var cells: [String: String] = [:]
    for row in 1...3000 {
      cells["A\(row)"] = "\(row) " + self.long
    }
    let model = try await self.makeModel(cells) {
      $0.layout.rowCount = 3000
      $0.changeStyles(in: StyleArea(columns: 0...0, rows: nil)) { $0.wrap = true }
    }
    let first = self.geometry(model)
    #expect(model.rowHeights.measuredCount < 50 && model.rowHeights.isMeasuring)
    #expect(first.rows.size(of: 0) > 24 && first.rows.size(of: 2999) == 24)
    // While the user drags the border of the column, only the visible cells are measured
    await self.waitUntilMeasured(model)
    let count = model.rowHeights.measuredCount
    let height = self.height(3000, model)
    let dragged = self.geometry(model, columnWidths: [0: 60])
    #expect(dragged.rows.size(of: 0) > first.rows.size(of: 0))
    #expect(Double(dragged.rows.size(of: 2999)) == height)
    #expect(1..<50 ~= model.rowHeights.measuredCount - count && !model.rowHeights.isMeasuring)
    #expect(self.geometry(model).rows == self.geometry(model, isScrolling: true).rows)
    #expect(1..<50 ~= model.rowHeights.measuredCount - count)
    #expect(self.geometry(model, isScrolling: true).rows.size(of: 2999) > 24)
    #expect(count == 3000)
  }

  @Test func nothingMovesWhileScrolling() async throws {
    let model = try await self.makeModel(["A1": "1", "B1": "x"])
    let id = model.workbook.sheets[0].id
    let sheet = model.snapshot(ofSheet: id)!
    var states = model.states[id]!
    _ = self.geometry(model)
    states[try self.position("B1")]?.text = self.lines
    model.rowHeights.changed([try self.position("B1")], ofSheet: id)
    func height(isScrolling: Bool) -> CGFloat {
      return model.rowHeights.geometry(of: sheet, states: states, settings: WorkbookSettings(),
                                       isScrolling: isScrolling).rows.size(of: 0)
    }
    #expect(height(isScrolling: true) == 24)
    #expect(height(isScrolling: false) > 24)
  }

  // MARK: - Scrolling

  @Test func keepsWhatIsVisible() {
    func geometry(_ heights: [Int: Double], count: Int = 200) -> GridGeometry {
      var sheet = WorkbookSheet(name: "Data")
      sheet.layout.rowCount = count
      return GridGeometry(sheet, automaticHeights: heights)
    }
    func scrolled(_ y: CGFloat,
                  _ old: [Int: Double],
                  _ new: [Int: Double],
                  frozen: Int = 0,
                  count: Int = 200) -> CGFloat {
      let visible = CGRect(x: 50, y: y, width: 500, height: 240)
      let viewport = GridViewport(geometry(new, count: count), visible: visible,
                                  frozenRows: frozen)
      let origin = viewport.origin(keepingRows: geometry(old).rows, frozenRows: frozen)
      #expect(origin.x == 50)
      return origin.y
    }
    // Row 10 is the first one, and one above it grows or becomes smaller
    #expect(scrolled(240, [:], [2: 60]) == 276)
    #expect(scrolled(276, [2: 60], [:]) == 240)
    // Rows that are visible or below do not matter
    #expect(scrolled(240, [:], [10: 60, 50: 100]) == 240)
    // A row that is only partly visible grows upwards
    #expect(scrolled(250, [:], [10: 60]) == 286)
    // At the start, nothing is above
    #expect(scrolled(0, [:], [0: 60]) == 0)
    // Frozen rows push the others down
    #expect(scrolled(240, [:], [0: 60], frozen: 1) == 240)
    #expect(scrolled(240, [:], [0: 60, 3: 34], frozen: 1) == 250)
    // A row that is higher than the view keeps its place, as far as this is possible
    #expect(scrolled(300, [10: 400], [2: 60, 10: 400]) == 336)
    #expect(scrolled(300, [10: 400], [:]) == 264)
    // After inserting rows, the grid stays where it is
    #expect(scrolled(240, [2: 60], [3: 60], count: 201) == 240)
  }

  /// The selection can be anywhere when rows change, e.g. after an undo or a new result.
  @Test func anOldSelectionDoesNotScroll() throws {
    var sheet = WorkbookSheet(name: "Data")
    sheet.layout.rowCount = 200
    let viewport = GridViewport(GridGeometry(sheet),
                                visible: CGRect(x: 0, y: 1200, width: 500, height: 240))
    let first = try #require(GridSelection("A1"))
    let second = try #require(GridSelection("A2"))
    #expect(viewport.origin(selecting: first, after: first) == CGPoint(x: 0, y: 1200))
    #expect(viewport.origin(selecting: second, after: first) == CGPoint(x: 0, y: 24))
  }
}
