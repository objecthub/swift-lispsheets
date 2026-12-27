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
/// The selected cells, and what the user is typing. In contrast to `@State` variables, an object
/// has its new values at once, also while SwiftUI updates the views. The formula bar needs this
/// when keys arrive during an update.
///
@Observable
final class CellInput {
  var selections: [SheetID: GridSelection] = [:]

  /// What the user is typing into the selected cell; nil if the cell is not being edited
  var draft: String? = nil

  /// Why the draft cannot be the content of the cell
  var error: String? = nil

  /// Was the selected cell reached with Return from the formula bar? Arrow keys then move to
  /// other cells rather than within the text.
  var isBrowsing = false

  /// Does the formula bar have the focus? Only used on iOS.
  var isFormulaActive = false
}

///
/// A workbook: formula bar, the grid of the selected sheet, the tabs of the sheets, and the
/// programs, the tables or the format of the selected cells at the side
///
struct WorkbookView: View {

  /// What can have the keyboard focus
  enum Field {
    case grid
    /// Only on macOS; see `CellInput.isFormulaActive` for iOS
    case formula
    case program
    /// A text field of the format
    case format
    /// The list of the assets
    case assets
    /// The name of an asset in this list
    case assetName
  }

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

  /// How much the formula bar shows of a value that cannot be edited as text
  private static let maxPromptLength = 200

  let model: WorkbookModel
  let problems: [WorkbookBundle.BundleProblem]
  var failure: WorkbookBundle.BundleError? = nil

  @Environment(\.documentConfiguration) private var documentConfiguration
  @FocusState private var focus: Field?
  @State private var sheetID: SheetID? = nil
  @State private var cellInput = CellInput()
  #if os(macOS)
  @State private var textSelection: TextSelection? = nil
  #endif

  /// The field that got the focus last, and when
  @State private var focusRequest: (field: Field, time: ContinuousClock.Instant)? = nil

  /// Has a change handler been running for a moment?
  @State private var showsHandler = false

  @State private var error: String? = nil
  @State private var panel: Panel? = nil
  #if os(iOS)
  @Environment(\.horizontalSizeClass) private var sizeClass
  #endif
  @State private var importsImages = false
  @State private var programDraft = ProgramDraft()
  @State private var reviewsCode = false
  @State private var showsProblems = true
  @State private var namesSheet = false
  @State private var sheetName = ""

