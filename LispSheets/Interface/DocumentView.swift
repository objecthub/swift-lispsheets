//
//  DocumentView.swift
//  LispSheets
//

import SwiftUI
import UniformTypeIdentifiers

///
/// The content of a document window
///
struct DocumentView: View {
  let document: WorkbookDocument
  @Environment(\.undoManager) private var undoManager

  var body: some View {
    if let model = self.document.model {
      WorkbookView(model: model, problems: self.document.problems, failure: self.document.failure)
        .onChange(of: self.undoManager.map { ObjectIdentifier($0) }, initial: true) {
          model.undoManager = self.undoManager
        }
    } else if let failure = self.document.failure {
      ContentUnavailableView("The Workbook Cannot Be Opened",
                             systemImage: "exclamationmark.triangle",
                             description: Text(verbatim: failure.localizedDescription))
    } else {
      ProgressView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
          self.document.start()
        }
    }
  }
}

///
/// A workbook. On macOS, the sidebar lists everything that it contains, the main view shows one of
/// these items, and the inspector belongs to what is selected. On iOS, there is always a sheet, and
/// the programs, the tables, the assets or the format of the selected cells are at the side.
///
struct WorkbookView: View {

  /// What can have the keyboard focus
  enum Field {
    case grid
    /// The rows of a table
    case table
    /// The formula bar, or the text field in a cell. SwiftUI does not know when they have the
    /// focus; see `CellInput.isFormulaActive`.
    case formula
    case program
    /// A text field of the format
    case format
    /// The name of something in the sidebar, or of an asset in the list of the assets
    case itemName
    /// The names of the selected cells beside the formula bar, which only macOS can edit
    case position
    /// The sidebar, which only macOS has
    case sidebar
    /// The text of an asset, which only macOS can edit
    case asset
    /// The input of the console, which only macOS has
    case console
    /// The fields of the find bar
    case find
    case replacement
  }

  #if os(iOS)
  /// What is shown at the side
  private enum Panel: Identifiable {
    case programs
    case tables
    case assets
    case format

    var id: Self {
      return self
    }
  }
  #endif

  /// How much the formula bar shows of a value that cannot be edited as text
  private static let maxPromptLength = 200

  let model: WorkbookModel
  let problems: [WorkbookBundle.BundleProblem]
  var failure: WorkbookBundle.BundleError? = nil

  @Environment(\.documentConfiguration) private var documentConfiguration
  @FocusState private var focus: Field?
  @State private var navigation = WorkbookNavigation()
  /// The identity of the selected asset
  @State private var assetID: String? = nil
  @State private var scrollOrigins = ScrollOrigins()
  /// The number of jumps to cells, after which the grid scrolls (see `SheetGrid.jump`)
  @State private var jumps = 0
  @State private var cellInput = CellInput()
  @State private var finder = CellFinder()
  #if os(macOS)
  @AppStorage("ShowsInspector") private var showsInspector = true
  @AppStorage("ShowsConsole") private var showsConsole = false
  @AppStorage("ConsoleHeight") private var consoleHeight = 180.0
  /// In a small window, the console is smaller than `consoleHeight`
  @State private var visibleConsoleHeight = 180.0
  @State private var consoleInput = ConsoleInput()
  @State private var assetDraft = AssetDraft()
  @State private var importsTable = false
  /// The sheet that gets the imported table
  @State private var targetID: SheetID? = nil
  @State private var namesProgram = false
  @State private var programName = ""
  #endif
  @State private var tableEdits = TableEdits()
  /// The new table whose definition the user is editing
  @State private var editedTable: EditedTable? = nil

  /// The field that got the focus last, and when
  @State private var focusRequest: (field: Field, time: ContinuousClock.Instant)? = nil

  /// Has a change handler been running for a moment?
  @State private var showsHandler = false

  @State private var error: String? = nil
  /// Cells that are merged if the user confirms it
  @State private var merge: WorkbookModel.Merge? = nil
  #if os(iOS)
  @State private var panel: Panel? = nil
  /// The table in the panel for tables
  @State private var tableID: TableID? = nil
  @Environment(\.horizontalSizeClass) private var sizeClass
  /// 16 points is the size of the text style `callout` at the default text size
  @ScaledMetric(relativeTo: .callout) private var positionTracking = FieldStyle.tracking * 16
  #endif
  @State private var importsImages = false
  @State private var insertsButton = false
  /// The dialog for adding rows or columns
  @State private var addition: SheetSizeView.Addition? = nil
  /// What the inspector shows of a sheet if it is possible (see `shownTab`)
  @State private var inspectorTab = SheetInspectorTab.format
  /// The column whose panel for the filter is open
  @State private var filteredColumn: Int? = nil
  /// What the user is asked to sort
  @State private var sorting: SortView.Request? = nil
  /// The columns by which the user has sorted each sheet last in the dialog
  @State private var sortColumns: [SheetID: [SortColumn]] = [:]
  @State private var programDraft = ProgramDraft()
  @State private var reviewsCode = false
  @State private var showsProblems = true
  @State private var namesSheet = false
  @State private var sheetName = ""

  /// Does the workbook show the dialogs about unsaved changes of tables? On an iPhone, a panel in front
  /// of it does.
  private var showsTableDialogs: Bool {
    #if os(iOS)
    return !self.isCompact || self.panel == nil
    #else
    return true
    #endif
  }

  var body: some View {
    self.layout
    .tableDialogs(self.model, isActive: self.showsTableDialogs)
    .onChange(of: self.focus) {
      self.focusChanged()
    }
    .focusedSceneValue(\.toggleStyle, self.isEditable && self.showsSheet ? { property in
      if let sheet = self.sheet {
        self.perform {
          try self.model.toggleStyle(property, in: self.selection(sheet).styleArea,
                                     ofSheet: sheet.id)
        }
      }
    } : nil)
    .focusedSceneValue(\.mergeMenu, self.mergeMenu)
    .focusedSceneValue(\.findMenu, self.findMenu)
    .confirmsMerging(self.$merge) { merge in
      self.perform {
        try await self.model.mergeCells(in: merge.area, merge.direction, ofSheet: merge.sheet)
      }
    }
    .toolbar {
      #if os(iOS)
      ToolbarItemGroup {
        Button("Undo", systemImage: "arrow.uturn.backward") {
          self.model.undoManager?.undo()
        }
        .disabled(self.cellInput.draft != nil || !(self.model.undoManager?.canUndo ?? false))
        Button("Redo", systemImage: "arrow.uturn.forward") {
          self.model.undoManager?.redo()
        }
        .disabled(self.cellInput.draft != nil || !(self.model.undoManager?.canRedo ?? false))
        Toggle("Find", systemImage: "magnifyingglass", isOn: Binding {
          self.finder.isActive
        } set: { isActive in
          if isActive {
            self.perform(FindAction.find)
          } else {
            self.closeFindBar()
          }
        })
        .disabled(self.isTypingFormula)
      }
      #endif
      #if os(macOS)
      ToolbarItemGroup(placement: .navigation) {
        Button("Back", systemImage: "chevron.backward") {
          self.goBack()
        }
        .disabled(!self.canGoBack || self.isTypingFormula)
        .help("Show what was visible before")
        Button("Forward", systemImage: "chevron.forward") {
          self.goForward()
        }
        .disabled(!self.canGoForward || self.isTypingFormula)
        .help("Show what was visible before going back")
      }
      ToolbarItemGroup {
        self.runButton
        self.commandMenu
        Menu("Insert", systemImage: "plus") {
          WorkbookInsertButtons(isTypingFormula: self.isTypingFormula,
                                canInsertIntoCells: self.showsSheet,
                                assets: self.model.workbook.assets) {
            self.perform($0)
          }
        }
        .disabled(!self.isEditable)
        .help("Add something to the workbook")
        Button("Console", systemImage: "rectangle.bottomthird.inset.filled") {
          self.toggleConsole()
        }
        .help("Show or hide the console")
      }
      #else
      ToolbarItemGroup {
        self.runButton
        self.commandMenu
        self.toggle("Format", systemImage: "paintbrush", .format)
          .help("Show or hide the format of the selected cells")
        self.toggle("Tables", systemImage: "tablecells", .tables)
          .help("Show or hide the tables of the sheet")
        self.toggle("Assets", systemImage: "folder", .assets)
          .help("Show or hide the files that belong to the workbook")
        self.toggle("Programs", systemImage: "ellipsis.curlybraces", .programs)
          .help("Show or hide the programs of the workbook")
      }
      #endif
    }
    .alert("New Sheet", isPresented: self.$namesSheet) {
      TextField("Name", text: self.$sheetName, prompt: Text(verbatim: self.newSheetName))
      Button("Cancel", role: .cancel) {
        if self.cellInput.draft != nil {
          self.requestFocus(.formula)
        }
      }
      Button("Add") {
        self.perform {
          let name = self.sheetName.isEmpty ? self.newSheetName : self.sheetName
          let id = try self.model.addSheet(named: name)
          if self.cellInput.draft != nil {
            self.showForInserting(.sheet(id))
          } else {
            self.show(.sheet(id))
            #if os(macOS)
            // The text field that was open must not continue in the new sheet, whose grid does not
            // exist yet
            Task {
              self.requestFocus(.grid)
            }
            #endif
          }
        }
      }
    }
    .alert("The workbook could not be changed.",
           isPresented: Binding(get: { self.error != nil }, set: { _ in self.error = nil })) {
      Button("OK") {}
    } message: {
      Text(self.error ?? "")
    }
    .alert(self.failureTitle,
           isPresented: Binding {
      self.model.commandError != nil
    } set: { _ in
      self.model.commandError = nil
    }) {
      Button("OK") {}
    } message: {
      Text(verbatim: self.model.commandError?.message ?? "")
    }
    .fileImporter(isPresented: self.$importsImages, allowedContentTypes: [.image],
                  allowsMultipleSelection: true) { result in
      self.insertImages {
        let urls = try result.get()
        return try await Task.detached { try ImportedFile.read(urls) }.value
      }
    }
    .sheet(isPresented: self.$insertsButton) {
      if let sheet = self.sheet {
        NewButtonView(commands: self.commandNames(forSheet: sheet.id)) { title, command in
          self.perform {
            try self.model.insertButton(title: title, command: command,
                                        at: self.selection(sheet).active, sheet: sheet.id)
          }
        }
      }
    }
    .sheet(item: self.$addition) { addition in
      if let layout = self.model.snapshot(ofSheet: addition.sheet)?.layout {
        SheetSizeView(isColumns: addition.isColumns,
                      count: addition.isColumns ? layout.columnCount : layout.rowCount) { count in
          self.attempt {
            if addition.isColumns {
              try self.model.addColumns(count, toSheet: addition.sheet)
            } else {
              try self.model.addRows(count, toSheet: addition.sheet)
            }
          }
        }
      }
    }
    .sheet(item: self.$sorting) { request in
      SortView(model: self.model, request: request,
               columns: self.sortColumns[request.sheet] ?? []) { area, columns in
        self.sortColumns[request.sheet] = columns
        self.perform {
          try await self.model.sort(area, by: columns, ofSheet: request.sheet)
        }
      }
    }
    .sheet(isPresented: self.$reviewsCode) {
      CodeReview(model: self.model)
    }
    .sheet(item: self.$editedTable) { edited in
      if edited.table.source.isRegion {
        NewTableView(model: self.model, edited: edited) { table in
          self.showCells(of: table, sheet: edited.sheet)
        }
      } else if let sheet = self.model.snapshot(ofSheet: edited.sheet) {
        TableEditor(model: self.model, sheet: sheet, table: edited.table) { table in
          self.openTable(table.id, sheet: sheet.id)
        }
      }
    }
  }

