//
//  AssetEditor.swift
//  LispSheets
//

import LispKitCS
import SwiftUI

///
/// The text of assets, and what the user has typed into them and the document does not have yet
///
@Observable
final class AssetDraft {
  /// What the user has typed, by the names of the assets. There are several if the document could
  /// not take over some of them.
  private var drafts: [String: String] = [:]

  /// Why the document could not take over a draft
  private var errors: [String: WorkbookModel.ModelError] = [:]

  /// The text that was read last. The editor asks for it with each update.
  @ObservationIgnored private var saved: (entry: AssetCatalog.Entry, text: String?,
                                          encoding: TextEncoding?)? = nil

  /// Returns nil if the asset has no text that can be edited.
  func text(of entry: AssetCatalog.Entry, in model: WorkbookModel) -> String? {
    if let draft = self.drafts[entry.name] {
      return draft
    }
    self.read(entry, model)
    return self.saved?.text
  }

  /// Returns the encoding with which the asset is read.
  func encoding(of entry: AssetCatalog.Entry, in model: WorkbookModel) -> TextEncoding? {
    self.read(entry, model)
    return self.saved?.encoding
  }

  private func read(_ entry: AssetCatalog.Entry, _ model: WorkbookModel) {
    if !(self.saved?.entry.hasSameData(as: entry) ?? false) {
      let file = model.textFile(ofAsset: entry.name)
      self.saved = (entry, file?.text, file?.encoding)
    }
  }

  func set(_ text: String, of entry: AssetCatalog.Entry) {
    self.drafts[entry.name] = text
  }

  /// Has the user changed this asset?
  func hasChanges(of entry: AssetCatalog.Entry) -> Bool {
    return self.drafts[entry.name] != nil
  }

  func error(of entry: AssetCatalog.Entry) -> WorkbookModel.ModelError? {
    return self.errors[entry.name]
  }

  /// Puts the drafts into the document. Those that it cannot take over stay, and the first error is
  /// thrown.
  func commit(to model: WorkbookModel) throws {
    var first: Error? = nil
    for (name, text) in self.drafts.sorted(by: { $0.key < $1.key }) {
      do {
        try self.commit(name, text, model) { try model.setText(text, ofAsset: name) }
      } catch {
        first = first ?? error
      }
    }
    if let first {
      throw first
    }
  }

  /// Writes an asset in UTF-8, with what the user has typed.
  func convertToUTF8(_ entry: AssetCatalog.Entry, _ model: WorkbookModel) throws {
    let draft = self.drafts[entry.name]
    try self.commit(entry.name, draft, model) {
      try model.convertToUTF8(asset: entry.name, text: draft)
    }
  }

  private func commit(_ name: String,
                      _ text: String?,
                      _ model: WorkbookModel,
                      _ write: () throws -> Void) throws {
    // It may have been deleted
    if model.workbook.assets[name] != nil {
      do {
        try write()
      } catch {
        self.errors[name] = error as? WorkbookModel.ModelError
        throw error
      }
      if let entry = model.workbook.assets[name], let text {
        // The editor must not get the old text for a moment, since the cursor would move
        let encoding = model.textFile(ofAsset: name)?.encoding
        self.saved = (entry, text, encoding)
      }
    }
    self.drafts[name] = nil
    self.errors[name] = nil
  }
}

#if os(macOS)
///
/// Edits an asset with text. The document gets the changes when the user pauses typing.
///
struct AssetEditor: View {
  let model: WorkbookModel
  let draft: AssetDraft
  let entry: AssetCatalog.Entry
  /// Can the document be edited? A locked asset cannot, until the user unlocks it.
  let isDocumentEditable: Bool
  /// Called when the editor for code gets the focus
  let focused: () -> Void

  private var isEditable: Bool {
    return self.isDocumentEditable && !self.entry.isLocked && self.modifiedTable == nil
  }

  /// A table with unsaved changes that is read from the file
  private var modifiedTable: TableID? {
    return self.model.modifiedTables(ofAssetsAt: self.entry.name).first
  }

  @State private var editorState = CodeEditorState()
  @State private var error: Error? = nil