  var body: some View {
    VStack(spacing: 0) {
      self.banners
      if let sheet = self.sheet {
        self.formulaBar(sheet)
        Divider()
        self.grid(sheet)
        self.message(sheet)
      } else {
        ContentUnavailableView("No Sheets", systemImage: "tablecells",
                               description: Text("Add a sheet to enter data."))
      }
      Divider()
      self.tabs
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
    #if os(iOS)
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
        .presentationDetents(panel == .format ? [.medium, .large] : [.large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        // Otherwise, the user could not scroll without covering the cells
        .presentationContentInteraction(.scrolls)
    }
    #endif
    .onChange(of: self.focus) {
      self.focusChanged()
    }
    .focusedSceneValue(\.toggleStyle, self.isEditable && self.sheet != nil ? { property in
      if let sheet = self.sheet {
        self.perform {
          try self.model.toggleStyle(property, in: self.selection(sheet).styleArea,
                                     ofSheet: sheet.id)
        }
      }
    } : nil)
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
      }
      #endif
      ToolbarItemGroup {
        if self.model.activity == .idle || self.model.activity == .loading {
          Button("Run Programs", systemImage: "play") {
            guard self.commit() else {
              return
            }
            self.perform {
              try self.programDraft.commit(to: self.model)
              try await self.model.runPrograms()
            }
          }
          .keyboardShortcut("r")
          .disabled(!self.model.isTrusted || self.model.activity == .loading)
          .help("Run the programs of the workbook and compute all formulas")
        } else {
          Button("Stop", systemImage: "stop") {
            self.model.stop()
          }
          .keyboardShortcut(".")
          .disabled(self.model.isStopping)
          .help("Stop the evaluation")
        }
        self.commandMenu
        self.toggle("Format", systemImage: "paintbrush", .format)
          .help("Show or hide the format of the selected cells")
        self.toggle("Tables", systemImage: "tablecells.badge.ellipsis", .tables)
          .help("Show or hide the tables of the sheet")
        self.toggle("Assets", systemImage: "folder", .assets)
          .help("Show or hide the files that belong to the workbook")
        self.toggle("Programs", systemImage: "curlybraces", .programs)
          .help("Show or hide the programs of the workbook")
      }
    }
    .alert("New Sheet", isPresented: self.$namesSheet) {
      TextField("Name", text: self.$sheetName, prompt: Text(verbatim: self.newSheetName))
      Button("Cancel", role: .cancel) {}
      Button("Add") {
        self.perform {
          let name = self.sheetName.isEmpty ? self.newSheetName : self.sheetName
          self.sheetID = try self.model.addSheet(named: name)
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
    .sheet(isPresented: self.$reviewsCode) {
      CodeReview(model: self.model)
    }
  }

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
    .disabled(!self.isEditable || shared.isEmpty && own.isEmpty || self.model.isWriting)
    .help("Run a command that the programs of the workbook have defined")
  }

  private func buttons(_ commands: [WorkbookCommand]) -> some View {
    ForEach(commands, id: \.self) { command in
      Button {
        guard self.commit(), let sheet = self.sheet else {
          return
        }
        self.perform {
          try await self.model.runCommand(command, sheet: sheet.id)
        }
      } label: {
        Text(verbatim: command.name)
      }
    }
  }

  // MARK: - Panels

  private func toggle(_ title: LocalizedStringKey,
                      systemImage: String,
                      _ panel: Panel) -> some View {
    Toggle(title, systemImage: systemImage, isOn: Binding {
      self.panel == panel
    } set: { shows in
      _ = self.commit(takesFocus: false)
      self.panel = shows ? panel : nil
    })
  }

  /// There is no space for a panel at the side
  private var isCompact: Bool {
    #if os(iOS)
    return self.sizeClass == .compact
    #else
    return false
    #endif
  }

  @ViewBuilder
  private func panelView(_ panel: Panel?) -> some View {
    switch panel {
      case .programs:
        ProgramsView(model: self.model, draft: self.programDraft, focus: self.$focus,
                     isEditable: self.isEditable) {
          self.panel = nil
        }
      case .tables:
        if let sheet = self.sheet {
          TablesView(model: self.model, sheet: sheet, selection: self.selection(sheet),
                     isEditable: self.isEditable) {
            self.panel = nil
          }
          .id(sheet.id)
        } else {
          ContentUnavailableView("No Sheets", systemImage: "tablecells")
        }
      case .assets:
        AssetsView(model: self.model, isEditable: self.isEditable, select: { sheet, pos in
          if self.commit() {
            self.sheetID = sheet
            self.cellInput.selections[sheet] = GridSelection(pos)
            if self.isCompact {
              self.panel = nil
            }
          }
        }, close: {
          self.panel = nil
        }, commit: {
          _ = self.commit(takesFocus: false)
        }, focus: self.$focus)
      case .format:
        if let sheet = self.sheet {
          FormatView(model: self.model, sheet: sheet, selection: self.selection(sheet),
                     focus: self.$focus, isEditable: self.isEditable) {
            self.panel = nil
          }
        } else {
          ContentUnavailableView("No Sheets", systemImage: "tablecells")
        }
      case nil:
        EmptyView()
    }
  }

  private var isEditable: Bool {
    return self.documentConfiguration?.isEditable ?? true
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

  private var sheet: SheetSnapshot? {
    return self.sheetID.flatMap { self.model.snapshot(ofSheet: $0) } ??
      self.model.workbook.sheets.first.flatMap { self.model.snapshot(ofSheet: $0.id) }
  }

  private func selection(_ sheet: SheetSnapshot) -> GridSelection {
    return self.cellInput.selections[sheet.id] ?? GridSelection(CellPosition(column: 0, row: 0))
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
      Text(verbatim: pos.description)
        .font(.callout.monospaced())
        .foregroundStyle(.secondary)
        .frame(minWidth: 44, alignment: .leading)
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
        Button("Clear Cells", systemImage: "delete.left") {
          self.clear(sheet)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
      }
      #endif
      if self.cellInput.draft != nil {
        Button("Cancel", systemImage: "xmark.circle") {
          self.cancel()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help("Keep the old content of the cell")
        Button("Enter", systemImage: "checkmark.circle.fill") {
          if self.commit() {
            self.requestFocus(.grid)
          }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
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
    self.cellInput.draft = CellContent.straightened(text)
    self.cellInput.error = nil
    self.cellInput.isBrowsing = false
  }

  #if os(iOS)
  private func formulaField(prompt: String) -> some View {
    FormulaTextView(text: { self.input }, isActive: self.$cellInput.isFormulaActive,
                    isEditable: self.isEditable,
                    isBrowsing: { self.cellInput.isBrowsing },
                    change: { self.type($0) },
                    commit: { self.commitAndMove($0, $1) },
                    move: { self.move($0, $1) },
                    cancel: { self.cancel() })
      .background(alignment: .leading) {
        if self.input.isEmpty {
          Text(verbatim: prompt)
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .padding(.horizontal, 8)
        }
      }
      .background(.background, in: .rect(cornerRadius: 6))
      .overlay {
        RoundedRectangle(cornerRadius: 6)
          .strokeBorder(.separator)
      }
  }
  #else
  private func formulaField(prompt: String) -> some View {
    TextField("Content", text: Binding { self.input } set: { text in
      // When the field loses the focus, it can still report the text of the last cell
      if text != self.input && (self.cellInput.draft != nil || self.focus == .formula) {
        self.type(text)
      }
    }, selection: self.$textSelection, prompt: Text(verbatim: prompt))
      .labelsHidden()
      .textFieldStyle(.roundedBorder)
      .font(.body.monospaced())
      .autocorrectionDisabled()
      .focused(self.$focus, equals: .formula)
      // The document cannot be edited for a moment while it is saved, which must not take the
      // focus away
      .disabled(!self.isEditable && self.focus != .formula)
      .onSubmit {
        _ = self.commitAndMove(0, 1)
      }
      .onKeyPress(.escape) {
        self.cancel()
        return .handled
      }
  }
  #endif

  /// Puts what was typed into the cell. Returns false if it is not valid; it then remains in
  /// the formula bar.
  private func commit(takesFocus: Bool = true) -> Bool {
    guard let draft = self.cellInput.draft, let sheet = self.sheet else {
      return true
    }
    do {
      try self.model.setCell(draft, at: self.selection(sheet).active, sheet: sheet.id)
      self.endEditing()
      return true
    } catch {
      self.cellInput.error = error.localizedDescription
      if takesFocus {
        self.requestFocus(.formula)
      }
      return false
    }
  }

  /// Ends the input and selects another cell. On iOS, the formula bar keeps the focus if it has
  /// it, so that the keyboard stays.
  private func commitAndMove(_ columns: Int, _ rows: Int) -> Bool {
    guard self.commit() else {
      return false
    }
    self.move(columns, rows)
    #if os(iOS)
    if self.cellInput.isFormulaActive {
      self.cellInput.isBrowsing = true
      return true
    }
    #endif
    self.requestFocus(.grid)
    return true
  }

  private func cancel() {
    self.endEditing()
    self.requestFocus(.grid)
  }

  private func endEditing() {
    self.cellInput.draft = nil
    self.cellInput.error = nil
    #if os(macOS)
    // It refers to the text of the draft
    self.textSelection = nil
    #endif
  }

  // MARK: - Focus

  private func requestFocus(_ field: Field) {
    self.cellInput.isBrowsing = false
    #if os(iOS)
    self.cellInput.isFormulaActive = field == .formula
    if field == .formula {
      return
    }
    if self.focus == field {
      // It did not notice that the formula bar had the focus
      self.focus = nil
      Task {
        self.focus = field
      }
      return
    }
    #endif
    self.focusRequest = (field, .now)
    self.focus = field
  }

  private func focusChanged() {
    switch self.focus {
      case .formula:
        self.moveCursorToEnd()
      case .program, .format, .assets, .assetName:
        _ = self.commit(takesFocus: false)
      case .grid:
        break
      case nil:
        #if os(macOS)
        if self.cellInput.draft != nil && !self.isPresenting {
          self.focus = .formula
          return
        }
        #else
        if self.cellInput.isFormulaActive {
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
    return self.namesSheet || self.reviewsCode || self.error != nil ||
      self.model.commandError != nil
  }

  /// Otherwise, macOS selects the text, and the next key would replace the first one.
  private func moveCursorToEnd() {
    #if os(macOS)
    if let draft = self.cellInput.draft {
      self.textSelection = TextSelection(insertionPoint: draft.endIndex)
    }
    #endif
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
      extends ? selection.extended(columns, rows) : selection.moved(columns, rows)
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
          let images = area.count != 1 ? [] :
            self.model.imageFiles(at: self.selection(sheet).active, sheet: sheet.id)
          try CellClipboard.write(clip, text: self.text(of: clip, sheet), images: images)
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
      case .clear:
        if self.isEditable {
          self.clear(sheet)
        }
      case .selectAll:
        self.cellInput.selections[sheet.id] = GridSelection(self.selection(sheet).active, .sheet)
      case .cancelCut:
        self.model.cancelCut()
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

  /// Returns what other apps get when cells are copied: the text that the cells show.
  private func text(of clip: CellClip, _ sheet: SheetSnapshot) -> String {
    let settings = self.model.workbook.settings
    return clip.text { pos in
      let state = self.model.state(of: pos, sheet: sheet.id)
      if state?.value == nil {
        // The state has only the beginning of a long text
        if case .value(let value, _) = clip.sheet.cells[pos]?.content {
          return value.text
        } else if let result = clip.results[pos] {
          return result.string ?? state?.text ?? ""
        }
      }
      let style = sheet.value.effectiveStyle(at: pos, workbookStyle: settings.style)
      return state?.error != nil ? CellText.error :
        CellText(state, style: style, locale: settings.locale).text
    }
  }

  /// Does the menu Edit apply to the cells? It is nil if it applies to the formula bar, which on
  /// iOS can be active without the grid losing the focus.
  private var cellAction: ((CellAction) -> Void)? {
    if self.cellInput.isFormulaActive && !self.cellInput.isBrowsing {
      return nil
    }
    return { self.perform($0) }
  }

  private func edit(_ draft: String? = nil) {
    if self.isEditable {
      self.cellInput.draft = draft
      self.cellInput.error = nil
      self.moveCursorToEnd()
      self.requestFocus(.formula)
    }
  }

  // MARK: - Grid

  private func grid(_ sheet: SheetSnapshot) -> some View {
    SheetGrid(model: self.model, sheet: sheet, selection: self.selection(sheet),
              isEditable: self.isEditable, select: { selection, edits in
      guard self.commit() else {
        return
      }
      self.cellInput.selections[sheet.id] = selection
      if edits {
        self.edit()
      } else if self.focus != .grid || self.cellInput.isFormulaActive {
        self.requestFocus(.grid)
      }
    }, change: { change in
      guard self.commit() else {
        return
      }
      self.perform {
        try await self.model.apply(change, toSheet: sheet.id)
      }
    }, resize: { kind, sizes in
      // Not in a task, since the old sizes would be visible until it runs
      do {
        if kind == .columns {
          try self.model.setColumnWidths(sizes, ofSheet: sheet.id)
        } else {
          try self.model.setRowHeights(sizes, ofSheet: sheet.id)
        }
      } catch {
        self.error = error.localizedDescription
      }
    }, perform: { action, selection in
      self.perform(action, selection)
    }, drop: { providers, pos in
      if self.commit() {
        self.cellInput.selections[sheet.id] = GridSelection(pos)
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
    .focusedValue(\.cellAction, self.cellAction)
    .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .tab, .return],
                phases: [.down, .repeat]) { press in
      guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else {
        return .ignored
      }
      // The first keys after typing starts can still arrive here
      if let draft = self.cellInput.draft {
        switch press.key {
          case .return:
            _ = self.commitAndMove(0, 1)
          case .tab:
            _ = self.commitAndMove(press.modifiers.contains(.shift) ? -1 : 1, 0)
          default:
            self.edit(draft)
        }
        return .handled
      }
      switch press.key {
        case .tab:
          self.move(press.modifiers.contains(.shift) ? -1 : 1, 0)
        case .return:
          self.edit()
        default:
          self.move(with: press.key, extends: press.modifiers.contains(.shift))
      }
      return .handled
    }
    // The Delete key of a Mac sends U+007F, which is not `.delete`
    .onKeyPress(keys: [.delete, .deleteForward, "\u{7F}"]) { _ in
      guard self.isEditable else {
        return .ignored
      }
      if let draft = self.cellInput.draft {
        self.edit(String(draft.dropLast()))
        return .handled
      }
      self.clear(sheet)
      return .handled
    }
    .onKeyPress(characters: .alphanumerics.union(.punctuationCharacters).union(.symbols)
      .union(.whitespaces)) { press in
      guard self.isEditable && press.modifiers.isDisjoint(with: [.command, .control]) else {
        return .ignored
      }
      // Typing replaces the content of the cell
      self.edit(CellContent.straightened((self.cellInput.draft ?? "") + press.characters))
      return .handled
    }
    .onKeyPress(.escape) {
      if self.cellInput.draft != nil {
        self.cancel()
      } else if self.model.cut != nil {
        self.model.cancelCut()
      } else {
        return .ignored
      }
      return .handled
    }
    .onAppear {
      self.focus = .grid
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
              if self.commit() {
                self.sheetID = sheet.id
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
                Button("Delete Sheet", role: .destructive) {
                  self.perform {
                    // What was typed into a cell of this sheet is no longer needed
                    self.cellInput.draft = nil
                    self.cellInput.error = nil
                    try self.model.removeSheet(sheet.id)
                  }
                }
              }
            }
          }
        }
        .padding(.horizontal, 8)
      }
      Button("Add Sheet", systemImage: "plus") {
        if self.commit() {
          self.sheetName = ""
          self.namesSheet = true
        }
      }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .padding(.horizontal, 10)
      .disabled(!self.isEditable)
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
