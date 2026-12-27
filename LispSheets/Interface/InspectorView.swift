//
//  InspectorView.swift
//  LispSheets
//

#if os(macOS)
import LispKitCS
import SwiftUI

///
/// The main view with the inspector at its right side. The width of the inspector can be changed.
///
/// `inspector(isPresented:)` is not used: together with a `NavigationSplitView`, macOS 27 can show
/// or hide the sidebar while the window is resized, and crash when the sidebar is made wider.
///
struct InspectorSplitView<Main: View, Inspector: View>: View {
  let showsInspector: Bool
  @ViewBuilder let main: Main
  @ViewBuilder let inspector: Inspector

  @AppStorage("InspectorWidth") private var width = 300.0
  /// The width when the user has started to drag the border
  @State private var startWidth: Double? = nil

  private static var widths: ClosedRange<Double> {
    return 260...600
  }

  private static var minMainWidth: CGFloat {
    return 320
  }

  var body: some View {
    HStack(spacing: 0) {
      self.main
        .frame(minWidth: InspectorSplitView.minMainWidth, maxWidth: .infinity,
               maxHeight: .infinity)
      if self.showsInspector {
        Divider()
          .overlay {
            self.handle
          }
          .zIndex(1)
        self.inspector
          .frame(maxHeight: .infinity, alignment: .top)
          .frame(width: self.width)
          .background(.background.secondary)
      }
    }
  }

  private var handle: some View {
    Color.clear
      .frame(width: 9)
      .contentShape(Rectangle())
      .pointerStyle(.columnResize)
      .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
        .onChanged { drag in
          let start = self.startWidth ?? self.width
          self.startWidth = start
          let widths = InspectorSplitView.widths
          self.width = min(max(start - drag.translation.width, widths.lowerBound),
                           widths.upperBound)
        }
        .onEnded { _ in
          self.startWidth = nil
        })
      .accessibilityHidden(true)
  }
}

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
