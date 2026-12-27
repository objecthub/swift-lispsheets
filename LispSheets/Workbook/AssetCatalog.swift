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
  }

  private var entriesByKey: [String: Entry] = [:]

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
  }

  mutating func remove(_ name: String) {
    self.entriesByKey[AssetCatalog.key(name)] = nil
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

nonisolated extension String {

  /// Appends a number, before the extension, if the name is used.
  func unusedName(isUsed: (String) -> Bool) -> String {
    let fileExtension = (self as NSString).pathExtension
    let base = (self as NSString).deletingPathExtension
    var (result, number) = (self, 2)
    while isUsed(result) {
      result = "\(base)\(number)" + (fileExtension.isEmpty ? "" : "." + fileExtension)
      number += 1
    }
    return result
  }
}
