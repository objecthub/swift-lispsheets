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

  /// The delimiters that the user can choose without typing them
  static let delimiters: [(delimiter: String, title: LocalizedStringKey)] = [
    (",", "Comma"), (";", "Semicolon"), ("\t", "Tab"), ("|", "Vertical Bar")
  ]

  /// A value for a parameter of a query, as the user types it into a cell
  struct Parameter: Identifiable {
    let id = UUID()
    var input: String
    /// The value if it was not typed
    var value: CellValue? = nil
  }

  /// Its parameters and its range are in the other properties. Changes of its columns get into the
  /// document at once.
  var table: TableDefinition
  var parameters: [Parameter] = []
  var region = ""
  /// The delimiter as the user types it; nil if the user has chosen one of `delimiters`
  var otherDelimiter: String? = nil
  var error: String? = nil
  /// A change that discards the columns, until the user has agreed or not
  private(set) var question: SourceChange? = nil

  /// The definition in the document, as far as the draft knows it
  @ObservationIgnored private var saved: TableDefinition

  init(_ table: TableDefinition) {
    self.table = table
    self.saved = table
    self.set(table)
  }

  private func set(_ table: TableDefinition) {
    // An invariant without an expression is not in the document
    let invariant = self.table.invariant.flatMap { $0.isEmpty ? $0 : nil }
    let tableInvariant = self.table.tableInvariant.flatMap { $0.isEmpty ? $0 : nil }
    self.table = table
    self.table.invariant = table.invariant ?? invariant
    self.table.tableInvariant = table.tableInvariant ?? tableInvariant
    self.saved = table
    self.question = nil
    self.readSource()
    self.error = nil
  }

  /// Sets the properties that belong to the source.
  private func readSource() {
    let table = self.table
    self.parameters = []
    if case .sqliteQuery(_, _, let values) = table.source {
      self.parameters = values.map { Parameter(input: $0.input ?? $0.text, value: $0) }
    }
    self.region = ""
    if let area = table.source.area {
      self.region = area.description
    }
    self.otherDelimiter = nil
    if case .csv(_, let delimiter, _) = table.source,
       !TableDraft.delimiters.contains(where: { $0.delimiter == delimiter }) {
      self.otherDelimiter = delimiter
    }
  }

  /// The definition that the user has entered. An invariant without a predicate is left out.
  func definition() throws -> TableDefinition {
    var table = self.table
    if table.invariant?.isEmpty ?? false {
      table.invariant = nil
    }
    if table.tableInvariant?.isEmpty ?? false {
      table.tableInvariant = nil
    }
    switch table.source {
      case .csv(let asset, _, let hasHeader):
        // While the field is empty, the delimiter stays the same
        if let delimiter = self.otherDelimiter, !delimiter.isEmpty {
          try TableReader.checkDelimiter(delimiter)
          table.source = .csv(asset: asset, delimiter: delimiter, hasHeader: hasHeader)
        }
      case .region(_, let hasNames):
        guard let area = CellArea(self.region.uppercased().filter { !$0.isWhitespace }) else {
          throw TableError("“\(self.region)” is not a range of cells such as A1:D20.")
        }
        table.source = .region(area, hasNames: hasNames)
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
  /// it with an error, and the document stays as it is. If the change would discard the columns,
  /// the draft has a question for the user.
  func commit(to model: WorkbookModel, sheet: SheetID) {
    guard self.question == nil else {
      return
    }
    do {
      var table = try self.definition()
      if table != self.saved {
        if table.source.isRegion, table.source != self.saved.source,
           let sheet = model.workbook[sheet: sheet] {
          // The columns follow the cells
          let source = table.source
          table.source = self.saved.source
          table = sheet.table(table, with: source, from: sheet)
        }
        let (adapted, change) = model.adapt(table, from: self.saved)
        if let change {
          self.question = change
          self.error = nil
          return
        }
        table = adapted
        try model.setTable(table, ofSheet: sheet)
        self.saved = table
        if let area = table.source.area {
          self.region = area.description
          self.table.columnWidths = table.columnWidths
        }
        self.table.columns = table.columns
      }
      self.error = nil
    } catch {
      self.error = error.localizedDescription
    }
  }

  /// Performs the change for which the draft has a question, or restores the source.
  func answer(_ isAccepted: Bool, _ model: WorkbookModel, sheet: SheetID) {
    guard let change = self.question else {
      return
    }
    self.question = nil
    if isAccepted {
      self.attempt {
        try model.setTable(change.table, ofSheet: sheet)
        self.set(change.table)
      }
    } else {
      self.table.source = self.saved.source
      self.readSource()
    }
  }

  /// Changes the document directly. The draft follows with the next update.
  func attempt(_ action: () throws -> Void) {
    do {
      try action()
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
/// Edits the definition of a new table from a program. The document changes when the user confirms.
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
        TableFields(model: self.model, sheet: self.sheet.id, sheetName: self.sheet.name,
                    draft: self.draft, field: self.$field)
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
    case delimiter
    case query
    case program
    case predicate
    case tablePredicate
    case parameter(UUID)
  }

  let model: WorkbookModel
  let sheet: SheetID
  let sheetName: String
  @Bindable var draft: TableDraft
  @FocusState.Binding var field: Field?

  /// Can only the invariants be changed, since the rows have unsaved changes?
  var hasOnlyInvariants = false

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
    .disabled(self.hasOnlyInvariants)
    self.source
      .disabled(self.hasOnlyInvariants)
    // The columns of a new table are known when it is added
    if self.savedTable != nil {
      TableColumns(model: self.model, sheet: self.sheet, draft: self.draft,
                   changing: self.changed)
        .disabled(self.hasOnlyInvariants)
    }
    self.invariant
    self.tableInvariant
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
          // Nil stands for another delimiter
          Picker("Delimiter", selection: Binding<String?> {
            self.draft.otherDelimiter == nil ? delimiter : nil
          } set: { new in
            if let new {
              self.draft.otherDelimiter = nil
              self.draft.table.source = .csv(asset: asset, delimiter: new, hasHeader: hasHeader)
              self.changed()
            } else if self.draft.otherDelimiter == nil {
              self.draft.otherDelimiter = ""
            }
          }) {
            ForEach(TableDraft.delimiters, id: \.delimiter) { choice in
              Text(choice.title).tag(Optional(choice.delimiter))
            }
            Divider()
            Text("Other…").tag(String?.none)
          }
          if let other = self.draft.otherDelimiter {
            TextField("Character", text: Binding { other } set: {
              self.draft.otherDelimiter = $0
            })
            .autocorrectionDisabled()
            .focused(self.$field, equals: .delimiter)
            .onAppear {
              // A field that has just been added cannot get the focus at once
              if other.isEmpty {
                Task {
                  self.field = .delimiter
                }
              }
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
        case .region(_, let hasNames):
          TextField("Cells", text: self.$draft.region, prompt: Text(verbatim: "A1:D20"))
            .autocorrectionDisabled()
            .focused(self.$field, equals: .region)
          Toggle("First Row Contains Names", isOn: Binding { hasNames } set: { hasNames in
            self.changed()
            self.draft.attempt {
              try self.model.setHasNames(hasNames, ofTable: self.draft.table.id, sheet: self.sheet)
            }
          })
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

  private var tablePredicate: String {
    return self.draft.table.tableInvariant?.predicate ?? ""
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

  private var columnNames: [String] {
    let columns = self.draft.table.columns
    return (columns.isEmpty ?
              self.model.tableState(self.draft.table.id).content?.columns ?? [] : columns).map(\.name)
  }

  // MARK: - Invariants

  private var invariant: some View {
    Section {
      if let invariant = self.draft.table.invariant, invariant.isOn {
        ReorderableRows(count: invariant.columns.count) { source, target in
          if let name = self.draft.table.invariant?.columns.remove(at: source) {
            self.draft.table.invariant?.columns.insert(name, at: target)
          }
          self.changed()
        } row: { index in
          HStack {
            Text(verbatim: invariant.columns[index])
              .lineLimit(1)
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
        Text("True for each valid row, e.g. (amount, units) => amount >= 0 and units > 0")
          .font(.caption)
          .foregroundStyle(.secondary)
        self.invariantStatus
      }
    } header: {
      self.invariantHeader("Row invariant", "Columns passed as arguments, by position",
                           toggle: "Apply the row invariant", isOn: Binding {
        self.draft.table.invariant?.isOn ?? false
      } set: { isOn in
        var invariant = self.draft.table.invariant ?? TableInvariant(columns: [], predicate: "")
        invariant.isOn = isOn
        self.draft.table.invariant = invariant
        self.changed()
      })
    }
  }

  private func invariantHeader(_ title: LocalizedStringKey,
                               _ caption: LocalizedStringKey,
                               toggle: LocalizedStringKey,
                               isOn: Binding<Bool>) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack {
        Text(title)
          #if os(macOS)
          // After a section without rows, the form would show it like a footer
          .font(.headline)
          .foregroundStyle(.primary)
          #endif
        Spacer()
        Toggle(toggle, isOn: isOn)
          .labelsHidden()
          .toggleStyle(.switch)
          .controlSize(.small)
      }
      if isOn.wrappedValue {
        Text(caption)
          .font(.caption)
          .fontWeight(.regular)
          .foregroundStyle(.secondary)
          .textCase(nil)
      }
    }
  }

  @ViewBuilder
  private var invariantStatus: some View {
    let state = self.model.shownState(ofTable: self.draft.table.id)
    if let error = state.invariantError {
      Text(verbatim: error)
        .font(.caption)
        .foregroundStyle(.red)
        .textSelection(.enabled)
    } else if let content = state.content, !content.invalidRows.isEmpty {
      Text("\(content.invalidRows.count) of \(content.rowCount) rows are not valid")
        .font(.caption)
        .foregroundStyle(.orange)
    }
  }

  private var tableInvariant: some View {
    Section {
      if let invariant = self.draft.table.tableInvariant, invariant.isOn {
        self.syntaxPicker(Binding { invariant.syntax } set: {
          self.draft.table.tableInvariant?.syntax = $0
          self.changed()
        })
        self.code("Table Predicate", .tablePredicate, Binding { self.tablePredicate } set: {
          self.draft.table.tableInvariant?.predicate = $0
        })
        Text("""
          True, false or the rows that are not valid, e.g. \
          table => unique-column-values(table, "Name")
          """)
          .font(.caption)
          .foregroundStyle(.secondary)
        Picker("Check", selection: Binding { invariant.isOnRequest } set: {
          self.draft.table.tableInvariant?.isOnRequest = $0
          self.changed()
        }) {
          Text("Automatically").tag(false)
          Text("On Request").tag(true)
        }
        self.tableInvariantStatus
        // A new table has to be added first
        if let table = self.savedTable {
          TableCheckStatus(model: self.model, table: table, commit: self.changed)
            .font(.caption)
        }
      }
    } header: {
      self.invariantHeader("Table invariant", "The whole table is passed as the argument",
                           toggle: "Apply the table invariant", isOn: Binding {
        self.draft.table.tableInvariant?.isOn ?? false
      } set: { isOn in
        var invariant = self.draft.table.tableInvariant ?? WholeTableInvariant(predicate: "")
        invariant.isOn = isOn
        self.draft.table.tableInvariant = invariant
        self.changed()
      })
    }
  }

  /// The table in the document
  private var savedTable: TableDefinition? {
    return self.model.workbook[sheet: self.sheet]?.tables.first { $0.id == self.draft.table.id }
  }

  @ViewBuilder
  private var tableInvariantStatus: some View {
    switch self.model.shownState(ofTable: self.draft.table.id).invariantResult {
      case .failed(let error):
        Text(verbatim: error)
          .font(.caption)
          .foregroundStyle(.red)
          .textSelection(.enabled)
      case .violated(let rows):
        Group {
          if rows.isEmpty {
            Text("The table violates this invariant")
          } else if rows.count == 1 {
            Text("1 row violates this invariant")
          } else {
            Text("\(rows.count) rows violate this invariant")
          }
        }
        .font(.caption)
        .foregroundStyle(.orange)
      case .satisfied, nil:
        EmptyView()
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

///
/// Tells whether a table invariant was checked that is only checked on request, and checks it.
/// Empty for other tables.
///
struct TableCheckStatus: View {
  let model: WorkbookModel
  let table: TableDefinition
  /// Puts what the user is editing into the document before the check
  var commit: () -> Void = {}

  var body: some View {
    if self.table.requestedTableInvariant != nil {
      let state = self.model.shownState(ofTable: self.table.id)
      HStack {
        if self.model.isChecking(self.table.id) {
          ProgressView()
            .controlSize(.small)
          Text("Checking the table invariant…")
            .foregroundStyle(.secondary)
          Spacer()
          Button("Stop") {
            self.model.stopCheck(ofTable: self.table.id)
          }
        } else {
          Group {
            if state.invariantResult == .satisfied {
              Text("The table satisfies its table invariant")
            } else if state.invariantResult != nil {
              // The result is shown elsewhere
              EmptyView()
            } else if state.hasBeenChecked {
              Text("Table invariant not checked since the last change")
            } else {
              Text("Table invariant not checked yet")
            }
          }
          .foregroundStyle(.secondary)
          Spacer()
          Button("Check Now") {
            self.commit()
            Task {
              try? await self.model.checkTable(self.table.id)
            }
          }
          .disabled(!self.model.isTrusted)
        }
      }
    }
  }
}

///
/// The choices for the type of a column
///
struct ColumnTypeItems: View {
  let type: ColumnType

  var body: some View {
    Text("Automatic").tag(ColumnType.automatic)
    Divider()
    ForEach(ColumnType.choices, id: \.self) { type in
      Text(type.title).tag(type)
    }
    if case .other = self.type {
      Text(self.type.title).tag(self.type)
    }
  }
}

///
/// The columns of a table. Changes get into the document at once. Of a table in cells, the names are
/// in the cells, or belong to the definition if the cells have none. All other tables can have some
/// columns of their source, in any order, under other names.
///
private struct TableColumns: View {
  let model: WorkbookModel
  let sheet: SheetID
  let draft: TableDraft
  /// Called before the document changes, so that it has what the user has typed before
  let changing: () -> Void

  private var id: TableID {
    return self.draft.table.id
  }

  private var isRegion: Bool {
    return self.draft.table.source.isRegion
  }

  var body: some View {
    let state = self.model.tableState(self.id)
    // While a column of the source is missing, the table has no content
    let columns = state.error == nil ? state.content?.columns ?? self.draft.table.columns :
      self.draft.table.columns
    Section {
      if let error = state.error {
        Text(verbatim: error)
          .font(.caption)
          .foregroundStyle(.red)
        if let source = state.sourceColumns, self.hasMissingColumns(source) {
          Button("Use Columns of Source") {
            self.changing()
            self.draft.attempt {
              try self.model.useSourceColumns(ofTable: self.id, sheet: self.sheet)
            }
          }
          .help("Discard the columns of the table, and use all columns of its source")
        }
      }
      if self.isRegion {
        ForEach(columns, id: \.name) { column in
          self.nameAndType(column)
        }
      } else {
        ReorderableRows(count: columns.count, rowHeight: TableColumns.rowHeight) { source, target in
          self.change {
            $0.insert($0.remove(at: source), at: target)
          }
        } row: { index in
          if columns.indices.contains(index) {
            self.row(columns[index], at: index, of: columns, state.sourceColumns)
          }
        }
        self.addMenu(columns, state.sourceColumns)
      }
    } header: {
      Text("Columns")
    } footer: {
      if !self.isRegion {
        if self.draft.table.columns.isEmpty {
          Text("The table has all columns of its source, with the types that fit best.")
        } else {
          Text("The source itself does not change.")
        }
      }
    }
  }

  #if os(macOS)
  private static let rowHeight: CGFloat = 48
  #else
  private static let rowHeight: CGFloat = 76
  #endif

  private func nameAndType(_ column: TableColumn) -> some View {
    HStack {
      ColumnNameField(name: column.name) { name in
        self.draft.attempt {
          try self.model.renameColumn(column.name, to: name, ofTable: self.id, sheet: self.sheet)
        }
      }
      self.typeMenu(column)
    }
  }

  private func row(_ column: TableColumn,
                   at position: Int,
                   of columns: [TableColumn],
                   _ source: TableSourceColumns?) -> some View {
    HStack {
      VStack(alignment: .leading, spacing: 2) {
        self.nameAndType(column)
        self.sourceMenu(at: position, of: columns, source)
      }
      Button("Remove from Table", systemImage: "minus.circle") {
        self.change {
          $0.remove(at: position)
        }
      }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      // Something has to remain
      .disabled(columns.count == 1)
      .help("Remove the column from the table, but not from its source")
    }
  }

  private func change(_ change: (inout [TableColumn]) -> Void) {
    self.changing()
    self.draft.attempt {
      try self.model.changeColumns(ofTable: self.id, sheet: self.sheet, change)
    }
  }

  // MARK: - Columns of the source

  /// Returns what a column of the source is called in the interface.
  private func title(_ name: String) -> String {
    if !self.draft.table.source.hasNames,
       let number = Int(name.dropFirst(TableColumn.placeholderName(0).count - 1)) {
      return String(localized: "Column \(String(number))")
    }
    return name
  }

  /// Does the source not have some of the columns?
  private func hasMissingColumns(_ source: TableSourceColumns) -> Bool {
    return self.draft.table.columns.enumerated().contains { position, column in
      (try? source.index(of: column, position: position)) == nil && !source.hasOptionalNames
    }
  }

  /// The column of the source, and the others that the user can choose instead. Those that other
  /// columns of the table already use are disabled.
  private func sourceMenu(at position: Int,
                          of columns: [TableColumn],
                          _ source: TableSourceColumns?) -> some View {
    let columns = TableColumn.withSourceNames(columns, hasNames: self.draft.table.source.hasNames)
    let name = columns[position].sourceName ?? ""
    var users: [String: String] = [:]
    for (index, column) in columns.enumerated() where index != position {
      users[column.sourceName ?? ""] = column.name
    }
    let isMissing = source.map { !$0.names.contains(name) } ?? false
    let isRepeated = users[name] != nil
    return Menu {
      ForEach(source?.names.uniqued ?? [name], id: \.self) { other in
        let user = other == name ? nil : users[other]
        Toggle(isOn: Binding { other == name } set: { _ in
          if other != name {
            self.change {
              $0[position].sourceName = other
            }
          }
        }) {
          if user == other {
            Text("\(self.title(other)) (already used)")
          } else if let user {
            Text("\(self.title(other)) (used by “\(user)”)")
          } else {
            Text(verbatim: self.title(other))
          }
        }
        .disabled(user != nil)
      }
    } label: {
      if isMissing || isRepeated {
        Label(isMissing ? "\(self.title(name)) is missing" : "\(self.title(name)) is used twice",
              systemImage: "exclamationmark.triangle.fill")
          .foregroundStyle(.orange)
      } else {
        Text("from \(self.title(name))")
          .foregroundStyle(.secondary)
      }
    }
    .menuStyle(.button)
    .buttonStyle(.borderless)
    .font(.caption)
    .lineLimit(1)
    .disabled(source == nil)
    .help(isMissing ? "The source has no such column. Choose another one." :
            "The column of the source with the values")
  }

  private func addMenu(_ columns: [TableColumn], _ source: TableSourceColumns?) -> some View {
    let used = Set(TableColumn.withSourceNames(columns, hasNames: self.draft.table.source.hasNames)
      .compactMap(\.sourceName))
    let unused = (source?.names ?? []).uniqued.filter {
      !used.contains($0) && !$0.isEmpty && $0 != TableColumn.validName
    }
    return Menu("Add Column") {
      ForEach(unused, id: \.self) { name in
        Button {
          self.change { columns in
            let newName = name.unusedName { name in columns.contains { $0.name == name } }
            columns.append(TableColumn(newName, .automatic, sourceName: name))
          }
        } label: {
          Text(verbatim: self.title(name))
        }
      }
    }
    .disabled(unused.isEmpty)
    .help(unused.isEmpty ? "The table has all columns of its source" :
            "Add a column of the source to the table")
  }

  /// For an automatic type, this shows which one was found.
  private func typeMenu(_ column: TableColumn) -> some View {
    let stored = self.draft.table.columns.first { $0.name == column.name }
    let type = stored?.type ?? .automatic
    return Menu {
      Picker("Type", selection: Binding { type } set: { type in
        self.changing()
        self.draft.attempt {
          try self.model.setType(type, ofColumn: column.name, table: self.id, sheet: self.sheet)
        }
      }) {
        ColumnTypeItems(type: type)
      }
      .pickerStyle(.inline)
      .labelsHidden()
    } label: {
      Text(column.type.title)
        .foregroundStyle(type == .automatic ? .secondary : .primary)
    }
    .fixedSize()
    .help(type == .automatic ? "This type fits the values best" : "You have chosen this type")
  }
}

private extension [String] {
  /// The names without repetitions, in the same order
  var uniqued: [String] {
    var names: Set<String> = []
    return self.filter { names.insert($0).inserted }
  }
}

///
/// The name of a column, which changes when the user leaves the field or presses Return
///
private struct ColumnNameField: View {
  let name: String
  let rename: (String) -> Void

  @State private var text: String? = nil
  @FocusState private var isFocused: Bool

  var body: some View {
    TextField("Name", text: Binding { self.text ?? self.name } set: { self.text = $0 })
      .labelsHidden()
      .autocorrectionDisabled()
      .focused(self.$isFocused)
      .onSubmit {
        self.commit()
      }
      .onChange(of: self.isFocused) {
        if !self.isFocused {
          self.commit()
        }
      }
      .onDisappear {
        self.commit()
      }
  }

  private func commit() {
    guard let text = self.text?.trimmingCharacters(in: .whitespaces) else {
      return
    }
    self.text = nil
    if !text.isEmpty && text != self.name {
      self.rename(text)
    }
  }
}