  /// The commands for the selected cells in the menu Format
  private var mergeMenu: MergeMenu? {
    guard self.canChange && self.showsSheet, let sheet = self.sheet else {
      return nil
    }
    let selection = self.selection(sheet)
    return MergeMenu(directions: selection.mergeDirections,
                     canUnmerge: selection.canUnmerge(sheet.layout.mergedAreas)) {
      self.perform($0)
    }
  }

  // MARK: - Layout

  @ViewBuilder
  private var sheetView: some View {
    if let sheet = self.sheet {
      // What changes while the user goes through the matches is below the find bar
      if self.finder.isActive {
        self.findBar(sheet)
        Divider()
      }
      self.formulaBar(sheet)
        // The text field can cover cells
        .zIndex(1)
      Divider()
      self.grid(sheet)
        .overlay(alignment: .bottomLeading) {
          ViewCapsule(model: self.model, sheet: sheet.id, isEditable: self.canChange) {
            self.editView()
          }
        }
        #if os(macOS)
        .overlay(alignment: .bottomTrailing) {
          SelectionSummary(model: self.model, sheet: sheet.id, selection: self.selection(sheet))
        }
        #endif
      self.message(sheet)
    } else {
      ContentUnavailableView("No Sheets", systemImage: "tablecells.fill",
                             description: Text("Add a sheet to enter data."))
    }
    Divider()
    self.tabs
  }

  #if os(macOS)
  private var layout: some View {
    NavigationSplitView {
      SidebarView(model: self.model, item: self.item, assetID: self.selectedAsset,
                  isEditable: self.isEditable, isTypingFormula: self.isTypingFormula,
                  focus: self.$focus, open: { item, isClick in
        self.open(item, isClick: isClick)
      }, perform: { action in
        self.perform(action)
      }, commit: {
        _ = self.commit(takesFocus: false)
      })
      .navigationSplitViewColumnWidth(min: 180, ideal: 230, max: 400)
    } detail: {
      VStack(spacing: 0) {
        self.banners
        VStack(spacing: 0) {
          self.mainView
        }
        .frame(minHeight: 120, maxHeight: .infinity)
        if self.showsConsole {
          ConsoleBorder(height: self.$consoleHeight, visibleHeight: self.visibleConsoleHeight)
          self.console
            // In a small window, the console gets smaller first
            .frame(minHeight: ConsoleBorder.heights.lowerBound, maxHeight: self.consoleHeight)
            .onGeometryChange(for: Double.self) { $0.size.height } action: {
              self.visibleConsoleHeight = $0
            }
            .layoutPriority(1)
        }
      }
      // Two importers on the same view would hide each other
      .fileImporter(isPresented: self.$importsTable, allowedContentTypes: [.data]) { result in
        if let sheet = self.targetID {
          self.perform {
            let id = try await self.model.importTable(from: try result.get(), toSheet: sheet)
            self.show(.table(id, sheet))
          }
        }
      }
    }
    // Inside of the split view, the buttons of the main view would be above the inspector
    .inspector(isPresented: self.$showsInspector) {
      self.inspector
        .inspectorColumnWidth(min: 260, ideal: 300, max: 600)
        .toolbar {
          // Above the inspector, there are only the buttons for what it can show
          ToolbarSpacer(.flexible)
          ToolbarItem {
            self.inspectorButtons
          }
        }
    }
    .focusedSceneValue(\.workbookMenu, self.menu)
    .alert("Some code still contains the old name.",
           isPresented: Binding {
      !self.model.leftUses.isEmpty
    } set: { _ in
      self.model.leftUses = []
    }, presenting: self.model.leftUses) { _ in
      Button("OK") {}
    } message: { uses in
      Text("Check whether it has to be changed: \(self.model.workbook.summary(uses))")
    }
    .alert("New Program", isPresented: self.$namesProgram) {
      TextField("Name", text: self.$programName)
      Button("Cancel", role: .cancel) {}
      Button("Add") {
        let program = WorkbookProgram(name: self.programName)
        self.model.addProgram(program)
        self.show(.code(.program(program.id)))
      }
      .disabled(self.programName.allSatisfy(\.isWhitespace) ||
                self.model.workbook.programs.contains { $0.name == self.programName })
    } message: {
      Text("Other code can run it with (load \"name\").")
    }
  }

  @ViewBuilder
  private var mainView: some View {
    switch self.item {
      case .table(let id, let sheetID):
        if let sheet = self.model.snapshot(ofSheet: sheetID),
           let table = sheet.tables.first(where: { $0.id == id }) {
          TableContentView(model: self.model, table: table, sheet: sheetID,
                           sheetName: sheet.name, isEditable: self.canChange,
                           focus: self.$focus) {
            if self.focus != .table {
              self.requestFocus(.table)
            }
          }
            .id(id)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded {
              self.assetID = nil
            })
        }
      case .code(let part):
        ProgramEditor(model: self.model, draft: self.programDraft, part: part,
                      isEditable: self.isEditable) {
          self.codeFocused()
        }
        .id(part)
      case .asset(let id):
        if let entry = self.model.workbook.assets.node(id)?.entry {
          AssetEditor(model: self.model, draft: self.assetDraft, entry: entry,
                      focus: self.$focus, isDocumentEditable: self.isEditable) {
            self.codeFocused()
          }
          .id(id)
          .padding()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      case .sheet, .view, nil:
        self.sheetView
    }
  }

  @ViewBuilder
  private var inspector: some View {
    if let node = (self.assetID ?? self.item?.assetID).flatMap({
      self.model.workbook.assets.node($0)
    }) {
      AssetInspector(model: self.model, node: node, isEditable: self.isEditable) { sheet, pos in
        if self.commit() {
          self.select(GridSelection(pos), ofSheet: sheet)
        }
      }
      .id(node.id)
    } else {
      switch self.item {
        case .table(let id, let sheetID):
          if let sheet = self.model.snapshot(ofSheet: sheetID),
             let table = sheet.tables.first(where: { $0.id == id }) {
            self.tableInspector(table, sheet: sheetID, sheetName: sheet.name)
          }
        case .code(let part):
          ProgramInspector(model: self.model, draft: self.programDraft, part: part,
                           isEditable: self.isEditable)
            .id(part)
        case .sheet, .view, .asset, nil:
          if let sheet = self.sheet, let view = self.editedView {
            SheetViewEditor(model: self.model, sheet: sheet, view: view,
                            isEditable: self.canChange, select: { sheet, area in
              if self.commit() {
                self.select(GridSelection(StyleArea(area)), ofSheet: sheet)
              }
            }, focused: {
              self.codeFocused()
            })
            .id(view.id)
            .scrollContentBackground(.hidden)
          } else if let sheet = self.sheet, let table = self.inspectedTable {
            self.tableInspector(table, sheet: sheet.id, sheetName: sheet.name)
          } else if let sheet = self.sheet {
            FormatView(model: self.model, sheet: sheet, selection: self.selection(sheet),
                       focus: self.$focus, isEditable: self.canChange, commit: {
              self.commit()
            }, close: {})
              // The material of the inspector is visible instead
              .scrollContentBackground(.hidden)
          } else {
            ContentUnavailableView("No Sheets", systemImage: "tablecells.fill")
          }
      }
    }
  }

  /// What the inspector can show of the selected item
  private var inspectorOptions: [PillPicker<SheetInspectorTab>.Option] {
    let isAsset = (self.assetID ?? self.item?.assetID) != nil
    switch isAsset ? nil : self.item {
      case nil where isAsset, .asset:
        return [.init(value: .format, title: "Asset", systemImage: "document")]
      case .table:
        return [.init(value: .format, title: "Table", systemImage: "tablecells")]
      case .code(.library):
        return [.init(value: .format, title: "Library", systemImage: "books.vertical")]
      case .code:
        return [.init(value: .format, title: "Program", systemImage: "ellipsis.curlybraces")]
      case .sheet, .view, nil:
        var options: [PillPicker<SheetInspectorTab>.Option] =
          [.init(value: .format, title: "Format", systemImage: "paintbrush")]
        if self.activeTable != nil {
          options.append(.init(value: .table, title: "Table", systemImage: "tablecells"))
        }
        if case .view = self.item {
          options.append(.init(value: .view, title: "View",
                               systemImage: "line.3.horizontal.decrease"))
        }
        return options
    }
  }

  /// The buttons above the inspector. A click on the selected one hides the inspector, and one on
  /// another shows it.
  private var inspectorButtons: some View {
    let options = self.inspectorOptions
    let selected = options.count > 1 ? self.shownTab : options[0].value
    return PillPicker(options: options,
                      selected: self.showsInspector ? selected : nil) { tab in
      if options.count > 1 && tab != self.shownTab {
        self.commitText()
        self.inspectorTab = tab
        self.showsInspector = true
      } else {
        self.toggleInspector()
      }
    }
  }

  private func toggleInspector() {
    self.commitText()
    self.showsInspector.toggle()
  }

  // MARK: - Console

  private var console: some View {
    ConsoleView(model: self.model, input: self.consoleInput,
                sheets: self.model.workbook.sheets.map { SheetTab(id: $0.id, name: $0.name) },
                sheet: self.consoleSheet, isEditable: self.isEditable,
                isTypingFormula: self.isTypingFormula, focus: self.$focus, open: { source in
      self.open(source)
    }, run: { expression in
      self.run(expression)
    }, hide: {
      self.toggleConsole()
    })
  }

  /// The sheet in which expressions of the console run: the one that the user has chosen there, or
  /// else that of the visible item or the last one
  private var consoleSheet: SheetID? {
    if let id = self.consoleInput.sheet, self.model.workbook[sheet: id] != nil {
      return id
    }
    return self.sheet?.id
  }

  private func toggleConsole() {
    self.commitText()
    self.showsConsole.toggle()
    let shows = self.showsConsole
    // The input exists only after the next update of the views
    Task {
      if self.cellInput.draft != nil {
        // The user continues with the formula
        self.requestFocus(.formula)
      } else if shows {
        if self.consoleInput.page == .output {
          self.requestFocus(.console)
        }
      } else if self.showsSheet && self.focus == nil {
        self.requestFocus(.grid)
      }
    }
  }

  /// Shows the place of an error.
  private func open(_ source: WorkbookProblems.Source) {
    guard self.commit() else {
      return
    }
    switch source {
      case .code(let part):
        self.show(.code(part))
      case .table(let id, let sheet):
        self.show(.table(id, sheet))
      case .cell(let pos, let sheet):
        self.select(GridSelection(pos), ofSheet: sheet)
    }
  }

  /// Jumps to the cells that the user has typed beside the formula bar, e.g. `B3` or `Data.B3`.
  private func jump(to name: String) -> Bool {
    guard let current = self.sheet, let (id, selection) = self.model.workbook.selection(
            named: name, sheet: current.id) else {
      return false
    }
    if self.commit() {
      // With the grid of another sheet, the text field would keep the focus
      self.requestFocus(.grid)
      self.select(selection, ofSheet: id)
    }
    return true
  }

  /// Runs an expression of the console. A formula that is not complete stays open.
  private func run(_ expression: ConsoleExpression) -> Bool {
    guard let sheet = self.consoleSheet else {
      return false
    }
    self.commitForConsole()
    self.perform {
      try self.commitEditors()
      await self.model.evaluate(expression, sheet: sheet)
    }
    return true
  }

  private var menu: WorkbookMenu {
    let isIdle = self.model.activity == .idle
    return WorkbookMenu(
      perform: self.isEditable ? { self.perform($0) } : nil,
      isTypingFormula: self.isTypingFormula,
      canInsertIntoCells: self.isEditable && self.showsSheet,
      assets: self.model.workbook.assets,
      goBack: self.canGoBack && !self.isTypingFormula ? { self.goBack() } : nil,
      goForward: self.canGoForward && !self.isTypingFormula ? { self.goForward() } : nil,
      run: isIdle && self.model.isTrusted && !self.isTypingFormula ? { self.run() } : nil,
      stop: isIdle || self.model.activity == .loading || self.model.isStopping ? nil :
        { self.model.stop() },
      commands: self.model.commands.filter { $0.sheet == nil } + self.model.commands.filter {
        $0.sheet != nil && $0.sheet == self.sheet?.id
      },
      runCommand: self.canChange && !self.model.isWriting ? { self.run($0) } : nil,
      showsConsole: self.showsConsole,
      toggleConsole: { self.toggleConsole() },
      showsInspector: self.showsInspector,
      toggleInspector: { self.toggleInspector() })
  }

