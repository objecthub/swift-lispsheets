//
//  FillTests.swift
//  LispSheetsTests
//

import CoreGraphics
import Foundation
import Testing
import LispKit
import LispKitCS
@testable import LispSheets

/// Tests of which content the cells get when others are continued
struct FillSeriesTests {

  /// Returns the inputs of the cells with the given indices; nil if there is no series.
  private func fill(_ inputs: [String],
                    _ indices: Range<Int>,
                    _ mode: FillMode = .series,
                    locale: String = "en_US") throws -> [String]? {
    let contents = try inputs.map { try CellContent(input: $0) }
    let names = FillNames(Locale(identifier: locale))
    return FillSeries(contents, mode, names: names).map { series in
      indices.map { series[$0]?.input ?? "nil" }
    }
  }

  @Test(arguments: [
    (["100", "150"], ["200", "250", "300"]),
    (["10", "7"], ["4", "1", "-2"]),
    (["5", "5"], ["5", "5", "5"]),
    (["1/2", "3/4"], ["1", "5/4", "3/2"]),
    (["0.1", "0.2"], ["0.3", "0.4", "0.5"]),
    (["0.1", "0.2", "0.3"], ["0.4", "0.5", "0.6"]),
    (["9223372036854775806", "9223372036854775807"],
     ["9223372036854775808", "9223372036854775809", "9223372036854775810"]),
    (["Week 1"], ["Week 2", "Week 3", "Week 4"]),
    (["Q1", "Q3"], ["Q5", "Q7", "Q9"]),
    (["Item 008"], ["Item 009", "Item 010", "Item 011"]),
    (["Monday"], ["Tuesday", "Wednesday", "Thursday"]),
    (["Sat"], ["Sun", "Mon", "Tue"]),
    (["Mon", "Wed"], ["Fri", "Sun", "Tue"]),
    (["Nov"], ["Dec", "Jan", "Feb"]),
    (["Apr", "May"], ["Jun", "Jul", "Aug"]),
    (["May"], ["June", "July", "August"]),
    (["2026-12-30"], ["2026-12-31", "2027-01-01", "2027-01-02"]),
    (["2026-01-01", "2026-01-08"], ["2026-01-15", "2026-01-22", "2026-01-29"]),
    (["2026-01-15", "2026-02-15"], ["2026-03-15", "2026-04-15", "2026-05-15"]),
    (["2026-01-31", "2026-02-28"], ["2026-03-31", "2026-04-30", "2026-05-31"]),
    (["2026-01-30", "2026-02-28"], ["2026-03-30", "2026-04-30", "2026-05-30"]),
    (["2026-02-28", "2027-02-28"], ["2028-02-28", "2029-02-28", "2030-02-28"]),
    (["2024-02-29", "2025-02-28"], ["2026-02-28", "2027-02-28", "2028-02-29"]),
    (["2026-12-24T08:30"], ["2026-12-25T08:30:00", "2026-12-26T08:30:00", "2026-12-27T08:30:00"]),
  ])
  func continuesSeries(_ inputs: [String], _ expected: [String]) throws {
    #expect(try self.fill(inputs, inputs.count..<(inputs.count + 3)) == expected)
  }

  @Test(arguments: [
    ["1"], ["0.5"], ["1", "2", "4"], ["1", "Week 2"], ["true"], ["Anna"], ["Anna", "Ben"],
    ["Week 1", "Day 2"], ["Week 1", "Week 2", "Week 4"], ["Monday", "Tue"], ["=A1"], ["=A1", "2"],
    ["1", ""], ["2026-01-01", "2026-01-02", "2026-01-05"], ["2026-01-01T08:00", "2026-01-01T09:00"],
    ["Mon", "Tue", "Fri"], ["2026-01-01", "3"], ["No. 1234567890123"],
  ])
  func repeatsOthers(_ inputs: [String]) throws {
    #expect(try self.fill(inputs, inputs.count..<(inputs.count + 1)) == nil)
  }

