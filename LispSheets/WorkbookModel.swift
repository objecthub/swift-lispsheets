//
//  WorkbookModel.swift
//  LispSheets
//

import Foundation
import Observation
import LispKitCS

///
/// The state of a workbook for the interface: the content of the document, and what its cells
/// show. Programs and formulas are evaluated on a thread of their own, one job at a time, so
/// the interface stays responsive.
///
/// The document changes first, and the engine follows. While a job runs, the engine belongs to
/// it. Cells can still be edited; the engine gets the changes when it is free. They interrupt
/// a recalculation, which continues afterwards, but not a program, whose effects cannot be
/// repeated. Sheets and programs can be changed in the same way. Only inserting and deleting
/// rows and columns waits until the engine is free, since it finds the references of formulas.
///
/// Every change of the document registers an action with `undoManager`. The system also relies
/// on this to know that the document has to be saved.
///
/// Formulas can call the same procedures as programs, e.g. `delete-file`. Neither runs in a
/// workbook that comes from a file until the user trusts its code (see `isTrusted`).
///
@Observable
final class WorkbookModel {

  nonisolated enum Activity {
    case idle
    /// The engine is being created
    case loading
    case runningPrograms
    case calculating
  }

  nonisolated enum Status {
    /// The cell is a value, or its formula was computed or has failed
    case current
    /// The formula is going to be computed
    case calculating
    /// The user stopped the formula. It is computed again when it is changed, when the programs
    /// run, or with `recalculate`.
    case stopped
    /// The recalculation was stopped before it reached the formula
    case notCalculated
    /// The formula is not computed until the user trusts the workbook
    case needsTrust
  }

  nonisolated enum ModelError: LocalizedError, Equatable {
    case notTrusted
    case notLoaded
    case unknownSheet
    case invalidSheetName(String)
    case duplicateSheetName(String)
    case invalidChange
    case damaged(WorkbookBundle.Part)
    case unknownTable
    case invalidTableName(String)
    case duplicateTableName(String)
    case unknownFileType(String)

    var errorDescription: String? {
      switch self {
        case .notTrusted:
          return "The code of this workbook does not run until you trust it."
        case .notLoaded:
          return "The interpreter could not be started."
        case .unknownSheet:
          return "The sheet does not exist any more."
        case .invalidSheetName(let name):
          return "“\(name)” cannot be the name of a sheet."
        case .duplicateSheetName(let name):
          return "The workbook already has a sheet “\(name)”."
        case .invalidChange:
          return "These rows or columns cannot be changed."
        case .damaged(let part):
          return "The \(part.title) is damaged and cannot be changed."
        case .unknownTable:
          return "The table does not exist any more."
        case .invalidTableName(let name):
          return "“\(name)” cannot be the name of a table."
        case .duplicateTableName(let name):
          return "The sheet already has a table “\(name)”."
        case .unknownFileType(let name):
          return "“\(name)” is not a CSV, TSV, JSON, YAML or SQLite file."
      }
    }
  }

  /// The content of the document
  private(set) var workbook: Workbook {
    didSet {
      self.lastInput = nil
    }
  }

  /// The last result of `input(at:sheet:)`, until the workbook changes
  @ObservationIgnored
  private var lastInput: (pos: CellPosition, sheet: SheetID, text: String?)? = nil

  /// What the cells with content show
  private(set) var states: [SheetID: [CellPosition: CellState]] = [:]

  /// What the interface shows of the tables
  private(set) var tableStates: [TableID: TableState] = [:]

  /// What programs and formulas printed since the programs were started
  private(set) var output = ""

  /// The outcome of the last run of the programs
  private(set) var outcome = EngineWorkbook.Outcome()

  /// Did the code of programs or libraries change since they ran?
  private(set) var needsRun = false

  /// The reason why the interpreter could not be started
  private(set) var loadError: String? = nil

  /// What is being evaluated
  private(set) var activity: Activity = .idle

  /// Did the user cancel the activity, which has not ended yet?
  private(set) var isStopping = false

  /// May programs and formulas run? False for a workbook from a file with code that the user
  /// has not trusted yet.
  private(set) var isTrusted: Bool

  /// Formulas that the user stopped
  private var stopped: [SheetID: Set<CellPosition>] = [:]

  /// Changes are registered here, so that the user can undo them
  @ObservationIgnored weak var undoManager: UndoManager? = nil

  /// The console of the running or last job. It is released together with the engine.
  @ObservationIgnored private(set) var console = Console()

  @ObservationIgnored private var engine: EngineWorkbook? = nil
  @ObservationIgnored private let assets: WorkbookAssets
  @ObservationIgnored private let codeTrust: CodeTrust

  /// The running job
  @ObservationIgnored private var job: EvaluationJob? = nil

  /// Cells that changed in the document but not yet in the engine
  @ObservationIgnored private var edited: [SheetID: Set<CellPosition>] = [:]

  /// Sheets whose table definitions changed in the document but not yet in the engine
  @ObservationIgnored private var editedTables: Set<SheetID> = []

