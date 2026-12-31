//
//  SheetViewTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
import LispKit
import LispKitCS
@testable import LispSheets

/// Tests of sheet views: which rows they show, how they follow changes of the sheet, and which
/// cells commands change while a view is active
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct SheetViewTests {

  private let undoManager = UndoManager()
  private let rows = [
    ["Region", "Product", "Amount"],
    ["North", "Pen", "10"],
    ["South", "Ink", "200"],
    ["north", "Ink", "300"],
    ["East", "Pen", ""],
    ["South", "Pen", "50"]
  ]

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  private func styleArea(_ name: String) throws -> StyleArea {
    return try #require(GridSelection(name)).styleArea
  }

  /// Creates a workbook whose first sheet has the rows and one view, which is active.
  private func makeModel(_ rows: [[String]]? = nil,
                         initializer: String = "",
                         frozenRows: Int = 0,
                         _ change: (inout SheetView) -> Void = { _ in }) async throws
      -> WorkbookModel {
    var workbook = Workbook()
    workbook.settings.locale = "en_US"
    var sheet = WorkbookSheet(name: "Data")
    for (row, inputs) in (rows ?? self.rows).enumerated() {
      for (column, input) in inputs.enumerated() where !input.isEmpty {
        sheet.cells[CellPosition(column: column, row: row)] =
          Cell(try CellContent(input: input))
      }
    }
    sheet.layout.frozenRows = frozenRows
    sheet.initializer.syntax = .lispkit
    sheet.initializer.source = initializer
    var view = SheetView(name: "Test")
    change(&view)
    sheet.views = [view]
    workbook.sheets = [sheet, WorkbookSheet(name: "Other")]
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    model.undoManager = self.undoManager
    await model.waitUntilIdle()
    #expect(model.loadError == nil)
    if !model.isTrusted {
      model.trust()
      await model.waitUntilIdle()
    }
    try model.showView(view.id, ofSheet: sheet.id)
    await model.waitUntilIdle()
    return model
  }

  private func invariant(_ predicate: String,
                         _ columns: Int...,
                         syntax: CSSyntax = .cs) -> RowInvariant {
    var invariant = RowInvariant()
    invariant.isOn = true
    invariant.predicate = predicate
    invariant.columns = columns.map { .column($0) }
    invariant.syntax = syntax
    return invariant
  }

  private func sheet(_ model: WorkbookModel) -> WorkbookSheet {
    return model.workbook.sheets[0]
  }

  /// The numbers of the visible rows, as the user sees them
  private func shown(_ model: WorkbookModel) throws -> [Int] {
    let snapshot = try #require(model.snapshot(ofSheet: self.sheet(model).id))
    let last = self.sheet(model).cells.filter { $0.value.content != nil }.keys.map(\.row).max() ?? 0
    return snapshot.layout.hiddenRows.outside(in: 0...last).map { $0 + 1 }
  }

  private func state(_ model: WorkbookModel) throws -> ViewState {
    let active = try #require(model.activeViews[self.sheet(model).id])
    #expect(!active.state.isPending)
    return active.state
  }

  private func input(_ name: String, _ model: WorkbookModel) throws -> String {
    return self.sheet(model).cells[try self.position(name)]?.content?.input ?? ""
  }

  /// Changes the only view.
  private func edit(_ model: WorkbookModel, _ change: (inout SheetView) -> Void) async throws {
    var view = self.sheet(model).views[0]
    change(&view)
    try model.setView(view, ofSheet: self.sheet(model).id)
    await model.waitUntilIdle()
  }

  /// Makes a change that is an undo step of its own. Otherwise, a step only ends when the
  /// run loop of the app gets the next event.
  private func step(_ change: () throws -> Void) rethrows {
    self.undoManager.groupsByEvent = false
    self.undoManager.beginUndoGrouping()
    defer {
      self.undoManager.endUndoGrouping()
    }
    try change()
  }

  // MARK: - Column filters

  @Test func newViewsShowAllRows() async throws {
    let model = try await self.makeModel()
    #expect(try self.shown(model) == [1, 2, 3, 4, 5, 6])
    let counts = try #require(model.rowCounts(ofSheet: self.sheet(model).id))
    #expect(counts.shown == 5 && counts.total == 5)
    #expect(try self.state(model).header == 0)
  }

  @Test func filtersByValues() async throws {
    let model = try await self.makeModel { $0.filters[0] = .only([.init(text: "North")]) }
    // Upper and lower case make no difference
    #expect(try self.shown(model) == [1, 2, 4])
    try await self.edit(model) { $0.filters[0] = .except([.init(text: "south")]) }
    #expect(try self.shown(model) == [1, 2, 4, 5])
    try await self.edit(model) { $0.filters[2] = .except([.blank]) }
    #expect(try self.shown(model) == [1, 2, 4])
  }

  @Test func filtersByConditions() async throws {
    let model = try await self.makeModel()
    func shown(_ column: Int, _ comparison: FilterCondition.Comparison,
               _ inputs: String...) async throws -> [Int] {
      let condition = try #require(FilterCondition(comparison, inputs: inputs))
      try await self.edit(model) { $0.filters = [column: .condition(condition)] }
      return try self.shown(model)
    }
    #expect(try await shown(2, .greater, "50") == [1, 3, 4])
    #expect(try await shown(2, .less, "200") == [1, 2, 6])
    #expect(try await shown(2, .between, "50", "200") == [1, 3, 6])
    #expect(try await shown(2, .notEqual, "50") == [1, 2, 3, 4])
    #expect(try await shown(2, .isBlank) == [1, 5])
    #expect(try await shown(2, .isNotBlank) == [1, 2, 3, 4, 6])
    #expect(try await shown(0, .isText, "NORTH") == [1, 2, 4])
    #expect(try await shown(0, .contains, "ou") == [1, 3, 6])
    #expect(try await shown(0, .doesNotContain, "th") == [1, 5])
    #expect(try await shown(0, .endsWith, "st") == [1, 5])
    #expect(FilterCondition(.greater, inputs: ["abc"]) == nil)
    #expect(FilterCondition(.between, inputs: ["1"]) == nil)
  }

  @Test func listsTheValuesOfAColumn() async throws {
    let model = try await self.makeModel { $0.filters = [0: .all, 1: .only([.init(text: "Pen")])] }
    let id = self.sheet(model).id
    let regions = try await model.filterEntries(ofColumn: 0, sheet: id)
    #expect(regions.map(\.label) == ["East", "North", "South"])
    #expect(regions.map(\.count) == [1, 1, 1])
    // The filter of the column itself does not count
    let products = try await model.filterEntries(ofColumn: 1, sheet: id)
    #expect(products.map(\.label) == ["Ink", "Pen"])
    #expect(products.map(\.count) == [2, 3])
    let amounts = try await model.filterEntries(ofColumn: 2, sheet: id)
    #expect(amounts.map(\.label) == ["10", "50", "(Blank)"])
  }

  @Test func filtersByTheValueOfACell() async throws {
    let model = try await self.makeModel()
    let id = self.sheet(model).id
    try model.showView(nil, ofSheet: id)
    try await model.filterRows(byValueAt: try self.position("A3"), hides: false, ofSheet: id)
    await model.waitUntilIdle()
    // This has added a view
    #expect(self.sheet(model).views.count == 2)
    #expect(model.activeView(ofSheet: id)?.id == self.sheet(model).views[1].id)
    #expect(try self.shown(model) == [1, 3, 6])
    try await model.filterRows(byValueAt: try self.position("B3"), hides: true, ofSheet: id)
    await model.waitUntilIdle()
    #expect(self.sheet(model).views.count == 2)
    #expect(try self.shown(model) == [1, 6])
  }

  @Test func keepsValuesAndCondition() async throws {
    let model = try await self.makeModel { $0.filters[0] = .only([.init(text: "North")]) }
    let id = self.sheet(model).id
    let view = self.sheet(model).views[0].id
    func change(_ change: (inout ColumnFilter) -> Void) async throws {
      var filter = try #require(self.sheet(model).views[0].filters[0])
      change(&filter)
      try self.step {
        try model.setFilter(filter, ofColumn: 0, view: view, sheet: id)
      }
      await model.waitUntilIdle()
    }
    let values = try self.shown(model)
    // Without a condition, all rows are shown
    try await change { $0.usesCondition = true }
    #expect(try self.shown(model) == [1, 2, 3, 4, 5, 6])
    let condition = try #require(FilterCondition(.startsWith, inputs: ["s"]))
    try await change { $0.condition = condition }
    #expect(try self.shown(model) == [1, 3, 6])
    try await change { $0.usesCondition = false }
    #expect(try self.shown(model) == values)
    #expect(self.sheet(model).views[0].filters[0]?.condition == condition)
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(try self.shown(model) == [1, 3, 6])
    #expect(self.sheet(model).views[0].filters[0]?.values == .only([.init(text: "North")]))
    // The menu of a cell chooses values, but not on top of those that were not in use
    self.undoManager.beginUndoGrouping()
    try await model.filterRows(byValueAt: try self.position("A5"), hides: true, ofSheet: id)
    self.undoManager.endUndoGrouping()
    await model.waitUntilIdle()
    let filter = try #require(self.sheet(model).views[0].filters[0])
    #expect(filter.values == .except([.init(text: "East")]) && !filter.usesCondition)
    #expect(filter.condition == condition)
  }

  @Test func readsFiltersOfOtherVersions() throws {
    let condition = FilterCondition(.greater, .number(1))
    var view = SheetView(name: "Test")
    view.filters[0] = .condition(condition)
    var message = view.message
    // Once, there was either a choice of values or a condition
    message.filters[0].clearExcept()
    message.filters[0].usesCondition = false
    #expect(try SheetView(message, layout: SheetLayout()).filters[0] == .condition(condition))
    // A condition of a newer version
    message.filters[0].condition.comparison = .UNRECOGNIZED(99)
    let newer = try SheetView(message, layout: SheetLayout())
    #expect(newer.filters[0]?.isActive == false)
    #expect(newer.message == message)
  }

  // MARK: - Row invariants

  @Test func appliesFunctions() async throws {
    let model = try await self.makeModel {
      $0.rowInvariant = self.invariant("(a, r) => r != \"South\" and (a ?? 0) >= 10", 2, 0)
    }
    #expect(try self.state(model).error == nil)
    #expect(try self.shown(model) == [1, 2, 4])
    try await self.edit(model) { $0.filters[1] = .only([.init(text: "Ink")]) }
    #expect(try self.shown(model) == [1, 4])
    // Switched off, it is kept but has no effect
    try await self.edit(model) { $0.rowInvariant?.isOn = false }
    #expect(try self.shown(model) == [1, 3, 4])
  }

  @Test func appliesProceduresOfInitializers() async throws {
    let model = try await self.makeModel(initializer: """
      (define (large? x) (and (number? x) (> x 100)))
      (define (at-least limit) (lambda (x) (and (number? x) (>= x limit))))
      """) {
      $0.rowInvariant = self.invariant("large?", 2, syntax: .lispkit)
    }
    #expect(try self.shown(model) == [1, 3, 4])
    try await self.edit(model) { $0.rowInvariant?.predicate = "(at-least 50)" }
    #expect(try self.shown(model) == [1, 3, 4, 6])
  }

  @Test func followsCells() async throws {
    var rows = self.rows
    rows[0] += ["", "100"]
    let model = try await self.makeModel(rows) {
      $0.rowInvariant = self.invariant("a => (a ?? 0) >= E1", 2)
    }
    let id = self.sheet(model).id
    #expect(try self.shown(model) == [1, 3, 4])
    try model.setCell("50", at: try self.position("E1"), sheet: id)
    await model.waitUntilIdle()
    #expect(try self.shown(model) == [1, 3, 4, 6])
    // The reference follows, and so does the argument
    try await model.apply(.insertColumns(at: 0, count: 1), toSheet: id)
    await model.waitUntilIdle()
    let invariant = try #require(self.sheet(model).views[0].rowInvariant)
    #expect(invariant.predicate == "a => (a ?? 0) >= F1")
    #expect(invariant.columns == [.column(3)])
    #expect(try self.shown(model) == [1, 3, 4, 6])
  }

  @Test func reportsErrors() async throws {
    let model = try await self.makeModel {
      $0.rowInvariant = self.invariant("x => x > 20", 2)
    }
    // The blank cell in row 5 is no number
    var state = try self.state(model)
    #expect(state.error == nil)
    #expect(state.failedCount == 1)
    #expect(state.failure?.row == 4)
    #expect(try self.shown(model) == [1, 3, 4, 6])
    // A syntax error leaves the rows as they are
    try await self.edit(model) { $0.rowInvariant?.predicate = "x => x >" }
    state = try self.state(model)
    #expect(state.error != nil)
    #expect(try self.shown(model) == [1, 3, 4, 6])
    for predicate in ["17", "(x, y) => true", "unknown?"] {
      try await self.edit(model) { $0.rowInvariant?.predicate = predicate }
      #expect(try self.state(model).error != nil)
      #expect(try self.shown(model) == [1, 2, 3, 4, 5, 6])
    }
  }

  @Test func needsTrust() async throws {
    var workbook = Workbook()
    var sheet = WorkbookSheet(name: "Data")
    sheet.cells[CellPosition(column: 0, row: 0)] = Cell(try CellContent(input: "1"))
    var view = SheetView(name: "Code")
    view.rowInvariant = self.invariant("x => true", 0)
    sheet.views = [view, SheetView(name: "Filters")]
    workbook.sheets = [sheet]
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(opening: workbook, codeTrust: CodeTrust(defaults: defaults))
    await model.waitUntilIdle()
    #expect(!model.isTrusted)
    #expect(model.code.contains { $0.contains("x => true") })
    #expect(throws: WorkbookModel.ModelError.self) {
      try model.showView(view.id, ofSheet: sheet.id)
    }
    try model.showView(sheet.views[1].id, ofSheet: sheet.id)
    #expect(model.activeView(ofSheet: sheet.id) != nil)
  }

  // MARK: - Changes of the sheet

  @Test func followsColumns() async throws {
    // Without the numbers, only a frozen header can be told from the other rows
    let model = try await self.makeModel(frozenRows: 1) {
      $0.filters = [0: .only([.init(text: "South")])]
      $0.rowInvariant = self.invariant("(p, a) => a > 100", 1, 2)
    }
    let id = self.sheet(model).id
    #expect(try self.shown(model) == [1, 3])
    try await model.move(IndexMove(isColumns: true, indices: 0...0, target: 3), ofSheet: id)
    await model.waitUntilIdle()
    var view = self.sheet(model).views[0]
    #expect(Array(view.filters.keys) == [2])
    #expect(view.rowInvariant?.columns == [.column(0), .column(1)])
    #expect(try self.shown(model) == [1, 3])
    // Deleting an argument keeps its position
    try await model.apply(.deleteColumns(at: 1, count: 1), toSheet: id)
    await model.waitUntilIdle()
    view = self.sheet(model).views[0]
    #expect(Array(view.filters.keys) == [1])
    #expect(view.rowInvariant?.columns == [.column(0), .deleted("Amount")])
    #expect(try self.state(model).error != nil)
    #expect(try self.shown(model) == [1, 3, 6])
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(try self.state(model).error == nil)
    #expect(try self.shown(model) == [1, 3])
  }

  @Test func hidesColumnsAndRowsOnlyInTheView() async throws {
    let model = try await self.makeModel { $0.filters[0] = .except([.init(text: "East")]) }
    let id = self.sheet(model).id
    let view = self.sheet(model).views[0]
    func hidden() throws -> [[ClosedRange<Int>]] {
      let snapshot = try #require(model.snapshot(ofSheet: id))
      return [snapshot.layout.hiddenColumns.ranges, snapshot.ownHiddenRows.ranges]
    }
    try self.step { try model.setHidden(true, columns: 1...1, ofSheet: id) }
    // Row 5 is hidden by the filter already
    try self.step { try model.setHidden(true, rows: 3...4, ofSheet: id) }
    await model.waitUntilIdle()
    #expect(try hidden() == [[1...1], [3...3]])
    #expect(try self.shown(model) == [1, 2, 3, 6])
    #expect(try #require(model.rowCounts(ofSheet: id)).shown == 3)
    // The sheet has its own
    try model.showView(nil, ofSheet: id)
    #expect(try hidden() == [[], []])
    try self.step { try model.setHidden(true, columns: 2...2, ofSheet: id) }
    #expect(try hidden() == [[2...2], []])
    #expect(model.newView(ofSheet: id).hiddenColumns.ranges == [2...2])
    try model.showView(view.id, ofSheet: id)
    await model.waitUntilIdle()
    #expect(try hidden() == [[1...1], [3...3]])
    // A new view starts with what is hidden in the active one, but not with its filters
    let copy = model.newView(ofSheet: id)
    #expect(copy.hiddenColumns.ranges == [1...1])
    #expect(copy.hiddenRows.ranges == [3...3])
    #expect(copy.filters.isEmpty)
    try self.step { try model.addView(copy, toSheet: id) }
    try self.step { try model.setHidden(false, rows: 3...3, ofSheet: id) }
    #expect(self.sheet(model).views.map(\.hiddenRows.ranges) == [[], [3...3]])
    self.undoManager.undo()
    #expect(try hidden() == [[1...1], [3...3]])
    #expect(self.sheet(model).layout.hiddenColumns.ranges == [2...2])
  }

  @Test func hiddenColumnsAndRowsFollowTheSheet() async throws {
    let model = try await self.makeModel {
      $0.hiddenColumns = IndexRanges([1...1])
      $0.hiddenRows = IndexRanges([2...3])
    }
    let id = self.sheet(model).id
    try await model.apply(.insertColumns(at: 0, count: 1), toSheet: id)
    try await model.apply(.insertRows(at: 1, count: 2), toSheet: id)
    await model.waitUntilIdle()
    var view = self.sheet(model).views[0]
    #expect(view.hiddenColumns.ranges == [2...2])
    #expect(view.hiddenRows.ranges == [4...5])
    try await model.move(IndexMove(isColumns: true, indices: 2...2, target: 0), ofSheet: id)
    await model.waitUntilIdle()
    view = self.sheet(model).views[0]
    #expect(view.hiddenColumns.ranges == [0...0])
    #expect(self.sheet(model).layout.hiddenColumns.isEmpty)
  }

  @Test func reportsErrorsOfViews() async throws {
    let model = try await self.makeModel(frozenRows: 1) {
      $0.rowInvariant = self.invariant("", 1)
    }
    let id = self.sheet(model).id
    let view = self.sheet(model).views[0].id
    #expect(model.error(of: view, ofSheet: id) == nil)
    // Also without an expression, and while the view is not active
    try await model.apply(.deleteColumns(at: 1, count: 1), toSheet: id)
    await model.waitUntilIdle()
    #expect(model.error(of: view, ofSheet: id)?.contains("Product") ?? false)
    try model.showView(nil, ofSheet: id)
    #expect(model.error(of: view, ofSheet: id) != nil)
    try await self.edit(model) { $0.rowInvariant?.isOn = false }
    #expect(model.error(of: view, ofSheet: id) == nil)
    // The error of an expression stays until the definition changes
    try await self.edit(model) { $0.rowInvariant = self.invariant("1 + 1", 0) }
    try model.showView(view, ofSheet: id)
    await model.waitUntilIdle()
    #expect(model.error(of: view, ofSheet: id) != nil)
    try model.showView(nil, ofSheet: id)
    #expect(model.error(of: view, ofSheet: id) != nil)
    try await self.edit(model) { $0.rowInvariant = self.invariant("x => true", 0) }
    #expect(model.error(of: view, ofSheet: id) == nil)
  }

  @Test func isSavedWithTheSheet() throws {
    var sheet = WorkbookSheet(name: "Data")
    var view = SheetView(name: "Everything")
    view.rows = 1...20
    view.filters = [
      0: .only([.init(text: "a"), .blank, .error, .other, .boolean(true)]),
      1: .except([.number(3.5), .date(CellDate(year: 2026, month: 12, day: 31))]),
      2: .condition(FilterCondition(.between, .number(1), .number(2))),
      3: .condition(FilterCondition(.isBlank)),
      4: .all,
      5: ColumnFilter(values: .only([.number(1)]), condition: FilterCondition(.isBlank)),
      6: ColumnFilter(values: .except([.blank]), usesCondition: true)
    ]
    var invariant = self.invariant("ok?", 3, 1, syntax: .lispkit)
    invariant.columns.append(.deleted("Old"))
    invariant.isOn = false
    view.rowInvariant = invariant
    view.hiddenColumns = IndexRanges([1...2])
    view.hiddenRows = IndexRanges([4...4, 7...9])
    sheet.views = [view, SheetView(name: "Second")]
    var workbook = Workbook()
    workbook.sheets = [sheet]
    var bundle = WorkbookBundle()
    try bundle.update(WorkbookBundle.Part.all(of: workbook), from: workbook)
    #expect(try bundle.sheet(sheet.id).views == sheet.views)
  }

  @Test func canBeManaged() async throws {
    let model = try await self.makeModel { $0.filters[0] = .only([.init(text: "South")]) }
    let id = self.sheet(model).id
    let first = self.sheet(model).views[0]
    #expect(throws: WorkbookModel.ModelError.self) {
      try model.addView(SheetView(name: "Test"), toSheet: id)
    }
    var duplicate: WorkbookItem? = nil
    try self.step {
      duplicate = try model.duplicate(.view(first.id, id))
    }
    let copy = try #require(duplicate)
    #expect(self.sheet(model).views.count == 2)
    #expect(self.sheet(model).views[1].filters == first.filters)
    try self.step {
      try model.rename(copy, to: "Copy")
      model.move(copy, to: 0)
    }
    #expect(self.sheet(model).views.map(\.name) == ["Copy", "Test"])
    // Deleting the active view shows all rows
    try self.step {
      try model.removeView(first.id, ofSheet: id)
    }
    await model.waitUntilIdle()
    #expect(model.activeViews[id] == nil)
    #expect(try self.shown(model) == [1, 2, 3, 4, 5, 6])
    self.undoManager.undo()
    #expect(self.sheet(model).views.count == 2)
  }

  // MARK: - Commands

  @Test func keepsEditedRows() async throws {
    let model = try await self.makeModel { $0.filters[0] = .only([.init(text: "South")]) }
    let id = self.sheet(model).id
    try model.setCell("West", at: try self.position("A3"), sheet: id)
    await model.waitUntilIdle()
    #expect(try self.shown(model) == [1, 3, 6])
    #expect(model.activeViews[id]?.keptCount == 1)
    model.reapplyView(ofSheet: id)
    #expect(try self.shown(model) == [1, 6])
  }

  @Test func clearsAndFormatsVisibleCells() async throws {
    let model = try await self.makeModel { $0.filters[0] = .only([.init(text: "South")]) }
    let id = self.sheet(model).id
    try model.changeStyles(in: try self.styleArea("B2:C6"), ofSheet: id) { $0.bold = true }
    let bold = try ["B2", "B3", "B4", "B5", "B6"].map {
      self.sheet(model).effectiveStyle(at: try self.position($0),
                                       workbookStyle: CellStyle()).bold ?? false
    }
    #expect(bold == [false, true, false, false, true])
    let selection = try #require(GridSelection("C2:C6"))
    #expect(model.summary(of: selection, sheet: id).sum == 250)
    try model.clearCells(ofSheet: id, where: selection.contains)
    #expect(try ["C2", "C3", "C4", "C6"].map { try self.input($0, model) } == ["10", "", "300", ""])
  }

  @Test func copiesAndPastesVisibleRows() async throws {
    let model = try await self.makeModel { $0.filters[0] = .only([.init(text: "South")]) }
    let id = self.sheet(model).id
    let clip = try model.copyCells(in: try self.styleArea("B2:C6"), ofSheet: id)
    let other = model.workbook.sheets[1].id
    _ = try await model.paste(clip, into: try self.styleArea("A1"), ofSheet: other)
    let cells = model.workbook.sheets[1].cells.compactMapValues { $0.content?.input }
    #expect(cells == [try self.position("A1"): "Ink", try self.position("B1"): "200",
                      try self.position("A2"): "Pen", try self.position("B2"): "50"])
    // Two rows get into the two visible ones
    _ = try await model.paste(text: "1\n2", into: try self.styleArea("C3"), ofSheet: id)
    #expect(try ["C2", "C3", "C4", "C5", "C6"].map { try self.input($0, model) } ==
              ["10", "1", "300", "", "2"])
    #expect(throws: (any Error).self) {
      try model.cutCells(in: try self.styleArea("B2:C6"), ofSheet: id)
    }
  }

  @Test func fillsAndDeletesVisibleRows() async throws {
    let model = try await self.makeModel { $0.filters[0] = .only([.init(text: "South")]) }
    let id = self.sheet(model).id
    let plan = FillPlan(CellArea(columns: 2...2, rows: 2...2), .down, 3)
    try await model.fill(plan, .copies, ofSheet: id)
    #expect(try ["C3", "C4", "C5", "C6"].map { try self.input($0, model) } ==
              ["200", "300", "", "200"])
    try await model.apply(.deleteRows(at: 1, count: 5), toSheet: id)
    await model.waitUntilIdle()
    #expect(try ["A1", "A2", "A3", "A4", "A5"].map { try self.input($0, model) } ==
              ["Region", "North", "north", "East", ""])
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(try self.shown(model) == [1, 3, 6])
  }

  @Test func sortsVisibleRows() async throws {
    let model = try await self.makeModel { $0.filters[0] = .only([.init(text: "South")]) }
    let id = self.sheet(model).id
    let area = try #require(model.sortArea(in: StyleArea(columns: nil, rows: nil), ofSheet: id))
    try await model.sort(area, by: [SortColumn(column: 2)], ofSheet: id)
    await model.waitUntilIdle()
    #expect(try ["C2", "C3", "C4", "C5", "C6"].map { try self.input($0, model) } ==
              ["10", "50", "300", "", "200"])
  }

  @Test func countsVisibleRows() {
    var hidden = IndexRanges()
    hidden.insert(2...4)
    hidden.insert(7...7)
    let rows = VisibleRows(hiding: hidden)
    #expect((0..<6).map { rows.row(at: $0) } == [0, 1, 5, 6, 8, 9])
    #expect(rows.count(before: 7) == 4)
    #expect(rows.index(of: 5) == 2)
    #expect(rows.indices(of: 1...6) == 1...3)
    #expect(rows.indices(of: 2...4) == nil)
    #expect(rows.rows(at: 1...3) == 1...6)
  }
}
