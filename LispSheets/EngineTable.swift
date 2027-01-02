//
//  EngineTable.swift
//  LispSheets
//

import Foundation
import LispKit
import LispKitCS
import TabularData

///
/// A table of a sheet in the interpreter. `TableLoader` loads it, and code sees it as a data
/// frame. It stays loaded until something changes that it was loaded from. Until it is loaded
/// again, it is pending, like a formula.
///
nonisolated final class EngineTable {

  nonisolated enum State {
    case pending
    /// Code that needs the table now is part of a circular reference
    case loading
    case loaded(TableContent, DataFrame)
    case failed(String)
  }

  let definition: TableDefinition
  unowned let sheet: EngineSheet

  fileprivate(set) var state: State = .pending {
    didSet {
      self.hasChanged = true
    }
  }

  /// The columns of the source, also if the table could not be loaded because one is missing; nil
  /// if the source could not be read
  fileprivate(set) var sourceColumns: TableSourceColumns? = nil

  /// What was read while the table was loaded, except for its asset
  fileprivate(set) var dependencies: [CSDependency] = []

  /// The error of the row invariant, if it has failed for a row
  fileprivate(set) var invariantFailure: InvariantFailure? = nil

  /// What the table invariant has returned; nil if there is none, or if it was not checked
  fileprivate(set) var invariantResult: TableInvariantResult? = nil

  /// The rows without the result of a table invariant that the user has asked for; nil if there is
  /// no such result
  private var unchecked: TableContent? = nil

  /// What this table invariant has read, except for the table
  private var checkDependencies: [CSDependency] = []

  /// Has the user asked for the table invariant before?
  private(set) var hasBeenChecked = false

  /// What the invariants have read when they were checked for rows that are not saved
  private var draftDependencies: Set<CSDependency> = []

  /// Changes when something has changed that these checks have read, so that they are repeated
  private(set) var draftVersion = UUID()

  /// How often the table was loaded
  fileprivate(set) var loadCount = 0

  /// Were the invariants not checked because the workbook is not trusted?
  fileprivate(set) var isUnchecked = false

  /// Has something changed since the table was loaded? Only used if tables are loaded again on
  /// request only.
  private(set) var isOutdated = false

  /// May `interfaceState` differ from what `takeChange` returned last?
  private var hasChanged = true

  init(_ definition: TableDefinition, sheet: EngineSheet) {
    self.definition = definition
    self.sheet = sheet
  }

  /// The name with the name of the sheet, e.g. `Data.Sales`
  var fullName: String {
    return self.sheet.name + "." + self.definition.name
  }

  var isPending: Bool {
    if case .pending = self.state {
      return true
    }
    return false
  }

  /// Does loading the table run code of the workbook, or read cells?
  var dependsOnWorkbook: Bool {
    return self.definition.source.asset == nil || self.definition.hasAutomaticInvariants
  }

  /// Has to be called when something changed that the table was loaded from.
  func invalidate() {
    self.state = .pending
    self.sourceColumns = nil
    self.dependencies = []
    self.invariantFailure = nil
    self.invariantResult = nil
    self.unchecked = nil
    self.checkDependencies = []
    self.isUnchecked = false
    self.isOutdated = false
  }

  // MARK: - Checks on request

  /// Sets the result of a table invariant that the user has asked for.
  fileprivate func setCheck(_ result: TableInvariantResult,
                            _ content: TableContent,
                            _ dependencies: [CSDependency]) {
    var checked = content
    if case .violated(let rows) = result {
      checked.invalidate(rows)
    }
    self.invariantResult = result
    self.unchecked = content
    self.checkDependencies = dependencies
    self.hasBeenChecked = true
    self.state = .loaded(checked, DataFrame(checked))
  }

  /// Removes the result of a table invariant that the user has asked for. The table stays loaded.
  /// Returns false if there is none.
  @discardableResult
  func discardCheck() -> Bool {
    guard let content = self.unchecked else {
      return false
    }
    self.invariantResult = nil
    self.unchecked = nil
    self.checkDependencies = []
    self.state = .loaded(content, DataFrame(content))
    return true
  }

  /// Did something change that this table invariant has read?
  func isCheckAffected(by changes: EngineChanges) -> Bool {
    return self.checkDependencies.contains { changes.affect($0) }
  }

  // MARK: - Checks of rows that are not saved

  fileprivate func addDraftDependencies(_ dependencies: [CSDependency]) {
    self.draftDependencies.formUnion(dependencies)
  }

  /// Did something change that the invariants have read for rows that are not saved?
  func isDraftAffected(by changes: EngineChanges) -> Bool {
    return self.draftDependencies.contains { changes.affect($0) }
  }

  func discardDraftChecks() {
    self.draftDependencies = []
    self.draftVersion = UUID()
    self.hasChanged = true
  }

  func markOutdated() {
    self.isOutdated = true
    self.hasChanged = true
  }

  /// Ends the attempt to load the table when the user stops it.
  func stop() {
    if self.isPending {
      self.state = .failed("Loading the table was stopped.")
    }
  }

  // MARK: - State for the interface

  /// Returns the state of the table if it may have changed since the last call.
  func takeChange(previous: TableState?) -> TableState? {
    guard self.hasChanged else {
      return nil
    }
    self.hasChanged = false
    return self.interfaceState(previous: previous)
  }

  private func interfaceState(previous: TableState?) -> TableState {
    var state = TableState(sourceColumns: self.sourceColumns,
                           invariantFailure: self.invariantFailure,
                           invariantResult: self.invariantResult,
                           hasBeenChecked: self.hasBeenChecked,
                           isUnchecked: self.isUnchecked,
                           isOutdated: self.isOutdated,
                           draftVersion: self.draftVersion)
    switch self.state {
      case .pending, .loading:
        // The old rows are shown until the new ones are known
        state = previous ?? state
        state.isPending = true
        state.draftVersion = self.draftVersion
      case .loaded(let content, _):
        state.content = content
      case .failed(let error):
        state.error = error
    }
    return state
  }
}