  /// The keys of assets whose data changed in the document but not yet in the engine
  @ObservationIgnored private var editedAssets: Set<String> = []

  /// Were sheets added to or removed from the document, but not yet in the engine?
  @ObservationIgnored private var hasNewSheets = false

  /// Actions waiting for the engine, in the order in which they were requested
  @ObservationIgnored private var waiting: [() -> Void] = []
  @ObservationIgnored private var isRunningActions = false

  /// Do pending formulas need to be computed once the engine is free?
  @ObservationIgnored private var needsRecalculation = false

  /// Was the recalculation cancelled for a change rather than by the user?
  @ObservationIgnored private var isInterrupted = false

  @ObservationIgnored private var idleContinuations: [CheckedContinuation<Void, Never>] = []

  /// Creates a new workbook. Its code is written by the user, so it is trusted.
  init(_ workbook: Workbook = Workbook(),
       assets: (any AssetStore)? = nil,
       codeTrust: CodeTrust = CodeTrust()) {
    self.workbook = workbook
    self.assets = WorkbookAssets(saved: assets)
    self.codeTrust = codeTrust
    self.isTrusted = true
    self.showWorkbook(results: [:])
    self.load()
  }

  /// Opens a workbook that comes from a file. If it has no code, or code that the user trusted
  /// before, its initializers run and its formulas are computed. Otherwise, nothing runs until
  /// `trust` is called. Until then, the formulas show the `results` from the last time.
  init(opening workbook: Workbook,
       results: [SheetID: SheetResults] = [:],
       assets: (any AssetStore)? = nil,
       codeTrust: CodeTrust = CodeTrust()) {
    self.workbook = workbook
    self.assets = WorkbookAssets(saved: assets)
    self.codeTrust = codeTrust
    self.isTrusted = false
    self.showWorkbook(results: results)
    self.isTrusted = self.hasTrustedCode
    self.load()
  }

  /// Replaces the whole document, e.g. because its file was changed by another device. This
  /// cannot be undone. Running programs are stopped. New code needs consent again.
  func reload(_ workbook: Workbook, results: [SheetID: SheetResults] = [:]) {
    let code = self.code
    self.undoManager?.removeAllActions(withTarget: self)
    self.assets.reset()
    self.workbook = workbook
    self.showWorkbook(results: results)
    self.isTrusted = self.isTrusted && self.code == code || self.hasTrustedCode
    self.forgetEdits()
    self.waiting.append {
      // The job that ends now may have shown results of the old content
      self.showWorkbook(results: results)
      self.load()
    }
    self.job?.cancel()
    self.runWaitingActions()
  }

  /// Sets the states of all cells to what they show until they are computed.
  private func showWorkbook(results: [SheetID: SheetResults]) {
    self.states = [:]
    self.tableStates = [:]
    for sheet in self.workbook.sheets {
      self.states[sheet.id] = sheet.cells.reduce(into: [:]) { states, cell in
        states[cell.key] = cell.value.content.map {
          WorkbookModel.preliminaryState(of: $0, result: results[sheet.id]?.cells[cell.key])
        }
      }
    }
  }

  deinit {
    self.job?.cancel()
  }

  // MARK: - Trust

  /// The code of the workbook for a review by the user and for recognizing the code again:
  /// programs, libraries, assets with programs, the programs and invariants of tables, and the
  /// formulas with their positions. Empty
  /// if there is no code.
  var code: [String] {
    var code: [String] = []
    func add(_ title: String, _ source: String) {
      if !source.allSatisfy(\.isWhitespace) {
        code.append("\(title): \(source)")
      }
    }
    add("Workbook", self.workbook.initializer.source)
    for program in self.workbook.programs {
      add("Program \(program.name)", program.source)
    }
    for library in self.workbook.libraries {
      add("Library", library.source)
    }
    for asset in self.workbook.assets.entries
        where EngineWorkbook.syntax(ofAsset: asset.name) != nil {
      let data = try? self.assets.data(ofAsset: asset.name)
      add("Asset \(asset.name)", data.map { String(decoding: $0, as: UTF8.self) } ?? "?")
    }
    for sheet in self.workbook.sheets {
      add("Sheet \(sheet.name)", sheet.initializer.source)
      for table in sheet.tables {
        if case .program(let source, _) = table.source {
          add("Table \(sheet.name).\(table.name)", source)
        }
        if let invariant = table.invariant {
          add("Invariant of \(sheet.name).\(table.name)", invariant.predicate)
        }
      }
    }
    for sheet in self.workbook.sheets {
      for (pos, cell) in sheet.cells.sorted(by: { $0.key < $1.key }) {
        if case .formula = cell.content, let input = cell.content?.input {
          code.append("\(sheet.name).\(pos): \(input)")
        }
      }
    }
    return code
  }

  private var hasTrustedCode: Bool {
    let code = self.code
    return code.isEmpty || self.codeTrust.isTrusted(CodeTrust.fingerprint(of: code))
  }

