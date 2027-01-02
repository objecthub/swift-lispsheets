//
//  TableStatusBar.swift
//  LispSheets
//

import SwiftUI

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

  private var model: WorkbookModel {
    return self.state.model
  }

  var body: some View {
    StatusBar(notes: self.notes) {
      ViewThatFits(in: .horizontal) {
        self.firstLine(isNarrow: false)
        self.firstLine(isNarrow: true)
      }
    } trailing: {
      self.reference
    }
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
        LockButton(isLocked: entry.isLocked) {
          self.toggleLock(entry)
        }
        .disabled(!self.state.isEditable)
        .help(entry.isLocked ? "Unlock the file to edit its tables" : "Lock the file")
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
        .selectionDisabled(!content.valid.contains(true))
      Text("Invalid rows").tag(TableGridState.VisibleRows.invalid)
        .selectionDisabled(!content.valid.contains(false))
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

  private var reference: some View {
    let reference = self.table.reference(inSheet: self.sheetName)
    return CopyButton(text: reference, help: "Copy the name of the table for formulas")
      .font(.caption.monospaced())
      .foregroundStyle(.secondary)
  }

  // MARK: - Messages

  /// What has to be said about the table, the most important first
  private var notes: [StatusNote] {
    var notes: [StatusNote] = []
    let editor = self.state.editor
    let obstacle = (editor.obstacle ?? editor.additionObstacle).map {
      StatusNote(kind: .info, text: editor.isReadOnly ? String(localized: "Read only: \($0)") : $0)
    } ?? self.state.valueObstacle.map { StatusNote(kind: .info, text: $0) }
    if let message = self.state.message {
      notes.append(StatusNote(kind: .error, text: message))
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

  private func addStatus(to notes: inout [StatusNote]) {
    let id = self.table.id
    let state = self.model.shownState(ofTable: id)
    if let error = self.model.changeErrors[id] {
      notes.append(StatusNote(kind: .error, text: error))
    } else if let error = state.error {
      notes.append(StatusNote(kind: .error, text: error))
    }
    if self.model.hasNewerFile(self.table), self.model.changeErrors[id] == nil {
      notes.append(StatusNote(kind: .warning, text: String(localized: """
        The file has changed since you edited the table. When you save, you can choose which version \
        remains.
        """)))
    }
    if let error = state.invariantError, state.error == nil {
      notes.append(StatusNote(kind: .error, text: String(localized: """
        The row invariant has failed: \(error)
        """)))
    }
    if let error = state.tableInvariantError {
      notes.append(StatusNote(kind: .error, text: String(localized: """
        The table invariant has failed: \(error)
        """)))
    } else if case .violated(let rows) = state.invariantResult {
      notes.append(StatusNote(kind: .error, text: self.violation(rows)))
    }
    if state.isUnchecked {
      notes.append(StatusNote(kind: .info, text: String(localized: """
        Invariants are checked when you trust the workbook.
        """)))
    }
    if state.isOutdated {
      notes.append(StatusNote(kind: .info, text: String(localized: "The source has changed."),
                             action: ("Refresh", {
        Task {
          try? await self.model.refreshTables(id)
        }
      })))
    }
    if self.content == nil && notes.isEmpty {
      notes.append(self.pendingNote)
    }
    if self.table.requestedTableInvariant != nil {
      self.addCheck(state, to: &notes)
    }
  }

  /// Says which rows violate the table invariant. Without rows, the whole table does.
  private func violation(_ rows: [Int]) -> String {
    let maxCount = 5
    guard rows.count > 1 else {
      return rows.first.map {
        String(localized: "Row \(String($0)) violates the table invariant.")
      } ?? String(localized: "The table violates its table invariant.")
    }
    var names = rows.prefix(maxCount).map { String($0) }
    if rows.count > maxCount {
      names.append(String(localized: "\(rows.count - maxCount) more"))
    }
    return String(localized: """
      Rows \(names.formatted(.list(type: .and))) violate the table invariant.
      """)
  }

  private var pendingNote: StatusNote {
    if !self.model.isTrusted {
      return StatusNote(kind: .info, text: String(localized: """
        The table is loaded when you trust the workbook.
        """))
    } else if self.model.activity == .idle && !self.model.isModified(self.table.id) {
      return StatusNote(kind: .info, text: String(localized: "The table is not loaded."))
    }
    return StatusNote(kind: .progress, text: String(localized: "Loading the table…"))
  }

  /// The state of a table invariant that is only checked when the user asks for it
  private func addCheck(_ state: TableState, to notes: inout [StatusNote]) {
    let id = self.table.id
    if self.model.isChecking(id) {
      notes.append(StatusNote(kind: .progress,
                             text: String(localized: "Checking the table invariant…"),
                             action: ("Stop", {
        self.model.stopCheck(ofTable: id)
      })))
      return
    }
    let text: String
    if state.invariantResult == .satisfied {
      text = String(localized: "The table satisfies its table invariant.")
    } else if state.invariantResult != nil {
      // The result has its own message
      return
    } else if state.hasBeenChecked {
      text = String(localized: "The table invariant was not checked since the last change.")
    } else {
      text = String(localized: "The table invariant was not checked yet.")
    }
    notes.append(StatusNote(kind: .info, text: text, action: self.model.isTrusted ? ("Check Now", {
      Task {
        try? await self.model.checkTable(id)
      }
    }) : nil))
  }
}
