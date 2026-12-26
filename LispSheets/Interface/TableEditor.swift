//
//  TableEditor.swift
//  LispSheets
//

import LispKitCS
import SwiftUI

///
/// Edits the definition of a table. The document changes when the user confirms.
///
struct TableEditor: View {

  /// A column with an identity, so that the user can change its name
  private struct Column: Identifiable {
    let id = UUID()
    var column: TableColumn
  }

  /// A value for a parameter of a query, as the user types it into a cell
  private struct Parameter: Identifiable {
    let id = UUID()
    var input: String
    /// The value if it was not typed
    var value: CellValue? = nil
  }

  let model: WorkbookModel
  let sheet: WorkbookSheet
  /// Called when the document has the definition
  let completion: (TableDefinition) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var table: TableDefinition
  @State private var columns: [Column]
  @State private var parameters: [Parameter]
  @State private var region: String
  @State private var databaseTables: [String] = []
  @State private var error: String? = nil

  init(model: WorkbookModel,
       sheet: WorkbookSheet,
       table: TableDefinition,
       completion: @escaping (TableDefinition) -> Void) {
    self.model = model
    self.sheet = sheet
    self.completion = completion
    self._table = State(initialValue: table)
    self._columns = State(initialValue: table.columns.map { Column(column: $0) })
    var parameters: [Parameter] = []
    if case .sqliteQuery(_, _, let values) = table.source {
      parameters = values.map { Parameter(input: $0.input ?? $0.text, value: $0) }
    }
    self._parameters = State(initialValue: parameters)
    var region = ""
    if case .region(let area) = table.source {
      region = area.description
    }
    self._region = State(initialValue: region)
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Name", text: self.$table.name)
            .autocorrectionDisabled()
        } footer: {
          Text(verbatim: "=" + self.table.reference(inSheet: self.sheet.name))
            .font(.caption.monospaced())
        }
        self.source
        self.columnList
        self.invariant
        if let error = self.error {
          Section {
            Text(verbatim: error)
              .foregroundStyle(.red)
              .textSelection(.enabled)
          }
        }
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
    return !self.sheet.tables.contains { $0.id == self.table.id }
  }

  private func save() {
    do {
      var table = self.table
      table.columns = self.columns.map(\.column)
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
      if self.isNew {
        try self.model.addTable(table, toSheet: self.sheet.id)
      } else {
        try self.model.setTable(table, ofSheet: self.sheet.id)
      }
      self.completion(table)
      self.dismiss()
    } catch {
      self.error = error.localizedDescription
    }
  }

  // MARK: - Source

  @ViewBuilder
  private var source: some View {
    Section("Source") {
      if let asset = self.table.source.asset {
        LabeledContent("File") {
          Text(verbatim: asset)
        }
      }
      switch self.table.source {
        case .csv(let asset, let delimiter, let hasHeader):
          Picker("Delimiter", selection: Binding { delimiter } set: {
            self.table.source = .csv(asset: asset, delimiter: $0, hasHeader: hasHeader)
          }) {
            Text("Comma").tag(",")
            Text("Semicolon").tag(";")
            Text("Tab").tag("\t")
            if ![",", ";", "\t"].contains(delimiter) {
              Text(verbatim: delimiter).tag(delimiter)
            }
          }
          Toggle("First Row Contains Names", isOn: Binding { hasHeader } set: {
            self.table.source = .csv(asset: asset, delimiter: delimiter, hasHeader: $0)
          })
        case .sqliteTable(let asset, let name):
          self.databaseKind(asset)
          Picker("Database Table", selection: Binding { name } set: {
            self.table.source = .sqliteTable(asset: asset, table: $0)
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
          self.code("Query", Binding { self.query } set: {
            self.table.source = .sqliteQuery(asset: asset, query: $0)
          })
          self.parameterList
        case .region:
          TextField("Cells", text: self.$region, prompt: Text(verbatim: "A1:D20"))
            .autocorrectionDisabled()
          Text("The first row contains the names of the columns.")
            .font(.caption)
            .foregroundStyle(.secondary)
        case .program(_, let syntax):
          self.syntaxPicker(Binding { syntax } set: {
            self.table.source = .program(self.program, syntax: $0)
          })
          self.code("Program", Binding { self.program } set: {
            self.table.source = .program($0, syntax: syntax)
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
    if case .sqliteQuery(_, let query, _) = self.table.source {
      return query
    }
    return ""
  }

  private var program: String {
    if case .program(let source, _) = self.table.source {
      return source
    }
    return ""
  }

  private var predicate: String {
    return self.table.invariant?.predicate ?? ""
  }

  /// Lets the user choose between a table of a database and a query.
  private func databaseKind(_ asset: String) -> some View {
    Picker("Rows", selection: Binding {
      if case .sqliteQuery = self.table.source {
        return true
      }
      return false
    } set: { isQuery in
      self.table.source = isQuery ? .sqliteQuery(asset: asset, query: "SELECT ")
                                  : .sqliteTable(asset: asset, table: "")
    }) {
      Text("Database Table").tag(false)
      Text("Query").tag(true)
    }
    .pickerStyle(.segmented)
  }

  @ViewBuilder
  private var parameterList: some View {
    ForEach(self.$parameters) { $parameter in
      HStack {
        TextField("Parameter", text: Binding { parameter.input } set: { input in
          if input != parameter.input {
            parameter.input = input
            parameter.value = nil
          }
        })
        .autocorrectionDisabled()
        self.deleteButton {
          self.parameters.removeAll { $0.id == parameter.id }
        }
      }
    }
    Button("Add Parameter") {
      self.parameters.append(Parameter(input: ""))
    }
  }

  // MARK: - Columns

  private var columnList: some View {
    Section {
      ForEach(self.$columns) { $column in
        HStack {
          TextField("Name", text: $column.column.name)
            .labelsHidden()
            .autocorrectionDisabled()
          Picker("Type", selection: $column.column.type) {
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
            self.columns.removeAll { $0.id == column.id }
          }
        }
      }
      if self.columns.isEmpty, let content = self.model.tableState(self.table.id).content {
        Button("Choose Columns and Types") {
          self.columns = content.columns.map { Column(column: $0) }
        }
      }
      Button("Add Column") {
        self.columns.append(Column(column: TableColumn("", .string)))
      }
    } header: {
      Text("Columns")
    } footer: {
      if self.columns.isEmpty {
        Text("The table has all columns of its source, with the types that fit best.")
      }
    }
  }

  private var columnNames: [String] {
    let columns = self.columns.isEmpty ? self.model.tableState(self.table.id).content?.columns
                                       : self.columns.map(\.column)
    return columns?.map(\.name).filter { !$0.isEmpty } ?? []
  }

  // MARK: - Invariant

  @ViewBuilder
  private var invariant: some View {
    Section {
      if let invariant = self.table.invariant {
        ForEach(Array(invariant.columns.enumerated()), id: \.offset) { index, name in
          HStack {
            Text(verbatim: name)
            Spacer()
            self.deleteButton {
              self.table.invariant?.columns.remove(at: index)
            }
          }
        }
        Menu("Add Argument") {
          ForEach(self.columnNames.filter { !invariant.columns.contains($0) }, id: \.self) { name in
            Button {
              self.table.invariant?.columns.append(name)
            } label: {
              Text(verbatim: name)
            }
          }
        }
        self.syntaxPicker(Binding { invariant.syntax } set: { self.table.invariant?.syntax = $0 })
        self.code("Predicate",
                  Binding { self.predicate } set: { self.table.invariant?.predicate = $0 })
        Button("Remove Invariant", role: .destructive) {
          self.table.invariant = nil
        }
      } else {
        Button("Add Invariant") {
          self.table.invariant = TableInvariant(columns: [], predicate: "")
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

  private func code(_ title: LocalizedStringKey, _ text: Binding<String>) -> some View {
    TextEditor(text: text)
      .font(.body.monospaced())
      .autocorrectionDisabled()
      #if os(iOS)
      .textInputAutocapitalization(.never)
      // This keyboard types no typographic quotes
      .keyboardType(.asciiCapable)
      #endif
      .frame(minHeight: 80)
      .accessibilityLabel(title)
  }

  private func deleteButton(_ action: @escaping () -> Void) -> some View {
    Button("Delete", systemImage: "minus.circle", role: .destructive, action: action)
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
  }
}
