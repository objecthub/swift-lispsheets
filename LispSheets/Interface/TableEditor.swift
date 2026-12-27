//
//  TableEditor.swift
//  LispSheets
//

import LispKitCS
import SwiftUI

///
/// The definition of a table while the user edits it
///
@Observable
final class TableDraft {

  /// A column with an identity, so that the user can change its name
  struct Column: Identifiable {
    let id = UUID()
    var column: TableColumn
  }

  /// A value for a parameter of a query, as the user types it into a cell
  struct Parameter: Identifiable {
    let id = UUID()
    var input: String
    /// The value if it was not typed
    var value: CellValue? = nil
  }

  /// Its columns, its parameters and its range are in the other properties.
  var table: TableDefinition
  var columns: [Column] = []
  var parameters: [Parameter] = []
  var region = ""
  var error: String? = nil

  /// The definition in the document, as far as the draft knows it
  @ObservationIgnored private var saved: TableDefinition

  init(_ table: TableDefinition) {
    self.table = table
    self.saved = table
    self.set(table)
  }

  private func set(_ table: TableDefinition) {
    self.table = table
    self.saved = table
    self.columns = table.columns.map { Column(column: $0) }
    self.parameters = []
    if case .sqliteQuery(_, _, let values) = table.source {
      self.parameters = values.map { Parameter(input: $0.input ?? $0.text, value: $0) }
    }
    self.region = ""
    if case .region(let area) = table.source {
      self.region = area.description
    }
    self.error = nil
  }

  /// The definition that the user has entered. An invariant without a predicate is left out.
  func definition() throws -> TableDefinition {
    var table = self.table
    table.columns = self.columns.map(\.column)
    guard !table.columns.contains(where: { $0.name.allSatisfy(\.isWhitespace) }) else {
      throw TableError(String(localized: "Each column needs a name."))
    }
    if table.invariant?.predicate.allSatisfy(\.isWhitespace) ?? false {
      table.invariant = nil
    }
    switch table.source {
      case .region:
        guard let area = CellArea(self.region.uppercased().filter { !$0.isWhitespace }) else {
          throw TableError("“\(self.region)” is not a range of cells such as A1:D20.")
        }
        table.source = .region(area)
      case .sqliteQuery(let asset, let query, _):
        table.source = .sqliteQuery(asset: asset, query: query,
                                    parameters: try self.parameters.map { parameter in
          if let value = parameter.value {
            return value
          }
          guard case .value(let value, _) = try CellContent(input: parameter.input) else {
            throw TableError("The parameters of a query have to be values.")
          }
          return value
        })
      default:
        break
    }
    return table
  }

  /// Puts the definition into the document if it has changed. If it is not valid, the draft keeps
  /// it with an error, and the document stays as it is.
  func commit(to model: WorkbookModel, sheet: SheetID) {
    do {
      let table = try self.definition()
      if table != self.saved {
        try model.setTable(table, ofSheet: sheet)
        self.saved = table
        if case .region(let area) = table.source {
          self.region = area.description
        }
      }
      self.error = nil
    } catch {
      self.error = error.localizedDescription
    }
  }

  /// Takes over a definition that was changed elsewhere, e.g. by Undo.
  func update(_ table: TableDefinition) {
    if table != self.saved {
      self.set(table)
    }
  }
}

///
/// Edits the definition of a table. The document changes when the user confirms.
///
struct TableEditor: View {
  let model: WorkbookModel
  let sheet: SheetSnapshot
  /// Called when the document has the definition
  let completion: (TableDefinition) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var draft: TableDraft
  @FocusState private var field: TableFields.Field?

  init(model: WorkbookModel,
       sheet: SheetSnapshot,
       table: TableDefinition,
       completion: @escaping (TableDefinition) -> Void) {
    self.model = model
    self.sheet = sheet
    self.completion = completion
    self._draft = State(initialValue: TableDraft(table))
  }

  var body: some View {
    NavigationStack {
      Form {
        TableFields(model: self.model, sheetName: self.sheet.name, draft: self.draft,
                    field: self.$field)
      }
      .formStyle(.grouped)
      .navigationTitle(self.isNew ? "New Table" : "Edit Table")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            self.dismiss()
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(self.isNew ? "Add" : "Save") {
            self.save()
          }
        }
      }
    }
    #if os(macOS)
    .frame(minWidth: 480, minHeight: 520)
    #endif
  }

  private var isNew: Bool {
    return !self.sheet.tables.contains { $0.id == self.draft.table.id }
  }

  private func save() {
    do {
      let table = try self.draft.definition()
      if self.isNew {
        try self.model.addTable(table, toSheet: self.sheet.id)
      } else {
        try self.model.setTable(table, ofSheet: self.sheet.id)
      }
      self.completion(table)
      self.dismiss()
    } catch {
      self.draft.error = error.localizedDescription
    }
  }
}

