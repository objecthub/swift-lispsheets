//
//  ViewControls.swift
//  LispSheets
//

import SwiftUI

///
/// The menu beside the tabs of the sheets, which shows the name of the active view and switches to
/// another one. On iOS, which has no sidebar, it also has the commands for views.
///
struct ViewMenu: View {

  enum Command {
    case add
    case edit
    case duplicate
    case delete
  }

  let model: WorkbookModel
  let sheet: SheetID
  let isEditable: Bool
  /// Shows the sheet through a view, or all rows
  let select: (ViewID?) -> Void
  let perform: (Command) -> Void

  /// What the menu shows of a view, without its definition
  private struct Item: Identifiable, Equatable {
    let id: ViewID
    let name: String
    let hasError: Bool
  }

  @ViewBuilder
  private func title(_ view: Item) -> some View {
    if view.hasError {
      Label {
        // A menu ignores the color of the label
        Text(verbatim: view.name)
          .foregroundStyle(.red)
      } icon: {
        Image(systemName: "exclamationmark.triangle.fill")
          .symbolRenderingMode(.palette)
          .foregroundStyle(.white, .red)
      }
    } else {
      Text(verbatim: view.name)
    }
  }

  var body: some View {
    let item = { (id: ViewID, name: String) in
      Item(id: id, name: name, hasError: self.model.error(of: id, ofSheet: self.sheet) != nil)
    }
    let views = (self.model.workbook[sheet: self.sheet]?.views ?? []).map { item($0.id, $0.name) }
    // The user cannot change them
    let programViews = self.model.programViews(ofSheet: self.sheet).map { item($0.id, $0.name) }
    let activeID = self.model.activeViews[self.sheet]?.id
    let active = (views + programViews).first { $0.id == activeID }
    Menu {
      Picker("Sheet Views", selection: Binding { active?.id } set: { self.select($0) }) {
        Text("All Rows").tag(ViewID?.none)
        ForEach(views) { view in
          self.title(view).tag(Optional(view.id))
        }
      }
      .pickerStyle(.inline)
      .labelsHidden()
      if !programViews.isEmpty {
        // On iOS, neither a section within a picker nor a picker within a section shows a title
        Section("Views of Programs") {
          ForEach(programViews) { view in
            Toggle(isOn: Binding { view.id == activeID } set: { _ in self.select(view.id) }) {
              self.title(view)
            }
          }
        }
      }
      #if os(iOS)
      Divider()
      Group {
        Button("New Sheet View", systemImage: "plus") {
          self.perform(.add)
        }
        if views.contains(where: { $0.id == activeID }) {
          Button("Edit View…", systemImage: "slider.horizontal.3") {
            self.perform(.edit)
          }
          Button("Duplicate View", systemImage: "plus.square.on.square") {
            self.perform(.duplicate)
          }
          Button("Delete View", systemImage: "trash", role: .destructive) {
            self.perform(.delete)
          }
        }
      }
      .disabled(!self.isEditable)
      #endif
    } label: {
      Label {
        if let active {
          Text(verbatim: active.name)
            .foregroundStyle(active.hasError ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
        } else {
          Text("All Rows")
        }
      } icon: {
        Image(systemName: "line.3.horizontal.decrease")
      }
      .labelStyle(.titleAndIcon)
      .lineLimit(1)
    }
    .menuStyle(.borderlessButton)
    .fixedSize()
    .help("Choose a view of the sheet")
  }
}

///
/// A capsule above the cells while a view is active: how many rows it shows, errors, and the rows
/// that are only visible because the user has edited them
///
struct ViewCapsule: View {
  let model: WorkbookModel
  let sheet: SheetID
  let isEditable: Bool
  let edit: () -> Void

  var body: some View {
    if let active = self.model.activeViews[self.sheet],
       let rows = self.model.rowCounts(ofSheet: self.sheet) {
      // On an iPhone, there may be no space for the button, which is in the menu for views, too,
      // and for all texts
      ViewThatFits(in: .horizontal) {
        self.content(active, rows, hasButton: self.isEditable &&
          self.model.activeView(ofSheet: self.sheet) != nil)
        self.content(active, rows, hasButton: false)
        self.content(active, rows, hasButton: false, isCompact: true)
          .labelStyle(.iconOnly)
      }
      .buttonStyle(.borderless)
      .padding(.horizontal, 14)
      .padding(.vertical, 7)
      .glassEffect(.regular, in: .capsule)
      .padding(18)
    }
  }

  private func content(_ active: WorkbookModel.ActiveView,
                       _ rows: (shown: Int, total: Int),
                       hasButton: Bool,
                       isCompact: Bool = false) -> some View {
    HStack(spacing: 12) {
      Text("\(rows.shown) of \(rows.total) rows")
        .monospacedDigit()
      if let error = active.state.error {
        self.warning("Error", error, .red)
      } else if active.state.failedCount > 0 {
        self.warning(active.state.failedCount == 1 ? "1 error" :
                       "\(active.state.failedCount) errors",
                     active.state.failure?.message ?? "", .orange)
      }
      if active.keptCount > 0 {
        HStack(spacing: 6) {
          if !isCompact {
            Text("\(active.keptCount) edited")
              .foregroundStyle(.secondary)
          }
          Button("Reapply") {
            self.model.reapplyView(ofSheet: self.sheet)
          }
          .foregroundStyle(.tint)
          .help("Hide the edited rows that do not belong to the view")
        }
      }
      if hasButton {
        Button("Edit View…", action: self.edit)
          .foregroundStyle(.tint)
      }
    }
    .font(.callout)
    .lineLimit(1)
    .fixedSize()
  }

  private func warning(_ title: LocalizedStringKey, _ message: String,
                       _ color: Color) -> some View {
    Label(title, systemImage: "exclamationmark.triangle.fill")
      .foregroundStyle(color)
      .help(Text(verbatim: message))
      .accessibilityHint(Text(verbatim: message))
  }
}

///
/// The commands of the context menu of cells that filter rows by the values in a column
///
struct FilterMenu: View {

  enum Command {
    /// Shows only the rows with the value of the cell in its column
    case show(CellPosition)
    case hide(CellPosition)
    /// Opens the panel of a column
    case choose(column: Int)
  }

  let cell: CellPosition
  /// Returns what the cell shows. This is called only when the menu opens.
  let label: (CellPosition) -> String
  let perform: (Command) -> Void

  var body: some View {
    let label = self.label(self.cell)
    Menu("Filter", systemImage: "line.3.horizontal.decrease") {
      Button("Show Only “\(label)”") {
        self.perform(.show(self.cell))
      }
      Button("Hide “\(label)”") {
        self.perform(.hide(self.cell))
      }
      Divider()
      Button("Filter by Column \(CellPosition.columnName(self.cell.column))…") {
        self.perform(.choose(column: self.cell.column))
      }
    }
  }
}
