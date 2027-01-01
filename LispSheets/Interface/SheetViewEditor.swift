//
//  SheetViewEditor.swift
//  LispSheets
//

import LispKitCS
import SwiftUI

///
/// What the inspector shows of a sheet: the format of the selected cells, the definition of the
/// table to which the active cell belongs, or the one of the active view
///
enum SheetInspectorTab: Hashable {
  case format
  case table
  case view
}

///
/// The definition of the active view of a sheet. All changes get into the document at once, so
/// that the rows follow while the user types.
///
struct SheetViewEditor: View {
  let model: WorkbookModel
  let sheet: SheetSnapshot
  let view: SheetView
  let isEditable: Bool
  /// Called when the user chooses cells that use the view
  let select: (SheetID, CellArea) -> Void
  /// Called when the user starts to edit the expression, which has its own text view on macOS
  let focused: () -> Void

  /// What the user is typing as the name
  @State private var name: String? = nil
  @FocusState private var isNaming: Bool
  @State private var error: String? = nil
  /// The cells whose formulas use the view; nil until they are known
  @State private var users: [ViewUser]? = nil
  #if os(macOS)
  @State private var editorState = CodeEditorState()
  #endif

  /// What `users` depends on
  private struct Version: Hashable {
    let name: String
    let states: Int
  }

  /// More entries would make the inspector slow
  private static let maxUserCount = 200

  /// The view as it is now. While the user types quickly, `view` can be an older one.
  private var current: SheetView {
    return self.model.workbook[sheet: self.sheet.id]?.view(self.view.id) ?? self.view
  }

  private var state: ViewState {
    return self.model.activeViews[self.sheet.id]?.state ?? ViewState()
  }

  private var titles: ColumnTitles {
    return ColumnTitles(model: self.model, sheet: self.sheet)
  }

  var body: some View {
    let view = self.current
    Form {
      Group {
        Section {
          TextField("Name", text: Binding { self.name ?? view.name } set: { self.name = $0 })
            .focused(self.$isNaming)
            .onSubmit {
              self.rename()
            }
          if let error = self.error {
            Text(verbatim: error)
              .font(.caption)
              .foregroundStyle(.red)
          }
        }
        self.filterSection(view)
        self.invariantSection(view.rowInvariant ?? RowInvariant())
      }
      .disabled(!self.isEditable)
      self.usersSection
    }
    .formStyle(.grouped)
    .onChange(of: self.isNaming) {
      if !self.isNaming {
        self.rename()
      }
    }
    .onDisappear {
      self.rename()
    }
    .task(id: self.version(view)) {
      // Going through all cells takes time, so this waits for a pause between changes
      if self.users != nil {
        try? await Task.sleep(for: .milliseconds(300))
      }
      if !Task.isCancelled {
        self.users = self.model.cells(usingView: view.name, ofSheet: self.sheet.id)
      }
    }
  }

  private func version(_ view: SheetView) -> Version {
    // The version alone does not update this view
    _ = self.model.states
    return Version(name: view.name, states: self.model.stateVersion)
  }

  private func rename() {
    guard let name = self.name?.trimmingCharacters(in: .whitespaces) else {
      return
    }
    self.name = nil
    if !name.isEmpty && name != self.current.name && self.isEditable {
      self.perform {
        try self.model.rename(.view(self.view.id, self.sheet.id), to: name)
      }
    }
  }

  private func perform(_ action: () throws -> Void) {
    do {
      try action()
      self.error = nil
    } catch {
      self.error = error.localizedDescription
    }
  }

  private func change(step: AnyHashable? = nil, _ change: (inout SheetView) -> Void) {
    var view = self.current
    change(&view)
    self.perform {
      try self.model.setView(view, ofSheet: self.sheet.id, step: step)
    }
  }

  private func changeInvariant(step: AnyHashable? = nil,
                               _ change: (inout RowInvariant) -> Void) {
    self.change(step: step) { view in
      var invariant = view.rowInvariant ?? RowInvariant()
      change(&invariant)
      view.rowInvariant = invariant
    }
  }

  // MARK: - Column filters

  private func filterSection(_ view: SheetView) -> some View {
    let titles = self.titles
    return Section {
      ForEach(view.filters.keys.sorted(), id: \.self) { column in
        HStack {
          Text(verbatim: titles.title(of: column))
            .lineLimit(1)
          Spacer()
          self.removeButton(titles.title(of: column)) {
            self.change { $0.filters[column] = nil }
          }
        }
      }
      Menu("Add Column") {
        ColumnItems(titles: titles, isListed: { view.filters[$0] != nil }) { column in
          self.change { $0.filters[column] = .all }
        }
      }
      .fixedSize()
    } header: {
      VStack(alignment: .leading, spacing: 2) {
        Text("Column filters")
        self.caption("Only these columns have a funnel in the sheet")
      }
    }
  }

  private func caption(_ text: LocalizedStringKey) -> some View {
    Text(text)
      .font(.caption)
      .fontWeight(.regular)
      .foregroundStyle(.secondary)
      .textCase(nil)
  }

