//
//  WorkbookFiles.swift
//  LispSheets
//

import CryptoKit
import Foundation

///
/// What is read from and written to the file of a document
///
nonisolated struct WorkbookSnapshot: Hashable, Sendable {
  var workbook: Workbook
  /// The results of the formulas, cached so that they can be shown before the code runs
  var results: [SheetID: SheetResults] = [:]
  /// The data of assets that are new or changed since the workbook was opened, by their keys (see
  /// `AssetCatalog.key`)
  var newAssets: [String: Data] = [:]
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
    var newAssets: [String: Data] = [:]

    func data(ofAsset name: String) throws -> Data {
      if let data = self.newAssets[AssetCatalog.key(name)] {
        return data
      }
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
                        assets: BundleAssets(bundle: self.version?.bundle,
                                             newAssets: snapshot.newAssets))
      for sheet in snapshot.workbook.sheets {
        let results = snapshot.results[sheet.id].flatMap { $0.cells.isEmpty ? nil : $0 }
        if base == nil || results != base?.snapshot.results[sheet.id] {
          bundle.setResults(results, ofSheet: sheet.id)
        }
      }
      let root = bundle.root
      // The bundle has the data now
      var saved = snapshot
      saved.newAssets = [:]
      self.version = Version(bundle: bundle, root: root, snapshot: saved)
      return root
    }
  }

  func data(ofAsset name: String) throws -> Data {
    return try self.lock.withLock {
      try BundleAssets(bundle: self.version?.bundle).data(ofAsset: name)
    }
  }
}

///
/// The assets of a workbook that is being edited: new and changed assets, which are not saved yet,
/// and those in the files
///
nonisolated final class WorkbookAssets: AssetStore, @unchecked Sendable {
  private let saved: (any AssetStore)?
  private let lock = NSLock()

  /// The files that programs change directly. They are more recent than all other data.
  let live = LiveAssets()

  /// The data of assets by their digests. It is kept when an asset is removed, for undo.
  private var data: [String: Data] = [:]

  /// The digests of new and changed assets by their keys
  private var digests: [String: String] = [:]

  /// The digests of assets from the files whose data was kept, by their keys. The catalog has no
  /// digests for these.
  private var kept: [String: String] = [:]

  /// The digests of data from live files, by the keys of the assets. Undo does not need this data,
  /// so it can be dropped when there is newer one.
  private var liveDigests: [String: String] = [:]

  /// The keys of assets whose first data was not kept when that of a live file has replaced it
  private var overwritten: Set<String> = []

  /// The keys of assets that the files may have, but the workbook does not
  private var removed: Set<String> = []

  init(saved: (any AssetStore)?) {
    self.saved = saved
  }

  static func digest(of data: Data) -> String {
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  /// Keeps `data` and returns the entry of the catalog for it.
  func add(_ data: Data, name: String, isLocked: Bool = false) -> AssetCatalog.Entry {
    let digest = WorkbookAssets.digest(of: data)
    self.lock.withLock {
      self.data[digest] = data
      self.liveDigests = self.liveDigests.filter { $0.value != digest }
    }
    return AssetCatalog.Entry(name: name, size: data.count, digest: digest,
                              isLocked: isLocked)
  }

  /// Keeps the data of an asset before it is removed, since saving then removes its file.
  func keep(_ name: String) throws {
    let entry = self.add(try self.data(ofAsset: name), name: name)
    self.lock.withLock {
      let key = AssetCatalog.key(name)
      if self.digests[key] == nil {
        self.kept[key] = entry.digest
      }
    }
  }

  /// Takes over the data of a live file.
  func takeOver(_ content: LiveAssets.Content) {
    let key = AssetCatalog.key(content.name)
    self.lock.withLock {
      guard self.digests[key] != content.digest else {
        return
      }
      if self.digests[key] == nil && self.kept[key] == nil {
        self.overwritten.insert(key)
      }
      if let old = self.liveDigests.removeValue(forKey: key) {
        self.data[old] = nil
      }
      if self.data[content.digest] == nil {
        self.data[content.digest] = content.data
        self.liveDigests[key] = content.digest
      }
      self.digests[key] = content.digest
      self.removed.remove(key)
    }
  }

  /// Keeps the data that was taken over from live files, since undo needs it now.
  func keepTakenOver() {
    self.lock.withLock {
      self.liveDigests = [:]
    }
  }

  /// Is the data for an entry of an older catalog still known?
  func hasData(for entry: AssetCatalog.Entry) -> Bool {
    let key = AssetCatalog.key(entry.name)
    return self.lock.withLock {
      if let digest = entry.digest {
        return self.data[digest] != nil
      }
      return self.kept[key] != nil || !self.overwritten.contains(key)
    }
  }

  /// To be called when the files were changed by another app or device.
  func reset() {
    self.live.endAll()
    self.lock.withLock {
      self.digests = [:]
      self.kept = [:]
      self.liveDigests = [:]
      self.overwritten = []
      self.removed = []
    }
  }

  /// To be called when the catalog has changed. Returns the keys of the assets whose data differs.
  func update(from old: AssetCatalog, to new: AssetCatalog) -> Set<String> {
    let names = Set((old.entries + new.entries).filter { entry in
      guard let old = old[entry.name], let new = new[entry.name] else {
        return true
      }
      return !old.hasSameData(as: new)
    }.map { AssetCatalog.key($0.name) })
    self.lock.withLock {
      for name in names {
        if let entry = new[name] {
          self.digests[name] = entry.digest ?? self.kept[name]
          self.removed.remove(name)
        } else {
          self.digests[name] = nil
          self.removed.insert(name)
        }
      }
    }
    return names
  }

  /// The data of new and changed assets by their keys
  var newAssets: [String: Data] {
    return self.lock.withLock {
      self.digests.compactMapValues { self.data[$0] }
    }
  }

  func data(ofAsset name: String) throws -> Data {
    if let data = try self.live.data(ofAsset: name) {
      return data
    }
    let key = AssetCatalog.key(name)
    let (data, isRemoved) = self.lock.withLock {
      (self.digests[key].flatMap { self.data[$0] }, self.removed.contains(key))
    }
    if let data {
      return data
    }
    guard let saved = self.saved, !isRemoved else {
      throw WorkbookBundle.BundleError.missingPart(.asset(name))
    }
    return try saved.data(ofAsset: name)
  }
}
