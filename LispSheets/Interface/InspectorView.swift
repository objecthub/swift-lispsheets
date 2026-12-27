//
//  InspectorView.swift
//  LispSheets
//

#if os(macOS)
import LispKitCS
import SwiftUI

///
/// The inspector of a table
///
struct TableInspector: View {
  let model: WorkbookModel
  let table: TableDefinition
  let sheet: SheetID
  let sheetName: String
  let isEditable: Bool
  let perform: (WorkbookAction) -> Void

  @State private var error: String? = nil

  var body: some View {
    Form {
      Section("Table") {
        LabeledContent("Name") {
          Text(verbatim: self.table.name)
        }
        LabeledContent("Sheet") {
          Text(verbatim: self.sheetName)
        }
        if let asset = self.table.source.asset {
          LabeledContent("File") {
            Text(verbatim: asset)
          }
        }
        Button("Edit…") {
          self.perform(.editTable(self.table.id, self.sheet))
        }
        .disabled(!self.isEditable)
      }
      Section {
        Button("Refresh") {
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
    .formStyle(.grouped)
    // The material of the inspector is visible instead
    .scrollContentBackground(.hidden)
  }
}

///
/// The inspector of an initializer, a program or a library
///
struct ProgramInspector: View {
  let model: WorkbookModel
  let draft: ProgramDraft
  let part: WorkbookBundle.Part
  let isEditable: Bool

  @State private var error: String? = nil

  var body: some View {
    let syntax = self.model.workbook.code(of: self.part).syntax
    Form {
      Section("Program") {
        LabeledContent("Name") {
          Text(verbatim: self.model.workbook.title(of: self.part))
        }
        if let syntax {
          Picker("Syntax", selection: Binding { syntax } set: { self.set($0) }) {
            Text(verbatim: "CS").tag(CSSyntax.cs)
            Text(verbatim: "LispKit").tag(CSSyntax.lispkit)
          }
          .disabled(!self.isEditable)
        } else {
          LabeledContent("Syntax") {
            Text(verbatim: "LispKit")
          }
        }
        if let error = self.error {
          Text(verbatim: error)
            .font(.caption)
            .foregroundStyle(.red)
        }
      }
      if let error = self.model.error(of: self.part) {
        Section("Error of the Last Run") {
          Text(verbatim: error)
            .font(.callout.monospaced())
            .foregroundStyle(.red)
            .textSelection(.enabled)
        }
      }
    }
    .formStyle(.grouped)
    // The material of the inspector is visible instead
    .scrollContentBackground(.hidden)
  }

  private func set(_ syntax: CSSyntax) {
    do {
      try self.draft.commit(to: self.model)
      try self.model.setSource(self.model.workbook.code(of: self.part).source, syntax: syntax,
                               of: self.part)
      self.error = nil
    } catch {
      self.error = error.localizedDescription
    }
  }
}

///
/// The inspector of an asset
///
struct AssetInspector: View {
  let model: WorkbookModel
  let node: AssetNode
  let select: (SheetID, CellPosition) -> Void

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: self.node.name)
            .font(.headline)
            .textSelection(.enabled)
          if let size = self.node.entry?.size {
            Text(Int64(size), format: .byteCount(style: .file))
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        AssetDetails(model: self.model, node: self.node, select: self.select)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding()
    }
  }
}
#endif
