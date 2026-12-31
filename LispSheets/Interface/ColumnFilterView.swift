//
//  ColumnFilterView.swift
//  LispSheets
//

import SwiftUI

///
/// The funnel in the name of a column that can be filtered. A click opens the panel of the column.
///
struct FunnelButton: View {
  let model: WorkbookModel
  let sheet: SheetSnapshot
  let column: Int
  /// Does the filter leave out something?
  let isActive: Bool
  let isEditable: Bool
  @Binding var isOpen: Bool

  static let size: CGFloat = 20

  var body: some View {
    Button {
      self.isOpen.toggle()
    } label: {
      Image(systemName: self.isActive ? "line.3.horizontal.decrease.circle.fill" :
              "line.3.horizontal.decrease.circle")
        .font(.callout)
        .frame(width: FunnelButton.size, height: FunnelButton.size)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .foregroundStyle(self.isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
    .disabled(!self.isEditable)
    .help("Filter the rows by this column")
    .accessibilityLabel("Filter by Column \(CellPosition.columnName(self.column))")
    .popover(isPresented: self.$isOpen, arrowEdge: .bottom) {
      ColumnFilterView(model: self.model, sheet: self.sheet, column: self.column)
    }
    .onDisappear {
      // The panel disappears with the name of the column, e.g. when the user scrolls
      if self.isOpen {
        self.isOpen = false
      }
    }
  }
}

///
/// The panel for the filter of a column in the active view: either a list of the values, or a
/// condition
///
struct ColumnFilterView: View {
  let model: WorkbookModel
  let sheet: SheetSnapshot
  let column: Int

  @State private var usesCondition: Bool
  @State private var comparison: FilterCondition.Comparison
  @State private var inputs: [String]
  /// Nil until the values are found
  @State private var entries: [WorkbookModel.FilterEntry]? = nil
  @State private var searchText = ""
  @State private var error: String? = nil

  init(model: WorkbookModel, sheet: SheetSnapshot, column: Int) {
    self.model = model
    self.sheet = sheet
    self.column = column
    var condition: FilterCondition? = nil
    if case .condition(let current) = model.activeView(ofSheet: sheet.id)?.filters[column] {
      condition = current
    }
    self._usesCondition = State(initialValue: condition != nil)
    self._comparison = State(initialValue: condition?.comparison ?? .equal)
    let inputs = condition?.operands.map(\.input) ?? []
    self._inputs = State(initialValue: inputs + Array(repeating: "", count: 2 - inputs.count))
  }

  private var filter: ColumnFilter {
    return self.model.activeView(ofSheet: self.sheet.id)?.filters[self.column] ?? .all
  }

  private func set(_ filter: ColumnFilter, step: AnyHashable? = nil) {
    guard let view = self.model.activeView(ofSheet: self.sheet.id), self.filter != filter else {
      return
    }
    do {
      try self.model.setFilter(filter, ofColumn: self.column, view: view.id,
                               sheet: self.sheet.id, step: step)
      self.error = nil
    } catch {
      self.error = error.localizedDescription
    }
  }

  private var tab: Binding<Bool> {
    return Binding { self.usesCondition } set: { usesCondition in
      guard usesCondition != self.usesCondition else {
        return
      }
      self.usesCondition = usesCondition
      if usesCondition {
        self.applyCondition()
      } else if case .condition = self.filter {
        self.set(.all)
      }
    }
  }

  var body: some View {
    #if os(macOS)
    TabView(selection: self.tab) {
      Tab(value: false) {
        self.page(self.values)
      } label: {
        Text("Values")
      }
      Tab(value: true) {
        self.page(self.condition)
      } label: {
        Text("Condition")
      }
    }
    .padding()
    // The panel would jump if its size depended on the tab
    .frame(width: 300, height: 400)
    .task {
      await self.findEntries()
    }
    #else
    // A `TabView` would have its tabs at the bottom
    VStack(spacing: 10) {
      Picker("Filter by", selection: self.tab) {
        Text("Values").tag(false)
        Text("Condition").tag(true)
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      if self.usesCondition {
        self.page(self.condition)
      } else {
        self.page(self.values)
      }
    }
    .padding()
    .frame(minWidth: 300, minHeight: 380)
    .presentationDetents([.medium, .large])
    .task {
      await self.findEntries()
    }
    #endif
  }

  private func page(_ content: some View) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(verbatim: ColumnTitles(model: self.model, sheet: self.sheet).title(of: self.column))
        .font(.headline)
        .lineLimit(1)
      content
      if let error = self.error {
        Text(verbatim: error)
          .font(.caption)
          .foregroundStyle(.red)
      }
    }
    #if os(macOS)
    // Inside of the box that belongs to the tabs
    .padding(10)
    #endif
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private func findEntries() async {
    do {
      self.entries = try await self.model.filterEntries(ofColumn: self.column,
                                                        sheet: self.sheet.id)
    } catch {
      self.entries = []
      self.error = error.localizedDescription
    }
  }

  // MARK: - Values

  /// The entries that the search field leaves over
  private var found: [WorkbookModel.FilterEntry] {
    let entries = self.entries ?? []
    return self.searchText.isEmpty ? entries : entries.filter {
      $0.label.localizedCaseInsensitiveContains(self.searchText)
    }
  }

  private var values: some View {
    let found = self.found
    return VStack(alignment: .leading, spacing: 8) {
      TextField("Search", text: self.$searchText)
        .textFieldStyle(.roundedBorder)
      HStack {
        Button("All") {
          self.set(self.searchText.isEmpty ? .all : self.setting(found, true))
        }
        Button("None") {
          self.set(self.searchText.isEmpty ? .only([]) : self.setting(found, false))
        }
      }
      .buttonStyle(.borderless)
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 4) {
          ForEach(found) { entry in
            Toggle(isOn: Binding { self.filter.shows(entry.value) } set: { isOn in
              self.set(self.setting([entry], isOn))
            }) {
              HStack {
                Text(verbatim: entry.label)
                  .lineLimit(1)
                Spacer()
                Text(entry.count.formatted())
                  .foregroundStyle(.secondary)
                  .monospacedDigit()
              }
            }
            #if os(macOS)
            .toggleStyle(.checkbox)
            #endif
          }
        }
        .padding(.trailing, 10)
      }
      .overlay {
        if self.entries == nil {
          ProgressView()
            .controlSize(.small)
        } else if found.isEmpty {
          Text("No values")
            .foregroundStyle(.secondary)
        }
      }
      if self.entries?.count == WorkbookModel.maxFilterEntries {
        Text("Only the first \(WorkbookModel.maxFilterEntries) values are listed.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
  }

  /// Returns the filter after the user has checked or unchecked some values. Whether it shows or
  /// hides new values stays as it is.
  private func setting(_ entries: [WorkbookModel.FilterEntry], _ isOn: Bool) -> ColumnFilter {
    let changed = Set(entries.map(\.value))
    if case .only(let values) = self.filter {
      return .only(isOn ? values.union(changed) : values.subtracting(changed))
    }
    var hidden: Set<FilterValue> = []
    if case .except(let values) = self.filter {
      hidden = values
    }
    return .except(isOn ? hidden.subtracting(changed) : hidden.union(changed))
  }

  // MARK: - Condition

  private var isValid: Bool {
    return FilterCondition(self.comparison, inputs: self.inputs) != nil
  }

  private var condition: some View {
    VStack(alignment: .leading, spacing: 8) {
      Picker("Condition", selection: Binding { self.comparison } set: {
        self.comparison = $0
        self.applyCondition()
      }) {
        ForEach(FilterCondition.Comparison.groups, id: \.self) { group in
          Section {
            ForEach(group, id: \.self) { comparison in
              Text(comparison.title).tag(comparison)
            }
          }
        }
      }
      .labelsHidden()
      .buttonSizing(.flexible)
      ForEach(0..<self.comparison.operandCount, id: \.self) { index in
        TextField(self.comparison.isAboutText ? "Text" : "Number or date",
                  text: Binding { self.inputs[index] } set: {
          self.inputs[index] = $0
          self.applyCondition()
        })
        .textFieldStyle(.roundedBorder)
        .autocorrectionDisabled()
      }
      if !self.isValid &&
          !self.inputs.prefix(self.comparison.operandCount).contains(where: \.isEmpty) {
        Text("Enter a number or a date, e.g. 2026-12-31.")
          .font(.caption)
          .foregroundStyle(.red)
      }
    }
  }

  /// Uses the condition as soon as it makes sense.
  private func applyCondition() {
    // A text field can set its text again when it disappears with its tab
    if self.usesCondition,
       let condition = FilterCondition(self.comparison, inputs: self.inputs) {
      self.set(.condition(condition),
               step: [AnyHashable("condition"), AnyHashable(self.column)])
    }
  }
}

nonisolated extension FilterValue {
  /// What the user can type for the operand of a condition
  var input: String {
    switch self {
      case .number(let number):
        return number.rounded() == number && abs(number) < 1e15 ? String(Int(number)) :
          String(number)
      case .date(let date):
        return date.text
      case .text(let text):
        return text
      case .boolean, .other, .error, .blank:
        return ""
    }
  }
}

extension FilterCondition.Comparison {

  static let groups: [[FilterCondition.Comparison]] = [
    [.equal, .notEqual, .greater, .less, .between],
    [.isText, .isNotText, .contains, .doesNotContain, .startsWith, .endsWith],
    [.isBlank, .isNotBlank]
  ]

  var title: LocalizedStringKey {
    switch self {
      case .equal:
        return "Equal to"
      case .notEqual:
        return "Not equal to"
      case .greater:
        return "Greater than"
      case .less:
        return "Less than"
      case .between:
        return "Between"
      case .isText:
        return "Text is"
      case .isNotText:
        return "Text is not"
      case .contains:
        return "Text contains"
      case .doesNotContain:
        return "Text does not contain"
      case .startsWith:
        return "Text starts with"
      case .endsWith:
        return "Text ends with"
      case .isBlank:
        return "Is blank"
      case .isNotBlank:
        return "Is not blank"
    }
  }
}
