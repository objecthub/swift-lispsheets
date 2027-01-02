//
//  TableStatusBar.swift
//  LispSheets
//

import SwiftUI

///
/// Something that the user should know about a table
///
struct TableNote: Identifiable {

  enum Kind {
    case error
    case warning
    case info
    case progress
  }

  let kind: Kind
  let text: String
  /// The title of a button, and what it does
  var action: (title: LocalizedStringKey, perform: () -> Void)? = nil

  var id: String {
    return self.text
  }

  var symbol: String {
    switch self.kind {
      case .error:
        return "exclamationmark.circle"
      case .warning:
        return "exclamationmark.triangle.fill"
      case .info, .progress:
        return "info.circle"
    }
  }

  var style: AnyShapeStyle {
    switch self.kind {
      case .error:
        return AnyShapeStyle(.red)
      case .warning:
        return AnyShapeStyle(.orange)
      case .info, .progress:
        return AnyShapeStyle(.secondary)
    }
  }
}

///
/// The bar below the rows of a table. The first line has the table, its source with the lock, the
/// buttons for unsaved changes, and which rows are visible. The second one has a message, and the
/// name of the table in formulas.
///
struct TableStatusBar: View {
  #if os(macOS)
  private static let buttonSpacing: CGFloat = 6
  #else
  /// The buttons have no background there
  private static let buttonSpacing: CGFloat = 16
  #endif

  let state: TableGridState
  let table: TableDefinition
  /// The rows that the user sees; nil if the table could not be loaded
  let content: TableContent?
  let sheetName: String

  @State private var showsNotes = false
  @State private var hasCopied = false

