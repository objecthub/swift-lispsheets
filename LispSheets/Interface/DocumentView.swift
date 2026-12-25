//
//  DocumentView.swift
//  LispSheets
//

import SwiftUI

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
/// A workbook: formula bar, the grid of the selected sheet, the tabs of the sheets, and the
/// programs at the side
///
struct WorkbookView: View {

  /// What can have the keyboard focus
  enum Field {
    case grid
    case formula
    case program
  }

  let model: WorkbookModel
  let problems: [WorkbookBundle.BundleProblem]
  var failure: WorkbookBundle.BundleError? = nil

  @Environment(\.documentConfiguration) private var documentConfiguration
  @FocusState private var focus: Field?
  @State private var sheetID: SheetID? = nil
  @State private var selections: [SheetID: CellPosition] = [:]

  /// What the user is typing into the selected cell; nil if the cell is not being edited
  @State private var draft: String? = nil
  @State private var textSelection: TextSelection? = nil
  @State private var inputError: String? = nil
  /// The field that got the focus last, and when
  @State private var focusRequest: (field: Field, time: ContinuousClock.Instant)? = nil

  /// Was the selected cell reached with Return from the formula bar? Arrow keys then move to
  /// other cells rather than within the text.
  @State private var isBrowsing = false
  @State private var error: String? = nil
  @State private var showsPrograms = false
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
    .inspector(isPresented: self.$showsPrograms) {
      ProgramsView(model: self.model, draft: self.programDraft, focus: self.$focus,
                   isEditable: self.isEditable) {
        self.showsPrograms = false
      }
        .inspectorColumnWidth(min: 280, ideal: 380, max: 700)
    }
    .onChange(of: self.focus) {
      self.focusChanged()
    }
    .toolbar {
      #if os(iOS)
      ToolbarItemGroup {
        Button("Undo", systemImage: "arrow.uturn.backward") {
          // It refers to the current content
          self.textSelection = nil
          self.model.undoManager?.undo()
        }
        .disabled(self.draft != nil || !(self.model.undoManager?.canUndo ?? false))
        Button("Redo", systemImage: "arrow.uturn.forward") {
          self.textSelection = nil
          self.model.undoManager?.redo()
        }
        .disabled(self.draft != nil || !(self.model.undoManager?.canRedo ?? false))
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
        Toggle("Programs", systemImage: "curlybraces", isOn: Binding {
          self.showsPrograms
        } set: { shows in
          _ = self.commit(takesFocus: false)
          self.showsPrograms = shows
        })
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
    .sheet(isPresented: self.$reviewsCode) {
      CodeReview(model: self.model)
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

  private var sheet: WorkbookSheet? {
    return self.sheetID.flatMap { self.model.workbook[sheet: $0] } ??
      self.model.workbook.sheets.first
  }

  private func selection(_ sheet: WorkbookSheet) -> CellPosition {
    return self.selections[sheet.id] ?? CellPosition(column: 0, row: 0)
  }

  private func formulaBar(_ sheet: WorkbookSheet) -> some View {
    let pos = self.selection(sheet)
    let content = sheet.cells[pos]?.content
    let state = self.model.state(of: pos, sheet: sheet.id)
    // Images and values without a literal cannot be typed, but replaced
    let prompt = content != nil && content?.input == nil ? state?.text ?? "" : ""
    return HStack {
      Text(verbatim: pos.description)
        .font(.callout.monospaced())
        .foregroundStyle(.secondary)
        .frame(minWidth: 44, alignment: .leading)
      TextField("Content", text: self.input(sheet), selection: self.$textSelection,
                prompt: Text(verbatim: prompt), axis: WorkbookView.formulaAxis)
        .lineLimit(1...4)
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .font(.body.monospaced())
        .autocorrectionDisabled()
        #if os(iOS)
        .textInputAutocapitalization(.never)
        #endif
        .focused(self.$focus, equals: .formula)
        // While a cell is edited, the field must not lose the focus
        .disabled(!self.isEditable && self.draft == nil)
        .onSubmit {
          self.commitAndMove(0, 1)
        }
        .onKeyPress(.escape) {
          self.cancel()
          return .handled
        }
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow],
                    phases: [.down, .repeat]) { press in
          guard self.isBrowsing && self.draft == nil,
                press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else {
            return .ignored
          }
          self.move(with: press.key)
          self.selectText()
          return .handled
        }
      if self.draft != nil {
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
  }

  /// The error of the selected cell, or of what is typed into it. It is below the grid, so that
  /// the cells do not move when it appears.
  @ViewBuilder
  private func message(_ sheet: WorkbookSheet) -> some View {
    let state = self.model.state(of: self.selection(sheet), sheet: sheet.id)
    if let error = self.inputError ?? state?.error {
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

  private func input(_ sheet: WorkbookSheet) -> Binding<String> {
    let current = sheet.cells[self.selection(sheet)]?.content?.input ?? ""
    return Binding {
      self.draft ?? current
    } set: { text in
      let shown = self.draft ?? current
      // When the field loses the focus, it can still report the text of the last cell
      guard text != shown, self.draft != nil || self.focus == .formula else {
        return
      }
      #if os(iOS)
      if WorkbookView.isReturn(text, after: shown) {
        self.commitAndMove(0, 1)
        return
      }
      #endif
      self.draft = CellContent.straightened(text)
      self.inputError = nil
    }
  }

  /// Puts what was typed into the cell. Returns false if it is not valid; it then remains in
  /// the formula bar.
  private func commit(takesFocus: Bool = true) -> Bool {
    guard let draft = self.draft, let sheet = self.sheet else {
      return true
    }
    do {
      try self.model.setCell(draft, at: self.selection(sheet), sheet: sheet.id)
      self.draft = nil
      // It refers to the text of the draft
      self.textSelection = nil
      return true
    } catch {
      self.inputError = error.localizedDescription
      if takesFocus {
        self.requestFocus(.formula)
      }
      return false
    }
  }

  /// On iOS, the formula bar keeps the focus, so that the keyboard stays and no key gets lost
  /// when numbers are typed quickly into the cells of a column.
  private func commitAndMove(_ columns: Int, _ rows: Int) {
    guard self.commit() else {
      return
    }
    self.move(columns, rows)
    #if os(iOS)
    if self.focus == .formula {
      self.isBrowsing = true
      self.selectText()
      return
    }
    #endif
    self.requestFocus(.grid)
  }

  private func cancel() {
    self.draft = nil
    self.textSelection = nil
    self.inputError = nil
    self.requestFocus(.grid)
  }

  #if os(iOS)
  /// In a field with several lines, Return inserts a line break. In contrast to the end of the
  /// input in a field with one line, this does not take the focus away.
  private static let formulaAxis = Axis.vertical

  /// Is the only difference between two texts that Return was typed?
  private static func isReturn(_ text: String, after old: String) -> Bool {
    // If all text was selected, the line break has replaced it
    return text == "\n" || text.count == old.count + 1 && text.indices.contains { index in
      text[index] == "\n" && text[..<index] + text[text.index(after: index)...] == old
    }
  }
  #else
  private static let formulaAxis = Axis.horizontal
  #endif

  // MARK: - Focus

  private func requestFocus(_ field: Field) {
    self.focusRequest = (field, .now)
    self.focus = field
    if field == .grid {
      self.isBrowsing = false
    }
  }

  private func focusChanged() {
    switch self.focus {
      case .formula:
        self.moveCursorToEnd()
      case .program:
        _ = self.commit(takesFocus: false)
      case .grid:
        break
      case nil:
        if self.draft != nil && !self.isPresenting {
          // Saving the document takes the focus away, for example
          self.focus = .formula
        } else if let request = self.focusRequest, request.time.duration(to: .now) < .seconds(0.5) {
          // The focus gets lost if the old field gives it up after the new one got it
          self.focusRequest = nil
          self.focus = request.field
        }
    }
  }

  /// Does something cover the workbook that needs the focus?
  private var isPresenting: Bool {
    return self.namesSheet || self.reviewsCode || self.error != nil
  }

  /// Otherwise, macOS selects the text, and the next key would replace the first one.
  private func moveCursorToEnd() {
    if let draft = self.draft {
      self.textSelection = TextSelection(insertionPoint: draft.endIndex)
    }
  }

  /// Selects the content of the cell, so that typing replaces it.
  private func selectText() {
    let text = self.sheet.flatMap { $0.cells[self.selection($0)]?.content?.input } ?? ""
    self.textSelection = TextSelection(range: text.startIndex..<text.endIndex)
  }

  private func move(with key: KeyEquivalent) {
    switch key {
      case .upArrow:
        self.move(0, -1)
      case .downArrow:
        self.move(0, 1)
      case .leftArrow:
        self.move(-1, 0)
      case .rightArrow:
        self.move(1, 0)
      default:
        break
    }
  }

  private func move(_ columns: Int, _ rows: Int) {
    guard let sheet = self.sheet else {
      return
    }
    let pos = self.selection(sheet)
    self.selections[sheet.id] =
      CellPosition(column: min(max(0, pos.column + columns), CellPosition.maxColumn),
                   row: max(0, pos.row + rows))
  }

  private func edit(_ draft: String? = nil) {
    if self.isEditable {
      self.draft = draft
      self.inputError = nil
      self.isBrowsing = false
      self.moveCursorToEnd()
      self.requestFocus(.formula)
    }
  }

  // MARK: - Grid

  private func grid(_ sheet: WorkbookSheet) -> some View {
    SheetGrid(model: self.model, sheet: sheet, selection: self.selection(sheet),
              isEditable: self.isEditable, select: { pos, edits in
      guard self.commit() else {
        return
      }
      self.selections[sheet.id] = pos
      if edits {
        self.edit()
      } else {
        self.requestFocus(.grid)
      }
    }, change: { change in
      guard self.commit() else {
        return
      }
      self.perform {
        try await self.model.apply(change, toSheet: sheet.id)
      }
    })
    .id(sheet.id)
    .focusable()
    .focusEffectDisabled()
    .focused(self.$focus, equals: .grid)
    .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .tab, .return],
                phases: [.down, .repeat]) { press in
      guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else {
        return .ignored
      }
      // The first keys after typing starts can still arrive here
      if let draft = self.draft {
        switch press.key {
          case .return:
            self.commitAndMove(0, 1)
          case .tab:
            self.commitAndMove(press.modifiers.contains(.shift) ? -1 : 1, 0)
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
          self.move(with: press.key)
      }
      return .handled
    }
    .onKeyPress(keys: [.delete, .deleteForward]) { _ in
      guard self.isEditable else {
        return .ignored
      }
      if let draft = self.draft {
        self.edit(String(draft.dropLast()))
        return .handled
      }
      self.perform {
        try self.model.setContent(nil, at: self.selection(sheet), sheet: sheet.id)
      }
      return .handled
    }
    .onKeyPress(characters: .alphanumerics.union(.punctuationCharacters).union(.symbols)
      .union(.whitespaces)) { press in
      guard self.isEditable && press.modifiers.isDisjoint(with: [.command, .control]) else {
        return .ignored
      }
      // Typing replaces the content of the cell
      self.edit(CellContent.straightened((self.draft ?? "") + press.characters))
      return .handled
    }
    .onKeyPress(.escape) {
      guard self.draft != nil else {
        return .ignored
      }
      self.cancel()
      return .handled
    }
    .onAppear {
      self.focus = .grid
    }
  }

  // MARK: - Tabs

  private var tabs: some View {
    HStack(spacing: 0) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 4) {
          ForEach(self.model.workbook.sheets) { sheet in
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
                    self.draft = nil
                    self.inputError = nil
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