  private func removeButton(_ title: String, _ action: @escaping () -> Void) -> some View {
    Button("Remove \(title)", systemImage: "minus.circle", action: action)
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
  }

  // MARK: - Uses

  @ViewBuilder
  private var usersSection: some View {
    if let users = self.users, !users.isEmpty {
      Section {
        ForEach(users.prefix(SheetViewEditor.maxUserCount), id: \.self) { user in
          Button {
            self.select(user.sheet, user.area)
          } label: {
            Text(verbatim: self.title(of: user))
              .lineLimit(1)
          }
          .buttonStyle(.borderless)
        }
        if users.count > SheetViewEditor.maxUserCount {
          Text("and \(users.count - SheetViewEditor.maxUserCount) more")
            .foregroundStyle(.secondary)
        }
      } header: {
        VStack(alignment: .leading, spacing: 2) {
          Text("Used in")
          self.caption("Cells with formulas that use the rows of this view")
        }
      }
    }
  }

  private func title(of user: ViewUser) -> String {
    let name = user.area.columns.count == 1 && user.area.rows.count == 1 ?
      user.area.first.description : user.area.description
    return user.sheet == self.sheet.id ? name :
      "\(self.model.workbook[sheet: user.sheet]?.name ?? "").\(name)"
  }

  // MARK: - Row invariant

  private func invariantSection(_ invariant: RowInvariant) -> some View {
    let titles = self.titles
    return Section {
      if invariant.isOn {
        ReorderableRows(count: invariant.columns.count) { source, target in
          self.changeInvariant {
            $0.columns.insert($0.columns.remove(at: source), at: target)
          }
        } row: { index in
          let title = titles.title(of: invariant.columns[index])
          HStack {
            Text(verbatim: title)
              .foregroundStyle(invariant.columns[index].isDeleted ? .red : .primary)
              .lineLimit(1)
            Spacer()
            self.removeButton(title) {
              self.changeInvariant { $0.columns.remove(at: index) }
            }
          }
        }
        Menu("Add Argument") {
          ColumnItems(titles: titles, isListed: {
            invariant.columns.contains(.column($0))
          }) { column in
            self.changeInvariant { $0.columns.append(.column(column)) }
          }
        }
        .fixedSize()
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Text("Procedure that is true for the visible rows")
              .font(.caption)
              .foregroundStyle(.secondary)
            Spacer()
            Picker("Syntax", selection: Binding { invariant.syntax } set: { syntax in
              self.changeInvariant { $0.syntax = syntax }
            }) {
              Text(verbatim: "CS").tag(CSSyntax.cs)
              Text(verbatim: "LispKit").tag(CSSyntax.lispkit)
            }
            .labelsHidden()
            .fixedSize()
          }
          self.expression(invariant)
          self.status(invariant)
        }
      }
    } header: {
      VStack(alignment: .leading, spacing: 2) {
        HStack {
          Text("Row invariant")
          Spacer()
          Toggle("Apply the row invariant", isOn: Binding { invariant.isOn } set: { isOn in
            self.changeInvariant { $0.isOn = isOn }
          })
          .labelsHidden()
          .toggleStyle(.switch)
          .controlSize(.small)
        }
        if invariant.isOn {
          self.caption("Columns passed as arguments, by position")
        }
      }
    }
  }

  private func setPredicate(_ predicate: String) {
    self.changeInvariant(step: [AnyHashable("predicate"), AnyHashable(self.view.id)]) {
      $0.predicate = predicate
    }
  }

  #if os(macOS)
  private func expression(_ invariant: RowInvariant) -> some View {
    CodeEditor(text: invariant.predicate, options: SchemeEngine.options(invariant.syntax),
               isEditable: self.isEditable, state: self.editorState,
               isReady: CodeAnalyzer.shared.isReady, undoManager: self.model.undoManager,
               hasLineNumbers: false, change: { self.setPredicate($0) }, commit: {},
               focused: self.focused)
      .frame(height: 90)
      .clipShape(.rect(cornerRadius: 5))
      .overlay {
        RoundedRectangle(cornerRadius: 5)
          .stroke(.separator)
      }
      .task {
        await CodeAnalyzer.shared.start()
      }
  }
  #else
  private func expression(_ invariant: RowInvariant) -> some View {
    // The editor has to read the current text (see `TableFields`)
    TextEditor(text: Binding { self.current.rowInvariant?.predicate ?? "" } set: {
      self.setPredicate($0)
    })
    .font(.body.monospaced())
    .autocorrectionDisabled()
    .textInputAutocapitalization(.never)
    // This keyboard types no typographic quotes
    .keyboardType(.asciiCapable)
    .frame(minHeight: 80)
    .accessibilityLabel("Row invariant")
  }
  #endif

  /// Tells whether the expression can be applied, and what it shows.
  @ViewBuilder
  private func status(_ invariant: RowInvariant) -> some View {
    let state = self.state
    Group {
      if invariant.isEmpty {
        Text("An expression that evaluates to a procedure, e.g. large-order?")
          .foregroundStyle(.secondary)
      } else if let error = state.error {
        Text(verbatim: error)
          .foregroundStyle(.red)
          .textSelection(.enabled)
      } else if let rows = state.rows {
        let count = rows.count - state.hidden.count
        Text(self.view.filters.values.contains(where: \.isActive) ?
               "True for \(count) of \(rows.count) rows, together with the column filters" :
               "True for \(count) of \(rows.count) rows")
          .foregroundStyle(.secondary)
        if let failure = state.failure, state.failedCount > 0 {
          Text(state.failedCount == 1 ?
                 "Error in row \(String(failure.row + 1)): \(failure.message)" : """
                 \(state.failedCount) rows with errors, e.g. row \(String(failure.row + 1)): \
                 \(failure.message)
                 """)
            .foregroundStyle(.orange)
            .textSelection(.enabled)
        }
      }
    }
    .font(.caption)
  }
}

