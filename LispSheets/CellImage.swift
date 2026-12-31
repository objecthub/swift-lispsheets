//
//  CellImage.swift
//  LispSheets
//
//  Created by Matthias Zenger on 26/12/2026.
//  Copyright © 2026 Matthias Zenger. All rights reserved.
//
//  Licensed under the Apache License, Version 2.0 (the "License");
//  you may not use this file except in compliance with the License.
//  You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
//  Unless required by applicable law or agreed to in writing, software
//  distributed under the License is distributed on an "AS IS" BASIS,
//  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//  See the License for the specific language governing permissions and
//  limitations under the License.
//

import CoreGraphics
import Foundation
import ImageIO
import LispKit
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

///
/// The picture of an image or drawing that a formula has returned. It is a copy, so a cell can show
/// it while code runs, which may change the original.
///
nonisolated struct CellImage: Hashable, @unchecked Sendable {

  /// Larger images are scaled down to this width or height in pixels, since cells are small.
  static let maxPixels: CGFloat = 2048

  /// A drawing has no size. What it draws to the right of or below this limit is cut off.
  static let maxDrawingSize = 1024

  let image: CGImage

  /// The size of the original in points
  let size: CGSize

  /// Returns nil for objects that are neither an image nor a drawing, and for empty ones.
  init?(_ object: NativeObject) {
    if let image = object as? NativeImage {
      self.init(image: image)
    } else if let drawing = object as? Drawing {
      self.init(drawing: drawing)
    } else {
      return nil
    }
  }

  private init?(image: NativeImage) {
    let size = image.imageSize
    guard size.width > 0 && size.height > 0 else {
      return nil
    }
    // Images that consist of shapes have no pixels
    let width = image.pixelSize.map(\.width) ?? 0
    let scale = min(width > 0 ? width / size.width : 2,
                    CellImage.maxPixels / max(size.width, size.height))
    let result = CellImage.render(size, scale: scale) {
      image.value.draw(in: CGRect(origin: .zero, size: size))
    }
    guard let result else {
      return nil
    }
    self.image = result
    self.size = size
  }

  /// The picture starts at the origin of the drawing and ends with the last point that was drawn.
  private init?(drawing: Drawing) {
    let limit = CGSize(width: CellImage.maxDrawingSize, height: CellImage.maxDrawingSize)
    guard let canvas = CellImage.render(limit, scale: 1, flipped: true, { drawing.draw() }),
          let size = CellImage.usedSize(of: canvas),
          let result = CellImage.render(size, scale: 2, flipped: true, { drawing.draw() }) else {
      return nil
    }
    self.image = result
    self.size = size
  }

  static func ==(lhs: CellImage, rhs: CellImage) -> Bool {
    return lhs.image === rhs.image && lhs.size == rhs.size
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(ObjectIdentifier(self.image))
  }

  /// Returns the size with which the image fits into `space`. It is never enlarged.
  func size(fitting space: CGSize) -> CGSize {
    let scale = max(0, min(1, space.width / self.size.width, space.height / self.size.height))
    return CGSize(width: self.size.width * scale, height: self.size.height * scale)
  }

  /// The image for other apps
  var png: Data? {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
      data, UTType.png.identifier as CFString, 1, nil) else {
      return nil
    }
    let dpi = 72 * CGFloat(self.image.width) / self.size.width
    CGImageDestinationAddImage(destination, self.image, [
      kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi
    ] as CFDictionary)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
  }

  // MARK: - Rendering

  /// Returns what `draw` draws into an area of `size` points. If `flipped` is true, the origin is
  /// at the top on macOS, too, as drawings expect it.
  private static func render(_ size: CGSize,
                             scale: CGFloat,
                             flipped: Bool = false,
                             _ draw: () -> Void) -> CGImage? {
    let width = max(1, Int((size.width * scale).rounded()))
    let height = max(1, Int((size.height * scale).rounded()))
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
      return nil
    }
    context.interpolationQuality = .high
    // The size in pixels is rounded
    context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
    #if os(macOS)
    if flipped {
      context.translateBy(x: 0, y: size.height)
      context.scaleBy(x: 1, y: -1)
    }
    let previous = NSGraphicsContext.current
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: flipped)
    defer {
      NSGraphicsContext.current = previous
    }
    #else
    // UIKit always expects the origin at the top
    context.translateBy(x: 0, y: size.height)
    context.scaleBy(x: 1, y: -1)
    UIGraphicsPushContext(context)
    defer {
      UIGraphicsPopContext()
    }
    #endif
    draw()
    return context.makeImage()
  }

  /// Returns the size of the area from the upper left corner to the last pixel that is not
  /// transparent; nil if there is none.
  private static func usedSize(of image: CGImage) -> CGSize? {
    guard let data = image.dataProvider?.data as Data? else {
      return nil
    }
    let (width, bytesPerRow) = (image.width, image.bytesPerRow)
    var (lastColumn, lastRow) = (-1, -1)
    data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
      for row in 0..<image.height {
        var column = width - 1
        // Alpha is the last of four components
        while column >= 0 && bytes[row * bytesPerRow + column * 4 + 3] == 0 {
          column -= 1
        }
        if column >= 0 {
          lastColumn = max(lastColumn, column)
          lastRow = row
        }
      }
    }
    return lastRow < 0 ? nil : CGSize(width: lastColumn + 1, height: lastRow + 1)
  }
}

// MARK: - Limiting the size

#if os(macOS)
typealias PlatformImage = NSImage
#else
typealias PlatformImage = UIImage
#endif

nonisolated extension PlatformImage {

  /// Returns the image with a size within the limits and the same pixels and proportions. A smaller
  /// image does not change.
  func limited(to limits: CGSize) -> PlatformImage {
    let size = self.size
    guard size.width > limits.width || size.height > limits.height else {
      return self
    }
    let scale = min(limits.width / size.width, limits.height / size.height)
    #if os(macOS)
    self.size = CGSize(width: size.width * scale, height: size.height * scale)
    return self
    #else
    return self.cgImage.map {
      UIImage(cgImage: $0, scale: self.scale / scale, orientation: self.imageOrientation)
    } ?? self
    #endif
  }
}
