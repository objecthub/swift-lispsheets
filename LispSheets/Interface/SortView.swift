//
//  SortView.swift
//  LispSheets
//

import SwiftUI

///
/// The commands of a context menu that sort rows by the values in a column
///
struct SortMenu: View {

  enum Command {
    case sort(SortArea, SortColumn)
    /// Asks for the columns. The selection is nil if only the whole sheet can be sorted.
    case choose(column: Int, selection: StyleArea?)
  }

  let column: Int
  let selection: StyleArea?

  /// Returns what can be sorted: the rows of the sheet, and the selection if there is one. This is
  /// called only when the menu opens, since finding the rows can take time.
  let areas: (StyleArea?) -> [SortArea]
  let perform: (Command) -> Void

  var body: some View {
    let areas = self.areas(self.selection)
    Menu("Sort", systemImage: "arrow.up.arrow.down") {
      ForEach(areas, id: \.self) { area in
        Button("Sort \(area.title), A to Z") {
          self.perform(.sort(area, SortColumn(column: self.column)))
        }
        Button("Sort \(area.title), Z to A") {
          self.perform(.sort(area, SortColumn(column: self.column, isDescending: true)))
        }
        Divider()
      }
      Button("Sort by Several Columns…") {
        self.perform(.choose(column: self.column, selection: self.selection))
      }
    }
    .disabled(areas.isEmpty)
  }
}

///
/// Asks for the columns by which rows are sorted
///
struct SortView: View {

  /// What the user wants to sort
  struct Request: Identifiable {
    let id = UUID()
    let sheet: SheetID
    /// The column whose menu was opened
    let column: Int
    let selection: StyleArea?
  }

  /// A row of the list. The first one is the most important.
  private struct Level: Identifiable {
    let id = UUID()
    var column: SortColumn
  }

  let model: WorkbookModel
  let request: Request
  let sort: (SortArea, [SortColumn]) -> Void

  @State private var levels: [Level]
  @State private var sortsSelection: Bool
  /// Nil until the user decides
  @State private var hasHeader: Bool? = nil
  @Environment(\.dismiss) private var dismiss

  /// `columns` are the ones of the last time. They are offered again if the column whose menu was
  /// opened is one of them.
  init(model: WorkbookModel,
       request: Request,
       columns: [SortColumn],
       sort: @escaping (SortArea, [SortColumn]) -> Void) {
    self.model = model
    self.request = request
    self.sort = sort
    let columns = columns.contains { $0.column == request.column } ? columns :
      [SortColumn(column: request.column)]
    self._levels = State(initialValue: columns.map { Level(column: $0) })
    self._sortsSelection = State(initialValue: request.selection != nil)
  }

  private var area: SortArea? {
    let selection = self.sortsSelection ? self.request.selection : nil
    return self.model.sortArea(in: selection ?? StyleArea(columns: nil, rows: nil),
                               ofSheet: self.request.sheet, hasHeader: self.hasHeader)
  }

  /// The columns by which the rows can be sorted: those with content, and the chosen ones
  private func columns(_ area: SortArea?) -> [Int] {
    guard let area, let sheet = self.model.snapshot(ofSheet: self.request.sheet) else {
      return self.levels.map(\.column.column)
    }
    var columns: Set<Int> = area.columns?.contains(self.request.column) ?? true ?
      [self.request.column] : []
    for (pos, cell) in sheet.cells
        where cell.content != nil && area.rows.contains(pos.row) &&
          area.columns?.contains(pos.column) ?? true {
      columns.insert(pos.column)
    }
    return columns.sorted()
  }

  /// The name of a column, together with what its header shows
  private func name(_ column: Int, _ area: SortArea?) -> String {
    let name = CellPosition.columnName(column)
    let frozenRows = self.model.snapshot(ofSheet: self.request.sheet)?.layout.frozenRows ?? 0
    let header = area?.header ?? (frozenRows > 0 ? frozenRows - 1 : nil)
    let text = header.flatMap {
      self.model.state(of: CellPosition(column: column, row: $0), sheet: self.request.sheet)?.text
    } ?? ""
    return text.isEmpty ? "Column \(name)" : "\(text.prefix(40)) (\(name))"
  }

  var body: some View {
    let area = self.area
    let columns = self.columns(area)
    NavigationStack {
      List {
        Section("Sort by") {
          ForEach(self.$levels) { $level in
            self.row($level, area, columns)
          }
          .onMove { source, target in
            self.levels.move(fromOffsets: source, toOffset: target)
          }
          Button("Add Column", systemImage: "plus") {
            if let column = self.unused(columns).first {
              self.levels.append(Level(column: SortColumn(column: column)))
            }
          }
          .disabled(self.unused(columns).isEmpty)
        }
        Section {
          if let selection = self.request.selection {
            Picker("Cells", selection: self.$sortsSelection) {
              Text("Whole Sheet")
                .tag(false)
              Text("Selection \(GridSelection(selection).name)")
                .tag(true)
            }
          }
          if !(area?.isBelowFrozenRows ?? false) {
            Toggle("First row is a header", isOn: Binding {
              self.hasHeader ?? (area?.header != nil)
            } set: {
              self.hasHeader = $0
            })
          }
        } footer: {
          Text(area.map { "\($0.title) will be sorted." } ?? "There are no rows to sort.")
            .foregroundStyle(.secondary)
        }
      }
      .navigationTitle("Sort")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            self.dismiss()
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Sort") {
            if let area {
              self.sort(area, self.levels.map(\.column))
              self.dismiss()
            }
          }
          .disabled(area == nil || self.levels.isEmpty)
        }
      }
      .onChange(of: self.sortsSelection) {
        // The header can be another row, and the selection may not have all columns
        self.hasHeader = nil
        let columns = self.columns(self.area)
        self.levels.removeAll { !columns.contains($0.column.column) }
        if self.levels.isEmpty, let first = columns.first {
          self.levels = [Level(column: SortColumn(column: first))]
        }
      }
      .onAppear {
        self.levels.removeAll { !columns.contains($0.column.column) }
      }
    }
    #if os(macOS)
    .frame(width: 440, height: 360)
    #else
    .presentationDetents([.medium, .large])
    #endif
  }

  /// The columns that can still be added
  private func unused(_ columns: [Int]) -> [Int] {
    return columns.filter { column in !self.levels.contains { $0.column.column == column } }
  }

  private func row(_ level: Binding<Level>, _ area: SortArea?, _ columns: [Int]) -> some View {
    let column = level.wrappedValue.column.column
    return HStack {
      #if os(macOS)
      Image(systemName: "line.3.horizontal")
        .foregroundStyle(.tertiary)
        .accessibilityHidden(true)
      #endif
      Picker("Column", selection: level.column.column) {
        ForEach(([column] + self.unused(columns)).sorted(), id: \.self) { column in
          Text(self.name(column, area))
            .tag(column)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Picker("Order", selection: level.column.isDescending) {
        Text("A to Z")
          .tag(false)
        Text("Z to A")
          .tag(true)
      }
      .fixedSize()
      Button("Remove", systemImage: "minus.circle") {
        self.levels.removeAll { $0.id == level.wrappedValue.id }
      }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .disabled(self.levels.count == 1)
    }
    .labelsHidden()
    .pickerStyle(.menu)
  }
}