///
/// The sections of a form with the definition of a table
///
struct TableFields: View {

  /// A text field or a text editor
  enum Field: Hashable {
    case name
    case region
    case query
    case program
    case predicate
    case column(UUID)
    case parameter(UUID)
  }

  let model: WorkbookModel
  let sheetName: String
  @Bindable var draft: TableDraft
  @FocusState.Binding var field: Field?

  /// Called when the user has changed something without typing
  var changed: () -> Void = {}

  @State private var databaseTables: [String] = []

  var body: some View {
    Section {
      TextField("Name", text: self.$draft.table.name)
        .autocorrectionDisabled()
        .focused(self.$field, equals: .name)
      if let error = self.draft.error {
        Text(verbatim: error)
          .foregroundStyle(.red)
          .textSelection(.enabled)
      }
    } footer: {
      Text(verbatim: "=" + self.draft.table.reference(inSheet: self.sheetName))
        .font(.caption.monospaced())
        .textSelection(.enabled)
    }
    self.source
    self.columnList
    self.invariant
  }

  // MARK: - Source

  @ViewBuilder
  private var source: some View {
    Section("Source") {
      if let asset = self.draft.table.source.asset {
        LabeledContent("File") {
          Text(verbatim: asset)
        }
      }
      switch self.draft.table.source {
        case .csv(let asset, let delimiter, let hasHeader):
          Picker("Delimiter", selection: Binding { delimiter } set: {
            self.draft.table.source = .csv(asset: asset, delimiter: $0, hasHeader: hasHeader)
            self.changed()
          }) {
            Text("Comma").tag(",")
            Text("Semicolon").tag(";")
            Text("Tab").tag("\t")
            if ![",", ";", "\t"].contains(delimiter) {
              Text(verbatim: delimiter).tag(delimiter)
            }
          }
          Toggle("First Row Contains Names", isOn: Binding { hasHeader } set: {
            self.draft.table.source = .csv(asset: asset, delimiter: delimiter, hasHeader: $0)
            self.changed()
          })
        case .sqliteTable(let asset, let name):
          self.databaseKind(asset)
          Picker("Database Table", selection: Binding { name } set: {
            self.draft.table.source = .sqliteTable(asset: asset, table: $0)
            self.changed()
          }) {
            ForEach(self.databaseTables, id: \.self) { name in
              Text(verbatim: name).tag(name)
            }
            if !self.databaseTables.contains(name) {
              Text(verbatim: name).tag(name)
            }
          }
          .task {
            self.databaseTables = (try? self.model.databaseTables(ofAsset: asset)) ?? []
          }
        case .sqliteQuery(let asset, _, _):
          self.databaseKind(asset)
          self.code("Query", .query, Binding { self.query } set: {
            self.draft.table.source = .sqliteQuery(asset: asset, query: $0)
          })
          self.parameterList
        case .region:
          TextField("Cells", text: self.$draft.region, prompt: Text(verbatim: "A1:D20"))
            .autocorrectionDisabled()
            .focused(self.$field, equals: .region)
          Text("The first row contains the names of the columns.")
            .font(.caption)
            .foregroundStyle(.secondary)
        case .program(_, let syntax):
          self.syntaxPicker(Binding { syntax } set: {
            self.draft.table.source = .program(self.program, syntax: $0)
            self.changed()
          })
          self.code("Program", .program, Binding { self.program } set: {
            self.draft.table.source = .program($0, syntax: syntax)
          })
          Text("The value of the last expression has to be a table.")
            .font(.caption)
            .foregroundStyle(.secondary)
        case .json, .yaml:
          EmptyView()
        case .other:
          Text("This source needs a newer version of LispSheets.")
      }
    }
  }

  // The text editors have to read the current text. If they get the text of the last time the
  // view was updated, characters are lost and the cursor moves when the user types quickly.

  private var query: String {
    if case .sqliteQuery(_, let query, _) = self.draft.table.source {
      return query
    }
    return ""
  }

  private var program: String {
    if case .program(let source, _) = self.draft.table.source {
      return source
    }
    return ""
  }

  private var predicate: String {
    return self.draft.table.invariant?.predicate ?? ""
  }

  /// Lets the user choose between a table of a database and a query.
  private func databaseKind(_ asset: String) -> some View {
    Picker("Rows", selection: Binding {
      if case .sqliteQuery = self.draft.table.source {
        return true
      }
      return false
    } set: { isQuery in
      self.draft.table.source = isQuery ? .sqliteQuery(asset: asset, query: "SELECT ")
                                  : .sqliteTable(asset: asset, table: "")
    }) {
      Text("Database Table").tag(false)
      Text("Query").tag(true)
    }
    .pickerStyle(.segmented)
  }