  @Test func runsBackwards() throws {
    #expect(try self.fill(["100", "150"], -3..<0) == ["-50", "0", "50"])
    #expect(try self.fill(["Monday"], -2..<0) == ["Saturday", "Sunday"])
    #expect(try self.fill(["2026-03-31", "2026-04-30"], -2..<0) == ["2026-01-31", "2026-02-28"])
    #expect(try self.fill(["Week 1"], -2..<0) == ["Week 1", "Week 0"])
  }

  @Test func doesTheOpposite() throws {
    #expect(try self.fill(["1"], 1..<4, .opposite) == ["2", "3", "4"])
    #expect(try self.fill(["1/2"], 1..<2, .opposite) == ["3/2"])
    #expect(try self.fill(["1.5"], 1..<2, .opposite) == ["2.5"])
    for inputs in [["1", "2"], ["Week 1"], ["Monday"], ["2026-01-01"]] {
      #expect(try self.fill(inputs, 2..<3, .opposite) == nil)
    }
    #expect(try self.fill(["1", "2"], 2..<3, .copies) == nil)
  }

  @Test func usesTheLanguage() throws {
    #expect(try self.fill(["Montag"], 1..<3, locale: "de_CH") == ["Dienstag", "Mittwoch"])
    #expect(try self.fill(["Dezember"], 1..<2, locale: "de_CH") == ["Januar"])
    #expect(try self.fill(["Montag"], 1..<2) == nil)
  }

  /// Dates with a time zone keep their time when the offset changes.
  @Test func keepsTheTimeOfDates() throws {
    let input = "2026-03-28T08:30:00+01:00[Europe/Zurich]"
    #expect(try self.fill([input], 1..<2) == ["2026-03-29T08:30:00+02:00[Europe/Zurich]"])
  }
}

