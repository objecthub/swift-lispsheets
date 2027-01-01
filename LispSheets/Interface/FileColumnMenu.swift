//
//  FileColumnMenu.swift
//  LispSheets
//

import SwiftUI

///
/// A change of a column in the file of a table, for which the user still has to enter a name or to
/// confirm it
///
struct FileColumnAction {

  enum Kind {
    case insertBefore
    case insertAfter
    case rename
    case delete
  }

  let kind: Kind
  /// The name of the column in the table
  let column: String
  let file: String
  /// Other tables with this file
  let users: WorkbookModel.FileUsers
  var name = ""

  var title: LocalizedStringKey {
    switch self.kind {
      case .insertBefore, .insertAfter:
        return "Insert Column into File"
      case .rename:
        return "Rename Column in File"
      case .delete:
        return "Delete Column from File?"
    }
  }

  var button: LocalizedStringKey {
    switch self.kind {
      case .insertBefore, .insertAfter:
        return "Insert"
      case .rename:
        return "Rename"
      case .delete:
        return "Delete"
    }
  }

  /// What happens to the file and to other tables
  var message: String {
    var parts: [String] = []
    switch self.kind {
      case .insertBefore:
        parts.append(String(localized: """
          “\(self.file)” gets an empty column before “\(self.column)”.
          """))
      case .insertAfter:
        parts.append(String(localized: """
          “\(self.file)” gets an empty column after “\(self.column)”.
          """))
      case .rename:
        parts.append(String(localized: """
          The first row of “\(self.file)” gets the new name. Other tables keep their own names for \
          the column.
          """))
      case .delete:
        parts.append(String(localized: """
          The column “\(self.column)” and all of its values are deleted from “\(self.file)”.
          """))
        if !self.users.users.isEmpty {
          parts.append(String(localized: """
            These tables also use the column, which they will miss: \
            \(self.users.users.formatted(.list(type: .and))).
            """))
        }
    }
    if !self.users.strangers.isEmpty {
      parts.append(String(localized: """
        These tables read the file with another delimiter and are not adapted: \
        \(self.users.strangers.formatted(.list(type: .and))).
        """))
    }
    return parts.joined(separator: "\n\n")
  }

  func perform(in model: WorkbookModel, table: TableID, sheet: SheetID) throws {
    switch self.kind {
      case .insertBefore, .insertAfter:
        try model.insertFileColumn(self.name, after: self.kind == .insertAfter, self.column,
                                   ofTable: table, sheet: sheet)
      case .rename:
        try model.renameFileColumn(self.column, to: self.name, ofTable: table, sheet: sheet)
      case .delete:
        try model.deleteFileColumn(self.column, ofTable: table, sheet: sheet)
    }
  }
}

///
/// The part of the menu of a column that changes the file, in contrast to the table
///
struct FileColumnMenu: View {
  let state: TableGridState
  let table: TableDefinition
  let column: TableColumn
  let choose: (FileColumnAction) -> Void

  var body: some View {
    if case .csv(let asset, _, let hasNames) = self.table.source {
      Menu("Column in File") {
        self.button("Insert Before…", .insertBefore, asset)
        self.button("Insert After…", .insertAfter, asset)
        if hasNames {
          self.button("Rename in File…", .rename, asset)
        }
        Divider()
        self.button("Delete from File…", .delete, asset)
      }
      .disabled(self.state.editor.obstacle != nil)
    }
  }

  private func button(_ title: LocalizedStringKey,
                      _ kind: FileColumnAction.Kind,
                      _ asset: String) -> some View {
    Button(title, role: kind == .delete ? .destructive : nil) {
      do {
        let users = try self.state.model.fileUsers(ofColumn: self.column.name, table: self.table.id,
                                                   sheet: self.state.sheetID)
        let file = self.state.model.workbook.assets[asset]?.name ?? asset
        self.choose(FileColumnAction(
          kind: kind, column: self.column.name, file: file, users: users,
          name: kind == .rename ? self.column.sourceName ?? self.column.name : ""))
        self.state.message = nil
      } catch {
        self.state.message = error.localizedDescription
      }
    }
  }
}
