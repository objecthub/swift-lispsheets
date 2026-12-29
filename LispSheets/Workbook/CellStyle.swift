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
  var font: String? = nil {
    didSet { self.automatic.remove(.font) }
  }
  /// The size of the font in points
  var size: Double? = nil {
    didSet { self.automatic.remove(.size) }
  }
  var bold: Bool? = nil
  var italic: Bool? = nil
  var underline: Bool? = nil
  var strikethrough: Bool? = nil
  /// The color of the text; without one, it follows light and dark mode
  var color: StyleColor? = nil {
    didSet { self.automatic.remove(.color) }
  }
  var background: StyleColor? = nil {
    didSet { self.automatic.remove(.background) }
  }
  var align: Alignment? = nil {
    didSet { self.automatic.remove(.align) }
  }
  var valign: VerticalAlignment? = nil
  var wrap: Bool? = nil
  var format: ValueFormat? = nil {
    didSet { self.automatic.remove(.format) }
  }
  var borders: CellBorders? = nil
  /// The properties that are automatic although a less specific style may have a value for them.
  /// They have no value here, and setting one, also to nil, removes them. Only those in
  /// `StyleProperties.withoutNeutralValue` can be in it: the others have a value for this, e.g.
  /// false.
  var automatic: StyleProperties = []
  var unknown = UnknownFields()

  var isEmpty: Bool {
    return self == CellStyle()
  }

  /// The properties that the style has, also those that are automatic; without the borders
  var ownProperties: StyleProperties {
    return self.properties.union(self.automatic)
  }

  /// The properties with a value; without the borders
  var properties: StyleProperties {
    return self.properties { _ in true }
  }

  /// The properties with a value that differs from the automatic look; without the borders
  var visibleProperties: StyleProperties {
    return self.properties { $0 }
  }

  /// Returns the properties with a value for which `includes` is true. It gets whether the value
  /// differs from the automatic look.
  private func properties(where includes: (Bool) -> Bool) -> StyleProperties {
    var result: StyleProperties = []
    func add<T: Equatable>(_ property: StyleProperties, _ value: T?, neutral: T? = nil) {
      if let value, includes(value != neutral) {
        result.insert(property)
      }
    }
    add(.font, self.font)
    add(.size, self.size)
    add(.bold, self.bold, neutral: false)
    add(.italic, self.italic, neutral: false)
    add(.underline, self.underline, neutral: false)
    add(.strikethrough, self.strikethrough, neutral: false)
    add(.color, self.color)
    add(.background, self.background)
    add(.align, self.align)
    add(.valign, self.valign, neutral: .middle)
    add(.wrap, self.wrap, neutral: false)
    add(.format, self.format)
    return result
  }

  /// Sets the properties that `other` has. Borders are merged edge by edge.
  mutating func merge(_ other: CellStyle) {
    let automatic = self.automatic.subtracting(other.ownProperties).union(other.automatic)
    self.remove(other.automatic)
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
    self.automatic = automatic
    if let borders = other.borders {
      var merged = self.borders ?? CellBorders()
      merged.merge(borders)
      self.borders = merged
    }
  }

  /// Removes properties, so that they come from a less specific style.
  mutating func remove(_ properties: StyleProperties) {
    func remove<T>(_ property: StyleProperties, _ path: WritableKeyPath<CellStyle, T?>) {
      if properties.contains(property) {
        self[keyPath: path] = nil
      }
    }
    remove(.font, \.font)
    remove(.size, \.size)
    remove(.bold, \.bold)
    remove(.italic, \.italic)
    remove(.underline, \.underline)
    remove(.strikethrough, \.strikethrough)
    remove(.color, \.color)
    remove(.background, \.background)
    remove(.align, \.align)
    remove(.valign, \.valign)
    remove(.wrap, \.wrap)
    remove(.format, \.format)
  }

  /// Makes properties automatic, whatever the less specific styles are.
  mutating func setAutomatic(_ properties: StyleProperties) {
    self.remove(properties)
    for (property, path) in [(StyleProperties.bold, \CellStyle.bold), (.italic, \.italic),
                             (.underline, \.underline), (.strikethrough, \.strikethrough),
                             (.wrap, \.wrap)] where properties.contains(property) {
      self[keyPath: path] = false
    }
    if properties.contains(.valign) {
      self.valign = .middle
    }
    self.automatic.formUnion(properties.intersection(.withoutNeutralValue))
  }

  /// Makes properties automatic. Only those are stored that are visible in the less specific
  /// styles, which `defaults` contains.
  mutating func reset(_ properties: StyleProperties, over defaults: StyleProperties) {
    self.remove(properties)
    self.setAutomatic(properties.intersection(defaults))
  }
}

///
/// Properties of a style, without the borders
///
nonisolated struct StyleProperties: OptionSet, Hashable, Sendable {
  let rawValue: Int

  static let font = StyleProperties(rawValue: 1 << 0)
  static let size = StyleProperties(rawValue: 1 << 1)
  static let bold = StyleProperties(rawValue: 1 << 2)
  static let italic = StyleProperties(rawValue: 1 << 3)
  static let underline = StyleProperties(rawValue: 1 << 4)
  static let strikethrough = StyleProperties(rawValue: 1 << 5)
  static let color = StyleProperties(rawValue: 1 << 6)
  static let background = StyleProperties(rawValue: 1 << 7)
  static let align = StyleProperties(rawValue: 1 << 8)
  static let valign = StyleProperties(rawValue: 1 << 9)
  static let wrap = StyleProperties(rawValue: 1 << 10)
  static let format = StyleProperties(rawValue: 1 << 11)

  static let all = StyleProperties(rawValue: (1 << 12) - 1)

  /// Those without a value that looks like the automatic one
  static let withoutNeutralValue: StyleProperties = [.font, .size, .color, .background, .align,
                                                     .format]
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
    /// Shows booleans as checkboxes, which the user can click
    case checkbox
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
