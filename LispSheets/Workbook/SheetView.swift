//
//  SheetView.swift
//  LispSheets
//

import Foundation
import LispKit
@preconcurrency import LispKitCS

nonisolated struct ViewID: WorkbookIdentifier {
  static let prefix = "v"
  let name: String

  init(uncheckedName: String) {
    self.name = uncheckedName
  }
}

///
/// A view of a sheet: it defines which rows and columns are shown. This is only the definition; the
/// engine finds the rows that the filters leave over (see `EngineView`).
///
nonisolated struct SheetView: Identifiable, Hashable, Sendable {
  let id: ViewID

  /// Unique in its sheet
  var name: String

  /// The rows that the view is about; nil for all below the header
  var rows: ClosedRange<Int>? = nil

  /// Nil if there never was one
  var rowInvariant: RowInvariant? = nil

  /// The filters by column. These columns have a funnel in the sheet.
  var filters: [Int: ColumnFilter] = [:]

  /// What the user has hidden in this view, instead of what is hidden in the sheet
  var hiddenColumns = IndexRanges()
  var hiddenRows = IndexRanges()

  var unknown = UnknownFields()

  init(id: ViewID = ViewID(), name: String) {
    self.id = id
    self.name = name
  }

  /// Returns a copy with a new identifier.
  func copy(named name: String) -> SheetView {
    var copy = SheetView(name: name)
    copy.rows = self.rows
    copy.rowInvariant = self.rowInvariant
    copy.filters = self.filters
    copy.hiddenColumns = self.hiddenColumns
    copy.hiddenRows = self.hiddenRows
    copy.unknown = self.unknown
    return copy
  }

  /// The row invariant if it is on and not empty
  var activeInvariant: RowInvariant? {
    return self.rowInvariant.flatMap { $0.isOn && !$0.isEmpty ? $0 : nil }
  }

  /// The columns with filters, and the arguments of the row invariant if it is on
  var usedColumns: Set<Int> {
    return Set(self.filters.keys).union(self.activeInvariant?.columnIndices ?? [])
  }

  /// What is wrong with the definition, even if there is no expression yet
  var definitionError: String? {
    guard let invariant = self.rowInvariant, invariant.isOn,
          let name = invariant.deletedColumn else {
      return nil
    }
    return String(localized: "The column “\(name)” was deleted. Remove it from the arguments.")
  }

  /// Does showing the view run code of the workbook?
  var runsCode: Bool {
    return self.activeInvariant != nil
  }
}

///
/// An expression whose value is a procedure that is true for the rows that a view shows. It gets
/// the values of some columns by position.
///
nonisolated struct RowInvariant: Hashable, Sendable {

  nonisolated enum Argument: Hashable, Sendable {
    case column(Int)
    /// A column that was deleted, with what it was called. The row invariant is not applied until
    /// the user removes it.
    case deleted(String)
  }

  /// The rest is kept while it is off.
  var isOn = false
  var columns: [Argument] = []
  /// For example `large-order?` or `amount => amount >= G1`
  var predicate = ""
  var syntax = CSSyntax.cs
  var unknown = UnknownFields()

  /// Is there no expression?
  var isEmpty: Bool {
    return self.predicate.allSatisfy(\.isWhitespace)
  }

  /// What the first deleted column was called
  var deletedColumn: String? {
    for case .deleted(let name) in self.columns {
      return name
    }
    return nil
  }
}

// MARK: - Column filters

///
/// What a cell contains as far as column filters are concerned. Two cells with an equal value are
/// the same entry in the list of values.
///
nonisolated enum FilterValue: Hashable, Sendable {
  case number(Double)
  /// The day, without a time
  case date(CellDate)
  /// Without differences between upper and lower case
  case text(String)
  case boolean(Bool)
  /// Values without an order, e.g. lists and images
  case other
  case error
  case blank

  init(_ value: Expr) {
    switch SortKey(value) {
      case .number(let number):
        self = (try? number.asDouble(coerce: true)).map { FilterValue(number: $0) } ?? .other
      case .date:
        guard case .object(let object) = value,
              let date = (object as? NativeDateTime).flatMap({ CellDate($0.value) }) else {
          self = .other
          return
        }
        self = FilterValue(day: date)
      case .text(let text):
        self = FilterValue(text: text)
      case .boolean(let value):
        self = .boolean(value)
      case .other:
        self = .other
      case .error:
        self = .error
      case .empty:
        self = .blank
    }
  }

  /// The value for a text; an empty one is blank.
  init(text: String) {
    self = text.isEmpty ? .blank : .text(text.folding(options: .caseInsensitive, locale: nil))
  }

  init(number: Double) {
    // Both zeros are the same entry
    self = .number(number == 0 ? 0 : number)
  }

  init(day date: CellDate) {
    self = .date(CellDate(year: date.year, month: date.month, day: date.day))
  }

  /// Is the value before `other`? Nil if they are neither two numbers nor two dates.
  private func isLess(than other: FilterValue) -> Bool? {
    switch (self, other) {
      case (.number(let first), .number(let second)):
        return first < second
      case (.date(let first), .date(let second)):
        return (first.year, first.month, first.day) < (second.year, second.month, second.day)
      default:
        return nil
    }
  }

  /// Does the value meet a condition? A value of another type than the operands does not meet a
  /// comparison.
  func meets(_ condition: FilterCondition) -> Bool {
    let first = condition.operands.first ?? .blank
    switch condition.comparison {
      case .equal:
        return self == first
      case .notEqual:
        return self.isLess(than: first) != nil && self != first
      case .greater:
        return first.isLess(than: self) ?? false
      case .less:
        return self.isLess(than: first) ?? false
      case .between:
        guard condition.operands.count > 1, let isBefore = self.isLess(than: first),
              let isAfter = condition.operands[1].isLess(than: self) else {
          return false
        }
        return !isBefore && !isAfter
      case .isBlank:
        return self == .blank
      case .isNotBlank:
        return self != .blank
      default:
        break
    }
    guard case .text(let text) = self, case .text(let other) = first else {
      return false
    }
    switch condition.comparison {
      case .isText:
        return text == other
      case .isNotText:
        return text != other
      case .contains:
        return text.contains(other)
      case .doesNotContain:
        return !text.contains(other)
      case .startsWith:
        return text.hasPrefix(other)
      case .endsWith:
        return text.hasSuffix(other)
      default:
        return false
    }
  }
}

