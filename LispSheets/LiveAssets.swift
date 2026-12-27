//
//  LiveAssets.swift
//  LispSheets
//

import Foundation
import LispKit

///
/// The files that programs get from `live-asset-path`. There is one for each asset. In contrast to
/// the files from `asset-path`, they stay until the programs run again, and changes count at once,
/// even if the program fails. While there is a live file, its content is the data of the asset.
///
/// The document gets the data when it is saved. The object can be used by any thread.
///
nonisolated final class LiveAssets: @unchecked Sendable {

  /// The data of a live file that has changed
  nonisolated struct Content: Sendable {
    let name: String
    let data: Data
    let digest: String
  }

  /// Tells why the content of a live file could not be read
  nonisolated struct Failure: Sendable {
    let name: String
    let message: String
  }

  private nonisolated struct LiveFile {
    /// Knows which content was collected last
    var file: AssetFiles.File
    /// The state of the file when tables and formulas were told last
    var followed: AssetFiles.File.State
  }

  private let lock = NSLock()

  /// Reading files takes time, in which the other methods can still be called
  private let readingLock = NSLock()

  private var folder = AssetFiles()

  /// By the keys of the assets (see `AssetCatalog.key`)
  private var files: [String: LiveFile] = [:]

  /// What was read, but not collected yet
  private var contents: [String: Content] = [:]

  /// The files that could not be read the last time, for example since a program has locked a
  /// database
  private var failures: [String: Failure] = [:]

  /// Did a file change since the last call of `takeChange`?
  private var hasChanged = false

  // MARK: - Files

  /// Is there a live file for an asset? The program may not have created it yet.
  func contains(_ name: String) -> Bool {
    return self.lock.withLock { self.files[AssetCatalog.key(name)] != nil }
  }

  /// The names of all assets whose live file exists
  var names: [String] {
    return self.lock.withLock { self.files.values.map(\.file) }.filter(\.exists).map(\.name)
  }

  /// Returns the live file of an asset if it exists.
  func url(ofAsset name: String) -> URL? {
    return self.file(ofAsset: name)?.url
  }

  private func file(ofAsset name: String) -> AssetFiles.File? {
    let file = self.lock.withLock { self.files[AssetCatalog.key(name)]?.file }
    return file.flatMap { $0.exists ? $0 : nil }
  }

  /// Returns the live file of an asset, and creates it with `data` if needed. The file does not
  /// exist if there is no data. The program can create it then.
  func open(_ name: String, data: () throws -> Data?) throws -> URL {
    let key = AssetCatalog.key(name)
    let (known, folder) = self.lock.withLock { (self.files[key]?.file, self.folder) }
    if let known, known.exists {
      return known.url
    }
    var file = try known ?? folder.makeFile(forAsset: name)
    if let data = try data() {
      try file.write(data)
    }
    self.lock.withLock {
      self.files[key] = LiveFile(file: file, followed: file.currentState)
    }
    return file.url
  }

  /// Returns the content of the live file of an asset if it exists.
  func data(ofAsset name: String) throws -> Data? {
    return try self.file(ofAsset: name)?.data()
  }

  /// Returns a text that is different after the live file has changed.
  func version(ofAsset name: String) -> String? {
    return self.file(ofAsset: name)?.currentState.description
  }

  // MARK: - Changes

  /// Returns the keys of the assets whose live file has changed since the last call.
  func follow() -> Set<String> {
    return self.lock.withLock {
      var keys: Set<String> = []
      for (key, live) in self.files {
        let state = live.file.currentState
        if state != live.followed {
          self.files[key]?.followed = state
          self.hasChanged = true
          keys.insert(key)
        }
      }
      return keys
    }
  }

  /// Has `follow` found a change since the last call?
  func takeChange() -> Bool {
    return self.lock.withLock {
      defer {
        self.hasChanged = false
      }
      return self.hasChanged
    }
  }

  /// Reads the files that have changed since they were collected. This can be done in the
  /// background, so that `collect` is fast. If a database is locked, `failures` contains it, and it
  /// is read the next time.
  func prepare() {
    self.readingLock.withLock {
      for (key, live) in self.lock.withLock({ self.files }) {
        var file = live.file
        let data: Data?
        do {
          data = try file.changedData()
        } catch let error {
          let failure = Failure(name: file.name, message: LiveAssets.message(of: error))
          self.lock.withLock {
            if self.files[key]?.file.url == file.url {
              self.failures[key] = failure
              // The document has to be saved again after the next program
              self.hasChanged = true
            }
          }
          continue
        }
        self.lock.withLock {
          self.failures[key] = nil
        }
        guard let data else {
          continue
        }
        let content = Content(name: file.name, data: data,
                              digest: WorkbookAssets.digest(of: data))
        self.lock.withLock {
          // The file may not be live any more
          if self.files[key]?.file.url == file.url {
            self.files[key]?.file = file
            self.contents[key] = content
          }
        }
      }
    }
  }

  private static func message(of error: Error) -> String {
    return (error as? RuntimeError)?.message ?? error.localizedDescription
  }

  /// Returns the contents of the files that have changed since the last call, and those files that
  /// could not be read.
  func collect() -> (contents: [Content], failures: [Failure]) {
    self.prepare()
    return self.lock.withLock {
      defer {
        self.contents = [:]
      }
      return (self.contents.sorted { $0.key < $1.key }.map(\.value),
              self.failures.sorted { $0.key < $1.key }.map(\.value))
    }
  }

  // MARK: - Ending

  /// From now on, the live files of these assets have no effect any more. They are not removed,
  /// since programs may still use them. Returns false if there were none.
  func end(_ names: [String]) -> Bool {
    return self.lock.withLock {
      var hasEnded = false
      for name in names {
        let key = AssetCatalog.key(name)
        hasEnded = self.files.removeValue(forKey: key) != nil || hasEnded
        self.contents[key] = nil
        self.failures[key] = nil
      }
      return hasEnded
    }
  }

  /// Removes all files.
  func endAll() {
    self.lock.withLock {
      self.files = [:]
      self.contents = [:]
      self.failures = [:]
      self.hasChanged = false
      // This removes the old folder
      self.folder = AssetFiles()
    }
  }
}