/// Tests of filling cells, for the user and for programs
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct FillTests {

  private let undoManager = UndoManager()
  private let red = CellStyle(background: StyleColor(red: 255, green: 0, blue: 0))
  private let line = CellBorders.Edge(color: nil, width: 1)

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  private func area(_ name: String) throws -> CellArea {
    return try #require(GridSelection(name)?.area)
  }

  /// Creates a workbook whose first sheet has `rows`; empty texts are empty cells.
  private func makeModel(_ rows: [[String]],
                         initializer: String = "",
                         _ change: (inout WorkbookSheet) throws -> Void = { _ in })
      async throws -> WorkbookModel {
    var workbook = Workbook()
    workbook.settings.locale = "en_US"
    var sheet = try self.makeSheet(rows)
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

  private func makeSheet(_ rows: [[String]]) throws -> WorkbookSheet {
    var sheet = WorkbookSheet(name: "Data")
    for (row, inputs) in rows.enumerated() {
      for (column, input) in inputs.enumerated() where !input.isEmpty {
        sheet.cells[CellPosition(column: column, row: row)] = Cell(try CellContent(input: input))
      }
    }
    return sheet
  }

  /// The inputs of the cells in `name`, row by row
  private func inputs(_ name: String, _ model: WorkbookModel) throws -> [[String]] {
    let area = try self.area(name)
    let cells = model.workbook.sheets[0].cells
    return area.rows.map { row in
      area.columns.map { cells[CellPosition(column: $0, row: row)]?.content?.input ?? "" }
    }
  }

  private func text(_ name: String, _ model: WorkbookModel) throws -> String? {
    return model.state(of: try self.position(name), sheet: model.workbook.sheets[0].id)?.text
  }

  /// Fills like dragging the square of the selected cells `source` until `all` are in the frame.
  private func fill(_ model: WorkbookModel,
                    _ source: String,
                    to all: String,
                    _ mode: FillMode = .series) async throws {
    let plan = try #require(FillPlan(try self.area(source), filling: try self.area(all)))
    try await model.fill(plan, mode, ofSheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
  }

  private func fill(_ model: WorkbookModel,
                    _ command: FillCommand,
                    _ selection: String) async throws {
    let area = try #require(GridSelection(selection)).styleArea
    try await model.fill(command, in: area, ofSheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
  }

  // MARK: - Which cells

  @Test func findsTheDirection() throws {
    let source = try self.area("B2:C3")
    let expected: [(String, FillPlan.Direction, Int, String)] = [
      ("B2:C5", .down, 2, "B4:C5"), ("B4:C5", .down, 2, "B4:C5"), ("B1:C3", .up, 1, "B1:C1"),
      ("B2:F3", .right, 3, "D2:F3"), ("A2:A3", .left, 1, "A2:A3"),
    ]
    for (name, direction, count, target) in expected {
      let plan = try #require(FillPlan(source, filling: try self.area(name)), "\(name)")
      #expect(plan.direction == direction && plan.count == count)
      #expect(try plan.target == self.area(target))
    }
    for name in ["B2:C3", "B2:D4", "B1:C4", "B5:C6", "B4:B5", "B3:C5"] {
      #expect(FillPlan(source, filling: try self.area(name)) == nil, "\(name)")
    }
  }

  @Test func followsTheMouse() throws {
    let geometry = GridGeometry(WorkbookSheet(name: "Data"))
    let source = try self.area("B2")
    func plan(_ x: CGFloat, _ y: CGFloat) -> FillPlan? {
      return geometry.fillPlan(from: source, to: CGPoint(x: x, y: y))
    }
    // B2 is from (96, 24) to (192, 48)
    #expect(plan(150, 100) == FillPlan(source, .down, 3))
    #expect(plan(150, 10) == FillPlan(source, .up, 1))
    #expect(plan(400, 100) == FillPlan(source, .right, 3))
    #expect(plan(20, 30) == FillPlan(source, .left, 1))
    #expect(plan(191, 47) == nil)
    // The sheet ends
    #expect(plan(150, 1_000_000) == FillPlan(source, .down, 198))
  }

  @Test func followsTheNeighbors() throws {
    var sheet = try self.makeSheet([["a", "1", "x"], ["b", "", "x"], ["c", "", "x"], ["", "", "x"]])
    func count(_ name: String) throws -> Int? {
      return sheet.fillPlan(below: try self.area(name))?.count
    }
    #expect(try count("B1") == 2)
    // Only the right neighbor has content
    #expect(try count("B1:B3") == 1)
    #expect(try count("A4") == nil)
    // Hidden columns are no neighbors
    sheet.layout.hiddenColumns.insert(0...0)
    #expect(try count("B1") == 3)
    sheet.layout.hiddenColumns.remove(0...0)
    // It stops before other content
    sheet.cells[try self.position("B3")] = Cell(.value(CellValue(5)))
    #expect(try count("B1") == 1)
  }

  @Test func findsTheStart() throws {
    let sheet = try self.makeSheet([["1", "a", ""], ["2", "b", ""], ["", "", ""], ["", "", ""]])
    func plan(_ command: FillCommand, _ name: String) throws -> FillPlan? {
      return try sheet.fillPlan(for: command, in: try #require(GridSelection(name)).styleArea)
    }
    #expect(try plan(.automatic, "A1:B4") == FillPlan(try self.area("A1:B2"), .down, 2))
    #expect(try plan(.automatic, "A1:C2") == FillPlan(try self.area("A1:B2"), .right, 1))
    #expect(try plan(.automatic, "A:A") == FillPlan(try self.area("A1:A2"), .down, 198))
    #expect(throws: FillError.nothingToFill) { try plan(.automatic, "A1:B2") }
    #expect(throws: FillError.nothingToFill) { try plan(.automatic, "A3:B4") }
    #expect(try plan(.down, "A1:B4") == FillPlan(try self.area("A1:B1"), .down, 3))
    #expect(try plan(.right, "A1:C2") == FillPlan(try self.area("A1:A2"), .right, 2))
    #expect(try plan(.down, "A1:B1") == nil)
  }

  // MARK: - Filling

  @Test func fillsEachColumn() async throws {
    let model = try await self.makeModel([["1", "Mon", "=A1 * $A$1", "x"],
                                          ["3", "Tue", "=A2 * $A$1", ""]])
    let before = model.workbook
    try await self.fill(model, "A1:D2", to: "A1:D5")
    #expect(try self.inputs("A3:D5", model) == [
      ["5", "Wed", "=A3 * $A$1", "x"], ["7", "Thu", "=A4 * $A$1", ""],
      ["9", "Fri", "=A5 * $A$1", "x"]
    ])
    #expect(try self.text("C5", model) == "9")
    #expect(self.undoManager.undoActionName == "Fill")
    self.undoManager.undo()
    #expect(model.workbook == before)
  }

  @Test func fillsSidewaysAndBackwards() async throws {
    let model = try await self.makeModel([["", "", "10", "20"], ["", "", "=C1", "7"]])
    try await self.fill(model, "C1:D2", to: "A1:B2")
    #expect(try self.inputs("A1:D2", model) == [["-10", "0", "10", "20"], ["=A1", "7", "=C1", "7"]])
    try await self.fill(model, "D1", to: "D1:F1")
    #expect(try self.inputs("D1:F1", model) == [["20", "20", "20"]])
    try await self.fill(model, "D1", to: "D1:F1", .opposite)
    #expect(try self.inputs("D1:F1", model) == [["20", "21", "22"]])
  }

  @Test func replacesContent() async throws {
    let model = try await self.makeModel([["a", ""], ["1", "2"], ["3", "4"]])
    try await self.fill(model, "A1:B1", to: "A1:B3")
    #expect(try self.inputs("A1:B3", model) == [["a", ""], ["a", ""], ["a", ""]])
  }

  @Test func runsCommands() async throws {
    let model = try await self.makeModel([["1", "2", "=A1", ""], ["2", "", "", ""]])
    try await self.fill(model, .automatic, "A1:A4")
    #expect(try self.inputs("A1:A4", model) == [["1"], ["2"], ["3"], ["4"]])
    #expect(self.undoManager.undoActionName == "Autofill")
    // These never make a series
    try await self.fill(model, .down, "A1:C3")
    #expect(try self.inputs("A1:C3", model) == [["1", "2", "=A1"], ["1", "2", "=A2"],
                                                ["1", "2", "=A3"]])
    try await self.fill(model, .right, "C1:D2")
    #expect(try self.inputs("C1:D2", model) == [["=A1", "=B1"], ["=A2", "=B2"]])
  }

  @Test func copiesStyles() async throws {
    let model = try await self.makeModel([["1"], ["2"]]) { sheet in
      sheet.cells[CellPosition(column: 0, row: 0)]?.style = self.red
      sheet.setBorders(.outside, self.line, in: StyleArea(columns: 0...0, rows: 0...1),
                       workbookStyle: CellStyle())
    }
    try await self.fill(model, "A1:A2", to: "A1:A5")
    let sheet = model.workbook.sheets[0]
    func style(_ row: Int) -> CellStyle {
      return sheet.effectiveStyle(at: CellPosition(column: 0, row: row), workbookStyle: CellStyle())
    }
    #expect((0..<5).map { style($0).background != nil } == [true, false, true, false, true])
    let borders = (0..<5).map {
      sheet.border(.top, at: CellPosition(column: 0, row: $0), workbookStyle: CellStyle()) != nil
    }
    #expect(borders == [true, false, true, false, true])
    #expect(sheet.border(.left, at: CellPosition(column: 0, row: 4),
                         workbookStyle: CellStyle()) == self.line)
  }

  @Test func repeatsMergedCells() async throws {
    let model = try await self.makeModel([["a", "", "1"], ["", "", "2"]]) { sheet in
      sheet.layout.mergedAreas.insert(CellArea(columns: 0...1, rows: 0...1))
    }
    try await self.fill(model, "A1:C2", to: "A1:C6")
    let merged = model.workbook.sheets[0].layout.mergedAreas
    #expect(merged.areas.map(\.description) == ["A1:B2", "A3:B4", "A5:B6"])
    #expect(try self.inputs("A5:C6", model) == [["a", "", "5"], ["", "", "6"]])
    let before = model.workbook
    await #expect(throws: FillError.incompleteCopy(CellArea(columns: 0...1, rows: 0...1))) {
      try await self.fill(model, "A1:C2", to: "A1:C5")
    }
    // The cells are not merged in the same way
    await #expect(throws: FillError.mergedCell(CellArea(columns: 0...1, rows: 2...3))) {
      try await self.fill(model, "C3:C4", to: "A3:B4")
    }
    #expect(model.workbook == before)
  }

  @Test func showsTheLastValue() async throws {
    let model = try await self.makeModel([["Week 1", "=A1", ""]])
    let id = model.workbook.sheets[0].id
    func preview(_ source: String, _ all: String) throws -> String? {
      let plan = try #require(FillPlan(try self.area(source), filling: try self.area(all)))
      return model.preview(of: plan, .series, ofSheet: id)
    }
    #expect(try preview("A1", "A1:A9") == "Week 9")
    #expect(try preview("A1:B1", "A1:B3") == "=A3")
    #expect(try preview("C1", "C1:C3") == nil)
  }

  @Test func callsChangeHandlersOnce() async throws {
    let model = try await self.makeModel([["1"], ["2"]], initializer: """
      (define count 0)
      (add-change-handler! #f "A1:A9" (lambda (sheet cells)
        (set! count (+ count 1))
        (cell-set! sheet "C1" count)
        (cell-set! sheet "C2" (length cells))))
      """)
    #expect(model.outcome.sheets.values.compactMap(\.error) == [])
    try await self.fill(model, "A1:A2", to: "A1:A5")
    #expect(try self.inputs("A5", model) == [["5"]])
    #expect(try self.inputs("C1:C2", model) == [["1"], ["3"]])
  }

  // MARK: - Programs

  private func run(_ body: String, _ rows: [[String]]) async throws -> WorkbookModel {
    let model = try await self.makeModel(
      rows, initializer: "(add-command! \"Test\" (lambda () \(body)))")
    #expect(model.outcome.sheets.values.compactMap(\.error) == [])
    let command = try #require(model.commands.first)
    try await model.runCommand(command, sheet: model.workbook.sheets[0].id)
    await model.waitUntilIdle()
    return model
  }

  @Test func fillsInPrograms() async throws {
    let model = try await self.run("""
      (range-autofill! #f "A1:B2" "A3:B4")
      (range-autofill! #f "A1" "A1:C1")
      (cell-set! #f "E1" (cell-ref #f 1 3))
      """, [["Jan", "10"], ["Feb", "=B1 * 2"]])
    #expect(model.commandError == nil)
    #expect(try self.inputs("A1:C4", model) == [["Jan", "Feb", "Mar"], ["Feb", "=B1 * 2", ""],
                                                ["Mar", "10", ""], ["Apr", "=B3 * 2", ""]])
    #expect(try self.inputs("E1", model) == [["20"]])
  }

  @Test(arguments: [
    "(range-autofill! #f \"A1\" \"B2:B3\")", "(range-autofill! #f \"A1\" \"A1\")",
    "(range-autofill! #f \"A1\" \"A*:B*\")", "(range-autofill! #f \"A1:A2\" \"A1:B3\")"
  ])
  func checksArguments(_ body: String) async throws {
    let model = try await self.run(body, [["1"], ["2"]])
    #expect(model.commandError != nil)
    #expect(try self.inputs("A1:B3", model) == [["1", ""], ["2", ""], ["", ""]])
  }
}
