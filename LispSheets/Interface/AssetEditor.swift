//
//  AssetEditor.swift
//  LispSheets
//

import LispKitCS
import SwiftUI
import UniformTypeIdentifiers

///
/// The text of an asset, and what the user has typed into it and the document does not have yet
///
@Observable
final class AssetDraft {
  /// The name of the asset that the user has changed
  private var name: String? = nil
  private var draft = ""

  /// The text that was read last. The editor asks for it with each update.
  @ObservationIgnored private var saved: (entry: AssetCatalog.Entry, text: String)? = nil

  /// Returns nil if the asset has no text that can be edited.
  func text(of entry: AssetCatalog.Entry, in model: WorkbookModel) -> String? {
    if self.name == entry.name {
      return self.draft
    }
    if let saved = self.saved, saved.entry.hasSameData(as: entry) {
      return saved.text
    }
    let text = model.text(ofAsset: entry.name)
    self.saved = text.map { (entry, $0) }
    return text
  }

  func set(_ text: String, of entry: AssetCatalog.Entry) {
    self.name = entry.name
    self.draft = text
  }

  /// Has the user changed this asset?
  func hasChanges(of entry: AssetCatalog.Entry) -> Bool {
    return self.name == entry.name
  }

  /// Puts the draft into the document.
  func commit(to model: WorkbookModel) throws {
    guard let name = self.name else {
      return
    }
    // It may have been deleted
    if let entry = model.workbook.assets[name] {
      guard !entry.isLocked else {
        throw WorkbookModel.ModelError.lockedAsset(entry.name)
      }
      try model.replaceAsset(name, with: Data(self.draft.utf8))
      // The editor must not get the old text for a moment, since the cursor would move
      self.saved = model.workbook.assets[name].map { ($0, self.draft) }
    }
    self.name = nil
  }
}

extension WorkbookModel {

  /// The editor is slow with more text.
  static let maxTextSize = 1_000_000

  /// Returns the text of an asset that the user can edit. It is nil for large files, and for those
  /// that are not text in UTF-8.
  func text(ofAsset name: String) -> String? {
    let type = UTType(filenameExtension: (name as NSString).pathExtension)
    guard let entry = self.workbook.assets[name], entry.size ?? 0 <= WorkbookModel.maxTextSize,
          !(type?.conforms(to: .image) ?? false), !(type?.conforms(to: .pdf) ?? false),
          let data = try? self.assets.data(ofAsset: entry.name),
          data.count <= WorkbookModel.maxTextSize, !data.contains(0) else {
      return nil
    }
    return String(data: data, encoding: .utf8)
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
  @State private var error: String? = nil

  var body: some View {
    if let text = self.draft.text(of: self.entry, in: self.model) {
      VStack(spacing: 0) {
        self.editor(text)
        Divider()
        AssetStatusBar(model: self.model, entry: self.entry, state: self.editorState,
                       error: self.error, modifiedTable: self.modifiedTable,
                       isDocumentEditable: self.isDocumentEditable) {
          self.toggleLock()
        }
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
                             description: Text("The file is too large, or it is not text."))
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
      self.error = error.localizedDescription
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
  /// Why the document could not take over the text
  let error: String?
  /// A table with unsaved changes that is read from the file
  let modifiedTable: TableID?
  let isDocumentEditable: Bool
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
      notes.append(StatusNote(kind: .error, text: error))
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
