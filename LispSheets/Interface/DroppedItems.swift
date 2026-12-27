//
//  DroppedItems.swift
//  LispSheets
//

import Foundation
import UniformTypeIdentifiers

///
/// What the user drops onto the cells or onto the list of the assets
///
enum DroppedItems {

  /// Reads the dropped files and folders. Images from apps that provide no file get a name.
  static func files(_ providers: [NSItemProvider]) async throws -> [ImportedFile] {
    var files: [ImportedFile] = []
    for provider in providers {
      if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
         let url = await self.url(of: provider) {
        files += try await Task.detached { try ImportedFile.read([url]) }.value
      } else if let type = self.type(of: provider), let data = await self.data(of: provider, type) {
        if type.conforms(to: .image), let image = ImageFile(data, name: provider.suggestedName) {
          let file = provider.suggestedName == nil ? image.compressed : image
          files.append(ImportedFile(path: file.name, data: file.data))
        } else {
          var name = provider.suggestedName ?? "File"
          if (name as NSString).pathExtension.isEmpty,
             let suffix = type.preferredFilenameExtension {
            name += "." + suffix
          }
          files.append(ImportedFile(path: name, data: data))
        }
      }
    }
    return files
  }

  /// Images also come with other types, such as the address of the image in a browser.
  private static func type(of provider: NSItemProvider) -> UTType? {
    let types = provider.registeredContentTypes
    return types.first { $0.conforms(to: .image) } ??
      types.first { $0.conforms(to: .data) && !$0.conforms(to: .url) }
  }

  private static func url(of provider: NSItemProvider) async -> URL? {
    return await withCheckedContinuation { continuation in
      _ = provider.loadObject(ofClass: URL.self) { url, _ in
        continuation.resume(returning: url)
      }
    }
  }

  static func data(of provider: NSItemProvider, _ type: UTType) async -> Data? {
    return await withCheckedContinuation { continuation in
      _ = provider.loadDataRepresentation(for: type) { data, _ in
        continuation.resume(returning: data)
      }
    }
  }
}
