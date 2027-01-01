//
//  WorkbookCommands.swift
//  LispSheets
//

#if os(macOS)
import SwiftUI

///
/// What the menu bar can do with the workbook of the active window. Without an action, its item is
/// disabled.
///
struct WorkbookMenu {
  var perform: ((WorkbookAction) -> Void)? = nil
  /// Is the user typing a formula? Then, only sheets can be added.
  var isTypingFormula = false
  /// Is a sheet visible that can get an image or a button?
  var canInsertIntoCells = false
  var assets = AssetCatalog()
  var goBack: (() -> Void)? = nil
  var goForward: (() -> Void)? = nil
  var run: (() -> Void)? = nil
  var stop: (() -> Void)? = nil
  var commands: [WorkbookCommand] = []
  var runCommand: ((WorkbookCommand) -> Void)? = nil
  var showsConsole = false
  var toggleConsole: (() -> Void)? = nil
  var showsInspector = false
  var toggleInspector: (() -> Void)? = nil
}

///
/// The menu Insert
///
struct InsertCommands: Commands {
  @FocusedValue(\.workbookMenu) private var menu

  var body: some Commands {
    CommandMenu("Insert") {
      WorkbookInsertButtons(isTypingFormula: self.menu?.isTypingFormula ?? false,
                            canInsertIntoCells: self.menu?.canInsertIntoCells ?? false,
                            assets: self.menu?.assets ?? AssetCatalog()) { action in
        self.menu?.perform?(action)
      }
      .disabled(self.menu?.perform == nil)
    }
  }
}

///
/// The items of the menu Insert, which is in the menu bar and in the toolbar
///
struct WorkbookInsertButtons: View {
  /// Is the user typing a formula? It stays open while a sheet is added.
  let isTypingFormula: Bool
  let canInsertIntoCells: Bool
  let assets: AssetCatalog
  let perform: (WorkbookAction) -> Void

  var body: some View {
    Button("Sheet…") {
      self.perform(.addSheet)
    }
    Divider()
    Group {
      self.otherItems
    }
    .disabled(self.isTypingFormula)
  }

  @ViewBuilder
  private var otherItems: some View {
    Button("Table from File…") {
      self.perform(.importTable())
    }
    AssetTableMenu(title: "Table from Asset", assets: self.assets) {
      self.perform(.addTableFromAsset($0))
    }
    Button("Table from Cells…") {
      self.perform(.addTableFromCells())
    }
    Button("Table from Program…") {
      self.perform(.addTableFromProgram())
    }
    Divider()
    Button("Program…") {
      self.perform(.addProgram)
    }
    Button("Library") {
      self.perform(.addLibrary)
    }
    Divider()
    Button("Add Rows…") {
      self.perform(.addRows)
    }
    .disabled(!self.canInsertIntoCells)
    Button("Add Columns…") {
      self.perform(.addColumns)
    }
    .disabled(!self.canInsertIntoCells)
    Divider()
    Button("Image…") {
      self.perform(.insertImage)
    }
    .disabled(!self.canInsertIntoCells)
    Button("Button…") {
      self.perform(.insertButton)
    }
    .disabled(!self.canInsertIntoCells)
    Button("Checkboxes") {
      self.perform(.insertCheckboxes)
    }
    .disabled(!self.canInsertIntoCells)
  }
}

///
/// The items of the menu View, and the menu Programs
///
struct WorkbookCommands: Commands {
  @FocusedValue(\.workbookMenu) private var menu

  var body: some Commands {
    SidebarCommands()
    CommandGroup(after: .sidebar) {
      Button(self.menu?.showsInspector ?? false ? "Hide Inspector" : "Show Inspector") {
        self.menu?.toggleInspector?()
      }
      .keyboardShortcut("i", modifiers: [.command, .control])
      .disabled(self.menu?.toggleInspector == nil)
      Button(self.menu?.showsConsole ?? false ? "Hide Console" : "Show Console") {
        self.menu?.toggleConsole?()
      }
      .keyboardShortcut("y", modifiers: [.command, .shift])
      .disabled(self.menu?.toggleConsole == nil)
      Divider()
      Button("Back") {
        self.menu?.goBack?()
      }
      .keyboardShortcut("[")
      .disabled(self.menu?.goBack == nil)
      Button("Forward") {
        self.menu?.goForward?()
      }
      .keyboardShortcut("]")
      .disabled(self.menu?.goForward == nil)
      Divider()
    }
    CommandMenu("Programs") {
      Button("Run Programs") {
        self.menu?.run?()
      }
      .keyboardShortcut("r")
      .disabled(self.menu?.run == nil)
      Button("Stop") {
        self.menu?.stop?()
      }
      .keyboardShortcut(".")
      .disabled(self.menu?.stop == nil)
      if let menu = self.menu, !menu.commands.isEmpty {
        Divider()
        ForEach(menu.commands, id: \.self) { command in
          Button {
            menu.runCommand?(command)
          } label: {
            Text(verbatim: command.name)
          }
          .disabled(menu.runCommand == nil)
        }
      }
    }
  }
}

extension FocusedValues {
  private struct WorkbookMenuKey: FocusedValueKey {
    typealias Value = WorkbookMenu
  }

  /// The workbook of the active window
  var workbookMenu: WorkbookMenu? {
    get { self[WorkbookMenuKey.self] }
    set { self[WorkbookMenuKey.self] = newValue }
  }
}
#endif
