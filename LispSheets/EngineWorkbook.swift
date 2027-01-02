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

  /// The active views of the sheets that have one
  private(set) var views: [SheetID: EngineView] = [:]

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

  /// The names of the assets
  var assetCatalog: AssetCatalog

  /// The files for libraries that cannot read the data of assets
  let assetFiles = AssetFiles()

  /// The files that programs change directly
  let live: LiveAssets

  /// The commands, change handlers and views that programs have added
  let hooks = ProgramHooks()

  /// The environment of the formulas that find the rows of views for code
  private let viewEnv: Env

  /// Refers to `hooks`, so that the garbage collector sees them
  private let hooksEnvironment: Environment

  /// Does the running program belong to the workbook or to a sheet? Nil if no program is running
  /// that can add commands, change handlers and views, i.e. an initializer or a program that may
  /// write.
  private var scope: ProgramScope? = nil

  nonisolated enum ProgramScope {
    case workbook
    case sheet(SheetID)

    /// The scope for a sheet, or for the workbook if `sheet` is nil
    init(_ sheet: SheetID?) {
      self = sheet.map { .sheet($0) } ?? .workbook
    }
  }

  private let procedureCall: ProcedureCall

  /// The program that is running and that may write
  private(set) var writingRun: WorkbookRun? = nil

  /// The formulas that are being computed
  var computing = FormulaStack()

  /// The document when the running job started, whose cells the engine has. Nil if no job runs, so
  /// that there is no second copy of the document when the user edits it.
  var document: Workbook?

  /// The document as the running code sees it, including the changes of a program that may write
  var currentDocument: Workbook? {
    return self.writingRun?.workbook ?? self.document
  }

  /// The cell with the button that has started the running program
  private(set) var pressedButton: (sheet: EngineSheet, cell: CellPosition)? = nil

  init(_ workbook: Workbook,
       assets: (any AssetStore)?,
       live: LiveAssets = LiveAssets(),
       console: Console = Console()) throws {
    self.engine = try SchemeEngine(console: console)
    self.document = workbook
    self.initializer = workbook.initializer
    self.programs = workbook.programs
    self.libraries = workbook.libraries
    self.assets = assets
    self.live = live
    self.assetCatalog = workbook.assets
    self.hooksEnvironment = Environment(in: self.engine.context)
    self.viewEnv = try self.engine.cs.makeEnvironment(
      importing: CSContext.defaultLibraries + [WorkbookProcedures.viewLibraryName])
    self.procedureCall = try ProcedureCall(self.engine)
    self.refreshesTables = workbook.settings.tableRefresh == .automatic
    self.loader = try TableLoader(self, procedureCall: self.procedureCall)
    self.engine.procedures?.workbook = self
    self.hooksEnvironment.define(self.symbol("hooks"), as: .object(self.hooks))
    try self.defineLoad(in: self.engine.env)
    for sheet in workbook.sheets {
      try self.addSheet(sheet)
    }
  }

  func sheet(_ id: SheetID) -> EngineSheet? {
    return self.sheets.first { $0.id == id }
  }

  func data(ofAsset name: String) throws -> Data {
    if let data = try self.live.data(ofAsset: name) {
      return data
    }
    if let changed = self.writingRun?.changedAssets[AssetCatalog.key(name)] {
      guard let data = changed else {
        throw RuntimeError.custom("error", "there is no asset $0", [.makeString(name)])
      }
      return data
    }
    guard let assets = self.assets else {
      throw RuntimeError.custom("error", "there is no asset $0", [.makeString(name)])
    }
    return try assets.data(ofAsset: name)
  }

  /// Returns a file with the data of an asset. A program that may write can change the file, or
  /// create it if there is no such asset. All other code gets a file that is only for reading, and
  /// so do programs if the asset is locked. If the asset has a live file, programs that may write
  /// get this file.
  func file(ofAsset name: String) throws -> URL {
    if let run = self.writingRun, run.canWrite, !(self.assetCatalog[name]?.isLocked ?? false) {
      return try self.live.contains(name) ? self.liveFile(ofAsset: name) : run.file(ofAsset: name)
    }
    return try self.copy(ofAsset: name)
  }

  private func copy(ofAsset name: String) throws -> URL {
    guard var entry = self.currentAssetCatalog[name] else {
      throw RuntimeError.custom("error", "there is no asset $0", [.makeString(name)])
    }
    if let version = self.live.version(ofAsset: name) {
      entry.digest = version
    }
    return try self.assetFiles.copy(of: entry) {
      try self.data(ofAsset: entry.name)
    }
  }

  /// The keys of the locked assets for which the console has a message
  private var reportedCopies: Set<String> = []

  /// Returns the live file of an asset, which programs share and change directly (see
  /// `LiveAssets`). If the asset is locked, it is a copy that is only for reading.
  func liveFile(ofAsset name: String) throws -> URL {
    guard self.scope != nil, self.writingRun?.canWrite ?? true else {
      throw RuntimeError.custom("error", "only initializers, and programs that can change the " +
                                  "workbook, can use live files of assets", [])
    }
    if let entry = self.assetCatalog[name], entry.isLocked {
      if self.reportedCopies.insert(AssetCatalog.key(name)).inserted {
        // Otherwise, the user would only see that the program cannot write
        self.engine.console.startLine()
        self.engine.console.print("The asset “\(entry.name)” is locked, so live-asset-path returns a " +
          "copy that is only for reading. Unlock the asset to let programs change it.\n")
      }
      return try self.copy(ofAsset: name)
    }
    guard !(self.writingRun?.hasChanged(asset: name) ?? false) else {
      throw RuntimeError.custom("error", "the program has already changed the asset $0, or used " +
                                  "asset-path for it", [.makeString(name)])
    }
    let name = try self.checkedAssetName(name, in: self.currentAssetCatalog)
    return try self.live.open(name) {
      try self.assetCatalog[name] == nil ? nil : self.data(ofAsset: name)
    }
  }

  /// The catalog of the assets, including those that programs have just created as live files
  var currentAssetCatalog: AssetCatalog {
    var catalog = self.assetCatalog
    for name in self.live.names where catalog[name] == nil {
      catalog.set(AssetCatalog.Entry(name: name))
    }
    return catalog
  }

  /// Returns the name of the asset if there is one, or else the name for a new one.
  func checkedAssetName(_ name: String, in catalog: AssetCatalog) throws -> String {
    if let entry = catalog[name] {
      return entry.name
    }
    guard AssetCatalog.isValid(name) else {
      throw RuntimeError.custom("error", "$0 cannot be the name of an asset", [.makeString(name)])
    }
    guard !catalog.hasFolder(name) else {
      throw RuntimeError.custom("error", "$0 is a folder of the assets", [.makeString(name)])
    }
    if let file = catalog.file(blocking: name) {
      throw RuntimeError.custom("error", "the asset $0 is not a folder", [.makeString(file.name)])
    }
    return name.precomposedStringWithCanonicalMapping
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
    self.views[id] = nil
    self.hooks.removeAll(ofSheet: id)
    for env in self.environments {
      self.bind(name, to: .uninit(name), in: env)
    }
  }

  /// Takes over the names of the sheets of the document. Code that uses an old name fails from now
  /// on. Returns true if a name has changed.
  func renameSheets(like sheets: [WorkbookSheet]) -> Bool {
    let renamed = sheets.compactMap { sheet in
      self.sheet(sheet.id).flatMap { $0.name == sheet.name ? nil : ($0, sheet.name) }
    }
    // Two sheets can have swapped their names, so the old names go first
    for (sheet, _) in renamed {
      let old = self.symbol(sheet.name)
      for env in self.environments {
        self.bind(old, to: .uninit(old), in: env)
      }
    }
    for (sheet, name) in renamed {
      sheet.sheetName = name
      for env in self.environments {
        self.bind(self.symbol(name), to: .object(sheet), in: env)
      }
    }
    return !renamed.isEmpty
  }

  /// Puts the sheets into the order of the document.
  func sortSheets(like sheets: [WorkbookSheet]) {
    self.sheets = sheets.compactMap { self.sheet($0.id) }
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
    self.followLiveFiles()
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
    self.computing.removeAll()
    self.scope = ProgramScope(sheet?.id)
    defer {
      self.scope = nil
    }
    self.engine.console.startLine()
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
    // The editor shows and writes the program with the same encoding
    guard let file = TextFile(try self.data(ofAsset: name),
                              self.currentAssetCatalog[name]?.encoding) else {
      throw RuntimeError.custom("error", "the asset $0 is not text in its encoding",
                                [.makeString(name)])
    }
    return (file.text, syntax)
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

  // MARK: - Programs that write

  /// The procedure `populate` of a sheet if its initializer has defined one. A definition of the
  /// workbook, which all sheets share, does not count.
  func populateProcedure(of sheet: EngineSheet) -> Procedure? {
    let name = self.symbol("populate")
    guard case .some(.procedure(let populate)) = sheet.env.environment?[name] else {
      return nil
    }
    if case .some(.procedure(let shared)) = self.engine.env.environment?[name],
       shared === populate {
      return nil
    }
    return populate
  }

  /// Throws if the running code must not add or remove commands, change handlers and views.
  func checkHooks() throws {
    if let run = self.writingRun {
      try run.checkWriting()
    } else if self.scope == nil {
      throw RuntimeError.custom("error", "only initializers, and programs that can change the " +
                                  "workbook, can add or remove commands, change handlers and " +
                                  "views", [])
    }
  }

  /// The sheet whose commands code means that does not name a sheet; nil for the commands of the
  /// workbook. Formulas and programs of tables belong to a sheet.
  var commandSheet: SheetID? {
    if let scope = self.scope, !(self.writingRun?.isComputingFormula ?? false) {
      switch scope {
        case .workbook:
          return nil
        case .sheet(let id):
          return id
      }
    }
    return (self.engine.cs.currentSheet as? EngineSheet)?.id
  }

  /// Calls procedures one after the other, which may change `workbook`, the current content of the
  /// document. `sheet` is the current sheet, and `scope` tells to what the procedures belong.
  /// Change handlers run with their own sheet instead.
  /// Returns the run, or throws if a procedure has failed. Then, all changes are taken back.
  func perform(_ calls: [ProcedureCall.Call],
               scope: ProgramScope,
               sheet: EngineSheet,
               workbook: Workbook,
               _ job: EvaluationJob) throws -> WorkbookRun {
    // Most tables cannot be loaded while the program runs
    for table in self.sheets.flatMap(\.tables) where !job.isCancelled {
      self.loader.load(table, job)
    }
    _ = self.loader.takeInterrupted()
    guard !job.isCancelled else {
      throw CancellationError()
    }
    let run = WorkbookRun(workbook, engine: self)
    var sheet = sheet
    self.hooks.save()
    self.computing.removeAll()
    self.writingRun = run
    self.scope = scope
    var error: RuntimeError? = nil
    for call in calls where error == nil && !job.isCancelled {
      if case .handler(_, let own, _) = call {
        // An edit can change cells of two sheets
        sheet = own
        self.scope = .sheet(own.id)
      }
      if case .button(_, let sheet, let cell) = call {
        self.pressedButton = (sheet, cell)
      }
      let result = self.procedureCall.evaluate(call, sheet: sheet)
      self.pressedButton = nil
      error = result.error
      if case .expression(let expression, _) = call, let value = result.value {
        // The interpreter does not keep the value
        expression.succeed(self.text(of: value, expression.expression.syntax, sheet: sheet))
      }
    }
    if error == nil && !job.isCancelled {
      do {
        try run.finish()
      } catch let failure as RuntimeError {
        error = failure
      } catch let failure {
        error = .custom("error", failure.localizedDescription, [])
      }
    }
    run.removeFiles()
    run.flush()
    // These changes stay even if the program has failed
    self.followLiveFiles()
    self.scope = nil
    self.writingRun = nil
    if job.isCancelled || error != nil {
      self.discard(run)
    }
    // Formulas have failed if they needed a table that could not be loaded
    var changes = EngineChanges()
    for sheet in self.sheets {
      changes.add(tables: Set(sheet.tables.filter(\.isPending).map(\.definition.name)), of: sheet)
    }
    self.invalidate(changes)
    guard !job.isCancelled else {
      throw CancellationError()
    }
    if let error {
      throw error
    }
    return run
  }

  /// Returns the call that evaluates an expression in the environment of a sheet.
  func call(_ expression: ExpressionRun, sheet: EngineSheet) -> ProcedureCall.Call {
    let env = sheet.env
    return .expression(expression, body: { [unowned self] in
      let syntax = expression.expression.syntax
      let exprs = try self.engine.cs.compile(program: expression.expression.source,
                                             options: SchemeEngine.options(syntax))
      return try self.evaluateNext(exprs[...], in: env)
    })
  }

  /// Returns the text of a value for the console, or nil if there is no value.
  private func text(of value: Expr, _ syntax: CSSyntax, sheet: EngineSheet) -> String? {
    guard value != .void else {
      return nil
    }
    // Cells of this sheet are written without its name
    self.engine.cs.defaultSheet = sheet
    defer {
      self.engine.cs.defaultSheet = nil
    }
    let text = self.engine.cs.write(value, syntax: syntax)
    return text.count <= ConsoleLog.maxValueLength ? text :
      text.prefix(ConsoleLog.maxValueLength) + "…"
  }

  /// Takes back everything that the last run has changed.
  func discard(_ run: WorkbookRun) {
    self.hooks.restore()
    if !run.changedAssets.isEmpty {
      self.assetCatalog = run.original.assets
      self.assetsWritten(Set(run.changedAssets.keys))
    }
    self.reset(from: run.workbook, to: run.original)
    self.viewsChanged(in: run.original)
  }

  /// Changes the sheets from the content of `old` to that of `new`.
  private func reset(from old: Workbook, to new: Workbook) {
    var changed: [SheetID: Set<CellPosition>] = [:]
    for sheet in self.sheets {
      let oldCells = old[sheet: sheet.id]?.cells ?? [:]
      let newCells = new[sheet: sheet.id]?.cells ?? [:]
      if oldCells != newCells {
        let positions = Set(oldCells.keys).union(newCells.keys).filter {
          oldCells[$0]?.content != newCells[$0]?.content
        }
        for pos in positions {
          sheet.set(newCells[pos]?.content, at: pos)
        }
        changed[sheet.id] = positions
      }
      if let tables = new[sheet: sheet.id]?.tables, tables != old[sheet: sheet.id]?.tables {
        self.setTables(tables, ofSheet: sheet.id)
      }
    }
    self.invalidate(changed)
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

  /// The number of steps for which it is faster to go through all formulas than to index them
  private static let maxStepsWithoutIndex = 3

  /// Makes everything pending that depends on the changes, directly or indirectly, and discards
  /// the results of table invariants. Returns true if this includes the table `spared`, which stays
  /// as it is.
  @discardableResult
  private func invalidate(_ changes: EngineChanges, sparing spared: EngineTable? = nil) -> Bool {
    var isSparedAffected = false
    var changes = changes
    var step = 0
    var indices: [FormulaIndex] = []
    while !changes.isEmpty {
      step += 1
      if step == EngineWorkbook.maxStepsWithoutIndex + 1 {
        indices = self.sheets.map { $0.makeIndex() }
      }
      var next = EngineChanges()
      for (index, sheet) in self.sheets.enumerated() {
        next.add(indices.isEmpty ? sheet.invalidate(dependingOn: changes) :
                   sheet.invalidate(dependingOn: changes, index: indices[index]), of: sheet)
        for table in sheet.tables {
          let isAffected = table.dependencies.contains { changes.affect($0) }
          if table === spared {
            isSparedAffected = isSparedAffected || isAffected
          } else if isAffected && (self.refreshesTables || table.definition.source.isRegion) {
            table.invalidate()
            next.add(tables: [table.definition.name], of: sheet)
          } else {
            if isAffected && !table.isOutdated {
              table.markOutdated()
            }
            if table.isCheckAffected(by: changes) && table.discardCheck() {
              next.add(tables: [table.definition.name], of: sheet)
            }
          }
          if table.isDraftAffected(by: changes) {
            table.discardDraftChecks()
          }
        }
      }
      // Nothing depends on them
      for view in self.views.values where view.isAffected(by: changes) {
        view.invalidate()
      }
      changes = next
    }
    return isSparedAffected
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

  /// Makes everything pending that depends on a table, but not the table itself. Returns true if it
  /// also depends on itself.
  @discardableResult
  func invalidateDependents(of table: EngineTable) -> Bool {
    var changes = EngineChanges()
    changes.add(tables: [table.definition.name], of: table.sheet)
    return self.invalidate(changes, sparing: table)
  }

  /// Discards the results of table invariants that the user has asked for, and those of invariants
  /// for rows that are not saved.
  private func discardChecks(where condition: (EngineTable) -> Bool) {
    for table in self.sheets.flatMap(\.tables) where condition(table) {
      table.discardDraftChecks()
    }
    var changes = EngineChanges()
    for sheet in self.sheets {
      for table in sheet.tables where condition(table) && table.discardCheck() {
        changes.add(tables: [table.definition.name], of: sheet)
      }
    }
    self.invalidate(changes)
  }

  /// Has to be called when the data of assets has changed. `names` are their keys (see
  /// `AssetCatalog.key`).
  func assetsChanged(_ names: Set<String>, refreshing refreshed: Set<String> = []) {
    let isAffected = { (table: EngineTable) in
      table.definition.source.asset.map { names.contains(AssetCatalog.key($0)) } ?? false
    }
    if self.refreshesTables {
      self.invalidateTables(where: isAffected)
    } else {
      if !refreshed.isEmpty {
        self.invalidateTables { table in
          table.definition.source.asset.map { refreshed.contains(AssetCatalog.key($0)) } ?? false
        }
      }
      for table in self.sheets.flatMap(\.tables) where isAffected(table) && !table.isPending {
        table.markOutdated()
      }
    }
    self.discardChecks {
      AssetReference.isMentioned(names, in: $0.definition.tableInvariant?.predicate)
    }
  }

  /// Has to be called when a program has changed assets. This also makes the formulas pending that
  /// refer to them.
  func assetsWritten(_ names: Set<String>) {
    self.assetsChanged(names)
    self.invalidate(Dictionary(uniqueKeysWithValues: self.sheets.map {
      ($0.id, $0.invalidateFormulas(usingAssets: names))
    }))
  }

  /// Makes the tables and formulas pending that use assets whose live files have changed.
  func followLiveFiles() {
    let changed = self.live.follow()
    if !changed.isEmpty {
      self.assetsWritten(changed)
    }
  }

  // MARK: - Views

  /// Sets the active view of a sheet, or removes it. Returns true if its rows have to be found.
  func setView(_ input: EngineView.Input?, ofSheet id: SheetID) -> Bool {
    guard let input, let sheet = self.sheet(id) else {
      self.views[id] = nil
      return false
    }
    let old = self.views[id]
    guard old?.input != input else {
      return false
    }
    let isSame = old?.input.definition.id == input.definition.id
    self.views[id] = EngineView(input, sheet: sheet, previous: isSame ? old : nil)
    return true
  }

  /// Returns the formula for a query of a sheet (see `EngineSheet.position(ofView:)`).
  func viewFormula(_ index: Int) throws -> CSFormula {
    return try self.engine.cs.makeFormula("(compute-view \(index))",
                                          options: SchemeEngine.options(.lispkit),
                                          in: self.viewEnv)
  }

  /// Returns the names of the views of a sheet: those of the document, and then those of programs.
  func viewNames(of sheet: EngineSheet, in workbook: Workbook) -> [String] {
    return (workbook[sheet: sheet.id]?.views.map(\.name) ?? []) +
      self.hooks.views.filter { $0.sheet == sheet.id }.map(\.name)
  }

  /// Returns what a view of a sheet consists of now, or for nil the names of all views.
  func source(of name: String?, in sheet: EngineSheet) -> EngineSheet.ViewSource {
    return self.source(of: name, in: sheet, self.currentDocument ?? Workbook())
  }

  private func source(of name: String?,
                      in sheet: EngineSheet,
                      _ workbook: Workbook) -> EngineSheet.ViewSource {
    guard let name else {
      return .names(self.viewNames(of: sheet, in: workbook))
    }
    let content = workbook[sheet: sheet.id]
    let view = content?.views.first { $0.name == name } ??
      self.hooks.views.first { $0.sheet == sheet.id && $0.name == name }?.definition
    return .view(content.flatMap { content in view.map { EngineView.Input($0, in: content) } })
  }

  /// Makes the formulas pending that use views which are not the same anymore in `workbook`. Has to
  /// be called after views or the layout of sheets have changed. Returns true if there are any.
  @discardableResult
  func viewsChanged(in workbook: Workbook) -> Bool {
    var changes = EngineChanges()
    for sheet in self.sheets {
      changes.add(sheet.invalidateViewQueries { self.source(of: $0, in: sheet, workbook) },
                  of: sheet)
    }
    self.invalidate(changes)
    return !changes.isEmpty
  }

  /// Has to be called after a program has added or removed a view.
  func programViewsChanged() {
    if let document = self.currentDocument {
      self.viewsChanged(in: document)
    }
  }

  /// Returns the new expressions of the row invariants of `workbook` whose references are moved.
  /// `source` returns the new source of a formula in a sheet, or nil if it stays the same.
  private func predicates(in workbook: Workbook,
                          _ source: (CSFormula, EngineSheet) -> String?)
      -> [SheetID: [ViewID: String]] {
    var sources: [SheetID: [ViewID: String]] = [:]
    for content in workbook.sheets where !content.views.isEmpty {
      guard let sheet = self.sheet(content.id) else {
        continue
      }
      for view in content.views {
        if let invariant = view.rowInvariant, !invariant.isEmpty,
           let formula = try? self.engine.cs.makeFormula(
             invariant.predicate, options: SchemeEngine.options(invariant.syntax), in: sheet.env) {
          sources[sheet.id, default: [:]][view.id] = source(formula, sheet)
        }
      }
    }
    return sources
  }

  /// Returns the row invariants that change when rows or columns are inserted or deleted.
  func predicates(in workbook: Workbook,
                  after change: CSSheetChange,
                  toSheet id: SheetID) -> [SheetID: [ViewID: String]] {
    guard let changed = self.sheet(id) else {
      return [:]
    }
    return self.predicates(in: workbook) { formula, sheet in
      try? formula.adjusted(for: change, sheet: changed.name, formulaSheet: sheet === changed)
    }
  }

  /// Returns the row invariants that change when the user moves cells (see `sources(after:)`).
  func predicates(in workbook: Workbook, after moves: [CellMove]) -> [SheetID: [ViewID: String]] {
    guard let move = moves.first, let source = self.sheet(move.source),
          let target = self.sheet(move.target) else {
      return [:]
    }
    return self.predicates(in: workbook) { formula, sheet in
      formula.source(after: moves, from: source.name, to: target.name, sheet: sheet.name,
                     newSheet: sheet.name)
    }
  }

  /// Returns the row invariants that change when columns or rows of a sheet are moved.
  func predicates(in workbook: Workbook,
                  after plan: MovePlan,
                  ofSheet id: SheetID) -> [SheetID: [ViewID: String]] {
    guard let moved = self.sheet(id) else {
      return [:]
    }
    return self.predicates(in: workbook) { formula, sheet in
      formula.source(after: plan, ofSheet: moved.name, isInSheet: sheet === moved)
    }
  }

  /// Returns the row invariants of views that change when rows of a table are deleted. If one of them
  /// cannot follow, it stays as it is.
  func predicates(in workbook: Workbook,
                  after removal: TableRowRemoval,
                  ofSheet id: SheetID) -> [SheetID: [ViewID: String]] {
    guard let changed = self.sheet(id) else {
      return [:]
    }
    return self.predicates(in: workbook) { formula, sheet in
      (try? formula.source(ofSheet: changed.name, isInSheet: sheet === changed) {
        try removal.moved($0)
      }) ?? nil
    }
  }

  // MARK: - Formulas

  /// Makes all formulas pending, and the views, since they can use the same definitions. So can
  /// table invariants, whose results are discarded.
  func invalidateFormulas() {
    self.discardChecks { _ in true }
    for sheet in self.sheets {
      sheet.invalidateFormulas()
    }
    for view in self.views.values {
      view.invalidate()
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
    self.views[id]?.forgetRows()
    var sources: [SheetID: [CellPosition: String]] = [:]
    for sheet in self.sheets {
      sources[sheet.id] = sheet.adjustFormulas(for: change, of: changed)
    }
    self.invalidateFormulas()
    self.invalidateTables { $0.dependsOnWorkbook }
    return sources
  }

  /// Returns the new sources of the formulas that change when the user moves cells. Unlike `apply`,
  /// this changes nothing. All moves happen at once and have the same two sheets.
  func sources(after moves: [CellMove]) -> [SheetID: [CellPosition: String]] {
    guard let move = moves.first, let source = self.sheet(move.source),
          let target = self.sheet(move.target) else {
      return [:]
    }
    return Dictionary(uniqueKeysWithValues: self.sheets.map {
      ($0.id, $0.sources(after: moves, from: source.name, to: target.name))
    })
  }

  /// Returns the new sources of the formulas that change when rows of a table are deleted, for their
  /// old positions. This changes nothing. Throws an error if a formula cannot follow.
  func sources(after removal: TableRowRemoval,
               ofSheet id: SheetID) throws -> [SheetID: [CellPosition: String]] {
    guard let changed = self.sheet(id) else {
      return [:]
    }
    return Dictionary(uniqueKeysWithValues: try self.sheets.map {
      ($0.id, try $0.sources(after: removal, of: changed))
    })
  }

  /// Returns the new sources of the formulas that change when columns or rows of a sheet are moved,
  /// for their old positions. This changes nothing.
  func sources(after plan: MovePlan, ofSheet id: SheetID) -> [SheetID: [CellPosition: String]] {
    guard let moved = self.sheet(id) else {
      return [:]
    }
    return Dictionary(uniqueKeysWithValues: self.sheets.map {
      ($0.id, $0.sources(after: plan, of: moved))
    })
  }
}