  /// Call this only when the user agreed to run the code of the workbook. The consent is
  /// remembered for exactly this code. It does not cover other files that the code loads.
  func trust() {
    guard !self.isTrusted else {
      return
    }
    self.isTrusted = true
    self.rememberTrust()
    self.waiting.append { self.load() }
    self.runWaitingActions()
  }

  /// To be called after the workbook was saved, so that a trusted workbook with changed code
  /// does not need consent when it is opened again.
  func rememberTrust() {
    let code = self.code
    if self.isTrusted && !code.isEmpty {
      self.codeTrust.trust(CodeTrust.fingerprint(of: code))
    }
  }

  // MARK: - Undo

  /// The document before or after a change of more than some cells. The states show the last
  /// results until the formulas are computed again.
  private struct Revision {
    let workbook: Workbook
    let states: [SheetID: [CellPosition: CellState]]
  }

  private var revision: Revision {
    return Revision(workbook: self.workbook, states: self.states)
  }

  private func registerUndo(_ actionName: String, _ undo: @escaping (WorkbookModel) -> Void) {
    self.undoManager?.registerUndo(withTarget: self, handler: undo)
    self.undoManager?.setActionName(actionName)
  }

  private func registerRestoring(_ revision: Revision, _ actionName: String) {
    self.registerUndo(actionName) { model in
      model.change(actionName, to: revision)
    }
  }

  /// Changes sheets, programs or libraries of the document. The engine follows when it is free.
  private func change(_ actionName: String, _ change: (inout Workbook) throws -> Void) rethrows {
    var workbook = self.workbook
    try change(&workbook)
    self.change(actionName, to: Revision(workbook: workbook, states: self.states))
  }

  private func change(_ actionName: String, to revision: Revision) {
    self.registerRestoring(self.revision, actionName)
    let old = self.workbook
    let new = revision.workbook
    self.workbook = new
    self.needsRun = self.needsRun || new.initializer != old.initializer ||
      new.programs != old.programs || new.libraries != old.libraries
    if new.assets != old.assets {
      self.editedAssets.formUnion(self.assets.update(from: old.assets, to: new.assets))
    }
    for sheet in new.sheets {
      let oldSheet = old[sheet: sheet.id]
      let oldCells = oldSheet?.cells ?? [:]
      if let oldSheet {
        self.needsRun = self.needsRun || sheet.initializer != oldSheet.initializer
        if sheet.tables != oldSheet.tables {
          self.editedTables.insert(sheet.id)
        }
      } else {
        self.hasNewSheets = true
        self.states[sheet.id] = [:]
      }
      if sheet.cells != oldCells {
        for pos in Set(sheet.cells.keys).union(oldCells.keys)
            where sheet.cells[pos] != oldCells[pos] {
          self.showEdited(pos, sheet: sheet, previous: revision.states[sheet.id]?[pos])
        }
      }
    }
    for sheet in old.sheets where new[sheet: sheet.id] == nil {
      self.hasNewSheets = true
      self.states[sheet.id] = nil
      self.stopped[sheet.id] = nil
      self.edited[sheet.id] = nil
      self.editedTables.remove(sheet.id)
      self.outcome.sheets[sheet.id] = nil
    }
    self.interruptRecalculation()
    self.runWaitingActions()
  }

  /// Shows the changed content of a cell, and marks it for the engine. A formula shows the
  /// result in `previous` until it is computed.
  private func showEdited(_ pos: CellPosition, sheet: WorkbookSheet, previous: CellState?) {
    var state = sheet.cells[pos]?.content.map { WorkbookModel.preliminaryState(of: $0) }
    if state?.isPending ?? false, let previous {
      state?.text = previous.text
      state?.error = previous.error
    }
    self.states[sheet.id, default: [:]][pos] = state
    self.stopped[sheet.id]?.remove(pos)
    self.edited[sheet.id, default: []].insert(pos)
  }

  // MARK: - Cells

  func state(of pos: CellPosition, sheet id: SheetID) -> CellState? {
    return self.states[id]?[pos]
  }

  func status(of pos: CellPosition, sheet id: SheetID) -> Status {
    guard let state = self.state(of: pos, sheet: id), state.isPending else {
      return .current
    }
    if !self.isTrusted {
      return .needsTrust
    } else if self.stopped[id]?.contains(pos) ?? false {
      return .stopped
    }
    return self.activity == .idle || self.isStopping ? .notCalculated : .calculating
  }

  /// Returns the text for editing a cell, or nil if it is empty or cannot be edited as text (see
  /// `CellContent.input`). The interface asks for the text of the selected cell again and again,
  /// so it is kept. It is not part of the document, since it follows from the content.
  func input(at pos: CellPosition, sheet id: SheetID) -> String? {
    // This also makes views depend on the workbook if the text is known
    let content = self.workbook[sheet: id]?.cells[pos]?.content
    if let last = self.lastInput, last.pos == pos && last.sheet == id {
      return last.text
    }
    let text = content?.input
    self.lastInput = (pos, id, text)
    return text
  }