  // MARK: - Actions

  /// Performs an action that the user has chosen in the sidebar or in a menu.
  private func perform(_ action: WorkbookAction) {
    if case .addSheet = action {
      self.addSheet()
      return
    }
    guard self.commit() else {
      return
    }
    // What was typed into a program that is deleted should come back with Undo
    try? self.commitEditors()
    switch action {
      case .addSheet:
        break
      case .duplicate(let item):
        self.attempt {
          if let copy = try self.model.duplicate(item) {
            self.show(copy)
          }
        }
      case .deleteSheet(let id):
        self.model.tableDialogs.perform("Delete the sheet?", self.model.modifiedTables(ofSheet: id)) {
          self.perform {
            try self.model.removeSheet(id)
          }
        }
      case .rename(let item, let name):
        self.attempt {
          try self.model.rename(item, to: name)
        }
      case .move(let item, let index):
        self.model.move(item, to: index)
      case .importTable(let id):
        if let sheet = self.target(id) {
          self.targetID = sheet.id
          self.importsTable = true
        }
      case .addTableFromAsset(let name, let id):
        if let sheet = self.target(id) {
          self.addTable(fromAsset: name, sheet)
        }
      case .addTableFromCells(let id):
        if let sheet = self.target(id) {
          self.addTable(fromCellsOf: sheet)
        }
      case .addTableFromProgram(let id):
        if let sheet = self.target(id) {
          self.editedTable = EditedTable(table: self.model.newProgramTable(inSheet: sheet.id),
                                         sheet: sheet.id)
        }
      case .deleteTable(let id, let sheet, let includingAsset):
        let tables = self.model.modifiedTables(ofTable: id, includingAsset: includingAsset)
        self.model.tableDialogs.perform("Delete the table?", tables) {
          self.perform {
            try self.model.removeTable(id, ofSheet: sheet, includingAsset: includingAsset)
          }
        }
      case .addView(let id):
        if let id = id ?? self.sheet?.id {
          self.addView(toSheet: id)
        }
      case .deleteView(let id, let sheet):
        self.attempt {
          try self.model.removeView(id, ofSheet: sheet)
        }
      case .addProgram:
        self.programName = ""
        self.namesProgram = true
      case .addLibrary:
        self.show(.code(self.model.addNewLibrary()))
      case .deleteCode(.program(let id)):
        self.model.removeProgram(id)
      case .deleteCode(.library(let id)):
        self.model.removeLibrary(id)
      case .deleteCode:
        break
      case .addRows:
        self.askForSize(isColumns: false)
      case .addColumns:
        self.askForSize(isColumns: true)
      case .insertImage:
        self.importsImages = self.showsSheet
      case .insertButton:
        self.insertsButton = self.showsSheet
      case .insertCheckboxes:
        if self.showsSheet {
          self.perform(CellAction.insertCheckboxes)
        }
    }
  }

