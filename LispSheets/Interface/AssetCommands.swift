//
//  AssetCommands.swift
//  LispSheets
//

import SwiftUI
import UniformTypeIdentifiers

///
/// The commands for a file or folder that need a dialog: replacing, exporting and deleting. A view
/// with these commands needs the modifier `assetDialogs`, and an importer for the replacement.
///
@Observable
final class AssetCommands {

  /// Is the user choosing a file that replaces an asset?
  var importsReplacement = false
  /// The asset whose content the user is replacing
  @ObservationIgnored private var replaced: String? = nil
  fileprivate var exported: AssetExport? = nil
  /// What the user wants to delete although it is used
  fileprivate var deleted: (node: AssetNode, uses: [NameUse])? = nil
  var error: String? = nil

  func chooseReplacement(of node: AssetNode) {
    self.replaced = node.path
    self.importsReplacement = true
  }

  func replace(with result: Result<URL, Error>, _ model: WorkbookModel) {
    guard let name = self.replaced else {
      return
    }
    Task {
      do {
        let url = try result.get()
        let files = try await Task.detached { try ImportedFile.read([url]) }.value
        if let data = files.first?.data {
          model.tableDialogs.perform("Replace “\(name)”?", model.modifiedTables(ofAssetsAt: name)) {
            try model.replaceAsset(name, with: data)
          }
        }
      } catch {
        self.error = error.localizedDescription
      }
    }
  }

  func export(_ node: AssetNode, _ model: WorkbookModel) {
    self.attempt {
      self.exported = AssetExport(name: node.name,
                                  data: try model.assets.data(ofAsset: node.path))
    }
  }

  func setLocked(_ isLocked: Bool, _ node: AssetNode, _ model: WorkbookModel) {
    let tables = isLocked ? model.modifiedTables(ofAssetsAt: node.path) : []
    model.tableDialogs.perform("Lock “\(node.name)”?", tables) {
      try model.setAsset(node.path, isLocked: isLocked)
    }
  }

  /// Deletes something, or asks first if the workbook uses it.
  func delete(_ node: AssetNode, _ model: WorkbookModel) {
    model.tableDialogs.perform("Delete “\(node.name)”?", model.modifiedTables(ofAssetsAt: node.path)) {
      self.deleteUnmodified(node, model)
    }
  }

  private func deleteUnmodified(_ node: AssetNode, _ model: WorkbookModel) {
    let uses = model.uses(ofAssets: model.workbook.assets.entries(at: node.path).map(\.name))
    if uses.isEmpty {
      self.remove(node, model)
    } else {
      self.deleted = (node, uses)
    }
  }

  fileprivate func remove(_ node: AssetNode, _ model: WorkbookModel) {
    self.attempt {
      try model.removeAsset(at: node.path)
    }
  }

  private func attempt(_ action: () throws -> Void) {
    do {
      try action()
    } catch {
      self.error = error.localizedDescription
    }
  }
}

///
/// An asset that the user saves as a file
///
private struct AssetExport: Transferable {
  let name: String
  let data: Data

  static var transferRepresentation: some TransferRepresentation {
    DataRepresentation(exportedContentType: .data) { $0.data }
  }
}

private struct AssetDialogs: ViewModifier {
  @Bindable var commands: AssetCommands
  let model: WorkbookModel

  func body(content: Content) -> some View {
    content
      .fileExporter(isPresented: Binding(get: { self.commands.exported != nil },
                                         set: { _ in self.commands.exported = nil }),
                    item: self.commands.exported, contentTypes: [.data],
                    defaultFilename: self.commands.exported?.name) { result in
        if case .failure(let error) = result {
          self.commands.error = error.localizedDescription
        }
      }
      .alert("“\(self.commands.deleted?.node.name ?? "")” is used.",
             isPresented: Binding(get: { self.commands.deleted != nil },
                                  set: { _ in self.commands.deleted = nil }),
             presenting: self.commands.deleted) { deleted in
        Button("Cancel", role: .cancel) {}
        Button("Delete", role: .destructive) {
          self.commands.remove(deleted.node, self.model)
        }
      } message: { deleted in
        Text("These places will not work any more: \(self.model.workbook.summary(deleted.uses))")
      }
      .alert("The assets could not be changed.",
             isPresented: Binding(get: { self.commands.error != nil },
                                  set: { _ in self.commands.error = nil })) {
        Button("OK") {}
      } message: {
        Text(self.commands.error ?? "")
      }
  }
}

extension View {
  func assetDialogs(_ commands: AssetCommands, _ model: WorkbookModel) -> some View {
    return self.modifier(AssetDialogs(commands: commands, model: model))
  }
}

extension Workbook {

  /// Lists some of the places for the user.
  func summary(_ uses: [NameUse]) -> String {
    let titles = uses.prefix(10).map { self.title(of: $0) }.joined(separator: ", ")
    return titles + (uses.count > 10 ? ", …" : "")
  }
}