  /// Sets a cell to `input`, as if it was typed (see `CellContent.init(input:)`). Throws an
  /// `InputError` for a formula with a syntax error, which leaves the cell unchanged. The
  /// document changes at once; dependent formulas are computed later.
  func setCell(_ input: String, at pos: CellPosition, sheet id: SheetID) throws {
    // The text that the user typed before must not get lost when a cell stays unchanged
    if self.input(at: pos, sheet: id) == input {
      return
    }
    try self.setContent(try CellContent(input: input), at: pos, sheet: id)
  }

  func setContent(_ content: CellContent?, at pos: CellPosition, sheet id: SheetID) throws {
    let index = try self.index(of: id)
    try self.checkUndamaged(.sheet(id))
    var cell = self.workbook.sheets[index].cells[pos] ?? Cell()
    guard cell.content != content else {
      return
    }
    cell.content = content
    self.replaceCells([pos: cell], ofSheet: id, content == nil ? "Clear Cell" : "Edit Cell")
  }

  /// Replaces cells of a sheet. An empty cell removes what is there. Unlike `change`, this does
  /// not keep a copy of the whole sheet for undo.
  private func replaceCells(_ cells: [CellPosition: Cell],
                            ofSheet id: SheetID,
                            _ actionName: String) {
    guard let index = self.workbook.sheets.firstIndex(where: { $0.id == id }) else {
      return
    }
    var old: [CellPosition: Cell] = [:]
    for (pos, cell) in cells {
      old[pos] = self.workbook.sheets[index].cells[pos] ?? Cell()
      self.workbook.sheets[index].cells[pos] = cell.isEmpty ? nil : cell
      let text = CellState(text: self.state(of: pos, sheet: id)?.text ?? "")
      self.showEdited(pos, sheet: self.workbook.sheets[index], previous: text)
    }
    self.registerUndo(actionName) { model in
      model.replaceCells(old, ofSheet: id, actionName)
    }
    self.interruptRecalculation()
    self.runWaitingActions()
  }

  /// Inserts or deletes rows or columns. Formulas follow the moved cells. Returns when the
  /// document has changed.
  func apply(_ change: CSSheetChange, toSheet id: SheetID) async throws {
    guard change.isValid else {
      throw ModelError.invalidChange
    }
    try await self.whenFree {
      let index = try self.index(of: id)
      for sheet in self.workbook.sheets {
        try self.checkUndamaged(.sheet(sheet.id))
      }
      guard let engine = self.engine else {
        throw ModelError.notLoaded
      }
      self.registerRestoring(self.revision, change.actionName)
      self.workbook.sheets[index].apply(change)
      for (id, sources) in engine.apply(change, toSheet: id) {
        let index = try self.index(of: id)
        for (pos, source) in sources {
          if case .formula(_, let syntax) = self.workbook.sheets[index].cells[pos]?.content {
            self.workbook.sheets[index].cells[pos]?.content = .formula(source, syntax: syntax)
          }
        }
      }
      engine.setTables(self.workbook.sheets[index].tables, ofSheet: id)
      self.states[id] = change.moved(self.states[id] ?? [:])
      self.stopped[id] = Set((self.stopped[id] ?? []).compactMap { change.adjusted($0) })
      self.refresh()
      self.needsRecalculation = true
    }
  }

  private func index(of id: SheetID) throws -> Int {
    guard let index = self.workbook.sheets.firstIndex(where: { $0.id == id }) else {
      throw ModelError.unknownSheet
    }
    return index
  }

  private func checkUndamaged(_ part: WorkbookBundle.Part) throws {
    if self.workbook.damagedParts.contains(part) {
      throw ModelError.damaged(part)
    }
  }

  /// What a cell shows until the engine has read it
  private static func preliminaryState(of content: CellContent,
                                       result: SheetResults.Result? = nil) -> CellState {
    switch content {
      case .value(let value, _):
        return CellState(text: String(value.text.prefix(CellState.maxLength)))
      case .unavailable:
        return CellState(error: CellContent.unavailableMessage)
      case .formula:
        switch result {
          case .none:
            return CellState(isPending: true)
          case .value(let text):
            return CellState(text: text, isPending: true)
          case .error(let message):
            return CellState(error: message, isPending: true)
        }
    }
  }

  // MARK: - Sheets

  /// Adds an empty sheet and returns its identifier.
  @discardableResult
  func addSheet(named name: String) throws -> SheetID {
    let sheet = WorkbookSheet(name: name)
    try self.addSheet(sheet)
    return sheet.id
  }

  /// Adds a sheet. If the programs of the workbook have run, the initializer of the sheet runs
  /// next.
  func addSheet(_ sheet: WorkbookSheet) throws {
    guard !sheet.name.allSatisfy(\.isWhitespace) else {
      throw ModelError.invalidSheetName(sheet.name)
    }
    guard !self.workbook.sheets.contains(where: { $0.name == sheet.name }) else {
      throw ModelError.duplicateSheetName(sheet.name)
    }
    self.change("Add Sheet") { workbook in
      workbook.sheets.append(sheet)
    }
  }

