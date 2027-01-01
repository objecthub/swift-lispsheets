//
//  NewTableView.swift
//  LispSheets
//

import SwiftUI

///
/// A new table whose definition the user is editing
///
struct EditedTable: Identifiable {
  let table: TableDefinition
  let sheet: SheetID

  var id: TableID {
    return self.table.id
  }
}

///
/// The dialog for making cells of a sheet a table. It shows the columns as the table will have them.
///
struct NewTableView: View {
  let model: WorkbookModel
  let sheet: SheetID
  /// Called when the document has the table
  let completion: (TableDefinition) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var table: TableDefinition
  @State private var error: String? = nil

  init(model: WorkbookModel,
       edited: EditedTable,
       completion: @escaping (TableDefinition) -> Void) {
    self.model = model
    self.sheet = edited.sheet
    self.completion = completion
    self._table = State(initialValue: edited.table)
  }

  var body: some View {
    let preview = Result { try self.model.preview(of: self.table, ofSheet: self.sheet) }
    NavigationStack {
      Form {
        Section {
          TextField("Name", text: self.$table.name)
            .autocorrectionDisabled()
            .onSubmit {
              self.add()
            }
          LabeledContent("Cells") {
            Text(verbatim: self.table.source.area?.description ?? "")
          }
          Toggle("First Row Contains Names", isOn: Binding {
            self.table.source.nameRow != nil
          } set: { hasNames in
            if let area = self.table.source.area {
              self.table.source = .region(area, hasNames: hasNames)
              self.error = nil
            }
          })
          if let error = self.error {
            self.message(error)
          }
        }
        Section("Columns") {
          switch preview {
            case .success(let content):
              ForEach(content.columns.indices, id: \.self) { index in
                self.column(index, content)
              }
            case .failure(let error):
              self.message(error.localizedDescription)
          }
        }
      }
      .formStyle(.grouped)
      .navigationTitle("New Table")
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            self.dismiss()
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Create") {
            self.add()
          }
          .disabled((try? preview.get()) == nil)
        }
      }
    }
    #if os(macOS)
    .frame(width: 400, height: 420)
    #else
    .presentationDetents([.medium, .large])
    #endif
  }

  private func column(_ index: Int, _ content: TableContent) -> some View {
    let count = content.misfits[index]?.count ?? 0
    return LabeledContent {
      Text(content.columns[index].type.title)
    } label: {
      Text(verbatim: content.columns[index].name)
      if count > 0 {
        Text(count == 1 ? "1 value does not fit" : "\(count) values do not fit")
          .foregroundStyle(.orange)
      }
    }
  }

  private func message(_ text: String) -> some View {
    Text(verbatim: text)
      .font(.callout)
      .foregroundStyle(.red)
      .textSelection(.enabled)
  }

  private func add() {
    do {
      _ = try self.model.preview(of: self.table, ofSheet: self.sheet)
      self.table.name = self.table.name.trimmingCharacters(in: .whitespaces)
      try self.model.addTable(self.table, toSheet: self.sheet)
      self.completion(self.table)
      self.dismiss()
    } catch {
      self.error = error.localizedDescription
    }
  }
}

extension WorkbookModel {

  /// Returns the definition of a new table with the selected cells. If only one is selected, it is
  /// the region around it.
  func newTable(from selection: GridSelection, sheet id: SheetID) throws -> TableDefinition {
    guard let sheet = self.workbook[sheet: id] else {
      throw ModelError.unknownSheet
    }
    guard let area = sheet.tableArea(in: selection.styleArea) else {
      throw TableError(String(localized: "These cells are empty. Select the cells for the table."))
    }
    if let other = sheet.table(overlapping: area) {
      throw ModelError.overlappingTables(other.name)
    }
    return TableDefinition(name: self.newTableName("Table", sheet: id),
                           source: .region(area, hasNames: self.hasNames(area, sheet: sheet)))
  }

  /// Could the first row of an area hold the names of its columns? Each column with content needs a
  /// name of its own.
  private func hasNames(_ area: CellArea, sheet: WorkbookSheet) -> Bool {
    var names: Set<String> = []
    for column in area.columns {
      let pos = CellPosition(column: column, row: area.rows.lowerBound)
      let name = sheet.typedName(at: pos) ?? self.states[sheet.id]?[pos]?.result?.string
      if let name, !name.isEmpty {
        guard names.insert(name).inserted else {
          return false
        }
      } else if area.rows.contains(where: {
        sheet.cells[CellPosition(column: column, row: $0)]?.content != nil
      }) {
        return false
      }
    }
    return !names.isEmpty
  }
}