///
/// The first error of a row invariant
///
nonisolated struct InvariantFailure: Hashable, Sendable {
  /// The position among the checked rows; nil if the invariant is no procedure
  let row: Int?
  let message: String
}

///
/// The result of a table invariant
///
nonisolated enum TableInvariantResult: Hashable, Sendable {
  case satisfied
  /// The positions of the rows that violate it; empty if the table violates it as a whole
  case violated([Int])
  case failed(String)
}

///
/// What the interface shows of a table besides its definition
///
nonisolated struct TableState: Hashable, Sendable {

  /// The rows; nil if the table was not loaded. They may be outdated while `isPending` is true.
  var content: TableContent? = nil

  /// The columns of the source; nil if it could not be read
  var sourceColumns: TableSourceColumns? = nil

  /// Why the table could not be loaded
  var error: String? = nil

  /// The first error of the row invariant
  var invariantFailure: InvariantFailure? = nil

  /// What the table invariant has returned; nil if there is none, or if it was not checked
  var invariantResult: TableInvariantResult? = nil

  /// Has the user asked for the table invariant before?
  var hasBeenChecked = false

  /// Were the invariants not checked, since the workbook is not trusted?
  var isUnchecked = false

  /// Has the source changed since the table was loaded?
  var isOutdated = false

  /// Does the table need to be loaded?
  var isPending = false

  /// See `EngineTable.draftVersion`
  var draftVersion: UUID? = nil

  /// The first error of the row invariant with its row
  var invariantError: String? {
    return self.invariantFailure.map { failure in
      failure.row.map { String(localized: "\(failure.message) (row \(String($0)))") } ??
        failure.message
    }
  }

  /// Why the table invariant could not be checked
  var tableInvariantError: String? {
    if case .failed(let error) = self.invariantResult {
      return error
    }
    return nil
  }

  /// The error to show for the table if there is only room for one
  var failure: String? {
    return self.error ?? self.invariantError ?? self.tableInvariantError
  }

  /// Does the table violate its invariant without rows that could be marked?
  var isViolatedAsWhole: Bool {
    return self.invariantResult == .violated([])
  }
}

