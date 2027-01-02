//
//  WorkbookRun.swift
//  LispSheets
//

import Foundation
import LispKit
import LispKitCS

///
/// A command in the menu, defined with `add-command!`
///
nonisolated struct WorkbookCommand: Hashable, Sendable {
  /// Unique among the commands of the workbook and of each sheet
  let name: String
  /// The sheet to which the command belongs; nil for a command of the workbook
  let sheet: SheetID?
}

///
/// A run of a program that may write: a command, the procedure `populate` of a sheet, or the change
/// handlers of an edit.
///
/// The program changes a copy of the document, and the sheets of the interpreter at the same time,
/// so that it can read what it has written. The document gets the changes as a whole when the run
/// has succeeded. If it fails, `EngineWorkbook` takes back the changes of the sheets.
///
/// Formulas that the program reads must not write. So the run keeps track of the formulas that are
/// being computed, since LispKitCS does not tell.
///
nonisolated final class WorkbookRun {

  /// The document before the run
  let original: Workbook

  /// The document with the changes of the program
  private(set) var workbook: Workbook

  /// Has the program changed anything?
  private(set) var hasChanges = false

  /// The sheets in which rows or columns were inserted or deleted
  private(set) var movedSheets: Set<SheetID> = []

  /// Were columns or rows moved to another place?
  private(set) var hasMovedCells = false

  /// Changed cells whose dependents are not pending yet. They are collected, since finding the
  /// dependents takes time.
  private var written: [SheetID: Set<CellPosition>] = [:]

  /// Has the program changed something besides cells since the last `flush`? This can be the layout
  /// or the views of a sheet, on which the rows of views depend.
  private var hasChangedSheets = false

  /// The assets that the program has changed, by their keys (see `AssetCatalog.key`). The data is
  /// nil if the program has deleted the asset.
  private(set) var changedAssets: [String: Data?] = [:]

  /// The keys of changed assets whose dependents are not pending yet
  private var writtenAssets: Set<String> = []

  /// The files that the program has got for assets, by the keys of the assets
  private var files: [String: AssetFiles.File] = [:]

  /// The cells whose formulas are being computed; each one is needed by the one before
  private var formulas: [(sheet: SheetID, position: CellPosition)] = []

  private unowned let engine: EngineWorkbook
  private let thread = Thread.current

  init(_ workbook: Workbook, engine: EngineWorkbook) {
    self.original = workbook
    self.workbook = workbook
    self.engine = engine
  }

  // MARK: - Formulas

  /// Is the code that is running part of a formula that the program reads?
  var isComputingFormula: Bool {
    return !self.formulas.isEmpty
  }

  /// Has to be called when the interpreter gets the formula of a cell to compute it.
  func beginFormula(at pos: CellPosition, of sheet: SheetID) {
    self.formulas.append((sheet, pos))
  }

  /// Has to be called when the formula of a cell was computed. If it has failed because of a
  /// circular reference, there are formulas after it that were not computed.
  func endFormula(at pos: CellPosition, of sheet: SheetID) {
    if let index = self.formulas.firstIndex(where: { $0.sheet == sheet && $0.position == pos }) {
      self.formulas.removeSubrange(index...)
    }
  }

  /// Makes the formulas and tables pending that depend on changed cells and assets.
  func flush() {
    // If this fails now, it is tried again when the program has ended
    try? self.takeOverFiles()
    if self.canWrite {
      self.engine.followLiveFiles()
    }
    if !self.writtenAssets.isEmpty {
      let written = self.writtenAssets
      self.writtenAssets = []
      self.engine.assetsWritten(written)
    }
    if !self.written.isEmpty {
      let written = self.written
      self.written = [:]
      self.engine.invalidate(written)
    }
    if self.hasChangedSheets {
      self.hasChangedSheets = false
      self.engine.viewsChanged(in: self.workbook)
    }
  }

  // MARK: - Writing

  /// Is the running code the program itself, rather than a formula or another thread?
  var canWrite: Bool {
    return self.formulas.isEmpty && Thread.current === self.thread
  }

  /// Throws if the code that is running must not write.
  func checkWriting() throws {
    guard self.formulas.isEmpty else {
      throw RuntimeError.custom("error", "formulas cannot change the workbook", [])
    }
    guard Thread.current === self.thread else {
      throw RuntimeError.custom("error", "only the main thread of a program can change the " +
                                  "workbook", [])
    }
  }

  /// Returns the content of a sheet, including the changes of the program.
  func content(of sheet: EngineSheet) throws -> WorkbookSheet {
    guard let content = self.workbook[sheet: sheet.id] else {
      throw RuntimeError.custom("error", "the workbook has no sheet $0", [.makeString(sheet.name)])
    }
    return content
  }

  /// Changes a sheet, except for the content of its cells.
  func change(_ sheet: EngineSheet, _ change: (inout WorkbookSheet) throws -> Void) throws {
    try self.checkWriting()
    guard let index = self.workbook.sheets.firstIndex(where: { $0.id == sheet.id }) else {
      throw RuntimeError.custom("error", "the workbook has no sheet $0", [.makeString(sheet.name)])
    }
    guard !self.workbook.damagedParts.contains(.sheet(sheet.id)) else {
      throw RuntimeError.custom("error", "the sheet $0 is damaged and cannot be changed",
                                [.makeString(sheet.name)])
    }
    self.hasChanges = true
    self.hasChangedSheets = true
    try change(&self.workbook.sheets[index])
  }

  /// Makes a sheet large enough for what the program puts into `area`.
  static func grow(_ content: inout WorkbookSheet, toContain area: StyleArea) throws {
    guard area.columns?.upperBound ?? 0 <= CellPosition.maxColumn,
          area.rows?.upperBound ?? 0 <= CellPosition.maxRow else {
      throw RuntimeError.custom("error", "a sheet can have at most $0 columns and $1 rows",
                                [.makeNumber(SheetLayout.maxColumnCount),
                                 .makeNumber(SheetLayout.maxRowCount)])
    }
    content.layout.grow(toContain: area)
  }

  /// Sets the contents of cells. Their styles stay. The sheet grows if it does not have the cells.
  func setContents(_ contents: [CellPosition: CellContent?], of sheet: EngineSheet) throws {
    var changed: Set<CellPosition> = []
    try self.change(sheet) { content in
      if !content.layout.mergedAreas.isEmpty {
        for (pos, new) in contents where new != nil {
          if let area = content.layout.mergedAreas[pos], area.first != pos {
            throw RuntimeError.custom("error", "the cell $0 belongs to the merged cell $1 and " +
                                        "cannot have content of its own",
                                      [.makeString(pos.description), .makeString(area.description)])
          }
        }
      }
      for (pos, new) in contents where new != nil {
        try WorkbookRun.grow(&content, toContain: StyleArea(pos))
      }
      for (pos, new) in contents {
        var cell = content.cells[pos] ?? Cell()
        if cell.content != new {
          cell.content = new
          content.cells[pos] = cell.isEmpty ? nil : cell
          sheet.set(new, at: pos)
          changed.insert(pos)
        }
      }
    }
    if !changed.isEmpty {
      self.written[sheet.id, default: []].formUnion(changed)
    }
  }

  /// Changes the styles of cells. Their neighbors get changed borders, too.
  func changeStyles(of positions: some Sequence<CellPosition>,
                    of sheet: EngineSheet,
                    _ change: (inout CellStyle) throws -> Void) throws {
    try self.change(sheet) { content in
      for pos in positions {
        try WorkbookRun.grow(&content, toContain: StyleArea(pos))
        try content.changeStyle(at: pos, change)
      }
    }
  }

  /// Merges cells like the user can do it. The first content of each new merged cell stays and gets
  /// into its first cell; formulas that refer to it follow. All other contents are deleted.
  func merge(_ area: CellArea, _ direction: MergeDirection, of sheet: EngineSheet) throws {
    let style = self.workbook.settings.style
    let plan = MergePlan(area, direction, in: try self.content(of: sheet))
    try self.change(sheet) { content in
      try WorkbookRun.grow(&content, toContain: StyleArea(plan.area))
      content.split(for: plan)
    }
    if !plan.moved.isEmpty {
      self.flush()
      let moves = plan.moves(ofSheet: sheet.id)
      for (id, sources) in self.engine.sources(after: moves) where !sources.isEmpty {
        guard let other = self.engine.sheet(id) else {
          continue
        }
        let cells = try self.content(of: other).cells
        var formulas: [CellPosition: CellContent?] = [:]
        for (pos, source) in sources {
          if case .formula(_, let syntax) = cells[pos]?.content {
            formulas.updateValue(.formula(source, syntax: syntax), forKey: pos)
          }
        }
        try self.setContents(formulas, of: other)
      }
      self.workbook.setPredicates(self.engine.predicates(in: self.workbook, after: moves))
      let cells = try self.content(of: sheet).cells
      var contents: [CellPosition: CellContent?] = [:]
      for (source, target) in plan.moved {
        contents.updateValue(cells[source]?.content, forKey: target)
      }
      try self.change(sheet) { content in
        for (source, target) in plan.moved {
          content.copyLook(from: source, to: target, workbookStyle: style)
        }
      }
      try self.setContents(contents, of: sheet)
    }
    var emptied: [CellPosition: CellContent?] = [:]
    for pos in plan.emptied {
      emptied.updateValue(nil, forKey: pos)
    }
    try self.setContents(emptied, of: sheet)
    try self.change(sheet) { $0.merge(plan, workbookStyle: style) }
  }

  /// Sorts rows like the user can do it. The formulas in `columns` must have results.
  func sort(_ area: SortArea, by columns: [SortColumn], of sheet: EngineSheet) throws {
    self.flush()
    let old = try self.content(of: sheet)
    if let pos = sheet.pendingCells(for: area, by: columns, in: old).first {
      throw RuntimeError.custom("error", SortError.notComputed(pos).localizedDescription, [])
    }
    let settings = self.workbook.settings
    let plan: SortPlan
    do {
      plan = try SortPlan(area, by: columns, in: old,
                          locale: settings.locale.map { Locale(identifier: $0) } ?? .current) {
        sheet.sortKey(at: $0)
      }
    } catch let error as SortError {
      throw RuntimeError.custom("error", error.localizedDescription, [])
    }
    guard !plan.isEmpty else {
      return
    }
    let formulas = sheet.sources(sortedBy: plan)
    try self.change(sheet) { content in
      content.sort(plan, formulas: formulas, workbookStyle: settings.style)
    }
    let new = try self.content(of: sheet).cells
    let changed = Set(old.cells.keys).union(new.keys).filter {
      old.cells[$0]?.content != new[$0]?.content
    }
    for pos in changed {
      sheet.set(new[pos]?.content, at: pos)
    }
    self.written[sheet.id, default: []].formUnion(changed)
  }

  /// Fills cells like the user can do it. The sheet grows if it does not have them.
  func fill(_ plan: FillPlan, of sheet: EngineSheet) throws {
    let old = try self.content(of: sheet).cells
    let settings = self.workbook.settings
    try self.change(sheet) { content in
      try WorkbookRun.grow(&content, toContain: StyleArea(plan.target))
      do {
        try content.fill(plan, .series, locale: settings.fillLocale,
                         workbookStyle: settings.style) { content, columns, rows in
          sheet.relocated(content, columns: columns, rows: rows)
        }
      } catch let error as FillError {
        throw RuntimeError.custom("error", error.localizedDescription, [])
      }
    }
    let new = try self.content(of: sheet).cells
    let target = plan.target
    let changed = Set(target.rows.flatMap { row in
      target.columns.map { CellPosition(column: $0, row: row) }
    }.filter { old[$0]?.content != new[$0]?.content })
    for pos in changed {
      sheet.set(new[pos]?.content, at: pos)
    }
    if !changed.isEmpty {
      self.written[sheet.id, default: []].formUnion(changed)
    }
  }

  /// Inserts or deletes rows or columns. Formulas follow the moved cells.
  func apply(_ change: CSSheetChange, to sheet: EngineSheet) throws {
    guard change.isValid else {
      throw RuntimeError.custom("error", "these rows or columns cannot be changed", [])
    }
    for other in self.workbook.sheets where self.workbook.damagedParts.contains(.sheet(other.id)) {
      throw RuntimeError.custom("error", "the sheet $0 is damaged and cannot be changed",
                                [.makeString(other.name)])
    }
    guard try self.content(of: sheet).layout.permits(change) else {
      throw RuntimeError.custom("error", "a sheet has at least one column and one row, and at " +
                                  "most $0 columns and $1 rows",
                                [.makeNumber(SheetLayout.maxColumnCount),
                                 .makeNumber(SheetLayout.maxRowCount)])
    }
    self.flush()
    try self.change(sheet) { _ in }
    self.movedSheets.insert(sheet.id)
    let predicates = self.engine.predicates(in: self.workbook, after: change, toSheet: sheet.id)
    let sources = self.engine.apply(change, toSheet: sheet.id)
    self.workbook.apply(change, toSheet: sheet.id, sources: sources)
    self.workbook.setPredicates(predicates)
    self.engine.setTables(self.workbook[sheet: sheet.id]?.tables ?? [], ofSheet: sheet.id)
  }

  /// Moves columns or rows to another place in their sheet, like the user can do it.
  func move(_ move: IndexMove, of sheet: EngineSheet) throws {
    try self.checkWriting()
    for other in self.workbook.sheets where self.workbook.damagedParts.contains(.sheet(other.id)) {
      throw RuntimeError.custom("error", "the sheet $0 is damaged and cannot be changed",
                                [.makeString(other.name)])
    }
    let content = try self.content(of: sheet)
    guard content.layout.permits(move) else {
      throw RuntimeError.custom("error", "the sheet does not have these rows or columns", [])
    }
    guard !move.isEmpty else {
      return
    }
    self.flush()
    let plan: MovePlan
    do {
      plan = try MovePlan(move, in: content)
    } catch let error as MoveError {
      throw RuntimeError.custom("error", error.localizedDescription, [])
    }
    let old = self.workbook
    self.hasChanges = true
    self.hasMovedCells = true
    self.hasChangedSheets = true
    self.workbook.setPredicates(self.engine.predicates(in: old, after: plan, ofSheet: sheet.id))
    self.workbook.move(plan, ofSheet: sheet.id,
                       sources: self.engine.sources(after: plan, ofSheet: sheet.id))
    for new in self.workbook.sheets {
      guard let engineSheet = self.engine.sheet(new.id) else {
        continue
      }
      let oldCells = old[sheet: new.id]?.cells ?? [:]
      let changed = Set(oldCells.keys).union(new.cells.keys).filter {
        oldCells[$0]?.content != new.cells[$0]?.content
      }
      for pos in changed {
        engineSheet.set(new.cells[pos]?.content, at: pos)
      }
      if !changed.isEmpty {
        self.written[new.id, default: []].formUnion(changed)
      }
    }
    self.engine.setTables(self.workbook[sheet: sheet.id]?.tables ?? [], ofSheet: sheet.id)
  }

  // MARK: - Assets

  /// Adds an asset or replaces its data. If this is a string, the data is UTF-8.
  func writeAsset(_ data: Data, name: String, isString: Bool) throws {
    try self.checkWriting()
    try self.takeOverFiles()
    let name = try self.checkedName(name)
    try self.setAsset(name, data, keepsEncoding: !isString)
    // The program may use the file again
    try self.files[AssetCatalog.key(name)]?.write(data)
  }

  /// Deletes an asset. The folder that contains it stays.
  func deleteAsset(_ name: String) throws {
    try self.checkWriting()
    try self.takeOverFiles()
    let name = try self.checkedName(name)
    guard self.workbook.assets[name] != nil else {
      throw RuntimeError.custom("error", "there is no asset $0", [.makeString(name)])
    }
    try self.files[AssetCatalog.key(name)]?.write(nil)
    self.changeAsset(name, nil) { $0.remove(name) }
  }

  /// Returns the file for an asset, which the program can change. The file does not exist if there
  /// is no such asset. The program can create it then.
  func file(ofAsset name: String) throws -> URL {
    try self.checkWriting()
    let name = try self.checkedName(name)
    let key = AssetCatalog.key(name)
    var file = try self.files[key] ?? self.engine.assetFiles.makeFile(forAsset: name)
    if !file.exists && self.workbook.assets[name] != nil {
      try file.write(try self.engine.data(ofAsset: name))
    }
    self.files[key] = file
    return file.url
  }

  /// Has the program changed an asset, or does it have a file of its own for it?
  func hasChanged(asset name: String) -> Bool {
    let key = AssetCatalog.key(name)
    return self.changedAssets[key] != nil || self.files[key] != nil
  }

  /// Files that the program has changed or created become assets.
  func takeOverFiles() throws {
    guard !self.files.isEmpty && self.canWrite else {
      return
    }
    for (key, file) in self.files.sorted(by: { $0.key < $1.key }) {
      var file = file
      if let data = try file.changedData() {
        try self.setAsset(try self.checkedName(file.name), data, keepsEncoding: true)
        self.files[key] = file
      }
    }
  }

  /// Has to be called when the program has succeeded. Throws if a file cannot become an asset.
  func finish() throws {
    self.formulas = []
    try self.takeOverFiles()
  }

  /// Has to be called when the program has ended.
  func removeFiles() {
    for file in self.files.values {
      file.remove()
    }
    self.files = [:]
  }

  /// Returns the name of the asset if there is one, or else the name for a new one. Throws if the
  /// asset cannot be changed.
  private func checkedName(_ name: String) throws -> String {
    guard !(self.workbook.assets[name]?.isLocked ?? false) else {
      throw RuntimeError.custom("error", "the asset $0 is locked; the user has to unlock it " +
                                  "before programs can change it", [.makeString(name)])
    }
    guard !self.engine.live.contains(name) else {
      throw RuntimeError.custom("error", "the asset $0 has a live file, so programs can only " +
                                  "change this file", [.makeString(name)])
    }
    return try self.engine.checkedAssetName(name, in: self.engine.currentAssetCatalog)
  }

  private func setAsset(_ name: String, _ data: Data, keepsEncoding: Bool) throws {
    let digest = WorkbookAssets.digest(of: data)
    if let entry = self.workbook.assets[name] {
      // Assets that were not read yet have no digest
      let isSame = entry.digest.map { $0 == digest } ??
        (try? self.engine.data(ofAsset: name) == data) ?? false
      guard !isSame else {
        return
      }
    }
    let encoding = keepsEncoding ? self.workbook.assets[name]?.encoding : nil
    self.changeAsset(name, data) {
      $0.set(AssetCatalog.Entry(name: name, size: data.count, digest: digest, encoding: encoding))
    }
  }

  private func changeAsset(_ name: String,
                           _ data: Data?,
                           _ change: (inout AssetCatalog) -> Void) {
    let key = AssetCatalog.key(name)
    self.hasChanges = true
    self.changedAssets.updateValue(data, forKey: key)
    self.writtenAssets.insert(key)
    change(&self.workbook.assets)
    self.engine.assetCatalog = self.workbook.assets
  }
}

