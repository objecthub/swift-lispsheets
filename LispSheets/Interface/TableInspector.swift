//
//  TableInspector.swift
//  LispSheets
//

import SwiftUI

///
/// The definitions of tables that the user is editing in the inspector
///
final class TableEdits {
  private var actions: [TableID: () -> Void] = [:]

  /// Sets what puts the definition of a table into the document.
  func set(_ id: TableID, _ action: (() -> Void)?) {
    self.actions[id] = action
  }

  func commit() {
    for action in self.actions.values {
      action()
    }
  }
}

///
/// The inspector of a table. What the user types gets into the document when the user leaves the
/// field or presses Return, and other changes at once.
///
struct TableInspector: View {
  let model: WorkbookModel
  let table: TableDefinition
  let sheet: SheetID
  let sheetName: String
  let isEditable: Bool
  let edits: TableEdits

  @State private var draft: TableDraft
  @FocusState private var field: TableFields.Field?
  @State private var error: String? = nil

  init(model: WorkbookModel,
       table: TableDefinition,
       sheet: SheetID,
       sheetName: String,
       isEditable: Bool,
       edits: TableEdits) {
    self.model = model
    self.table = table
    self.sheet = sheet
    self.sheetName = sheetName
    self.isEditable = isEditable
    self.edits = edits
    self._draft = State(initialValue: TableDraft(table))
  }

  var body: some View {
    Form {
      if self.model.isModified(self.table.id) {
        Label("Save or discard the changes of the rows to configure the table.",
              systemImage: "info.circle")
          .foregroundStyle(.secondary)
      }
      Group {
        TableFields(model: self.model, sheet: self.sheet, sheetName: self.sheetName,
                    draft: self.draft, field: self.$field) {
          self.commit()
        }
      }
      .disabled(!self.isConfigurable)
      // A table always follows the cells of its sheet
      if !self.table.source.isRegion {
        self.refreshSection
          .disabled(self.model.isModified(self.table.id))
      }
    }
    .formStyle(.grouped)
    // The material of the inspector is visible instead
    .scrollContentBackground(.hidden)
    .onSubmit {
      self.commit()
    }
    .onChange(of: self.field) { old, _ in
      if old != nil {
        self.commit()
      }
    }
    .onChange(of: self.table) {
      self.draft.update(self.table)
    }
    .onAppear {
      self.edits.set(self.table.id) {
        self.commit()
      }
    }
    .onDisappear {
      self.commit()
      self.edits.set(self.table.id, nil)
    }
  }

  /// Can the definition be changed? Not while the table has unsaved changes.
  private var isConfigurable: Bool {
    return self.isEditable && !self.model.isModified(self.table.id)
  }

  private var refreshSection: some View {
    Section {
      Button("Refresh") {
        self.commit()
        Task {
          do {
            try await self.model.refreshTables(self.table.id)
            self.error = nil
          } catch {
            self.error = error.localizedDescription
          }
        }
      }
      Toggle("Refresh Automatically", isOn: Binding {
        self.model.workbook.settings.tableRefresh == .automatic
      } set: { isAutomatic in
        self.model.setTableRefresh(isAutomatic ? .automatic : .manual)
      })
      .disabled(!self.isEditable)
      if let error = self.error {
        Text(verbatim: error)
          .font(.caption)
          .foregroundStyle(.red)
      }
    } footer: {
      Text("This setting applies to all tables of the workbook.")
    }
  }

  private func commit() {
    if self.isConfigurable {
      self.draft.commit(to: self.model, sheet: self.sheet)
    }
  }
}
