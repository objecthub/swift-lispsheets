//
//  WorkbookModel.swift
//  LispSheets
//

import Foundation
import LispKit
import LispKitCS
import Observation
import UniformTypeIdentifiers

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
/// After an edit of the user, the change handlers for the cell run. What the user enters meanwhile
/// waits until they have ended.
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

  /// Can the user press a button?
  nonisolated enum ButtonStatus {
    case ready
    /// Not at the moment, since a program that may write runs or the button is being computed
    case busy
    /// The command does not exist, or the formula was not computed
    case unavailable
  }

  nonisolated enum ModelError: LocalizedError, Equatable {
    case notTrusted
    case notLoaded
    case unknownSheet
    case invalidSheetName(String)
    case duplicateSheetName(String)
    case invalidChange
    case invalidSheetSize
    case nothingVisible
    case damaged(WorkbookBundle.Part)
    case unknownView
    case invalidViewName(String)
    case duplicateViewName(String)
    case viewNeedsTrust
    case unknownTable
    case invalidTableName(String)
    case duplicateTableName(String)
    case overlappingTables(String)
    case tableNotLoaded(String)
    case invalidColumnName(String)
    case duplicateColumnName(String)
    case repeatedSourceColumn(String)
    case computedColumnName(String)
    case unknownFileType(String)
    case unknownCommand(String)
    case programIsWriting
    case changedDuringRun
    case invalidProgramName(String)
    case duplicateProgramName(String)
    case tooManyCells
    case noResult(CellPosition)
    case noFormatting
    case imageIsNoValue
    case noImages
    case unknownAsset(String)
    case duplicateAsset(String)
    case assetIsNoFolder(String)
    case folderInItself
    case assetOfOtherWorkbook
    case cutNeedsPaste
    case cannotMerge
    case assetInUse(String, String)
    case lockedAsset(String)
    case changedFile(String)
    case newerFile(String)
    case lostVersion(String)
    case modifiedTable(String)
    case notEncodable(String, TextEncoding)
    case notRewritable(String, TextEncoding)
    case notText(String)
    case lastFileColumn
    case lastTableColumn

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
        case .invalidSheetSize:
          return "A sheet has at least one column and one row, and at most " +
            "\(SheetLayout.maxColumnCount.formatted()) columns and " +
            "\(SheetLayout.maxRowCount.formatted()) rows."
        case .nothingVisible:
          return "At least one column and one row have to stay visible."
        case .damaged(let part):
          return "The \(part.title) is damaged and cannot be changed."
        case .unknownView:
          return "The view does not exist any more."
        case .invalidViewName(let name):
          return "“\(name)” cannot be the name of a view."
        case .duplicateViewName(let name):
          return "The sheet already has a view “\(name)”."
        case .viewNeedsTrust:
          return "The row invariant of this view does not run until you trust the workbook."
        case .unknownTable:
          return "The table does not exist any more."
        case .invalidTableName(let name):
          return "“\(name)” cannot be the name of a table."
        case .duplicateTableName(let name):
          return "The sheet already has a table “\(name)”."
        case .overlappingTables(let name):
          return "Some of these cells belong to the table “\(name)”. Tables cannot overlap."
        case .tableNotLoaded(let name):
          return "The table “\(name)” is being loaded. Try again when it is complete."
        case .invalidColumnName(let name):
          return "“\(name)” cannot be the name of a column."
        case .duplicateColumnName(let name):
          return "The table already has a column “\(name)”."
        case .repeatedSourceColumn(let name):
          return "The source column “\(name)” is already used by another column of the table."
        case .computedColumnName(let name):
          return "The name “\(name)” is the result of a formula. Change the formula in the sheet."
        case .unknownFileType(let name):
          return "“\(name)” is not a CSV, TSV, JSON, YAML or SQLite file."
        case .unknownCommand(let name):
          return "The command “\(name)” does not exist any more."
        case .programIsWriting:
          return "A program is changing the workbook. Wait until it has ended, or stop it."
        case .changedDuringRun:
          return "The workbook was changed while the program was running, so the changes of the " +
            "program were discarded."
        case .invalidProgramName(let name):
          return "“\(name)” cannot be the name of a program."
        case .duplicateProgramName(let name):
          return "The workbook already has a program “\(name)”."
        case .tooManyCells:
          return "These are too many cells. Select whole columns or rows instead."
        case .noResult(let pos):
          return "The formula that was copied from \(pos) has no result that a cell can contain, " +
            "or it was not computed yet."
        case .cannotMerge:
          return "Whole columns and rows cannot be merged."
        case .noFormatting:
          return "What you copied in another app has no formatting that could be pasted."
        case .imageIsNoValue:
          return "An image is not a value that a cell can contain. Use Paste, which enters " +
            "a formula."
        case .noImages:
          return "Cells can only show images. Files with records can be imported as tables."
        case .unknownAsset(let name):
          return "The workbook has no file “\(name)” any more."
        case .duplicateAsset(let name):
          return "The workbook already has a file or folder “\(name)”."
        case .assetIsNoFolder(let name):
          return "“\(name)” is a file and cannot contain other files."
        case .folderInItself:
          return "A folder cannot be moved into itself."
        case .assetOfOtherWorkbook:
          return "This file belongs to another workbook. Export it there, and add the exported " +
            "file here."
        case .cutNeedsPaste:
          return "Cells that were cut can only be moved with Paste. Copy them to use Paste Special."
        case .assetInUse(let name, let reason):
          return "A program is still using “\(name)”, so its latest changes cannot be read. " +
            "Run the command that ends its transaction, or run the programs again. (\(reason))"
        case .lockedAsset(let name):
          return "The file “\(name)” is locked. Unlock it to change it."
        case .changedFile(let name):
          return "The file “\(name)” has changed, so nothing was written. The table now shows its " +
            "current rows. Please repeat your change."
        case .newerFile(let name):
          return "The file “\(name)” was changed or deleted since the table was edited."
        case .lostVersion(let name):
          return "The file “\(name)” was replaced by another app, so the unsaved changes of the " +
            "table do not fit any more. They can only be discarded."
        case .modifiedTable(let name):
          return "The table \(name) has unsaved changes. Save or discard them first."
        case .notEncodable(let name, let encoding):
          return "\(encoding.shortTitle) does not have some of these characters. Convert “\(name)” " +
            "to UTF-8 to use them."
        case .notRewritable(let name, let encoding):
          return "In \(encoding.shortTitle), an edit would also change other parts of “\(name)”. " +
            "Convert the file to UTF-8 to edit it."
        case .notText(let name):
          return "The file “\(name)” is not text in its encoding."
        case .lastFileColumn:
          return "The last column of a file cannot be deleted."
        case .lastTableColumn:
          return "The last column of a table cannot be deleted."
      }
    }

    /// Can the user change the file after it was converted to UTF-8?
    var needsUTF8: Bool {
      switch self {
        case .notEncodable, .notRewritable:
          return true
        default:
          return false
      }
    }
  }

  /// The failure of a command or a change handler, or of saving what they have changed, to be shown
  /// to the user
  nonisolated struct CommandError: Hashable {
    /// The name of the command; nil for a change handler
    let command: String?
    let message: String
    /// The name of the asset if the changes of its live file could not be saved
    var asset: String? = nil
  }

  /// An edit of cells by the user that can call change handlers. If they write, the edit and what
  /// they have written become a single undo step. So the action for undoing the edit has this
  /// object as its target, which allows replacing it.
  private final class Edit {
    /// More than one sheet if cells were moved to another one
    let contents: [SheetID: [CellPosition: CellContent?]]
    let actionName: String
    /// The document before the edit, until its change handlers have run
    var previous: Revision?
    /// The version of the document after the edit
    var version = 0

    init(_ contents: [SheetID: [CellPosition: CellContent?]],
         actionName: String,
         previous: Revision) {
      self.contents = contents
      self.actionName = actionName
      self.previous = previous
    }
  }

  /// The styles and sizes of a sheet that a change of the format has replaced
  private struct Format {
    let sheet: SheetID
    /// Only the cells whose style has changed
    var cells: [CellPosition: CellStyle?]
    let styles: SheetStyles
    let layout: SheetLayout
  }

  /// Changes of the format that are a single undo step, e.g. while the user tries out colors. The
  /// action for undoing them has this object as its target, which allows replacing it.
  private final class FormatStep {
    let id: AnyHashable?
    /// The format before the first change
    let previous: Format
    /// The version of the document after the last change
    let version: Int

    init(_ id: AnyHashable?, previous: Format, version: Int) {
      self.id = id
      self.previous = previous
      self.version = version
    }
  }

  /// Changes of a view that are a single undo step, e.g. while the user types an expression. The
  /// action for undoing them has this object as its target.
  private final class ViewStep {
    let id: AnyHashable
    /// The document before the first change
    let previous: Revision
    /// The version of the document after the last change
    var version = 0

    init(_ id: AnyHashable, previous: Revision) {
      self.id = id
      self.previous = previous
    }
  }

  /// What the user has entered while a change handler was running
  private struct WaitingEdit {
    let contents: [CellPosition: CellContent?]
    let sheet: SheetID
    /// The name of the undo step, unless the cells become empty
    let name: String
  }

  /// Cells that were cut. They stay where they are until they are pasted.
  nonisolated struct Cut: Hashable {
    /// The clip with the cells
    let clip: UUID
    let sheet: SheetID
    let area: StyleArea
  }

  /// The view through which the user sees a sheet. It is not part of the document.
  nonisolated struct ActiveView: Hashable, Sendable {
    let id: ViewID

    /// What was found last
    var state = ViewState(isPending: true)

    /// The rows that stay visible since the user has edited or inserted them
    var kept = IndexRanges()

    /// The rows that the view hides
    var hiddenRows: IndexRanges {
      return self.kept.isEmpty ? self.state.hidden : self.state.hidden.subtracting(self.kept)
    }

    /// The number of rows that are only visible because the user has edited them
    var keptCount: Int {
      return self.kept.isEmpty ? 0 : self.state.hidden.count - self.hiddenRows.count
    }

    /// Moves what is known about the rows with the rows.
    mutating func moveRows(_ moved: (IndexRanges) -> IndexRanges) {
      self.state.hidden = moved(self.state.hidden)
      self.kept = moved(self.kept)
    }
  }

  /// The cells that Paste moves; nil after they were pasted or something else was copied
  private(set) var cut: Cut? = nil

  /// The content of the document
  private(set) var workbook: Workbook {
    didSet {
      self.lastInput = nil
      self.version += 1
      if !self.isReplacingCells {
        self.rowHeights.workbookChanged(self.version)
      }
    }
  }

  /// Counts the changes of the document
  @ObservationIgnored private(set) var version = 0

  /// The heights of the rows that follow their content
  let rowHeights = RowHeights()

  /// Do only cells change that `showEdited` reports?
  @ObservationIgnored private var isReplacingCells = false

  /// The last result of `input(at:sheet:)`, until the workbook changes
  @ObservationIgnored
  private var lastInput: (pos: CellPosition, sheet: SheetID, text: String?)? = nil

  /// What the cells with content show
  private(set) var states: [SheetID: [CellPosition: CellState]] = [:] {
    didSet {
      // This does not refer to the old value, which would copy it
      self.stateVersion += 1
    }
  }

  /// Counts the changes of `states`
  @ObservationIgnored private(set) var stateVersion = 0

  /// The errors of views that were active before, with the definitions that had them
  private var lastViewErrors: [ViewID: (view: SheetView, message: String)] = [:]

  /// The views that programs have added
  private(set) var programViews: [ProgramView] = []

  /// The active views of the sheets. A sheet that has none shows all rows.
  private(set) var activeViews: [SheetID: ActiveView] = [:] {
    didSet {
      if self.activeViews.mapValues(\.hiddenRows) != oldValue.mapValues(\.hiddenRows) ||
          self.activeViews.mapValues(\.id) != oldValue.mapValues(\.id) {
        self.viewVersion += 1
      }
    }
  }

  /// Counts how often another view was activated or the filters have hidden other rows
  @ObservationIgnored private(set) var viewVersion = 0

  /// Sheets whose active view has rows that the engine does not know
  @ObservationIgnored private var outdatedViews: Set<SheetID> = []

  /// What the interface shows of the tables
  private(set) var tableStates: [TableID: TableState] = [:]

  /// The tables with changes that are not saved in their sources yet. A table of `tableChanges` is
  /// missing while the version of its source is being loaded that the user has changed.
  private(set) var modifiedTables: [TableID: ModifiedTable] = [:]

  /// Modified tables that were saved, discarded or undone, and versions of sources that were loaded
  /// for changes. So undo and redo do not have to read files.
  @ObservationIgnored private var formerTables: [TableID: ModifiedTable] = [:]

  /// The versions that are being loaded
  @ObservationIgnored private var loadingVersions: Set<String> = []

  /// Why changes of tables cannot be shown or saved
  private(set) var changeErrors: [TableID: String] = [:]

  /// Modified tables whose invariants have to be checked
  @ObservationIgnored private var draftChecks: Set<TableID> = []

  /// What programs and formulas printed since the programs were started
  private(set) var output = ""

  /// What the console shows. It is kept when the programs run again.
  private(set) var log = ConsoleLog()

  /// The errors of programs, tables and cells. They are found when nothing is being evaluated, and
  /// only while `findsProblems` is true, since this takes time for large sheets.
  private(set) var problems = WorkbookProblems()

  /// Is the console visible, which shows `problems`?
  @ObservationIgnored var findsProblems = false {
    didSet {
      if self.findsProblems && !oldValue {
        self.updateProblems()
      }
    }
  }

  /// The outcome of the last run of the programs
  private(set) var outcome = EngineWorkbook.Outcome()

  /// The commands that programs have added
  private(set) var commands: [WorkbookCommand] = []

  /// Why the last command or change handler has failed, or saving its changes of a live file; the
  /// interface sets it to nil when the user has seen it
  var commandError: CommandError? = nil {
    didSet {
      if let error = self.commandError {
        let name = error.command ?? error.asset
        self.log.append(.error, name.map { "“\($0)”: \(error.message)" } ?? error.message)
      }
    }
  }

  /// Is a program running that can change the document when it ends?
  private(set) var isWriting = false

  /// Does a button wait until the engine is free?
  private var isPressingButton = false

  /// Is that program a change handler? Meanwhile, cells can still be edited.
  private(set) var isRunningHandler = false

  /// Edits that the document gets when the running change handler has ended
  private var waitingEdits: [WaitingEdit] = []

  /// Did the code of programs or libraries change since they ran?
  private(set) var needsRun = false

  /// The reason why the interpreter could not be started
  private(set) var loadError: String? = nil

  /// Table invariants that the user has asked for. The first one may be running.
  private var checks: [TableCheck] = []
  @ObservationIgnored private var isRunningCheck = false

  /// What is being evaluated
  private(set) var activity: Activity = .idle

  /// Did the user cancel the activity, which has not ended yet?
  private(set) var isStopping = false

  /// May programs and formulas run? False for a workbook from a file with code that the user
  /// has not trusted yet.
  private(set) var isTrusted: Bool

  /// Formulas that the user stopped
  private var stopped: [SheetID: Set<CellPosition>] = [:]

  /// Where the old name of a sheet, a table or a program is still mentioned after it was renamed.
  /// The interface shows this and then removes it.
  var leftUses: [NameUse] = []

  /// Questions about the unsaved changes of tables
  let tableDialogs = TableDialogs()

  /// Tells apart the models of open workbooks, e.g. when the user drags an asset
  let id = UUID()

  /// Changes are registered here, so that the user can undo them
  @ObservationIgnored weak var undoManager: UndoManager? = nil {
    didSet {
      if self.undoManager != nil, let actionName = self.unregisteredChange {
        self.unregisteredChange = nil
        self.registerRestoring(self.revision, actionName)
      }
    }
  }

  /// The name of an action that has changed live files before there was an undo manager
  @ObservationIgnored private var unregisteredChange: String? = nil

  /// The console of the running or last job. It is released together with the engine.
  @ObservationIgnored private(set) var console = Console()

  @ObservationIgnored private var engine: EngineWorkbook? = nil
  /// Provides the data of the assets
  @ObservationIgnored let assets: WorkbookAssets
  @ObservationIgnored private let codeTrust: CodeTrust

  /// The running job
  @ObservationIgnored private var job: EvaluationJob? = nil

  /// Cells that changed in the document but not yet in the engine
  @ObservationIgnored private var edited: [SheetID: Set<CellPosition>] = [:]

  /// Sheets whose table definitions changed in the document but not yet in the engine
  @ObservationIgnored private var editedTables: Set<SheetID> = []

  /// The keys of assets whose data changed in the document but not yet in the engine
  @ObservationIgnored private var editedAssets: Set<String> = []

  /// The keys of assets among these that the user has edited in a table. All tables that use them
  /// are loaded again, also if tables are only refreshed on request.
  @ObservationIgnored private var refreshedAssets: Set<String> = []

  /// The text of the file that was used last by an edit of a table, with the digest of its data
  @ObservationIgnored private var lastFileText: (source: TableSource, version: String,
                                                 encoding: TextEncoding?,
                                                 usedEncoding: TextEncoding,
                                                 text: TableFileText)? = nil

  /// Were sheets added, removed, renamed or moved in the document, but not yet in the engine?
  @ObservationIgnored private var hasChangedSheets = false

  /// Sheets whose initializer has run and whose procedure `populate` runs next
  @ObservationIgnored private var unpopulated: [SheetID] = []

  /// The areas whose edits call change handlers
  @ObservationIgnored private var handlerAreas: [ChangeHandler.Area] = []

  /// Edits whose change handlers run next. The document contains them already.
  @ObservationIgnored private var edits: [Edit] = []

  /// The targets of the actions that undo edits and changes of the format
  @ObservationIgnored private let undoTargets = NSHashTable<AnyObject>.weakObjects()

  /// The last change of the format
  @ObservationIgnored private var formatStep: FormatStep? = nil

  /// The last change of a view
  @ObservationIgnored private var viewStep: ViewStep? = nil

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
    for target in self.undoTargets.allObjects {
      self.undoManager?.removeAllActions(withTarget: target)
    }
    self.formatStep = nil
    self.viewStep = nil
    self.edits = []
    self.waitingEdits = []
    var workbook = workbook
    for (id, changes) in workbook.tableChanges where changes.data == nil {
      // Another device may have changed the file
      workbook.tableChanges[id]?.data = self.assets.data(ofVersion: changes.base)
    }
    self.assets.reset()
    self.workbook = workbook
    self.showWorkbook(results: results)
    for id in self.activeViews.keys {
      self.activeViews[id]?.kept = IndexRanges()
    }
    self.isTrusted = self.isTrusted && self.code == code || self.hasTrustedCode
    self.closeMissingViews()
    self.forgetEdits()
    self.waiting.append {
      // The job that ends now may have shown results of the old content, and used live files
      self.assets.live.endAll()
      self.showWorkbook(results: results)
      self.load()
    }
    self.job?.cancel()
    self.runWaitingActions()
  }

  /// Sets the states of all cells to what they show until they are computed.
  private func showWorkbook(results: [SheetID: SheetResults]) {
    self.states = [:]
    self.rowHeights.reset()
    self.tableStates = [:]
    self.modifiedTables = [:]
    self.formerTables = [:]
    self.changeErrors = [:]
    self.draftChecks = []
    self.updateModifiedTables()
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
  /// programs, libraries, assets with programs, the programs and invariants of tables, the row
  /// invariants of views, and the formulas with their positions. Empty if there is no code.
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
      add("Asset \(asset.name)", data.map {
        TextFile($0, asset.encoding)?.text ?? String(decoding: $0, as: UTF8.self)
      } ?? "?")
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
        if let invariant = table.tableInvariant {
          add("Table invariant of \(sheet.name).\(table.name)", invariant.predicate)
        }
      }
      for view in sheet.views {
        // Also if it is off, since the user can turn it on
        add("Row invariant of \(sheet.name).\(view.name)", view.rowInvariant?.predicate ?? "")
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

  /// Returns a sheet for views.
  func snapshot(ofSheet id: SheetID) -> SheetSnapshot? {
    return self.workbook[sheet: id].map {
      SheetSnapshot(value: self.visible($0),
                    ownHiddenRows: self.withoutFilters($0).layout.hiddenRows,
                    model: self.id, version: self.version, viewVersion: self.viewVersion)
    }
  }

  /// Returns a sheet in which those columns and rows are hidden that the user has hidden in the
  /// active view.
  private func withoutFilters(_ sheet: WorkbookSheet) -> WorkbookSheet {
    guard let view = self.activeViews[sheet.id].flatMap({ sheet.view($0.id) }) else {
      return sheet
    }
    var sheet = sheet
    sheet.layout = sheet.layout(of: view)
    return sheet
  }

  /// Returns a sheet as the user sees it: without what is hidden in the active view, and without
  /// the rows that its filters leave out.
  private func visible(_ sheet: WorkbookSheet) -> WorkbookSheet {
    var sheet = self.withoutFilters(sheet)
    guard let hidden = self.activeViews[sheet.id]?.hiddenRows, !hidden.isEmpty else {
      return sheet
    }
    sheet.layout.hiddenRows = hidden.union(sheet.layout.hiddenRows)
    if sheet.layout.hiddenRows.firstOutside(from: 0) >= sheet.layout.rowCount {
      // A sheet always has a visible row
      sheet.layout.hiddenRows.remove((sheet.layout.rowCount - 1)...(sheet.layout.rowCount - 1))
    }
    return sheet
  }

  // MARK: - Undo

  /// The document before or after a change of more than some cells. The states show the last
  /// results until the formulas are computed again.
  private struct Revision {
    var workbook: Workbook
    var states: [SheetID: [CellPosition: CellState]]
    /// For the rows that the user has edited, and those that were hidden
    var views: [SheetID: ActiveView]
  }

  private var revision: Revision {
    return self.revision(of: self.workbook)
  }

  /// Returns the revision for a changed document.
  private func revision(of workbook: Workbook) -> Revision {
    return Revision(workbook: workbook, states: self.states, views: self.activeViews)
  }

  private func registerUndo(_ actionName: String, _ undo: @escaping (WorkbookModel) -> Void) {
    self.undoManager?.registerUndo(withTarget: self, handler: undo)
    self.undoManager?.setActionName(actionName)
  }

  /// Registers an action that can be replaced after the change handlers have run.
  private func registerUndo(of edit: Edit, _ undo: @escaping (WorkbookModel) -> Void) {
    self.undoTargets.add(edit)
    self.undoManager?.registerUndo(withTarget: edit) { [weak self] _ in
      if let self {
        undo(self)
      }
      // The undo manager does not retain its target, so this closure has to refer to it
      withExtendedLifetime(edit) {}
    }
    self.undoManager?.setActionName(edit.actionName)
  }

  private func registerRestoring(_ revision: Revision,
                                 _ actionName: String,
                                 refreshesTables: Bool = false) {
    self.registerUndo(actionName) { model in
      model.change(actionName, to: revision, refreshesTables: refreshesTables)
    }
  }

  /// Changes sheets, programs or libraries of the document. The engine follows when it is free.
  private func change(_ actionName: String, _ change: (inout Workbook) throws -> Void) rethrows {
    var workbook = self.workbook
    try change(&workbook)
    self.change(actionName, to: self.revision(of: workbook))
  }

  /// `edit` is given if this is an edit of the user that can call change handlers. If `step` is
  /// given and the last change of the document had the same one, both are a single undo step. With
  /// `refreshesTables`, all tables that use changed assets are loaded again.
  private func change(_ actionName: String,
                      to revision: Revision,
                      edit: Edit? = nil,
                      step: AnyHashable? = nil,
                      refreshesTables: Bool = false) {
    let previous = self.revision
    if let edit {
      self.registerUndo(of: edit) { model in
        model.change(actionName, to: previous)
      }
    } else if let step {
      self.registerUndo(of: step, previous, actionName)
    } else {
      self.registerRestoring(previous, actionName, refreshesTables: refreshesTables)
    }
    let old = self.workbook
    var new = revision.workbook
    if new.assets != old.assets {
      new.assets = self.withLiveAssets(new.assets)
    }
    new.removeOrphanedChanges()
    self.workbook = new
    if step != nil {
      self.viewStep?.version = self.version
    }
    self.restoreRows(ofViews: revision.views)
    self.closeMissingViews()
    if let edit {
      edit.version = self.version
      self.edits.append(edit)
    }
    if let cut = self.cut,
       old[sheet: cut.sheet]?.cells.filter({ cut.area.contains($0.key) }) !=
         new[sheet: cut.sheet]?.cells.filter({ cut.area.contains($0.key) }) {
      // The cells may be somewhere else now
      self.cut = nil
    }
    // The order of programs and libraries has no effect
    self.needsRun = self.needsRun || new.initializer != old.initializer ||
      new.programs != old.programs && Set(new.programs) != Set(old.programs) ||
      new.libraries != old.libraries && Set(new.libraries) != Set(old.libraries)
    if new.sheets.map(\.id) != old.sheets.map(\.id) ||
        new.sheets.map(\.name) != old.sheets.map(\.name) {
      self.hasChangedSheets = true
    }
    var editedAssets: Set<String> = []
    if new.assets != old.assets {
      editedAssets = self.assets.update(from: old.assets, to: new.assets)
      self.editedAssets.formUnion(editedAssets)
      if refreshesTables {
        self.refreshedAssets.formUnion(editedAssets)
      }
      // Programs may have read them
      self.needsRun = self.needsRun || !editedAssets.isEmpty && (
        editedAssets.contains { EngineWorkbook.syntax(ofAsset: $0) != nil } ||
        !new.programs(usingAssets: editedAssets) { try? self.assets.data(ofAsset: $0) }.isEmpty)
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
        self.states[sheet.id] = [:]
      }
      // Formulas that refer to a changed asset are computed again
      let dependents = editedAssets.isEmpty ? [] : sheet.cells.filter { _, cell in
        AssetReference.names(in: cell.content).contains {
          editedAssets.contains(AssetCatalog.key($0))
        }
      }.map(\.key)
      if sheet.cells != oldCells || !dependents.isEmpty {
        let edited = Set(sheet.cells.keys).union(oldCells.keys).filter {
          sheet.cells[$0] != oldCells[$0]
        }.union(dependents)
        self.showEdited(edited, sheet: sheet) { revision.states[sheet.id]?[$0] }
      }
    }
    for sheet in old.sheets where new[sheet: sheet.id] == nil {
      self.states[sheet.id] = nil
      self.rowHeights.remove(sheet.id)
      self.stopped[sheet.id] = nil
      self.edited[sheet.id] = nil
      self.editedTables.remove(sheet.id)
      self.outcome.sheets[sheet.id] = nil
    }
    self.updateModifiedTables()
    self.interruptRecalculation()
    self.runWaitingActions()
  }

  /// Registers an action that can be replaced by the next change of the same step. A new action,
  /// rather than the old one, also tells the system to save the document again.
  private func registerUndo(of step: AnyHashable, _ previous: Revision, _ actionName: String) {
    var previous = previous
    if let last = self.viewStep, last.id == step, last.version == self.version {
      previous = last.previous
      self.undoManager?.removeAllActions(withTarget: last)
    }
    let new = ViewStep(step, previous: previous)
    self.viewStep = new
    self.undoTargets.add(new)
    self.undoManager?.registerUndo(withTarget: new) { [weak self] _ in
      // The undo manager does not retain its target, so this closure has to refer to it
      self?.change(actionName, to: new.previous)
    }
    self.undoManager?.setActionName(actionName)
  }

  /// Changes the states of cells in place, since a copy of all states takes long for a large sheet.
  /// The views are only notified once. `update` must not use `self.states`.
  private func updateStates(ofSheet id: SheetID,
                            _ update: (inout [CellPosition: CellState]) -> Void) {
    update(&self.states[id, default: [:]])
  }

  /// Shows the changed contents of cells, and marks them for the engine. A formula shows the
  /// result that `previous` returns until it is computed. It must not use `self.states`.
  private func showEdited<Positions: Sequence<CellPosition>>(
    _ positions: Positions,
    sheet: WorkbookSheet,
    previous: (CellPosition) -> CellState?
  ) {
    self.updateStates(ofSheet: sheet.id) { states in
      for pos in positions {
        var state = sheet.cells[pos]?.content.map { WorkbookModel.preliminaryState(of: $0) }
        if state?.isPending ?? false, let previous = previous(pos) {
          state?.text = previous.text
          state?.value = previous.value
          state?.boolean = previous.boolean
          state?.image = previous.image
          state?.button = previous.button
          state?.error = previous.error
        }
        states[pos] = state
      }
    }
    self.rowHeights.changed(positions, ofSheet: sheet.id)
    self.stopped[sheet.id]?.subtract(positions)
    self.edited[sheet.id, default: []].formUnion(positions)
  }

  // MARK: - Cells

  func state(of pos: CellPosition, sheet id: SheetID) -> CellState? {
    return self.states[id]?[pos]
  }

  /// Returns the cells whose formulas used the rows of a view when they were computed last. This
  /// goes through all cells.
  func cells(usingView name: String, ofSheet id: SheetID) -> [ViewUser] {
    let view = ViewUse(sheet: id, name: name)
    return self.workbook.sheets.flatMap { sheet in
      let cells = (self.states[sheet.id] ?? [:]).compactMap { pos, state in
        state.views.contains(view) ? pos : nil
      }
      return CellArea.areas(of: cells).map { ViewUser(sheet: sheet.id, area: $0) }
    }
  }

  /// Returns what the selected cells contain, without the rows that the active view hides.
  func summary(of selection: GridSelection, sheet id: SheetID) -> CellSummary {
    var summary = CellSummary()
    let states = self.states[id] ?? [:]
    let hidden = self.activeViews[id]?.hiddenRows ?? IndexRanges()
    if let area = selection.area, let count = selection.styleArea.count, count < states.count {
      for row in hidden.outside(in: area.rows) {
        for column in area.columns {
          if let state = states[CellPosition(column: column, row: row)] {
            summary.add(state)
          }
        }
      }
    } else {
      for (pos, state) in states where selection.contains(pos) && !hidden.contains(pos.row) {
        summary.add(state)
      }
    }
    return summary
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
    if let content = self.waitingContent(at: pos, sheet: id) {
      return content?.input
    }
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

  /// Changes the content of a cell for the user (see `setContents`).
  func setContent(_ content: CellContent?, at pos: CellPosition, sheet id: SheetID) throws {
    try self.setContents([pos: content], sheet: id)
  }

  /// Makes the visible cells empty for which `isIncluded` holds. Their styles stay.
  func clearCells(ofSheet id: SheetID, where isSelected: (CellPosition) -> Bool) throws {
    let hidden = self.activeViews[id]?.hiddenRows ?? IndexRanges()
    func isIncluded(_ pos: CellPosition) -> Bool {
      return isSelected(pos) && !hidden.contains(pos.row)
    }
    var contents: [CellPosition: CellContent?] = [:]
    for (pos, cell) in self.workbook[sheet: id]?.cells ?? [:]
    where cell.content != nil && isIncluded(pos) {
      contents.updateValue(nil, forKey: pos)
    }
    for edit in self.waitingEdits where edit.sheet == id {
      for pos in edit.contents.keys where isIncluded(pos) {
        contents.updateValue(nil, forKey: pos)
      }
    }
    try self.setContents(contents, sheet: id)
  }

  /// Returns what a cell contains, including what the user has entered while a change handler is
  /// running.
  private func content(at pos: CellPosition, sheet id: SheetID) -> CellContent? {
    if let content = self.waitingContent(at: pos, sheet: id) {
      return content
    }
    return self.workbook[sheet: id]?.cells[pos]?.content
  }

  /// Returns the contents of the visible cells in `selection` that are not empty, also of those
  /// that the user has entered while a change handler is running.
  private func contents(of selection: GridSelection,
                        sheet id: SheetID) -> [CellPosition: CellContent] {
    let hidden = self.activeViews[id]?.hiddenRows ?? IndexRanges()
    var contents: [CellPosition: CellContent] = [:]
    for (pos, cell) in self.workbook[sheet: id]?.cells ?? [:]
        where selection.contains(pos) && !hidden.contains(pos.row) {
      contents[pos] = cell.content
    }
    for edit in self.waitingEdits where edit.sheet == id {
      for (pos, content) in edit.contents
          where selection.contains(pos) && !hidden.contains(pos.row) {
        contents[pos] = content
      }
    }
    return contents
  }

  // MARK: - Checkboxes

  /// What a cell with the format for checkboxes contains
  nonisolated enum Checkbox: Hashable, Sendable {
    /// A boolean, which the user can change
    case value(Bool)
    /// A formula with a boolean as its result
    case formula
    /// Nothing, so there is no checkbox yet
    case empty
  }

  /// Returns nil if the cell does not have the format, or if it contains something else.
  func checkbox(at pos: CellPosition, sheet id: SheetID) -> Checkbox? {
    guard self.hasCheckboxFormat(pos, sheet: id) else {
      return nil
    }
    switch self.content(at: pos, sheet: id) {
      case nil:
        return .empty
      case .value(let value, _):
        return value.boolean.map { .value($0) }
      case .formula:
        let state = self.state(of: pos, sheet: id)
        return state?.boolean != nil && state?.error == nil ? .formula : nil
      case .unavailable:
        return nil
    }
  }

  private func hasCheckboxFormat(_ pos: CellPosition, sheet id: SheetID) -> Bool {
    return self.workbook[sheet: id]?
      .effectiveStyle(at: pos, workbookStyle: self.workbook.settings.style)
      .format?.kind == .checkbox
  }

  /// Changes the checkbox in the active cell of `selection`; an empty cell gets a checked one. All
  /// other checkboxes in the selection get the same value. This is an edit like typing the value.
  func toggleCheckboxes(in selection: GridSelection, sheet id: SheetID) throws {
    let isOn: Bool
    switch self.checkbox(at: selection.active, sheet: id) {
      case .value(let value):
        isOn = !value
      case .empty:
        isOn = true
      case .formula, nil:
        return
    }
    let content = CellContent.value(CellValue(isOn))
    var contents: [CellPosition: CellContent?] = [selection.active: content]
    if !selection.isSingleCell {
      for (pos, old) in self.contents(of: selection, sheet: id) {
        if case .value(let value, _) = old, let boolean = value.boolean, boolean != isOn,
           self.hasCheckboxFormat(pos, sheet: id) {
          contents[pos] = content
        }
      }
    }
    try self.setContents(contents, sheet: id, contents.count == 1 ? "Change Checkbox" :
                           "Change Checkboxes")
  }

  /// Gives the cells in `area` the format for checkboxes, and puts unchecked ones into the empty
  /// cells, as one undo step. Whole columns and rows have no end, so they only get the format.
  func insertCheckboxes(in area: StyleArea, ofSheet id: SheetID) async throws {
    guard let columns = area.columns, let rows = area.rows else {
      try self.changeStyles(in: area, ofSheet: id) { $0.format = ValueFormat(.checkbox) }
      return
    }
    try self.checkSize(of: area)
    try await self.whenFree {
      try self.checkUndamaged(.sheet(id))
      let sheet = self.workbook.sheets[try self.index(of: id)]
      let merged = sheet.layout.mergedAreas
      var cells: [CellPosition: Cell] = [:]
      var contents: [CellPosition: CellContent?] = [:]
      let hidden = self.activeViews[id]?.hiddenRows ?? IndexRanges()
      for row in hidden.outside(in: rows) {
        for column in columns {
          let pos = CellPosition(column: column, row: row)
          guard !merged.isCovered(pos) else {
            continue
          }
          let old = sheet.cells[pos]
          var cell = old ?? Cell()
          var style = cell.style ?? CellStyle()
          style.format = ValueFormat(.checkbox)
          cell.style = style
          if cell.content == nil {
            cell.content = .value(CellValue(false))
            contents[pos] = cell.content
          }
          if cell != old {
            cells[pos] = cell
          }
        }
      }
      guard !cells.isEmpty else {
        return
      }
      let actionName = "Insert Checkboxes"
      self.keepRows(of: contents.keys, ofSheet: id)
      let callsHandlers = contents.keys.contains { self.canCallHandlers($0, sheet: id) }
      self.replaceCells([id: cells], actionName,
                        edit: callsHandlers ? Edit([id: contents], actionName: actionName,
                                                   previous: self.revision) : nil)
    }
  }

  // MARK: - Text that looks like a value

  /// Does the selection contain text that would be another value without an apostrophe?
  func hasTextLikeValues(in selection: GridSelection, sheet id: SheetID) -> Bool {
    let states = self.states[id] ?? [:]
    if selection.isSingleCell {
      return states[selection.active]?.looksLikeValue ?? false
    }
    return states.contains { $0.value.looksLikeValue && selection.contains($0.key) }
  }

  /// Replaces such text by the value, as if the user had typed it without an apostrophe.
  func convertText(in selection: GridSelection, sheet id: SheetID) throws {
    var contents: [CellPosition: CellContent?] = [:]
    for (pos, content) in self.contents(of: selection, sheet: id) {
      if case .value(let value, _) = content, value.looksLikeValue, let text = value.string {
        contents[pos] = try CellContent(input: text)
      }
    }
    try self.setContents(contents, sheet: id, "Convert to Value")
  }

  // MARK: - Finding and replacing

  /// Returns what `CellSearch` needs to know about a sheet, or about all sheets.
  func searchSources(sheet id: SheetID?, area: StyleArea? = nil) -> [CellSearch.Source] {
    return self.workbook.sheets.filter { id == nil || $0.id == id }.map {
      CellSearch.Source(sheet: self.visible($0), states: self.states[$0.id] ?? [:], area: area)
    }
  }

  /// How many cells `replace` has changed, and how many it could not change
  nonisolated struct ReplaceOutcome: Equatable, Sendable {
    var count = 0
    /// Formulas and expressions that would have a syntax error
    var invalidCount = 0
  }

  /// Replaces what was found in the given cells, as one undo step. This is an edit, so it can call
  /// change handlers. It waits until the engine is free. Cells that have changed meanwhile stay as
  /// they are.
  func replace(_ matches: [CellSearch.Match],
               with replacement: String,
               _ search: CellSearch) async throws -> ReplaceOutcome {
    var contents: [(match: CellSearch.Match, content: CellContent)] = []
    for match in matches where match.canReplace {
      if let content = self.workbook[sheet: match.sheet]?.cells[match.position]?.content {
        contents.append((match, content))
      }
    }
    let old = contents
    // This can take long for many cells
    let replacements = await Task.detached {
      old.map { search.replacement(in: $0.content, with: replacement) }
    }.value
    var outcome = ReplaceOutcome()
    try await self.whenFree {
      var cells: [SheetID: [CellPosition: Cell]] = [:]
      var edited: [SheetID: [CellPosition: CellContent?]] = [:]
      for ((match, content), replacement) in zip(old, replacements) {
        guard let replacement,
              var cell = self.workbook[sheet: match.sheet]?.cells[match.position],
              cell.content == content else {
          continue
        }
        guard case .content(let new) = replacement else {
          outcome.invalidCount += 1
          continue
        }
        outcome.count += 1
        if new != content {
          cell.content = new
          cells[match.sheet, default: [:]][match.position] = cell
          if self.canCallHandlers(match.position, sheet: match.sheet) {
            edited[match.sheet, default: [:]].updateValue(new, forKey: match.position)
          }
        }
      }
      for id in cells.keys {
        try self.checkUndamaged(.sheet(id))
      }
      guard !cells.isEmpty else {
        return
      }
      let actionName = "Replace"
      for (id, cells) in cells {
        self.keepRows(of: cells.keys, ofSheet: id)
      }
      self.editCells(cells, actionName,
                        edit: edited.isEmpty ? nil : Edit(edited, actionName: actionName,
                                                          previous: self.revision))
    }
    return outcome
  }

  /// Changes the contents of cells for the user, as one undo step. If a program has added change
  /// handlers for the cells, they run next. While a change handler is running, the edit is only
  /// shown; the document gets it afterwards.
  func setContents(_ contents: [CellPosition: CellContent?],
                           sheet id: SheetID,
                           _ name: String = "Edit Cell") throws {
    let index = try self.index(of: id)
    try self.checkUndamaged(.sheet(id))
    let old = self.workbook.sheets[index].cells
    let contents = contents.filter { pos, content in
      let current: CellContent? = self.waitingContent(at: pos, sheet: id) ?? old[pos]?.content
      return content != current
    }
    guard !contents.isEmpty else {
      return
    }
    self.keepRows(of: contents.keys, ofSheet: id)
    if self.isRunningHandler {
      self.waitingEdits.append(WaitingEdit(contents: contents, sheet: id, name: name))
      for (pos, content) in contents {
        self.states[id, default: [:]][pos] = content.map { WorkbookModel.preliminaryState(of: $0) }
      }
      self.rowHeights.changed(contents.keys, ofSheet: id)
      return
    }
    // Otherwise, the changes of the program would have to be discarded
    guard !self.isWriting else {
      throw ModelError.programIsWriting
    }
    let isClearing = contents.values.allSatisfy { $0 == nil }
    let actionName = !isClearing ? name : contents.count == 1 ? "Clear Cell" : "Clear Cells"
    var edit: Edit? = nil
    if contents.keys.contains(where: { self.canCallHandlers($0, sheet: id) }) {
      edit = Edit([id: contents], actionName: actionName, previous: self.revision)
    }
    var cells: [CellPosition: Cell] = [:]
    for (pos, content) in contents {
      var cell = old[pos] ?? Cell()
      cell.content = content
      cells[pos] = cell
    }
    self.editCells([id: cells], actionName, edit: edit)
  }

  /// Replaces cells that the user has edited (see `replaceCells`). Tables of the sheets follow (see
  /// `WorkbookSheet.tableUpdate`) in the same undo step.
  private func editCells(_ cells: [SheetID: [CellPosition: Cell]],
                         _ actionName: String,
                         edit: Edit?) {
    var tables: [SheetID: [TableDefinition]] = [:]
    var renames: [NameChange] = []
    for (id, cells) in cells {
      if let sheet = self.workbook[sheet: id], sheet.concernsTables(cells.keys),
         let update = sheet.tableUpdate(for: Set(cells.keys), content: { pos in
           (cells[pos] ?? sheet.cells[pos])?.content
         }) {
        tables[id] = update.tables
        renames += update.nameChanges(ofSheet: sheet.name)
      }
    }
    guard !renames.isEmpty else {
      self.replaceCells(cells, tables: tables, actionName, edit: edit)
      return
    }
    // Formulas in all sheets can use the columns
    var workbook = self.workbook
    for (id, cells) in cells {
      guard let index = workbook.sheets.firstIndex(where: { $0.id == id }) else {
        continue
      }
      for (pos, cell) in cells {
        workbook.sheets[index].cells[pos] = cell.isEmpty ? nil : cell
        if cell.content != nil {
          workbook.sheets[index].layout.grow(toContain: StyleArea(pos))
        }
      }
      workbook.sheets[index].tables = tables[id] ?? workbook.sheets[index].tables
    }
    for change in renames {
      workbook.renameUses(change)
    }
    self.change(actionName, to: self.revision(of: workbook), edit: edit)
    self.findUses(after: renames)
  }

  /// Returns what the user has entered into a cell while a change handler is running; nil if there
  /// is nothing.
  private func waitingContent(at pos: CellPosition, sheet id: SheetID) -> CellContent?? {
    return self.waitingEdits.last { $0.sheet == id && $0.contents.keys.contains(pos) }?
      .contents[pos]
  }

  /// Could an edit of this cell call change handlers? While the programs run, they can still add
  /// some.
  private func canCallHandlers(_ pos: CellPosition, sheet id: SheetID) -> Bool {
    return self.isTrusted && (self.activity == .runningPrograms ||
      self.handlerAreas.contains { $0.sheet == id && $0.contains(pos) })
  }

  /// Replaces cells, and the tables of the sheets in `tables`. An empty cell removes what is there.
  /// Unlike `change`, this does not keep a copy of the whole sheet for undo. `edit` is given for
  /// an edit of the user that can call change handlers.
  private func replaceCells(_ cells: [SheetID: [CellPosition: Cell]],
                            tables: [SheetID: [TableDefinition]] = [:],
                            _ actionName: String,
                            edit: Edit? = nil) {
    var old: [SheetID: [CellPosition: Cell]] = [:]
    var oldTables: [SheetID: [TableDefinition]] = [:]
    for (id, cells) in cells {
      guard let index = self.workbook.sheets.firstIndex(where: { $0.id == id }) else {
        continue
      }
      var sheet = self.workbook.sheets[index]
      for (pos, cell) in cells {
        old[id, default: [:]][pos] = sheet.cells[pos] ?? Cell()
        sheet.cells[pos] = cell.isEmpty ? nil : cell
        if cell.content != nil {
          // Meanwhile, a program can have deleted the last rows
          sheet.layout.grow(toContain: StyleArea(pos))
        }
      }
      if let tables = tables[id], tables != sheet.tables {
        oldTables[id] = sheet.tables
        sheet.tables = tables
        self.editedTables.insert(id)
      }
      self.isReplacingCells = true
      self.workbook.sheets[index] = sheet
      self.isReplacingCells = false
      // Only of these cells; a copy of all states would prevent changing them in place
      var states: [CellPosition: CellState] = [:]
      for pos in cells.keys {
        states[pos] = self.states[id]?[pos]
      }
      self.showEdited(cells.keys, sheet: sheet) {
        CellState(text: states[$0]?.text ?? "", value: states[$0]?.value,
                  boolean: states[$0]?.boolean, image: states[$0]?.image,
                  button: states[$0]?.button)
      }
    }
    guard !old.isEmpty else {
      return
    }
    if let edit {
      edit.version = self.version
      self.edits.append(edit)
      self.registerUndo(of: edit) { model in
        model.replaceCells(old, tables: oldTables, actionName)
      }
    } else {
      self.registerUndo(actionName) { model in
        model.replaceCells(old, tables: oldTables, actionName)
      }
    }
    self.interruptRecalculation()
    self.runWaitingActions()
  }

  // MARK: - Copying and pasting

  /// Copies cells, including what the user has entered while a change handler is running.
  /// The rows that the active view hides are left out.
  func copyCells(in area: StyleArea, ofSheet id: SheetID) throws -> CellClip {
    try self.checkSize(of: area)
    var sheet = self.workbook.sheets[try self.index(of: id)]
    for edit in self.waitingEdits where edit.sheet == id {
      for (pos, content) in edit.contents {
        sheet.setContent(content, at: pos)
      }
    }
    self.cut = nil
    var clip = self.visibleClip(of: sheet, area)
    for name in Set(clip.sheet.cells.values.flatMap { AssetReference.names(in: $0.content) }) {
      if self.workbook.assets[name] != nil {
        clip.assets[name] = try? self.assets.data(ofAsset: name)
      }
    }
    return clip
  }

  /// Returns a clip without the rows that the active view hides.
  private func visibleClip(of sheet: WorkbookSheet, _ area: StyleArea) -> CellClip {
    guard let rows = self.visibleRows(ofSheet: sheet.id),
          self.hidesRows(in: area, ofSheet: sheet.id),
          let indices = rows.compacted(area, rowCount: sheet.layout.rowCount) else {
      return self.clip(of: sheet, area)
    }
    // Whole columns are still whole ones
    var clip = self.clip(of: rows.compacted(sheet), area.rows == nil ? area : indices) {
      CellPosition(column: $0.column, row: rows.row(at: $0.row))
    }
    clip.sourceRows = Dictionary(clip.sheet.cells.keys.map { ($0.row, rows.row(at: $0.row)) }) {
      first, _ in first
    }
    return clip
  }

  /// `source` returns the position in the document of a cell of `sheet`.
  private func clip(of sheet: WorkbookSheet,
                    _ area: StyleArea,
                    source: (CellPosition) -> CellPosition = { $0 }) -> CellClip {
    return CellClip(sheet, area: area, workbookStyle: self.workbook.settings.style) { pos in
      guard let state = self.state(of: source(pos), sheet: sheet.id), !state.isPending,
            state.error == nil, state.image == nil else {
        return .none
      }
      return state.result.map { .value($0) } ?? (state.text.isEmpty ? .blank : .none)
    }
  }

  /// Copies cells that `paste` moves later. Until then, they stay as they are.
  func cutCells(in area: StyleArea, ofSheet id: SheetID) throws -> CellClip {
    try self.checkUndamaged(.sheet(id))
    guard !self.hidesRows(in: area, ofSheet: id) else {
      throw HiddenRowsError.selection
    }
    let clip = try self.copyCells(in: area, ofSheet: id)
    self.cut = Cut(clip: clip.id, sheet: id, area: area)
    return clip
  }

  func cancelCut() {
    self.cut = nil
  }

  /// Pastes copied cells into the selected ones, or moves them if they were cut, as one undo step.
  /// Returns the cells that have changed. Like an edit, this can call change handlers. It waits
  /// until the engine is free, since it finds the references of formulas.
  @discardableResult
  func paste(_ clip: CellClip,
             _ part: CellClip.Part = .all,
             into selection: StyleArea,
             ofSheet id: SheetID) async throws -> StyleArea {
    guard let cut = self.cut, cut.clip == clip.id else {
      // Something else was copied, perhaps in another app
      self.cut = nil
      if part == .values, let pos = clip.withoutResult.min() {
        throw ModelError.noResult(clip.source(of: pos))
      }
      return try await self.pasteVisible(clip, part, into: selection, ofSheet: id)
    }
    guard part == .all else {
      throw ModelError.cutNeedsPaste
    }
    let target = try self.target(of: clip, in: selection, sheet: self.workbook[sheet: id],
                                 repeats: false)
    guard !self.hidesRows(in: target.area, ofSheet: id) else {
      throw HiddenRowsError.target
    }
    try await self.whenFree {
      // Meanwhile, the cells can have been moved or pasted
      if self.cut == cut {
        try self.move(cut, to: target, ofSheet: id)
      }
    }
    return target.area
  }

  /// Pastes a clip into the visible rows, one after the other. Returns the cells that have changed,
  /// including hidden ones between them.
  private func pasteVisible(_ clip: CellClip,
                            _ part: CellClip.Part,
                            into selection: StyleArea,
                            ofSheet id: SheetID,
                            relocates: Bool = true) async throws -> StyleArea {
    var area = selection
    try await self.whenFree {
      let sheet = self.workbook.sheets[try self.index(of: id)]
      guard let rows = self.visibleRows(ofSheet: id) else {
        let target = try self.target(of: clip, in: selection, sheet: sheet)
        try self.paste(clip, part, to: target, ofSheet: id, relocates: relocates)
        area = target.area
        return
      }
      guard clip.area.rows != nil else {
        throw HiddenRowsError.columns
      }
      // Whole columns only tell where to start
      guard let indices = selection.rows == nil ? selection :
              rows.compacted(selection, rowCount: sheet.layout.rowCount) else {
        return
      }
      let target = try self.target(of: clip, in: indices, sheet: rows.compacted(sheet))
      try self.paste(clip, part, to: target, ofSheet: id, visible: rows, relocates: relocates)
      area = rows.expanded(target.area)
    }
    return area
  }

  /// Returns where to paste a clip. A single cell fills a merged one instead of replacing it.
  private func target(of clip: CellClip,
                      in selection: StyleArea,
                      sheet: WorkbookSheet?,
                      repeats: Bool = true) throws -> CellClip.Target {
    if clip.area.count == 1, let area = sheet?.layout.mergedAreas
      .inside(selection).areas.first, StyleArea(area) == selection {
      return try clip.target(in: StyleArea(area.first), repeats: repeats)
    }
    return try clip.target(in: selection, repeats: repeats)
  }

  /// Returns what other apps get when cells are copied: the text that the cells show, but long
  /// ones in full.
  func text(of clip: CellClip, sheet id: SheetID) -> String {
    let settings = self.workbook.settings
    return clip.text { pos in
      let source = clip.source(of: pos)
      let state = self.state(of: source, sheet: id)
      if state?.error != nil {
        return CellText.error
      }
      // The state has only the beginning of a long text
      if let state, state.value == nil, state.text.count >= CellState.maxLength {
        switch clip.sheet.cells[pos]?.content {
          case .value(let value, _):
            return value.displayText()
          case .formula(_, let syntax):
            return clip.results[pos]?.displayText(syntax) ?? state.text
          default:
            break
        }
      }
      let style = self.workbook[sheet: id]?.effectiveStyle(at: source,
                                                           workbookStyle: settings.style)
      return CellText(state, style: style ?? CellStyle(), locale: settings.locale).text
    }
  }

  /// Pastes text from another app (see `CellClip.init(text:)`). The styles of the cells stay.
  @discardableResult
  func paste(text: String,
             _ part: CellClip.Part = .all,
             into selection: StyleArea,
             ofSheet id: SheetID) async throws -> StyleArea {
    guard part != .formatting else {
      throw ModelError.noFormatting
    }
    self.cut = nil
    guard let clip = CellClip(text: text) else {
      return selection
    }
    return try await self.pasteVisible(clip, .formulas, into: selection, ofSheet: id,
                                       relocates: false)
  }

  /// Pastes images from another app into cells below each other. The assets get the images, and the
  /// cells formulas that load them. The styles of the cells stay.
  @discardableResult
  func paste(images: [ImageFile],
             _ part: CellClip.Part = .all,
             into selection: StyleArea,
             ofSheet id: SheetID) async throws -> StyleArea {
    guard part != .formatting else {
      throw ModelError.noFormatting
    }
    guard part != .values else {
      throw ModelError.imageIsNoValue
    }
    self.cut = nil
    guard let clip = CellClip(images: images) else {
      return selection
    }
    return try await self.pasteVisible(clip, .formulas, into: selection, ofSheet: id,
                                       relocates: false)
  }

  /// If `visible` is given, `target` counts only these rows.
  private func paste(_ clip: CellClip,
                     _ part: CellClip.Part,
                     to target: CellClip.Target,
                     ofSheet id: SheetID,
                     visible: VisibleRows? = nil,
                     relocates: Bool) throws {
    let index = try self.index(of: id)
    try self.checkUndamaged(.sheet(id))
    try self.checkSize(of: target.area)
    let engine = self.engine?.sheet(id)
    var workbook = self.workbook
    let names = part == .all || part == .formulas ? self.add(clip.assets, to: &workbook) : [:]
    let style = workbook.settings.style
    let old = workbook.sheets[index]
    var sheet = visible?.compacted(old) ?? old
    try sheet.paste(clip, part, to: target, workbookStyle: style,
                    row: { visible?.row(at: $0) ?? $0 }) { content, columns, rows in
      let content = AssetReference.renaming(names, in: content)
      return relocates ? engine?.relocated(content, columns: columns, rows: rows) ?? content :
        content
    }
    workbook.sheets[index] = try visible?.expanded(sheet, into: old) ?? sheet
    self.commitPaste(workbook, part == .formatting ? "Paste Formatting" : "Paste",
                     edited: [(id, visible?.expanded(target.area) ?? target.area)])
  }

  /// Adds the assets of a clip to `workbook`, except for those that it already has. Returns the new
  /// names of assets, by the keys of the old ones, where they are different.
  private func add(_ assets: [String: Data], to workbook: inout Workbook) -> [String: String] {
    var names: [String: String] = [:]
    for (name, data) in assets.sorted(by: { $0.key < $1.key }) where AssetCatalog.isValid(name) {
      let digest = WorkbookAssets.digest(of: data)
      let catalog = workbook.assets
      let newName: String
      if let entry = catalog[name], self.asset(entry, has: data, digest) {
        continue
      } else if let entry = catalog.entries.first(where: { self.asset($0, has: data, digest) }) {
        newName = entry.name
      } else {
        // If its folder cannot be created, the file goes to the top level
        let path = catalog.file(blocking: name) == nil ? name :
          String(name.split(separator: "/").last ?? "Image")
        newName = path.unusedName { catalog.contains($0) }
        workbook.assets.set(self.assets.add(data, name: newName, isLocked: true))
      }
      if newName != name {
        names[AssetCatalog.key(name)] = newName
      }
    }
    return names
  }

  /// Is `data`, which has the given digest, the data of an asset?
  private func asset(_ entry: AssetCatalog.Entry, has data: Data, _ digest: String) -> Bool {
    if let other = entry.digest {
      return other == digest
    }
    return (entry.size ?? data.count) == data.count &&
      (try? self.assets.data(ofAsset: entry.name)) == data
  }

  /// Returns the image that a cell shows, in the formats for other apps. If the formula just loads
  /// an asset, its original data is among them.
  func imageFiles(at pos: CellPosition, sheet id: SheetID) -> [ImageFile] {
    guard let state = self.state(of: pos, sheet: id), !state.isPending,
          let image = state.image else {
      return []
    }
    let content = self.workbook[sheet: id]?.cells[pos]?.content
    let original = AssetReference.image(of: content).flatMap { name in
      (try? self.assets.data(ofAsset: name)).flatMap { ImageFile($0, name: name) }
    }
    if let original, original.type == .png {
      return [original]
    }
    return [image.png.flatMap { ImageFile($0) }, original].compactMap { $0 }
  }

  /// Moves the cells that were cut. Formulas and tables of the sheet that refer to them follow.
  private func move(_ cut: Cut, to target: CellClip.Target, ofSheet id: SheetID) throws {
    let (from, to) = (try self.index(of: cut.sheet), try self.index(of: id))
    for sheet in self.workbook.sheets {
      try self.checkUndamaged(.sheet(sheet.id))
    }
    guard let engine = self.engine else {
      throw ModelError.notLoaded
    }
    let move = CellMove(source: cut.sheet, area: cut.area, target: id,
                        columns: target.columnOffsets[0], rows: target.rowOffsets[0])
    guard from != to || move.columns != 0 || move.rows != 0 else {
      self.cut = nil
      return
    }
    var workbook = self.workbook
    WorkbookModel.setSources(engine.sources(after: [move]), in: &workbook)
    workbook.setPredicates(engine.predicates(in: self.workbook, after: [move]))
    let clip = self.clip(of: workbook.sheets[from], cut.area)
    workbook.sheets[from].removeCells(in: cut.area)
    let style = workbook.settings.style
    try workbook.sheets[to].paste(clip, .all, to: target,
                                  workbookStyle: style) { content, _, _ in content }
    if from == to {
      workbook.sheets[from].moveTables(move)
    }
    self.commitPaste(workbook, "Move Cells", edited: [(cut.sheet, cut.area), (id, target.area)])
  }

  /// Changes formulas whose references follow moved cells.
  private static func setSources(_ sources: [SheetID: [CellPosition: String]],
                                 in workbook: inout Workbook) {
    for (id, sources) in sources {
      if let index = workbook.sheets.firstIndex(where: { $0.id == id }) {
        for (pos, source) in sources {
          if case .formula(_, let syntax) = workbook.sheets[index].cells[pos]?.content {
            workbook.sheets[index].setContent(.formula(source, syntax: syntax), at: pos)
          }
        }
      }
    }
  }

  /// `edited` tells in which cells the user has changed the content. Formulas elsewhere can only
  /// have got new references, which does not concern the change handlers. Tables follow (see
  /// `WorkbookSheet.tableUpdate`), except for those that have moved.
  private func commitPaste(_ workbook: Workbook,
                           _ actionName: String,
                           edited: [(sheet: SheetID, area: StyleArea)]) {
    self.cut = nil
    guard workbook != self.workbook else {
      return
    }
    var workbook = workbook
    let renames = self.updateTables(of: &workbook, edited: edited)
    var contents: [SheetID: [CellPosition: CellContent?]] = [:]
    for (id, area) in edited {
      let old = self.workbook[sheet: id]?.cells ?? [:]
      let new = workbook[sheet: id]?.cells ?? [:]
      for pos in Set(old.keys).union(new.keys)
          where area.contains(pos) && old[pos]?.content != new[pos]?.content &&
            self.canCallHandlers(pos, sheet: id) {
        contents[id, default: [:]].updateValue(new[pos]?.content, forKey: pos)
      }
    }
    let revision = self.revision
    let edit = contents.isEmpty ? nil : Edit(contents, actionName: actionName, previous: revision)
    for (id, area) in edited {
      let old = self.workbook[sheet: id]?.cells ?? [:]
      let new = workbook[sheet: id]?.cells ?? [:]
      self.keepRows(of: Set(old.keys).union(new.keys).filter {
        area.contains($0) && old[$0]?.content != new[$0]?.content
      }, ofSheet: id)
    }
    self.change(actionName, to: self.revision(of: workbook), edit: edit)
    if !renames.isEmpty {
      self.findUses(after: renames)
    }
  }

  /// Returns the new names of columns.
  private func updateTables(of workbook: inout Workbook,
                            edited: [(sheet: SheetID, area: StyleArea)]) -> [NameChange] {
    var renames: [NameChange] = []
    for id in Set(edited.map(\.sheet)) {
      guard let index = workbook.sheets.firstIndex(where: { $0.id == id }),
            let old = self.workbook[sheet: id], old.tables.contains(where: \.source.isRegion),
            old.tables == workbook.sheets[index].tables else {
        continue
      }
      let cells = workbook.sheets[index].cells
      let areas = edited.filter { $0.sheet == id }.map(\.area)
      let positions = Set(old.cells.keys).union(cells.keys).filter { pos in
        areas.contains { $0.contains(pos) } && old.cells[pos]?.content != cells[pos]?.content
      }
      if let update = old.tableUpdate(for: positions, content: { cells[$0]?.content }) {
        workbook.sheets[index].tables = update.tables
        renames += update.nameChanges(ofSheet: old.name)
      }
    }
    for change in renames {
      workbook.renameUses(change)
    }
    return renames
  }

  // MARK: - Filling cells

  /// Fills the cells next to some others as one undo step. This is an edit, so it can call change
  /// handlers. It waits until the engine is free, since it finds the references of formulas.
  func fill(_ plan: FillPlan, _ mode: FillMode = .series, ofSheet id: SheetID) async throws {
    try await self.whenFree {
      try self.fill(plan, mode, "Fill", ofSheet: id)
    }
  }

  /// Fills the rest of the selected cells. If there is nothing to copy, this does nothing.
  func fill(_ command: FillCommand, in area: StyleArea, ofSheet id: SheetID) async throws {
    try await self.whenFree {
      let sheet = self.workbook.sheets[try self.index(of: id)]
      let rows = self.visibleRows(ofSheet: id)
      guard let rows else {
        if let plan = try sheet.fillPlan(for: command, in: area) {
          try self.fill(plan, command.mode, command.actionName, ofSheet: id)
        }
        return
      }
      if let area = rows.compacted(area, rowCount: sheet.layout.rowCount),
         let plan = try rows.compacted(sheet).fillPlan(for: command, in: area) {
        try self.fill(rows.expanded(plan), command.mode, command.actionName, ofSheet: id)
      }
    }
  }

  /// Returns the empty visible cells below `source` that are next to cells with content (see
  /// `WorkbookSheet.fillPlan(below:)`).
  func fillPlan(below source: CellArea, ofSheet id: SheetID) -> FillPlan? {
    guard let sheet = self.workbook[sheet: id].map({ self.withoutFilters($0) }) else {
      return nil
    }
    guard let rows = self.visibleRows(ofSheet: id) else {
      return sheet.fillPlan(below: source)
    }
    return rows.compacted(source).flatMap {
      rows.compacted(sheet).fillPlan(below: $0).map { rows.expanded($0) }
    }
  }

  private func fill(_ plan: FillPlan,
                    _ mode: FillMode,
                    _ actionName: String,
                    ofSheet id: SheetID) throws {
    let index = try self.index(of: id)
    try self.checkUndamaged(.sheet(id))
    try self.checkSize(of: StyleArea(plan.area))
    let engine = self.engine?.sheet(id)
    var workbook = self.workbook
    let settings = workbook.settings
    let old = workbook.sheets[index]
    let visible = self.visibleRows(ofSheet: id)
    var sheet = visible?.compacted(old) ?? old
    guard let compact = visible.map({ $0.compacted(plan) }) ?? plan else {
      return
    }
    try sheet.fill(compact, mode, locale: settings.fillLocale, workbookStyle: settings.style,
                   row: { visible?.row(at: $0) ?? $0 }) { content, columns, rows in
      engine?.relocated(content, columns: columns, rows: rows) ?? content
    }
    workbook.sheets[index] = try visible?.expanded(sheet, into: old) ?? sheet
    self.commitPaste(workbook, actionName, edited: [(id, StyleArea(plan.target))])
  }

  /// Returns what the last cell will show if cells are filled. It is nil if the cell will be empty,
  /// or if its formula cannot be found since the engine is not free.
  func preview(of plan: FillPlan, _ mode: FillMode, ofSheet id: SheetID) -> String? {
    let visible = self.visibleRows(ofSheet: id)
    guard let sheet = self.workbook[sheet: id].map({ visible?.compacted($0) ?? $0 }),
          let plan = visible.map({ $0.compacted(plan) }) ?? plan else {
      return nil
    }
    let settings = self.workbook.settings
    let engine = self.activity == .idle ? self.engine?.sheet(id) : nil
    let (content, pos) = sheet.lastFilled(plan, mode, locale: settings.fillLocale,
                                          row: { visible?.row(at: $0) ?? $0 }) {
      engine?.relocated($0, columns: $1, rows: $2) ?? $0
    }
    switch content {
      case .value:
        let style = sheet.effectiveStyle(at: pos, workbookStyle: settings.style)
        let state = content.map { WorkbookModel.preliminaryState(of: $0) }
        let text = CellText(state, style: style, locale: settings.locale).text
        return text.isEmpty ? nil : text
      case .formula:
        return engine == nil ? nil : content?.input
      case .unavailable, nil:
        return nil
    }
  }

  // MARK: - Merging cells

  /// What the user has to confirm before cells are merged
  nonisolated struct Merge: Hashable, Sendable {
    let sheet: SheetID
    let area: StyleArea
    let direction: MergeDirection
    /// The cell whose content stays, or nil if there are several new merged cells
    let kept: CellPosition?
    /// The number of cells that lose their content
    let clearedCount: Int
  }

  /// Returns what gets lost if the cells in `area` are merged, or nil if nothing does.
  func lossOfMerging(_ area: StyleArea,
                     _ direction: MergeDirection = .all,
                     ofSheet id: SheetID) -> Merge? {
    guard let sheet = self.workbook[sheet: id], let columns = area.columns,
          let rows = area.rows else {
      return nil
    }
    let plan = MergePlan(CellArea(columns: columns, rows: rows), direction, in: sheet)
    return plan.lostCount == 0 ? nil :
      Merge(sheet: id, area: area, direction: direction,
            kept: plan.areas.count == 1 ? plan.kept.first : nil, clearedCount: plan.lostCount)
  }

  /// Merges the cells in `area` as one undo step. The first content of each new merged cell stays
  /// and gets into its first cell; formulas that refer to it follow. All other contents are
  /// deleted. This is an edit, so it can call change handlers. It waits until the engine is free.
  func mergeCells(in area: StyleArea,
                  _ direction: MergeDirection = .all,
                  ofSheet id: SheetID) async throws {
    try self.checkSize(of: area)
    try await self.whenFree {
      let index = try self.index(of: id)
      try self.checkUndamaged(.sheet(id))
      guard let columns = area.columns, let rows = area.rows else {
        throw ModelError.cannotMerge
      }
      guard !self.hidesRows(in: area, ofSheet: id) else {
        throw HiddenRowsError.selection
      }
      var workbook = self.workbook
      let style = workbook.settings.style
      let plan = MergePlan(CellArea(columns: columns, rows: rows), direction,
                           in: workbook.sheets[index])
      try self.checkSize(of: StyleArea(plan.area))
      workbook.sheets[index].split(for: plan)
      if !plan.moved.isEmpty {
        for sheet in workbook.sheets {
          try self.checkUndamaged(.sheet(sheet.id))
        }
        guard let engine = self.engine else {
          throw ModelError.notLoaded
        }
        let moves = plan.moves(ofSheet: id)
        WorkbookModel.setSources(engine.sources(after: moves), in: &workbook)
        workbook.setPredicates(engine.predicates(in: workbook, after: moves))
        for (source, target) in plan.moved {
          let content = workbook.sheets[index].cells[source]?.content
          workbook.sheets[index].copyLook(from: source, to: target, workbookStyle: style)
          workbook.sheets[index].setContent(content, at: target)
        }
      }
      for pos in plan.emptied {
        workbook.sheets[index].setContent(nil, at: pos)
      }
      workbook.sheets[index].merge(plan, workbookStyle: style)
      self.commitPaste(workbook, "Merge Cells", edited: [(id, StyleArea(plan.area))])
    }
  }

  /// Splits the merged cells that belong to `area`. Their contents stay in the first cells.
  func unmergeCells(in area: StyleArea, ofSheet id: SheetID) throws {
    try self.changeFormat(ofSheet: id, "Unmerge Cells") { content, _ in
      content.layout.mergedAreas.remove(content.layout.mergedAreas.starting(in: area))
    }
  }

  // MARK: - Sorting

  /// Returns the cells of `area` that are sorted (see `WorkbookSheet.sortArea`), or nil if there
  /// are not at least two rows.
  func sortArea(in area: StyleArea, ofSheet id: SheetID, hasHeader: Bool? = nil) -> SortArea? {
    let states = self.states[id] ?? [:]
    return self.workbook[sheet: id].map { self.visible($0) }?
      .sortArea(in: area, hasHeader: hasHeader) { states[$0] }
  }

  /// Sorts rows by the values in `columns`, of which the first one is the most important, as one
  /// undo step. Formulas in these columns are computed first. This does not call change handlers,
  /// since no content is new. It waits until the engine is free.
  func sort(_ area: SortArea, by columns: [SortColumn], ofSheet id: SheetID) async throws {
    var pending: CellPosition? = nil
    // Edits can make formulas pending again meanwhile, but not forever
    for _ in 0..<5 {
      try await self.whenFree {
        pending = try self.sortIfComputed(area, by: columns, ofSheet: id)
      }
      if pending == nil {
        return
      }
      await self.waitUntilIdle()
    }
    if let pending {
      throw SortError.notComputed(pending)
    }
  }

  private func pendingCells(for area: SortArea,
                            by columns: [SortColumn],
                            ofSheet id: SheetID) throws -> [CellPosition] {
    guard let engine = self.engine else {
      throw ModelError.notLoaded
    }
    guard let sheet = engine.sheet(id) else {
      throw ModelError.unknownSheet
    }
    let index = try self.index(of: id)
    return sheet.pendingCells(for: area, by: columns, in: self.visible(self.workbook.sheets[index]))
  }

  /// Returns a formula if some have to be computed first, which then starts. The engine has to be
  /// free.
  private func sortIfComputed(_ area: SortArea,
                              by columns: [SortColumn],
                              ofSheet id: SheetID) throws -> CellPosition? {
    let index = try self.index(of: id)
    try self.checkUndamaged(.sheet(id))
    let pending = try self.pendingCells(for: area, by: columns, ofSheet: id)
    if let first = pending.first {
      guard self.isTrusted else {
        throw SortError.notTrusted(first)
      }
      if let stopped = pending.first(where: { self.stopped[id]?.contains($0) ?? false }) {
        throw SortError.notComputed(stopped)
      }
      self.needsRecalculation = true
      return first
    }
    guard let sheet = self.engine?.sheet(id) else {
      throw ModelError.notLoaded
    }
    var workbook = self.workbook
    let locale = workbook.settings.locale.map { Locale(identifier: $0) } ?? .current
    let plan = try SortPlan(area, by: columns, in: self.visible(workbook.sheets[index]),
                            locale: locale) {
      sheet.sortKey(at: $0)
    }
    guard !plan.isEmpty else {
      return nil
    }
    workbook.sheets[index].sort(plan, formulas: sheet.sources(sortedBy: plan),
                                workbookStyle: workbook.settings.style)
    self.cut = nil
    // The results move with their formulas, and stopped formulas stay stopped
    var states = self.states
    states[id] = plan.moved(states[id] ?? [:])
    let stopped = self.stopped[id].map { Set($0.map { plan.target(of: $0) }) }
    var revision = self.revision(of: workbook)
    revision.states = states
    if let kept = revision.views[id]?.kept, !kept.isEmpty, plan.columns == nil {
      revision.views[id]?.kept = IndexRanges(kept.ranges.flatMap { $0 }.map {
        let row = plan.target(of: CellPosition(column: 0, row: $0)).row
        return row...row
      })
    }
    self.change("Sort", to: revision)
    self.stopped[id] = stopped
    return nil
  }

  // MARK: - Styles and sizes

  /// Changes the styles in `area`. If `id` is given and the last change of the document had the
  /// same one, both are a single undo step. While a program is running that can change the
  /// document, this waits until it has ended.
  func changeStyles(in area: StyleArea,
                    ofSheet sheet: SheetID,
                    id: AnyHashable? = nil,
                    _ change: @escaping (inout CellStyle) -> Void) throws {
    try self.changeVisibleStyles(in: area, ofSheet: sheet, id: id) { content, area, _ in
      content.changeStyles(in: area, change)
    }
  }

  /// Makes `properties` of the cells in `area` automatic, also if their defaults have others.
  func resetStyles(_ properties: StyleProperties,
                   in area: StyleArea,
                   ofSheet sheet: SheetID) throws {
    try self.changeVisibleStyles(in: area, ofSheet: sheet) { content, area, workbookStyle in
      content.resetStyles(properties, in: area, workbookStyle: workbookStyle)
    }
  }

  /// Makes the cells in `area` look as if they never had a style.
  func clearStyles(in area: StyleArea, ofSheet sheet: SheetID) throws {
    try self.changeVisibleStyles(in: area, ofSheet: sheet) { content, area, workbookStyle in
      content.clearStyles(in: area, workbookStyle: workbookStyle)
    }
  }

  /// Sets borders, or removes them if `edge` is nil (see `WorkbookSheet.setBorders`).
  func setBorders(_ edges: BorderEdges,
                  _ edge: CellBorders.Edge?,
                  in area: StyleArea,
                  ofSheet sheet: SheetID) throws {
    try self.changeVisibleStyles(in: area, ofSheet: sheet) { content, area, workbookStyle in
      content.setBorders(edges, edge, in: area, workbookStyle: workbookStyle)
    }
  }

  /// Changes the styles of the visible cells in `area`. If the active view hides rows, `change`
  /// gets a sheet that does not have them, and the area in it.
  private func changeVisibleStyles(
    in area: StyleArea,
    ofSheet sheet: SheetID,
    id: AnyHashable? = nil,
    change: @escaping (inout WorkbookSheet, StyleArea, CellStyle) -> Void
  ) throws {
    try self.checkSize(of: self.visibleArea(area, ofSheet: sheet) ?? area)
    try self.changeFormat(ofSheet: sheet, "Format Cells", id: id) { content, workbookStyle in
      // This can happen later, so the visible rows are not known before
      guard let rows = self.visibleRows(ofSheet: sheet) else {
        change(&content, area, workbookStyle)
        return
      }
      if let area = rows.compacted(area, rowCount: content.layout.rowCount) {
        var compact = rows.compacted(content)
        change(&compact, area, workbookStyle)
        // Styles have no effect on merged cells, so this does not fail
        content = (try? rows.expanded(compact, into: content)) ?? content
      }
    }
  }

  /// Returns the visible cells of `area`, with the rows counted without the hidden ones. Nil if the
  /// active view hides nothing.
  private func visibleArea(_ area: StyleArea, ofSheet id: SheetID) -> StyleArea? {
    guard let rows = self.visibleRows(ofSheet: id), let sheet = self.workbook[sheet: id] else {
      return nil
    }
    return rows.compacted(area, rowCount: sheet.layout.rowCount)
  }

  /// Returns the different styles of the visible cells in `area`.
  func styles(in area: StyleArea, ofSheet id: SheetID) -> Set<CellStyle> {
    guard let sheet = self.workbook[sheet: id] else {
      return []
    }
    let style = self.workbook.settings.style
    guard let rows = self.visibleRows(ofSheet: id),
          let visible = rows.compacted(area, rowCount: sheet.layout.rowCount) else {
      return sheet.effectiveStyles(in: area, workbookStyle: style)
    }
    return rows.compacted(sheet).effectiveStyles(in: visible, workbookStyle: style)
  }

  /// Turns a property such as bold on, or off if all cells in `area` have it.
  func toggleStyle(_ property: WritableKeyPath<CellStyle, Bool?>,
                   in area: StyleArea,
                   ofSheet sheet: SheetID) throws {
    let isOn = self.styles(in: area, ofSheet: sheet).allSatisfy { $0[keyPath: property] ?? false }
    try self.changeStyles(in: area, ofSheet: sheet) { $0[keyPath: property] = !isOn }
  }

  /// Sets the widths of columns; nil is the default width.
  func setColumnWidths(_ widths: [Int: Double?], ofSheet sheet: SheetID) throws {
    try self.changeFormat(ofSheet: sheet, "Change Column Width") { content, _ in
      for (column, width) in widths {
        content.layout.columnWidths[column] = width
      }
    }
  }

  /// Sets the heights of rows, which then do not follow their content any more.
  func setRowHeights(_ heights: [Int: Double], ofSheet sheet: SheetID) throws {
    try self.setRowHeights(heights, ofSheet: sheet, "Change Row Height")
  }

  /// Makes the heights of rows follow their content, or fixes them. `heights` contains the rows
  /// with the heights that they have at the moment.
  func setAutomaticHeight(_ isAutomatic: Bool,
                          ofRows heights: [Int: Double],
                          ofSheet sheet: SheetID) throws {
    try self.setRowHeights(isAutomatic ? heights.mapValues { _ in nil } : heights, ofSheet: sheet,
                           (isAutomatic ? "Automatic" : "Fixed") + " Row Height" +
                             (heights.count == 1 ? "" : "s"))
  }

  private func setRowHeights(_ heights: [Int: Double?],
                             ofSheet sheet: SheetID,
                             _ actionName: String) throws {
    try self.changeFormat(ofSheet: sheet, actionName) { content, _ in
      for (row, height) in heights {
        content.layout.rowHeights[row] = height
      }
    }
  }

  /// Sets how many of the first columns do not scroll.
  func setFrozenColumns(_ count: Int, ofSheet sheet: SheetID) throws {
    try self.changeFormat(ofSheet: sheet, count == 0 ? "Unfreeze Columns" : "Freeze Columns") {
      content, _ in
      content.layout.frozenColumns = count
    }
  }

  /// Sets how many of the first rows do not scroll.
  func setFrozenRows(_ count: Int, ofSheet sheet: SheetID) throws {
    try self.changeFormat(ofSheet: sheet, count == 0 ? "Unfreeze Rows" : "Freeze Rows") {
      content, _ in
      content.layout.frozenRows = count
    }
  }

  /// Hides columns, or shows them again: in the active view, or without one in the sheet.
  func setHidden(_ isHidden: Bool, columns: ClosedRange<Int>, ofSheet sheet: SheetID) throws {
    let layout = self.visible(self.workbook.sheets[try self.index(of: sheet)]).layout
    guard !isHidden || layout.canHide(columns: columns) else {
      throw ModelError.nothingVisible
    }
    let name = (isHidden ? "Hide Column" : "Unhide Column") + (columns.count == 1 ? "" : "s")
    if var view = self.activeView(ofSheet: sheet) {
      view.hiddenColumns = layout.hiddenColumns
      if isHidden {
        view.hiddenColumns.insert(columns)
      } else {
        view.hiddenColumns.remove(columns)
      }
      try self.setView(view, ofSheet: sheet, name)
      return
    }
    try self.changeFormat(ofSheet: sheet, name) { content, _ in
      if !isHidden {
        content.layout.hiddenColumns.remove(columns)
      } else if columns.upperBound < content.layout.columnCount &&
                  content.layout.canHide(columns: columns) {
        // Otherwise, a program has changed the sheet in the meantime
        content.layout.hiddenColumns.insert(columns)
      }
    }
  }

  /// Hides rows, or shows them again: in the active view, or without one in the sheet.
  func setHidden(_ isHidden: Bool, rows: ClosedRange<Int>, ofSheet sheet: SheetID) throws {
    let index = try self.index(of: sheet)
    let layout = self.visible(self.workbook.sheets[index]).layout
    guard !isHidden || layout.canHide(rows: rows) else {
      throw ModelError.nothingVisible
    }
    let name = (isHidden ? "Hide Row" : "Unhide Row") + (rows.count == 1 ? "" : "s")
    if var view = self.activeView(ofSheet: sheet) {
      view.hiddenRows = self.withoutFilters(self.workbook.sheets[index]).layout.hiddenRows
      if isHidden {
        // Not those that the filters hide
        for row in (self.activeViews[sheet]?.hiddenRows ?? IndexRanges()).outside(in: rows) {
          view.hiddenRows.insert(row...row)
        }
      } else {
        view.hiddenRows.remove(rows)
      }
      try self.setView(view, ofSheet: sheet, name)
      return
    }
    try self.changeFormat(ofSheet: sheet, name) { content, _ in
      if !isHidden {
        content.layout.hiddenRows.remove(rows)
      } else if rows.upperBound < content.layout.rowCount && content.layout.canHide(rows: rows) {
        content.layout.hiddenRows.insert(rows)
      }
    }
  }

  /// Adds columns at the right end of a sheet.
  func addColumns(_ count: Int, toSheet sheet: SheetID) throws {
    try self.add(count, isColumns: true, toSheet: sheet)
  }

  /// Adds rows at the bottom of a sheet.
  func addRows(_ count: Int, toSheet sheet: SheetID) throws {
    try self.add(count, isColumns: false, toSheet: sheet)
  }

  private func add(_ count: Int, isColumns: Bool, toSheet sheet: SheetID) throws {
    let layout = self.workbook.sheets[try self.index(of: sheet)].layout
    let free = isColumns ? SheetLayout.maxColumnCount - layout.columnCount :
      SheetLayout.maxRowCount - layout.rowCount
    guard count >= 1, count <= free else {
      throw ModelError.invalidSheetSize
    }
    let name = "Add " + (isColumns ? "Column" : "Row") + (count == 1 ? "" : "s")
    // Nothing has to be computed, since formulas do not depend on the size
    try self.changeFormat(ofSheet: sheet, name) { content, _ in
      // This can happen later, when a program has changed the sheet
      let layout = content.layout
      content.layout.grow(toContain: isColumns ?
        StyleArea(columns: 0...(layout.columnCount + count - 1), rows: nil) :
        StyleArea(columns: nil, rows: 0...(layout.rowCount + count - 1)))
    }
  }

  private func checkSize(of area: StyleArea) throws {
    if let count = area.count, count > WorkbookProcedures.maxCells {
      throw ModelError.tooManyCells
    }
  }

  /// Changes styles or sizes of a sheet, on which no formula depends. So unlike with `change`, the
  /// engine has nothing to do, and undo does not keep a copy of the workbook. `change` also gets
  /// the default style of the workbook.
  private func changeFormat(ofSheet sheet: SheetID,
                            _ actionName: String,
                            id: AnyHashable? = nil,
                            _ change: @escaping (inout WorkbookSheet, CellStyle) -> Void) throws {
    let index = try self.index(of: sheet)
    try self.checkUndamaged(.sheet(sheet))
    // Otherwise, the changes of the program would have to be discarded
    guard !self.isWriting else {
      self.waiting.append {
        // It fails if the sheet was deleted meanwhile
        try? self.changeFormat(ofSheet: sheet, actionName, id: id, change)
      }
      return
    }
    let old = self.workbook.sheets[index]
    var new = old
    change(&new, self.workbook.settings.style)
    var previous = Format(sheet: sheet, cells: [:], styles: old.styles, layout: old.layout)
    // The contents are the same, and comparing them would take long
    for (pos, cell) in new.cells {
      let style = old.cells[pos]?.style
      if cell.style != style {
        previous.cells.updateValue(style, forKey: pos)
      }
    }
    for (pos, cell) in old.cells where new.cells[pos] == nil {
      previous.cells.updateValue(cell.style, forKey: pos)
    }
    guard !previous.cells.isEmpty || new.styles != old.styles || new.layout != old.layout else {
      return
    }
    if let id, let step = self.formatStep, step.id == id, step.version == self.version,
       step.previous.sheet == sheet {
      previous = Format(sheet: sheet,
                        cells: step.previous.cells.merging(previous.cells) { first, _ in first },
                        styles: step.previous.styles, layout: step.previous.layout)
      self.undoManager?.removeAllActions(withTarget: step)
    }
    self.workbook.sheets[index] = new
    self.layoutChanged(from: old, to: new)
    let step = FormatStep(id, previous: previous, version: self.version)
    self.formatStep = step
    self.undoTargets.add(step)
    self.undoManager?.registerUndo(withTarget: step) { [weak self] _ in
      // The undo manager does not retain its target, so this closure has to refer to it
      self?.restore(step.previous, actionName)
    }
    self.undoManager?.setActionName(actionName)
  }

  private func restore(_ format: Format, _ actionName: String) {
    guard let index = self.workbook.sheets.firstIndex(where: { $0.id == format.sheet }) else {
      return
    }
    var sheet = self.workbook.sheets[index]
    var previous = Format(sheet: sheet.id, cells: [:], styles: sheet.styles, layout: sheet.layout)
    for (pos, style) in format.cells {
      var cell = sheet.cells[pos] ?? Cell()
      previous.cells.updateValue(cell.style, forKey: pos)
      cell.style = style
      sheet.cells[pos] = cell.isEmpty ? nil : cell
    }
    sheet.styles = format.styles
    sheet.layout = format.layout
    let old = self.workbook.sheets[index]
    self.workbook.sheets[index] = sheet
    self.layoutChanged(from: old, to: sheet)
    self.registerUndo(actionName) { model in
      model.restore(previous, actionName)
    }
  }

  /// Merged cells and frozen rows have an effect on the rows of a view.
  private func layoutChanged(from old: WorkbookSheet, to new: WorkbookSheet) {
    if self.activeViews[new.id] != nil,
       old.layout.mergedAreas != new.layout.mergedAreas ||
         old.layout.frozenRows != new.layout.frozenRows {
      self.viewsChanged()
    }
  }

  // MARK: - Rows and columns

  /// Inserts or deletes rows or columns. Formulas follow the moved cells. If `source` is not nil,
  /// inserted ones get the format and size of this row or column. Rows that the active view hides
  /// are not deleted. Returns when the document has changed.
  func apply(_ change: CSSheetChange,
             likeIndex source: Int? = nil,
             toSheet id: SheetID) async throws {
    guard change.isValid else {
      throw ModelError.invalidChange
    }
    try await self.whenFree {
      let index = try self.index(of: id)
      guard self.workbook.sheets[index].layout.permits(change) else {
        throw ModelError.invalidSheetSize
      }
      for sheet in self.workbook.sheets {
        try self.checkUndamaged(.sheet(sheet.id))
      }
      guard let engine = self.engine else {
        throw ModelError.notLoaded
      }
      let changes = self.visibleChanges(of: change, ofSheet: id)
      guard !changes.isEmpty else {
        return
      }
      self.cut = nil
      self.registerRestoring(self.revision, change.actionName)
      for change in changes {
        self.apply(change, likeIndex: source, toSheetAt: index, engine)
      }
      self.rowHeights.changedAll(ofSheet: id)
      self.refresh()
      self.needsRecalculation = true
    }
  }

  /// If the active view hides some of the rows that are deleted, returns the changes that delete
  /// the others, from bottom to top.
  private func visibleChanges(of change: CSSheetChange, ofSheet id: SheetID) -> [CSSheetChange] {
    guard change.affectsRows, !change.isInsertion,
          let hidden = self.activeViews[id]?.hiddenRows else {
      return [change]
    }
    let rows = IndexRanges([change.index...(change.index + change.count - 1)])
    return rows.subtracting(hidden).ranges.reversed().map {
      .deleteRows(at: $0.lowerBound, count: $0.count)
    }
  }

  private func apply(_ change: CSSheetChange,
                     likeIndex source: Int?,
                     toSheetAt index: Int,
                     _ engine: EngineWorkbook) {
    let id = self.workbook.sheets[index].id
    let predicates = engine.predicates(in: self.workbook, after: change, toSheet: id)
    let sources = engine.apply(change, toSheet: id)
    var workbook = self.workbook
    workbook.apply(change, likeIndex: source, toSheet: id, sources: sources)
    workbook.setPredicates(predicates)
    self.workbook = workbook
    engine.setTables(self.workbook.sheets[index].tables, ofSheet: id)
    self.states[id] = change.moved(self.states[id] ?? [:])
    self.stopped[id] = Set((self.stopped[id] ?? []).compactMap { change.adjusted($0) })
    if change.affectsRows {
      self.activeViews[id]?.moveRows { $0.moved(by: change) }
      if change.isInsertion {
        self.activeViews[id]?.kept.insert(change.index...(change.index + change.count - 1))
      }
    }
  }

  /// Moves columns or rows to another place in their sheet, as one undo step. Formulas still refer to
  /// the same cells. This does not call change handlers, since no content is new. Returns when the
  /// document has changed.
  func move(_ move: IndexMove, ofSheet id: SheetID) async throws {
    try await self.whenFree {
      let index = try self.index(of: id)
      guard self.workbook.sheets[index].layout.permits(move) else {
        throw ModelError.invalidChange
      }
      guard move.isColumns || !self.hidesRows(in: StyleArea(columns: nil, rows: move.indices),
                                              ofSheet: id) else {
        throw HiddenRowsError.selection
      }
      for sheet in self.workbook.sheets {
        try self.checkUndamaged(.sheet(sheet.id))
      }
      guard let engine = self.engine else {
        throw ModelError.notLoaded
      }
      guard !move.isEmpty else {
        return
      }
      let plan = try MovePlan(move, in: self.workbook.sheets[index])
      var workbook = self.workbook
      workbook.move(plan, ofSheet: id, sources: engine.sources(after: plan, ofSheet: id))
      workbook.setPredicates(engine.predicates(in: self.workbook, after: plan, ofSheet: id))
      self.cut = nil
      // The results move with their formulas, and stopped formulas stay stopped
      var states = self.states
      states[id] = plan.moved(states[id] ?? [:])
      let stopped = self.stopped[id].map { Set($0.map { plan.target(of: $0) }) }
      var revision = self.revision(of: workbook)
      revision.states = states
      if !move.isColumns {
        revision.views[id]?.moveRows { move.moved($0) }
      }
      self.change(move.actionName, to: revision)
      self.stopped[id] = stopped
    }
  }

  private func index(of id: SheetID) throws -> Int {
    guard let index = self.workbook.sheets.firstIndex(where: { $0.id == id }) else {
      throw ModelError.unknownSheet
    }
    return index
  }

  func checkUndamaged(_ part: WorkbookBundle.Part) throws {
    if self.workbook.damagedParts.contains(part) {
      throw ModelError.damaged(part)
    }
  }

  /// What a cell shows until the engine has read it
  private static func preliminaryState(of content: CellContent,
                                       result: SheetResults.Result? = nil) -> CellState {
    switch content {
      case .value(let value, _):
        return CellState(value)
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
    try self.checkSheetName(sheet.name)
    self.change("Add Sheet") { workbook in
      workbook.sheets.append(sheet)
    }
  }

  private func checkSheetName(_ name: String) throws {
    guard !name.allSatisfy(\.isWhitespace) else {
      throw ModelError.invalidSheetName(name)
    }
    guard !self.workbook.sheets.contains(where: { $0.name == name }) else {
      throw ModelError.duplicateSheetName(name)
    }
  }

  /// Adds a copy of a sheet after it. The formulas of the copy refer to its own cells, except where
  /// they contain the name of the sheet. Returns the identifier of the copy.
  @discardableResult
  func duplicateSheet(_ id: SheetID) throws -> SheetID {
    let index = try self.index(of: id)
    for part in WorkbookBundle.Part.all(ofSheet: id) {
      try self.checkUndamaged(part)
    }
    let sheets = self.workbook.sheets
    let copy = sheets[index].copy(named: sheets[index].name.copyName { name in
      sheets.contains { $0.name == name }
    })
    var revision = self.revision
    revision.workbook.sheets.insert(copy, at: index + 1)
    // They are visible until the formulas are computed
    revision.states[copy.id] = self.states[id]
    self.change("Duplicate Sheet", to: revision)
    return copy.id
  }

  /// Adds a copy of a sheet, a table, a view, a program or a library after it. Returns the copy,
  /// or nil if the user cannot duplicate the item.
  @discardableResult
  func duplicate(_ item: WorkbookItem) throws -> WorkbookItem? {
    switch item {
      case .sheet(let id):
        return .sheet(try self.duplicateSheet(id))
      case .table(let id, let sheet):
        return .table(try self.duplicateTable(id, ofSheet: sheet), sheet)
      case .view(let id, let sheet):
        return .view(try self.duplicateView(id, ofSheet: sheet), sheet)
      case .code(.program(let id)):
        guard let index = self.workbook.programs.firstIndex(where: { $0.id == id }) else {
          return nil
        }
        try self.checkUndamaged(.program(id))
        let programs = self.workbook.programs
        let copy = programs[index].copy(named: programs[index].name.copyName { name in
          programs.contains { $0.name == name }
        })
        self.change("Duplicate Program") { workbook in
          workbook.programs.insert(copy, at: index + 1)
        }
        return .code(.program(copy.id))
      case .code(.library(let id)):
        guard let index = self.workbook.libraries.firstIndex(where: { $0.id == id }) else {
          return nil
        }
        try self.checkUndamaged(.library(id))
        let copy = self.workbook.libraries[index].copy(among: self.workbook.libraries)
        self.change("Duplicate Library") { workbook in
          workbook.libraries.insert(copy, at: index + 1)
        }
        return .code(.library(copy.id))
      case .code, .asset:
        return nil
    }
  }

  /// The copy of a table that was read from a file uses the same file.
  private func duplicateTable(_ id: TableID, ofSheet sheet: SheetID) throws -> TableID {
    let tables = self.workbook[sheet: sheet]?.tables ?? []
    guard let position = tables.firstIndex(where: { $0.id == id }) else {
      throw ModelError.unknownTable
    }
    let copy = tables[position].copy(named: tables[position].name.copyName { name in
      tables.contains { $0.name == name }
    })
    let index = try self.checkTable(copy, sheet: sheet)
    self.change("Duplicate Table") { workbook in
      workbook.sheets[index].tables.insert(copy, at: position + 1)
    }
    return copy.id
  }

  /// Renames a sheet, a table, a view or a program. Formulas follow, but the text of programs
  /// stays as it is (see `leftUses`).
  func rename(_ item: WorkbookItem, to name: String) throws {
    switch item {
      case .sheet(let id):
        try self.renameSheet(id, to: name)
      case .table(let id, let sheet):
        guard var table = self.workbook[sheet: sheet]?.tables.first(where: { $0.id == id }) else {
          throw ModelError.unknownTable
        }
        table.name = name
        try self.setTable(table, ofSheet: sheet)
      case .view(let id, let sheet):
        try self.renameView(id, ofSheet: sheet, to: name)
      case .code(.program(let id)):
        try self.renameProgram(id, to: name)
      case .code, .asset:
        break
    }
  }

  private func renameSheet(_ id: SheetID, to name: String) throws {
    let index = try self.index(of: id)
    try self.checkUndamaged(.sheet(id))
    let old = self.workbook.sheets[index].name
    guard name != old else {
      return
    }
    try self.checkSheetName(name)
    let change = NameChange(kind: .sheet, old: old, new: name)
    self.change("Rename Sheet") { workbook in
      workbook.sheets[index].name = name
      workbook.renameUses(change)
    }
    self.findUses(after: change)
  }

  private func renameView(_ id: ViewID, ofSheet sheet: SheetID, to name: String) throws {
    guard var view = self.workbook[sheet: sheet]?.view(id) else {
      throw ModelError.unknownView
    }
    let old = view.name
    view.name = name
    let index = try self.checkView(view, sheet: sheet)
    guard name != old else {
      return
    }
    let change = NameChange(kind: .view(sheet: self.workbook.sheets[index].name), old: old,
                            new: name)
    self.change("Rename View") { workbook in
      if let position = workbook.sheets[index].views.firstIndex(where: { $0.id == id }) {
        workbook.sheets[index].views[position] = view
      }
      workbook.renameUses(change)
    }
    self.findUses(after: change)
  }

  private func renameProgram(_ id: ProgramID, to name: String) throws {
    guard let index = self.workbook.programs.firstIndex(where: { $0.id == id }) else {
      return
    }
    try self.checkUndamaged(.program(id))
    let old = self.workbook.programs[index].name
    guard name != old else {
      return
    }
    guard !name.allSatisfy(\.isWhitespace) else {
      throw ModelError.invalidProgramName(name)
    }
    guard !self.workbook.programs.contains(where: { $0.name == name }) else {
      throw ModelError.duplicateProgramName(name)
    }
    self.change("Rename Program") { workbook in
      workbook.programs[index].name = name
    }
    // As in (load "Rates")
    self.leftUses = self.workbook.programs(where: { $0.contains("\"\(old)\"") }) {
      try? self.assets.data(ofAsset: $0)
    }.map { .code($0) }
  }

  func findUses(after change: NameChange) {
    self.findUses(after: [change])
  }

  private func findUses(after changes: [NameChange]) {
    var uses: [NameUse] = []
    for change in changes {
      uses += self.workbook.uses(after: change) { try? self.assets.data(ofAsset: $0) }
        .filter { !uses.contains($0) }
    }
    self.leftUses = uses
  }

  /// Moves a sheet, a table, a view, a program or a library before the one that is now at position
  /// `index` among its siblings, or to the end.
  func move(_ item: WorkbookItem, to index: Int) {
    guard let siblings = self.workbook.siblings(of: item),
          let position = siblings.firstIndex(of: item), 0...siblings.count ~= index,
          index != position && index != position + 1 else {
      return
    }
    func move<Element>(_ elements: inout [Element]) {
      let element = elements.remove(at: position)
      elements.insert(element, at: index > position ? index - 1 : index)
    }
    switch item {
      case .sheet:
        self.change("Move Sheet") { move(&$0.sheets) }
      case .table(_, let sheet):
        self.change("Move Table") { workbook in
          if let sheet = workbook.sheets.firstIndex(where: { $0.id == sheet }) {
            move(&workbook.sheets[sheet].tables)
          }
        }
      case .view(_, let sheet):
        self.change("Move View") { workbook in
          if let sheet = workbook.sheets.firstIndex(where: { $0.id == sheet }) {
            move(&workbook.sheets[sheet].views)
          }
        }
      case .code(.program):
        self.change("Move Program") { move(&$0.programs) }
      case .code(.library):
        self.change("Move Library") { move(&$0.libraries) }
      case .code, .asset:
        break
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

  // MARK: - Views

  /// The definition of the active view of a sheet; nil if all rows are shown, or if it is a view of
  /// a program, which the user cannot change
  func activeView(ofSheet id: SheetID) -> SheetView? {
    return self.activeViews[id].flatMap { self.workbook[sheet: id]?.view($0.id) }
  }

  /// Returns the views that programs have added to a sheet, in the order of the menu.
  func programViews(ofSheet id: SheetID) -> [ProgramView] {
    return self.programViews.filter { $0.sheet == id }
  }

  /// Returns the definition of a view of the document or of a program.
  private func definition(of view: ViewID, ofSheet id: SheetID) -> SheetView? {
    return self.workbook[sheet: id]?.view(view) ??
      self.programViews.first { $0.id == view && $0.sheet == id }?.definition
  }

  /// Returns why a view does not work as defined; nil if it does. Whether the expression of a view
  /// fails is only known after it was active.
  func error(of id: ViewID, ofSheet sheet: SheetID) -> String? {
    guard let view = self.definition(of: id, ofSheet: sheet) else {
      return nil
    }
    if let error = view.definitionError {
      return error
    } else if let state = self.activeViews[sheet].flatMap({ $0.id == id ? $0.state : nil }),
              state.error != nil || !state.isPending {
      return state.error
    }
    return self.lastViewErrors[id].flatMap { $0.view == view ? $0.message : nil }
  }

  /// Shows a sheet through one of its views, or all rows if `view` is nil. This is not a change of
  /// the document. The rows of the last view stay until the new ones are found.
  func showView(_ view: ViewID?, ofSheet id: SheetID) throws {
    let old = self.activeViews[id]
    if let old, old.id != view, !old.state.isPending,
       let definition = self.definition(of: old.id, ofSheet: id) {
      self.lastViewErrors[old.id] = old.state.error.map { (definition, $0) }
    }
    guard let view else {
      if old != nil {
        self.activeViews[id] = nil
        self.viewsChanged()
      }
      return
    }
    guard let definition = self.definition(of: view, ofSheet: id) else {
      throw ModelError.unknownView
    }
    guard self.isTrusted || !definition.runsCode else {
      throw ModelError.viewNeedsTrust
    }
    if old?.id != view {
      var state = ViewState(isPending: true)
      state.hidden = old?.hiddenRows ?? IndexRanges()
      self.activeViews[id] = ActiveView(id: view, state: state)
      self.viewsChanged()
    }
  }

  /// Hides the edited rows that do not belong to the active view.
  func reapplyView(ofSheet id: SheetID) {
    self.activeViews[id]?.kept = IndexRanges()
  }

  /// How many rows with content the active view shows, and how many there are
  func rowCounts(ofSheet id: SheetID) -> (shown: Int, total: Int)? {
    guard let active = self.activeViews[id], let sheet = self.workbook[sheet: id] else {
      return nil
    }
    guard let rows = active.state.rows else {
      return (0, 0)
    }
    let hidden = active.hiddenRows.union(self.withoutFilters(sheet).layout.hiddenRows)
    return (hidden.outside(in: rows).count, rows.count)
  }

  /// Returns a view without filters that hides the same columns and rows as the sheet does now,
  /// with all rows or through its active view.
  func newView(ofSheet id: SheetID) -> SheetView {
    let sheet = self.workbook[sheet: id]
    var view = SheetView(name: "View".unusedName { name in
      sheet?.views.contains { $0.name == name } ?? false ||
        self.programViews(ofSheet: id).contains { $0.name == name }
    })
    if let layout = sheet.map({ self.withoutFilters($0).layout }) {
      view.hiddenColumns = layout.hiddenColumns
      view.hiddenRows = layout.hiddenRows
    }
    return view
  }

  func addView(_ view: SheetView, toSheet id: SheetID) throws {
    let index = try self.checkView(view, sheet: id)
    self.change("Add View") { workbook in
      workbook.sheets[index].views.append(view)
    }
  }

  /// Replaces the definition of the view that has the identifier of `view`. If the last change of
  /// the document had the same `step`, both are a single undo step.
  func setView(_ view: SheetView,
               ofSheet id: SheetID,
               _ actionName: String = "Edit View",
               step: AnyHashable? = nil) throws {
    let index = try self.checkView(view, sheet: id)
    guard let position = self.workbook.sheets[index].views.firstIndex(where: {
      $0.id == view.id
    }) else {
      throw ModelError.unknownView
    }
    guard self.workbook.sheets[index].views[position] != view else {
      return
    }
    var workbook = self.workbook
    workbook.sheets[index].views[position] = view
    self.change(actionName, to: self.revision(of: workbook), step: step)
  }

  /// Sets the filter of a column. The column is added to those with filters if needed.
  func setFilter(_ filter: ColumnFilter,
                 ofColumn column: Int,
                 view id: ViewID,
                 sheet: SheetID,
                 step: AnyHashable? = nil) throws {
    guard var view = self.workbook[sheet: sheet]?.view(id) else {
      throw ModelError.unknownView
    }
    view.filters[column] = filter
    try self.setView(view, ofSheet: sheet, "Filter", step: step)
  }

  /// Prepares a column for its panel: adds it to those with filters if needed, and without an
  /// active view, adds one and shows it.
  func enableFilter(ofColumn column: Int, sheet id: SheetID) throws {
    if let view = self.activeView(ofSheet: id) {
      if view.filters[column] == nil {
        try self.setFilter(.all, ofColumn: column, view: view.id, sheet: id)
      }
    } else {
      var view = self.newView(ofSheet: id)
      view.filters[column] = .all
      try self.addView(view, toSheet: id)
      try self.showView(view.id, ofSheet: id)
    }
  }

  private func duplicateView(_ id: ViewID, ofSheet sheet: SheetID) throws -> ViewID {
    let views = self.workbook[sheet: sheet]?.views ?? []
    guard let position = views.firstIndex(where: { $0.id == id }) else {
      throw ModelError.unknownView
    }
    let copy = views[position].copy(named: views[position].name.copyName { name in
      views.contains { $0.name == name } ||
        self.programViews(ofSheet: sheet).contains { $0.name == name }
    })
    let index = try self.checkView(copy, sheet: sheet)
    self.change("Duplicate View") { workbook in
      workbook.sheets[index].views.insert(copy, at: position + 1)
    }
    return copy.id
  }

  /// Removes a view. If it is active, all rows are shown.
  func removeView(_ id: ViewID, ofSheet sheet: SheetID) throws {
    let index = try self.index(of: sheet)
    try self.checkUndamaged(.sheet(sheet))
    guard self.workbook.sheets[index].view(id) != nil else {
      throw ModelError.unknownView
    }
    self.change("Delete View") { workbook in
      workbook.sheets[index].views.removeAll { $0.id == id }
    }
  }

  /// Can `view` be in the sheet? Returns the position of the sheet.
  private func checkView(_ view: SheetView, sheet id: SheetID) throws -> Int {
    let index = try self.index(of: id)
    try self.checkUndamaged(.sheet(id))
    guard !view.name.allSatisfy(\.isWhitespace) else {
      throw ModelError.invalidViewName(view.name)
    }
    guard !self.workbook.sheets[index].views.contains(where: {
      $0.id != view.id && $0.name == view.name
    }), !self.programViews(ofSheet: id).contains(where: { $0.name == view.name }) else {
      throw ModelError.duplicateViewName(view.name)
    }
    return index
  }

  /// A value in the list for filtering a column
  nonisolated struct FilterEntry: Identifiable, Hashable, Sendable {
    let value: FilterValue
    /// What the cell shows
    let label: String
    /// The number of rows with the value that the rest of the view shows
    let count: Int

    var id: FilterValue {
      return self.value
    }
  }

  /// The longest list of values for filtering a column
  nonisolated static let maxFilterEntries = 1000

  /// Returns the values of a column in the rows that the rest of the active view shows, in the
  /// order of sorting. If there are too many, the last ones are missing. This waits until all
  /// formulas are computed.
  func filterEntries(ofColumn column: Int, sheet id: SheetID) async throws -> [FilterEntry] {
    var found: [EngineView.Entry]? = nil
    // Edits can make the view pending again meanwhile, but not forever
    for _ in 0..<5 where found == nil {
      await self.waitUntilIdle()
      try await self.whenFree {
        if let view = self.engine?.views[id], !view.isPending {
          found = view.entries(ofColumn: column)
        }
      }
    }
    let locale = self.workbook.settings.locale.map { Locale(identifier: $0) } ?? .current
    let entries = (found ?? []).sorted {
      $0.key.compare(to: $1.key, isDescending: false, locale: locale) == .orderedAscending
    }
    return entries.prefix(WorkbookModel.maxFilterEntries).map {
      FilterEntry(value: $0.value, label: self.label(of: $0, sheet: id), count: $0.count)
    }
  }

  private func label(of entry: EngineView.Entry, sheet id: SheetID) -> String {
    switch entry.value {
      case .blank:
        return String(localized: "(Blank)")
      case .error:
        return String(localized: "(Errors)")
      case .other:
        return String(localized: "(Other Values)")
      case .date(let day):
        let format = ValueFormat(.date)
        let locale = self.workbook.settings.locale
        return ValueFormatter.shared.text(.date(day), format, locale: locale) ??
          "\(day.year)-\(day.month)-\(day.day)"
      case .number, .text, .boolean:
        let settings = self.workbook.settings
        let style = self.workbook[sheet: id]?.effectiveStyle(at: entry.position,
                                                             workbookStyle: settings.style)
        return CellText(self.state(of: entry.position, sheet: id), style: style ?? CellStyle(),
                        locale: settings.locale).text
    }
  }

  /// Returns what a cell shows, for the menu that filters rows by its value.
  func filterLabel(at pos: CellPosition, sheet id: SheetID) -> String {
    let cell = self.workbook[sheet: id]?.layout.mergedAreas[pos]?.first ?? pos
    let state = self.state(of: cell, sheet: id)
    if state?.error != nil {
      return String(localized: "(Errors)")
    }
    let text = state?.text ?? ""
    return text.isEmpty ? state?.value == nil && state?.image == nil ?
      String(localized: "(Blank)") : String(localized: "(Other Values)") :
      text.count > 30 ? text.prefix(30) + "…" : text
  }

  /// Shows only the rows with the value of a cell in its column, or hides them. Without an active
  /// view, this adds one and shows it.
  func filterRows(byValueAt pos: CellPosition, hides: Bool, ofSheet id: SheetID) async throws {
    try await self.whenFree {
      guard let sheet = self.workbook[sheet: id] else {
        throw ModelError.unknownSheet
      }
      let cell = sheet.layout.mergedAreas[pos]?.first ?? pos
      guard let value = self.engine?.sheet(id)?.filterValue(at: cell) else {
        throw SortError.notComputed(cell)
      }
      let active = self.activeView(ofSheet: id)
      var view = active ?? self.newView(ofSheet: id)
      // A condition is kept, but not applied anymore. The values only count if they were in use.
      var filter = view.filters[pos.column] ?? .all
      filter.values = hides ? filter.usesCondition ? .except([value]) :
        filter.values.setting([value], isShown: false) : .only([value])
      filter.usesCondition = false
      filter.unavailable = nil
      view.filters[pos.column] = filter
      if active == nil {
        try self.addView(view, toSheet: id)
        try self.showView(view.id, ofSheet: id)
      } else {
        try self.setView(view, ofSheet: id, "Filter")
      }
    }
  }

  /// Does the active view hide some of the rows of `area`?
  func hidesRows(in area: StyleArea, ofSheet id: SheetID) -> Bool {
    guard let hidden = self.activeViews[id]?.hiddenRows else {
      return false
    }
    return area.rows.map { !hidden.ranges(touching: $0).isEmpty } ?? !hidden.isEmpty
  }

  /// The visible rows for commands, or nil if the active view hides none
  private func visibleRows(ofSheet id: SheetID) -> VisibleRows? {
    return self.activeViews[id].flatMap {
      let hidden = $0.hiddenRows
      return hidden.isEmpty ? nil : VisibleRows(hiding: hidden)
    }
  }

  /// Keeps rows visible in which the user has edited cells, so that they do not disappear while the
  /// user works on them.
  private func keepRows(of positions: some Sequence<CellPosition>, ofSheet id: SheetID) {
    guard let active = self.activeViews[id] else {
      return
    }
    let hidden = active.hiddenRows
    var kept = active.kept
    for row in Set(positions.map(\.row)) where !hidden.contains(row) {
      kept.insert(row...row)
    }
    if kept != active.kept {
      self.activeViews[id]?.kept = kept
    }
  }

  /// Takes over which rows an earlier version of the document had kept visible or hidden, since the
  /// rows can have moved. The engine then finds the rows again.
  private func restoreRows(ofViews views: [SheetID: ActiveView]) {
    for (id, active) in self.activeViews {
      guard let old = views[id], old.id == active.id else {
        continue
      }
      if old.kept != active.kept {
        self.activeViews[id]?.kept = old.kept
      }
      if old.state.hidden != active.state.hidden {
        self.activeViews[id]?.state.hidden = old.state.hidden
        self.outdatedViews.insert(id)
      }
    }
  }

  /// Shows all rows of sheets whose active view was deleted.
  private func closeMissingViews() {
    for (id, active) in self.activeViews where self.definition(of: active.id, ofSheet: id) == nil {
      self.activeViews[id] = nil
    }
  }

  /// Has to be called when another view is active or if the layout of a sheet with an active view
  /// has changed.
  private func viewsChanged() {
    self.interruptRecalculation()
    self.runWaitingActions()
  }

  /// Transfers the active views to the engine, which must be free. Formulas that use a view which
  /// has changed become pending.
  private func updateViews(of engine: EngineWorkbook) {
    if engine.viewsChanged(in: self.workbook) {
      self.needsRecalculation = true
      self.refresh()
    }
    for sheet in self.workbook.sheets {
      let definition = self.activeViews[sheet.id].flatMap {
        self.definition(of: $0.id, ofSheet: sheet.id)
      }
      let input = definition.map {
        EngineView.Input($0, in: sheet, stopped: self.stopped[sheet.id] ?? [])
      }
      if engine.setView(input, ofSheet: sheet.id) {
        self.needsRecalculation = true
      } else if self.outdatedViews.contains(sheet.id), let view = engine.views[sheet.id] {
        view.invalidate()
        self.needsRecalculation = true
      }
    }
    self.outdatedViews = []
    self.refreshViewStates()
  }

  private func refreshViewStates() {
    for (id, view) in self.engine?.views ?? [:] {
      if let active = self.activeViews[id], active.id == view.input.definition.id,
         let state = view.takeChange(previous: active.state), state != active.state {
        self.activeViews[id]?.state = state
      }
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

  /// Replaces the definition of the table that has the identifier of `table`. If it has a new name,
  /// formulas follow.
  func setTable(_ table: TableDefinition, ofSheet id: SheetID) throws {
    let index = try self.checkTable(table, sheet: id)
    guard let position = self.workbook.sheets[index].tables.firstIndex(where: {
      $0.id == table.id
    }) else {
      throw ModelError.unknownTable
    }
    let old = self.workbook.sheets[index].tables[position]
    guard old != table else {
      return
    }
    if self.isModified(table.id) {
      // The unsaved changes depend on everything else
      var expected = old
      expected.invariant = table.invariant
      expected.tableInvariant = table.tableInvariant
      guard expected.hasSameContent(as: table) else {
        throw ModelError.modifiedTable(self.fullName(ofTable: table.id))
      }
    }
    let change = old.name == table.name ? nil : NameChange(
      kind: .table(sheet: self.workbook.sheets[index].name), old: old.name, new: table.name)
    self.change(change == nil ? "Edit Table" : "Rename Table") { workbook in
      workbook.sheets[index].tables[position] = table
      if let change {
        workbook.renameUses(change)
      }
    }
    if let change {
      self.findUses(after: change)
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
      try self.keepLiveAssets(at: asset)
      self.endLiveAssets([asset])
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

  // MARK: - Tables in cells

  /// Returns the content of a table in cells as it would be with the last results, e.g. before it is
  /// created.
  func preview(of table: TableDefinition, ofSheet id: SheetID) throws -> TableContent {
    guard case .region(let area, let hasNames) = table.source else {
      throw ModelError.unknownTable
    }
    let cells = self.workbook[sheet: id]?.cells ?? [:]
    let contents = cells.lazy.filter { $0.value.content != nil }.map(\.key)
    let rows = try TableRows(region: area, hasNames: hasNames, contents: contents) { pos in
      switch cells[pos]?.content {
        case nil:
          return .missing
        case .value(let value, _):
          return value.withExpr { expr, _ in TableValue(expr) }
        default:
          return self.states[id]?[pos]?.result?.withExpr { expr, _ in TableValue(expr) } ??
            .unsupported
      }
    }
    return try TableContent(rows, columns: table.columns)
  }

  private func region(_ id: TableID, ofSheet sheet: SheetID) throws -> TableDefinition {
    guard let table = self.workbook[sheet: sheet]?.tables.first(where: { $0.id == id }),
          table.source.isRegion else {
      throw ModelError.unknownTable
    }
    return table
  }

  /// Gives a table other cells. Its columns keep their types.
  func setArea(_ area: CellArea, ofTable id: TableID, sheet sheetID: SheetID) throws {
    let table = try self.region(id, ofSheet: sheetID)
    let sheet = self.workbook.sheets[try self.index(of: sheetID)]
    let source = TableSource.region(area, hasNames: table.source.nameRow != nil)
    try self.setTable(sheet.table(table, with: source, from: sheet), ofSheet: sheetID)
  }

  /// Tells whether the first row of a table has the names of its columns.
  func setHasNames(_ hasNames: Bool, ofTable id: TableID, sheet sheetID: SheetID) throws {
    let table = try self.region(id, ofSheet: sheetID)
    let sheet = self.workbook.sheets[try self.index(of: sheetID)]
    try self.setTable(sheet.table(table, hasNames: hasNames), ofSheet: sheetID)
  }

  // MARK: - Columns of tables

  /// Returns the columns of a table for changing one of them. If the definition has none, these are
  /// the ones of its source with automatic types.
  func columns(of table: TableDefinition, sheet: SheetID) throws -> [TableColumn] {
    guard table.columns.isEmpty else {
      return table.columns
    }
    let content: TableContent?
    if table.source.isRegion {
      content = try self.preview(of: table, ofSheet: sheet)
    } else {
      let state = self.tableState(table.id)
      content = state.isPending ? nil : state.content
    }
    guard let content else {
      throw ModelError.tableNotLoaded(table.name)
    }
    return content.columns.map {
      TableColumn($0.name, .automatic, sourceName: $0.sourceName)
    }
  }

  func table(_ id: TableID, ofSheet sheet: SheetID) throws -> TableDefinition {
    guard let table = self.workbook[sheet: sheet]?.tables.first(where: { $0.id == id }) else {
      throw ModelError.unknownTable
    }
    return table
  }

  /// Chooses the type of a column. The other columns keep their types.
  func setType(_ type: ColumnType,
               ofColumn name: String,
               table id: TableID,
               sheet sheetID: SheetID) throws {
    var table = try self.table(id, ofSheet: sheetID)
    table.columns = try self.columns(of: table, sheet: sheetID)
    guard let index = table.columns.firstIndex(where: { $0.name == name }) else {
      throw ModelError.unknownTable
    }
    table.columns[index].type = type
    let sheet = self.workbook.sheets[try self.index(of: sheetID)]
    try self.setTable(sheet.simplified(table), ofSheet: sheetID)
  }

  /// Changes which columns of its source a table has, and their order. In `change`, every column
  /// has a source name.
  func changeColumns(ofTable id: TableID,
                     sheet sheetID: SheetID,
                     _ change: (inout [TableColumn]) -> Void) throws {
    var table = try self.table(id, ofSheet: sheetID)
    guard !table.source.isRegion else {
      throw ModelError.unknownTable
    }
    let old = try self.columns(of: table, sheet: sheetID)
    var columns = TableColumn.withSourceNames(old, hasNames: table.source.hasNames)
    change(&columns)
    // Without columns, the table would have all of them
    guard !columns.isEmpty else {
      return
    }
    table.removeColumns(Set(old.map(\.name)).subtracting(columns.map(\.name)))
    table.columns = TableColumn.withoutSourceNames(columns, hasNames: table.source.hasNames)
    try self.setTable(table, ofSheet: sheetID)
  }

  /// Sets the widths of columns in the table view; nil is the default width.
  func setColumnWidths(_ widths: [String: Double?],
                       ofTable id: TableID,
                       sheet sheetID: SheetID) throws {
    let index = try self.index(of: sheetID)
    try self.checkUndamaged(.sheet(sheetID))
    guard let position = self.workbook.sheets[index].tables.firstIndex(where: { $0.id == id }) else {
      throw ModelError.unknownTable
    }
    var table = self.workbook.sheets[index].tables[position]
    for (name, width) in widths {
      table.columnWidths[name] = width
    }
    if table != self.workbook.sheets[index].tables[position] {
      self.change("Change Column Width") { workbook in
        workbook.sheets[index].tables[position] = table
      }
    }
  }

  /// Renames a column. If its name is in a cell, this is an edit of the cell. The source of other
  /// tables stays the same. Formulas follow.
  func renameColumn(_ name: String,
                    to newName: String,
                    ofTable id: TableID,
                    sheet sheetID: SheetID) throws {
    guard name != newName else {
      return
    }
    var table = try self.table(id, ofSheet: sheetID)
    let columns = table.source.isRegion ?
      try self.preview(of: table, ofSheet: sheetID).columns :
      try self.columns(of: table, sheet: sheetID)
    guard !newName.allSatisfy(\.isWhitespace), newName != TableColumn.validName else {
      throw ModelError.invalidColumnName(newName)
    }
    guard !columns.contains(where: { $0.name == newName }) else {
      throw ModelError.duplicateColumnName(newName)
    }
    let index = try self.index(of: sheetID)
    let sheet = self.workbook.sheets[index]
    if let row = table.source.nameRow, let area = table.source.area {
      guard let pos = area.columns.lazy.map({ CellPosition(column: $0, row: row) })
        .first(where: { sheet.typedName(at: $0) == name }) else {
        throw ModelError.computedColumnName(name)
      }
      try self.setContents([pos: .value(CellValue(newName))], sheet: sheetID, "Rename Column")
      return
    }
    table.columns = table.source.isRegion ? table.positionalColumns :
      TableColumn.withSourceNames(columns, hasNames: table.source.hasNames)
    guard table.columns.contains(where: { $0.name == name }),
          let position = sheet.tables.firstIndex(where: { $0.id == id }) else {
      throw ModelError.unknownTable
    }
    try self.checkUndamaged(.sheet(sheetID))
    table.renameColumns([name: newName])
    table.columns = TableColumn.withoutSourceNames(table.columns, hasNames: table.source.hasNames)
    let change = NameChange(kind: .column(sheet: sheet.name, table: table.name), old: name,
                            new: newName)
    self.change("Rename Column") { workbook in
      workbook.sheets[index].tables[position] = table
      workbook.renameUses(change)
    }
    self.findUses(after: change)
  }

  // MARK: - Rows of tables

  /// Shows an edit of the rows of a table until it is loaded again. Does nothing if the table was
  /// loaded meanwhile.
  func showEdit(ofTable id: TableID,
                _ old: TableOrigins,
                _ change: (inout TableContent) -> Void) {
    if self.tableStates[id]?.content?.origins == old {
      self.tableStates[id]?.content.map { content in
        var content = content
        change(&content)
        self.tableStates[id]?.content = content
      }
    }
  }

  /// Deletes rows of a table in cells (see `TableRowRemoval`). Formulas that refer to the cells
  /// below them follow. This waits until the engine is free, since it finds the references.
  /// `origins` is where the rows of the table were when the user has chosen them.
  func deleteRows(_ rows: Set<Int>,
                  ofTable id: TableID,
                  _ origins: TableOrigins,
                  sheet sheetID: SheetID) async throws {
    guard !rows.isEmpty else {
      return
    }
    try await self.whenFree {
      let index = try self.index(of: sheetID)
      let table = try self.region(id, ofSheet: sheetID)
      for sheet in self.workbook.sheets {
        try self.checkUndamaged(.sheet(sheet.id))
      }
      guard let area = table.source.area, origins == table.source.origins else {
        throw ModelError.tableNotLoaded(table.name)
      }
      guard let engine = self.engine else {
        throw ModelError.notLoaded
      }
      let removal = TableRowRemoval(rows, of: area)
      let changed = StyleArea(removal.changedArea)
      guard !self.hidesRows(in: changed, ofSheet: sheetID) else {
        throw TableRowRemoval.RemovalError.hiddenRows
      }
      var workbook = self.workbook
      WorkbookModel.setSources(try engine.sources(after: removal, ofSheet: sheetID), in: &workbook)
      workbook.setPredicates(engine.predicates(in: self.workbook, after: removal, ofSheet: sheetID))
      try workbook.sheets[index].apply(removal, toTable: id)
      self.commitPaste(workbook, rows.count == 1 ? "Delete Row" : "Delete Rows",
                       edited: [(sheetID, changed)])
      self.showEdit(ofTable: id, origins) { content in
        let first = table.source.firstDataRow ?? 0
        content.remove(Set(rows.map { $0 - first }))
        content.setArea(removal.remainingArea)
      }
    }
  }

  // MARK: - Editing files of tables

  /// Returns the text of the file of a table. `version` is the digest of the data from which the
  /// table was loaded. If the file has changed since, the table is loaded again and this fails, as
  /// the records could be in other places.
  func fileText(of source: TableSource, version: String) throws -> TableFileText {
    let data = try self.currentData(ofAsset: source.asset ?? "", version: version)
    let encoding = source.asset.flatMap { self.workbook.assets[$0]?.encoding }
    return try self.fileText(data, source, version: version, encoding)
  }

  private func fileText(_ data: Data,
                        _ source: TableSource,
                        version: String,
                        _ encoding: TextEncoding?) throws -> TableFileText {
    if let last = self.lastFileText, last.source == source, last.version == version,
       last.encoding == encoding {
      return last.text
    }
    let (converted, file) = try data.convertedToUTF8(from: encoding)
    if let file, !file.isLossless(data) {
      throw ModelError.notRewritable(source.asset ?? "", file.encoding)
    }
    let text = try TableFileText(converted, source)
    self.lastFileText = (source, version, encoding, file?.encoding ?? .utf8, text)
    return text
  }

  private func currentData(ofAsset name: String, version: String) throws -> Data {
    guard self.workbook.assets[name] != nil else {
      throw ModelError.unknownAsset(name)
    }
    let data = try self.assets.data(ofAsset: name)
    guard WorkbookAssets.digest(of: data) == version else {
      let key = AssetCatalog.key(name)
      Task {
        try? await self.whenFree {
          self.engine?.invalidateTables {
            $0.definition.source.asset.map { AssetCatalog.key($0) } == key
          }
          self.refresh()
          self.needsRecalculation = true
        }
      }
      throw ModelError.changedFile(name)
    }
    return data
  }

  /// Changes some bytes of a file from which tables are read, as one undo step, and with `change`
  /// other parts of the document. All tables that use the file are loaded again. Returns the digest
  /// of the new data.
  @discardableResult
  func editFile(_ name: String,
                version: String,
                _ patch: DataPatch,
                _ actionName: String,
                _ change: (inout Workbook) throws -> Void = { _ in }) throws -> String {
    guard !patch.isEmpty else {
      return version
    }
    // Otherwise, the changes of the program would have to be discarded
    guard !self.isWriting else {
      throw ModelError.programIsWriting
    }
    try self.keepLiveAssets(at: name)
    guard let entry = self.workbook.assets[name] else {
      throw ModelError.unknownAsset(name)
    }
    guard !entry.isLocked else {
      throw ModelError.lockedAsset(entry.name)
    }
    try self.checkUnmodified(asset: name)
    let edit = try FileEdit(try self.currentData(ofAsset: name, version: version), entry.name,
                            entry.encoding) { _ in patch }
    var workbook = self.workbook
    try change(&workbook)
    self.endLiveAssets([name])
    try self.assets.keep(entry.name)
    let new = edit.add(to: self.assets, name: entry.name, replacing: version)
    workbook.assets.set(new)
    self.change(actionName, to: self.revision(of: workbook), refreshesTables: true)
    return new.digest ?? ""
  }

  // MARK: - Unsaved changes of tables

  /// The rows that the table view shows. They contain changes that are not saved in the source yet,
  /// which `tableState` does not.
  func shownContent(ofTable id: TableID) -> TableContent? {
    return self.isModified(id) ? self.modifiedTables[id]?.content : self.tableState(id).content
  }

  /// What the interface shows of a table. In contrast to `tableState`, the rows and the results of the
  /// invariants are those with the unsaved changes.
  func shownState(ofTable id: TableID) -> TableState {
    let state = self.tableState(id)
    return self.modifiedTables[id]?.shownState(state) ?? state
  }

  /// Does a table have changes that are not saved in its source yet?
  func isModified(_ id: TableID) -> Bool {
    return self.workbook.tableChanges[id] != nil
  }

  /// Returns the modified tables whose files are at `path`, which can be a folder. Of each file, this
  /// is one table at most.
  func modifiedTables(ofAssetsAt path: String) -> [TableID] {
    guard !self.workbook.tableChanges.isEmpty else {
      return []
    }
    return self.workbook.sheets.flatMap(\.tables).filter { table in
      self.isModified(table.id) && table.source.asset.map {
        AssetCatalog.isPath($0, in: path)
      } ?? false
    }.map(\.id)
  }

  func modifiedTables(ofSheet id: SheetID) -> [TableID] {
    return self.workbook[sheet: id]?.tables.map(\.id).filter { self.isModified($0) } ?? []
  }

  /// Returns the modified tables that are affected if a table is deleted, and with `includingAsset`
  /// also its file.
  func modifiedTables(ofTable id: TableID, includingAsset: Bool) -> [TableID] {
    let asset = self.workbook.sheets.lazy.flatMap(\.tables).first { $0.id == id }?.source.asset
    if includingAsset, let asset {
      return self.modifiedTables(ofAssetsAt: asset)
    }
    return self.isModified(id) ? [id] : []
  }

  /// Returns the name with the name of the sheet, e.g. `Sheet1.Sales`.
  func fullName(ofTable id: TableID) -> String {
    for sheet in self.workbook.sheets {
      if let table = sheet.tables.first(where: { $0.id == id }) {
        return table.reference(inSheet: sheet.name)
      }
    }
    return id.name
  }

  /// Throws if a table with unsaved changes uses a file.
  func checkUnmodified(asset: String) throws {
    if let id = self.modifiedTables(ofAssetsAt: asset).first {
      throw ModelError.modifiedTable(self.fullName(ofTable: id))
    }
  }

  /// The digest of the current data of an asset; nil if there is no such asset, or if nobody needed
  /// the digest yet
  private func currentVersion(ofAsset name: String) -> String? {
    return self.workbook.assets[name].flatMap {
      $0.digest ?? self.assets.keptDigest(ofAsset: name)
    }
  }

  /// Has the file of a modified table been changed or deleted since the user has started to edit the
  /// table?
  func hasNewerFile(_ table: TableDefinition) -> Bool {
    guard let changes = self.workbook.tableChanges[table.id], let asset = table.source.asset else {
      return false
    }
    return self.workbook.assets[asset] == nil ||
      self.currentVersion(ofAsset: asset).map { $0 != changes.base } ?? false
  }

  /// The workbook as it is saved: if the user has changed an older version of a file than the one
  /// that the workbook has, it contains this version, too.
  var savedWorkbook: Workbook {
    var workbook = self.workbook
    for table in workbook.sheets.flatMap(\.tables) {
      if let changes = workbook.tableChanges[table.id] {
        workbook.tableChanges[table.id]?.data = self.hasNewerFile(table) ? self.data(of: changes) :
          nil
      }
    }
    return workbook
  }

  /// The data that the user has changed
  private func data(of changes: TableChanges) -> Data? {
    return changes.data ?? self.assets.data(ofVersion: changes.base)
  }

  /// Returns the text of the file in which the user edits a table. `version` is the digest of the
  /// data from which the rows were loaded. Throws if the table cannot be edited now.
  func textForEditing(_ table: TableDefinition, version: String) throws -> TableFileText {
    // Otherwise, the changes of the program would have to be discarded
    guard !self.isWriting else {
      throw ModelError.programIsWriting
    }
    guard let asset = table.source.asset else {
      throw ModelError.unknownTable
    }
    if let changes = self.workbook.tableChanges[table.id] {
      return try self.text(of: changes, table)
    }
    try self.keepLiveAssets(at: asset)
    guard let entry = self.workbook.assets[asset] else {
      throw ModelError.unknownAsset(asset)
    }
    guard !entry.isLocked else {
      throw ModelError.lockedAsset(entry.name)
    }
    try self.checkUnmodified(asset: asset)
    let text = try self.fileText(of: table.source, version: version)
    // The changes refer to this data until they are saved
    try self.assets.keep(entry.name)
    return text
  }

  /// Returns the text that the user has changed, without the changes.
  func text(of changes: TableChanges, _ table: TableDefinition) throws -> TableFileText {
    guard let data = self.data(of: changes) else {
      // Nothing has changed since the workbook was opened
      return try self.fileText(of: table.source, version: changes.base)
    }
    return try self.fileText(data, table.source, version: changes.base, changes.encoding)
  }

  /// Throws if the encoding of the file of a table does not have all characters of a text. The text
  /// of the file must have been read before with `textForEditing`.
  func checkEncoding(of text: String, _ table: TableDefinition) throws {
    if let last = self.lastFileText, last.source == table.source,
       !last.usedEncoding.canEncode(text) {
      throw ModelError.notEncodable(table.source.asset ?? "", last.usedEncoding)
    }
  }

  /// Replaces the unsaved changes of a table as one undo step. Without changes, the table is not
  /// modified any more.
  func setChanges(_ changes: TableChanges, ofTable id: TableID, _ actionName: String) {
    guard changes != self.workbook.tableChanges[id] ?? TableChanges(base: changes.base) else {
      return
    }
    var changes = changes
    if let asset = self.workbook.sheets.lazy.flatMap(\.tables).first(where: {
      $0.id == id
    })?.source.asset, self.currentVersion(ofAsset: asset) == changes.base {
      changes.encoding = self.workbook.assets[asset]?.encoding
    }
    self.change(actionName) { workbook in
      workbook.tableChanges[id] = changes.isEmpty ? nil : changes
      workbook.damagedParts.remove(.tableChanges(id))
    }
  }

  /// Writes the changes of a table into its file, as one undo step. If the file has changed since the
  /// user has started to edit the table, this fails unless `replacesNewer` is true. Then, the file
  /// gets the version that the user has edited, and its newer content is lost.
  func saveTable(_ id: TableID, replacesNewer: Bool = false) throws {
    guard let changes = self.workbook.tableChanges[id] else {
      return
    }
    guard let table = self.workbook.sheets.lazy.flatMap(\.tables).first(where: { $0.id == id }),
          let asset = table.source.asset else {
      throw ModelError.unknownTable
    }
    guard !self.isWriting else {
      throw ModelError.programIsWriting
    }
    try self.keepLiveAssets(at: asset)
    let entry = self.workbook.assets[asset]
    guard !(entry?.isLocked ?? false) else {
      throw ModelError.lockedAsset(asset)
    }
    if let entry {
      try self.assets.keep(entry.name)
    } else {
      try self.checkPath(asset, in: self.workbook.assets)
    }
    guard replacesNewer || self.currentVersion(ofAsset: asset) == changes.base else {
      throw ModelError.newerFile(asset)
    }
    guard let data = self.data(of: changes) else {
      throw ModelError.lostVersion(asset)
    }
    let name = entry?.name ?? asset
    let text = try self.text(of: changes, table)
    // New rows come first, so that the positions of the deleted ones are still valid
    let edit = try FileEdit(data, name, changes.encoding) { _ in
      try text.patch(changes, table.source)
    }
    var new = edit.add(to: self.assets, name: name, replacing: changes.base)
    if !changes.deleted.isEmpty {
      let removal = try FileEdit(edit.data, name, edit.encoding) { data in
        try TableFileText(data, table.source).patch(removing: changes.deleted, table.source)
      }
      new = removal.add(to: self.assets, name: name, replacing: new.digest ?? "")
      new.encoding = removal.storedEncoding(changes.encoding)
    }
    self.endLiveAssets([name])
    if let modified = self.modifiedTables[id] {
      // The table looks the same until it is loaded again
      var content = modified.contentAsLoaded
      content.setVersion(new.digest ?? "")
      var state = modified.shownState(self.tableState(id))
      state.content = content
      self.tableStates[id] = state
    }
    var workbook = self.workbook
    workbook.assets.set(new)
    workbook.tableChanges[id] = nil
    self.change("Save Table", to: self.revision(of: workbook), refreshesTables: true)
  }

  /// Discards the unsaved changes of a table. The user can undo this.
  func discardChanges(ofTable id: TableID) {
    if self.isModified(id) {
      self.change("Discard Changes") { workbook in
        workbook.tableChanges[id] = nil
        workbook.damagedParts.remove(.tableChanges(id))
      }
    }
  }

  /// Adapts `modifiedTables` to the document and to the loaded tables.
  private func updateModifiedTables() {
    for id in self.modifiedTables.keys where !self.isModified(id) {
      self.formerTables[id] = self.modifiedTables.removeValue(forKey: id)
    }
    for id in self.changeErrors.keys where !self.isModified(id) {
      self.changeErrors[id] = nil
    }
    guard !self.workbook.tableChanges.isEmpty else {
      return
    }
    for table in self.workbook.sheets.flatMap(\.tables) {
      guard let changes = self.workbook.tableChanges[table.id] else {
        continue
      }
      if let asset = table.source.asset, self.workbook.assets[asset] != nil,
         self.currentVersion(ofAsset: asset) == nil {
        // To find out whether the file is the one that the user has changed
        try? self.assets.keep(asset)
      }
      self.updateModifiedTable(table, changes)
      if self.isTrusted && self.modifiedTables[table.id]?.needsCheck ?? false {
        self.draftChecks.insert(table.id)
      }
    }
  }

  private func updateModifiedTable(_ table: TableDefinition, _ changes: TableChanges) {
    let id = table.id
    let state = self.tableStates[id]
    let previous = self.modifiedTables[id] ?? self.formerTables[id]
    let version = state?.draftVersion
    let content: TableContent
    /// The state to which the rows belong
    var current: TableState? = nil
    var failures: Set<Int>? = nil
    if let state, let loaded = state.content, state.error == nil,
       loaded.origins == .records(version: changes.base) {
      content = loaded
      current = state
    } else if let previous, previous.base.origins == .records(version: changes.base),
              previous.table.source == table.source, previous.table.columns == table.columns {
      content = previous.loaded
      if previous.table.activeInvariant == table.activeInvariant && previous.version == version {
        failures = previous.baseFailures
      }
    } else {
      self.modifiedTables[id] = nil
      if self.hasNewerFile(table) {
        self.loadVersion(table, changes)
      }
      // Otherwise, the table is being loaded
      return
    }
    if var modified = self.modifiedTables[id], modified.loaded == content,
       modified.table.hasSameContent(as: table), current != nil || modified.version == version {
      if modified.changes != changes || modified.version != version {
        if modified.version != version {
          modified.discardChecks(version: version)
        }
        if modified.changes != changes {
          modified.update(to: changes)
        }
        self.modifiedTables[id] = modified
      }
    } else {
      self.modifiedTables[id] = ModifiedTable(content, table, changes, state: current,
                                              failures: failures, version: version,
                                              previous: previous)
    }
    self.formerTables[id] = nil
    if self.changeErrors[id] != nil {
      self.changeErrors[id] = nil
    }
  }

  /// Loads the version of a file that the user has changed if the workbook has a newer one.
  private func loadVersion(_ table: TableDefinition, _ changes: TableChanges) {
    guard self.changeErrors[table.id] == nil, !self.loadingVersions.contains(changes.base) else {
      return
    }
    guard let data = self.data(of: changes) else {
      self.changeErrors[table.id] = ModelError.lostVersion(table.source.asset ?? "")
        .localizedDescription
      return
    }
    self.loadingVersions.insert(changes.base)
    Task { [weak self] in
      let result = await Task.detached { () -> Result<TableContent, Error> in
        Result {
          var content = try table.source.content(
            from: try data.convertedToUTF8(from: changes.encoding).data, columns: table.columns)
          content.setVersion(changes.base)
          return content
        }
      }.value
      guard let self else {
        return
      }
      self.loadingVersions.remove(changes.base)
      guard self.isModified(table.id) else {
        return
      }
      switch result {
        case .success(let content):
          self.formerTables[table.id] = ModifiedTable(content, table, changes, state: nil,
                                                      version: nil)
        case .failure(let error):
          self.changeErrors[table.id] = error.localizedDescription
      }
      self.updateModifiedTables()
      self.runWaitingActions()
    }
  }

  // MARK: - Files of tables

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
    let asset = fileName.unusedName { self.workbook.assets.contains($0) }
    guard AssetCatalog.isValid(asset) else {
      throw WorkbookBundle.BundleError.invalidAssetName(asset)
    }
    let table = try self.newTable(fromAsset: asset, fileName: fileName, sheet: id,
                                  encoding: nil) { data }
    let index = try self.checkTable(table, sheet: id)
    let entry = self.assets.add(data, name: asset, isLocked: true)
    self.change("Import Table") { workbook in
      workbook.assets.set(entry)
      workbook.sheets[index].tables.append(table)
    }
    return table.id
  }

  /// Adds a table with the content of an asset to a sheet, like `importTable`. The asset does not
  /// change, and several tables can use it. Returns the identifier of the table.
  @discardableResult
  func addTable(fromAsset name: String, toSheet id: SheetID) throws -> TableID {
    guard let asset = self.workbook.assets[name]?.name else {
      throw ModelError.unknownAsset(name)
    }
    let fileName = (asset as NSString).lastPathComponent
    let table = try self.newTable(fromAsset: asset, fileName: fileName, sheet: id,
                                  encoding: self.workbook.assets[asset]?.encoding) {
      try self.assets.data(ofAsset: asset)
    }
    try self.addTable(table, toSheet: id)
    return table.id
  }

  /// Returns the definition of a new table that is read from an asset. `data` returns its content.
  private func newTable(fromAsset asset: String,
                        fileName: String,
                        sheet id: SheetID,
                        encoding: TextEncoding?,
                        data: () throws -> Data) throws -> TableDefinition {
    guard var source = TableReader.source(forAsset: asset) else {
      throw ModelError.unknownFileType(fileName)
    }
    switch source {
      case .csv(_, let delimiter, let hasHeader):
        // Without data, the table has the error
        if let data = try? data().convertedToUTF8(from: encoding).data {
          source = .csv(asset: asset,
                        delimiter: TableReader.delimiter(of: data, standard: delimiter),
                        hasHeader: hasHeader)
        }
      case .sqliteTable:
        let names = try DatabaseReader(try data()).tableNames()
        source = .sqliteTable(asset: asset, table: names.first ?? "")
      default:
        break
    }
    let baseName = (fileName as NSString).deletingPathExtension
    return TableDefinition(name: self.newTableName(baseName, sheet: id), source: source)
  }

  /// Returns a name for a new table that is similar to `name` and that formulas can use.
  func newTableName(_ name: String, sheet id: SheetID) -> String {
    var words = name.split { !$0.isLetter && !$0.isNumber }.joined(separator: "_")
    if !(words.first?.isLetter ?? false) || CellPosition(words) != nil {
      words = "Table" + words
    }
    let tables = self.workbook[sheet: id]?.tables ?? []
    return words.unusedName { name in
      tables.contains { $0.name == name }
    }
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

  /// Checks the table invariant of a table if it is only checked on request. Returns when the check
  /// waits for the engine or has started. Its result is not part of the document.
  func checkTable(_ id: TableID) async throws {
    guard self.isTrusted else {
      throw ModelError.notTrusted
    }
    guard !self.isChecking(id) else {
      return
    }
    try await self.whenFree {
      if !self.isChecking(id) {
        self.checks.append(TableCheck(table: id))
      }
    }
  }

  /// Stops the check of a table, or removes it if it has not started.
  func stopCheck(ofTable id: TableID) {
    if self.isRunningCheck && self.checks.first?.table == id {
      self.stop()
    } else {
      self.checks.removeAll { $0.table == id }
    }
  }

  /// Does the check of a table run, or wait for the engine?
  func isChecking(_ id: TableID) -> Bool {
    return self.checks.contains { $0.table == id }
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
    // Older documents can have tables that overlap
    let old = self.workbook.sheets[index].tables.first { $0.id == table.id }
    if let area = table.source.area, area != old?.source.area,
       let other = self.workbook.sheets[index].table(overlapping: area, except: table.id) {
      throw ModelError.overlappingTables(other.name)
    }
    if !table.source.isRegion {
      // Older documents can have such columns. The user can change them one by one.
      let hasNames = old?.source.hasNames ?? table.source.hasNames
      let known = TableColumn.repeatedSources(old?.columns ?? [], hasNames: hasNames)
      let repeated = TableColumn.repeatedSources(table.columns, hasNames: table.source.hasNames)
      if let name = repeated.filter({ $0.value > known[$0.key] ?? 1 }).keys.sorted().first {
        throw ModelError.repeatedSourceColumn(name)
      }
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

  /// Runs a command, which can change the document. All of its changes are undone together. A
  /// command of the workbook uses `id` as the current sheet, and a command of a sheet its own
  /// sheet. Returns when the command has been started. If it fails, nothing changes, and
  /// `commandError` tells why.
  func runCommand(_ command: WorkbookCommand, sheet id: SheetID) async throws {
    guard self.isTrusted else {
      throw ModelError.notTrusted
    }
    try await self.whenFree {
      guard let engine = self.engine else {
        throw ModelError.notLoaded
      }
      guard let procedure = engine.hooks.procedure(of: command) else {
        throw ModelError.unknownCommand(command.name)
      }
      guard let sheet = engine.sheet(command.sheet ?? id) else {
        throw ModelError.unknownSheet
      }
      self.commandError = nil
      self.startWriting([.procedure(procedure)], scope: .init(command.sheet), sheet: sheet, engine,
                        command.name) { model, error in
        model.commandError = error.map { CommandError(command: command.name, message: $0) }
      }
    }
  }

  /// Can the user press the button in a cell? Nil if the cell has no button.
  func buttonStatus(at pos: CellPosition, sheet id: SheetID) -> ButtonStatus? {
    guard let state = self.state(of: pos, sheet: id), let button = state.button,
          state.error == nil else {
      return nil
    }
    if let name = button.command, self.commands.named(name, inSheet: id) == nil {
      return .unavailable
    }
    switch self.status(of: pos, sheet: id) {
      case .current:
        return self.isWriting || self.isPressingButton ? .busy : .ready
      case .calculating:
        return .busy
      case .stopped, .notCalculated, .needsTrust:
        return .unavailable
    }
  }

  /// Runs what the button in a cell stands for, like a command. Does nothing if another button is
  /// already waiting to run, or if the cell has no button any more. Returns when the program has
  /// been started. If it fails, nothing changes, and `commandError` tells why.
  func pressButton(at pos: CellPosition, sheet id: SheetID) async throws {
    guard self.isTrusted else {
      throw ModelError.notTrusted
    }
    guard !self.isPressingButton else {
      return
    }
    self.isPressingButton = true
    defer {
      self.isPressingButton = false
    }
    var isStarted = false
    try await self.whenFree {
      isStarted = try self.startButton(at: pos, sheet: id)
    }
    if !isStarted {
      // The button has to be computed again, e.g. since the user has just edited a cell
      await self.waitUntilIdle()
      try await self.whenFree {
        _ = try self.startButton(at: pos, sheet: id)
      }
    }
  }

  /// Returns false if the cell has no button, or if its formula has to be computed first.
  private func startButton(at pos: CellPosition, sheet id: SheetID) throws -> Bool {
    guard let engine = self.engine else {
      throw ModelError.notLoaded
    }
    guard let sheet = engine.sheet(id) else {
      throw ModelError.unknownSheet
    }
    guard let button = sheet.button(at: pos) else {
      return false
    }
    let name: String
    let procedure: Procedure
    var owner: SheetID? = id
    switch button.action {
      case .procedure(let action):
        name = button.title
        procedure = action
      case .command(let title):
        guard let command = engine.hooks.commands.named(title, inSheet: id),
              let action = engine.hooks.procedure(of: command) else {
          throw ModelError.unknownCommand(title)
        }
        name = title
        procedure = action
        owner = command.sheet
    }
    self.commandError = nil
    // A command belongs to the sheet with the button or to the workbook
    self.startWriting([.button(procedure, sheet: sheet, cell: pos)], scope: .init(owner),
                      sheet: sheet, engine, name) { model, error in
      model.commandError = error.map { CommandError(command: name, message: $0) }
    }
    return true
  }

  /// Evaluates an expression that the user has typed into the console, with `id` as the current
  /// sheet and in its environment. It can define names and change the document like a command. The
  /// console shows the value or the error. Returns when the evaluation has been started.
  func evaluate(_ expression: ConsoleExpression, sheet id: SheetID) async {
    guard !expression.isEmpty else {
      return
    }
    self.log.append(.input, expression.input)
    do {
      guard self.isTrusted else {
        throw ModelError.notTrusted
      }
      try await self.whenFree {
        guard let engine = self.engine else {
          throw ModelError.notLoaded
        }
        guard let sheet = engine.sheet(id) else {
          throw ModelError.unknownSheet
        }
        let run = ExpressionRun(expression)
        self.startWriting([engine.call(run, sheet: sheet)], scope: .sheet(id), sheet: sheet, engine,
                          "Run Expression") { model, error in
          if let error {
            model.log.append(.error, error)
          } else if !run.hasSucceeded {
            model.log.append(.note, "The expression was stopped.")
          } else if let value = run.value {
            model.log.append(.value, value)
          }
        }
      }
    } catch {
      self.log.append(.error, error.localizedDescription)
    }
  }

  /// Removes everything from the console except for the errors of the workbook.
  func clearLog() {
    self.log.clear()
  }

  /// Stops the programs or the recalculation. After programs, the formulas are still computed.
  func stop() {
    guard let job = self.job else {
      return
    }
    self.isStopping = true
    self.checks = []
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

  // MARK: - Assets

  /// Adds files and folders to a folder of the assets, which is the top level if its path is empty.
  /// If another asset has the same name, the new one gets a number. Returns the paths.
  @discardableResult
  func addAssets(_ files: [ImportedFile], toFolder folder: String = "") throws -> [String] {
    var catalog = self.workbook.assets
    var names: [String] = []
    for file in files {
      let path = AssetCatalog.path(file.path, in: folder)
      try self.checkPath(path, in: catalog)
      guard let data = file.data else {
        guard catalog[path] == nil else {
          throw ModelError.assetIsNoFolder(path)
        }
        catalog.addFolder(path)
        names.append(path)
        continue
      }
      if let entry = catalog[path],
         self.asset(entry, has: data, WorkbookAssets.digest(of: data)) {
        names.append(entry.name)
        continue
      }
      let name = path.unusedName { catalog.contains($0) }
      catalog.set(self.assets.add(data, name: name, isLocked: true))
      names.append(name)
    }
    if catalog != self.workbook.assets {
      self.change(files.count == 1 ? "Add File" : "Add Files") { $0.assets = catalog }
    }
    return names
  }

  /// Adds an empty folder.
  func addAssetFolder(_ path: String) throws {
    let path = path.precomposedStringWithCanonicalMapping
    try self.checkPath(path, in: self.workbook.assets)
    guard !self.workbook.assets.contains(path) else {
      throw ModelError.duplicateAsset(path)
    }
    self.change("Add Folder") { $0.assets.addFolder(path) }
  }

  /// Gives an asset, or a folder with everything in it, another path. This renames or moves it.
  /// Formulas and tables get the new names, but the text of programs stays as it is. Returns where
  /// the old names are still mentioned.
  @discardableResult
  func moveAsset(at path: String, to newPath: String) throws -> [NameUse] {
    let newPath = newPath.precomposedStringWithCanonicalMapping
    try self.keepLiveAssets(at: path)
    var workbook = self.workbook
    guard workbook.assets.contains(path) else {
      throw ModelError.unknownAsset(path)
    }
    guard newPath != path else {
      return []
    }
    let isFolder = workbook.assets.hasFolder(path)
    guard !isFolder || AssetCatalog.key(newPath) == AssetCatalog.key(path) ||
            !AssetCatalog.isPath(newPath, in: path) else {
      throw ModelError.folderInItself
    }
    let entries = workbook.assets.entries(at: path)
    let folders = workbook.assets.folders(at: path)
    workbook.assets.removeAll(at: path)
    try self.checkPath(newPath, in: workbook.assets)
    guard !workbook.assets.contains(newPath) else {
      throw ModelError.duplicateAsset(newPath)
    }
    self.endLiveAssets(entries.map(\.name))
    let moved = { AssetCatalog.path($0, movedFrom: path, to: newPath) }
    for folder in folders {
      workbook.assets.addFolder(moved(folder))
    }
    var names: [String: String] = [:]
    for entry in entries {
      let name = moved(entry.name)
      let data = try self.assets.data(ofAsset: entry.name)
      // Undo needs the data under the old name
      try self.assets.keep(entry.name)
      workbook.assets.set(self.assets.add(data, name: name, isLocked: entry.isLocked,
                                          encoding: entry.encoding))
      names[AssetCatalog.key(entry.name)] = name
    }
    workbook.renameUses(ofAssets: names)
    let isRenamed = AssetCatalog.folder(of: path) == AssetCatalog.folder(of: newPath)
    self.change((isRenamed ? "Rename " : "Move ") + (isFolder ? "Folder" : "File")) {
      $0 = workbook
    }
    // If only the case has changed, the old names are still valid
    return self.uses(ofAssets: entries.map(\.name).filter { workbook.assets[$0] == nil })
  }

  /// Copies an asset, or a folder with everything in it, in the same folder. The copy gets a
  /// number. Returns its path.
  @discardableResult
  func duplicateAsset(at path: String) throws -> String {
    try self.keepLiveAssets(at: path)
    var catalog = self.workbook.assets
    guard catalog.contains(path) else {
      throw ModelError.unknownAsset(path)
    }
    let isFolder = catalog.hasFolder(path)
    let newPath = path.unusedName(hasExtension: !isFolder) { catalog.contains($0) }
    for folder in catalog.folders(at: path) {
      catalog.addFolder(AssetCatalog.path(folder, movedFrom: path, to: newPath))
    }
    for entry in catalog.entries(at: path) {
      let name = AssetCatalog.path(entry.name, movedFrom: path, to: newPath)
      catalog.set(self.assets.add(try self.assets.data(ofAsset: entry.name), name: name,
                                  isLocked: entry.isLocked, encoding: entry.encoding))
    }
    self.change(isFolder ? "Duplicate Folder" : "Duplicate File") { $0.assets = catalog }
    return newPath
  }

  /// Enters the formula into a cell that loads an image from the assets.
  func insertImage(ofAsset name: String, at pos: CellPosition, sheet id: SheetID) throws {
    guard let entry = self.workbook.assets[name],
          ImageFile(try self.assets.data(ofAsset: entry.name), name: nil) != nil else {
      throw ModelError.noImages
    }
    try self.setContent(AssetReference.formula(forImage: entry.name), at: pos, sheet: id)
  }

  /// Enters the formula of a button into a cell.
  func insertButton(title: String,
                    command: String,
                    at pos: CellPosition,
                    sheet id: SheetID) throws {
    try self.setContent(.button(title: title, command: command), at: pos, sheet: id)
  }

  /// Replaces the data of an asset. What uses the asset is computed again. If it is text, its
  /// encoding is detected.
  func replaceAsset(_ name: String, with data: Data) throws {
    try self.checkUnmodified(asset: name)
    try self.keepLiveAssets(at: name)
    guard let entry = self.workbook.assets[name] else {
      throw ModelError.unknownAsset(name)
    }
    guard !self.asset(entry, has: data, WorkbookAssets.digest(of: data)) else {
      return
    }
    self.endLiveAssets([name])
    try self.assets.keep(entry.name)
    let new = self.assets.add(data, name: entry.name, isLocked: entry.isLocked)
    self.change("Replace File") { $0.assets.set(new) }
  }

  // MARK: - Text of assets

  /// More text is not edited.
  nonisolated static let maxTextSize = 1_000_000

  /// Returns the text of an asset that the user can edit. It is nil for large files, and for those
  /// that are not text in their encoding.
  func textFile(ofAsset name: String) -> TextFile? {
    guard let entry = self.workbook.assets[name], entry.size ?? 0 <= WorkbookModel.maxTextSize,
          entry.canBeText,
          let data = try? self.assets.data(ofAsset: entry.name),
          data.count <= WorkbookModel.maxTextSize else {
      return nil
    }
    return TextFile(data, entry.encoding)
  }

  func text(ofAsset name: String) -> String? {
    return self.textFile(ofAsset: name)?.text
  }

  /// Replaces the text of an asset, which keeps its encoding. Throws if the encoding does not have
  /// all characters of the text.
  func setText(_ text: String, ofAsset name: String) throws {
    try self.writeText(ofAsset: name, "Edit File") { entry, old, file in
      guard file.isLossless(old) else {
        throw ModelError.notRewritable(entry.name, file.encoding)
      }
      guard let data = file.data(for: text) else {
        throw ModelError.notEncodable(entry.name, file.encoding)
      }
      return (data, file.storedEncoding(entry.encoding, for: data))
    }
  }

  /// Writes an asset in UTF-8. `text` is its new text, or nil if it stays the same.
  func convertToUTF8(asset name: String, text: String? = nil) throws {
    try self.writeText(ofAsset: name, "Convert to UTF-8") { _, _, file in
      (Data((text ?? file.text).utf8), nil)
    }
  }

  /// `convert` returns the new data of an asset, and the encoding that is stored with it.
  private func writeText(
    ofAsset name: String,
    _ actionName: String,
    _ convert: (AssetCatalog.Entry, Data, TextFile) throws -> (Data, TextEncoding?)
  ) throws {
    try self.checkUnmodified(asset: name)
    try self.keepLiveAssets(at: name)
    guard let entry = self.workbook.assets[name] else {
      throw ModelError.unknownAsset(name)
    }
    guard !entry.isLocked else {
      throw ModelError.lockedAsset(entry.name)
    }
    let old = try self.assets.data(ofAsset: entry.name)
    guard let file = TextFile(old, entry.encoding) else {
      throw ModelError.notText(entry.name)
    }
    let (data, encoding) = try convert(entry, old, file)
    guard data != old || encoding != entry.encoding else {
      return
    }
    self.endLiveAssets([name])
    try self.assets.keep(entry.name)
    let new = self.assets.add(data, name: entry.name, encoding: encoding)
    self.change(actionName) { $0.assets.set(new) }
  }

  /// Sets how an asset is read as text; nil if this is detected. The data stays the same, so this is
  /// also possible for a locked file.
  func setEncoding(_ encoding: TextEncoding?, ofAsset name: String) throws {
    try self.checkUnmodified(asset: name)
    try self.keepLiveAssets(at: name)
    guard let entry = self.workbook.assets[name] else {
      throw ModelError.unknownAsset(name)
    }
    if entry.encoding != encoding {
      self.change("Change Encoding") { $0.assets.setEncoding(encoding, name) }
    }
  }

  /// Locks or unlocks an asset. Programs cannot change or delete a locked asset.
  func setAsset(_ name: String, isLocked: Bool) throws {
    if isLocked {
      try self.checkUnmodified(asset: name)
    }
    try self.keepLiveAssets(at: name)
    guard let entry = self.workbook.assets[name] else {
      throw ModelError.unknownAsset(name)
    }
    if entry.isLocked != isLocked {
      self.endLiveAssets([name])
      self.change(isLocked ? "Lock File" : "Unlock File") {
        $0.assets.setLocked(isLocked, name)
      }
    }
  }

  /// Removes an asset, or a folder with everything in it. What uses the assets fails.
  func removeAsset(at path: String) throws {
    guard self.workbook.assets.contains(path) else {
      throw ModelError.unknownAsset(path)
    }
    try self.checkUnmodified(asset: path)
    try self.keepLiveAssets(at: path)
    self.endLiveAssets(self.workbook.assets.entries(at: path).map(\.name))
    for entry in self.workbook.assets.entries(at: path) {
      try self.assets.keep(entry.name)
    }
    self.change(self.workbook.assets.hasFolder(path) ? "Delete Folder" : "Delete File") {
      $0.assets.removeAll(at: path)
    }
  }

  /// Returns where the workbook uses assets (see `Workbook.uses`).
  func uses(ofAssets names: [String]) -> [NameUse] {
    return self.workbook.uses(ofAssets: names) { try? self.assets.data(ofAsset: $0) }
  }

  // MARK: - Live files of assets

  /// Puts the data of live files that have changed into the document (see `LiveAssets`). This is
  /// not a change that can be undone, and a program that is running does not have to know about it.
  /// Returns the live files that could not be read. The document keeps their earlier data.
  @discardableResult
  func takeOverLiveAssets() -> [LiveAssets.Failure] {
    var catalog = self.workbook.assets
    let (contents, failures) = self.assets.live.collect()
    for content in contents {
      guard catalog[content.name] != nil ||
              !catalog.hasFolder(content.name) && catalog.file(blocking: content.name) == nil else {
        // Meanwhile, the user has used the name for something else
        _ = self.assets.live.end([content.name])
        continue
      }
      let entry = catalog[content.name]
      self.assets.takeOver(content)
      catalog.set(AssetCatalog.Entry(name: entry?.name ?? content.name, size: content.data.count,
                                     digest: content.digest, isLocked: entry?.isLocked ?? false,
                                     encoding: entry?.encoding))
    }
    if catalog != self.workbook.assets {
      let version = self.version
      self.workbook.assets = catalog
      self.version = version
    }
    return failures
  }

  /// Does the same before the document is saved. The user gets to know if changes are missing in
  /// the document. While a program is running, this is normal, and it is saved again afterwards.
  func saveLiveAssets() {
    let failures = self.takeOverLiveAssets()
    if !self.isWriting && self.activity != .runningPrograms {
      self.show(failures) {
        "The workbook was saved with an earlier version of this file, since a program is still " +
          "using it. Run the command that ends its transaction, and save again before you close " +
          "the workbook. (\($0))"
      }
    }
  }

  private func show(_ failures: [LiveAssets.Failure], message: (String) -> String) {
    if let failure = failures.first {
      self.commandError = CommandError(command: nil, message: message(failure.message),
                                       asset: failure.name)
    }
  }

  /// Has to be called when programs have ended that can change live files. The system only saves
  /// the document if there is an action to undo. `isRegistered` tells whether there is one already.
  private func followLiveAssets(_ actionName: String, isRegistered: Bool = false) {
    guard self.assets.live.takeChange() else {
      return
    }
    if !isRegistered {
      if self.undoManager == nil {
        self.unregisteredChange = actionName
      } else {
        self.registerRestoring(self.revision, actionName)
      }
    }
    if self.assets.live.names.contains(where: { self.workbook.assets[$0] == nil }) {
      // The list of the assets shows new files at once
      self.takeOverLiveAssets()
    }
  }

  /// Has to be called before the user changes the assets at `path`, so that undo restores the
  /// current data. Throws if this data cannot be read, since it would be lost.
  private func keepLiveAssets(at path: String) throws {
    let failures = self.takeOverLiveAssets()
    self.assets.keepTakenOver()
    if let failure = failures.first(where: { AssetCatalog.isPath($0.name, in: path) }) {
      throw ModelError.assetInUse(failure.name, failure.message)
    }
  }

  /// If the user changes an asset, programs that still use its live file change nothing any more.
  private func endLiveAssets(_ names: [String]) {
    if self.assets.live.end(names) {
      self.needsRun = true
    }
  }

  /// Returns a catalog of an earlier version of the document, with the current entries of the
  /// assets that undo cannot restore: those with live files, and those whose data is not known any
  /// more.
  private func withLiveAssets(_ catalog: AssetCatalog) -> AssetCatalog {
    var result = catalog
    let current = self.workbook.assets
    for entry in current.entries where self.assets.live.contains(entry.name) {
      result.set(entry)
    }
    for entry in result.entries where !self.assets.hasData(for: entry) {
      if let entry = current[entry.name] {
        result.set(entry)
      } else {
        result.remove(entry.name)
      }
    }
    return result
  }

  // MARK: - Helpers for assets

  private func checkPath(_ path: String, in catalog: AssetCatalog) throws {
    guard AssetCatalog.isValid(path) else {
      throw WorkbookBundle.BundleError.invalidAssetName(path)
    }
    if let file = catalog.file(blocking: path) {
      throw ModelError.assetIsNoFolder(file.name)
    }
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
    // The engine has to know the last edit before its change handlers run
    self.updateEngine()
    while self.activity == .idle && self.runNextAction() {
      self.updateEngine()
    }
    if self.activity == .idle, let engine = self.engine {
      self.updateViews(of: engine)
    }
    self.isRunningActions = false
    if self.activity == .idle && self.needsRecalculation {
      self.needsRecalculation = false
      self.startRecalculation()
    }
    while self.activity == .idle, let id = self.draftChecks.popFirst() {
      self.startDraftCheck(id)
    }
    while self.activity == .idle && !self.checks.isEmpty {
      self.startCheck()
    }
    if self.activity == .idle {
      if self.findsProblems {
        self.updateProblems()
      }
      let continuations = self.idleContinuations
      self.idleContinuations = []
      continuations.forEach { $0.resume() }
    }
  }

  /// Returns false if there is nothing to do.
  private func runNextAction() -> Bool {
    if !self.unpopulated.isEmpty {
      self.populate(self.unpopulated.removeFirst())
    } else if !self.edits.isEmpty {
      self.runHandlers(for: self.edits.removeFirst())
    } else if !self.waitingEdits.isEmpty {
      let edit = self.waitingEdits.removeFirst()
      // It fails if the sheet was deleted meanwhile
      try? self.setContents(edit.contents, sheet: edit.sheet, edit.name)
    } else if !self.waiting.isEmpty {
      self.waiting.removeFirst()()
    } else {
      return false
    }
    return true
  }

  private func forgetEdits() {
    self.edited = [:]
    self.editedTables = []
    self.editedAssets = []
    self.refreshedAssets = []
    self.hasChangedSheets = false
  }

  /// Transfers changed sheets, edited cells and changed tables to the engine if it is free. If
  /// the programs have run, the initializers of new sheets run next.
  private func updateEngine() {
    if self.activity == .idle {
      self.engine?.assetCatalog = self.workbook.assets
    }
    let refreshesTables = self.workbook.settings.tableRefresh == .automatic
    guard self.activity == .idle, let engine = self.engine,
          self.hasChangedSheets || !self.edited.isEmpty || !self.editedTables.isEmpty ||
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
    if self.hasChangedSheets {
      self.hasChangedSheets = false
      let removed = engine.sheets.map(\.id).filter { self.workbook[sheet: $0] == nil }
      for id in removed {
        engine.removeSheet(id)
      }
      let isRenamed = engine.renameSheets(like: self.workbook.sheets)
      for sheet in self.workbook.sheets where engine.sheet(sheet.id) == nil {
        do {
          added.append(try engine.addSheet(sheet))
        } catch {
          self.loadError = error.localizedDescription
        }
      }
      engine.sortSheets(like: self.workbook.sheets)
      if !removed.isEmpty || !added.isEmpty || isRenamed {
        // Formulas may have failed because there was no sheet of this name
        engine.invalidateFormulas()
        engine.invalidateTables { $0.dependsOnWorkbook }
      }
    }
    for id in self.editedTables {
      engine.setTables(self.workbook[sheet: id]?.tables ?? [], ofSheet: id)
    }
    self.editedTables = []
    engine.assetsChanged(self.editedAssets, refreshing: self.refreshedAssets)
    self.editedAssets = []
    self.refreshedAssets = []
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

  /// Updates the states of changed cells, tables and views from the engine, which must be free.
  private func refresh() {
    self.refreshTableStates()
    self.refreshViewStates()
    if let hooks = self.engine?.hooks {
      if hooks.commands != self.commands {
        self.commands = hooks.commands
      }
      self.handlerAreas = hooks.handlers.map(\.area)
      if hooks.views != self.programViews {
        self.programViews = hooks.views
        self.closeMissingViews()
      }
    }
    for sheet in self.engine?.sheets ?? [] where self.workbook[sheet: sheet.id] != nil {
      let changes = sheet.takeChanges()
      if !changes.isEmpty {
        self.updateStates(ofSheet: sheet.id) { states in
          for pos in changes {
            states[pos] = sheet.state(at: pos, previous: states[pos])
          }
        }
        self.rowHeights.changed(changes, ofSheet: sheet.id)
      }
    }
  }

  private func refreshTableStates() {
    guard let engine = self.engine else {
      return
    }
    var states: [TableID: TableState] = [:]
    for table in engine.sheets.flatMap(\.tables) {
      let previous = self.tableStates[table.definition.id]
      if previous != nil && self.isEdited(table.definition.source) {
        // Rows from the old data must not replace what the user has edited
        states[table.definition.id] = previous
        continue
      }
      states[table.definition.id] = table.takeChange(previous: previous) ?? previous
    }
    if states != self.tableStates {
      self.tableStates = states
    }
    self.updateModifiedTables()
  }

  /// Has the file of a table changed since the engine was updated?
  private func isEdited(_ source: TableSource) -> Bool {
    return !self.refreshedAssets.isEmpty &&
      source.asset.map { self.refreshedAssets.contains(AssetCatalog.key($0)) } ?? false
  }

  private func updateProblems() {
    var problems = WorkbookProblems()
    var shared = WorkbookProblems.Group(id: nil, name: String(localized: "Workbook"))
    for part in self.workbook.programParts {
      if case .sheetInitializer = part {
        continue
      }
      if let error = self.error(of: part) {
        let isInitializer = part == .program(self.workbook.initializer.id)
        shared.add(.code(part), isInitializer ? String(localized: "Initializer") :
                     self.workbook.title(of: part), error)
      }
    }
    problems.add(shared)
    for sheet in self.workbook.sheets {
      var group = WorkbookProblems.Group(id: sheet.id, name: sheet.name)
      if let error = self.error(of: .sheetInitializer(sheet.id)) {
        group.add(.code(.sheetInitializer(sheet.id)), String(localized: "Initializer"), error)
      }
      for table in sheet.tables {
        let state = self.tableState(table.id)
        if let error = state.failure {
          group.add(.table(table.id, sheet.id), String(localized: "Table \(table.name)"), error)
        }
      }
      let failed = (self.states[sheet.id] ?? [:]).filter { $0.value.error != nil }
      for (pos, state) in failed.sorted(by: { $0.key < $1.key }) {
        group.add(.cell(pos, sheet.id), pos.description, state.error ?? "")
      }
      problems.add(group)
    }
    if problems != self.problems {
      self.problems = problems
    }
  }

  /// Creates the engine and, if the workbook is trusted, runs the initializers.
  private func load() {
    if self.isTrusted {
      self.log.separate()
    }
    let console = Console()
    // The interpreter ends, and with it a transaction that is still open
    self.show(self.takeOverLiveAssets()) {
      "The programs were run again while one of them was still using this file, so its latest " +
        "changes are lost. (\($0))"
    }
    self.assets.keepTakenOver()
    let load = Load(self.workbook, assets: self.assets, console: console, runs: self.isTrusted)
    // The new engine gets the current content of the document
    self.forgetEdits()
    self.engine = nil
    self.assets.live.endAll()
    self.console = console
    self.stopped = [:]
    self.checks = []
    self.unpopulated = []
    self.commands = []
    self.handlerAreas = []
    self.outcome = EngineWorkbook.Outcome()
    self.needsRun = false
    self.loadError = nil
    self.start(self.isTrusted ? .runningPrograms : .loading, work: { load.run($0) },
               update: { _ in }, completion: { model in
      model.engine = load.engine
      model.loadError = load.error
      model.outcome = load.outcome
      if let value = load.outcome.initializer?.value {
        model.log.append(.value, value)
      }
      if load.engine?.hasRun ?? false {
        model.unpopulated = model.workbook.sheets.map(\.id)
      }
      model.followLiveAssets("Run Programs")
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
      model.unpopulated += sheets.map(\.id)
      model.followLiveAssets("Run Programs")
      engine.invalidateFormulas()
      engine.invalidateTables { $0.dependsOnWorkbook }
      model.refresh()
      model.needsRecalculation = true
    })
  }

  /// Calls the procedure `populate` of a sheet if it was not populated yet and has no contents. A
  /// sheet whose initializer has failed is not populated, since its definitions may be incomplete.
  private func populate(_ id: SheetID) {
    guard let engine = self.engine, let sheet = engine.sheet(id),
          let content = self.workbook[sheet: id], !content.isPopulated,
          !content.cells.values.contains(where: { $0.content != nil }),
          !self.workbook.damagedParts.contains(.sheet(id)),
          self.outcome.sheets[id]?.error == nil,
          let procedure = engine.populateProcedure(of: sheet) else {
      return
    }
    self.startWriting([.procedure(procedure, [.object(sheet)])], scope: .sheet(id), sheet: sheet,
                      engine, "Populate Sheet", populates: true) { model, error in
      if let error {
        model.outcome.sheets[id] = SchemeEngine.Evaluation(error: error)
      } else if model.workbook[sheet: id]?.isPopulated == false {
        model.outcome.sheets[id] = SchemeEngine.Evaluation(error: "The program was stopped.")
      }
    }
  }

  /// Runs the change handlers for an edit. They do not get cells that the user has edited again. If
  /// the edit was undone, there is nothing left to handle.
  private func runHandlers(for edit: Edit) {
    let cells = self.currentCells(of: edit)
    guard let engine = self.engine, !cells.isEmpty else {
      edit.previous = nil
      return
    }
    var first: EngineSheet? = nil
    let calls = engine.hooks.handlers.compactMap { handler -> ProcedureCall.Call? in
      let handled = cells[handler.area.sheet]?.filter(handler.area.contains) ?? []
      guard !handled.isEmpty, let sheet = engine.sheet(handler.area.sheet) else {
        return nil
      }
      first = first ?? sheet
      return .handler(handler.procedure, sheet: sheet, cells: handled)
    }
    guard let sheet = first else {
      edit.previous = nil
      return
    }
    self.startWriting(calls, scope: .sheet(sheet.id), sheet: sheet, engine, edit.actionName,
                      edit: edit) { model, error in
      edit.previous = nil
      // An error is of no interest if the user has undone the edit meanwhile
      if let error, !model.currentCells(of: edit).isEmpty {
        model.commandError = CommandError(command: nil, message: error)
      }
    }
    self.isRunningHandler = true
  }

  /// Returns the cells that still contain what the user has entered, ordered by rows. Sheets without
  /// such cells are left out.
  private func currentCells(of edit: Edit) -> [SheetID: [CellPosition]] {
    var result: [SheetID: [CellPosition]] = [:]
    for (id, contents) in edit.contents {
      if let cells = self.workbook[sheet: id]?.cells {
        let current = contents.filter { pos, content in cells[pos]?.content == content }
        if !current.isEmpty {
          result[id] = current.keys.sorted()
        }
      }
    }
    return result
  }

  /// Runs a program that can change the document. The document gets the changes when the program
  /// has ended, so that it is never saved with half of them. `completion` gets the error if the
  /// program has failed. `edit` is given if the program consists of its change handlers.
  private func startWriting(_ calls: [ProcedureCall.Call],
                            scope: EngineWorkbook.ProgramScope,
                            sheet: EngineSheet,
                            _ engine: EngineWorkbook,
                            _ actionName: String,
                            populates: Bool = false,
                            edit: Edit? = nil,
                            completion: @escaping (WorkbookModel, String?) -> Void) {
    let program = WritingProgram(calls, scope: scope, sheet: sheet, engine: engine,
                                 workbook: self.workbook)
    let version = self.version
    self.isWriting = true
    self.start(.runningPrograms, work: { program.run($0) }, update: { _ in }, completion: { model in
      model.isWriting = false
      model.isRunningHandler = false
      var error = program.error
      var isRegistered = false
      if let run = program.result {
        if model.version == version {
          isRegistered = model.commit(run, actionName, populated: populates ? sheet.id : nil,
                                      edit: edit)
        } else {
          engine.discard(run)
          error = ModelError.changedDuringRun.localizedDescription
        }
      }
      model.followLiveAssets(actionName, isRegistered: isRegistered)
      model.refresh()
      model.needsRecalculation = true
      completion(model, error)
    })
  }

  /// Takes over the changes of a program. The engine has them already. Returns false if there are
  /// none.
  private func commit(_ run: WorkbookRun,
                      _ actionName: String,
                      populated: SheetID?,
                      edit: Edit?) -> Bool {
    guard run.hasChanges || populated != nil else {
      return false
    }
    if let edit, let previous = edit.previous, edit.version == self.version {
      // A new action, rather than a changed one, also tells the system to save the document again
      self.undoManager?.removeAllActions(withTarget: edit)
      if let cells = WorkbookModel.cells(of: previous.workbook, replacedIn: run.workbook) {
        // Users edit cells often, so the action should not keep a copy of the workbook
        self.registerUndo(actionName) { model in
          model.replaceCells(cells, actionName)
        }
      } else {
        self.registerRestoring(previous, actionName)
      }
    } else {
      self.registerRestoring(self.revision, actionName)
    }
    var workbook = run.workbook
    if let index = workbook.sheets.firstIndex(where: { $0.id == populated }) {
      workbook.sheets[index].isPopulated = true
    }
    workbook.assets = self.takeOverAssets(of: run)
    workbook.removeOrphanedChanges()
    let old = self.workbook
    self.workbook = workbook
    self.updateModifiedTables()
    self.closeMissingViews()
    if !run.movedSheets.isEmpty || run.hasMovedCells {
      self.cut = nil
    }
    for sheet in workbook.sheets {
      if run.movedSheets.contains(sheet.id) {
        // The engine reports the states of all cells
        self.states[sheet.id] = [:]
        self.rowHeights.changedAll(ofSheet: sheet.id)
        self.stopped[sheet.id] = nil
        self.activeViews[sheet.id]?.kept = IndexRanges()
      } else if let stopped = self.stopped[sheet.id] {
        let oldCells = old[sheet: sheet.id]?.cells ?? [:]
        self.stopped[sheet.id] = stopped.filter {
          sheet.cells[$0]?.content == oldCells[$0]?.content
        }
      }
    }
    return true
  }

  /// Keeps the data of the assets that a program has written, and for undo that of the previous
  /// ones. Returns the new catalog.
  private func takeOverAssets(of run: WorkbookRun) -> AssetCatalog {
    // Data of live files may have been taken over while the program was running
    var catalog = self.workbook.assets
    for (key, data) in run.changedAssets {
      if let entry = self.workbook.assets[key] {
        try? self.assets.keep(entry.name)
      }
      if let data {
        _ = self.assets.add(data, name: key)
      }
      if let entry = run.workbook.assets[key] {
        catalog.set(entry)
      } else {
        catalog.remove(key)
      }
      // The program itself knows about other assets
      self.needsRun = self.needsRun || EngineWorkbook.syntax(ofAsset: key) != nil
    }
    _ = self.assets.update(from: self.workbook.assets, to: catalog)
    return catalog
  }

  /// Returns the cells of `old` that are different in `new`, or nil if there are other changes.
  private static func cells(of old: Workbook,
                            replacedIn new: Workbook) -> [SheetID: [CellPosition: Cell]]? {
    var rest = new
    var replaced: [SheetID: [CellPosition: Cell]] = [:]
    for (index, sheet) in new.sheets.enumerated() {
      guard let oldCells = old[sheet: sheet.id]?.cells else {
        return nil
      }
      if sheet.cells != oldCells {
        rest.sheets[index].cells = oldCells
        for pos in Set(sheet.cells.keys).union(oldCells.keys)
            where sheet.cells[pos] != oldCells[pos] {
          replaced[sheet.id, default: [:]][pos] = oldCells[pos] ?? Cell()
        }
      }
    }
    return rest == old ? replaced : nil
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
    let views = engine.views.values.filter(\.isPending)
    guard !targets.isEmpty || !tables.isEmpty || !views.isEmpty else {
      return
    }
    let recalculation = Recalculation(targets: targets, tables: tables, views: views,
                                      loader: engine.loader, runsCode: runsCode)
    self.start(.calculating, work: { recalculation.run($0) }, update: { model in
      let results = Dictionary(grouping: recalculation.takeResults()) { $0.0.sheet.id }
      for (id, results) in results where model.states[id] != nil {
        let edited = model.edited[id] ?? []
        model.updateStates(ofSheet: id) { states in
          // The cell may have been edited meanwhile
          for (target, state) in results where !edited.contains(target.position) {
            states[target.position] = state
          }
        }
        model.rowHeights.changed(results.map(\.0.position), ofSheet: id)
      }
      for (table, state) in recalculation.takeTables()
          where (model.workbook[sheet: table.sheet.id]?.tables.contains(table.definition) ??
                   false) && !model.isEdited(table.definition.source) {
        model.tableStates[table.definition.id] = state
      }
      for (view, state) in recalculation.takeViews()
          where model.activeViews[view.sheet.id]?.id == view.input.definition.id &&
            !model.outdatedViews.contains(view.sheet.id) {
        model.activeViews[view.sheet.id]?.state = state
      }
    }, completion: { model in
      if model.isStopping {
        recalculation.interruptedTable?.stop()
        recalculation.interruptedView?.stop()
        if let target = recalculation.interrupted {
          model.stopped[target.sheet.id, default: []].insert(target.position)
        }
      } else if model.isInterrupted {
        model.needsRecalculation = true
      }
      model.refreshTableStates()
      model.refreshViewStates()
    })
  }

  /// Starts the first one of `checks`, or removes it if it is not possible any more.
  private func startCheck() {
    let check = self.checks[0]
    guard !self.isModified(check.table) else {
      self.startCheckOfChanges()
      return
    }
    guard let engine = self.engine, self.isTrusted,
          let table = engine.sheets.lazy.flatMap(\.tables).first(where: {
            $0.definition.id == check.table
          }), table.definition.requestedTableInvariant != nil,
          check.version.map({ $0 == TableCheck.Version(table) }) ?? true else {
      self.checks.removeFirst()
      return
    }
    self.isRunningCheck = true
    self.start(.calculating, work: { job in
      engine.loader.check(table, job)
      _ = engine.loader.takeInterrupted()
    }, update: { _ in }, completion: { model in
      model.isRunningCheck = false
      if model.isInterrupted && !model.isStopping && table.invariantResult == nil,
         model.checks.first?.table == check.table {
        // It starts again unless the change also affects the table
        model.checks[0].version = table.isPending ? nil : TableCheck.Version(table)
      } else {
        model.checks.removeAll { $0.table == check.table }
      }
      model.refresh()
      model.needsRecalculation = true
    })
  }

  /// The same for a table with unsaved changes
  private func startCheckOfChanges() {
    let check = self.checks[0]
    guard self.isTrusted, let modified = self.modifiedTables[check.table],
          modified.table.requestedTableInvariant != nil,
          check.changes.map({ $0 == modified.changes }) ?? true,
          self.startDraftCheck(modified, isRequested: true, completion: { model, result in
            model.isRunningCheck = false
            if model.isInterrupted && !model.isStopping && !result.isTableChecked,
               model.checks.first?.table == check.table {
              // It starts again unless the rows have changed
              model.checks[0].changes = modified.changes
            } else {
              model.checks.removeAll { $0.table == check.table }
            }
          }) else {
      self.checks.removeFirst()
      return
    }
    self.isRunningCheck = true
  }

  /// Checks the invariants of a table with unsaved changes. Edits do not wait for this: if the rows
  /// have changed meanwhile, the check is repeated for what is different.
  private func startDraftCheck(_ id: TableID) {
    guard self.isTrusted, let modified = self.modifiedTables[id], modified.needsCheck else {
      return
    }
    self.startDraftCheck(modified, isRequested: false) { model, _ in
      if model.isStopping {
        model.modifiedTables[id]?.stopChecks()
      }
    }
  }

  /// Returns false if there is no such table. `completion` gets the table with the results.
  @discardableResult
  private func startDraftCheck(_ modified: ModifiedTable,
                               isRequested: Bool,
                               completion: @escaping (WorkbookModel, ModifiedTable) -> Void) -> Bool {
    let id = modified.table.id
    guard let engine = self.engine,
          let table = engine.sheets.lazy.flatMap(\.tables).first(where: {
            $0.definition.id == id
          }) else {
      return false
    }
    let check = DraftCheck(modified, isRequested: isRequested, table: table, loader: engine.loader)
    self.start(.calculating, work: { check.run($0) }, update: { _ in }, completion: { model in
      model.modifiedTables[id]?.merge(check.modified)
      completion(model, check.modified)
      // The invariants may have needed other tables
      model.refresh()
      model.needsRecalculation = true
    })
    return true
  }

  /// Starts a job. While it runs, `update` is called regularly to show its progress, and once
  /// more before `completion`.
  private func start(_ activity: Activity,
                     work: @escaping @Sendable (EvaluationJob) -> Void,
                     update: @escaping (WorkbookModel) -> Void,
                     completion: @escaping (WorkbookModel) -> Void) {
    let job = EvaluationJob(engine: self.engine?.engine)
    self.engine?.document = self.workbook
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
      self.engine?.document = nil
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
    let unread = self.console.takeUnread()
    if !unread.isEmpty {
      self.log.append(.output, unread)
    }
  }
}

///
/// A table invariant that the user wants to check
///
private struct TableCheck {

  /// The rows with which a check has started
  struct Version: Equatable {
    let table: ObjectIdentifier
    let loadCount: Int

    init(_ table: EngineTable) {
      self.table = ObjectIdentifier(table)
      self.loadCount = table.loadCount
    }
  }

  let table: TableID
  /// Set if the check was interrupted. Then, it only starts again with the same rows.
  var version: Version? = nil
  /// The same for a table with unsaved changes
  var changes: TableChanges? = nil
}

///
/// Checks the invariants of a table with unsaved changes, the work of an `EvaluationJob`. Read the
/// result only after the job has ended.
///
nonisolated private final class DraftCheck: @unchecked Sendable {
  /// The table with the results. Some are missing if the job was cancelled.
  private(set) var modified: ModifiedTable
  private let isRequested: Bool
  private let table: EngineTable
  private let loader: TableLoader

  init(_ modified: ModifiedTable, isRequested: Bool, table: EngineTable, loader: TableLoader) {
    self.modified = modified
    self.isRequested = isRequested
    self.table = table
    self.loader = loader
  }

  func run(_ job: EvaluationJob) {
    self.loader.check(&self.modified, of: self.table, isRequested: self.isRequested, job)
    _ = self.loader.takeInterrupted()
  }
}

///
/// Creates the engine of a workbook and runs its programs, the work of an `EvaluationJob`. Read
/// the results only after the job has ended.
///
nonisolated private final class Load: @unchecked Sendable {
  private let workbook: Workbook
  private let assets: WorkbookAssets
  private let console: Console
  private let runs: Bool

  private(set) var engine: EngineWorkbook? = nil
  private(set) var outcome = EngineWorkbook.Outcome()
  private(set) var error: String? = nil

  init(_ workbook: Workbook, assets: WorkbookAssets, console: Console, runs: Bool) {
    self.workbook = workbook
    self.assets = assets
    self.console = console
    self.runs = runs
  }

  func run(_ job: EvaluationJob) {
    do {
      let engine = try EngineWorkbook(self.workbook, assets: self.assets, live: self.assets.live,
                                      console: self.console)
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
    self.engine.followLiveFiles()
  }
}

///
/// Runs procedures that can change the document, the work of an `EvaluationJob`. Read the results
/// only after the job has ended.
///
nonisolated private final class WritingProgram: @unchecked Sendable {
  private let calls: [ProcedureCall.Call]
  private let scope: EngineWorkbook.ProgramScope
  private let sheet: EngineSheet
  private let engine: EngineWorkbook
  private let workbook: Workbook

  /// The changes; nil if the program has failed or was stopped
  private(set) var result: WorkbookRun? = nil

  /// Why the program has failed; nil if the user has stopped it
  private(set) var error: String? = nil

  init(_ calls: [ProcedureCall.Call],
       scope: EngineWorkbook.ProgramScope,
       sheet: EngineSheet,
       engine: EngineWorkbook,
       workbook: Workbook) {
    self.calls = calls
    self.scope = scope
    self.sheet = sheet
    self.engine = engine
    self.workbook = workbook
  }

  func run(_ job: EvaluationJob) {
    do {
      self.result = try self.engine.perform(self.calls, scope: self.scope, sheet: self.sheet,
                                            workbook: self.workbook, job)
    } catch is CancellationError {
      // The user knows that the program was stopped
    } catch let error as RuntimeError {
      // The call trace would mostly show internal procedures
      self.error = error.printableDescription(context: self.engine.engine.context,
                                              stackTraceHeader: nil)
    } catch {
      self.error = error.localizedDescription
    }
  }
}
