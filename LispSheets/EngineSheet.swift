//
//  EngineSheet.swift
//  LispSheets
//

import Foundation
import LispKit
import LispKitCS
import TabularData

///
/// The cells whose formulas are being computed; each one is needed by the one before. Code that goes
/// on after an error, such as `range-find`, sees here that it is part of a circular reference.
/// LispKitCS only tells this with an error.
///
nonisolated struct FormulaStack {
  private var cells: [(sheet: SheetID, position: CellPosition, isCircular: Bool)] = []

  /// Does a formula that the innermost one needs, directly or indirectly, need its result?
  var isCircular: Bool {
    return self.cells.last?.isCircular ?? false
  }

  /// Has to be called when a formula is computed because the innermost one needs it. If it is already
  /// being computed, LispKitCS throws an error instead.
  mutating func begin(_ pos: CellPosition, of sheet: SheetID) {
    if let start = self.index(of: pos, sheet) {
      for index in start..<self.cells.count {
        self.cells[index].isCircular = true
      }
    } else {
      self.cells.append((sheet, pos, false))
    }
  }

  mutating func end(_ pos: CellPosition, of sheet: SheetID) {
    if let index = self.index(of: pos, sheet) {
      self.cells.removeSubrange(index...)
    }
  }

  /// Forgets all formulas. An evaluation that was stopped does not end them.
  mutating func removeAll() {
    self.cells.removeAll()
  }

  private func index(of pos: CellPosition, _ sheet: SheetID) -> Int? {
    return self.cells.firstIndex { $0.sheet == sheet && $0.position == pos }
  }
}