  #else
  private var layout: some View {
    VStack(spacing: 0) {
      self.banners
      self.sheetView
    }
    .inspector(isPresented: Binding {
      self.panel != nil && !self.isCompact
    } set: { shows in
      if !shows && !self.isCompact {
        self.panel = nil
      }
    }) {
      self.panelView(self.panel)
        .inspectorColumnWidth(min: 280, ideal: 380, max: 700)
    }
    // An inspector is a sheet on an iPhone, too, but this sheet always has the full height
    .sheet(item: Binding {
      self.isCompact ? self.panel : nil
    } set: { panel in
      if self.isCompact {
        self.panel = panel
      }
    }) { panel in
      // The formatted cells should be visible, and can still be selected
      self.panelView(panel)
        .tableDialogs(self.model)
        .presentationDetents(panel == .format ? [.medium, .large] : [.large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        // Otherwise, the user could not scroll without covering the cells
        .presentationContentInteraction(.scrolls)
    }
  }
  #endif

  // MARK: - Navigation

  /// What the main view shows. If it was deleted, this is the last sheet.
  private var item: WorkbookItem? {
    if let item = self.navigation.item, self.model.workbook.contains(item) {
      return item.shownSheet.map { self.sheetItem($0) } ?? item
    }
    return self.sheet.map { self.sheetItem($0.id) }
  }

  /// A sheet as the user sees it now: with all rows or through its active view
  private func sheetItem(_ id: SheetID) -> WorkbookItem {
    return self.model.activeView(ofSheet: id).map { .view($0.id, id) } ?? .sheet(id)
  }

  /// Adds a view to a sheet and shows it, so that the user can define it.
  private func addView(toSheet id: SheetID) {
    self.attempt {
      let view = self.model.newView(ofSheet: id)
      try self.model.addView(view, toSheet: id)
      self.show(.view(view.id, id))
      self.editView()
    }
  }

  /// Shows the definition of the active view.
  private func editView() {
    self.inspectorTab = .view
    #if os(macOS)
    self.assetID = nil
    self.showsInspector = true
    #else
    self.panel = .format
    #endif
  }

  /// The table with the active cell, if its rows are in the sheet
  private var activeTable: TableDefinition? {
    return self.sheet.flatMap { $0.value.table(at: self.selection($0).active) }
  }

  /// What the inspector shows of the sheet. Without a table or a view, this is the format. If the
  /// user goes back to a table, its definition is visible again.
  private var shownTab: SheetInspectorTab {
    switch self.inspectorTab {
      case .table where self.activeTable == nil:
        return .format
      case .view where self.sheet.flatMap({ self.model.activeView(ofSheet: $0.id) }) == nil:
        return .format
      default:
        return self.inspectorTab
    }
  }

  /// The table with the active cell if the inspector shows its definition
  private var inspectedTable: TableDefinition? {
    return self.inspectorTab == .table ? self.activeTable : nil
  }

  private func tableInspector(_ table: TableDefinition,
                              sheet: SheetID,
                              sheetName: String) -> some View {
    TableInspector(model: self.model, table: table, sheet: sheet, sheetName: sheetName,
                   isEditable: self.canChange, edits: self.tableEdits)
      .id(table.id)
  }

  /// The sheet for a new table. A table belongs to a sheet, so there is an error without one.
  private func target(_ id: SheetID?) -> SheetSnapshot? {
    let sheet = id.flatMap { self.model.snapshot(ofSheet: $0) } ?? self.sheet
    if sheet == nil {
      self.error = String(localized: "Tables belong to sheets. Add a sheet first.")
    }
    return sheet
  }

  /// Adds a table that is read from an asset, and shows it.
  private func addTable(fromAsset name: String, _ sheet: SheetSnapshot) {
    self.attempt {
      self.openTable(try self.model.addTable(fromAsset: name, toSheet: sheet.id), sheet: sheet.id)
    }
  }

  /// Opens the dialog for making the selected cells a table.
  private func addTable(fromCellsOf sheet: SheetSnapshot) {
    self.attempt {
      let table = try self.model.newTable(from: self.selection(sheet), sheet: sheet.id)
      self.editedTable = EditedTable(table: table, sheet: sheet.id)
    }
  }

  /// Selects the cells of a new table.
  private func showCells(of table: TableDefinition, sheet: SheetID) {
    if let area = table.source.area {
      self.inspectorTab = .table
      self.select(GridSelection(StyleArea(area)), ofSheet: sheet)
    }
  }

  /// Shows the rows of a table.
  private func openTable(_ id: TableID, sheet: SheetID) {
    #if os(macOS)
    self.show(.table(id, sheet))
    #else
    self.tableID = id
    self.panel = .tables
    #endif
  }

  /// Performs a command of the grid or its menu for a table of the sheet.
  private func perform(_ command: TableCommand, table id: TableID, _ sheet: SheetSnapshot) {
    switch command {
      case .show:
        guard let area = sheet.tables.first(where: { $0.id == id })?.source.area else {
          return
        }
        self.cellInput.selections[sheet.id] = GridSelection(StyleArea(area))
        self.inspectorTab = .table
        #if os(macOS)
        self.assetID = nil
        self.showsInspector = true
        #else
        self.panel = .format
        #endif
      case .open:
        self.openTable(id, sheet: sheet.id)
      case .setType(let type, let column):
        self.attempt {
          try self.model.setType(type, ofColumn: column, table: id, sheet: sheet.id)
        }
      case .check:
        Task {
          try? await self.model.checkTable(id)
        }
      case .resize(let area):
        self.attempt {
          try self.model.setArea(area, ofTable: id, sheet: sheet.id)
        }
      case .remove:
        self.attempt {
          try self.model.removeTable(id, ofSheet: sheet.id)
        }
    }
  }

  /// The active view if the inspector shows its definition
  private var editedView: SheetView? {
    return self.inspectorTab == .view ? self.sheet.flatMap {
      self.model.activeView(ofSheet: $0.id)
    } : nil
  }

  /// Shows the visible sheet through one of its views, or all rows.
  private func show(_ view: ViewID?, ofSheet id: SheetID) {
    if let view, self.model.programViews(ofSheet: id).contains(where: { $0.id == view }) {
      // It is no part of the workbook that the sidebar or the inspector could show
      self.attempt {
        try self.model.showView(view, ofSheet: id)
      }
    } else {
      self.show(view.map { .view($0, id) } ?? .sheet(id))
    }
  }

  private func perform(_ command: ViewMenu.Command, sheet id: SheetID) {
    guard self.commit() else {
      return
    }
    let view = self.model.activeView(ofSheet: id)
    switch command {
      case .add:
        self.addView(toSheet: id)
      case .edit:
        self.editView()
      case .duplicate:
        self.attempt {
          if let view, let copy = try self.model.duplicate(.view(view.id, id)) {
            self.show(copy)
          }
        }
      case .delete:
        self.attempt {
          if let view {
            try self.model.removeView(view.id, ofSheet: id)
          }
        }
    }
  }

  /// Performs a command of the menu that filters rows by the value of a cell.
  private func perform(_ command: FilterMenu.Command, sheet id: SheetID) {
    guard self.commit() else {
      return
    }
    switch command {
      case .show(let pos), .hide(let pos):
        var hides = false
        if case .hide = command {
          hides = true
        }
        self.perform {
          try await self.model.filterRows(byValueAt: pos, hides: hides, ofSheet: id)
        }
      case .choose(let column):
        self.attempt {
          try self.model.enableFilter(ofColumn: column, sheet: id)
          self.filteredColumn = column
        }
    }
  }

  private var showsSheet: Bool {
    return self.item?.isSheet ?? false
  }

  /// Shows a sheet with the view that is active there, which can also be one of a program.
  private func showSheet(_ id: SheetID) {
    self.show(self.sheetItem(id), keepsView: true)
  }

  /// Shows cells and selects them.
  private func select(_ selection: GridSelection, ofSheet id: SheetID) {
    let isHidden = self.model.activeViews[id]?.hiddenRows.contains(selection.active.row) ?? false
    let item = isHidden ? .sheet(id) : self.sheetItem(id)
    if isHidden || self.item != item {
      self.show(item, keepsView: !isHidden)
    }
    // The grid scrolls to a new selection only if it is visible already
    Task {
      self.cellInput.selections[id] = selection
      self.jumps += 1
      self.requestFocus(.grid)
    }
  }

  private func show(_ item: WorkbookItem, keepsView: Bool = false) {
    let current = self.item
    self.filteredColumn = nil
    if let sheet = item.shownSheet, !keepsView {
      do {
        try self.model.showView(item.viewID, ofSheet: sheet)
      } catch {
        self.error = error.localizedDescription
        return
      }
    }
    #if os(macOS)
    self.assetID = item.assetID
    #endif
    self.navigation.open(item, from: current)
    #if os(macOS)
    self.consoleFollows(item)
    #endif
  }

  #if os(macOS)
  /// The console switches to the sheet of what is opened, also if the user has chosen another one.
  private func consoleFollows(_ item: WorkbookItem?) {
    if item?.sheet != nil {
      self.consoleInput.sheet = nil
    }
  }

  /// The identity of the selected asset. Text opens in the main view. With other assets, the main
  /// view stays as it is.
  private var selectedAsset: Binding<String?> {
    return Binding {
      self.assetID
    } set: { id in
      self.assetID = id
      if let id, self.item != .asset(id),
         let name = self.model.workbook.assets.node(id)?.entry?.name,
         self.model.text(ofAsset: name) != nil, self.commit(takesFocus: false) {
        self.navigation.open(.asset(id), from: self.item)
      }
    }
  }

  /// Shows what the user has selected in the sidebar. With the arrow keys, the focus stays there.
  private func open(_ item: WorkbookItem, isClick: Bool) {
    if item.isSheet, isClick, self.isInserting {
      self.showForInserting(item)
      return
    }
    guard self.commit() else {
      return
    }
    self.show(item)
    if item.viewID != nil {
      self.inspectorTab = .view
    }
    if item.isSheet && isClick {
      self.requestFocus(.grid)
    } else if case .table(let id, _) = item, isClick,
              self.model.tableState(id).content != nil {
      self.requestFocus(.table)
    } else {
      self.requestFocus(.sidebar)
    }
  }

  private var canGoBack: Bool {
    return self.navigation.canGoBack(from: self.item, in: self.model.workbook)
  }

  private var canGoForward: Bool {
    return self.navigation.canGoForward(from: self.item, in: self.model.workbook)
  }

  private func goBack() {
    if self.commit() {
      self.navigation.goBack(from: self.item, in: self.model.workbook)
      self.showNavigationView()
      self.assetID = self.item?.assetID
      self.consoleFollows(self.item)
    }
  }

  private func goForward() {
    if self.commit() {
      self.navigation.goForward(from: self.item, in: self.model.workbook)
      self.showNavigationView()
      self.assetID = self.item?.assetID
      self.consoleFollows(self.item)
    }
  }

  /// Shows a sheet as it was visible then, with the same view or all rows.
  private func showNavigationView() {
    if let item = self.navigation.item, let sheet = item.shownSheet {
      try? self.model.showView(item.viewID, ofSheet: sheet)
    }
  }
  #endif

  // MARK: - Commands

  private var failureTitle: String {
    if let command = self.model.commandError?.command {
      return String(localized: "The command “\(command)” has failed.")
    }
    if let asset = self.model.commandError?.asset {
      return String(localized: "The latest changes of “\(asset)” are missing.")
    }
    return String(localized: "A change handler has failed.")
  }

  @ViewBuilder
  private var runButton: some View {
    if self.model.activity == .idle || self.model.activity == .loading {
      Button("Run Programs", systemImage: "play") {
        self.run()
      }
      #if os(iOS)
      // On macOS, it belongs to the menu bar
      .keyboardShortcut("r")
      #endif
      .disabled(!self.model.isTrusted || self.model.activity == .loading || self.isTypingFormula)
      .help("Run the programs of the workbook and compute all formulas")
    } else {
      Button("Stop", systemImage: "stop") {
        self.model.stop()
      }
      #if os(iOS)
      .keyboardShortcut(".")
      #endif
      .disabled(self.model.isStopping)
      .help("Stop the evaluation")
    }
  }

  private func run() {
    guard self.commit() else {
      return
    }
    self.perform {
      try self.commitEditors()
      try await self.model.runPrograms()
    }
  }

  /// Puts what was typed into programs, text files and definitions of tables into the document.
  private func commitEditors() throws {
    try self.programDraft.commit(to: self.model)
    #if os(macOS)
    try self.assetDraft.commit(to: self.model)
    #endif
    self.tableEdits.commit()
  }

  private func run(_ command: WorkbookCommand) {
    guard self.commit(), let sheet = self.sheet else {
      return
    }
    self.perform {
      try self.commitEditors()
      try await self.model.runCommand(command, sheet: sheet.id)
    }
  }

  /// Runs what the button in a cell stands for.
  private func pressButton(at pos: CellPosition, sheet id: SheetID) {
    guard self.commit() else {
      return
    }
    if self.focus != .grid || self.cellInput.isFormulaActive {
      self.requestFocus(.grid)
    }
    self.perform {
      try self.commitEditors()
      try await self.model.pressButton(at: pos, sheet: id)
    }
  }

  /// Changes the checkbox in a cell, and selects the cell.
  private func toggleCheckbox(at pos: CellPosition, _ sheet: SheetSnapshot) {
    guard self.commit() else {
      return
    }
    self.cellInput.selections[sheet.id] = GridSelection(pos)
    if self.focus != .grid || self.cellInput.isFormulaActive {
      self.requestFocus(.grid)
    }
    self.toggleCheckboxes(sheet)
  }

  /// Changes the checkboxes in the selected cells.
  private func toggleCheckboxes(_ sheet: SheetSnapshot) {
    self.attempt {
      try self.model.toggleCheckboxes(in: self.selection(sheet), sheet: sheet.id)
    }
  }

  /// The names of the commands that a button in a sheet can run
  private func commandNames(forSheet id: SheetID) -> [String] {
    var names: [String] = []
    for command in self.model.commands where command.sheet == nil || command.sheet == id {
      if !names.contains(command.name) {
        names.append(command.name)
      }
    }
    return names
  }

  /// The commands of the workbook, followed by those of the selected sheet
  private var commandMenu: some View {
    let commands = self.model.commands
    let shared = commands.filter { $0.sheet == nil }
    let own = commands.filter { $0.sheet != nil && $0.sheet == self.sheet?.id }
    return Menu("Commands", systemImage: "command") {
      self.buttons(shared)
      if !shared.isEmpty && !own.isEmpty {
        Divider()
      }
      self.buttons(own)
    }
    .disabled(!self.canChange || shared.isEmpty && own.isEmpty || self.model.isWriting)
    .help("Run a command that the programs of the workbook have defined")
  }

  private func buttons(_ commands: [WorkbookCommand]) -> some View {
    ForEach(commands, id: \.self) { command in
      Button {
        self.run(command)
      } label: {
        Text(verbatim: command.name)
      }
    }
  }

  // MARK: - Panels

  #if os(iOS)
  private func toggle(_ title: LocalizedStringKey,
                      systemImage: String,
                      _ panel: Panel) -> some View {
    Toggle(title, systemImage: systemImage, isOn: Binding {
      self.panel == panel
    } set: { shows in
      self.commitText()
      self.panel = shows ? panel : nil
    })
    // The other panels stand for the sidebar of the Mac
    .disabled(self.isTypingFormula && panel != .format && self.panel != panel)
  }

  /// There is no space for a panel at the side
  private var isCompact: Bool {
    return self.sizeClass == .compact
  }

  @ViewBuilder
  private func panelView(_ panel: Panel?) -> some View {
    switch panel {
      case .programs:
        ProgramsView(model: self.model, draft: self.programDraft, focus: self.$focus,
                     isEditable: self.isEditable) {
          self.panel = nil
        }
        .disabled(self.isTypingFormula)
      case .tables:
        if let sheet = self.sheet {
          TablesView(model: self.model, sheet: sheet, selection: self.selection(sheet),
                     isEditable: self.isEditable, tableID: self.$tableID,
                     edits: self.tableEdits, focus: self.$focus, requestFocus: {
            if self.focus != .table {
              self.requestFocus(.table)
            }
          }) {
            self.panel = nil
          }
          .id(sheet.id)
          .disabled(self.isTypingFormula)
        } else {
          ContentUnavailableView("No Sheets", systemImage: "tablecells.fill")
        }
      case .assets:
        AssetsView(model: self.model, isEditable: self.isEditable, selectedID: self.$assetID,
                   select: { sheet, pos in
          if self.commit() {
            self.showSheet(sheet)
            self.cellInput.selections[sheet] = GridSelection(pos)
            if self.isCompact {
              self.panel = nil
            }
          }
        }, close: {
          self.panel = nil
        }, addTable: { name in
          if self.commit(), let sheet = self.target(nil) {
            self.addTable(fromAsset: name, sheet)
          }
        }, commit: {
          _ = self.commit(takesFocus: false)
        }, focus: self.$focus)
        .disabled(self.isTypingFormula)
      case .format:
        if let sheet = self.sheet {
          let hasView = self.model.activeView(ofSheet: sheet.id) != nil
          let hasTabs = hasView || self.activeTable != nil
          VStack(spacing: 0) {
            if hasTabs {
              HStack {
                Picker("Inspector", selection: Binding { self.shownTab } set: {
                  self.inspectorTab = $0
                }) {
                  Text("Format").tag(SheetInspectorTab.format)
                  if self.activeTable != nil {
                    Text("Table").tag(SheetInspectorTab.table)
                  }
                  if hasView {
                    Text("View").tag(SheetInspectorTab.view)
                  }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                // On an iPhone, the panel covers the toolbar
                if self.isCompact {
                  Button("Done") {
                    self.panel = nil
                  }
                }
              }
              .padding()
            }
            if let view = self.editedView {
              SheetViewEditor(model: self.model, sheet: sheet, view: view,
                              isEditable: self.canChange, select: { sheet, area in
                if self.commit() {
                  self.select(GridSelection(StyleArea(area)), ofSheet: sheet)
                  if self.isCompact {
                    self.panel = nil
                  }
                }
              }, focused: {})
                .id(view.id)
            } else if let table = self.inspectedTable {
              self.tableInspector(table, sheet: sheet.id, sheetName: sheet.name)
            } else {
              FormatView(model: self.model, sheet: sheet, selection: self.selection(sheet),
                         focus: self.$focus, isEditable: self.canChange, commit: {
                self.commit()
              }, close: {
                self.panel = nil
              }, hasTitle: !hasTabs)
            }
          }
        } else {
          ContentUnavailableView("No Sheets", systemImage: "tablecells.fill")
        }
      case nil:
        EmptyView()
    }
  }
  #endif

  private var isEditable: Bool {
    return self.documentConfiguration?.isEditable ?? true
  }

  /// Is the user typing a formula? Then everything is disabled that would have to finish it first.
  /// What stays enabled must also work if the formula is incomplete.
  private var isTypingFormula: Bool {
    return self.cellInput.isTypingFormula
  }

  /// Can the user change more than the text of the current cell now?
  private var canChange: Bool {
    return self.isEditable && !self.isTypingFormula
  }

  /// Performs a change right away, so that the sidebar never shows the old state again.
  private func attempt(_ action: () throws -> Void) {
    do {
      try action()
    } catch {
      self.error = error.localizedDescription
    }
  }

  private func perform(_ action: @escaping () async throws -> Void) {
    Task {
      do {
        try await action()
      } catch {
        self.error = error.localizedDescription
      }
    }
  }

  // MARK: - Banners

  @ViewBuilder
  private var banners: some View {
    if !self.model.isTrusted {
      Banner("This workbook contains code, which does not run until you trust it.",
             systemImage: "lock.shield") {
        Button("Review…") {
          self.reviewsCode = true
        }
      }
    }
    if let error = self.model.loadError {
      Banner("The interpreter could not be started: \(error)",
             systemImage: "exclamationmark.triangle") {}
    }
    if let failure = self.failure {
      Banner("The file was changed and can no longer be read. \(failure.localizedDescription)",
             systemImage: "exclamationmark.triangle") {}
    }
    if self.showsProblems && !self.problems.isEmpty {
      Banner("\(self.problems.map(\.description).joined(separator: "\n"))",
             systemImage: "exclamationmark.triangle") {
        Button("OK") {
          self.showsProblems = false
        }
      }
    }
  }

  // MARK: - Editing

  /// The sheet that is visible, or was before a table or a program
  private var sheet: SheetSnapshot? {
    return self.navigation.sheet.flatMap { self.model.snapshot(ofSheet: $0) } ??
      self.model.workbook.sheets.first.flatMap { self.model.snapshot(ofSheet: $0.id) }
  }

  private func selection(_ sheet: SheetSnapshot) -> GridSelection {
    let selection = self.cellInput.selections[sheet.id] ??
      GridSelection(CellPosition(column: 0, row: 0))
    return selection.clamped(to: sheet.layout).adjusted(to: sheet.layout.mergedAreas)
  }

  private func formulaBar(_ sheet: SheetSnapshot) -> some View {
    let selection = self.selection(sheet)
    let pos = selection.active
    let content = sheet.cells[pos]?.content
    let state = self.model.state(of: pos, sheet: sheet.id)
    // Hash tables or long lists, for example, cannot be edited as text, but replaced
    let isPrompt = content != nil && self.model.input(at: pos, sheet: sheet.id) == nil
    let prompt = isPrompt ? String((state?.text ?? "").prefix(WorkbookView.maxPromptLength)) : ""
    return HStack {
      #if os(macOS)
      PositionField(name: self.positionName(selection, sheet), focus: self.$focus, jump: {
        self.jump(to: $0)
      }, cancel: {
        self.requestFocus(.grid)
      })
      .disabled(self.isTypingFormula)
      #else
      Text(verbatim: self.positionName(GridSelection(pos), sheet))
        .font(.callout.monospaced())
        .tracking(self.positionTracking)
        .foregroundStyle(.secondary)
        .frame(minWidth: 44, alignment: .leading)
      #endif
      self.formulaField(prompt: prompt)
      if self.showsHandler {
        ProgressView()
          .controlSize(.small)
          .help("A change handler is running. What you enter now is put into the sheet afterwards.")
          .accessibilityLabel("A change handler is running")
      }
      #if os(iOS)
      // There may be no keyboard with a Delete key
      if self.cellInput.draft == nil && !selection.isSingleCell && self.isEditable {
        FieldButton("Clear Cells", systemImage: "delete.left") {
          self.clear(sheet)
        }
      }
      #endif
      if self.cellInput.draft != nil {
        FieldButton("Cancel", systemImage: "xmark") {
          self.cancel()
        }
        .help("Keep the old content of the cell")
        FieldButton("Enter", systemImage: "checkmark", isProminent: true) {
          let target = self.cellInput.target
          if self.commit() {
            self.showSheet(of: target)
            self.requestFocus(.grid)
          }
        }
        .help("Put the text into the cell")
      }
    }
    .padding(8)
    .task(id: self.model.isRunningHandler) {
      self.showsHandler = false
      if self.model.isRunningHandler {
        // Most handlers end at once
        try? await Task.sleep(for: .milliseconds(300))
        self.showsHandler = !Task.isCancelled
      }
    }
  }

  /// The name of the selected cells, or of the edited cell if it belongs to another sheet
  private func positionName(_ selection: GridSelection, _ sheet: SheetSnapshot) -> String {
    if let target = self.cellInput.target, target.sheet != sheet.id,
       let other = self.model.workbook[sheet: target.sheet] {
      return CodeName.identifier(other.name) + "." + target.position.description
    }
    return selection.name
  }

  /// The error of the selected cell, or of what is typed into it. It is below the grid, so that
  /// the cells do not move when it appears.
  @ViewBuilder
  private func message(_ sheet: SheetSnapshot) -> some View {
    let state = self.model.state(of: self.selection(sheet).active, sheet: sheet.id)
    if let error = self.cellInput.error ?? state?.error {
      Divider()
      Text(verbatim: error)
        .font(.caption)
        .foregroundStyle(.red)
        .lineLimit(3)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
    }
  }

  /// The content of the cell, or what the user is typing
  private var input: String {
    return self.cellInput.draft ?? self.sheet.flatMap {
      self.model.input(at: self.selection($0).active, sheet: $0.id)
    } ?? ""
  }

  private func type(_ text: String) {
    guard let sheet = self.sheet else {
      return
    }
    if self.cellInput.isBrowsing {
      // The first key replaces the content of the cell
      self.cellInput.isReplacing = true
      self.cellInput.isBrowsing = false
    }
    self.cellInput.type(text, into: self.target(sheet))
  }

  private func target(_ sheet: SheetSnapshot) -> CellInput.Target {
    return CellInput.Target(sheet: sheet.id, position: self.selection(sheet).active)
  }

  /// What the grid shows on top of the cell that is being edited; nil if there is none
  private func editor(_ sheet: SheetSnapshot) -> CellEditor? {
    let input = self.cellInput
    let target = input.target ?? self.target(sheet)
    guard target.sheet == sheet.id,
          input.draft != nil || input.isFormulaActive && !input.isBrowsing && self.isEditable else {
      return nil
    }
    #if os(macOS)
    let isField = input.isFormulaActive && input.place == .cell
    return CellEditor(position: target.position, text: self.input, references: self.references,
                      field: isField ? { look in
      self.cellField(.cell, look)
    } : nil, resume: input.isFormulaActive ? nil : {
      self.cellInput.place = .cell
      self.requestFocus(.formula)
    })
    #else
    return CellEditor(position: target.position, text: self.input, references: self.references)
    #endif
  }

  // MARK: - References

  /// The formula that the user is typing or has opened; nil if there is none
  private var formula: FormulaText? {
    let input = self.cellInput
    guard input.draft != nil || input.isFormulaActive && !input.isBrowsing && self.isEditable,
          let target = self.inputTarget, let sheet = self.model.workbook[sheet: target.sheet] else {
      return nil
    }
    return FormulaText(self.input, sheet: sheet.name)
  }

  /// The cell to which the text in the formula bar belongs
  private var inputTarget: CellInput.Target? {
    return self.cellInput.target ?? self.sheet.map { self.target($0) }
  }

  private var references: [FormulaText.Reference] {
    return self.formula?.references ?? []
  }

  /// Does choosing cells insert a reference into what the user is typing?
  private var isInserting: Bool {
    return self.formula.map { self.cellInput.acceptsReference($0) } ?? false
  }

  /// Do the arrow keys choose the cells of a reference?
  private var arrowsChooseCells: Bool {
    return self.cellInput.choosesCells && self.isInserting
  }

  /// What the grid shows of the formula that the user is typing
  private func formulaSelection(_ sheet: SheetSnapshot) -> FormulaSelection? {
    guard let formula = self.formula, let target = self.inputTarget else {
      return nil
    }
    let areas = formula.references.filter {
      ($0.sheet == nil ? target.sheet == sheet.id : $0.sheet == sheet.name) &&
        sheet.layout.contains($0.area)
    }.map { FormulaSelection.Area(area: $0.area, color: $0.color) }
    let inserted = self.cellInput.inserted.flatMap { $0.sheet == sheet.id ? $0.selection : nil }
    return FormulaSelection(areas: areas, isInserting: self.cellInput.acceptsReference(formula),
                            inserted: inserted)
  }

  /// Inserts a reference to cells of the visible sheet. Returns false if there is no place for it.
  private func insertReference(to selection: GridSelection, _ sheet: SheetSnapshot) -> Bool {
    guard let formula = self.formula, let target = self.inputTarget,
          self.cellInput.acceptsReference(formula) else {
      return false
    }
    let selection = selection.clamped(to: sheet.layout).adjusted(to: sheet.layout.mergedAreas)
    let isOwnCell = target.sheet == sheet.id && selection.isSingleCell &&
      selection.active == target.position
    // A formula cannot refer to its own cell, and nothing refers to the whole sheet
    if !isOwnCell, let name = FormulaText.name(
         of: selection, sheet: target.sheet == sheet.id ? nil : sheet.name,
         syntax: formula.syntax) {
      _ = self.cellInput.insert(name, to: selection, of: sheet.id, into: formula, for: target)
    }
    if !self.cellInput.isFormulaActive {
      // The click has taken the focus away
      self.requestFocus(.formula)
    }
    return true
  }

  /// Handles an arrow key while the user is typing. Returns false if it moves the cursor.
  private func handleArrow(_ columns: Int, _ rows: Int, extends: Bool) -> Bool {
    if self.cellInput.arrowsEndInput && !extends {
      _ = self.commitAndMove(columns, rows)
      return true
    }
    guard self.arrowsChooseCells, let sheet = self.sheet else {
      return false
    }
    let inserted = self.cellInput.inserted
    let start = inserted?.sheet == sheet.id ? inserted?.selection : nil
    let selection = start ?? GridSelection(self.selection(sheet).active)
      .adjusted(to: sheet.layout.mergedAreas)
    _ = self.insertReference(to: extends ?
      selection.extended(columns, rows, in: sheet.layout.mergedAreas,
                         skippingHiddenOf: sheet.layout) :
      selection.moved(columns, rows, skippingHiddenOf: sheet.layout), sheet)
    return true
  }

  private func toggleDollars() {
    if let formula = self.formula, let target = self.inputTarget {
      self.cellInput.toggleDollars(in: formula, for: target)
    }
  }

  /// Shows another sheet, so that the user can choose its cells for the formula.
  private func showForInserting(_ item: WorkbookItem) {
    self.keepFormula()
    // The field in the cell disappears with its sheet
    self.cellInput.place = .bar
    self.show(item)
    self.requestFocus(.formula)
    // The sidebar can get the focus when the grid of the other sheet disappears
    self.focusRequest = (.formula, .now)
  }

  /// Keeps a formula that was opened but not changed when its text field disappears.
  private func keepFormula() {
    if let target = self.inputTarget {
      self.cellInput.keep(self.input, of: target)
    }
  }

  /// Asks for the name of a new sheet. A formula into which a reference fits stays open, so that
  /// the user can choose cells of the new sheet, and so does one that is not valid.
  private func addSheet() {
    if self.isInserting {
      self.keepFormula()
    } else {
      _ = self.commit(takesFocus: false, showsError: !self.isTypingFormula)
    }
    self.sheetName = ""
    self.namesSheet = true
  }

  /// Shows the sheet of the edited cell again after the input has ended.
  private func showSheet(of target: CellInput.Target?) {
    guard let target, target.sheet != self.sheet?.id,
          self.model.workbook[sheet: target.sheet] != nil else {
      return
    }
    self.showSheet(target.sheet)
    // The grid does not exist yet
    Task {
      self.requestFocus(.grid)
    }
  }

  /// What the formula bar shows if the content cannot be edited as text
  @ViewBuilder
  private func prompt(_ text: String) -> some View {
    if self.input.isEmpty {
      Text(verbatim: text)
        .foregroundStyle(.tertiary)
        .lineLimit(1)
        .padding(.horizontal, 10)
    }
  }

  #if os(iOS)
  /// Is the cursor behind a reference of a CS formula that was inserted a moment ago?
  private var isAfterReference: Bool {
    let input = self.cellInput
    return input.draft?.hasPrefix("=") ?? false &&
      input.inserted?.range.upperBound == input.cursor.location
  }

  private func formulaField(prompt: String) -> some View {
    ExpandingField(isFocused: self.cellInput.isFormulaActive) {
      FormulaTextView(text: { self.input }, isActive: self.$cellInput.isFormulaActive,
                      isEditable: self.isEditable,
                      isExpanded: self.cellInput.isFormulaActive && !self.cellInput.isBrowsing,
                      isBrowsing: { self.cellInput.isBrowsing },
                      arrowsEndInput: { self.cellInput.arrowsEndInput },
                      arrowsChooseCells: { self.arrowsChooseCells },
                      cursor: { self.cellInput.cursor },
                      cursorMoved: { self.cellInput.moveCursor(to: $0, afterTyping: $1) },
                      isAfterReference: { self.isAfterReference },
                      references: { self.references },
                      choose: { _ = self.handleArrow($0, $1, extends: $2) },
                      toggleDollars: { self.toggleDollars() },
                      toggleArrows: { self.cellInput.toggleArrows() },
                      change: { self.type($0) },
                      commit: { self.commitAndMove($0, $1) },
                      move: { self.move($0, $1) },
                      cancel: { self.cancel() })
        .background(alignment: .leading) {
          self.prompt(prompt)
        }
    }
  }
  #else
  private func formulaField(prompt: String) -> some View {
    let isActive = self.cellInput.isFormulaActive && self.cellInput.place == .bar
    return ExpandingField(isFocused: isActive) {
      self.cellField(.bar, .bar)
        .background(alignment: .leading) {
          self.prompt(prompt)
        }
    }
  }

  private func cellField(_ place: CellInput.Place, _ look: CellTextField.Look) -> CellTextField {
    return CellTextField(input: self.cellInput, place: place, isEditable: self.isEditable,
                         look: look, actions: CellTextField.Actions(
      text: { self.input },
      change: { text in
        if text != self.input {
          self.type(text)
        }
      },
      commit: { columns, rows in
        _ = self.commitAndMove(columns, rows)
      },
      cancel: { self.cancel() },
      arrow: { columns, rows, extends in
        self.handleArrow(columns, rows, extends: extends)
      },
      toggleDollars: { self.toggleDollars() },
      references: { self.references },
      began: {
        self.focusRequest = nil
        // The inspector belongs to what has the focus
        self.assetID = self.item?.assetID
      },
      ended: {
        Task {
          self.fieldEnded()
        }
      }))
  }

  /// What was typed must not stay without a field that has the focus, unless the user has gone to
  /// something else.
  private func fieldEnded() {
    if self.cellInput.draft != nil && !self.cellInput.isFormulaActive && self.focus == nil &&
        !self.isPresenting, let window = NSApp.keyWindow, window.firstResponder === window {
      self.cellInput.place = .bar
      self.requestFocus(.formula)
    }
  }
  #endif

  /// Finishes the input before something that has nothing to do with it. A formula stays open.
  private func commitText() {
    if !self.isTypingFormula {
      _ = self.commit(takesFocus: false)
    }
  }

  /// Finishes the input for the console. A formula that is not valid stays open without an error,
  /// and the user can continue with it later.
  private func commitForConsole() {
    _ = self.commit(takesFocus: false, showsError: !self.isTypingFormula)
  }

  /// Puts what was typed into the cell. Returns false if it is not valid; it then remains in
  /// the formula bar.
  private func commit(takesFocus: Bool = true, showsError: Bool = true) -> Bool {
    guard let draft = self.cellInput.draft, let target = self.cellInput.target else {
      return true
    }
    guard self.model.workbook[sheet: target.sheet] != nil else {
      // The sheet was deleted in the meantime
      self.endEditing()
      return true
    }
    do {
      // Brackets that are missing at the end of a formula are added
      let content = FormulaText(draft, sheet: "")?.closed ?? draft
      try self.model.setCell(content, at: target.position, sheet: target.sheet)
      self.endEditing()
      return true
    } catch {
      if showsError {
        self.cellInput.error = error.localizedDescription
      }
      if takesFocus {
        if target.sheet != self.sheet?.id {
          // The cell is not visible
          self.cellInput.place = .bar
        }
        self.requestFocus(.formula)
      }
      return false
    }
  }

  /// Ends the input and selects another cell. On iOS, the formula bar keeps the focus if it has
  /// it, so that the keyboard stays.
  private func commitAndMove(_ columns: Int, _ rows: Int) -> Bool {
    let target = self.cellInput.target
    guard self.commit() else {
      return false
    }
    self.showSheet(of: target)
    self.move(columns, rows)
    #if os(iOS)
    if self.cellInput.isFormulaActive {
      self.cellInput.isReplacing = false
      self.cellInput.isBrowsing = true
      return true
    }
    #endif
    self.requestFocus(.grid)
    return true
  }

  private func cancel() {
    let target = self.cellInput.target
    self.endEditing()
    self.showSheet(of: target)
    self.requestFocus(.grid)
  }

  private func endEditing() {
    self.cellInput.reset()
  }

  // MARK: - Focus

  private func requestFocus(_ field: Field) {
    #if os(macOS)
    let mayBeOutdated = self.cellInput.isFormulaActive
    #else
    let mayBeOutdated = true
    #endif
    self.cellInput.isBrowsing = false
    self.cellInput.isFormulaActive = field == .formula
    if field == .formula {
      self.focusRequest = nil
      return
    }
    #if os(macOS)
    if field == .grid && mayBeOutdated, let grid = self.cellInput.gridView,
       let window = grid.window, window.makeFirstResponder(grid) {
      // The next key can arrive before the views are updated, and it must not get into the field
      self.focusRequest = (field, .now)
      self.focus = field
      return
    }
    #endif
    if self.focus == field && mayBeOutdated {
      // It did not notice that a text field for cells had the focus
      self.focus = nil
      Task {
        self.focus = field
      }
      return
    }
    self.focusRequest = (field, .now)
    self.focus = field
  }

  #if os(macOS)
  /// The editor for code is a view of AppKit, which has the focus without `focus` knowing it.
  private func codeFocused() {
    self.focusRequest = nil
    self.assetID = self.item?.assetID
    _ = self.commit(takesFocus: false)
  }
  #endif

  private func focusChanged() {
    #if os(macOS)
    if self.focus == .sidebar, let request = self.focusRequest, request.field == .formula,
       request.time.duration(to: .now) < .seconds(0.5) {
      self.requestFocus(.formula)
      return
    }
    if self.focus == .sidebar || self.focus == .position, let request = self.focusRequest,
       [.grid, .table, .find, .replacement].contains(request.field),
       request.time.duration(to: .now) < .seconds(0.5) {
      // They can get the focus when the grid of another sheet disappears, also one after the other
      self.focus = request.field
      return
    }
    switch self.focus {
      case .grid, .table, .formula, .position, .program, .asset, .find, .replacement:
        // The inspector belongs to what has the focus
        self.assetID = self.item?.assetID
      case .format, .sidebar, .itemName, .console, nil:
        break
    }
    #endif
    switch self.focus {
      case .sidebar where self.isTypingFormula:
        // The user can choose another sheet there. Otherwise, the user continues with the formula.
        self.requestFocus(.formula)
      case .sidebar where self.isInserting:
        break
      case .console:
        self.commitForConsole()
      case .program, .format, .itemName, .position, .sidebar, .asset, .find, .replacement:
        _ = self.commit(takesFocus: false)
      case .grid, .table, .formula:
        break
      case nil:
        if self.cellInput.isFormulaActive {
          return
        }
        #if os(macOS)
        if self.cellInput.draft != nil && !self.isPresenting {
          self.requestFocus(.formula)
          return
        }
        if NSApp.keyWindow?.firstResponder is CodeTextView {
          // The user has clicked into the editor for code
          self.focusRequest = nil
          return
        }
        #endif
        if let request = self.focusRequest, request.time.duration(to: .now) < .seconds(0.5) {
          // The focus gets lost if the old field gives it up after the new one got it
          self.focusRequest = nil
          self.focus = request.field
        }
    }
  }

  /// Does something cover the workbook that needs the focus?
  private var isPresenting: Bool {
    #if os(macOS)
    // Dialogs of the panels
    if let window = NSApp.keyWindow, window.isSheet || window.attachedSheet != nil {
      return true
    }
    #endif
    return self.namesSheet || self.insertsButton || self.addition != nil ||
      self.filteredColumn != nil ||
      self.sorting != nil || self.editedTable != nil || self.reviewsCode || self.error != nil ||
      self.merge != nil || self.model.commandError != nil
  }

  private func move(with key: KeyEquivalent, extends: Bool) {
    switch key {
      case .upArrow:
        self.move(0, -1, extends: extends)
      case .downArrow:
        self.move(0, 1, extends: extends)
      case .leftArrow:
        self.move(-1, 0, extends: extends)
      case .rightArrow:
        self.move(1, 0, extends: extends)
      default:
        break
    }
  }

  /// Selects another cell, or moves the end of the selection.
  private func move(_ columns: Int, _ rows: Int, extends: Bool = false) {
    guard let sheet = self.sheet else {
      return
    }
    let selection = self.selection(sheet)
    self.cellInput.selections[sheet.id] =
      extends ? selection.extended(columns, rows, in: sheet.layout.mergedAreas,
                                   skippingHiddenOf: sheet.layout) :
      selection.moved(columns, rows, skippingHiddenOf: sheet.layout)
  }

  private func clear(_ sheet: SheetSnapshot) {
    let selection = self.selection(sheet)
    self.perform {
      try self.model.clearCells(ofSheet: sheet.id, where: selection.contains)
    }
  }

  /// Performs an action with the selected cells, or with those in `selection`, which the user then
  /// has selected.
  private func perform(_ action: CellAction, _ selection: GridSelection? = nil) {
    guard self.commit(), let sheet = self.sheet else {
      return
    }
    if let selection {
      self.cellInput.selections[sheet.id] = selection
    }
    let area = self.selection(sheet).styleArea
    switch action {
      case .cut, .copy:
        // Not in a task, since the next key can already be the one for pasting
        do {
          let clip: CellClip
          if case .cut = action, self.isEditable {
            clip = try self.model.cutCells(in: area, ofSheet: sheet.id)
          } else {
            clip = try self.model.copyCells(in: area, ofSheet: sheet.id)
          }
          let images = !self.selection(sheet).isSingleCell ? [] :
            self.model.imageFiles(at: self.selection(sheet).active, sheet: sheet.id)
          try CellClipboard.write(clip, text: self.model.text(of: clip, sheet: sheet.id),
                                  images: images)
        } catch {
          self.error = error.localizedDescription
        }
      case .paste(let part):
        guard self.isEditable, let content = CellClipboard.read() else {
          return
        }
        self.perform {
          let pasted: StyleArea
          switch content {
            case .cells(let clip):
              pasted = try await self.model.paste(clip, part, into: area, ofSheet: sheet.id)
            case .images(let images):
              pasted = try await self.model.paste(images: images, part, into: area,
                                                  ofSheet: sheet.id)
            case .text(let text):
              pasted = try await self.model.paste(text: text, part, into: area, ofSheet: sheet.id)
          }
          // Unless the user has selected something else while a program was running
          if self.selection(sheet).styleArea == area {
            self.cellInput.selections[sheet.id] = GridSelection(pasted)
          }
        }
      case .insertImage:
        self.importsImages = self.isEditable
      case .insertButton:
        self.insertsButton = self.isEditable
      case .insertCheckboxes:
        if self.isEditable {
          self.perform {
            try await self.model.insertCheckboxes(in: area, ofSheet: sheet.id)
          }
        }
      case .convertText:
        if self.isEditable {
          self.attempt {
            try self.model.convertText(in: self.selection(sheet), sheet: sheet.id)
          }
        }
      case .clear:
        if self.isEditable {
          self.clear(sheet)
        }
      case .fill(let command):
        if self.isEditable {
          self.perform {
            try await self.model.fill(command, in: area, ofSheet: sheet.id)
          }
        }
      case .merge(let direction):
        if self.isEditable && self.selection(sheet).mergeDirections.contains(direction) {
          self.merge = self.model.lossOfMerging(area, direction, ofSheet: sheet.id)
          if self.merge == nil {
            self.perform {
              try await self.model.mergeCells(in: area, direction, ofSheet: sheet.id)
            }
          }
        }
      case .unmerge:
        if self.isEditable {
          self.perform {
            try self.model.unmergeCells(in: area, ofSheet: sheet.id)
          }
        }
      case .selectAll:
        self.cellInput.selections[sheet.id] = GridSelection(self.selection(sheet).active, .sheet)
      case .cancelCut:
        self.model.cancelCut()
      case .newTable:
        if self.isEditable {
          self.addTable(fromCellsOf: sheet)
        }
      case .table(let id, let command):
        self.perform(command, table: id, sheet)
    }
  }

  /// Inserts the images among `files` into the selected cells, or into cells below the active one
  /// if there are several.
  private func insertImages(_ files: @escaping () async throws -> [ImportedFile]) {
    guard let sheet = self.sheet else {
      return
    }
    let area = self.selection(sheet).styleArea
    self.perform {
      let images = try await files().compactMap { file in
        file.data.flatMap { ImageFile($0, name: (file.path as NSString).lastPathComponent) }
      }
      guard !images.isEmpty else {
        throw WorkbookModel.ModelError.noImages
      }
      let pasted = try await self.model.paste(images: images, into: area, ofSheet: sheet.id)
      if self.selection(sheet).styleArea == area {
        self.cellInput.selections[sheet.id] = GridSelection(pasted)
      }
    }
  }

  /// Does the menu Edit apply to the cells? It is nil if it applies to the formula bar, which on
  /// iOS can be active without the grid losing the focus.
  private var cellCommands: CellCommands? {
    if self.isTypingFormula || self.cellInput.isFormulaActive && !self.cellInput.isBrowsing {
      return nil
    }
    return CellCommands(isEditable: self.isEditable) { self.perform($0) }
  }

  /// Edits the active cell. On macOS, this happens in the cell itself. If there is a draft, the
  /// user has typed it without opening the cell first.
  private func edit(_ draft: String? = nil) {
    guard self.isEditable, let sheet = self.sheet else {
      return
    }
    let target = self.target(sheet)
    if let draft {
      self.cellInput.type(draft, into: target)
      self.cellInput.isReplacing = true
    } else {
      self.cellInput.reset()
      self.cellInput.moveCursor(to: NSRange(location: self.input.utf16.count, length: 0))
    }
    #if os(macOS)
    let isHidden = sheet.layout.hiddenColumns.contains(target.position.column) ||
      sheet.layout.hiddenRows.contains(target.position.row)
    self.cellInput.place = isHidden ? .bar : .cell
    #endif
    self.requestFocus(.formula)
  }

  // MARK: - Grid

  /// Do the keys belong to the text field in a cell, or to the panel for the filter of a column?
  /// Both are inside of the grid, which gets the keys first and has to leave them to the fields.
  private var isFieldFocused: Bool {
    if self.filteredColumn != nil {
      return true
    }
    #if os(macOS)
    return NSApp.keyWindow?.firstResponder is CellTextView
    #else
    return false
    #endif
  }

  /// Will a text field get the focus with the next update of the views? Until then, the grid gets
  /// the keys.
  private var isOpening: Bool {
    return self.cellInput.isFormulaActive && !self.cellInput.isBrowsing
  }

  /// Asks how many rows or columns to add to the visible sheet.
  private func askForSize(isColumns: Bool) {
    if self.isEditable && self.showsSheet, let sheet = self.sheet {
      self.addition = SheetSizeView.Addition(sheet: sheet.id, isColumns: isColumns)
    }
  }

  /// Hides columns or rows and selects the next one, or shows them again and selects them.
  private func setHidden(_ isHidden: Bool,
                         _ kind: GridSelection.Kind,
                         _ indices: ClosedRange<Int>,
                         _ sheet: SheetSnapshot) {
    guard self.commit() else {
      return
    }
    // The other coordinate stays, so that the active cell is still a visible one
    var first = self.selection(sheet).active
    var last = first
    do {
      if kind == .columns {
        try self.model.setHidden(isHidden, columns: indices, ofSheet: sheet.id)
        let next = isHidden ? sheet.layout.visibleNeighbor(ofColumns: indices) : nil
        first.column = next ?? indices.lowerBound
        last.column = next ?? indices.upperBound
      } else {
        try self.model.setHidden(isHidden, rows: indices, ofSheet: sheet.id)
        let next = isHidden ? sheet.layout.visibleNeighbor(ofRows: indices) : nil
        first.row = next ?? indices.lowerBound
        last.row = next ?? indices.upperBound
      }
      self.cellInput.selections[sheet.id] = GridSelection(first, kind).extended(to: last)
    } catch {
      self.error = error.localizedDescription
    }
  }

  private func grid(_ sheet: SheetSnapshot) -> some View {
    SheetGrid(model: self.model, sheet: sheet, selection: self.selection(sheet),
              origins: self.scrollOrigins, jump: self.jumps, finder: self.finder,
              editor: self.editor(sheet),
              formula: self.formulaSelection(sheet), isEditable: self.isEditable,
              isTypingFormula: self.isTypingFormula, select: { selection, edits in
      if self.insertReference(to: selection, sheet) {
        return
      }
      guard self.commit() else {
        return
      }
      self.cellInput.selections[sheet.id] = selection
      if edits {
        self.edit()
      } else if self.focus != .grid || self.cellInput.isFormulaActive {
        self.requestFocus(.grid)
      }
    }, change: { item, inserted in
      guard self.commit() else {
        return
      }
      let old = self.cellInput.selections[sheet.id]
      self.perform {
        try await self.model.apply(item.change, likeIndex: item.source, toSheet: sheet.id)
        // The user can have selected something else in the meantime
        if let inserted, self.cellInput.selections[sheet.id] == old {
          self.cellInput.selections[sheet.id] = inserted
          // They can be behind the old end of the grid, which cannot scroll there yet
          self.jumps += 1
        }
      }
    }, move: { move in
      guard self.commit() else {
        return
      }
      let old = self.selection(sheet)
      self.perform {
        try await self.model.move(move, ofSheet: sheet.id)
        // The user can have selected something else in the meantime
        if self.selection(sheet) == old {
          self.cellInput.selections[sheet.id] = old.following(move)
        }
      }
    }, fill: { plan, mode in
      guard self.commit() else {
        return
      }
      let old = self.selection(sheet)
      self.perform {
        try await self.model.fill(plan, mode, ofSheet: sheet.id)
        // The user can have selected something else in the meantime
        if self.selection(sheet) == old {
          self.cellInput.selections[sheet.id] = GridSelection(StyleArea(plan.area))
        }
      }
    }, resize: { kind, sizes in
      // Not in a task, since the old sizes would be visible until it runs
      do {
        if kind == .columns {
          try self.model.setColumnWidths(sizes, ofSheet: sheet.id)
        } else {
          try self.model.setRowHeights(sizes.compactMapValues { $0 }, ofSheet: sheet.id)
        }
      } catch {
        self.error = error.localizedDescription
      }
    }, setAutomaticHeight: { isAutomatic, heights in
      do {
        try self.model.setAutomaticHeight(isAutomatic, ofRows: heights, ofSheet: sheet.id)
      } catch {
        self.error = error.localizedDescription
      }
    }, freeze: { kind, count in
      do {
        if kind == .columns {
          try self.model.setFrozenColumns(count, ofSheet: sheet.id)
        } else {
          try self.model.setFrozenRows(count, ofSheet: sheet.id)
        }
      } catch {
        self.error = error.localizedDescription
      }
    }, setHidden: { kind, indices, isHidden in
      self.setHidden(isHidden, kind, indices, sheet)
    }, add: { kind in
      if self.commit() {
        self.askForSize(isColumns: kind == .columns)
      }
    }, perform: { action, selection in
      self.perform(action, selection)
    }, sort: { command in
      guard self.commit() else {
        return
      }
      switch command {
        case .sort(let area, let column):
          self.perform {
            try await self.model.sort(area, by: [column], ofSheet: sheet.id)
          }
        case .choose(let column, let selection):
          self.sorting = SortView.Request(sheet: sheet.id, column: column, selection: selection)
      }
    }, filter: { command in
      self.perform(command, sheet: sheet.id)
    }, filteredColumn: self.$filteredColumn, press: { pos in
      self.pressButton(at: pos, sheet: sheet.id)
    }, toggle: { pos in
      self.toggleCheckbox(at: pos, sheet)
    }, drop: { providers, pos in
      if self.commit() {
        self.cellInput.selections[sheet.id] = GridSelection(pos)
        let pos = self.selection(sheet).active
        if let asset = DroppedItems.asset(providers) {
          self.perform {
            if let asset = try await asset.value?.checked(for: self.model) {
              try self.model.insertImage(ofAsset: asset.path, at: pos, sheet: sheet.id)
            }
          }
        } else {
          let files = DroppedItems.files(providers)
          self.insertImages {
            try await files.value
          }
        }
      }
    })
    .id(sheet.id)
    .focusable()
    .focusEffectDisabled()
    .focused(self.$focus, equals: .grid)
    .modifier(GridCommands(key: \.cellCommands, commands: self.cellCommands,
                           isOtherFocused: self.focus != nil && self.focus != .grid))
    .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .tab, .backTab, .return],
                phases: [.down, .repeat]) { press in
      if self.isOpening && !self.isFieldFocused && press.key == .return &&
          press.modifiers.contains(.option) {
        // A new line, as in the text field
        self.type(self.input + "\n")
        return .handled
      }
      guard !self.isFieldFocused &&
              press.modifiers.isDisjoint(with: [.command, .option, .control]) else {
        return .ignored
      }
      // The first keys after typing starts can still arrive here
      if self.cellInput.draft != nil || self.isOpening {
        switch press.key {
          case .return:
            _ = self.commitAndMove(0, 1)
          case .tab, .backTab:
            _ = self.commitAndMove(press.modifiers.contains(.shift) ? -1 : 1, 0)
          default:
            let columns = press.key == .leftArrow ? -1 : press.key == .rightArrow ? 1 : 0
            let rows = press.key == .upArrow ? -1 : press.key == .downArrow ? 1 : 0
            if !self.handleArrow(columns, rows, extends: press.modifiers.contains(.shift)) &&
                !self.isOpening {
              self.edit(self.cellInput.draft)
            }
        }
        return .handled
      }
      switch press.key {
        case .tab, .backTab:
          self.move(press.modifiers.contains(.shift) ? -1 : 1, 0)
        case .return:
          self.edit()
        default:
          self.move(with: press.key, extends: press.modifiers.contains(.shift))
      }
      return .handled
    }
    .onKeyPress(keys: [KeyEquivalent("\u{F705}")]) { _ in
      // F2
      guard self.isEditable && !self.isFieldFocused else {
        return .ignored
      }
      if self.cellInput.draft == nil {
        self.edit()
      } else {
        self.cellInput.toggleArrows()
      }
      return .handled
    }
    // The Delete key of a Mac sends U+007F, which is not `.delete`
    .onKeyPress(keys: [.delete, .deleteForward, "\u{7F}"]) { _ in
      guard self.isEditable && !self.isFieldFocused else {
        return .ignored
      }
      if self.isOpening {
        self.type(String(self.input.dropLast()))
        return .handled
      } else if let draft = self.cellInput.draft {
        self.edit(String(draft.dropLast()))
        return .handled
      }
      self.clear(sheet)
      return .handled
    }
    // This gets the keys before the handlers above, which move to another cell with Tab
    .onKeyPress(characters: .alphanumerics.union(.punctuationCharacters).union(.symbols)
      .union(.whitespaces).subtracting(["\t"])) { press in
      guard self.isEditable && !self.isFieldFocused &&
              press.modifiers.isDisjoint(with: [.command, .control]) else {
        return .ignored
      }
      if self.isOpening {
        self.type(self.input + press.characters)
        return .handled
      }
      let active = self.selection(sheet).active
      if press.characters == " " && self.cellInput.draft == nil,
         let status = self.model.buttonStatus(at: active, sheet: sheet.id) {
        if press.phase == .down && status == .ready {
          self.pressButton(at: active, sheet: sheet.id)
        }
        return .handled
      }
      if press.characters == " " && self.cellInput.draft == nil,
         self.model.checkbox(at: active, sheet: sheet.id) != nil {
        if press.phase == .down {
          self.toggleCheckboxes(sheet)
        }
        return .handled
      }
      // Typing replaces the content of the cell
      self.edit(CellContent.straightened((self.cellInput.draft ?? "") + press.characters))
      return .handled
    }
    .onKeyPress(.escape) {
      if self.isFieldFocused {
        return .ignored
      } else if self.cellInput.draft != nil || self.isOpening {
        self.cancel()
      } else if self.model.cut != nil {
        self.model.cancelCut()
      } else if self.finder.isActive {
        self.closeFindBar()
      } else {
        return .ignored
      }
      return .handled
    }
    .onAppear {
      // With the arrow keys, the user can go through the sidebar, and in the find bar through the
      // matches
      if self.focus != .sidebar && self.focus != .itemName && self.focus != .find &&
          self.focus != .replacement && !self.cellInput.isFormulaActive {
        self.focus = .grid
      }
    }
  }

  // MARK: - Finding and replacing

  private var findMenu: FindMenu? {
    guard self.showsSheet, self.sheet != nil else {
      return nil
    }
    return FindMenu(isEnabled: !self.isTypingFormula, isEditable: self.isEditable) {
      self.perform($0)
    }
  }

  private func findBar(_ sheet: SheetSnapshot) -> some View {
    let query = self.finder.query(sheet: sheet.id)
    return FindBar(model: self.model, finder: self.finder, sheet: sheet.id,
                   selection: self.selection(sheet), focus: self.$focus,
                   isEditable: self.isEditable) { action in
      switch action {
        case .next:
          self.finder.recordSearch()
          self.showMatch(isForward: true)
        case .previous:
          self.finder.recordSearch()
          self.showMatch(isForward: false)
        case .replace:
          self.replaceMatch()
        case .replaceAll:
          self.replaceAll()
        case .close:
          self.closeFindBar()
      }
    }
    .disabled(self.isTypingFormula)
    .onChange(of: FindTrigger(query, self.model), initial: true) {
      self.finder.update(query, self.model) {
        self.showMatch(includesCell: true)
      }
    }
  }

  /// When to search again: also if the workbook, the results of formulas or the active views
  /// change
  private struct FindTrigger: Equatable {
    let query: CellFinder.Query
    let version: Int
    let stateVersion: Int
    let viewVersion: Int

    init(_ query: CellFinder.Query, _ model: WorkbookModel) {
      self.query = query
      // The versions are not observed, but what they count
      _ = model.workbook
      _ = model.states
      _ = model.activeViews
      self.version = model.version
      self.stateVersion = model.stateVersion
      self.viewVersion = model.viewVersion
    }
  }

  private func perform(_ action: FindAction) {
    guard !self.isTypingFormula, self.commit(), self.showsSheet, let sheet = self.sheet else {
      return
    }
    switch action {
      case .find:
        self.openFindBar()
      case .replace:
        self.finder.showsReplace = true
        self.openFindBar()
      case .next, .previous:
        if self.finder.isActive {
          self.finder.recordSearch()
          self.showMatch(isForward: action == .next)
        } else {
          self.openFindBar(showsMatch: true)
        }
      case .useSelection:
        let pos = self.selection(sheet).active
        let content = sheet.cells[pos]?.content
        if case .value(let value, _) = content, let text = value.string {
          self.finder.text = text
        } else {
          self.finder.text = self.model.input(at: pos, sheet: sheet.id) ??
            self.model.state(of: pos, sheet: sheet.id)?.text ?? ""
        }
        if self.finder.options.kind == .regularExpression {
          self.finder.options.kind = .contains
        }
        if case .formula = content {
          self.finder.options.includesFormulas = true
        }
        self.openFindBar(showsMatch: true)
    }
  }

  /// Opens the bar with the text of the last time. If `showsMatch` is true, the first match gets
  /// selected.
  private func openFindBar(showsMatch: Bool = false) {
    if self.finder.isActive {
      self.focusFindBar(.find)
      return
    }
    self.finder.open(showsMatch: showsMatch)
    // The field exists only after the next update of the views
    Task {
      self.focusFindBar(.find)
    }
  }

  private func closeFindBar() {
    if self.commit() {
      self.finder.recordSearch()
      self.finder.close()
      self.requestFocus(.grid)
    }
  }

  private func focusFindBar(_ field: Field) {
    let isOutdated = self.cellInput.isFormulaActive
    self.cellInput.isBrowsing = false
    self.cellInput.isFormulaActive = false
    if self.focus == field && !isOutdated {
      #if os(macOS)
      // The user can type another text at once, as after opening the bar
      NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
      #endif
      return
    }
    self.focusRequest = (field, .now)
    if self.focus == field {
      // It did not notice that a text field for cells had the focus
      self.focus = nil
      Task {
        self.focus = field
      }
    } else {
      self.focus = field
    }
  }

  /// Selects the next or the previous match. The find bar keeps the focus.
  private func showMatch(isForward: Bool = true, includesCell: Bool = false) {
    guard let sheet = self.sheet else {
      return
    }
    if !includesCell {
      self.finder.message = nil
    }
    if let match = self.finder.match(after: self.selection(sheet).active, sheet: sheet.id,
                                     sheets: self.model.workbook.sheets.map(\.id),
                                     isForward: isForward, includesCell: includesCell) {
      self.show(match)
    } else if !includesCell {
      #if os(macOS)
      NSSound.beep()
      #endif
    }
  }

  private func show(_ match: CellSearch.Match) {
    guard self.commit(), self.model.workbook[sheet: match.sheet] != nil else {
      return
    }
    let selection = GridSelection(match.position)
    if self.item == self.sheetItem(match.sheet) {
      self.cellInput.selections[match.sheet] = selection
      self.jumps += 1
      return
    }
    let staysInBar = self.focus == .find || self.focus == .replacement
    if staysInBar, let field = self.focus {
      // The sidebar can get the focus when the grid of the other sheet disappears
      self.focusRequest = (field, .now)
    }
    self.showSheet(match.sheet)
    // The grid scrolls to a new selection only if it is visible already
    Task {
      self.cellInput.selections[match.sheet] = selection
      self.jumps += 1
      if !staysInBar {
        self.requestFocus(.grid)
      }
    }
  }

  /// Replaces what was found in the selected cell, and selects the next match.
  private func replaceMatch() {
    guard let sheet = self.sheet, let search = self.finder.search,
          let index = self.finder.index(of: self.selection(sheet).active, sheet: sheet.id) else {
      return
    }
    let match = self.finder.matches[index]
    self.replace([match], search) { outcome in
      if outcome.invalidCount > 0 {
        self.finder.message = String(localized:
          "The formula would not be valid, so it stays as it is.")
      } else if outcome.count > 0, self.sheet?.id == match.sheet,
                self.sheet.map({ self.selection($0).active }) == match.position {
        // Otherwise, the user has selected something else while a program was running
        self.showMatch()
      }
    }
  }

  private func replaceAll() {
    guard let search = self.finder.search else {
      return
    }
    let result = self.finder.result
    let matches = result.matches.filter(\.canReplace)
    self.replace(matches, search) { outcome in
      self.finder.message = outcome.message(
        shownCount: result.matches.count - matches.count, hiddenCount: result.hiddenCount)
    }
  }

  private func replace(_ matches: [CellSearch.Match],
                       _ search: CellSearch,
                       completion: @escaping (WorkbookModel.ReplaceOutcome) -> Void) {
    guard self.isEditable, !self.finder.isReplacing, self.commit() else {
      return
    }
    let replacement = self.finder.replacement
    self.finder.recordReplacement()
    self.finder.isReplacing = true
    self.perform {
      defer {
        self.finder.isReplacing = false
      }
      completion(try await self.model.replace(matches, with: replacement, search))
    }
  }

  // MARK: - Tabs

  private var tabs: some View {
    let tabs = self.model.workbook.sheets.map { SheetTab(id: $0.id, name: $0.name) }
    return HStack(spacing: 0) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 4) {
          ForEach(tabs) { sheet in
            let isSelected = sheet.id == self.sheet?.id
            Button {
              if self.isInserting {
                self.showForInserting(self.sheetItem(sheet.id))
              } else if self.commit() {
                self.showSheet(sheet.id)
                #if os(macOS)
                // Otherwise, the sidebar gets the keys. The grid of the sheet does not exist yet.
                Task {
                  self.requestFocus(.grid)
                }
                #endif
              }
            } label: {
              Text(verbatim: sheet.name)
                .fontWeight(isSelected ? .semibold : .regular)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isSelected ? AnyShapeStyle(.tint.opacity(0.2)) : AnyShapeStyle(.clear),
                            in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .contextMenu {
              if self.isEditable {
                #if os(macOS)
                Button("Duplicate Sheet") {
                  self.perform(.duplicate(.sheet(sheet.id)))
                }
                .disabled(self.isTypingFormula)
                Divider()
                #endif
                Button("Delete Sheet", role: .destructive) {
                  self.model.tableDialogs.perform(
                    "Delete the sheet?", self.model.modifiedTables(ofSheet: sheet.id)) {
                    self.perform {
                      // What was typed into a cell of this sheet is no longer needed
                      self.cellInput.reset()
                      try self.model.removeSheet(sheet.id)
                    }
                  }
                }
                .disabled(self.isTypingFormula)
              }
            }
          }
        }
        .padding(.horizontal, 8)
      }
      Button("Add Sheet", systemImage: "plus") {
        self.addSheet()
      }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .padding(.horizontal, 10)
      .disabled(!self.isEditable)
      if let sheet = self.sheet {
        ViewMenu(model: self.model, sheet: sheet.id, isEditable: self.canChange, select: { view in
          if self.commit() {
            self.show(view, ofSheet: sheet.id)
          }
        }, perform: { command in
          self.perform(command, sheet: sheet.id)
        })
        .disabled(self.isTypingFormula)
        .padding(.trailing, 10)
      }
    }
    .padding(.vertical, 6)
  }

  private var newSheetName: String {
    var number = self.model.workbook.sheets.count + 1
    while self.model.workbook.sheets.contains(where: { $0.name == "Sheet\(number)" }) {
      number += 1
    }
    return "Sheet\(number)"
  }
}

