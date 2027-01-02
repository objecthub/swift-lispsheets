//
//  AssetCatalog.swift
//  LispSheets
//

import Foundation

///
/// The assets of a workbook: names and sizes, but not the data, which stays in files.
///
/// The name of an asset is its path in the folder of the assets, e.g. `Images/Logo.png`. As on
/// most file systems, names are compared without regard to case and to the way in which
/// characters with accents are encoded.
///
nonisolated struct AssetCatalog: Hashable, Sendable {

  nonisolated struct Entry: Hashable, Sendable {
    var name: String
    /// The size in bytes, if known
    var size: Int? = nil
    /// The SHA-256 digest of the data, once it has been read
    var digest: String? = nil
    /// Programs cannot change or delete a locked asset, but the user can.
    var isLocked = false
    /// How the data is read as text; nil if this is detected
    var encoding: TextEncoding? = nil

    /// Are the name and the data the same, as far as this is known, and the way to read it?
    func hasSameData(as other: Entry) -> Bool {
      return self.name == other.name && self.size == other.size && self.digest == other.digest &&
        self.encoding == other.encoding
    }
  }

  private var entriesByKey: [String: Entry] = [:]

  /// The paths of all folders by their keys. A folder stays when its last asset is removed.
  private var foldersByKey: [String: String] = [:]

  init(_ entries: [Entry] = []) {
    for entry in entries {
      self.set(entry)
    }
  }

  /// The entries, sorted by name
  var entries: [Entry] {
    return self.entriesByKey.sorted { $0.key < $1.key }.map(\.value)
  }

  subscript(name: String) -> Entry? {
    return self.entriesByKey[AssetCatalog.key(name)]
  }

  /// Adds or replaces an entry.
  mutating func set(_ entry: Entry) {
    self.entriesByKey[AssetCatalog.key(entry.name)] = entry
    self.addFolder(AssetCatalog.folder(of: entry.name))
  }

  /// Locks or unlocks an asset if there is one with this name.
  mutating func setLocked(_ isLocked: Bool, _ name: String) {
    self.entriesByKey[AssetCatalog.key(name)]?.isLocked = isLocked
  }

  /// Sets how an asset is read as text if there is one with this name.
  mutating func setEncoding(_ encoding: TextEncoding?, _ name: String) {
    self.entriesByKey[AssetCatalog.key(name)]?.encoding = encoding
  }

  mutating func remove(_ name: String) {
    self.entriesByKey[AssetCatalog.key(name)] = nil
  }

  // MARK: - Folders

  /// The paths of all folders, sorted
  var folders: [String] {
    return self.foldersByKey.sorted { $0.key < $1.key }.map(\.value)
  }

  /// The paths of the folders that contain neither assets nor folders
  var emptyFolders: [String] {
    let used = Set((self.entries.map(\.name) + self.folders).map {
      AssetCatalog.key(AssetCatalog.folder(of: $0))
    })
    return self.folders.filter { !used.contains(AssetCatalog.key($0)) }
  }

  func hasFolder(_ path: String) -> Bool {
    return self.foldersByKey[AssetCatalog.key(path)] != nil
  }

  /// Is there an asset or a folder with this path?
  func contains(_ path: String) -> Bool {
    return self[path] != nil || self.hasFolder(path)
  }

  /// Adds a folder and those that contain it. The top level is no folder.
  mutating func addFolder(_ path: String) {
    var path = path
    while !path.isEmpty && !self.hasFolder(path) {
      self.foldersByKey[AssetCatalog.key(path)] = path
      path = AssetCatalog.folder(of: path)
    }
  }

  /// Returns the asset with this path, or all assets in the folder with this path.
  func entries(at path: String) -> [Entry] {
    return self.entries.filter { AssetCatalog.isPath($0.name, in: path) }
  }

  /// Returns the paths of the folder with this path and of all folders in it.
  func folders(at path: String) -> [String] {
    return self.folders.filter { AssetCatalog.isPath($0, in: path) }
  }

  /// Removes an asset, or a folder with everything in it.
  mutating func removeAll(at path: String) {
    for entry in self.entries(at: path) {
      self.remove(entry.name)
    }
    for folder in self.folders(at: path) {
      self.foldersByKey[AssetCatalog.key(folder)] = nil
    }
  }

  /// Returns the asset whose name `path` uses as the name of a folder.
  func file(blocking path: String) -> Entry? {
    var folder = AssetCatalog.folder(of: path)
    while !folder.isEmpty {
      if let entry = self[folder] {
        return entry
      }
      folder = AssetCatalog.folder(of: folder)
    }
    return nil
  }

  /// The path of the folder that contains something; empty for the top level
  static func folder(of path: String) -> String {
    return path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
  }

  /// Returns the path of something with the given name in a folder.
  static func path(_ name: String, in folder: String) -> String {
    return folder.isEmpty ? name : folder + "/" + name
  }

  /// Returns the path that `path` gets if `old`, which is the same or a folder around it, becomes
  /// `new`.
  static func path(_ path: String, movedFrom old: String, to new: String) -> String {
    let rest = path.split(separator: "/").dropFirst(old.split(separator: "/").count)
    return ([new] + rest.map { String($0) }).joined(separator: "/")
  }

  /// Is `path` the same as `folder`, or something in this folder?
  static func isPath(_ path: String, in folder: String) -> Bool {
    let (key, folderKey) = (self.key(path), self.key(folder))
    return key == folderKey || key.hasPrefix(folderKey + "/")
  }

  /// Two names denote the same asset if their keys are equal.
  static func key(_ name: String) -> String {
    return name.precomposedStringWithCanonicalMapping.lowercased()
      .precomposedStringWithCanonicalMapping
  }

  /// Can `name` be used on all file systems, and does it stay in the folder of the assets?
  static func isValid(_ name: String) -> Bool {
    let components = name.split(separator: "/", omittingEmptySubsequences: false)
    return components.allSatisfy { component in
      !component.isEmpty && component.utf8.count <= 255 && !component.hasPrefix(".") &&
        !component.unicodeScalars.contains {
          $0 == ":" || $0.properties.generalCategory == .control
        }
    }
  }
}