  @ViewBuilder
  private var parameterList: some View {
    ForEach(self.$draft.parameters) { $parameter in
      HStack {
        TextField("Parameter", text: Binding { parameter.input } set: { input in
          if input != parameter.input {
            parameter.input = input
            parameter.value = nil
          }
        })
        .autocorrectionDisabled()
        .focused(self.$field, equals: .parameter(parameter.id))
        self.deleteButton {
          self.draft.parameters.removeAll { $0.id == parameter.id }
          self.changed()
        }
      }
    }
    Button("Add Parameter") {
      self.draft.parameters.append(TableDraft.Parameter(input: ""))
    }
  }

  // MARK: - Columns

  private var columnList: some View {
    Section {
      ForEach(self.$draft.columns) { $column in
        HStack {
          TextField("Name", text: $column.column.name)
            .labelsHidden()
            .autocorrectionDisabled()
            .focused(self.$field, equals: .column(column.id))
          Picker("Type", selection: Binding { column.column.type } set: {
            column.column.type = $0
            self.changed()
          }) {
            ForEach(ColumnType.choices, id: \.self) { type in
              Text(type.title).tag(type)
            }
            if case .other = column.column.type {
              Text(column.column.type.title).tag(column.column.type)
            }
          }
          .labelsHidden()
          .fixedSize()
          self.deleteButton {
            self.draft.columns.removeAll { $0.id == column.id }
            self.changed()
          }
        }
      }
      if self.draft.columns.isEmpty,
         let content = self.model.tableState(self.draft.table.id).content {
        Button("Choose Columns and Types") {
          self.draft.columns = content.columns.map { TableDraft.Column(column: $0) }
          self.changed()
        }
      }
      Button("Add Column") {
        self.draft.columns.append(TableDraft.Column(column: TableColumn("", .string)))
      }
    } header: {
      Text("Columns")
    } footer: {
      if self.draft.columns.isEmpty {
        Text("The table has all columns of its source, with the types that fit best.")
      }
    }
  }

  private var columnNames: [String] {
    let columns = self.draft.columns.isEmpty ?
      self.model.tableState(self.draft.table.id).content?.columns : self.draft.columns.map(\.column)
    return columns?.map(\.name).filter { !$0.isEmpty } ?? []
  }

  // MARK: - Invariant

  @ViewBuilder
  private var invariant: some View {
    Section {
      if let invariant = self.draft.table.invariant {
        ForEach(Array(invariant.columns.enumerated()), id: \.offset) { index, name in
          HStack {
            Text(verbatim: name)
            Spacer()
            self.deleteButton {
              self.draft.table.invariant?.columns.remove(at: index)
              self.changed()
            }
          }
        }
        Menu("Add Argument") {
          ForEach(self.columnNames.filter { !invariant.columns.contains($0) }, id: \.self) { name in
            Button {
              self.draft.table.invariant?.columns.append(name)
              self.changed()
            } label: {
              Text(verbatim: name)
            }
          }
        }
        self.syntaxPicker(Binding { invariant.syntax } set: {
          self.draft.table.invariant?.syntax = $0
          self.changed()
        })
        self.code("Predicate", .predicate,
                  Binding { self.predicate } set: { self.draft.table.invariant?.predicate = $0 })
        Button("Remove Invariant", role: .destructive) {
          self.draft.table.invariant = nil
          self.changed()
        }
      } else {
        Button("Add Invariant") {
          self.draft.table.invariant = TableInvariant(columns: [], predicate: "")
        }
      }
    } header: {
      Text("Invariant")
    } footer: {
      Text("""
        A function that returns true for each valid row, e.g. (amount, units) => amount >= 0 and \
        units > 0. Its arguments are the values of the chosen columns.
        """)
    }
  }

  // MARK: - Controls

  private func syntaxPicker(_ syntax: Binding<CSSyntax>) -> some View {
    Picker("Syntax", selection: syntax) {
      Text(verbatim: "CS").tag(CSSyntax.cs)
      Text(verbatim: "LispKit").tag(CSSyntax.lispkit)
    }
    .pickerStyle(.segmented)
  }

  private func code(_ title: LocalizedStringKey,
                    _ field: Field,
                    _ text: Binding<String>) -> some View {
    TextEditor(text: text)
      .font(.body.monospaced())
      .autocorrectionDisabled()
      #if os(iOS)
      .textInputAutocapitalization(.never)
      // This keyboard types no typographic quotes
      .keyboardType(.asciiCapable)
      #endif
      .frame(minHeight: 80)
      .focused(self.$field, equals: field)
      .accessibilityLabel(title)
  }

  private func deleteButton(_ action: @escaping () -> Void) -> some View {
    Button("Delete", systemImage: "minus.circle", role: .destructive, action: action)
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
  }
}