///
/// A sheet as the interpreter sees it: a grid of LispKit values and formulas, together with
/// the environment in which its code runs. `EngineWorkbook` creates it from the sheet of the
/// document and keeps the two in step.
///
/// The result of a formula stays until something that the formula read changes. Until it is
/// computed again, the formula is pending.
///
nonisolated final class EngineSheet: CSSheet {

  private enum Content {
    /// The value of the document, and what the user typed (see `CellContent`). Code gets copies, so
    /// that it cannot change the document.
    case value(CellValue, input: String?)
    case formula(CSFormula, CSFormulaResult?)
    /// Content that cannot be used, e.g. a formula with a syntax error
    case unavailable(RuntimeError)
  }

  let id: SheetID
  let env: Env
  /// The name, which is also the variable for the sheet in all environments. `EngineWorkbook`
  /// changes it together with this variable.
  var sheetName: String
  private unowned let workbook: EngineWorkbook
  private var contents: [CellPosition: Content] = [:]

  /// What code has asked about views (see `ViewQuery`)
  private var viewQueries: [ViewQuery] = []

  /// The tables in the order of the document
  private(set) var tables: [EngineTable] = []

  /// The cells whose state may differ from what `takeChanges` returned last
  private var changed: Set<CellPosition> = []

  /// The pictures of the images and drawings that formulas have returned
  private let images = NSMapTable<NativeObject, ImmutableBox<CellImage>>(
    keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

  /// The tag of the last garbage collection that marked the cells
  private var markedTag: UInt8 = 0

  init(id: SheetID, name: String, env: Env, workbook: EngineWorkbook) {
    self.id = id
    self.sheetName = name
    self.env = env
    self.workbook = workbook
    super.init()
  }

  private var cs: CSContext {
    return self.workbook.engine.cs
  }

  private func expr(_ value: CellValue) -> Expr {
    return value.expr(in: self.workbook.engine.context)
  }

  // MARK: - CSSheet

  override var name: String {
    return self.sheetName
  }

  override func cell(column: Int, row: Int) throws -> CSCell {
    let pos = CellPosition(column: column, row: row)
    let run = self.workbook.writingRun
    if let run, case .some(.formula(_, let result)) = self.content(at: pos) {
      if result == nil {
        // The formula may read an asset
        try? run.takeOverFiles()
      } else {
        // The result may be outdated
        run.flush()
      }
    }
    switch self.content(at: pos) {
      case .none:
        return .value(.void)
      case .value(let value, _):
        return .value(self.expr(value))
      case .unavailable(let error):
        throw error
      case .formula(let formula, .none):
        // If a table has to be loaded, the evaluation should end soon
        guard !self.workbook.loader.isWaiting else {
          throw self.workbook.loader.waitingError
        }
        if let index = pos.viewQuery {
          self.viewQueries[index].source = self.workbook.source(of: self.viewQueries[index].name,
                                                                in: self)
        }
        run?.beginFormula(at: pos, of: self.id)
        self.workbook.computing.begin(pos, of: self.id)
        return .pending(formula)
      case .formula(_, .some(let result)):
        if let error = result.error {
          throw error
        }
        return .value(result.value ?? .void)
    }
  }

  override var usedArea: CSArea? {
    guard let first = self.contents.keys.first else {
      return nil
    }
    var (c1, c2, r1, r2) = (first.column, first.column, first.row, first.row)
    for pos in self.contents.keys {
      c1 = min(c1, pos.column)
      c2 = max(c2, pos.column)
      r1 = min(r1, pos.row)
      r2 = max(r2, pos.row)
    }
    return CSArea(columns: c1...c2, rows: r1...r2)
  }

  /// Tables that are regions of the sheet are data frames, too, since their columns have types.
  override func table(named name: String) throws -> DataFrame? {
    self.workbook.writingRun?.flush()
    return try self.table(name).map { try self.workbook.loader.frame(of: $0) }
  }

  override var tableNames: [String] {
    return self.tables.map(\.definition.name)
  }

  override func computed(_ result: CSFormulaResult, column: Int, row: Int) {
    let pos = CellPosition(column: column, row: row)
    self.workbook.computing.end(pos, of: self.id)
    guard !self.workbook.loader.isWaiting else {
      // The formula is computed again when the table is loaded
      return
    }
    self.workbook.writingRun?.endFormula(at: pos, of: self.id)
    let result = self.withViewNames(result)
    if let index = pos.viewQuery {
      self.viewQueries[index].result = result
    } else if case .some(.formula(let formula, _)) = self.contents[pos] {
      self.contents[pos] = .formula(formula, result)
      if case .object(let value) = result.value, let object = value as? NativeObject {
        // Code may have changed the object since its picture was made
        self.images.removeObject(forKey: object)
      }
      self.changed.insert(pos)
    }
  }

  /// Results of formulas are only reachable through the sheet. LispKit would clear them if they
  /// were not marked.
  override func mark(in gc: GarbageCollector) {
    // Every environment refers to the sheet, but its cells need to be marked only once
    guard self.markedTag != gc.tag else {
      return
    }
    self.markedTag = gc.tag
    for content in Array(self.contents.values) + self.viewQueries.map(\.content) {
      switch content {
        case .value:
          // No code has access to the value
          break
        case .formula(let formula, let result):
          gc.markLater(formula.expr)
          if let value = result?.value {
            gc.markLater(value)
          }
          if let error = result?.error {
            gc.markLater(.error(error))
          }
        case .unavailable(let error):
          gc.markLater(.error(error))
      }
    }
  }

  // MARK: - Views

  ///
  /// What code has asked about the views of the sheet: which rows one of them shows, or the names
  /// of all. This is the result of a formula that is kept like a cell outside of the sheet. It is
  /// computed when code needs it, stays until something changes that it depends on, and can be a
  /// part of a circular reference.
  ///
  private struct ViewQuery {
    /// The name of the view, or nil for the names of all views. There may be no such view.
    let name: String?
    let formula: CSFormula
    var result: CSFormulaResult? = nil
    /// What the result was computed for
    var source: ViewSource? = nil

    var content: Content {
      return .formula(self.formula, self.result)
    }
  }

  /// What the document and the programs define for a query
  nonisolated enum ViewSource: Hashable {
    case names([String])
    /// Nil if there is no view with the name
    case view(EngineView.Input?)
  }

  private func content(at pos: CellPosition) -> Content? {
    return pos.viewQuery.map { self.viewQueries[$0].content } ?? self.contents[pos]
  }

  /// Returns the position whose value tells which rows a view shows, or for nil the names of all
  /// views.
  func position(ofView name: String?) throws -> CellPosition {
    if let index = self.viewQueries.firstIndex(where: { $0.name == name }) {
      return CellPosition(viewQuery: index)
    }
    let index = self.viewQueries.count
    self.viewQueries.append(ViewQuery(name: name, formula: try self.workbook.viewFormula(index)))
    return CellPosition(viewQuery: index)
  }

  /// Returns the name in a query and what it was started for.
  func viewQuery(_ index: Int) -> (name: String?, source: ViewSource?)? {
    return self.viewQueries.indices.contains(index) ?
      (self.viewQueries[index].name, self.viewQueries[index].source) : nil
  }

  /// Makes the queries pending whose result was computed for something else than `source` returns
  /// for their name. Returns their positions.
  func invalidateViewQueries(_ source: (String?) -> ViewSource) -> Set<CellPosition> {
    let changed = self.viewQueries.indices.filter {
      self.viewQueries[$0].result != nil &&
        self.viewQueries[$0].source != source(self.viewQueries[$0].name)
    }
    for index in changed {
      self.viewQueries[index].result = nil
    }
    return Set(changed.map { CellPosition(viewQuery: $0) })
  }

  /// Circular references contain the positions of queries, which the user does not know.
  private func withViewNames(_ result: CSFormulaResult) -> CSFormulaResult {
    guard let error = result.error, error.message.hasPrefix("circular reference: ") else {
      return result
    }
    var message = error.message
    for sheet in self.workbook.sheets {
      for (index, query) in sheet.viewQueries.enumerated().reversed() {
        message.replace(CellPosition(viewQuery: index).description, with: query.name ?? "views")
      }
    }
    guard message != error.message else {
      return result
    }
    return CSFormulaResult(value: nil, error: .custom("error", "$,0", [.makeString(message)]),
                           dependencies: result.dependencies)
  }

  // MARK: - Content

  /// Sets a cell to the content that it has in the document. The caller invalidates the
  /// formulas that depend on it.
  func set(_ content: CellContent?, at pos: CellPosition) {
    self.changed.insert(pos)
    guard let content else {
      self.contents[pos] = nil
      return
    }
    do {
      self.contents[pos] = try self.make(content)
    } catch let error as RuntimeError {
      self.contents[pos] = .unavailable(error)
    } catch {
      self.contents[pos] = .unavailable(.custom("error", error.localizedDescription, []))
    }
  }

  /// Makes the formulas pending that refer to an asset by name, and returns their positions. `keys`
  /// are the keys of the names (see `AssetCatalog.key`).
  func invalidateFormulas(usingAssets keys: Set<String>) -> Set<CellPosition> {
    var positions: Set<CellPosition> = []
    for pos in self.contents.keys {
      let content = self.documentContent(at: pos)
      if AssetReference.names(in: content).contains(where: {
        keys.contains(AssetCatalog.key($0))
      }) {
        positions.insert(pos)
      }
    }
    for pos in positions {
      self.set(self.documentContent(at: pos), at: pos)
    }
    return positions
  }

  /// Returns the content that the cell has in the document. It is nil for empty cells and for
  /// content that cannot be used.
  func documentContent(at pos: CellPosition) -> CellContent? {
    switch self.contents[pos] {
      case .value(let value, let input):
        return .value(value, input: input)
      case .formula(let formula, _):
        return .formula(formula.source, syntax: formula.syntax)
      case .unavailable, .none:
        return nil
    }
  }

  private func make(_ content: CellContent) throws -> Content {
    switch content {
      case .value(let value, let input):
        return .value(value, input: input)
      case .formula(let source, let syntax):
        return .formula(try self.makeFormula(source, syntax), nil)
      case .unavailable:
        throw RuntimeError.custom("error", CellContent.unavailableMessage, [])
    }
  }

  private func makeFormula(_ source: String, _ syntax: CSSyntax) throws -> CSFormula {
    return try self.cs.makeFormula(source, options: SchemeEngine.options(syntax), in: self.env)
  }

  // MARK: - Formulas

  /// Is the cell at `pos` a formula whose result is not known?
  func isPending(_ pos: CellPosition) -> Bool {
    guard case .some(.formula(_, .none)) = self.contents[pos] else {
      return false
    }
    return true
  }

  /// The formulas whose results are not known, ordered by rows
  var pendingCells: [CellPosition] {
    return self.contents.keys.filter { self.isPending($0) }.sorted()
  }

  func hasPendingCells(in area: CellArea) -> Bool {
    return self.contents.keys.contains { area.contains($0) && self.isPending($0) }
  }

  /// Computes the formula at `pos` if it is pending. Must not be called while LispKit
  /// evaluates code. Tables that the formula needs are loaded.
  func compute(_ pos: CellPosition, _ job: EvaluationJob? = nil) {
    if case .some(.formula(let formula, .none)) = self.contents[pos] {
      _ = self.workbook.loader.evaluate(job) {
        self.workbook.computing.begin(pos, of: self.id)
        return self.cs.evaluate(formula, sheet: self, column: pos.column, row: pos.row)
      }
    }
  }

  /// Makes all formulas pending, e.g. because definitions changed, which are no dependencies.
  func invalidateFormulas() {
    for (pos, content) in self.contents {
      if case .formula(let formula, .some) = content {
        self.contents[pos] = .formula(formula, nil)
        self.changed.insert(pos)
      }
    }
    for index in self.viewQueries.indices {
      self.viewQueries[index].result = nil
    }
  }

  /// Makes the formulas pending that read something of `changes`, and returns their positions.
  func invalidate(dependingOn changes: EngineChanges) -> Set<CellPosition> {
    var invalidated: Set<CellPosition> = []
    for (pos, content) in self.contents {
      if case .formula(let formula, .some(let result)) = content,
         result.dependencies.contains(where: { changes.affect($0) }) {
        self.contents[pos] = .formula(formula, nil)
        invalidated.insert(pos)
      }
    }
    self.changed.formUnion(invalidated)
    for index in self.viewQueries.indices {
      if let result = self.viewQueries[index].result,
         result.dependencies.contains(where: { changes.affect($0) }) {
        self.viewQueries[index].result = nil
        invalidated.insert(CellPosition(viewQuery: index))
      }
    }
    return invalidated
  }

  /// Does the same without going through all formulas. `index` has to contain the formulas of this
  /// sheet, whose results must not have changed since it was made, except that some are pending.
  func invalidate(dependingOn changes: EngineChanges,
                  index: FormulaIndex) -> Set<CellPosition> {
    var invalidated: Set<CellPosition> = []
    var queries: Set<CellPosition> = []
    for pos in index.takeFormulas(dependingOn: changes) {
      if let query = pos.viewQuery {
        if self.viewQueries[query].result != nil {
          self.viewQueries[query].result = nil
          queries.insert(pos)
        }
      } else if case .formula(let formula, .some) = self.contents[pos] {
        self.contents[pos] = .formula(formula, nil)
        invalidated.insert(pos)
      }
    }
    self.changed.formUnion(invalidated)
    return invalidated.union(queries)
  }

  /// Returns an index of the formulas that have results.
  func makeIndex() -> FormulaIndex {
    let index = FormulaIndex()
    for (pos, content) in self.contents {
      if case .formula(_, .some(let result)) = content {
        index.add(pos, dependencies: result.dependencies)
      }
    }
    for (query, content) in self.viewQueries.enumerated() {
      if let result = content.result {
        index.add(CellPosition(viewQuery: query), dependencies: result.dependencies)
      }
    }
    return index
  }

  // MARK: - Tables

  func table(_ name: String) -> EngineTable? {
    return self.tables.first { $0.definition.name == name }
  }

  /// Replaces the tables. Those whose definition is unchanged stay loaded. Returns the names of the
  /// others, including removed ones.
  func setTables(_ definitions: [TableDefinition]) -> Set<String> {
    let old = self.tables
    self.tables = definitions.map { definition in
      old.first { $0.definition.hasSameContent(as: definition) } ?? EngineTable(definition, sheet: self)
    }
    let new = Set(self.tables.map { ObjectIdentifier($0) })
    let previous = Set(old.map { ObjectIdentifier($0) })
    return Set((old.filter { !new.contains(ObjectIdentifier($0)) } +
                  self.tables.filter { !previous.contains(ObjectIdentifier($0)) })
      .map(\.definition.name))
  }

  /// Returns the rows of a region (see `TableRows.init`). Pending formulas in it are computed.
  func rows(of area: CellArea, hasNames: Bool, _ job: EvaluationJob?) throws -> TableRows {
    return try TableRows(region: area, hasNames: hasNames, contents: self.contents.keys) { pos in
      self.compute(pos, job)
      if job?.isCancelled ?? false {
        throw CancellationError()
      }
      return self.tableValue(at: pos)
    }
  }

  private func tableValue(at pos: CellPosition) -> TableValue {
    switch self.contents[pos] {
      case .none:
        return .missing
      case .value(let value, _):
        return TableValue(self.expr(value))
      case .formula(_, .some(let result)):
        return result.value.map { TableValue($0) } ?? .unsupported
      case .formula(_, .none), .unavailable:
        return .unsupported
    }
  }

  // MARK: - Rows and columns

  /// Moves the cells after rows or columns were inserted or deleted.
  func moveCells(_ change: CSSheetChange) {
    self.changed.formUnion(self.contents.keys)
    self.contents = change.moved(self.contents)
    self.changed.formUnion(self.contents.keys)
  }

  /// Adjusts the references of the formulas after `change` was made to `sheet`. Returns the
  /// new source of the formulas that changed. Formulas whose references cannot be located
  /// stay as they are.
  func adjustFormulas(for change: CSSheetChange, of sheet: EngineSheet) -> [CellPosition: String] {
    var sources: [CellPosition: String] = [:]
    for (pos, content) in self.contents {
      guard case .formula(let formula, _) = content,
            let source = try? formula.adjusted(for: change, sheet: sheet.name,
                                               formulaSheet: self === sheet),
            let adjusted = try? self.makeFormula(source, formula.syntax) else {
        continue
      }
      self.contents[pos] = .formula(adjusted, nil)
      self.changed.insert(pos)
      sources[pos] = source
    }
    return sources
  }

  // MARK: - Copying and moving cells

  /// Returns the content of a cell that is copied by a number of columns and rows: the relative
  /// references of a formula move with it. A formula that cannot be read stays as it is.
  func relocated(_ content: CellContent, columns: Int, rows: Int) -> CellContent {
    guard case .formula(let source, let syntax) = content, columns != 0 || rows != 0,
          let formula = try? self.makeFormula(source, syntax),
          let relocated = try? formula.relocated(columns: columns, rows: rows) else {
      return content
    }
    return .formula(relocated, syntax: syntax)
  }

  /// Returns the new sources of the formulas that change when cells are moved at once, for their
  /// old positions. The sheet itself does not change.
  func sources(after moves: [CellMove], from source: String, to target: String)
      -> [CellPosition: String] {
    var sources: [CellPosition: String] = [:]
    for (pos, content) in self.contents {
      if case .formula(let formula, _) = content {
        let isMoved = moves.contains { $0.source == self.id && $0.area.contains(pos) }
        sources[pos] = formula.source(after: moves, from: source, to: target, sheet: self.name,
                                      newSheet: isMoved ? target : self.name)
      }
    }
    return sources
  }

  /// Returns the new sources of the formulas that change when columns or rows of `sheet` are moved,
  /// for their old positions. The sheet itself does not change.
  func sources(after plan: MovePlan, of sheet: EngineSheet) -> [CellPosition: String] {
    var sources: [CellPosition: String] = [:]
    for (pos, content) in self.contents {
      if case .formula(let formula, _) = content {
        sources[pos] = formula.source(after: plan, ofSheet: sheet.name, isInSheet: self === sheet)
      }
    }
    return sources
  }

  /// Returns the new sources of the formulas that change when rows of a table in `sheet` are deleted,
  /// for their old positions. The sheet itself does not change. Throws an error if a formula cannot
  /// follow.
  func sources(after removal: TableRowRemoval,
               of sheet: EngineSheet) throws -> [CellPosition: String] {
    var sources: [CellPosition: String] = [:]
    for (pos, content) in self.contents {
      if case .formula(let formula, _) = content,
         self !== sheet || removal.target(of: pos) != nil {
        do {
          sources[pos] = try formula.source(ofSheet: sheet.name, isInSheet: self === sheet) {
            try removal.moved($0)
          }
        } catch let conflict as TableRowRemoval.Conflict {
          let name = self === sheet ? pos.description : self.name + "." + pos.description
          throw TableRowRemoval.RemovalError.formula(name, conflict.reference)
        }
      }
    }
    return sources
  }

  // MARK: - Sorting

  /// Returns the value by which the row of a cell is sorted. The formula must not be pending.
  func sortKey(at pos: CellPosition) -> SortKey {
    switch self.contents[pos] {
      case .none:
        return .empty
      case .value(let value, _):
        return value.withExpr { expr, _ in SortKey(expr) }
      case .formula(_, let result):
        return result?.error != nil ? .error : SortKey(result?.value ?? .void)
      case .unavailable:
        return .error
    }
  }

  /// Returns the formulas that have to be computed before the rows of `area` can be sorted by
  /// `columns`. `sheet` is the sheet of the document.
  func pendingCells(for area: SortArea,
                    by columns: [SortColumn],
                    in sheet: WorkbookSheet) -> [CellPosition] {
    let columns = Set(columns.map(\.column))
    return self.pendingCells.filter {
      columns.contains($0.column) && area.rows.contains($0.row) &&
        !sheet.layout.hiddenRows.contains($0.row)
    }
  }

  /// Returns the new sources of the formulas that change when rows are sorted, for their old
  /// positions. The sheet itself does not change.
  func sources(sortedBy plan: SortPlan) -> [CellPosition: String] {
    var sources: [CellPosition: String] = [:]
    for (pos, content) in self.contents {
      if case .formula(let formula, _) = content {
        let target = plan.target(of: pos)
        if target != pos {
          sources[pos] = formula.source(sortedBy: plan, from: pos.row, to: target.row,
                                        sheet: self.name)
        }
      }
    }
    return sources
  }

  // MARK: - Filtering

  /// Returns what a cell contains as far as column filters are concerned, or nil if its formula is
  /// pending.
  func filterValue(at pos: CellPosition) -> FilterValue? {
    switch self.contents[pos] {
      case .none:
        return .blank
      case .value(let value, _):
        return value.withExpr { expr, _ in FilterValue(expr) }
      case .formula(_, .some(let result)):
        return result.error != nil ? .error : FilterValue(result.value ?? .void)
      case .formula(_, .none):
        return nil
      case .unavailable:
        return .error
    }
  }

  /// Returns the value that code gets for a cell. The formula must not be pending. Throws the error
  /// of the cell if it has one.
  func value(at pos: CellPosition) throws -> Expr {
    switch self.contents[pos] {
      case .none, .formula(_, .none):
        return .void
      case .value(let value, _):
        return self.expr(value)
      case .formula(_, .some(let result)):
        if let error = result.error {
          throw error
        }
        return result.value ?? .void
      case .unavailable(let error):
        throw error
    }
  }

  // MARK: - State for the interface

  /// Returns what a formula has read for the user, except for queries of views.
  private static func dependencies(of result: CSFormulaResult) -> [String] {
    return result.dependencies.filter { dependency in
      if case .cell(_, let column, let row) = dependency {
        return CellPosition(column: column, row: row).viewQuery == nil
      }
      return true
    }.map(\.description)
  }

  /// Returns the views whose rows a formula has asked for.
  private static func views(of result: CSFormulaResult) -> Set<ViewUse> {
    var views: Set<ViewUse> = []
    for case .cell(let sheet, let column, let row) in result.dependencies {
      if let index = CellPosition(column: column, row: row).viewQuery,
         let sheet = sheet as? EngineSheet, let name = sheet.viewQuery(index)?.name {
        views.insert(ViewUse(sheet: sheet.id, name: name))
      }
    }
    return views
  }

  /// Returns the cells whose state may have changed since the last call.
  func takeChanges() -> Set<CellPosition> {
    let changed = self.changed
    self.changed = []
    return changed
  }

  /// Returns the state of the cell at `pos`, or nil if it is empty. This evaluates nothing.
  /// `previous` is the last known state of the cell.
  func state(at pos: CellPosition, previous: CellState?) -> CellState? {
    switch self.contents[pos] {
      case .none:
        return nil
      case .value(let value, _):
        let expr = self.expr(value)
        return CellState(text: self.display(expr, .cs), value: PlainValue(expr),
                         boolean: value.boolean, looksLikeValue: value.looksLikeValue)
      case .unavailable(let error):
        return CellState(error: error.message)
      case .formula(_, .none):
        return CellState(text: previous?.text ?? "",
                         value: previous?.value,
                         boolean: previous?.boolean,
                         image: previous?.image,
                         button: previous?.button,
                         dependencies: previous?.dependencies ?? [],
                         views: previous?.views ?? [],
                         isPending: true)
      case .formula(let formula, .some(let result)):
        if let image = result.value.flatMap({ self.image(of: $0) }) {
          return CellState(image: image, dependencies: EngineSheet.dependencies(of: result),
                           views: EngineSheet.views(of: result))
        }
        if case .object(let object) = result.value, let button = object as? ButtonObject {
          return CellState(text: String(button.title.prefix(CellState.maxLength)),
                           button: button.button,
                           dependencies: EngineSheet.dependencies(of: result),
                           views: EngineSheet.views(of: result))
        }
        return CellState(text: result.value.map { self.display($0, formula.syntax) } ?? "",
                         value: result.value.flatMap { PlainValue($0) },
                         boolean: result.value.flatMap { $0.boolean },
                         result: result.value.flatMap { EngineSheet.copy(of: $0) },
                         error: result.error?.message,
                         dependencies: EngineSheet.dependencies(of: result),
                         views: EngineSheet.views(of: result))
    }
  }

  /// Returns the button that the formula at `pos` has returned.
  func button(at pos: CellPosition) -> ButtonObject? {
    guard case .some(.formula(_, let result)) = self.contents[pos],
          case .some(.object(let object)) = result?.value else {
      return nil
    }
    return object as? ButtonObject
  }

  /// Returns the picture of a result that is an image or a drawing. It is made only once.
  private func image(of result: Expr) -> CellImage? {
    guard case .object(let value) = result, let object = value as? NativeObject else {
      return nil
    }
    if let image = self.images.object(forKey: object) {
      return image.value
    }
    let image = CellImage(object)
    if let image {
      self.images.setObject(ImmutableBox(image), forKey: object)
    }
    return image
  }

  /// Returns the result of a formula as a value that a cell can contain; nil for an empty cell and
  /// for objects that cannot be stored.
  private static func copy(of result: Expr) -> CellValue? {
    if case .void = result {
      return nil
    }
    return try? CellValue(copying: result)
  }

  private func display(_ value: Expr, _ syntax: CSSyntax) -> String {
    if case .void = value {
      return ""
    }
    return String(self.cs.display(value, syntax: syntax).prefix(CellState.maxLength))
  }
}

///
/// A view that a formula uses, by the name that it asked for. There may be no such view.
///
nonisolated struct ViewUse: Hashable, Sendable {
  let sheet: SheetID
  let name: String
}

///
/// Cells whose formulas use a view
///
nonisolated struct ViewUser: Hashable, Sendable {
  let sheet: SheetID
  let area: CellArea
}

///
/// What the interface shows of a cell besides its style. States are copies, so they can be
/// shown while the engine evaluates code.
///
nonisolated struct CellState: Hashable, Sendable {

  /// The longest text shown in a cell
  static let maxLength = 1000

  /// The text of the value. While `isPending` is true, this is the text of the last known
  /// value, which may be outdated.
  var text = ""

  /// The value if a format can apply to it
  var value: PlainValue? = nil

  /// The value if it is a boolean, which can be shown as a checkbox
  var boolean: Bool? = nil

  /// Is the value text that would be another value without an apostrophe? Not for formulas.
  var looksLikeValue = false

  /// The image that the cell shows instead of the text, which is empty in this case. While
  /// `isPending` is true, this is the last known one.
  var image: CellImage? = nil

  /// The button that the cell shows, with the text as its title. While `isPending` is true, this is
  /// the last known one.
  var button: CellButton? = nil

  /// The result of a formula if a cell can contain it as a value, for pasting only values. It is
  /// not known while `isPending` is true.
  var result: CellValue? = nil

  /// The message of the error of a failed formula
  var error: String? = nil

  /// What the formula read, e.g. `Data.A1`
  var dependencies: [String] = []

  /// The views whose rows the formula used. While `isPending` is true, these are the last known
  /// ones.
  var views: Set<ViewUse> = []

  /// Does the formula need to be computed?
  var isPending = false
}

nonisolated extension CellState {

  /// What a cell with a value shows
  init(_ value: CellValue) {
    self.init(text: String(value.displayText().prefix(CellState.maxLength)),
              value: PlainValue(value), boolean: value.boolean,
              looksLikeValue: value.looksLikeValue)
  }
}

nonisolated extension CellPosition {

  /// The position for a query of views (see `EngineSheet`), outside of all rows and columns
  fileprivate init(viewQuery index: Int) {
    self.init(column: CellPosition.maxColumn + 1 + index, row: CellPosition.maxRow + 1)
  }

  /// The index of the query at this position; nil for the cells of a sheet
  var viewQuery: Int? {
    return self.row > CellPosition.maxRow && self.column > CellPosition.maxColumn ?
      self.column - CellPosition.maxColumn - 1 : nil
  }
}

///
/// Cells and tables that have changed
///
nonisolated struct EngineChanges {
  fileprivate private(set) var cells: [ObjectIdentifier: Set<CellPosition>] = [:]
  private var tables: [ObjectIdentifier: Set<String>] = [:]

  var isEmpty: Bool {
    return self.cells.isEmpty && self.tables.isEmpty
  }

  mutating func add(_ cells: Set<CellPosition>, of sheet: EngineSheet) {
    if !cells.isEmpty {
      self.cells[ObjectIdentifier(sheet), default: []].formUnion(cells)
    }
  }

  mutating func add(tables: Set<String>, of sheet: EngineSheet) {
    if !tables.isEmpty {
      self.tables[ObjectIdentifier(sheet), default: []].formUnion(tables)
    }
  }

  /// Returns the cells of a sheet that have changed.
  func cells(of sheet: EngineSheet) -> Set<CellPosition> {
    return self.cells[ObjectIdentifier(sheet)] ?? []
  }

  /// Did something change that code with this dependency has read?
  func affect(_ dependency: CSDependency) -> Bool {
    let sheet = ObjectIdentifier(dependency.sheet)
    switch dependency {
      case .table(_, let name):
        return self.tables[sheet]?.contains(name) ?? false
      case .cell(_, let column, let row):
        return self.cells[sheet]?.contains(CellPosition(column: column, row: row)) ?? false
      case .range:
        return self.cells[sheet]?.contains {
          dependency.includes(sheet: dependency.sheet, column: $0.column, row: $0.row)
        } ?? false
    }
  }
}

///
/// Finds the formulas of a sheet that have read something. It is only used while the changes of an
/// edit spread along a chain of formulas, such as a running total: going through all formulas for
/// each step would take long.
///
nonisolated final class FormulaIndex {

  /// The number of rows for which ranges are kept together
  private static let blockSize = 64

  /// Ranges that extend over more blocks are not kept by blocks.
  private static let maxBlocks = 4

  /// The dependencies on a sheet
  private struct Readers {
    /// The formulas that have read a cell
    var cells: [CellPosition: [CellPosition]] = [:]
    /// The ranges with rows of a block, and the formulas that have read them
    var ranges: [Int: [(range: CSDependency, formula: CellPosition)]] = [:]
  }

  private var readers: [ObjectIdentifier: Readers] = [:]

  /// The formulas that have read tables, long ranges, or whole columns. Often, many formulas read
  /// the same ones.
  private var others: [CSDependency: [CellPosition]] = [:]

  func add<Dependencies: Sequence<CSDependency>>(_ formula: CellPosition,
                                                 dependencies: Dependencies) {
    for dependency in dependencies {
      let sheet = ObjectIdentifier(dependency.sheet)
      switch dependency {
        case .cell(_, let column, let row):
          self.readers[sheet, default: Readers()]
            .cells[CellPosition(column: column, row: row), default: []].append(formula)
        case .range(_, _, .some(let first), _, .some(let last))
            where last / FormulaIndex.blockSize - first / FormulaIndex.blockSize <
                    FormulaIndex.maxBlocks && first <= last:
          for block in (first / FormulaIndex.blockSize)...(last / FormulaIndex.blockSize) {
            self.readers[sheet, default: Readers()]
              .ranges[block, default: []].append((dependency, formula))
          }
        case .range, .table:
          self.others[dependency, default: []].append(formula)
      }
    }
  }

  /// Returns the formulas that have read something of `changes`. It may return them again for later
  /// changes, but not always.
  func takeFormulas(dependingOn changes: EngineChanges) -> Set<CellPosition> {
    var formulas: Set<CellPosition> = []
    for (sheet, positions) in changes.cells {
      guard let readers = self.readers[sheet] else {
        continue
      }
      for pos in positions {
        formulas.formUnion(readers.cells[pos] ?? [])
        for (range, formula) in readers.ranges[pos.row / FormulaIndex.blockSize] ?? []
            where range.includes(sheet: range.sheet, column: pos.column, row: pos.row) {
          formulas.insert(formula)
        }
      }
    }
    for (dependency, readers) in self.others where changes.affect(dependency) {
      formulas.formUnion(readers)
      // All of them are pending now
      self.others[dependency] = nil
    }
    return formulas
  }
}
