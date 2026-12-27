//
//  ImportedFile.swift
//  LispSheets
//

import Foundation

///
/// A file from outside of the workbook that becomes an asset
///
nonisolated struct ImportedFile: Hashable, Sendable {
  /// The name of the file, or its path if it was in a folder that the user has chosen
  let path: String
  /// Nil for a folder
  let data: Data?

  init(path: String, data: Data?) {
    // The Finder shows this character as a slash
    self.path = path.replacing(":", with: "-").precomposedStringWithCanonicalMapping
    self.data = data
  }

  /// Reads files, and folders with everything in them except for hidden files.
  static func read(_ urls: [URL]) throws -> [ImportedFile] {
    return try urls.flatMap { url in
      let isAccessing = url.startAccessingSecurityScopedResource()
      defer {
        if isAccessing {
          url.stopAccessingSecurityScopedResource()
        }
      }
      let name = url.lastPathComponent
      guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory ?? false else {
        return [ImportedFile(path: name, data: try Data(contentsOf: url))]
      }
      var files = [ImportedFile(path: name, data: nil)]
      let enumerator = FileManager.default.enumerator(atPath: url.path(percentEncoded: false))
      while let path = enumerator?.nextObject() as? String {
        let isHidden = path.split(separator: "/").contains { $0.hasPrefix(".") }
        let type = enumerator?.fileAttributes?[.type] as? FileAttributeType
        if !isHidden && (type == .typeRegular || type == .typeDirectory) {
          let data = type == .typeRegular ? try Data(contentsOf: url.appending(path: path)) : nil
          files.append(ImportedFile(path: name + "/" + path, data: data))
        }
      }
      return files.sorted { $0.path < $1.path }
    }
  }
}