///
/// Loads the tables of a workbook.
///
/// LispKitCS asks a sheet for a table while it evaluates code, and must not be used to evaluate
/// other code at that moment. If the table is not loaded, the evaluation fails at once and what
/// it has computed since then is ignored. After it has ended, the table is loaded and the
/// evaluation is repeated. So tables can be loaded in any order.
///
nonisolated final class TableLoader {

  unowned let workbook: EngineWorkbook

  private let procedureCall: ProcedureCall

  /// A LispKit procedure that applies an invariant to all rows (see `invariantSource`)
  private let checker: Expr

  /// A LispKit procedure that applies a row invariant (see `EngineView`)
  let viewChecker: Expr

  /// The tables that are being loaded; each one is needed by the one before
  private var loading: [EngineTable] = []

  /// A table that code needs and that is not loaded
  private var needed: EngineTable? = nil

  /// The table whose loading was cancelled
  private var interrupted: EngineTable? = nil

  /// Are tables loaded when code needs them? Not while the initializers run.
  private var isActive = false

  /// Returns a pair: a bytevector with 1 for each row that satisfies the predicate, and #f, or a
  /// pair with the first row for which the predicate has failed, and the error.
  private static let invariantSource = """
    (lambda (predicate columns count)
      (let ((result (make-bytevector count 0))
            (failure #f))
        (do ((row 0 (+ row 1)))
            ((= row count) (cons result failure))
          (guard (e (#t (if (not failure) (set! failure (cons row e)))))
            (if (apply predicate (map (lambda (column) (vector-ref column row)) columns))
                (bytevector-u8-set! result row 1))))))
    """

  init(_ workbook: EngineWorkbook, procedureCall: ProcedureCall) throws {
    self.workbook = workbook
    self.procedureCall = procedureCall
    let engine = workbook.engine
    let env = try engine.makeEnvironment()
    self.checker = try engine.cs.eval(program: TableLoader.invariantSource,
                                      options: SchemeEngine.options(.lispkit), in: env)
    self.viewChecker = try engine.cs.eval(program: EngineView.checkerSource,
                                          options: SchemeEngine.options(.lispkit), in: env)
    // The garbage collector must see them
    env.environment?.define(engine.context.symbols.intern("check-invariant"), as: self.checker)
    env.environment?.define(engine.context.symbols.intern("check-rows"), as: self.viewChecker)
  }

  // MARK: - Requests of code

  /// Does the current evaluation have to be repeated? Its results must be ignored.
  var isWaiting: Bool {
    return self.needed != nil
  }

  /// The error for code that goes on although it needs a table that is not loaded. No user sees
  /// it, since the evaluation is repeated.
  var waitingError: RuntimeError {
    return .custom("error", "a table is not loaded", [])
  }

  /// Returns the data frame of a table for code. Throws if it is not loaded.
  func frame(of table: EngineTable) throws -> DataFrame {
    switch table.state {
      case .loaded(_, let frame):
        return frame
      case .failed(let error):
        throw RuntimeError.custom("error", "the table $0 is not available: $1",
                                  [.makeString(table.fullName), .makeString(error)])
      case .loading:
        let start = self.loading.firstIndex { $0 === table } ?? 0
        let names = (self.loading[start...] + [table]).map(\.fullName)
        throw RuntimeError.custom("error", "circular reference: $0",
                                  [.makeString(names.joined(separator: " → "))])
      case .pending:
        if self.workbook.writingRun != nil {
          return try self.loadWithoutCode(table)
        }
        guard self.isActive else {
          throw RuntimeError.custom("error", "the table $0 is loaded after the initializers " +
                                      "have run", [.makeString(table.fullName)])
        }
        if self.needed == nil {
          self.needed = table
        }
        throw self.waitingError
    }
  }

  /// Loads a table for a program that may write. In contrast to a formula, it cannot be repeated,
  /// and no other code can run now.
  private func loadWithoutCode(_ table: EngineTable) throws -> DataFrame {
    var needsCode = table.definition.hasAutomaticInvariants
    switch table.definition.source {
      case .region(let area, _):
        needsCode = needsCode || table.sheet.hasPendingCells(in: area)
      case .program:
        needsCode = true
      default:
        break
    }
    guard !needsCode else {
      throw RuntimeError.custom("error", "the table $0 has changed and is not loaded again until " +
                                  "the program has ended", [.makeString(table.fullName)])
    }
    self.load(table, nil)
    return try self.frame(of: table)
  }

  // MARK: - Loading

  /// Performs `evaluate`, which evaluates code, until all tables are loaded that it needs.
  /// Returns nil if `job` was cancelled.
  func evaluate<T>(_ job: EvaluationJob?, _ evaluate: () -> T) -> T? {
    let wasActive = self.isActive
    self.isActive = true
    defer {
      self.isActive = wasActive
      self.needed = nil
    }
    while true {
      self.needed = nil
      self.workbook.computing.removeAll()
      let result = evaluate()
      guard let table = self.needed else {
        return result
      }
      self.needed = nil
      guard !(job?.isCancelled ?? false) else {
        return nil
      }
      self.load(table, job)
      if table.isPending {
        return nil
      }
    }
  }

  /// Loads a table if it is pending. It is still pending if `job` was cancelled meanwhile. If
  /// `runsCode` is false, only tables from assets can be loaded, without checking invariants.
  func load(_ table: EngineTable, runsCode: Bool = true, _ job: EvaluationJob?) {
    guard table.isPending, runsCode || table.definition.source.asset != nil else {
      return
    }
    table.state = .loading
    self.loading.append(table)
    defer {
      self.loading.removeLast()
    }
    var dependencies: [CSDependency] = []
    do {
      let rows = try self.rows(of: table, &dependencies, job)
      table.sourceColumns = rows.columns
      var content = try TableContent(rows, columns: table.definition.columns)
      if runsCode {
        if let invariant = table.definition.activeInvariant {
          table.invariantFailure = try self.check(invariant, of: table, &content, &dependencies, job)
        }
        if let invariant = table.definition.automaticTableInvariant {
          let result = try self.check(invariant, of: table, content, &dependencies, job)
          if case .violated(let rows) = result {
            content.invalidate(rows)
          }
          table.invariantResult = result
        }
      } else {
        table.isUnchecked = table.definition.hasAutomaticInvariants
      }
      try self.checkCancelled(job)
      table.state = .loaded(content, DataFrame(content))
      table.loadCount += 1
    } catch let error as RuntimeError {
      table.state = .failed(error.message)
    } catch {
      table.state = .failed(error.localizedDescription)
    }
    table.dependencies = dependencies
    if job?.isCancelled ?? false {
      table.invalidate()
      // The tables that need this one end next
      self.interrupted = self.interrupted ?? table
    }
  }

  /// Checks a table invariant that is only checked when the user asks for it. If `job` is
  /// cancelled, the table is loaded, but not checked.
  ///
  /// Everything that depends on the table is pending afterwards, since `valid?` and `table-valid?`
  /// may have changed. This could also be what the invariant reads. So its formulas are computed
  /// again during the check, and fail with a circular reference.
  func check(_ table: EngineTable, _ job: EvaluationJob?) {
    guard let invariant = table.definition.requestedTableInvariant else {
      return
    }
    self.load(table, job)
    table.discardCheck()
    guard case .loaded = table.state else {
      return
    }
    if self.workbook.invalidateDependents(of: table) {
      // The table itself depends on the cells that read it
      table.invalidate()
      self.load(table, job)
      if case .loaded(let content, _) = table.state {
        let name = table.fullName
        table.setCheck(.failed("circular reference: \(name) → \(name)"), content, [])
      }
      return
    }
    guard case .loaded(let content, let frame) = table.state else {
      return
    }
    table.state = .loading
    self.loading.append(table)
    var dependencies: [CSDependency] = []
    let result = try? self.check(invariant, of: table, content, &dependencies, job)
    self.loading.removeLast()
    if let result, !(job?.isCancelled ?? false) {
      table.setCheck(result, content, dependencies)
    } else {
      table.state = .loaded(content, frame)
    }
    // Formulas that have failed during the check
    self.workbook.invalidateDependents(of: table)
  }

  /// Returns the table whose loading was cancelled since the last call.
  func takeInterrupted() -> EngineTable? {
    defer {
      self.interrupted = nil
    }
    return self.interrupted
  }

  func checkCancelled(_ job: EvaluationJob?) throws {
    if job?.isCancelled ?? false {
      throw CancellationError()
    }
  }

  private func rows(of table: EngineTable,
                    _ dependencies: inout [CSDependency],
                    _ job: EvaluationJob?) throws -> TableRows {
    let source = table.definition.source
    let isCancelled = { job?.isCancelled ?? false }
    switch source {
      case .csv(let asset, let delimiter, let hasHeader):
        return try self.rows(ofText: asset) {
          try TableReader.csv($0, delimiter: delimiter, hasHeader: hasHeader)
        }
      case .json(let asset):
        return try self.rows(ofText: asset) { try TableReader.json($0) }
      case .yaml(let asset):
        return try self.rows(ofText: asset) { try TableReader.yaml($0) }
      case .sqliteTable(let asset, let name):
        return try self.database(asset, isCancelled).rows(ofTable: name)
      case .sqliteQuery(let asset, let query, let parameters):
        return try self.database(asset, isCancelled).rows(query, parameters: parameters)
      case .region(let area, let hasNames):
        dependencies.append(.range(table.sheet, column1: area.columns.lowerBound,
                                   row1: area.rows.lowerBound, column2: area.columns.upperBound,
                                   row2: area.rows.upperBound))
        return try table.sheet.rows(of: area, hasNames: hasNames, job)
      case .program(let source, let syntax):
        return try self.rows(ofProgram: source, syntax, in: table.sheet, &dependencies, job)
      case .other:
        throw TableError("The source of this table needs a newer version of LispSheets.")
    }
  }

  /// Reads the rows of a text file. `read` gets its text in UTF-8.
  private func rows(ofText asset: String, _ read: (Data) throws -> TableRows) throws -> TableRows {
    let data = try self.data(asset)
    let encoding = self.workbook.currentAssetCatalog[asset]?.encoding
    let (converted, file) = try data.convertedToUTF8(from: encoding)
    var rows = try read(converted)
    if file != nil, case .records = rows.origins {
      rows.origins = .records(version: WorkbookAssets.digest(of: data))
    }
    return rows
  }

  private func database(_ asset: String,
                        _ isCancelled: @escaping () -> Bool) throws -> DatabaseReader {
    if let file = self.workbook.live.url(ofAsset: asset) {
      return try DatabaseReader(file: file, isCancelled: isCancelled)
    }
    return try DatabaseReader(try self.data(asset), isCancelled: isCancelled)
  }

  private func data(_ asset: String) throws -> Data {
    do {
      return try self.workbook.data(ofAsset: asset)
    } catch {
      throw TableError("The asset “\(asset)” cannot be read.")
    }
  }

  // MARK: - Code

  /// Calls the procedure that `body` returns, with `sheet` as the current sheet, and adds what the
  /// code reads to `dependencies`. The interpreter must not evaluate anything else.
  func call(in sheet: EngineSheet,
                    _ dependencies: inout [CSDependency],
                    _ job: EvaluationJob?,
                    _ body: @escaping () throws -> (Procedure, Exprs)) throws -> Expr {
    let result = self.evaluate(job) {
      self.procedureCall.evaluate(sheet: sheet, body)
    }
    try self.checkCancelled(job)
    guard let result else {
      throw CancellationError()
    }
    dependencies.append(contentsOf: result.dependencies)
    if let error = result.error {
      throw error
    }
    return result.value ?? .void
  }

  private func rows(ofProgram source: String,
                    _ syntax: CSSyntax,
                    in sheet: EngineSheet,
                    _ dependencies: inout [CSDependency],
                    _ job: EvaluationJob?) throws -> TableRows {
    let options = SchemeEngine.options(syntax)
    let value = try self.call(in: sheet, &dependencies, job) {
      let exprs = try self.workbook.engine.cs.compile(program: source, options: options)
      return try self.workbook.evaluateNext(exprs[...], in: sheet.env)
    }
    guard case .object(let object) = value, let frame = object as? NativeDataFrame else {
      throw TableError("The value of the program is not a table.")
    }
    return TableRows(frame.frame)
  }

  /// Checks the row invariant for rows with unsaved changes, and then the table invariant for the
  /// whole table. An invariant that is checked on request is left out unless `isRequested` is true.
  /// If `job` is cancelled, some results are missing.
  func check(_ draft: inout ModifiedTable,
             of table: EngineTable,
             isRequested: Bool,
             _ job: EvaluationJob?) {
    var dependencies: [CSDependency] = []
    defer {
      table.addDraftDependencies(dependencies)
    }
    let (rows, unchecked) = draft.unchecked
    if let invariant = draft.table.activeInvariant, !rows.isEmpty {
      var content = unchecked
      do {
        let failure = try self.check(invariant, of: table, &content, &dependencies, job)
        draft.setChecks(content.valid, failure, of: rows)
      } catch is CancellationError {
        return
      } catch {
        draft.setChecks(Array(repeating: false, count: rows.count),
                        InvariantFailure(row: nil, message: error.localizedDescription), of: rows)
      }
    }
    if let invariant = isRequested ? draft.table.activeTableInvariant :
                                     draft.table.automaticTableInvariant, !draft.isTableChecked {
      do {
        draft.setTableResult(try self.check(invariant, of: table, draft.contentForTableInvariant,
                                            &dependencies, job))
      } catch is CancellationError {
        return
      } catch {
        draft.setTableResult(.failed(error.localizedDescription))
      }
    }
  }

  /// Marks the rows as not valid that do not satisfy the invariant. Returns the first error with its
  /// row, counted from 0 as in formulas; the row is nil if the invariant is no procedure. Rows are left
  /// out if the invariant needs a value that does not fit its type: they are not valid anyway, and an
  /// error about the missing value would not help.
  private func check(_ invariant: TableInvariant,
                     of table: EngineTable,
                     _ content: inout TableContent,
                     _ dependencies: inout [CSDependency],
                     _ job: EvaluationJob?) throws -> InvariantFailure? {
    let indices = try invariant.columns.map { name in
      guard let index = content.index(of: name) else {
        throw TableError("The invariant uses the column “\(name)”, which does not exist.")
      }
      return index
    }
    var columns = indices.map { content.values[$0] }
    let skipped = Set(indices.flatMap { content.misfits[$0]?.keys.map { $0 } ?? [] })
    let rows = skipped.isEmpty ? nil : (0..<content.rowCount).filter { !skipped.contains($0) }
    if let rows {
      columns = columns.map { column in rows.map { column[$0] } }
    }
    let count = rows?.count ?? content.rowCount
    let context = self.workbook.engine.context
    do {
      let value = try self.call(in: table.sheet, &dependencies, job) {
        let predicate = try self.workbook.engine.cs.makeFormula(
          invariant.predicate, options: SchemeEngine.options(invariant.syntax),
          in: table.sheet.env)
        let arguments = Procedure("columns", { () -> Expr in
          .makeList(Exprs(columns.map { column in
            .vector(Collection(kind: .immutableVector,
                               exprs: Exprs(column.map { $0.expr(in: context) })))
          }))
        })
        let expr = Expr.makeList(self.checker, predicate.expr, .makeList(.procedure(arguments)),
                                 .makeNumber(count))
        let code = try Compiler.compile(expr: .makeList(expr), in: table.sheet.env,
                                        optimize: true)
        return (Procedure(CSContext.topLevelName, code), [])
      }
      guard case .pair(.bytes(let satisfied), let failure) = value else {
        throw TableError("The invariant could not be checked.")
      }
      let results = satisfied.value.map { $0 == 1 }
      if let rows {
        var all = Array(repeating: true, count: content.rowCount)
        for (row, isSatisfied) in zip(rows, results) {
          all[row] = isSatisfied
        }
        content.restrict(to: all)
      } else {
        content.restrict(to: results)
      }
      guard case .pair(.fixnum(let row), let failure) = failure else {
        return nil
      }
      let message: String
      if case .error(let error) = failure {
        message = error.message
      } else {
        message = failure.description
      }
      return InvariantFailure(row: rows?[Int(row)] ?? Int(row), message: message)
    } catch let error as RuntimeError {
      // The invariant is not a procedure
      content.restrict(to: Array(repeating: false, count: content.rowCount))
      return InvariantFailure(row: nil, message: error.message)
    }
  }

  /// Calls the table invariant with the table, whose column `valid?` has the result of the row
  /// invariant.
  private func check(_ invariant: WholeTableInvariant,
                     of table: EngineTable,
                     _ content: TableContent,
                     _ dependencies: inout [CSDependency],
                     _ job: EvaluationJob?) throws -> TableInvariantResult {
    let frame = DataFrame(content)
    do {
      let value = try self.call(in: table.sheet, &dependencies, job) {
        let predicate = try self.workbook.engine.cs.makeFormula(
          invariant.predicate, options: SchemeEngine.options(invariant.syntax),
          in: table.sheet.env)
        let argument = Procedure("table", { () -> Expr in .object(NativeDataFrame(frame)) })
        let expr = Expr.makeList(predicate.expr, .makeList(.procedure(argument)))
        let code = try Compiler.compile(expr: .makeList(expr), in: table.sheet.env,
                                        optimize: true)
        return (Procedure(CSContext.topLevelName, code), [])
      }
      return TableLoader.result(value, rowCount: content.rowCount)
    } catch let error as RuntimeError {
      return .failed(error.message)
    }
  }

  private static func result(_ value: Expr, rowCount: Int) -> TableInvariantResult {
    var rows: Set<Int> = []
    var list = value
    switch value {
      case .true, .null:
        return .satisfied
      case .false:
        return .violated([])
      default:
        while case .pair(let row, let rest) = list {
          guard case .fixnum(let number) = row else {
            break
          }
          guard number >= 0 && number < rowCount else {
            return .failed(
              String(localized: "The result has row \(String(number)), which does not exist."))
          }
          rows.insert(Int(number))
          list = rest
        }
    }
    guard case .null = list else {
      return .failed(String(localized: "The result has to be true, false or a list of rows."))
    }
    return .violated(rows.sorted())
  }
}