  var body: some View {
    if let text = self.draft.text(of: self.entry, in: self.model) {
      VStack(spacing: 0) {
        self.editor(text)
        Divider()
        AssetStatusBar(model: self.model, entry: self.entry, state: self.editorState,
                       encoding: self.draft.encoding(of: self.entry, in: self.model),
                       error: self.draft.error(of: self.entry) ?? self.error,
                       modifiedTable: self.modifiedTable,
                       isDocumentEditable: self.isDocumentEditable,
                       convert: { self.convertToUTF8() }, toggleLock: { self.toggleLock() })
      }
      .task(id: text) {
        guard self.draft.hasChanges(of: self.entry),
              (try? await Task.sleep(for: .milliseconds(500))) != nil else {
          return
        }
        self.commit()
      }
      .onDisappear {
        self.commit()
      }
    } else {
      ContentUnavailableView("No Text", systemImage: AssetIcon.symbol(forFile: self.entry.name),
                             description: Text("""
                               The file is too large, or it is not text in its encoding.
                               """))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  /// Programs, which `load` accepts, have colors.
  private func editor(_ text: String) -> some View {
    let syntax = EngineWorkbook.syntax(ofAsset: self.entry.name)
    return CodeEditor(text: text, options: syntax.map { SchemeEngine.options($0) },
                      isEditable: self.isEditable, isDocumentEditable: self.isDocumentEditable,
                      state: self.editorState, isReady: CodeAnalyzer.shared.isReady,
                      undoManager: self.model.undoManager,
                      change: { self.draft.set($0, of: self.entry) }, commit: { self.commit() },
                      focused: self.focused)
      .task {
        if syntax != nil {
          await CodeAnalyzer.shared.start()
        }
      }
  }

  private func toggleLock() {
    self.commit()
    guard self.error == nil else {
      return
    }
    let tables = self.entry.isLocked ? [] : self.model.modifiedTables(ofAssetsAt: self.entry.name)
    self.model.tableDialogs.perform("Lock “\(self.entry.name)”?", tables) {
      try self.model.setAsset(self.entry.name, isLocked: !self.entry.isLocked)
    }
  }

  private func commit() {
    do {
      try self.draft.commit(to: self.model)
      self.error = nil
    } catch {
      self.error = self.draft.hasChanges(of: self.entry) ? error : nil
    }
  }

  private func convertToUTF8() {
    do {
      try self.draft.convertToUTF8(self.entry, self.model)
      self.error = nil
    } catch {
      self.error = error
    }
  }
}

///
/// The bar below the text of an asset: its name, the lock and its path, and then a message and the
/// position of the cursor
///
private struct AssetStatusBar: View {
  let model: WorkbookModel
  let entry: AssetCatalog.Entry
  let state: CodeEditorState
  let encoding: TextEncoding?
  /// Why the document could not take over the text
  let error: Error?
  /// A table with unsaved changes that is read from the file
  let modifiedTable: TableID?
  let isDocumentEditable: Bool
  /// Writes the file in UTF-8.
  let convert: () -> Void
  let toggleLock: () -> Void

  var body: some View {
    StatusBar(notes: self.notes) {
      HStack(spacing: 16) {
        HStack(spacing: 5) {
          Label {
            Text(verbatim: (self.entry.name as NSString).lastPathComponent)
              .fontWeight(.semibold)
              .truncationMode(.middle)
              .textSelection(.enabled)
          } icon: {
            Image(systemName: AssetIcon.symbol(forFile: self.entry.name))
              .foregroundStyle(.secondary)
          }
          .labelStyle(.titleAndIcon)
          LockButton(isLocked: self.entry.isLocked, toggle: self.toggleLock)
            .disabled(!self.isDocumentEditable)
            .help(self.entry.isLocked ? "Unlock the file to change its text" : "Lock the file")
        }
        .layoutPriority(1)
        Spacer(minLength: 0)
        CopyButton(text: self.entry.name, help: "Copy the path of the file")
          .font(.caption)
          .foregroundStyle(.tertiary)
      }
    } trailing: {
      Text("Line \(String(self.state.cursor.line)), Column \(String(self.state.cursor.column))")
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
  }

  /// What has to be said about the file, the most important first
  private var notes: [StatusNote] {
    var notes: [StatusNote] = []
    if let error = self.error {
      var note = StatusNote(kind: .error, text: error.localizedDescription)
      if (error as? WorkbookModel.ModelError)?.needsUTF8 ?? false {
        note.action = ("Convert to UTF-8", self.convert)
      }
      notes.append(note)
    }
    if let first = self.state.diagnostics.first(where: \.isError) ?? self.state.diagnostics.first {
      let text = String(localized: "Line \(String(first.range.start.line)): \(first.message)")
      notes.append(StatusNote(kind: first.isError ? .error : .warning, text: text,
                              action: ("Show", { self.state.select(first) })))
    }
    if self.entry.isLocked {
      let action: (LocalizedStringKey, () -> Void) = ("Unlock", self.toggleLock)
      notes.append(StatusNote(kind: .info, text: String(localized: """
        The file is locked. Unlock it to change the text.
        """), action: self.isDocumentEditable ? action : nil))
    } else if let table = self.modifiedTable {
      let name = self.model.fullName(ofTable: table)
      notes.append(StatusNote(kind: .info, text: String(localized: """
        The table \(name) has unsaved changes. Save or discard them to change the text.
        """)))
    }
    return notes.isEmpty ? [StatusNote(kind: .plain, text: self.summary)] : notes
  }

  private var summary: String {
    return [self.lines, self.encoding?.shortTitle].compactMap { $0 }.joined(separator: ", ")
  }

  private var lines: String {
    let count = self.state.lineCount
    let lines = count == 1 ? String(localized: "1 line") : String(localized: "\(count) lines")
    switch self.state.lineEnding {
      case nil:
        return lines
      case .lf:
        return "\(lines), LF"
      case .crlf:
        return "\(lines), CRLF"
      case .cr:
        return "\(lines), CR"
      case .mixed:
        return String(localized: "\(lines), mixed line ends")
    }
  }
}
#endif