  /// Removes a sheet. Formulas that refer to it fail.
  func removeSheet(_ id: SheetID) throws {
    let index = try self.index(of: id)
    self.change("Delete Sheet") { workbook in
      workbook.sheets.remove(at: index)
      workbook.damagedParts.subtract(WorkbookBundle.Part.all(ofSheet: id))
    }
  }

  // MARK: - Tables

  /// Returns what the interface shows of a table. A table that has no state yet is pending.
  func tableState(_ id: TableID) -> TableState {
    return self.tableStates[id] ?? TableState(isPending: true)
  }

  /// Adds a table to a sheet.
  func addTable(_ table: TableDefinition, toSheet id: SheetID) throws {
    let index = try self.checkTable(table, sheet: id)
    self.change("Add Table") { workbook in
      workbook.sheets[index].tables.append(table)
    }
  }

  /// Replaces the definition of the table that has the identifier of `table`.
  func setTable(_ table: TableDefinition, ofSheet id: SheetID) throws {
    let index = try self.checkTable(table, sheet: id)
    guard let position = self.workbook.sheets[index].tables.firstIndex(where: {
      $0.id == table.id
    }) else {
      throw ModelError.unknownTable
    }
    guard self.workbook.sheets[index].tables[position] != table else {
      return
    }
    self.change("Edit Table") { workbook in
      workbook.sheets[index].tables[position] = table
    }
  }

  /// Removes a table. If `includingAsset` is true, the file that it was read from is removed, too.
  func removeTable(_ id: TableID,
                   ofSheet sheetID: SheetID,
                   includingAsset: Bool = false) throws {
    let index = try self.index(of: sheetID)
    try self.checkUndamaged(.sheet(sheetID))
    guard let table = self.workbook.sheets[index].tables.first(where: { $0.id == id }) else {
      throw ModelError.unknownTable
    }
    let asset = includingAsset ? table.source.asset : nil
    if let asset {
      // Undo needs its data after the file was removed
      try self.assets.keep(asset)
    }
    self.change("Delete Table") { workbook in
      workbook.sheets[index].tables.removeAll { $0.id == id }
      if let asset {
        workbook.assets.remove(asset)
      }
    }
  }

  /// Is the asset of a table only used by this table?
  func isOnlyUser(_ table: TableDefinition) -> Bool {
    guard let asset = table.source.asset, self.workbook.assets[asset] != nil else {
      return false
    }
    let key = AssetCatalog.key(asset)
    return !self.workbook.sheets.flatMap(\.tables).contains {
      $0.id != table.id && $0.source.asset.map { AssetCatalog.key($0) } == key
    }
  }

  /// Adds a file to the assets, and a table with its content to a sheet. Its columns are those of
  /// the file. Of a database, this is the first table. Returns the identifier of the table.
  @discardableResult
  func importTable(from data: Data, fileName: String, toSheet id: SheetID) throws -> TableID {
    let asset = self.unusedName(fileName) { self.workbook.assets[$0] != nil }
    guard AssetCatalog.isValid(asset) else {
      throw WorkbookBundle.BundleError.invalidAssetName(asset)
    }
    guard var source = TableReader.source(forAsset: asset) else {
      throw ModelError.unknownFileType(fileName)
    }
    if case .sqliteTable = source {
      source = .sqliteTable(asset: asset, table: try DatabaseReader(data).tableNames().first ?? "")
    }
    let baseName = (fileName as NSString).deletingPathExtension
    let table = TableDefinition(name: self.newTableName(baseName, sheet: id), source: source)
    let index = try self.checkTable(table, sheet: id)
    let entry = self.assets.add(data, name: asset)
    self.change("Import Table") { workbook in
      workbook.assets.set(entry)
      workbook.sheets[index].tables.append(table)
    }
    return table.id
  }

  /// Returns a name for a new table that is similar to `name` and that formulas can use.
  func newTableName(_ name: String, sheet id: SheetID) -> String {
    var words = name.split { !$0.isLetter && !$0.isNumber }.joined(separator: "_")
    if !(words.first?.isLetter ?? false) || CellPosition(words) != nil {
      words = "Table" + words
    }
    let tables = self.workbook[sheet: id]?.tables ?? []
    return self.unusedName(words) { name in
      tables.contains { $0.name == name }
    }
  }

  /// Appends a number to `name`, before its extension, if the name is used.
  private func unusedName(_ name: String, isUsed: (String) -> Bool) -> String {
    let fileExtension = (name as NSString).pathExtension
    let base = (name as NSString).deletingPathExtension
    var (result, number) = (name, 2)
    while isUsed(result) {
      result = "\(base)\(number)" + (fileExtension.isEmpty ? "" : "." + fileExtension)
      number += 1
    }
    return result
  }

  /// The names of the tables of a database, for choosing one
  func databaseTables(ofAsset name: String) throws -> [String] {
    return try DatabaseReader(try self.assets.data(ofAsset: name)).tableNames()
  }

