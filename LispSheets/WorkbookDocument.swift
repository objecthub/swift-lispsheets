//
//  WorkbookDocument.swift
//  LispSheets
//

import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

nonisolated extension UTType {
  /// A workbook document, a folder that is shown as a file (see `WorkbookBundle`)
  static let lispSheetsWorkbook = UTType(exportedAs: "net.objecthub.lispsheets.workbook")

  /// An asset that is dragged within the list of the assets
  static let lispSheetsAsset = UTType(exportedAs: "net.objecthub.lispsheets.asset")

  /// A sheet, a table, a program or a library that is dragged within the sidebar
  static let lispSheetsItem = UTType(exportedAs: "net.objecthub.lispsheets.item")
}

///
/// Connects a workbook with the document system of SwiftUI, which opens, saves and autosaves
/// it. The system learns from the undo manager that the workbook has changed.
///
@Observable
final class WorkbookDocument: Document {

  nonisolated static let readableContentTypes: [UTType] = [.lispSheetsWorkbook]

  /// The workbook. Nil until the document was read, or until `start` is called for a new one.
  private(set) var model: WorkbookModel? = nil

  /// The parts of the document that could not be read
  private(set) var problems: [WorkbookBundle.BundleProblem] = []

  /// The reason why the file could not be read the last time
  private(set) var failure: WorkbookBundle.BundleError? = nil

  /// The content of a new document
  @ObservationIgnored private let newWorkbook: Workbook
  @ObservationIgnored private let codeTrust: CodeTrust
  @ObservationIgnored private nonisolated let files = WorkbookFiles()

  init(codeTrust: CodeTrust = CodeTrust()) {
    var workbook = Workbook()
    workbook.sheets = [WorkbookSheet(name: "Sheet1")]
    self.newWorkbook = workbook
    self.codeTrust = codeTrust
  }

  /// To be called when the document is shown. Creating the interpreter takes some time, so this
  /// is not done for every new document object.
  func start() {
    if self.model == nil && self.failure == nil {
      self.model = WorkbookModel(self.newWorkbook, assets: self.files, codeTrust: self.codeTrust)
    }
  }

  // MARK: - Reading

  nonisolated func reader(
    configuration: sending ReadConfiguration
  ) -> sending FileWrapperDocumentReader<WorkbookSnapshot> {
    let files = self.files
    return FileWrapperDocumentReader(configuration) { root in
      try files.open(root)
    }
  }

  /// Shows what was read, either after opening the document or because another app or device
  /// has changed the file.
  func apply(snapshot: sending WorkbookSnapshot,
             previous: sending WorkbookSnapshot?) async throws {
    self.show(snapshot)
  }

  /// If the file cannot be read any more, an open workbook stays as it is.
  func show(_ snapshot: WorkbookSnapshot) {
    self.failure = snapshot.failure
    guard snapshot.failure == nil else {
      return
    }
    self.problems = snapshot.problems
    guard let model = self.model else {
      self.model = WorkbookModel(opening: snapshot.workbook, results: snapshot.results,
                                 assets: self.files, codeTrust: self.codeTrust)
      return
    }
    if model.workbook.withoutDigests != snapshot.workbook.withoutDigests {
      model.reload(snapshot.workbook, results: snapshot.results)
    }
  }

  // MARK: - Writing

  nonisolated func writer(
    configuration: sending WriteConfiguration
  ) -> sending FileWrapperDocumentWriter<WorkbookSnapshot> {
    let files = self.files
    return FileWrapperDocumentWriter(configuration) { snapshot, previous in
      try files.write(snapshot, previous: previous)
    }
  }

  func snapshot(contentType: UTType) async throws -> sending WorkbookSnapshot {
    if let live = self.model?.assets.live {
      // Copying a large database takes time
      await Task.detached { live.prepare() }.value
    }
    return try self.makeSnapshot()
  }

  /// While a program runs, this is the content before its changes. Throws if saving would
  /// replace a file that could not be opened, or that a newer version of the app has written.
  func makeSnapshot() throws -> WorkbookSnapshot {
    if let failure = self.failure {
      if self.model == nil {
        throw failure
      } else if case .newerFormat = failure {
        throw failure
      }
    }
    guard let model = self.model else {
      return WorkbookSnapshot(workbook: self.newWorkbook)
    }
    model.saveLiveAssets()
    model.rememberTrust()
    var snapshot = WorkbookSnapshot(workbook: model.savedWorkbook, newAssets: model.newAssets)
    for sheet in model.workbook.sheets {
      let results = model.results(ofSheet: sheet.id)
      snapshot.results[sheet.id] = results.cells.isEmpty ? nil : results
    }
    return snapshot
  }
}
