//
//  WorkbookFiles.swift
//  LispSheets
//

import Foundation

///
/// What is read from and written to the file of a document
///
nonisolated struct WorkbookSnapshot: Hashable, Sendable {
  var workbook: Workbook
  /// The results of the formulas, cached so that they can be shown before the code runs
  var results: [SheetID: SheetResults] = [:]
  /// What could not be read
  var problems: [WorkbookBundle.BundleProblem] = []
  /// The reason why nothing could be read. The workbook is empty in this case.
  var failure: WorkbookBundle.BundleError? = nil
}

///
/// The files of an open document. Remembers what was read or written last, so that saving
/// encodes only the parts that have changed and reuses the files of all others.
///
/// Documents are read and written in the background, while the interpreter may load assets. A
/// lock keeps these apart.
///
nonisolated final class WorkbookFiles: AssetStore, @unchecked Sendable {

  /// The files as they were read or written last
  private nonisolated struct Version {
    var bundle: WorkbookBundle
    var root: FileWrapper
    var snapshot: WorkbookSnapshot
  }

  /// Provides assets from an older version of the files while a new one is made
  private nonisolated struct BundleAssets: AssetStore, @unchecked Sendable {
    let bundle: WorkbookBundle?

    func data(ofAsset name: String) throws -> Data {
      guard let bundle = self.bundle else {
        throw WorkbookBundle.BundleError.missingPart(.asset(name))
      }
      return try bundle.data(of: .asset(name))
    }
  }

  private let lock = NSLock()
  private var version: Version? = nil

  /// Reads a document for the document system. Errors of the format are returned in the
  /// snapshot, since the system does not show them to the user.
  func open(_ root: FileWrapper) throws -> WorkbookSnapshot {
    do {
      return try self.read(root)
    } catch let error as WorkbookBundle.BundleError {
      return WorkbookSnapshot(workbook: Workbook(), failure: error)
    }
  }

  /// Reads a document.
  func read(_ root: FileWrapper) throws -> WorkbookSnapshot {
    return try self.lock.withLock {
      let version = try WorkbookFiles.version(of: root)
      self.version = version
      return version.snapshot
    }
  }

  private static func version(of root: FileWrapper) throws -> Version {
    let bundle = try WorkbookBundle(root)
    let (workbook, problems) = try bundle.workbook()
    var snapshot = WorkbookSnapshot(workbook: workbook, problems: problems)
    for sheet in workbook.sheets {
      snapshot.results[sheet.id] = bundle.results(ofSheet: sheet.id)
    }
    return Version(bundle: bundle, root: root, snapshot: snapshot)
  }

  /// Returns the files of `snapshot`. `previous` is the folder that is on the disk now, or nil if
  /// the document is saved for the first time or in a new place.
  func write(_ snapshot: WorkbookSnapshot, previous: FileWrapper?) throws -> FileWrapper {
    return try self.lock.withLock {
      var base = self.version
      if let previous, previous !== base?.root,
         let version = try? WorkbookFiles.version(of: previous) {
        // The last attempt to save failed, or the system has read the files again
        base = version
      }
      var bundle = base?.bundle ?? WorkbookBundle()
      let parts = base.map {
        WorkbookBundle.Part.changed(from: $0.snapshot.workbook, to: snapshot.workbook)
      }
      try bundle.update(parts ?? WorkbookBundle.Part.all(of: snapshot.workbook),
                        from: snapshot.workbook,
                        assets: BundleAssets(bundle: self.version?.bundle))
      for sheet in snapshot.workbook.sheets {
        let results = snapshot.results[sheet.id].flatMap { $0.cells.isEmpty ? nil : $0 }
        if base == nil || results != base?.snapshot.results[sheet.id] {
          bundle.setResults(results, ofSheet: sheet.id)
        }
      }
      let root = bundle.root
      self.version = Version(bundle: bundle, root: root, snapshot: snapshot)
      return root
    }
  }

  func data(ofAsset name: String) throws -> Data {
    return try self.lock.withLock {
      try BundleAssets(bundle: self.version?.bundle).data(ofAsset: name)
    }
  }
}