  /// Loads tables again: a single one, or all tables if `id` is nil. Also computes the formulas
  /// that depend on them. Without trust, only tables from assets are loaded.
  func refreshTables(_ id: TableID? = nil) async throws {
    try await self.whenFree {
      self.engine?.invalidateTables { id == nil || $0.definition.id == id }
      self.refresh()
      self.needsRecalculation = true
    }
  }

  func setTableRefresh(_ refresh: WorkbookSettings.TableRefresh) {
    if refresh != self.workbook.settings.tableRefresh {
      self.change("Change Table Refresh") { workbook in
        workbook.settings.tableRefresh = refresh
      }
    }
  }

  /// The data of new and changed assets, to be saved with the document
  var newAssets: [String: Data] {
    return self.assets.newAssets
  }

  /// Can `table` be in the sheet? Returns the position of the sheet.
  private func checkTable(_ table: TableDefinition, sheet id: SheetID) throws -> Int {
    let index = try self.index(of: id)
    try self.checkUndamaged(.sheet(id))
    // `Data.A1` is a cell
    guard !table.name.allSatisfy(\.isWhitespace), CellPosition(table.name) == nil else {
      throw ModelError.invalidTableName(table.name)
    }
    guard !self.workbook.sheets[index].tables.contains(where: {
      $0.id != table.id && $0.name == table.name
    }) else {
      throw ModelError.duplicateTableName(table.name)
    }
    return index
  }

  // MARK: - Programs

  /// Changes the source of a program, a library or the initializer of a sheet. It takes effect
  /// when the programs run the next time.
  func setSource(_ source: String,
                 syntax: CSSyntax? = nil,
                 of part: WorkbookBundle.Part) throws {
    try self.checkUndamaged(part)
    func set(_ program: inout WorkbookProgram) {
      program.source = source
      program.syntax = syntax ?? program.syntax
    }
    var workbook = self.workbook
    switch part {
      case .program(workbook.initializer.id):
        set(&workbook.initializer)
      case .program(let id):
        if let index = workbook.programs.firstIndex(where: { $0.id == id }) {
          set(&workbook.programs[index])
        }
      case .library(let id):
        if let index = workbook.libraries.firstIndex(where: { $0.id == id }) {
          workbook.libraries[index].source = source
        }
      case .sheetInitializer(let id):
        // Its syntax is in the file of the sheet
        try self.checkUndamaged(.sheet(id))
        set(&workbook.sheets[try self.index(of: id)].initializer)
      default:
        preconditionFailure("the \(part.title) is not code")
    }
    if workbook != self.workbook {
      self.change("Edit Program") { $0 = workbook }
    }
  }

  func addProgram(_ program: WorkbookProgram) {
    self.change("Add Program") { workbook in
      workbook.programs.append(program)
    }
  }

  func addLibrary(_ library: WorkbookLibrary) {
    self.change("Add Library") { workbook in
      workbook.libraries.append(library)
    }
  }

  func removeProgram(_ id: ProgramID) {
    self.change("Delete Program") { workbook in
      workbook.programs.removeAll { $0.id == id }
      workbook.damagedParts.remove(.program(id))
    }
  }

  func removeLibrary(_ id: LibraryID) {
    self.change("Delete Library") { workbook in
      workbook.libraries.removeAll { $0.id == id }
      workbook.damagedParts.remove(.library(id))
    }
  }

  // MARK: - Evaluation

  /// The outcome of the initializer of the workbook; nil if it is empty or has not run
  var evaluation: SchemeEngine.Evaluation? {
    return self.outcome.initializer
  }

  /// Runs the initializers of the workbook and its sheets in a new interpreter and then
  /// computes all formulas. Returns when the run has been started. Throws if the workbook is
  /// not trusted.
  func runPrograms() async throws {
    guard self.isTrusted else {
      throw ModelError.notTrusted
    }
    try await self.whenFree {
      self.load()
    }
  }

  /// Loads all tables and computes all formulas again, including stopped ones. Throws if
  /// the workbook is not trusted.
  func recalculate() async throws {
    guard self.isTrusted else {
      throw ModelError.notTrusted
    }
    try await self.whenFree {
      self.stopped = [:]
      self.engine?.invalidateFormulas()
      self.engine?.invalidateTables { _ in true }
      self.refresh()
      self.needsRecalculation = true
    }
  }

  /// Stops the programs or the recalculation. After programs, the formulas are still computed.
  func stop() {
    guard let job = self.job else {
      return
    }
    self.isStopping = true
    job.cancel()
  }

  /// Returns when nothing is being evaluated and nothing waits for the engine.
  func waitUntilIdle() async {
    guard self.activity != .idle else {
      return
    }
    await withCheckedContinuation { continuation in
      self.idleContinuations.append(continuation)
    }
  }

  /// The results of the formulas of a sheet, to be cached in the document. Formulas without a
  /// known result are left out.
  func results(ofSheet id: SheetID) -> SheetResults {
    var results = SheetResults()
    for (pos, cell) in self.workbook[sheet: id]?.cells ?? [:] {
      if case .formula = cell.content, let state = self.state(of: pos, sheet: id),
         !state.isPending || !state.text.isEmpty || state.error != nil {
        results.cells[pos] = state.error.map { .error($0) } ?? .value(state.text)
      }
    }
    return results
  }

