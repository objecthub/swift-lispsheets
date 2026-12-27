//
//  DroppedItems.swift
//  LispSheets
//

import SwiftUI
import UniformTypeIdentifiers

///
/// An asset or a folder that the user drags from the list of the assets
///
struct DraggedAsset: Codable, Transferable {
  /// Identifies the model of the workbook
  let workbook: UUID
  let path: String

  static var transferRepresentation: some TransferRepresentation {
    CodableRepresentation(contentType: .lispSheetsAsset).visibility(.ownProcess)
  }

  /// Fails if the asset belongs to another workbook.
  func checked(for model: WorkbookModel) throws -> DraggedAsset {
    guard self.workbook == model.id else {
      throw WorkbookModel.ModelError.assetOfOtherWorkbook
    }
    return self
  }
}

///
/// What the user drops onto the cells or onto the list of the assets. These functions have to be
/// called while the drop is handled, since some apps only provide their files until it ends. So
/// they start to load everything at once, and return a task for the result.
///
enum DroppedItems {

  /// Returns nil if no asset was dropped.
  static func asset(_ providers: [NSItemProvider]) -> Task<DraggedAsset?, Never>? {
    let type = UTType.lispSheetsAsset
    guard let provider = providers.first(where: {
      $0.hasItemConformingToTypeIdentifier(type.identifier)
    }) else {
      return nil
    }
    let data = self.data(of: provider, type)
    return Task {
      await data.value.flatMap { try? JSONDecoder().decode(DraggedAsset.self, from: $0) }
    }
  }

  /// Reads the dropped files and folders. Images from apps that provide no file get a name.
  static func files(_ providers: [NSItemProvider]) -> Task<[ImportedFile], Error> {
    let loads = providers.map { provider in
      Task.immediate {
        try await self.files(of: provider)
      }
    }
    return Task {
      var files: [ImportedFile] = []
      for load in loads {
        files += try await load.value
      }
      return files
    }
  }

  private static func data(of provider: NSItemProvider, _ type: UTType) -> Task<Data?, Never> {
    return Task.immediate {
      await withCheckedContinuation { continuation in
        _ = provider.loadDataRepresentation(for: type) { data, _ in
          continuation.resume(returning: data)
        }
      }
    }
  }

  private static func files(of provider: NSItemProvider) async throws -> [ImportedFile] {
    if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
       let url = await self.url(of: provider) {
      return try await Task.detached { try ImportedFile.read([url]) }.value
    }
    guard let type = self.type(of: provider),
          let (file, isOriginal) = await self.file(of: provider, type), let data = file.data else {
      return []
    }
    if isOriginal {
      return [file]
    }
    if type.conforms(to: .image), let image = ImageFile(data, name: provider.suggestedName) {
      let file = provider.suggestedName == nil ? image.compressed : image
      return [ImportedFile(path: file.name, data: file.data)]
    }
    var name = provider.suggestedName ?? "File"
    if (name as NSString).pathExtension.isEmpty, let suffix = type.preferredFilenameExtension {
      name += "." + suffix
    }
    return [ImportedFile(path: name, data: data)]
  }

  /// Images also come with other types, such as the address of the image in a browser.
  private static func type(of provider: NSItemProvider) -> UTType? {
    let types = provider.registeredContentTypes
    return types.first { $0.conforms(to: .image) } ??
      types.first { $0.conforms(to: .data) && !$0.conforms(to: .url) }
  }

  /// Returns the content of a provider. If it is the dropped file itself and not a copy, this also
  /// provides its name. On macOS, providers of files often only have the type of the content.
  private static func file(of provider: NSItemProvider,
                           _ type: UTType) async -> (ImportedFile, isOriginal: Bool)? {
    return await withCheckedContinuation { continuation in
      _ = provider.loadFileRepresentation(for: type, openInPlace: true) { url, isInPlace, _ in
        let file = url.flatMap { try? ImportedFile.read([$0]).first }
        continuation.resume(returning: file.map { ($0, isOriginal: isInPlace) })
      }
    }
  }

  private static func url(of provider: NSItemProvider) async -> URL? {
    return await withCheckedContinuation { continuation in
      _ = provider.loadObject(ofClass: URL.self) { url, _ in
        continuation.resume(returning: url)
      }
    }
  }
}