// MARK: - Data frames

nonisolated extension DataFrame {

  /// Creates the data frame that code sees, with the additional column `valid?`.
  init(_ content: TableContent) {
    self.init()
    for (column, values) in zip(content.columns, content.values) {
      self.append(column: DataFrame.column(column, values))
    }
    self.append(column: Column<Bool>(name: TableColumn.validName,
                                     contents: content.valid.map { Optional($0) }))
  }

  private static func column(_ column: TableColumn, _ values: [TableValue]) -> AnyColumn {
    func make<T>(_ type: T.Type) -> AnyColumn {
      return Column<T>(name: column.name, contents: values.map { $0.any as? T }).eraseToAnyColumn()
    }
    switch column.type {
      case .integer:
        return make(Int.self)
      case .double:
        return make(Double.self)
      case .boolean:
        return make(Bool.self)
      case .string, .automatic, .other:
        return make(String.self)
      case .date:
        return make(Date.self)
      case .data:
        return make(Data.self)
      case .array:
        return make([Any?].self)
      case .object:
        return make([String: Any?].self)
    }
  }
}

nonisolated extension TableRows {

  /// The rows of a data frame that code has made
  fileprivate init(_ frame: DataFrame) {
    let columns = frame.columns.map { column in
      (0..<column.count).map { TableValue(any: column[$0]) }
    }
    self.init(names: frame.columns.map(\.name),
              rows: (0..<frame.rows.count).map { row in columns.map { $0[row] } })
    self.types = frame.columns.map { column in
      switch ObjectIdentifier(column.wrappedElementType) {
        case ObjectIdentifier(Int.self):
          return .integer
        case ObjectIdentifier(Double.self):
          return .double
        case ObjectIdentifier(Bool.self):
          return .boolean
        case ObjectIdentifier(Date.self):
          return .date
        case ObjectIdentifier(Data.self):
          return .data
        case ObjectIdentifier([Any?].self):
          return .array
        case ObjectIdentifier([String: Any?].self):
          return .object
        default:
          return .string
      }
    }
  }
}