extension KeyEquivalent {
  /// What a Mac sends for Tab with the Shift key
  static let backTab = KeyEquivalent("\u{19}")
}

///
/// A message above the workbook
///
private struct Banner<Actions: View>: View {
  let message: LocalizedStringKey
  let systemImage: String
  let actions: Actions

  init(_ message: LocalizedStringKey,
       systemImage: String,
       @ViewBuilder actions: () -> Actions) {
    self.message = message
    self.systemImage = systemImage
    self.actions = actions()
  }

  var body: some View {
    HStack {
      Label(self.message, systemImage: self.systemImage)
        .frame(maxWidth: .infinity, alignment: .leading)
      self.actions
    }
    .font(.callout)
    .padding(8)
    .background(.yellow.opacity(0.2))
  }
}

///
/// Shows the code of a workbook before the user decides to trust it
///
private struct CodeReview: View {
  let model: WorkbookModel
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text("""
            Programs and formulas can read, change and delete files that this app can access. \
            Trust this code only if you know who wrote it.
            """)
          ForEach(Array(self.model.code.enumerated()), id: \.offset) { _, code in
            Text(verbatim: code)
              .font(.callout.monospaced())
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(8)
              .background(.quaternary, in: .rect(cornerRadius: 6))
          }
        }
        .padding()
      }
      .navigationTitle("Code in This Workbook")
      .navigationBarBackButtonHidden()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            self.dismiss()
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Trust and Run") {
            self.model.trust()
            self.dismiss()
          }
        }
      }
    }
    #if os(macOS)
    .frame(minWidth: 520, minHeight: 400)
    #endif
  }
}

#Preview {
  WorkbookView(model: WorkbookModel(), problems: [])
}