nonisolated extension RowInvariant.Argument {
  var isDeleted: Bool {
    if case .deleted = self {
      return true
    }
    return false
  }
}

///
/// What the user knows the columns of a sheet by: their headers and letters
///
struct ColumnTitles {
  let model: WorkbookModel
  let sheet: SheetSnapshot

  func title(of column: Int) -> String {
    let header = self.model.activeViews[self.sheet.id]?.state.header
    return self.sheet.value.columnTitle(column, header: header) {
      self.model.state(of: $0, sheet: self.sheet.id)
    }
  }

  func title(of argument: RowInvariant.Argument) -> String {
    switch argument {
      case .column(let column):
        return self.title(of: column)
      case .deleted(let name):
        return String(localized: "\(name) (deleted)")
    }
  }

  /// The columns with content
  var columns: [Int] {
    var columns: Set<Int> = []
    for (pos, cell) in self.sheet.cells where cell.content != nil {
      columns.insert(pos.column)
    }
    return columns.sorted()
  }
}

///
/// The items of a menu for adding a column. They are found only when the menu opens, since this
/// takes time for a large sheet.
///
private struct ColumnItems: View {
  let titles: ColumnTitles
  let isListed: (Int) -> Bool
  let add: (Int) -> Void

  var body: some View {
    let columns = self.titles.columns.filter { !self.isListed($0) }
    ForEach(columns, id: \.self) { column in
      Button {
        self.add(column)
      } label: {
        Text(verbatim: self.titles.title(of: column))
      }
    }
    if columns.isEmpty {
      Text("There are no other columns")
    }
  }
}

///
/// Rows that the user can drag into another order by a handle at the start. A form on macOS does
/// not support this by itself.
///
struct ReorderableRows<Row: View>: View {
  let count: Int
  /// Called with the old and the new index of a row
  let move: (Int, Int) -> Void
  @ViewBuilder let row: (Int) -> Row

  /// The dragged row, and how far it is from its place. It is nil again if the drag is cancelled.
  @GestureState private var drag: (index: Int, offset: CGFloat)? = nil

  #if os(macOS)
  private static var defaultRowHeight: CGFloat { 26 }
  #else
  private static var defaultRowHeight: CGFloat { 40 }
  #endif

  /// All rows have the same height
  private let rowHeight: CGFloat

  init(count: Int,
       rowHeight: CGFloat? = nil,
       move: @escaping (Int, Int) -> Void,
       @ViewBuilder row: @escaping (Int) -> Row) {
    self.count = count
    self.rowHeight = rowHeight ?? Self.defaultRowHeight
    self.move = move
    self.row = row
  }

  var body: some View {
    if self.count > 0 {
      VStack(spacing: 0) {
        ForEach(0..<self.count, id: \.self) { index in
          HStack {
            self.handle(index)
            self.row(index)
          }
          .frame(height: self.rowHeight)
          .offset(y: self.offset(of: index))
          .zIndex(self.drag?.index == index ? 1 : 0)
        }
      }
    }
  }

  private func target(of index: Int, _ offset: CGFloat) -> Int {
    return max(0, min(self.count - 1, index + Int((offset / self.rowHeight).rounded())))
  }

  /// The other rows make room for the dragged one.
  private func offset(of index: Int) -> CGFloat {
    guard let drag = self.drag else {
      return 0
    }
    let target = self.target(of: drag.index, drag.offset)
    if index == drag.index {
      return drag.offset
    } else if drag.index < index && index <= target {
      return -self.rowHeight
    } else if target <= index && index < drag.index {
      return self.rowHeight
    }
    return 0
  }

  private func handle(_ index: Int) -> some View {
    Image(systemName: "line.3.horizontal")
      .foregroundStyle(.tertiary)
      .frame(width: 24, height: self.rowHeight)
      .contentShape(Rectangle())
      // The handle moves with the row
      .highPriorityGesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
        .updating(self.$drag) { value, drag, _ in
          drag = (index, value.translation.height)
        }
        .onEnded { value in
          let target = self.target(of: index, value.translation.height)
          if target != index {
            self.move(index, target)
          }
        })
      .accessibilityLabel("Order")
      .accessibilityActions {
        if index > 0 {
          Button("Move Up") {
            self.move(index, index - 1)
          }
        }
        if index < self.count - 1 {
          Button("Move Down") {
            self.move(index, index + 1)
          }
        }
      }
  }
}