  /// Performs `action` when the engine is free: right away, or after the running job.
  private func whenFree(_ action: @escaping () throws -> Void) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      self.waiting.append {
        continuation.resume(with: Result { try action() })
      }
      self.interruptRecalculation()
      self.runWaitingActions()
    }
  }

  private func interruptRecalculation() {
    if self.activity == .calculating, let job = self.job {
      self.isInterrupted = true
      job.cancel()
    }
  }

  private func runWaitingActions() {
    guard !self.isRunningActions else {
      return
    }
    self.isRunningActions = true
    self.updateEngine()
    while self.activity == .idle && !self.waiting.isEmpty {
      self.waiting.removeFirst()()
    }
    self.isRunningActions = false
    if self.activity == .idle && self.needsRecalculation {
      self.needsRecalculation = false
      self.startRecalculation()
    }
    if self.activity == .idle {
      let continuations = self.idleContinuations
      self.idleContinuations = []
      continuations.forEach { $0.resume() }
    }
  }

  private func forgetEdits() {
    self.edited = [:]
    self.editedTables = []
    self.editedAssets = []
    self.hasNewSheets = false
  }

  /// Transfers changed sheets, edited cells and changed tables to the engine if it is free. If
  /// the programs have run, the initializers of new sheets run next.
  private func updateEngine() {
    let refreshesTables = self.workbook.settings.tableRefresh == .automatic
    guard self.activity == .idle, let engine = self.engine,
          self.hasNewSheets || !self.edited.isEmpty || !self.editedTables.isEmpty ||
            !self.editedAssets.isEmpty || engine.refreshesTables != refreshesTables else {
      return
    }
    if engine.refreshesTables != refreshesTables {
      engine.refreshesTables = refreshesTables
      if refreshesTables {
        engine.invalidateTables { $0.isOutdated }
      }
    }
    var added: [EngineSheet] = []
    if self.hasNewSheets {
      self.hasNewSheets = false
      for sheet in engine.sheets where self.workbook[sheet: sheet.id] == nil {
        engine.removeSheet(sheet.id)
      }
      for sheet in self.workbook.sheets where engine.sheet(sheet.id) == nil {
        do {
          added.append(try engine.addSheet(sheet))
        } catch {
          self.loadError = error.localizedDescription
        }
      }
      // Formulas may have failed because there was no sheet of this name
      engine.invalidateFormulas()
      engine.invalidateTables { $0.dependsOnWorkbook }
    }
    for id in self.editedTables {
      engine.setTables(self.workbook[sheet: id]?.tables ?? [], ofSheet: id)
    }
    self.editedTables = []
    engine.assetsChanged(self.editedAssets)
    self.editedAssets = []
    let edited = self.edited
    self.edited = [:]
    for (id, positions) in edited {
      if let sheet = engine.sheet(id) {
        let cells = self.workbook[sheet: id]?.cells ?? [:]
        for pos in positions {
          sheet.set(cells[pos]?.content, at: pos)
        }
      }
    }
    engine.invalidate(edited)
    self.refresh()
    self.needsRecalculation = true
    if engine.hasRun && !added.isEmpty {
      self.runInitializers(of: added, engine)
    }
  }

  /// Updates the states of changed cells and tables from the engine, which must be free.
  private func refresh() {
    self.refreshTableStates()
    for sheet in self.engine?.sheets ?? [] where self.workbook[sheet: sheet.id] != nil {
      var states = self.states[sheet.id] ?? [:]
      for pos in sheet.takeChanges() {
        states[pos] = sheet.state(at: pos, previous: states[pos])
      }
      self.states[sheet.id] = states
    }
  }

  private func refreshTableStates() {
    guard let engine = self.engine else {
      return
    }
    var states: [TableID: TableState] = [:]
    for table in engine.sheets.flatMap(\.tables) {
      let previous = self.tableStates[table.definition.id]
      states[table.definition.id] = table.takeChange(previous: previous) ?? previous
    }
    if states != self.tableStates {
      self.tableStates = states
    }
  }

  /// Creates the engine and, if the workbook is trusted, runs the initializers.
  private func load() {
    let console = Console()
    let load = Load(self.workbook, assets: self.assets, console: console, runs: self.isTrusted)
    // The new engine gets the current content of the document
    self.forgetEdits()
    self.engine = nil
    self.console = console
    self.stopped = [:]
    self.outcome = EngineWorkbook.Outcome()
    self.needsRun = false
    self.loadError = nil
    self.start(self.isTrusted ? .runningPrograms : .loading, work: { load.run($0) },
               update: { _ in }, completion: { model in
      model.engine = load.engine
      model.loadError = load.error
      model.outcome = load.outcome
      model.refresh()
      model.needsRecalculation = true
    })
  }

  private func runInitializers(of sheets: [EngineSheet], _ engine: EngineWorkbook) {
    let run = InitializerRun(engine: engine, sheets: sheets)
    self.start(.runningPrograms, work: { run.run($0) }, update: { _ in }, completion: { model in
      for (id, evaluation) in run.evaluations where model.workbook[sheet: id] != nil {
        model.outcome.sheets[id] = evaluation
      }
      engine.invalidateFormulas()
      engine.invalidateTables { $0.dependsOnWorkbook }
      model.refresh()
      model.needsRecalculation = true
    })
  }

  private func startRecalculation() {
    guard let engine = self.engine else {
      return
    }
    // Tables from assets can be shown without running code of the workbook
    let runsCode = self.isTrusted
    let tables = engine.sheets.flatMap(\.tables).filter {
      $0.isPending && (runsCode || $0.definition.source.asset != nil)
    }
    let targets = !runsCode ? [] : engine.sheets.flatMap { sheet in
      sheet.pendingCells
        .filter { !(self.stopped[sheet.id]?.contains($0) ?? false) }
        .map { Recalculation.Target(sheet: sheet, position: $0) }
    }
    guard !targets.isEmpty || !tables.isEmpty else {
      return
    }
    let recalculation = Recalculation(targets: targets, tables: tables, loader: engine.loader,
                                      runsCode: runsCode)
    self.start(.calculating, work: { recalculation.run($0) }, update: { model in
      for (target, state) in recalculation.takeResults() {
        // The cell may have been edited meanwhile
        if !(model.edited[target.sheet.id]?.contains(target.position) ?? false) {
          model.states[target.sheet.id]?[target.position] = state
        }
      }
      for (table, state) in recalculation.takeTables()
          where model.workbook[sheet: table.sheet.id]?.tables.contains(table.definition) ?? false {
        model.tableStates[table.definition.id] = state
      }
    }, completion: { model in
      if model.isStopping {
        recalculation.interruptedTable?.stop()
        if let target = recalculation.interrupted {
          model.stopped[target.sheet.id, default: []].insert(target.position)
        }
      } else if model.isInterrupted {
        model.needsRecalculation = true
      }
      model.refreshTableStates()
    })
  }

  /// Starts a job. While it runs, `update` is called regularly to show its progress, and once
  /// more before `completion`.
  private func start(_ activity: Activity,
                     work: @escaping @Sendable (EvaluationJob) -> Void,
                     update: @escaping (WorkbookModel) -> Void,
                     completion: @escaping (WorkbookModel) -> Void) {
    let job = EvaluationJob(engine: self.engine?.engine)
    self.job = job
    self.activity = activity
    // The tasks do not retain the model while the job runs, so that closing a workbook
    // releases the model, which cancels the job
    let progress = Task { [weak self] in
      while true {
        try? await Task.sleep(for: .milliseconds(50))
        guard !Task.isCancelled, let self else {
          return
        }
        update(self)
        self.updateOutput()
      }
    }
    Task { [weak self] in
      await job.run(work)
      progress.cancel()
      guard let self else {
        return
      }
      update(self)
      self.updateOutput()
      completion(self)
      self.job = nil
      self.activity = .idle
      self.isStopping = false
      self.isInterrupted = false
      self.runWaitingActions()
    }
  }

  private func updateOutput() {
    let output = self.console.output
    if output != self.output {
      self.output = output
    }
  }
}

