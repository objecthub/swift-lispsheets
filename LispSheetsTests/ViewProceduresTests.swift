//
//  ViewProceduresTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
import LispKit
import LispKitCS
@testable import LispSheets

/// Tests of what formulas and programs can do with sheet views: `filtered`, `view-rows`, `views`,
/// `add-view!` and `remove-view!`
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct ViewProceduresTests {

  private let undoManager = UndoManager()
  private let rows = [
    ["Region", "Product", "Amount"],
    ["North", "Pen", "10"],
    ["South", "Ink", "200"],
    ["North", "Ink", "300"],
    ["East", "Pen", ""],
    ["South", "Pen", "50"]
  ]

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  /// Creates a workbook with the sheets `Data` and `Other`. `Data` has the rows and a view "Large"
  /// of the rows with an amount of at least 100, which is not active.
  private func makeModel(_ cells: [String: String] = [:],
                         other: [String: String] = [:],
                         initializer: String = "",
                         predicate: String = "a => (a ?? 0) >= 100") async throws
      -> WorkbookModel {
    var workbook = Workbook()
    workbook.settings.locale = "en_US"
    var sheet = WorkbookSheet(name: "Data")
    for (row, inputs) in self.rows.enumerated() {
      for (column, input) in inputs.enumerated() where !input.isEmpty {
        sheet.cells[CellPosition(column: column, row: row)] =
          Cell(try CellContent(input: input))
      }
    }
    for (pos, input) in cells {
      sheet.cells[try self.position(pos)] = Cell(try CellContent(input: input))
    }
    sheet.initializer.syntax = .lispkit
    sheet.initializer.source = initializer
    var view = SheetView(name: "Large")
    var invariant = RowInvariant()
    invariant.isOn = true
    invariant.predicate = predicate
    invariant.columns = [.column(2)]
    view.rowInvariant = invariant
    sheet.views = [view]
    var second = WorkbookSheet(name: "Other")
    for (pos, input) in other {
      second.cells[try self.position(pos)] = Cell(try CellContent(input: input))
    }
    workbook.sheets = [sheet, second]
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(workbook, codeTrust: CodeTrust(defaults: defaults))
    model.undoManager = self.undoManager
    await model.waitUntilIdle()
    #expect(model.loadError == nil)
    if !model.isTrusted {
      model.trust()
      await model.waitUntilIdle()
    }
    return model
  }

  private func sheet(_ model: WorkbookModel) -> WorkbookSheet {
    return model.workbook.sheets[0]
  }

  private func text(_ name: String, _ model: WorkbookModel, sheet: Int = 0) throws -> String? {
    let state = model.state(of: try self.position(name), sheet: model.workbook.sheets[sheet].id)
    return state?.error ?? state?.text
  }

  private func error(_ name: String, _ model: WorkbookModel) throws -> String {
    return model.state(of: try self.position(name), sheet: self.sheet(model).id)?.error ?? ""
  }

  private func input(_ name: String, _ model: WorkbookModel, sheet: Int = 0) throws -> String? {
    return model.workbook.sheets[sheet].cells[try self.position(name)]?.content?.input
  }

  private func set(_ input: String, at name: String, _ model: WorkbookModel) async throws {
    try model.setCell(input, at: try self.position(name), sheet: self.sheet(model).id)
    await model.waitUntilIdle()
  }

  private func edit(_ model: WorkbookModel, _ change: (inout SheetView) -> Void) async throws {
    var view = self.sheet(model).views[0]
    change(&view)
    try model.setView(view, ofSheet: self.sheet(model).id)
    await model.waitUntilIdle()
  }

  private func runCommand(_ name: String, _ model: WorkbookModel) async throws {
    let command = try #require(model.commands.first { $0.name == name })
    try await model.runCommand(command, sheet: self.sheet(model).id)
    await model.waitUntilIdle()
  }

  /// The numbers of the visible rows, as the user sees them
  private func shown(_ model: WorkbookModel) throws -> [Int] {
    let snapshot = try #require(model.snapshot(ofSheet: self.sheet(model).id))
    return snapshot.layout.hiddenRows.outside(in: 0...5).map { $0 + 1 }
  }

  // MARK: - Formulas

  @Test func readsTheRowsOfAView() async throws {
    let model = try await self.makeModel([
      "E1": "=sum(filtered(C2:C6, \"Large\"))",
      "E3": "@=(sum (filtered C* \"Large\"))",
      "E4": "=length(view-rows(\"Large\"))",
      "E5": "=sum-if(filtered(A2:A6, \"Large\"), \"South\", filtered(C2:C6, \"Large\"))",
      "E6": "=join-text(\"-\", filtered(*3:*3, \"Large\"))"
    ], other: ["A1": "=sum(filtered(Data.C2:C6, \"Large\"))",
               "A2": "=length(view-rows(\"Large\", Data))"])
    #expect(try self.text("E1", model) == "500")
    #expect(try self.text("E3", model) == "500")
    #expect(try self.text("E4", model) == "2")
    #expect(try self.text("E6", model) == "South-Ink-200-500")
    #expect(try self.text("E5", model) == "200")
    #expect(try self.text("A1", model, sheet: 1) == "500")
    #expect(try self.text("A2", model, sheet: 1) == "2")
    // The dependencies that the user sees have no trace of the view
    let state = model.state(of: try self.position("E4"), sheet: self.sheet(model).id)
    #expect(state?.error == nil && state?.dependencies == [])
  }

  @Test func followsCellsAndViews() async throws {
    let model = try await self.makeModel([
      "E1": "=sum(filtered(C*, \"Large\"))",
      "F1": "=E1 + 1"
    ])
    #expect(try self.text("F1", model) == "501")
    try await self.set("150", at: "C2", model)
    #expect(try self.text("F1", model) == "651")
    // A new row
    try await self.set("1000", at: "C7", model)
    #expect(try self.text("F1", model) == "1651")
    try await self.edit(model) { $0.filters[0] = .only([.init(text: "North")]) }
    #expect(try self.text("F1", model) == "451")
    try await self.edit(model) { $0.rowInvariant?.isOn = false }
    #expect(try self.text("F1", model) == "451")
    try await self.edit(model) { $0.rowInvariant?.isOn = true }
    // Neither the active view nor what is hidden there matters
    let view = self.sheet(model).views[0].id
    try model.showView(view, ofSheet: self.sheet(model).id)
    await model.waitUntilIdle()
    try model.setHidden(true, rows: 1...1, ofSheet: self.sheet(model).id)
    await model.waitUntilIdle()
    let sum = try self.text("F1", model)
    try model.showView(nil, ofSheet: self.sheet(model).id)
    await model.waitUntilIdle()
    #expect(try self.text("F1", model) == sum)
  }

  @Test func followsInsertedRowsAndColumns() async throws {
    let model = try await self.makeModel(["E1": "=sum(filtered(C2:C6, \"Large\"))"])
    let id = self.sheet(model).id
    try await model.apply(.insertRows(at: 2, count: 1), toSheet: id)
    try await model.apply(.insertColumns(at: 0, count: 1), toSheet: id)
    await model.waitUntilIdle()
    #expect(try self.text("F1", model) == "500")
    // The view cannot be applied without this column
    try await model.apply(.deleteColumns(at: 3, count: 1), toSheet: id)
    await model.waitUntilIdle()
    try await self.set("=length(view-rows(\"Large\"))", at: "F2", model)
    #expect(try self.error("F2", model).contains("Amount"))
    // The message has no quotes of its own
    #expect(try !self.error("F2", model).contains("\\\""))
  }

  @Test func reportsMissingViews() async throws {
    let model = try await self.makeModel(["E1": "=sum(filtered(C2:C6, \"Small\"))",
                                          "E2": "=views()", "E3": "=filtered(3, \"Large\")"])
    #expect(try self.error("E1", model).contains("Small"))
    #expect(try self.error("E3", model).contains("not a range"))
    #expect(try self.text("E2", model)?.contains("Small") == false)
    var view = SheetView(name: "Small")
    view.filters[0] = .only([.init(text: "East"), .init(text: "South")])
    try model.addView(view, toSheet: self.sheet(model).id)
    await model.waitUntilIdle()
    #expect(try self.text("E1", model) == "250")
    #expect(try self.text("E2", model)?.contains("Small") == true)
    try model.removeView(view.id, ofSheet: self.sheet(model).id)
    await model.waitUntilIdle()
    #expect(try self.error("E1", model).contains("Small"))
  }

  @Test func reportsCircularReferences() async throws {
    // C2 is in the column that the view uses
    let model = try await self.makeModel(["C2": "=sum(filtered(C3:C6, \"Large\"))",
                                          "E1": "=length(view-rows(\"Large\"))"])
    #expect(try self.error("C2", model).contains("circular reference"))
    #expect(try self.error("E1", model).contains("circular reference"))
    try await self.set("10", at: "C2", model)
    #expect(try self.text("E1", model) == "2")
    // A formula that needs itself through the row invariant
    try await self.edit(model) { $0.rowInvariant?.predicate = "a => (a ?? 0) >= E1" }
    #expect(try self.error("E1", model).contains("circular reference"))
    // The name of the cell that stands for the view is not visible
    #expect(try !self.error("E1", model).contains(String(CellPosition.maxRow + 2)))
    try await self.edit(model) { $0.rowInvariant?.predicate = "a => (a ?? 0) >= 200" }
    #expect(try self.text("E1", model) == "2")
  }

  @Test func reportsFailingInvariants() async throws {
    let model = try await self.makeModel(["E1": "=length(view-rows(\"Large\"))"],
                                         predicate: "a => a >= 100")
    // As in the interface, the row with the blank cell is not shown
    #expect(try self.text("E1", model) == "2")
    for predicate in ["unknown?", "17", "(a, b) => true", "a => a >"] {
      try await self.edit(model) { $0.rowInvariant?.predicate = predicate }
      #expect(try self.error("E1", model).contains("Large"))
    }
  }

  @Test func usesViewsInViews() async throws {
    let model = try await self.makeModel()
    var view = SheetView(name: "Above Average")
    var invariant = RowInvariant()
    invariant.isOn = true
    invariant.columns = [.column(2)]
    invariant.predicate = "((m) => a => (a ?? 0) > m)(average(filtered(C2:C6, \"Large\")))"
    view.rowInvariant = invariant
    try model.addView(view, toSheet: self.sheet(model).id)
    try model.showView(view.id, ofSheet: self.sheet(model).id)
    await model.waitUntilIdle()
    #expect(model.error(of: view.id, ofSheet: self.sheet(model).id) == nil)
    #expect(try self.shown(model) == [1, 4])
    try await self.edit(model) { $0.rowInvariant?.predicate = "a => (a ?? 0) >= 10" }
    // The average is 140 now
    #expect(try self.shown(model) == [1, 3, 4])
  }

  @Test func findsCellsThatUseViews() async throws {
    let model = try await self.makeModel([
      "A8": "Large", "E1": "=sum(filtered(C2:C6, A8))", "F1": "=E1 + 1",
      "E3": "=length(view-rows(\"Large\")) + 1", "E4": "=length(view-rows(\"Large\")) + 2",
      "G1": "=views()", "G2": "=length(view-rows(\"Second\"))"
    ], other: ["B2": "=sum(filtered(Data.C2:C6, \"Large\"))"])
    let id = self.sheet(model).id
    func users(_ name: String) -> [String] {
      return model.cells(usingView: name, ofSheet: id).map {
        "\($0.sheet == id ? "" : "Other.")\($0.area)"
      }
    }
    #expect(users("Large") == ["E1:E1", "E3:E4", "Other.B2:B2"])
    // The formula used it although it does not exist
    #expect(users("Second") == ["G2:G2"])
    // A view that uses another one
    var view = SheetView(name: "Second")
    var invariant = RowInvariant()
    invariant.isOn = true
    invariant.columns = [.column(2)]
    invariant.predicate = "((n) => a => (a ?? 0) > n)(length(view-rows(\"Large\")))"
    view.rowInvariant = invariant
    try model.addView(view, toSheet: id)
    await model.waitUntilIdle()
    #expect(try self.error("G2", model).isEmpty)
    #expect(users("Large") == ["E1:E1", "E3:E4", "Other.B2:B2"])
    // The name of the view comes from a cell
    try await self.set("Second", at: "A8", model)
    #expect(try self.text("E1", model) == "560")
    #expect(users("Large") == ["E3:E4", "Other.B2:B2"])
    #expect(users("Second") == ["E1:E1", "G2:G2"])
    try await self.set("1", at: "E3", model)
    try model.rename(.view(self.sheet(model).views[0].id, id), to: "Big")
    await model.waitUntilIdle()
    #expect(users("Large").isEmpty)
    #expect(users("Big") == ["E4:E4", "Other.B2:B2"])
  }

  @Test func joinsCellsToAreas() throws {
    func areas(_ names: String...) throws -> [String] {
      return CellArea.areas(of: try names.map { try self.position($0) }).map(\.description)
    }
    #expect(try areas() == [])
    #expect(try areas("B3", "B1", "B2", "B5") == ["B1:B3", "B5:B5"])
    #expect(try areas("A1", "B1", "D1", "A2", "B2") == ["A1:B2", "D1:D1"])
    #expect(try areas("A1", "B1", "B2", "C1") == ["A1:A1", "B1:B2", "C1:C1"])
  }

  @Test func renamesViewsInFormulas() async throws {
    let model = try await self.makeModel([
      "E1": "=sum(filtered(C2:C6, \"Large\"))",
      "E3": "=if A2 == \"Large\" then 1 else 2"
    ], other: ["A1": "=sum(filtered(Data.C2:C6, \"Large\"))"],
       initializer: "(define name \"Large\")")
    let id = self.sheet(model).id
    try model.rename(.view(self.sheet(model).views[0].id, id), to: "Big \"ones\"")
    await model.waitUntilIdle()
    #expect(try self.input("E1", model) == "=sum(filtered(C2:C6, \"Big \\\"ones\\\"\"))")
    #expect(try self.input("E3", model) == "=if A2 == \"Large\" then 1 else 2")
    #expect(try self.text("E1", model) == "500")
    #expect(try self.text("A1", model, sheet: 1) == "500")
    #expect(model.leftUses == [.code(.sheetInitializer(id))])
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(try self.input("E1", model) == "=sum(filtered(C2:C6, \"Large\"))")
    #expect(try self.text("E1", model) == "500")
  }

  @Test func findsNamesInFormulas() {
    func renamed(_ source: String, _ syntax: CSSyntax = .cs, own: Bool = true) -> String {
      return NameChange(kind: .view(sheet: "My Data"), old: "A", new: "B")
        .source(from: source, syntax: syntax, isOwnSheet: own)
    }
    #expect(renamed("filtered(A1:A3, \"A\") & \"A\"") == "filtered(A1:A3, \"B\") & \"A\"")
    #expect(renamed("filtered(`My Data`.A1:A3,\"A\")", own: false) ==
              "filtered(`My Data`.A1:A3,\"B\")")
    #expect(renamed("filtered(self.A*, \"A\")") == "filtered(self.A*, \"B\")")
    for source in ["filtered(Other.A1:A3, \"A\")", "filtered(A1:A3, \"AA\")", "\"A\""] {
      #expect(renamed(source) == source)
    }
    #expect(renamed("filtered(A1:A3, \"A\")", own: false) == "filtered(A1:A3, \"A\")")
    #expect(renamed("view-rows(\"A\")") == "view-rows(\"B\")")
    #expect(renamed("view-rows(\"A\", `My Data`)", own: false) == "view-rows(\"B\", `My Data`)")
    #expect(renamed("view-rows(\"A\", Other)") == "view-rows(\"A\", Other)")
    #expect(renamed("(sum (filtered A1:A3 \"A\"))", .lispkit) == "(sum (filtered A1:A3 \"B\"))")
    #expect(renamed("(filtered |My Data.A1:A3| \"A\")", .lispkit, own: false) ==
              "(filtered |My Data.A1:A3| \"B\")")
    #expect(renamed("(filtered Other.A1:A3 \"A\")", .lispkit) == "(filtered Other.A1:A3 \"A\")")
    #expect(renamed("(view-rows \"A\" |My Data|)", .lispkit, own: false) ==
              "(view-rows \"B\" |My Data|)")
    #expect(renamed("(view-rows \"A\" #f)", .lispkit) == "(view-rows \"B\" #f)")
  }

  // MARK: - Programs

  @Test func programsAddViews() async throws {
    let model = try await self.makeModel([
      "E1": "=sum(filtered(C2:C6, \"Ink\"))", "E2": "=join-text(\",\", views())"
    ], initializer: """
      (define limit 0)
      (add-view! "Ink" '("B" "C") (lambda (product amount)
        (and (equal? product "Ink") (> amount limit))))
      (add-command! "Limit" (lambda ()
        (add-view! "Ink" '(1 2) (lambda (product amount)
          (and (equal? product "Ink") (> amount 250))))))
      (add-command! "Fail" (lambda () (remove-view! "Ink") (error "stop")))
      (add-command! "Remove" (lambda () (remove-view! "Ink") (remove-view! "Large")))
      """)
    let id = self.sheet(model).id
    #expect(model.outcome.sheets[id]?.error == nil)
    #expect(try self.text("E1", model) == "500")
    #expect(try self.text("E2", model) == "Large,Ink")
    let view = try #require(model.programViews(ofSheet: id).first)
    #expect(view.name == "Ink")
    try model.showView(view.id, ofSheet: id)
    await model.waitUntilIdle()
    #expect(try self.shown(model) == [1, 3, 4])
    // The user cannot change it
    #expect(model.activeView(ofSheet: id) == nil)
    // The name is taken
    #expect(throws: WorkbookModel.ModelError.self) {
      try model.addView(SheetView(name: "Ink"), toSheet: id)
    }
    // It follows the cells, and stays active when the programs run again
    try await self.set("Ink", at: "B6", model)
    #expect(try self.shown(model) == [1, 3, 4, 6])
    try await model.runPrograms()
    await model.waitUntilIdle()
    #expect(try self.shown(model) == [1, 3, 4, 6])
    try await self.runCommand("Limit", model)
    #expect(try self.shown(model) == [1, 4])
    #expect(try self.text("E1", model) == "300")
    // The changes of failing programs are taken back
    try await self.runCommand("Fail", model)
    #expect(try self.shown(model) == [1, 4])
    #expect(try self.text("E1", model) == "300")
    try await self.runCommand("Remove", model)
    #expect(model.programViews(ofSheet: id).isEmpty)
    #expect(model.activeViews[id] == nil)
    #expect(try self.shown(model) == [1, 2, 3, 4, 5, 6])
    #expect(try !self.error("E1", model).isEmpty)
    // Views of the user stay
    #expect(try self.text("E2", model) == "Large")
  }

  @Test func checksViewsOfPrograms() async throws {
    for source in ["(add-view! \"Large\" '(1) (lambda (x) #t))", "(add-view! \" \" '() list)",
                   "(add-view! \"Test\" '(1 2) (lambda (x) #t))", "(add-view! \"Test\" 1 list)"] {
      let model = try await self.makeModel(initializer: source)
      #expect(model.outcome.sheets[self.sheet(model).id]?.error != nil)
      #expect(model.programViews.isEmpty)
    }
    // Formulas cannot add views
    let model = try await self.makeModel(["E1": "@=(add-view! \"Test\" '(1) list)"])
    #expect(try !self.error("E1", model).isEmpty)
  }

  @Test func commandsUseTheRowsOfViews() async throws {
    let model = try await self.makeModel(["D2": "=C2 * 2"], initializer: """
      (add-command! "Mark" (lambda ()
        (cell-set! #f "C2" 120)
        (for-each (lambda (row) (cell-set! #f (cell-id (current-sheet) 5 row) row))
                  (view-rows "Large"))
        (rows-insert! #f 1 1)
        (cell-set! #f "G1" (length (view-rows "Large")))
        (cell-set! #f "G2" (cell-ref #f 3 2))))
      """)
    try await self.runCommand("Mark", model)
    #expect(model.commandError == nil)
    #expect(try ["F2", "F3", "F4", "F5", "F6"].map { try self.input($0, model) } ==
              [nil, "1", "2", "3", nil])
    #expect(try self.input("G1", model) == "3")
    #expect(try self.input("G2", model) == "240")
  }
}
