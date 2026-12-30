//
//  ImageFile.swift
//  LispSheets
//

import Foundation
import ImageIO
import LispKitCS
import UniformTypeIdentifiers

///
/// An image as a file, e.g. from the clipboard
///
nonisolated struct ImageFile: Hashable, Sendable {
  /// A name that an asset can have, with an extension
  let name: String
  let data: Data
  let type: UTType

  /// Returns nil if `data` is no image that both macOS and iOS can show. An image without a usable
  /// `name` is called `Image`.
  init?(_ data: Data, name: String? = nil) {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          CGImageSourceGetCount(source) > 0,
          let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
          type.conforms(to: .image) else {
      return nil
    }
    var name = name?.precomposedStringWithCanonicalMapping ?? ""
    if !AssetCatalog.isValid(name) || name.contains("/") {
      name = "Image"
    }
    let nameType = UTType(filenameExtension: (name as NSString).pathExtension)
    if !(nameType?.conforms(to: .image) ?? false) {
      name += "." + (type.preferredFilenameExtension ?? "png")
    }
    self.name = name
    self.data = data
    self.type = type
  }

  /// The image as PNG if it is in the format TIFF. Apps use TIFF for images without a file, and
  /// such images can be very large.
  var compressed: ImageFile {
    return self.type == .tiff ? self.png ?? self : self
  }

  /// The same image in the format PNG; nil if it cannot be converted
  var png: ImageFile? {
    guard self.type != .png else {
      return self
    }
    let data = NSMutableData()
    guard let source = CGImageSourceCreateWithData(self.data as CFData, nil),
          let destination = CGImageDestinationCreateWithData(
            data, UTType.png.identifier as CFString, 1, nil) else {
      return nil
    }
    CGImageDestinationAddImageFromSource(destination, source, 0, nil)
    guard CGImageDestinationFinalize(destination) else {
      return nil
    }
    let base = (self.name as NSString).deletingPathExtension
    return ImageFile(data as Data, name: base + ".png")
  }
}

///
/// The assets that formulas refer to by name, as in `=image-asset("Logo.png")`. Names that a
/// formula computes are not found.
///
nonisolated enum AssetReference {

  /// Matches both syntaxes: `image-asset("Logo.png")` and `(image-asset "Logo.png")`, and the same
  /// for `read-asset` and `asset-path`
  private static var call: Regex<(Substring, Substring)> {
    return #/(?:(?:image|read)-asset|asset-path)[\s\(]*"((?:[^"\\]|\\.)*)"/#
  }

  /// Matches a formula that just loads an image. The size can have limits, which are numbers,
  /// `false`, `#f` or references such as `B1` and `Data.$B$1`.
  private static var image: Regex<(Substring, Substring)> {
    return #/
      \s* \(? \s* image-asset [\s\(]* "((?:[^"\\]|\\.)*)"
      (?:
        (?: \s*,\s* | \s+ )
        (?:
          \d+(?:\.\d*)? | \.\d+ | false | \#f |
          (?: (?:[\p{L}_][\p{L}\d_\-]*|`[^`]+`) \. )? \$?[A-Za-z]{1,3}\$?\d+ |
          \|[^\|]+\.\$?[A-Za-z]{1,3}\$?\d+\|
        )
      ){0,2}
      \s* \) \s*
    /#
  }

  /// Returns the formula that loads an image.
  static func formula(forImage asset: String) -> CellContent {
    return .formula("image-asset(\"\(self.escaped(asset))\")", syntax: .cs)
  }

  /// Returns the names of all assets to which the formula in a cell refers.
  static func names(in content: CellContent?) -> [String] {
    // The regular expression is slow for many formulas
    guard case .formula(let source, _) = content, source.contains("asset") else {
      return []
    }
    return source.matches(of: self.call).map { self.unescaped($0.output.1) }
  }

  /// Returns the name of the asset if a cell just shows an image.
  static func image(of content: CellContent?) -> String? {
    guard case .formula(let source, _) = content else {
      return nil
    }
    return source.wholeMatch(of: self.image).map { self.unescaped($0.output.1) }
  }

  /// Replaces names of assets. `names` contains the new ones by the keys of the old ones (see
  /// `AssetCatalog.key`).
  static func renaming(_ names: [String: String], in content: CellContent) -> CellContent {
    guard case .formula(let source, let syntax) = content, !names.isEmpty,
          source.contains("asset") else {
      return content
    }
    let new = source.replacing(self.call) { match -> String in
      let (call, name) = match.output
      guard let new = names[AssetCatalog.key(self.unescaped(name))] else {
        return String(call)
      }
      // The name and a quote are at the end
      return String(call.dropLast(name.count + 1)) + self.escaped(new) + "\""
    }
    return .formula(new, syntax: syntax)
  }

  /// Does code contain the name of an asset in quotes? `keys` are the keys of the names.
  static func isMentioned(_ keys: Set<String>, in source: String?) -> Bool {
    guard let source, source.utf8.contains(UInt8(ascii: "\"")) else {
      return false
    }
    // This does not have to know which quotes start a string, since a name between two strings does
    // no harm. A quote after a backslash belongs to a string or is a character.
    var text = ""
    var isEscaped = false
    for char in source {
      if char == "\"" && !isEscaped {
        if keys.contains(AssetCatalog.key(self.unescaped(text[...]))) {
          return true
        }
        text = ""
      } else {
        text.append(char)
      }
      isEscaped = char == "\\" && !isEscaped
    }
    return false
  }

  private static func escaped(_ name: String) -> String {
    return name.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"")
  }

  private static func unescaped(_ name: Substring) -> String {
    return String(name).replacing(#/\\(["\\])/#) { $0.output.1 }
  }
}
