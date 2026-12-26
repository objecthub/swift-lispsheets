//
//  CellStyle.swift
//  LispSheets
//

import Foundation

///
/// How a cell looks. Every property is optional; a missing property comes from the defaults of
/// the row, the column, the sheet or the workbook.
///
nonisolated struct CellStyle: Hashable, Sendable {

  nonisolated enum Alignment: String, Sendable {
    case left
    case center
    case right
  }

  nonisolated enum VerticalAlignment: String, Sendable {
    case top
    case middle
    case bottom
  }

  /// The family of the font. An unknown font is shown as the system font, but kept.
  var font: String? = nil
  /// The size of the font in points
  var size: Double? = nil
  var bold: Bool? = nil
  var italic: Bool? = nil
  var underline: Bool? = nil
  var strikethrough: Bool? = nil
  /// The color of the text; without one, it follows light and dark mode
  var color: StyleColor? = nil
  var background: StyleColor? = nil
  var align: Alignment? = nil
  var valign: VerticalAlignment? = nil
  var wrap: Bool? = nil
  var format: ValueFormat? = nil
  var borders: CellBorders? = nil
  var unknown = UnknownFields()

  var isEmpty: Bool {
    return self == CellStyle()
  }

  /// Sets the properties that `other` has. Borders are merged edge by edge.
  mutating func merge(_ other: CellStyle) {
    self.font = other.font ?? self.font
    self.size = other.size ?? self.size
    self.bold = other.bold ?? self.bold
    self.italic = other.italic ?? self.italic
    self.underline = other.underline ?? self.underline
    self.strikethrough = other.strikethrough ?? self.strikethrough
    self.color = other.color ?? self.color
    self.background = other.background ?? self.background
    self.align = other.align ?? self.align
    self.valign = other.valign ?? self.valign
    self.wrap = other.wrap ?? self.wrap
    self.format = other.format ?? self.format
    if let borders = other.borders {
      var merged = self.borders ?? CellBorders()
      merged.merge(borders)
      self.borders = merged
    }
  }
}

///
/// An sRGB color
///
nonisolated struct StyleColor: Hashable, Sendable, CustomStringConvertible {
  var red: UInt8
  var green: UInt8
  var blue: UInt8
  var alpha: UInt8 = 255

  init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
    self.red = red
    self.green = green
    self.blue = blue
    self.alpha = alpha
  }

  /// Parses `#RRGGBB` or `#RRGGBBAA`.
  init?(_ text: String) {
    let digits = text.utf8.dropFirst()
    guard text.utf8.first == UInt8(ascii: "#"), digits.count == 6 || digits.count == 8,
          digits.allSatisfy({ Character(Unicode.Scalar($0)).isHexDigit }),
          let value = UInt32(text.dropFirst(), radix: 16) else {
      return nil
    }
    self.init(rgba: digits.count == 6 ? value << 8 | 0xFF : value)
  }

  /// The components as `0xRRGGBBAA`
  var rgba: UInt32 {
    return UInt32(self.red) << 24 | UInt32(self.green) << 16 | UInt32(self.blue) << 8 |
      UInt32(self.alpha)
  }

  init(rgba: UInt32) {
    self.init(red: UInt8(rgba >> 24),
              green: UInt8(rgba >> 16 & 0xFF),
              blue: UInt8(rgba >> 8 & 0xFF),
              alpha: UInt8(rgba & 0xFF))
  }

  /// The color as `#RRGGBB`, or `#RRGGBBAA` if it is not opaque
  var description: String {
    let bytes = [self.red, self.green, self.blue] + (self.alpha == 255 ? [] : [self.alpha])
    return "#" + bytes.map {
      ($0 < 16 ? "0" : "") + String($0, radix: 16, uppercase: true)
    }.joined()
  }
}

///
/// How numbers and dates are shown
///
nonisolated struct ValueFormat: Hashable, Sendable {

  nonisolated enum Kind: String, Sendable {
    case number
    case percent
    case scientific
    case currency
    case date
  }

  /// The highest number of decimals
  static let maxDecimals = 30

  var kind: Kind
  /// The number of decimals
  var decimals: Int? = nil
  /// Are thousands separated?
  var grouping: Bool? = nil
  /// The ISO 4217 code of the currency, e.g. `CHF`
  var currency: String? = nil
  /// The pattern for dates, e.g. `dd.MM.yyyy`
  var pattern: String? = nil
  var unknown = UnknownFields()

  init(_ kind: Kind) {
    self.kind = kind
  }
}

nonisolated struct CellBorders: Hashable, Sendable {

  nonisolated struct Edge: Hashable, Sendable {
    /// Without a color, the border follows light and dark mode
    var color: StyleColor? = nil
    var width: Double = 1
    var unknown = UnknownFields()
  }

  var top: Edge? = nil
  var left: Edge? = nil
  var bottom: Edge? = nil
  var right: Edge? = nil
  var unknown = UnknownFields()

  mutating func merge(_ other: CellBorders) {
    self.top = other.top ?? self.top
    self.left = other.left ?? self.left
    self.bottom = other.bottom ?? self.bottom
    self.right = other.right ?? self.right
  }
}