nonisolated extension TableValue {

  /// The representation in data frames of `(lispkit data-frame)`
  fileprivate var any: Any? {
    switch self {
      case .missing, .unsupported:
        return nil
      case .integer(let number):
        return number
      case .double(let number):
        return number
      case .boolean(let value):
        return value
      case .string(let string):
        return string
      case .date(let date):
        return date
      case .data(let data):
        return data
      case .array(let values):
        return values.map(\.any)
      case .object(let members):
        return members.mapValues(\.any)
    }
  }

  fileprivate init(any value: Any?) {
    switch value {
      case .none:
        self = .missing
      case let number as Int:
        self = .integer(number)
      case let number as Double:
        self = .double(number)
      case let value as Bool:
        self = .boolean(value)
      case let string as String:
        self = .string(string)
      case let date as Date:
        self = .date(date)
      case let data as Data:
        self = .data(data)
      case let values as [Any?]:
        self = .array(values.map { TableValue(any: $0) })
      case let members as [String: Any?]:
        self = .object(members.mapValues { TableValue(any: $0) })
      default:
        self = .unsupported
    }
  }

  /// The value for a predicate, as `data-frame-filter` passes it
  fileprivate func expr(in context: Context) -> Expr {
    switch self {
      case .missing, .unsupported:
        return .false
      case .integer(let number):
        return .makeNumber(number)
      case .double(let number):
        return .makeNumber(number)
      case .boolean(let value):
        return .makeBoolean(value)
      case .string(let string):
        return .makeString(string)
      case .date(let date):
        return .object(NativeDateTime(Calendar.gregorian
          .dateComponents(in: .current, from: date)))
      case .data(let data):
        return .bytes(MutableBox([UInt8](data)))
      case .array(let values):
        return .makeList(Exprs(values.map { $0.expr(in: context) }))
      case .object(let members):
        return .makeList(Exprs(members.sorted { $0.key < $1.key }.map {
          .pair(.symbol(context.symbols.intern($0.key)), $0.value.expr(in: context))
        }))
    }
  }

  /// The value of a cell. Numbers that are neither integers nor floating-point numbers become
  /// floating-point numbers, as in data frames.
  init(_ expr: Expr) {
    switch expr {
      case .void:
        self = .missing
      case .fixnum(let number):
        self = .integer(Int(number))
      case .flonum(let number):
        self = .double(number)
      case .bignum, .rational:
        self = (try? expr.asDouble(coerce: true)).map { .double($0) } ?? .unsupported
      case .true:
        self = .boolean(true)
      case .false:
        self = .boolean(false)
      case .string(let string):
        self = .string(string as String)
      case .symbol(let symbol):
        self = .string(symbol.identifier)
      case .bytes(let bytes):
        self = .data(Data(bytes.value))
      case .object(let object):
        let date = (object as? NativeDateTime).flatMap {
          Calendar.gregorian.date(from: $0.value)
        }
        self = date.map { .date($0) } ?? .unsupported
      case .null:
        self = .array([])
      case .pair, .vector:
        self = TableValue(collection: expr, depth: 0)
      default:
        self = .unsupported
    }
  }

  /// Association lists with symbols as keys become objects, other lists and vectors arrays.
  private init(collection expr: Expr, depth: Int) {
    var elements: [Expr] = []
    if case .vector(let vector) = expr {
      elements = Array(vector.exprs)
    } else {
      var rest = expr
      while case .pair(let first, let next) = rest {
        elements.append(first)
        rest = next
      }
      guard case .null = rest else {
        self = .unsupported
        return
      }
    }
    // Vectors can contain themselves
    guard depth < CellValue.maxDepth else {
      self = .unsupported
      return
    }
    func convert(_ expr: Expr) -> TableValue {
      switch expr {
        case .pair, .vector:
          return TableValue(collection: expr, depth: depth + 1)
        default:
          return TableValue(expr)
      }
    }
    var members: [String: TableValue] = [:]
    for case .pair(.symbol(let key), let value) in elements {
      members[key.identifier] = convert(value)
    }
    if case .pair = expr, !members.isEmpty && members.count == elements.count {
      self = .object(members)
    } else {
      self = .array(elements.map(convert))
    }
  }
}

// MARK: - References

extension TableDefinition {
  private static let printer = CSPrinter(symbols: SymbolTable())

  /// The expression that refers to the table in formulas, e.g. `Data.Sales`. Names that are no
  /// plain identifiers are in backquotes.
  func reference(inSheet sheet: String) -> String {
    let printer = TableDefinition.printer
    return printer.identifier(sheet) + "." + printer.identifier(self.name)
  }
}