///
/// Provides the data of assets, e.g. of new and changed assets when a workbook is saved, or of
/// images that cells show. It can be called from any thread.
///
nonisolated protocol AssetStore: Sendable {
  func data(ofAsset name: String) throws -> Data
}

///
/// A file or a folder in the list of the assets
///
nonisolated struct AssetNode: Identifiable, Hashable, Sendable {
  let path: String
  /// Nil for a folder
  let entry: AssetCatalog.Entry?
  /// Nil for a file
  let children: [AssetNode]?

  var id: String {
    return AssetCatalog.key(self.path)
  }

  var name: String {
    return self.path.split(separator: "/").last.map { String($0) } ?? ""
  }

  var isFolder: Bool {
    return self.entry == nil
  }
}

nonisolated extension AssetCatalog {

  /// The files and folders at the top level: folders first, and each sorted by name
  var tree: [AssetNode] {
    var files: [String: [Entry]] = [:]
    var folders: [String: [String]] = [:]
    for entry in self.entries {
      files[AssetCatalog.key(AssetCatalog.folder(of: entry.name)), default: []].append(entry)
    }
    for folder in self.folders {
      folders[AssetCatalog.key(AssetCatalog.folder(of: folder)), default: []].append(folder)
    }
    func nodes(_ key: String) -> [AssetNode] {
      let nodes = [
        (folders[key] ?? []).map { folder in
          AssetNode(path: folder, entry: nil, children: nodes(AssetCatalog.key(folder)))
        },
        (files[key] ?? []).map { AssetNode(path: $0.name, entry: $0, children: nil) }
      ]
      return nodes.flatMap { nodes in
        nodes.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
      }
    }
    return nodes("")
  }

  /// Returns the file or folder with the given identifier.
  func node(_ id: String) -> AssetNode? {
    if let entry = self.entriesByKey[id] {
      return AssetNode(path: entry.name, entry: entry, children: nil)
    }
    return self.foldersByKey[id].map { AssetNode(path: $0, entry: nil, children: []) }
  }
}

nonisolated extension String {

  /// Appends a number, before the extension, if the name is used. Folders have no extension.
  func unusedName(hasExtension: Bool = true, isUsed: (String) -> Bool) -> String {
    let fileExtension = hasExtension ? (self as NSString).pathExtension : ""
    let base = hasExtension ? (self as NSString).deletingPathExtension : self
    var (result, number) = (self, 2)
    while isUsed(result) {
      result = "\(base)\(number)" + (fileExtension.isEmpty ? "" : "." + fileExtension)
      number += 1
    }
    return result
  }
}
