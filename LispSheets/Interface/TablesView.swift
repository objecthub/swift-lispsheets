//
//  TablesView.swift
//  LispSheets
//

import LispKitCS
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
///
/// Shows the tables of a sheet and lets the user import, define and delete them
///
struct TablesView: View {
  let model: WorkbookModel
  let sheet: SheetSnapshot
  let selection: GridSelection
  let isEditable: Bool
  /// The table that is shown; nil for the first one
  @Binding var tableID: TableID?
  let edits: TableEdits
  @FocusState.Binding var focus: WorkbookView.Field?
  /// Gives the rows of the table the focus
  let requestFocus: () -> Void
  let close: () -> Void

  @Environment(\.horizontalSizeClass) private var sizeClass
  @State private var importsFile = false
  /// The new table whose definition the user is editing
  @State private var newTable: EditedTable? = nil
  @State private var editsTable = false
  @State private var error: String? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      // On an iPhone, the tables cover the workbook and its toolbar
      if self.sizeClass == .compact {
        HStack {
          Text("Tables")
            .font(.headline)
          Spacer()
          Button("Done", action: self.close)
        }
        .padding(.horizontal)
      }
      HStack {
        if let table = self.table {
          Picker("Table", selection: Binding { table.id } set: { self.tableID = $0 }) {
            ForEach(self.sheet.tables) { table in
              Text(verbatim: table.name).tag(table.id)
            }
          }
          .labelsHidden()
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
          Button("Edit") {
            self.editsTable = true
          }
          .disabled(!self.isEditable)
        } else {
          Spacer()
        }
        self.menu
      }
      .padding(.horizontal)
      if let table = self.table {
        TableContentView(model: self.model, table: table, sheet: self.sheet.id,
                         sheetName: self.sheet.name, isEditable: self.isEditable,
                         focus: self.$focus, requestFocus: self.requestFocus)
          .id(table.id)
      } else {
        ContentUnavailableView {
          Label("No Tables", systemImage: "tablecells.fill")
        } description: {
          Text("A table holds records from a file, from cells of the sheet, or from a program.")
        } actions: {
          Button("Import File…") {
            self.importsFile = true
          }
          .disabled(!self.isEditable)
        }
      }
    }
    // The rows use the full width
    .padding(.top)
    .fileImporter(isPresented: self.$importsFile, allowedContentTypes: [.data]) { result in
      self.importFile(result)
    }
    .sheet(item: self.$newTable) { edited in
      if edited.table.source.isRegion {
        NewTableView(model: self.model, edited: edited) { table in
          self.tableID = table.id
        }
      } else {
        TableEditor(model: self.model, sheet: self.sheet, table: edited.table) { table in
          self.tableID = table.id
        }
      }
    }
    .sheet(isPresented: self.$editsTable) {
      if let table = self.table {
        NavigationStack {
          TableInspector(model: self.model, table: table, sheet: self.sheet.id,
                         sheetName: self.sheet.name, isEditable: self.isEditable,
                         edits: self.edits)
          .id(table.id)
          .navigationTitle("Edit Table")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .confirmationAction) {
              Button("Done") {
                self.editsTable = false
              }
            }
          }
        }
      }
    }
    .alert("The tables could not be changed.",
           isPresented: Binding(get: { self.error != nil }, set: { _ in self.error = nil })) {
      Button("OK") {}
    } message: {
      Text(self.error ?? "")
    }
  }

  /// The selected table
  private var table: TableDefinition? {
    return self.sheet.tables.first { $0.id == self.tableID } ?? self.sheet.tables.first
  }

  // MARK: - Commands

  private var menu: some View {
    Menu("Add or Delete", systemImage: "ellipsis.circle") {
      Group {
        Button("Import File…") {
          self.importsFile = true
        }
        AssetTableMenu(title: "New Table from Asset", assets: self.model.workbook.assets) { name in
          self.perform {
            self.tableID = try self.model.addTable(fromAsset: name, toSheet: self.sheet.id)
          }
        }
        Button("New Table from Cells…") {
          self.perform {
            self.newTable = EditedTable(
              table: try self.model.newTable(from: self.selection, sheet: self.sheet.id),
              sheet: self.sheet.id)
          }
        }
        Button("New Table from Program…") {
          self.newTable = EditedTable(table: self.model.newProgramTable(inSheet: self.sheet.id),
                                      sheet: self.sheet.id)
        }
      }
      .disabled(!self.isEditable)
      Divider()
      Button("Refresh Tables") {
        self.perform {
          try await self.model.refreshTables()
        }
      }
      Toggle("Refresh Automatically", isOn: Binding {
        self.model.workbook.settings.tableRefresh == .automatic
      } set: { isAutomatic in
        self.model.setTableRefresh(isAutomatic ? .automatic : .manual)
      })
      .disabled(!self.isEditable)
      if let table = self.table {
        Divider()
        Group {
          Button(table.source.isRegion ? "Remove Table" : "Delete Table", role: .destructive) {
            self.delete(table)
          }
          if self.model.isOnlyUser(table) {
            Button("Delete Table and File", role: .destructive) {
              self.delete(table, includingAsset: true)
            }
          }
        }
        .disabled(!self.isEditable)
      }
    }
    .labelStyle(.iconOnly)
    .fixedSize()
  }

  private func delete(_ table: TableDefinition, includingAsset: Bool = false) {
    let tables = self.model.modifiedTables(ofTable: table.id, includingAsset: includingAsset)
    self.model.tableDialogs.perform("Delete the table?", tables) {
      try self.model.removeTable(table.id, ofSheet: self.sheet.id, includingAsset: includingAsset)
    }
  }

  private func importFile(_ result: Result<URL, Error>) {
    self.perform {
      self.tableID = try await self.model.importTable(from: try result.get(),
                                                      toSheet: self.sheet.id)
    }
  }

  private func perform(_ action: @escaping () async throws -> Void) {
    Task {
      do {
        try await action()
      } catch {
        self.error = error.localizedDescription
      }
    }
  }
}
#endif

extension WorkbookModel {

  /// Returns the definition of a new table that a program computes.
  func newProgramTable(inSheet id: SheetID) -> TableDefinition {
    return TableDefinition(name: self.newTableName("Table", sheet: id),
                           source: .program("", syntax: .cs))
  }

  /// Adds the file at `url` to the assets, and a table that is read from it.
  func importTable(from url: URL, toSheet id: SheetID) async throws -> TableID {
    let data = try await Task.detached {
      let isAccessing = url.startAccessingSecurityScopedResource()
      defer {
        if isAccessing {
          url.stopAccessingSecurityScopedResource()
        }
      }
      return try Data(contentsOf: url)
    }.value
    return try self.importTable(from: data, fileName: url.lastPathComponent, toSheet: id)
  }
}

extension ColumnType {

  var isNumber: Bool {
    return self == .integer || self == .double
  }

  /// The types that the user can choose
  static let choices: [ColumnType] = [.integer, .double, .boolean, .string, .date, .data, .array,
                                      .object]

  var title: LocalizedStringKey {
    switch self {
      case .automatic:
        return "Automatic"
      case .integer:
        return "Integer"
      case .double:
        return "Number"
      case .boolean:
        return "Boolean"
      case .string:
        return "Text"
      case .date:
        return "Date"
      case .data:
        return "Data"
      case .array:
        return "List"
      case .object:
        return "Object"
      case .other:
        return "Unknown"
    }
  }
}