  private var model: WorkbookModel {
    return self.state.model
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ViewThatFits(in: .horizontal) {
        self.firstLine(isNarrow: false)
        self.firstLine(isNarrow: true)
      }
      .frame(minHeight: 22)
      HStack(spacing: 12) {
        self.message
        Spacer(minLength: 0)
        self.reference
      }
      .frame(minHeight: 20)
    }
    .font(.callout)
    .lineLimit(1)
  }

  // MARK: - First line

  private func firstLine(isNarrow: Bool) -> some View {
    HStack(spacing: isNarrow ? 10 : 16) {
      // On iOS, the name is above the rows
      #if os(macOS)
      Label {
        Text(verbatim: self.table.name)
          .fontWeight(.semibold)
          .truncationMode(.middle)
          .textSelection(.enabled)
      } icon: {
        Image(systemName: "tablecells")
          .foregroundStyle(.secondary)
      }
      .layoutPriority(1)
      .accessibilityLabel("Table \(self.table.name)")
      #endif
      let isModified = self.model.isModified(self.table.id)
      // The buttons need the space of the name
      self.source(hasName: !isNarrow || !isModified)
      if isModified {
        self.changeButtons(isNarrow: isNarrow)
      }
      Spacer(minLength: 0)
      #if os(iOS)
      self.editMenu
      #endif
      if let content = self.content {
        self.rows(content, isNarrow: isNarrow)
      }
    }
    .labelStyle(.titleAndIcon)
  }

  private func source(hasName: Bool) -> some View {
    HStack(spacing: 5) {
      Label {
        if hasName {
          Text(verbatim: self.sourceName)
            .truncationMode(.middle)
        }
      } icon: {
        Image(systemName: self.sourceSymbol)
      }
      .foregroundStyle(.secondary)
      .help(self.table.source.asset ?? self.sourceName)
      .accessibilityLabel("Source \(self.sourceName)")
      if let asset = self.table.source.asset, self.table.source.isSavable,
         let entry = self.model.workbook.assets[asset] {
        Button {
          self.toggleLock(entry)
        } label: {
          Image(systemName: entry.isLocked ? "lock.fill" : "lock.open")
            .frame(width: 16, height: 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!self.state.isEditable)
        .help(entry.isLocked ? "Unlock the file to edit its tables" : "Lock the file")
        .accessibilityLabel(entry.isLocked ? "Unlock File" : "Lock File")
      }
    }
  }

  private var sourceName: String {
    if let asset = self.table.source.asset {
      let name = self.model.workbook.assets[asset]?.name ?? asset
      return (name as NSString).lastPathComponent
    }
    switch self.table.source {
      case .region(let area, _):
        return "\(self.sheetName) \(area)"
      case .program:
        return String(localized: "Program")
      default:
        return String(localized: "Unknown source")
    }
  }

  private var sourceSymbol: String {
    switch self.table.source {
      case .region:
        return "square.grid.3x3"
      case .program:
        return "ellipsis.curlybraces"
      case .sqliteTable, .sqliteQuery:
        return "cylinder"
      default:
        return "tray"
    }
  }

  private func toggleLock(_ entry: AssetCatalog.Entry) {
    guard self.state.commit() else {
      return
    }
    let tables = entry.isLocked ? [] : self.model.modifiedTables(ofAssetsAt: entry.name)
    self.model.tableDialogs.perform("Lock “\(entry.name)”?", tables) {
      try self.model.setAsset(entry.name, isLocked: !entry.isLocked)
    }
  }

  private func changeButtons(isNarrow: Bool) -> some View {
    HStack(spacing: TableStatusBar.buttonSpacing) {
      if !isNarrow {
        Text("Modified:")
      }
      Button("Save") {
        if self.state.commit() {
          self.model.tableDialogs.save(self.table.id, self.model)
        }
      }
      .disabled(self.model.changeErrors[self.table.id] != nil)
      .help("Write the changes into the file")
      Button("Discard") {
        self.state.cancel()
        self.model.discardChanges(ofTable: self.table.id)
      }
      .help("Return to the rows of the file")
    }
    .controlSize(.small)
    .fixedSize()
    .disabled(!self.state.isEditable)
  }

  private func count(_ content: TableContent) -> String {
    let rows = content.rowCount == 1 ? String(localized: "1 row") :
      String(localized: "\(content.rowCount) rows")
    let invalid = content.valid.count { !$0 }
    return invalid == 0 ? rows : String(localized: "\(rows), \(invalid) invalid")
  }

  @ViewBuilder
  private func rows(_ content: TableContent, isNarrow: Bool) -> some View {
    let count = self.count(content)
    let picker = Picker("Visible Rows", selection: Binding {
      self.state.visibleRows
    } set: { rows in
      self.state.show(rows)
    }) {
      Text("All rows").tag(TableGridState.VisibleRows.all)
      Text("Valid rows").tag(TableGridState.VisibleRows.valid)
      Text("Invalid rows").tag(TableGridState.VisibleRows.invalid)
    }
    if isNarrow {
      Menu {
        picker
          .pickerStyle(.inline)
      } label: {
        Text(verbatim: count)
      }
      .menuStyle(.button)
      .buttonStyle(.borderless)
      .fixedSize()
    } else {
      HStack(spacing: 8) {
        Text(verbatim: count)
          .foregroundStyle(.secondary)
          .monospacedDigit()
        picker
          .pickerStyle(.menu)
          .labelsHidden()
          .controlSize(.small)
      }
      .fixedSize()
    }
  }

  #if os(iOS)
  private var editMenu: some View {
    Menu("Edit", systemImage: "ellipsis.circle") {
      Button("Add Row") {
        self.state.addRow()
      }
      .disabled(self.state.editor.additionObstacle != nil)
      Divider()
      TableEditItems(state: self.state)
    }
    .labelStyle(.iconOnly)
  }
  #endif

  // MARK: - Second line

  @ViewBuilder
  private var message: some View {
    let notes = self.notes
    if let note = notes.first {
      HStack(spacing: 8) {
        Button {
          self.showsNotes = true
        } label: {
          HStack(spacing: 5) {
            self.label(note)
            if notes.count > 1 {
              Text(verbatim: "+\(notes.count - 1)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .background(.quaternary, in: .capsule)
                .fixedSize()
                .accessibilityLabel("\(notes.count - 1) more messages")
            }
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(note.text)
        .popover(isPresented: self.$showsNotes, arrowEdge: .top) {
          self.allNotes(notes)
        }
        self.button(note)
      }
    }
  }

  private func label(_ note: TableNote) -> some View {
    Label {
      Text(verbatim: note.text)
    } icon: {
      if note.kind == .progress {
        ProgressView()
          .controlSize(.mini)
      } else {
        Image(systemName: note.symbol)
      }
    }
    .foregroundStyle(note.style)
  }

  @ViewBuilder
  private func button(_ note: TableNote) -> some View {
    if let action = note.action {
      Button(action.title) {
        self.showsNotes = false
        action.perform()
      }
      .controlSize(.small)
      .fixedSize()
    }
  }

  /// All messages without leaving anything out
  private func allNotes(_ notes: [TableNote]) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(notes) { note in
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          self.label(note)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
          self.button(note)
        }
      }
    }
    .font(.callout)
    .lineLimit(nil)
    .fixedSize(horizontal: false, vertical: true)
    .frame(width: 320)
    .padding()
    .presentationCompactAdaptation(.popover)
  }

  private var reference: some View {
    let reference = self.table.reference(inSheet: self.sheetName)
    return Button {
      CellClipboard.write(text: reference)
      self.hasCopied = true
    } label: {
      Text(verbatim: self.hasCopied ? String(localized: "Copied") : reference)
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .truncationMode(.middle)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Copy the name of the table for formulas")
    .accessibilityLabel("Copy \(reference)")
    .task(id: self.hasCopied) {
      if self.hasCopied, (try? await Task.sleep(for: .seconds(1))) != nil {
        self.hasCopied = false
      }
    }
  }

  // MARK: - Messages

  /// What has to be said about the table, the most important first
  private var notes: [TableNote] {
    var notes: [TableNote] = []
    let editor = self.state.editor
    let obstacle = (editor.obstacle ?? editor.additionObstacle).map {
      TableNote(kind: .info, text: editor.isReadOnly ? String(localized: "Read only: \($0)") : $0)
    } ?? self.state.valueObstacle.map { TableNote(kind: .info, text: $0) }
    if let message = self.state.message {
      notes.append(TableNote(kind: .error, text: message))
    }
    if self.state.triesToEdit, let obstacle {
      notes.append(obstacle)
    }
    self.addStatus(to: &notes)
    if !self.state.triesToEdit, let obstacle, self.content != nil {
      notes.append(obstacle)
    }
    return notes
  }

  private func addStatus(to notes: inout [TableNote]) {
    let id = self.table.id
    let state = self.model.tableState(id)
    let isModified = self.model.isModified(id)
    if let error = self.model.changeErrors[id] {
      notes.append(TableNote(kind: .error, text: error))
    } else if let error = state.error, self.content == nil || !isModified {
      notes.append(TableNote(kind: .error, text: error))
    }
    if self.model.hasNewerFile(self.table), self.model.changeErrors[id] == nil {
      notes.append(TableNote(kind: .warning, text: String(localized: """
        The file has changed since you edited the table. When you save, you can choose which version \
        remains.
        """)))
    }
    if let error = self.changedRowsError ?? state.invariantError, state.error == nil {
      notes.append(TableNote(kind: .error, text: String(localized: """
        The row invariant has failed: \(error)
        """)))
    }
    if isModified {
      if self.table.activeTableInvariant != nil {
        notes.append(TableNote(kind: .info, text: String(localized: """
          The table invariant is not checked before you save the table.
          """)))
      }
    } else if let error = state.tableInvariantError {
      notes.append(TableNote(kind: .error, text: String(localized: """
        The table invariant has failed: \(error)
        """)))
    } else if state.isViolatedAsWhole {
      notes.append(TableNote(kind: .warning, text: String(localized: """
        The table violates its table invariant.
        """)))
    }
    if state.isUnchecked {
      notes.append(TableNote(kind: .info, text: String(localized: """
        Invariants are checked when you trust the workbook.
        """)))
    }
    if state.isOutdated {
      notes.append(TableNote(kind: .info, text: String(localized: "The source has changed."),
                             action: ("Refresh", {
        Task {
          try? await self.model.refreshTables(id)
        }
      })))
    }
    if self.content == nil && notes.isEmpty {
      notes.append(self.pendingNote)
    }
    if self.table.requestedTableInvariant != nil && !isModified {
      self.addCheck(state, to: &notes)
    }
  }

  /// The error of the row invariant for a row with unsaved changes
  private var changedRowsError: String? {
    guard let modified = self.model.modifiedTables[self.table.id],
          let error = modified.invariantError else {
      return nil
    }
    return error.row.flatMap { modified.position(of: $0) }.map {
      String(localized: "\(error.message) (row \(String($0)))")
    } ?? error.message
  }

  private var pendingNote: TableNote {
    if !self.model.isTrusted {
      return TableNote(kind: .info, text: String(localized: """
        The table is loaded when you trust the workbook.
        """))
    } else if self.model.activity == .idle && !self.model.isModified(self.table.id) {
      return TableNote(kind: .info, text: String(localized: "The table is not loaded."))
    }
    return TableNote(kind: .progress, text: String(localized: "Loading the table…"))
  }

  /// The state of a table invariant that is only checked when the user asks for it
  private func addCheck(_ state: TableState, to notes: inout [TableNote]) {
    let id = self.table.id
    if self.model.isChecking(id) {
      notes.append(TableNote(kind: .progress,
                             text: String(localized: "Checking the table invariant…"),
                             action: ("Stop", {
        self.model.stopCheck(ofTable: id)
      })))
      return
    }
    let text: String
    if state.invariantResult == .satisfied {
      text = String(localized: "The table satisfies its table invariant.")
    } else if case .violated(let rows) = state.invariantResult, !rows.isEmpty {
      text = String(localized: "Some rows violate the table invariant.")
    } else if state.invariantResult != nil {
      // The result has its own message
      return
    } else if state.hasBeenChecked {
      text = String(localized: "The table invariant was not checked since the last change.")
    } else {
      text = String(localized: "The table invariant was not checked yet.")
    }
    notes.append(TableNote(kind: .info, text: text, action: self.model.isTrusted ? ("Check Now", {
      Task {
        try? await self.model.checkTable(id)
      }
    }) : nil))
  }
}
