//
//  ProgramHooks.swift
//  LispSheets
//

import Foundation
import LispKit
import LispKitCS

///
/// A procedure that may write and that the app calls after the user has edited cells, defined with
/// `add-change-handler!`
///
nonisolated struct ChangeHandler {

  /// The cells whose edits call a handler
  nonisolated struct Area: Hashable, Sendable {
    let sheet: SheetID
    /// Nil for whole rows
    let columns: ClosedRange<Int>?
    /// Nil for whole columns
    let rows: ClosedRange<Int>?

    func contains(_ pos: CellPosition) -> Bool {
      return (self.columns?.contains(pos.column) ?? true) && (self.rows?.contains(pos.row) ?? true)
    }
  }

  /// Unique in the workbook until the programs run again
  let id: Int
  let area: Area
  /// The range as the program has given it
  let range: Expr
  let procedure: Procedure
}

///
/// A view of a sheet that a program has defined with `add-view!`. The app shows its rows like those
/// of other views.
///
nonisolated struct ProgramView: Hashable, Sendable {
  let sheet: SheetID
  let name: String

  /// The definition, whose row invariant stands for the procedure (see
  /// `ProgramHooks.procedure(ofView:)`). It is different for each procedure that was added.
  let definition: SheetView

  var id: ViewID {
    return self.definition.id
  }

  init(sheet: SheetID, name: String, columns: [Int], version: Int) {
    self.sheet = sheet
    self.name = name
    // The view stays the same when the programs run again
    var definition = SheetView(id: ViewID(uncheckedName: "\(sheet.name)/\(name)"), name: name)
    var invariant = RowInvariant()
    invariant.isOn = true
    invariant.columns = columns.map { .column($0) }
    invariant.predicate = "procedure \(version)"
    invariant.syntax = .lispkit
    definition.rowInvariant = invariant
    self.definition = definition
  }
}

///
/// The commands, change handlers and views that programs have added. They are not part of the
/// document.
///
/// The object has to be reachable for LispKit's garbage collector, which would otherwise clear
/// what the procedures refer to.
///
nonisolated final class ProgramHooks: NativeObject {

  private static let type = Type.objectType(Symbol(uninterned: "program-hooks"))

  private nonisolated struct State {
    /// In the order of the menu
    var commands: [(command: WorkbookCommand, procedure: Procedure)] = []
    /// In the order in which they are called
    var handlers: [ChangeHandler] = []
    /// In the order of the menu
    var views: [(view: ProgramView, procedure: Procedure)] = []
  }

  private var state = State()

  /// The state before the last program that may write
  private var saved = State()

  /// Never decreases, so that no identity is used twice, not even after `restore`
  private var lastID = 0

  override var type: Type {
    return ProgramHooks.type
  }

  override func mark(in gc: GarbageCollector) {
    for state in [self.state, self.saved] {
      for (_, procedure) in state.commands {
        gc.markLater(.procedure(procedure))
      }
      for handler in state.handlers {
        gc.markLater(handler.range)
        gc.markLater(.procedure(handler.procedure))
      }
      for (_, procedure) in state.views {
        gc.markLater(.procedure(procedure))
      }
    }
  }

  // MARK: - Failing programs

  /// Has to be called before a program that may write runs.
  func save() {
    self.saved = self.state
  }

  /// Takes back what the last program that may write has added and removed.
  func restore() {
    self.state = self.saved
  }

  func removeAll(ofSheet id: SheetID) {
    self.state.commands.removeAll { $0.command.sheet == id }
    self.state.handlers.removeAll { $0.area.sheet == id }
    self.state.views.removeAll { $0.view.sheet == id }
  }

  // MARK: - Commands

  var commands: [WorkbookCommand] {
    return self.state.commands.map(\.command)
  }

  func procedure(of command: WorkbookCommand) -> Procedure? {
    return self.state.commands.first { $0.command == command }?.procedure
  }

  /// Adds a command, or replaces the one with the same name on the same level.
  func add(_ command: WorkbookCommand, _ procedure: Procedure) {
    if let index = self.state.commands.firstIndex(where: { $0.command == command }) {
      self.state.commands[index].procedure = procedure
    } else {
      self.state.commands.append((command, procedure))
    }
  }

  /// Returns false if there is no such command.
  func remove(_ command: WorkbookCommand) -> Bool {
    guard let index = self.state.commands.firstIndex(where: { $0.command == command }) else {
      return false
    }
    self.state.commands.remove(at: index)
    return true
  }

  // MARK: - Change handlers

  var handlers: [ChangeHandler] {
    return self.state.handlers
  }

  /// Adds a handler and returns its identity.
  func addHandler(for area: ChangeHandler.Area, range: Expr, _ procedure: Procedure) -> Int {
    self.lastID += 1
    self.state.handlers.append(ChangeHandler(id: self.lastID, area: area, range: range,
                                             procedure: procedure))
    return self.lastID
  }

  /// Returns false if the sheet has no such handler.
  func removeHandler(_ id: Int, ofSheet sheet: SheetID) -> Bool {
    guard let index = self.state.handlers.firstIndex(where: {
      $0.id == id && $0.area.sheet == sheet
    }) else {
      return false
    }
    self.state.handlers.remove(at: index)
    return true
  }

  // MARK: - Views

  var views: [ProgramView] {
    return self.state.views.map(\.view)
  }

  func procedure(ofView id: ViewID) -> Procedure? {
    return self.state.views.first { $0.view.id == id }?.procedure
  }

  /// Adds a view, or replaces the one with the same name. `columns` are the arguments of the
  /// procedure, which is true for the rows that the view shows.
  func addView(_ name: String, ofSheet sheet: SheetID, columns: [Int], _ procedure: Procedure) {
    self.lastID += 1
    let view = ProgramView(sheet: sheet, name: name, columns: columns, version: self.lastID)
    if let index = self.state.views.firstIndex(where: { $0.view.id == view.id }) {
      self.state.views[index] = (view, procedure)
    } else {
      self.state.views.append((view, procedure))
    }
  }

  /// Returns false if no program has added such a view.
  func removeView(_ name: String, ofSheet sheet: SheetID) -> Bool {
    guard let index = self.state.views.firstIndex(where: {
      $0.view.sheet == sheet && $0.view.name == name
    }) else {
      return false
    }
    self.state.views.remove(at: index)
    return true
  }
}
