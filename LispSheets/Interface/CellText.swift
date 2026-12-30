//
//  CellText.swift
//  LispSheets
//

import SwiftUI
#if os(macOS)
import AppKit
typealias PlatformFont = NSFont
#else
import UIKit
typealias PlatformFont = UIFont
#endif

///
/// A text that has to be measured. This takes time and does not need the main thread. Fonts do not
/// change, so they can be shared.
///
nonisolated struct TextBlock: @unchecked Sendable {
  let text: String
  let font: PlatformFont
  /// The width of its lines
  let width: CGFloat
  /// The space above and below the text, together
  let margin: CGFloat

  /// The height of a row for the text
  var height: Double {
    return CellText.size(of: self.text, self.font, inWidth: self.width).height.rounded(.up) +
      self.margin
  }
}

///
/// The text or image that a cell shows, and how much space it needs
///
struct CellText {

  /// Shown instead of an error; the message is below the grid
  static let error = CellSearch.error

  static let defaultFontSize: CGFloat = 13

  /// The space at the left and right of the text
  nonisolated static let padding: CGFloat = 4

  /// The space above and below the text, together
  nonisolated static let rowMargin: CGFloat = 4
  private static let buttonMargin: CGFloat = 8

  /// The space around an image, so that it does not cover the borders
  static let imagePadding: CGFloat = 2

  /// The size of the widest column that fits to its content
  private static let maxWidth: CGFloat = 600

  /// The value in the format of the cell; empty if there is an error
  let text: String
  /// Shown instead of the text
  let image: CellImage?
  /// Is the text the title of a button?
  let isButton: Bool
  /// Shown instead of the text if the cell has the format for checkboxes
  let checkbox: Bool?
  private let hasError: Bool
  private let style: CellStyle

  init(_ state: CellState?, style: CellStyle, locale: String?) {
    self.style = style
    self.hasError = state?.error != nil
    self.image = state?.image
    self.isButton = state?.button != nil && state?.error == nil
    self.checkbox = style.format?.kind == .checkbox && state?.error == nil ? state?.boolean : nil
    if let value = state?.value, let format = style.format,
       let text = ValueFormatter.shared.text(value, format, locale: locale) {
      self.text = text
    } else {
      self.text = state?.text ?? ""
    }
  }

  /// The width of a column for this text in one line, or for the image
  var width: Double {
    if let image = self.image {
      return min(image.size.width.rounded(.up) + 2 * CellText.imagePadding, CellText.maxWidth)
    } else if self.checkbox != nil {
      return CheckboxFace.size(for: self.style) + 2 * CheckboxFace.padding.width
    }
    let width = self.size(inWidth: .greatestFiniteMagnitude).width
    return min(width.rounded(.up) + 2 * self.horizontalPadding + 2, CellText.maxWidth)
  }

  /// The height of a row for this text or image if the column has the given width
  func height(inWidth width: CGFloat) -> Double {
    return self.fixedHeight(inWidth: width) ?? self.block(inWidth: width, self.font).height
  }

  /// The height of a row for an image or a checkbox; nil if text has to be measured
  func fixedHeight(inWidth width: CGFloat) -> Double? {
    if let image = self.image {
      let space = CGSize(width: width - 2 * CellText.imagePadding, height: .greatestFiniteMagnitude)
      return image.size(fitting: space).height.rounded(.up) + 2 * CellText.imagePadding
    } else if self.checkbox != nil {
      return CheckboxFace.size(for: self.style) + 2 * CheckboxFace.padding.height
    }
    return nil
  }

  /// The text whose height determines the one of the row. `font` is the one of the style.
  func block(inWidth width: CGFloat, _ font: PlatformFont) -> TextBlock {
    let isWrapped = self.style.wrap ?? false
    return TextBlock(text: self.measuredText, font: font,
                     width: isWrapped ? max(1, width - 2 * self.horizontalPadding) :
                       .greatestFiniteMagnitude,
                     margin: CellText.margin(isButton: self.isButton))
  }

  static func margin(isButton: Bool) -> CGFloat {
    return isButton ? CellText.buttonMargin : CellText.rowMargin
  }

  private var horizontalPadding: CGFloat {
    return self.isButton ? ButtonFace.margin + ButtonFace.padding : CellText.padding
  }

  private var measuredText: String {
    var text = self.hasError ? CellText.error : self.text
    if self.isButton && !(self.style.wrap ?? false) {
      // A button shows only one line
      text = String(text.prefix { !$0.isNewline })
    } else if text.last?.isNewline ?? false {
      // The last line is empty
      text += " "
    }
    return text
  }

  private func size(inWidth width: CGFloat) -> CGSize {
    return CellText.size(of: self.measuredText, self.font, inWidth: width)
  }

  /// The lines of a text that is not wrapped; nil if there is only one
  static func lines(of text: String) -> [String]? {
    guard text.contains(where: \.isNewline) else {
      return nil
    }
    return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      .map { String($0) }
  }

  /// Where a value is in its cell: at the left, in the center, or at the right
  static func alignment(of state: CellState?, _ style: CellStyle) -> HorizontalAlignment {
    switch style.align {
      case .left:
        return .leading
      case .center:
        return .center
      case .right:
        return .trailing
      case nil:
        // Booleans are in the center with and without a checkbox
        if state?.image != nil || state?.boolean != nil || state?.button != nil {
          return .center
        }
        // Numbers and dates are aligned to the right. Text is never a number, even if it looks
        // like one.
        return state?.value != nil ? .trailing : .leading
    }
  }

  /// The size of a text whose lines have at most the given width
  nonisolated static func size(of text: String,
                               _ font: PlatformFont,
                               inWidth width: CGFloat) -> CGSize {
    let limits = CGSize(width: width, height: .greatestFiniteMagnitude)
    return (text as NSString).boundingRect(with: limits, options: [.usesLineFragmentOrigin],
                                           attributes: [.font: font], context: nil).size
  }

  #if os(macOS)
  private var font: NSFont {
    return CellText.font(for: self.style)
  }

  static func font(for style: CellStyle) -> NSFont {
    let size = style.size.map { CGFloat($0) } ?? CellText.defaultFontSize
    var font = style.font.flatMap { NSFont(name: $0, size: size) } ?? .systemFont(ofSize: size)
    let manager = NSFontManager.shared
    if style.bold ?? false {
      font = manager.convert(font, toHaveTrait: .boldFontMask)
    }
    if style.italic ?? false {
      font = manager.convert(font, toHaveTrait: .italicFontMask)
    }
    return font
  }

  static let fontFamilies = NSFontManager.shared.availableFontFamilies
  #else
  private var font: UIFont {
    return CellText.font(for: self.style)
  }

  static func font(for style: CellStyle) -> UIFont {
    let size = style.size.map { CGFloat($0) } ?? CellText.defaultFontSize
    let font = style.font.flatMap { UIFont(name: $0, size: size) } ?? .systemFont(ofSize: size)
    var traits = font.fontDescriptor.symbolicTraits
    if style.bold ?? false {
      traits.insert(.traitBold)
    }
    if style.italic ?? false {
      traits.insert(.traitItalic)
    }
    return font.fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: 0) } ??
      font
  }

  static let fontFamilies = UIFont.familyNames.sorted()
  #endif
}