nonisolated struct FilterCondition: Hashable, Sendable {

  nonisolated enum Comparison: CaseIterable, Sendable {
    // Numbers and dates
    case equal
    case notEqual
    case greater
    case less
    /// Both operands are included.
    case between
    // Text
    case isText
    case isNotText
    case contains
    case doesNotContain
    case startsWith
    case endsWith
    // All values
    case isBlank
    case isNotBlank

    var operandCount: Int {
      switch self {
        case .between:
          return 2
        case .isBlank, .isNotBlank:
          return 0
        default:
          return 1
      }
    }

    /// Are the operands text, rather than numbers or dates?
    var isAboutText: Bool {
      switch self {
        case .isText, .isNotText, .contains, .doesNotContain, .startsWith, .endsWith:
          return true
        default:
          return false
      }
    }
  }

  var comparison: Comparison
  var operands: [FilterValue] = []

  /// Creates a condition with what the user has typed, or returns nil if this makes no sense.
  init?(_ comparison: Comparison, inputs: [String]) {
    self.comparison = comparison
    guard inputs.count >= comparison.operandCount else {
      return nil
    }
    for input in inputs.prefix(comparison.operandCount) {
      let value: FilterValue
      if comparison.isAboutText {
        value = FilterValue(text: input)
      } else if case .value(let cell, _) = try? CellContent(input: input) {
        value = cell.withExpr { expr, _ in FilterValue(expr) }
      } else {
        return nil
      }
      switch value {
        case .text where comparison.isAboutText, .number, .date:
          self.operands.append(value)
        default:
          return nil
      }
    }
  }

  init(_ comparison: Comparison, _ operands: FilterValue...) {
    self.comparison = comparison
    self.operands = operands
  }
}

///
/// The filter of a column: a choice of values and a condition. Only one of both is applied. The
/// other one is kept, so that the user can switch between them.
///
nonisolated struct ColumnFilter: Hashable, Sendable {

  nonisolated enum Values: Hashable, Sendable {
    /// Only these values are shown, so new ones are hidden.
    case only(Set<FilterValue>)
    /// All other values are shown, also new ones. If the set is empty, all are.
    case except(Set<FilterValue>)

    func shows(_ value: FilterValue) -> Bool {
      switch self {
        case .only(let values):
          return values.contains(value)
        case .except(let values):
          return !values.contains(value)
      }
    }

    /// Returns the choice after some values were shown or hidden. Whether it shows or hides new
    /// values stays as it is.
    func setting(_ changed: Set<FilterValue>, isShown: Bool) -> Values {
      switch self {
        case .only(let values):
          return .only(isShown ? values.union(changed) : values.subtracting(changed))
        case .except(let values):
          return .except(isShown ? values.subtracting(changed) : values.union(changed))
      }
    }
  }

  var values = Values.except([])
  /// Nil until the user has entered one that makes sense
  var condition: FilterCondition? = nil
  /// Is the condition applied, rather than the choice of values?
  var usesCondition = false
  /// A filter of a newer version of the app, which is kept as it is and shows all rows
  var unavailable: UnknownFields? = nil

  static let all = ColumnFilter()

  static func only(_ values: Set<FilterValue>) -> ColumnFilter {
    return ColumnFilter(values: .only(values))
  }

  static func except(_ values: Set<FilterValue>) -> ColumnFilter {
    return ColumnFilter(values: .except(values))
  }

  static func condition(_ condition: FilterCondition) -> ColumnFilter {
    return ColumnFilter(condition: condition, usesCondition: true)
  }

  /// The filter without what is not applied
  var applied: ColumnFilter {
    if self.unavailable != nil {
      return .all
    } else if self.usesCondition {
      return self.condition.map { .condition($0) } ?? .all
    }
    return ColumnFilter(values: self.values)
  }

  func shows(_ value: FilterValue) -> Bool {
    if self.unavailable != nil {
      return true
    } else if self.usesCondition {
      return self.condition.map { value.meets($0) } ?? true
    }
    return self.values.shows(value)
  }

  /// Can the filter leave something out?
  var isActive: Bool {
    return self.applied != .all
  }
}

