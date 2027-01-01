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
      if let table = self.table {
        TableContentView(model: self.model, table: table, sheetName: self.sheet.name)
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
    .padding()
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
                         edits: self.edits) {
            self.editsTable = false
            self.delete(table)
          }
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
    self.perform {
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

///
/// The rows of a table. Rows that are not valid are marked.
///
struct TableContentView: View {
  let model: WorkbookModel
  let table: TableDefinition
  let sheetName: String

  @State private var showsInvalidOnly = false

  private static let columnWidth: CGFloat = 120
  private static let numberWidth: CGFloat = 64

  var body: some View {
    let state = self.model.tableState(self.table.id)
    VStack(alignment: .leading, spacing: 8) {
      if let error = state.error {
        self.message(error)
      } else if let error = state.invariantError {
        self.message(String(localized: "The row invariant has failed: \(error)"))
      }
      if let error = state.tableInvariantError {
        self.message(String(localized: "The table invariant has failed: \(error)"))
      } else if state.isViolatedAsWhole {
        Label("The table violates its table invariant",
              systemImage: "exclamationmark.triangle.fill")
          .font(.callout)
          .foregroundStyle(.orange)
      }
      if state.isUnchecked {
        self.note("Invariants are checked when you trust the workbook.")
      }
      TableCheckStatus(model: self.model, table: self.table)
        .font(.callout)
      if state.isOutdated {
        HStack {
          self.note("The source has changed.")
          Button("Refresh") {
            Task {
              try? await self.model.refreshTables(self.table.id)
            }
          }
        }
      }
      if state.isPending {
        self.pendingNote
      }
      if let content = state.content {
        self.rows(content)
      } else {
        Spacer()
      }
      Text(verbatim: self.table.reference(inSheet: self.sheetName))
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
    }
  }

  @ViewBuilder
  private var pendingNote: some View {
    if !self.model.isTrusted {
      self.note("The table is loaded when you trust the workbook.")
    } else if self.model.activity == .idle {
      self.note("The table is not loaded.")
    } else {
      ProgressView()
        .controlSize(.small)
    }
  }

  private func message(_ text: String) -> some View {
    Text(verbatim: text)
      .font(.callout)
      .foregroundStyle(.red)
      .textSelection(.enabled)
  }

  private func note(_ text: LocalizedStringKey) -> some View {
    Label(text, systemImage: "info.circle")
      .font(.caption)
      .foregroundStyle(.secondary)
  }

  @ViewBuilder
  private func rows(_ content: TableContent) -> some View {
    let invalid = content.invalidRows
    HStack {
      Text("\(content.rowCount) rows, \(invalid.count) not valid")
        .font(.caption)
        .foregroundStyle(.secondary)
      Spacer()
      if !invalid.isEmpty {
        Toggle("Not Valid Only", isOn: self.$showsInvalidOnly)
          .font(.caption)
          .fixedSize()
      }
    }
    let rows = self.showsInvalidOnly && !invalid.isEmpty ? invalid : Array(0..<content.rowCount)
    ScrollView(.horizontal) {
      VStack(alignment: .leading, spacing: 0) {
        self.header(content)
        Divider()
        ScrollView(.vertical) {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(rows, id: \.self) { row in
              self.row(row, content)
              Divider()
            }
          }
        }
      }
      .frame(width: TableContentView.numberWidth +
               CGFloat(content.columns.count) * TableContentView.columnWidth)
    }
    .border(.separator)
  }

  private func header(_ content: TableContent) -> some View {
    HStack(spacing: 0) {
      Color.clear
        .frame(width: TableContentView.numberWidth, height: 1)
      ForEach(content.columns, id: \.name) { column in
        VStack(alignment: column.type.isNumber ? .trailing : .leading) {
          Text(verbatim: column.name)
            .fontWeight(.semibold)
          Text(column.type.title)
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .padding(4)
        .frame(width: TableContentView.columnWidth, alignment: column.type.isNumber ? .trailing
                                                                                    : .leading)
      }
    }
    .font(.callout)
    .background(.bar)
  }

  /// Rows are numbered from 0, as in formulas.
  private func row(_ row: Int, _ content: TableContent) -> some View {
    HStack(spacing: 0) {
      HStack(spacing: 2) {
        if !content.valid[row] {
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .accessibilityLabel("Not valid")
        }
        Text(verbatim: "\(row)")
          .foregroundStyle(.secondary)
      }
      .font(.caption)
      .padding(4)
      .frame(width: TableContentView.numberWidth, alignment: .trailing)
      ForEach(content.columns.indices, id: \.self) { column in
        let value = content.values[column][row]
        Text(verbatim: String(value.text.prefix(CellState.maxLength)))
          .lineLimit(1)
          .padding(4)
          .frame(width: TableContentView.columnWidth, alignment: value.isNumber ? .trailing
                                                                               : .leading)
      }
    }
    .font(.callout)
    .background(content.valid[row] ? .clear : Color.orange.opacity(0.12))
  }
}

private extension TableValue {
  var isNumber: Bool {
    return self.type?.isNumber ?? false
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
