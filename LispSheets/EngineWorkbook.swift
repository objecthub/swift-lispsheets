//
//  EngineWorkbook.swift
//  LispSheets
//

import Foundation
import LispKit
import LispKitCS

///
/// A workbook in the interpreter: its sheets with their environments, its programs and its
/// libraries. It is created from the workbook of the document.
///
/// Creating it evaluates no code of the workbook. `run` evaluates the initializers once. When
/// programs or libraries change, a new `EngineWorkbook` with a new interpreter is created, so
/// nothing remains of the old definitions.
///
/// Like `SchemeEngine`, it must be used by one thread at a time.
///
nonisolated final class EngineWorkbook: @unchecked Sendable {

  /// The outcome of running the programs of a workbook
  nonisolated struct Outcome: Sendable {
    /// The outcome of the initializer of the workbook; nil if it is empty
    var initializer: SchemeEngine.Evaluation? = nil
    /// The outcomes of the initializers of the sheets that are not empty
    var sheets: [SheetID: SchemeEngine.Evaluation] = [:]
    /// The errors of libraries that could not be registered
    var libraries: [LibraryID: String] = [:]
  }

  /// The first parts of the names of libraries that a workbook cannot define
  static let reservedLibraryNames: Set<String> = ["lispkit", "lispsheets", "scheme"]

  /// The file extensions of assets that `load` accepts, with their syntax. The user is asked
  /// to trust the code in these assets.
  static let programExtensions: [String: CSSyntax] = ["scm": .lispkit, "lcs": .cs]

  let engine: SchemeEngine
  private(set) var sheets: [EngineSheet] = []

  /// Set when the workbook is created
  private(set) var loader: TableLoader! = nil

  /// Are tables loaded again when something changes that they were loaded from? Otherwise, they are
  /// only marked as outdated. Tables from regions always follow their cells.
  var refreshesTables: Bool

  /// Have the initializers been evaluated?
  private(set) var hasRun = false

  private let initializer: WorkbookProgram
  private let programs: [WorkbookProgram]
  private let libraries: [WorkbookLibrary]
  private var sheetInitializers: [SheetID: WorkbookProgram] = [:]
  private let assets: (any AssetStore)?

  init(_ workbook: Workbook, assets: (any AssetStore)?, console: Console = Console()) throws {
    self.engine = try SchemeEngine(console: console)
    self.initializer = workbook.initializer
    self.programs = workbook.programs
    self.libraries = workbook.libraries
    self.assets = assets
    self.refreshesTables = workbook.settings.tableRefresh == .automatic
    self.loader = try TableLoader(self)
    try self.defineLoad(in: self.engine.env)
    for sheet in workbook.sheets {
      try self.addSheet(sheet)
    }
  }

  func sheet(_ id: SheetID) -> EngineSheet? {
    return self.sheets.first { $0.id == id }
  }

  func data(ofAsset name: String) throws -> Data {
    guard let assets = self.assets else {
      throw RuntimeError.custom("error", "there is no asset $0", [.makeString(name)])
    }
    return try assets.data(ofAsset: name)
  }

  // MARK: - Environments

  private var environments: [Env] {
    return [self.engine.env] + self.sheets.map(\.env)
  }

  /// Defines `name` in `env`. An existing definition is changed in place, so that code that was
  /// compiled before sees the new value.
  private func bind(_ name: Symbol, to value: Expr, in env: Env) {
    guard let environment = env.environment else {
      return
    }
    if case .mutable = environment.locationRef(for: name), environment.set(name, to: value) {
      return
    }
    environment.define(name, as: value)
  }

  private func symbol(_ name: String) -> Symbol {
    return self.engine.context.symbols.intern(name)
  }

  /// Adds a sheet and makes it available by name in all environments. Its initializer does not
  /// run yet.
  @discardableResult
  func addSheet(_ sheet: WorkbookSheet) throws -> EngineSheet {
    let env = try self.engine.makeEnvironment()
    let new = EngineSheet(id: sheet.id, name: sheet.name, env: env, workbook: self)
    try self.defineLoad(in: env)
    self.sheets.append(new)
    self.sheetInitializers[sheet.id] = sheet.initializer
    for other in self.environments {
      self.bind(self.symbol(sheet.name), to: .object(new), in: other)
    }
    for other in self.sheets where other !== new {
      self.bind(self.symbol(other.name), to: .object(other), in: env)
    }
    for (pos, cell) in sheet.cells {
      if let content = cell.content {
        new.set(content, at: pos)
      }
    }
    _ = new.setTables(sheet.tables)
    return new
  }

  /// Removes a sheet. Code that refers to it by name fails from now on.
  func removeSheet(_ id: SheetID) {
    guard let index = self.sheets.firstIndex(where: { $0.id == id }) else {
      return
    }
    let name = self.symbol(self.sheets.remove(at: index).name)
    self.sheetInitializers[id] = nil
    for env in self.environments {
      self.bind(name, to: .uninit(name), in: env)
    }
  }

  /// Copies what the programs of the workbook defined and imported into the environment of a
  /// sheet, since environments of LispKit have no parent. The names of sheets stay as they are.
  private func copyDefinitions(to sheet: EngineSheet) {
    guard let source = self.engine.env.environment, let target = sheet.env.environment else {
      return
    }
    let symbols = self.engine.context.symbols
    var excluded = Set(self.sheets.map { self.symbol($0.name) })
    excluded.insert(self.symbol("load"))
    excluded.insert(symbols.import)
    for name in source.boundSymbols where !excluded.contains(name) {
      // Both environments share the definitions of the libraries that all code can use
      guard source.locationRef(for: name).location != target.locationRef(for: name).location,
            let value = source[name] else {
        continue
      }
      if case .uninit = value {
        continue
      }
      self.bind(name, to: value, in: sheet.env)
    }
  }

  // MARK: - Programs

  /// Registers the libraries and evaluates the initializers of the workbook and its sheets.
  /// This is the work of an `EvaluationJob`; when it is cancelled, the remaining initializers
  /// do not run.
  func run(_ job: EvaluationJob) -> Outcome {
    self.hasRun = true
    var outcome = Outcome()
    outcome.libraries = self.registerLibraries()
    outcome.initializer = self.run(self.initializer, in: self.engine.env, sheet: nil, job)
    for sheet in self.sheets {
      outcome.sheets[sheet.id] = self.runInitializer(of: sheet, job)
    }
    // Initializers can read formulas, which were then computed too early
    self.invalidateFormulas()
    return outcome
  }

  /// Copies the definitions of the workbook to a sheet and evaluates its initializer. Returns
  /// nil if the initializer is empty.
  func runInitializer(of sheet: EngineSheet, _ job: EvaluationJob) -> SchemeEngine.Evaluation? {
    self.copyDefinitions(to: sheet)
    return self.sheetInitializers[sheet.id].flatMap {
      self.run($0, in: sheet.env, sheet: sheet, job)
    }
  }

  private func run(_ program: WorkbookProgram,
                   in env: Env,
                   sheet: EngineSheet?,
                   _ job: EvaluationJob) -> SchemeEngine.Evaluation? {
    let stopped = SchemeEngine.Evaluation(error: "The program was stopped.")
    guard !program.source.allSatisfy(\.isWhitespace) else {
      return nil
    }
    guard !job.isCancelled else {
      return stopped
    }
    let evaluation = self.engine.evaluate(program.source, syntax: program.syntax, in: env,
                                          sheet: sheet)
    return evaluation.error != nil && job.isCancelled ? stopped : evaluation
  }

  /// Defines the `load` of the app in `env`. It evaluates a program of the workbook, or an asset
  /// that contains a program, in `env`.
  private func defineLoad(in env: Env) throws {
    let load = Procedure("load", { [unowned self] (args: Arguments) throws -> (Procedure, Exprs) in
      guard args.count == 1 || args.count == 2, let name = args.first else {
        throw RuntimeError.argumentCount(of: "load", min: 1, max: 2, args: .makeList(args))
      }
      let (source, syntax) = try self.program(named: try name.asString())
      let target = args.count == 1 ? env : .global(try args[args.startIndex + 1].asEnvironment())
      let exprs = try self.engine.cs.compile(program: source,
                                             options: SchemeEngine.options(syntax))
      return try self.evaluateNext(exprs[...], in: target)
    })
    self.bind(self.symbol("load"), to: .procedure(load), in: env)
  }

  private func program(named name: String) throws -> (source: String, syntax: CSSyntax) {
    if let program = self.programs.first(where: { $0.name == name }) {
      return (program.source, program.syntax)
    }
    guard let syntax = EngineWorkbook.syntax(ofAsset: name) else {
      throw RuntimeError.custom("error", "the workbook has no program $0", [.makeString(name)])
    }
    guard let source = String(validating: try self.data(ofAsset: name), as: UTF8.self) else {
      throw RuntimeError.custom("error", "the asset $0 is not UTF-8 encoded",
                                [.makeString(name)])
    }
    return (source, syntax)
  }

  /// Returns the syntax of an asset that contains a program, or nil for other assets.
  static func syntax(ofAsset name: String) -> CSSyntax? {
    return EngineWorkbook.programExtensions[(name as NSString).pathExtension.lowercased()]
  }

  /// Compiles the first expression, followed by a call that continues with the others. Each
  /// expression is compiled after the previous ones were evaluated, so that their definitions
  /// and imports are in effect. LispKit's own `load` works in the same way.
  func evaluateNext(_ exprs: ArraySlice<Expr>, in env: Env) throws -> (Procedure, Exprs) {
    guard let expr = exprs.first else {
      return (Procedure("void", { () -> Expr in .void }), [])
    }
    var body = Expr.pair(expr, .null)
    let rest = exprs.dropFirst()
    if !rest.isEmpty {
      let next = Procedure("<loader>", { [unowned self] (_: Arguments) in
        try self.evaluateNext(rest, in: env)
      })
      body = .pair(expr, .pair(.makeList(.procedure(next)), .null))
    }
    let code = try Compiler.compile(expr: body, in: env, optimize: true)
    return (Procedure(CSContext.topLevelName, code), [])
  }

  // MARK: - Libraries

  /// Registers the libraries of the workbook; LispKit loads them when they are imported.
  /// Returns the errors.
  private func registerLibraries() -> [LibraryID: String] {
    var errors: [LibraryID: String] = [:]
    var names: Set<Expr> = []
    for library in self.libraries where !library.source.allSatisfy(\.isWhitespace) {
      do {
        let (name, declarations) = try self.definition(of: library)
        guard names.insert(name).inserted else {
          throw RuntimeError.custom("error", "the workbook has two libraries $0", [name])
        }
        try self.engine.context.libraries.register(name: name, declarations: declarations,
                                                   origin: library.id.name)
      } catch let error as RuntimeError {
        errors[library.id] = error.message
      } catch {
        errors[library.id] = error.localizedDescription
      }
    }
    return errors
  }

  private func definition(of library: WorkbookLibrary) throws -> (name: Expr, declarations: Expr) {
    let parser = Parser(symbols: self.engine.context.symbols,
                        input: TextInput(string: library.source))
    guard case .pair(.symbol(let keyword), .pair(let name, let declarations)) =
            try parser.parse().datum,
          keyword.identifier == "define-library", parser.finished else {
      throw RuntimeError.custom("error", "a library consists of a single define-library form", [])
    }
    guard case .pair(let first, _) = name else {
      throw RuntimeError.custom("error", "$0 is not the name of a library", [name])
    }
    if case .symbol(let symbol) = first,
       EngineWorkbook.reservedLibraryNames.contains(symbol.identifier) {
      throw RuntimeError.custom("error", "names of libraries cannot start with $0", [first])
    }
    return (name, declarations)
  }

  // MARK: - Changes

  /// Makes the formulas and tables pending that depend on the given cells, directly or indirectly.
  func invalidate(_ cells: [SheetID: Set<CellPosition>]) {
    var changes = EngineChanges()
    for sheet in self.sheets {
      changes.add(cells[sheet.id] ?? [], of: sheet)
    }
    self.invalidate(changes)
  }

  private func invalidate(_ changes: EngineChanges) {
    var changes = changes
    while !changes.isEmpty {
      var next = EngineChanges()
      for sheet in self.sheets {
        next.add(sheet.invalidate(dependingOn: changes), of: sheet)
        for table in sheet.tables where table.dependencies.contains(where: { changes.affect($0) }) {
          if self.refreshesTables || table.definition.source.isRegion {
            table.invalidate()
            next.add(tables: [table.definition.name], of: sheet)
          } else if !table.isOutdated {
            table.markOutdated()
          }
        }
      }
      changes = next
    }
  }

  // MARK: - Tables

  /// Replaces the tables of a sheet and makes the formulas pending that depend on changed ones.
  func setTables(_ definitions: [TableDefinition], ofSheet id: SheetID) {
    if let sheet = self.sheet(id) {
      var changes = EngineChanges()
      changes.add(tables: sheet.setTables(definitions), of: sheet)
      self.invalidate(changes)
    }
  }

  /// Makes tables pending, together with what depends on them.
  func invalidateTables(where condition: (EngineTable) -> Bool) {
    var changes = EngineChanges()
    for sheet in self.sheets {
      for table in sheet.tables where condition(table) {
        table.invalidate()
        changes.add(tables: [table.definition.name], of: sheet)
      }
    }
    self.invalidate(changes)
  }

  /// Has to be called when the data of assets has changed. `names` are their keys (see
  /// `AssetCatalog.key`).
  func assetsChanged(_ names: Set<String>) {
    let isAffected = { (table: EngineTable) in
      table.definition.source.asset.map { names.contains(AssetCatalog.key($0)) } ?? false
    }
    if self.refreshesTables {
      self.invalidateTables(where: isAffected)
    } else {
      for table in self.sheets.flatMap(\.tables) where isAffected(table) && !table.isPending {
        table.markOutdated()
      }
    }
  }

  // MARK: - Formulas

  func invalidateFormulas() {
    for sheet in self.sheets {
      sheet.invalidateFormulas()
    }
  }

  /// Inserts or deletes rows or columns of a sheet. The references of the formulas of all
  /// sheets follow the cells, but the caller sets the new regions of tables. Returns
  /// the new source of the formulas that changed.
  func apply(_ change: CSSheetChange,
             toSheet id: SheetID) -> [SheetID: [CellPosition: String]] {
    guard let changed = self.sheet(id) else {
      return [:]
    }
    changed.moveCells(change)
    var sources: [SheetID: [CellPosition: String]] = [:]
    for sheet in self.sheets {
      sources[sheet.id] = sheet.adjustFormulas(for: change, of: changed)
    }
    self.invalidateFormulas()
    self.invalidateTables { $0.dependsOnWorkbook }
    return sources
  }
}