///
/// An expression of the console and its value. Read the value only after the run has ended.
///
nonisolated final class ExpressionRun: @unchecked Sendable {
  let expression: ConsoleExpression

  /// The value in the syntax of the expression, or nil if there is none
  private(set) var value: String? = nil

  /// Was the expression evaluated without an error?
  private(set) var hasSucceeded = false

  init(_ expression: ConsoleExpression) {
    self.expression = expression
  }

  func succeed(_ value: String?) {
    self.value = value
    self.hasSucceeded = true
  }
}

///
/// Calls procedures in the way in which LispKitCS computes formulas: there is a current sheet, what
/// the code reads is recorded, and errors are part of the result.
///
nonisolated final class ProcedureCall {

  /// What a program that may write consists of
  nonisolated enum Call {
    case procedure(Procedure, Exprs = [])
    /// The procedure gets the sheet and a list with the identifiers of the cells.
    case handler(Procedure, sheet: EngineSheet, cells: [CellPosition])
    /// The user has pressed the button in a cell, which `button-cell` returns.
    case button(Procedure, sheet: EngineSheet, cell: CellPosition)
    /// `body` compiles the expression.
    case expression(ExpressionRun, body: () throws -> (Procedure, Exprs))
  }

  private let cs: CSContext
  private let formula: CSFormula
  private var body: (() throws -> (Procedure, Exprs))? = nil

  /// Makes the identifiers of the cells for a change handler and calls it. The environment of the
  /// formula refers to it, so that the garbage collector sees it.
  private let handlerCall: Procedure

  init(_ engine: SchemeEngine) throws {
    self.cs = engine.cs
    let env = try engine.makeEnvironment()
    self.handlerCall = try engine.cs.eval(program: """
      (define (call-handler handler sheet cells)
        (handler sheet (map (lambda (cell) (cell-id sheet (car cell) (cdr cell))) cells)))
      call-handler
      """, options: SchemeEngine.options(.lispkit), in: env).asProcedure()
    // The procedure is defined later, since it needs `self`
    self.formula = try engine.cs.makeFormula("(run)", options: SchemeEngine.options(.lispkit),
                                             in: env)
    let run = Procedure("run", { [unowned self] (_: Arguments) throws -> (Procedure, Exprs) in
      guard let body = self.body else {
        throw RuntimeError.custom("error", "there is nothing to run", [])
      }
      return try body()
    })
    env.environment?.define(engine.context.symbols.intern("run"), as: .procedure(run))
  }

  func evaluate(_ call: Call, sheet: CSSheet) -> CSFormulaResult {
    return self.evaluate(sheet: sheet) {
      switch call {
        case .procedure(let procedure, let arguments):
          return (procedure, arguments)
        case .button(let procedure, _, _):
          return (procedure, [])
        case .handler(let procedure, let sheet, let cells):
          let cells = cells.map { Expr.pair(.makeNumber($0.column), .makeNumber($0.row)) }
          return (self.handlerCall,
                  [.procedure(procedure), .object(sheet), .makeList(Exprs(cells))])
        case .expression(_, let body):
          return try body()
      }
    }
  }

  /// Calls the procedure that `body` returns. The interpreter must not evaluate anything else.
  func evaluate(sheet: CSSheet,
                _ body: @escaping () throws -> (Procedure, Exprs)) -> CSFormulaResult {
    // Loading a table can need another one, which is loaded in between
    let outer = self.body
    self.body = body
    defer {
      self.body = outer
    }
    return self.cs.evaluate(self.formula, sheet: sheet)
  }
}