// MARK: - Changes of the sheet

nonisolated extension SheetView {

  /// Follows inserted and deleted rows and columns. `name` returns what a deleted column was
  /// called. References in the expression are not changed here, since finding them needs the
  /// interpreter.
  mutating func apply(_ change: CSSheetChange, columnName name: (Int) -> String) {
    if change.affectsRows {
      self.rows = self.rows.flatMap { change.adjusted($0) }
      self.hiddenRows = self.hiddenRows.moved(by: change)
      return
    }
    self.hiddenColumns = self.hiddenColumns.moved(by: change)
    self.filters = change.moved(self.filters)
    if let columns = self.rowInvariant?.columns {
      self.rowInvariant?.columns = columns.map { argument in
        guard case .column(let column) = argument else {
          return argument
        }
        return change.adjusted(column).map { .column($0) } ?? .deleted(name(column))
      }
    }
  }

  /// Follows moved rows and columns.
  mutating func apply(_ move: IndexMove) {
    if !move.isColumns {
      self.rows = self.rows.map { move.moved($0) }
      self.hiddenRows = move.moved(self.hiddenRows)
      return
    }
    self.hiddenColumns = move.moved(self.hiddenColumns)
    self.filters = move.moved(self.filters)
    if let columns = self.rowInvariant?.columns {
      self.rowInvariant?.columns = columns.map { argument in
        if case .column(let column) = argument {
          return .column(move.moved(column))
        }
        return argument
      }
    }
  }
}

nonisolated extension WorkbookSheet {

  func view(_ id: ViewID) -> SheetView? {
    return self.views.first { $0.id == id }
  }

  /// The layout with the columns and rows that are hidden in a view instead of those of the sheet
  func layout(of view: SheetView) -> SheetLayout {
    var layout = self.layout
    layout.hiddenColumns = view.hiddenColumns
    layout.hiddenRows = view.hiddenRows
    // For example, the visible ones were deleted
    layout.showSomething()
    return layout
  }

  /// Returns what the user knows a column by: the header with the letter, e.g. "Product (C)", or
  /// "Column C" without a header. `state` returns what a cell shows.
  func columnTitle(_ column: Int, header: Int?, state: (CellPosition) -> CellState?) -> String {
    let letter = CellPosition.columnName(column)
    let text = self.headerText(column, header: header, state: state)
    return text.isEmpty ? "Column \(letter)" : "\(text) (\(letter))"
  }

  private func headerText(_ column: Int,
                          header: Int?,
                          state: (CellPosition) -> CellState?) -> String {
    let row = header ?? (self.layout.frozenRows > 0 ? self.layout.frozenRows - 1 : nil)
    return String((row.flatMap { state(CellPosition(column: column, row: $0))?.text } ?? "")
                    .prefix(20))
  }

  /// Returns the rows that a view is about, and the header if there is one. `rows` limits them, and
  /// `usedColumns` are the columns whose values the view uses.
  func dataRows(in rows: ClosedRange<Int>?,
                usedColumns: Set<Int>,
                state: (CellPosition) -> CellState?) -> (header: Int?, rows: ClosedRange<Int>)? {
    let found = self.dataRows(in: StyleArea(columns: nil, rows: rows), state: state)
    if let rows = found?.rows, found?.header == nil, self.layout.frozenRows == 0,
       rows.count > 1, usedColumns.contains(where: {
         self.isHeader(rows.lowerBound, columns: $0...$0, state: state)
       }) {
      // Beside the header, there can be something else, e.g. a limit for the row invariant
      return (rows.lowerBound, (rows.lowerBound + 1)...rows.upperBound)
    }
    return found
  }

  /// Returns the names of columns before they are deleted. Only the content of the document is
  /// known here, so a header that a formula computes is not found.
  func namesForDeletion() -> (Int) -> String {
    let state = { (pos: CellPosition) -> CellState? in
      guard case .value(let value, _) = self.cells[pos]?.content else {
        return nil
      }
      return CellState(value)
    }
    return { column in
      let header = self.dataRows(in: nil, usedColumns: [column], state: state)?.header
      let text = self.headerText(column, header: header, state: state)
      return text.isEmpty ? "Column \(CellPosition.columnName(column))" : text
    }
  }
}

nonisolated extension Workbook {

  /// Changes the expressions of row invariants.
  mutating func setPredicates(_ sources: [SheetID: [ViewID: String]]) {
    for index in self.sheets.indices {
      for (id, source) in sources[self.sheets[index].id] ?? [:] {
        if let position = self.sheets[index].views.firstIndex(where: { $0.id == id }) {
          self.sheets[index].views[position].rowInvariant?.predicate = source
        }
      }
    }
  }
}
