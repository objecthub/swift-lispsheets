//
//  AssetEditor.swift
//  LispSheets
//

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
  @FocusState.Binding var focus: WorkbookView.Field?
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
      VStack(alignment: .leading, spacing: 8) {
        self.editor(text)
          .border(.separator)
        if self.entry.isLocked {
          HStack(spacing: 8) {
            Label("The file is locked. Unlock it to change the text.", systemImage: "lock")
              .foregroundStyle(.secondary)
            Button("Unlock") {
              self.unlock()
            }
            .controlSize(.small)
            .disabled(!self.isDocumentEditable)
          }
          .font(.callout)
        } else if let table = self.modifiedTable {
          let name = self.model.fullName(ofTable: table)
          Label("The table \(name) has unsaved changes. Save or discard them to change the text.",
                systemImage: "info.circle")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        if let error = self.error {
          Text(verbatim: error)
            .font(.caption)
            .foregroundStyle(.red)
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
      ContentUnavailableView("No Text", systemImage: "doc",
                             description: Text("The file is too large, or it is not text."))
    }
  }

  /// Programs, which `load` accepts, have the editor for code.
  @ViewBuilder
  private func editor(_ text: String) -> some View {
    if let syntax = EngineWorkbook.syntax(ofAsset: self.entry.name) {
      CodeEditor(text: text, options: SchemeEngine.options(syntax), isEditable: self.isEditable,
                 state: self.editorState, isReady: CodeAnalyzer.shared.isReady,
                 undoManager: self.model.undoManager,
                 change: { self.draft.set($0, of: self.entry) }, commit: { self.commit() },
                 focused: self.focused)
        .task {
          await CodeAnalyzer.shared.start()
        }
    } else {
      TextEditor(text: Binding {
        self.draft.text(of: self.entry, in: self.model) ?? ""
      } set: { new in
        if new != self.draft.text(of: self.entry, in: self.model) {
          self.draft.set(new, of: self.entry)
        }
      })
      .font(.body.monospaced())
      .autocorrectionDisabled()
      .focused(self.$focus, equals: .asset)
      .disabled(!self.isEditable)
    }
  }

  private func unlock() {
    do {
      try self.model.setAsset(self.entry.name, isLocked: false)
      self.error = nil
    } catch {
      self.error = error.localizedDescription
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
#endif