///
/// Creates the engine of a workbook and runs its programs, the work of an `EvaluationJob`. Read
/// the results only after the job has ended.
///
nonisolated private final class Load: @unchecked Sendable {
  private let workbook: Workbook
  private let assets: (any AssetStore)?
  private let console: Console
  private let runs: Bool

  private(set) var engine: EngineWorkbook? = nil
  private(set) var outcome = EngineWorkbook.Outcome()
  private(set) var error: String? = nil

  init(_ workbook: Workbook, assets: (any AssetStore)?, console: Console, runs: Bool) {
    self.workbook = workbook
    self.assets = assets
    self.console = console
    self.runs = runs
  }

  func run(_ job: EvaluationJob) {
    do {
      let engine = try EngineWorkbook(self.workbook, assets: self.assets, console: self.console)
      self.engine = engine
      // Only now, since loading the libraries of LispKit must not be aborted
      job.use(engine.engine)
      if self.runs {
        self.outcome = engine.run(job)
      }
    } catch {
      self.error = error.localizedDescription
    }
  }
}

///
/// Runs the initializers of new sheets, the work of an `EvaluationJob`
///
nonisolated private final class InitializerRun: @unchecked Sendable {
  private let engine: EngineWorkbook
  private let sheets: [EngineSheet]

  /// The outcomes; read them only after the job has ended
  private(set) var evaluations: [SheetID: SchemeEngine.Evaluation] = [:]

  init(engine: EngineWorkbook, sheets: [EngineSheet]) {
    self.engine = engine
    self.sheets = sheets
  }

  func run(_ job: EvaluationJob) {
    for sheet in self.sheets {
      self.evaluations[sheet.id] = self.engine.runInitializer(of: sheet, job)
    }
  }
}
