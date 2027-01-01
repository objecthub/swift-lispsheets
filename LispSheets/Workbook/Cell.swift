//
//  Cell.swift
//  LispSheets
//

import Foundation
@preconcurrency import LispKitCS

nonisolated struct Cell: Hashable, Sendable {
  var content: CellContent?
  var style: CellStyle?
  var unknown = UnknownFields()

  init(_ content: CellContent? = nil, style: CellStyle? = nil) {
    self.content = content
    self.style = style
  }

  /// Does the cell not need to be stored?
  var isEmpty: Bool {
    return self.content == nil && (self.style?.isEmpty ?? true) && self.unknown.isEmpty
  }
}

///
/// The content of a cell. The document and the interpreter share the values.
///
nonisolated enum CellContent: Hashable, Sendable {
  /// `input` is what the user typed, if it differs from the standard form of the value
  /// (`CellValue.input`)
  case value(CellValue, input: String? = nil)
  /// A formula without `=` or `@=`
  case formula(String, syntax: CSSyntax)
  /// Content of a newer version of the app, which is kept as it is
  case unavailable(UnknownFields)

  var isFormula: Bool {
    if case .formula = self {
      return true
    }
    return false
  }

  static let unavailableMessage = "The content needs a newer version of LispSheets."
}

///
/// A date with an optional time and time zone
///
nonisolated struct CellDate: Hashable, Sendable {

  nonisolated struct Time: Hashable, Sendable {
    var hour: Int
    var minute: Int
    var second = 0
    var nanosecond = 0
  }

  nonisolated struct Zone: Hashable, Sendable {
    /// Seconds from GMT at that time
    var offset: Int
    /// The identifier of the zone, e.g. `Europe/Zurich`, or nil if it is just an offset
    var identifier: String? = nil
  }

  var year: Int
  var month: Int
  var day: Int
  var time: Time? = nil
  /// Only used together with a time
  var zone: Zone? = nil

  init(year: Int, month: Int, day: Int, time: Time? = nil, zone: Zone? = nil) {
    self.year = year
    self.month = month
    self.day = day
    self.time = time
    self.zone = time == nil ? nil : zone
  }

  /// Returns nil if year, month or day are missing. A missing minute or second is 0.
  init?(_ components: DateComponents) {
    guard let year = components.year, let month = components.month, let day = components.day else {
      return nil
    }
    self.init(year: year, month: month, day: day)
    guard let hour = components.hour else {
      return
    }
    self.time = Time(hour: hour,
                     minute: components.minute ?? 0,
                     second: components.second ?? 0,
                     nanosecond: components.nanosecond ?? 0)
    if let timeZone = components.timeZone {
      let calendar = Calendar.gregorian(in: timeZone)
      let date = calendar.date(from: self.components(in: timeZone)) ?? Date()
      // Zones that are just an offset are called e.g. “GMT+0100”
      let isOffset = timeZone.identifier.hasPrefix("GMT") || timeZone.identifier == "UTC"
      self.zone = Zone(offset: timeZone.secondsFromGMT(for: date),
                       identifier: isOffset ? nil : timeZone.identifier)
    }
  }

  /// The components for Foundation. A zone whose identifier is unknown on this device is
  /// replaced by its offset.
  var components: DateComponents {
    let timeZone = self.zone.flatMap { zone in
      zone.identifier.flatMap { TimeZone(identifier: $0) } ?? TimeZone(secondsFromGMT: zone.offset)
    }
    return self.components(in: timeZone)
  }

  private func components(in timeZone: TimeZone?) -> DateComponents {
    var components = DateComponents()
    components.timeZone = timeZone
    components.year = self.year
    components.month = self.month
    components.day = self.day
    components.hour = self.time?.hour
    components.minute = self.time?.minute
    components.second = self.time?.second
    components.nanosecond = self.time?.nanosecond
    return components
  }
}

// MARK: - Text

nonisolated extension CellDate {

  /// The date in ISO 8601 format, with the identifier of the time zone in brackets (RFC 9557):
  /// `2026-12-25`, `2026-12-25T08:30:00Z`, `2026-12-25T08:30:00+01:00[Europe/Zurich]`
  var text: String {
    func pad(_ number: Int, _ count: Int) -> String {
      let digits = String(number.magnitude)
      return (number < 0 ? "-" : "") + String(repeating: "0", count: max(0, count - digits.count)) +
        digits
    }
    var text = "\(pad(self.year, 4))-\(pad(self.month, 2))-\(pad(self.day, 2))"
    guard let time = self.time else {
      return text
    }
    text += "T\(pad(time.hour, 2)):\(pad(time.minute, 2)):\(pad(time.second, 2))"
    if time.nanosecond != 0 {
      var digits = pad(time.nanosecond, 9)
      while digits.last == "0" {
        digits.removeLast()
      }
      text += "." + digits
    }
    guard let zone = self.zone else {
      return text
    }
    if zone.offset == 0 && zone.identifier == nil {
      return text + "Z"
    }
    let offset = Int(zone.offset.magnitude)
    text += (zone.offset < 0 ? "-" : "+") + "\(pad(offset / 3600, 2)):\(pad(offset / 60 % 60, 2))"
    if offset % 60 != 0 {
      text += ":" + pad(offset % 60, 2)
    }
    return zone.identifier.map { "\(text)[\($0)]" } ?? text
  }

  /// Parses the format of `text`. Without seconds, e.g. in `2026-12-25T08:30`, they are 0. This
  /// does not use a regular expression, since large tables and files have many dates.
  init?(text: String) {
    var text = text
    let scanned = text.withUTF8 { bytes in
      // Other characters can only be in the identifier of a time zone
      return bytes.allSatisfy { $0 < 0x80 } ? .some(CellDate.scan(bytes)) : nil
    } ?? CellDate.scan(text.map { character in
      // A line break of two characters has the ASCII value of the second one
      return character.unicodeScalars.count == 1 ? character.asciiValue ?? 0xFF : 0xFF
    })
    guard let (scannedDate, identifier) = scanned else {
      return nil
    }
    var date = scannedDate
    if let identifier {
      date.zone?.identifier = String(text.dropFirst(identifier).dropLast())
    }
    self = date
  }

  /// Returns the date in `text`, which has one byte for each character, and the position of the
  /// identifier of the time zone. This goes up to the last character, a closing bracket.
  private static func scan(_ text: some RandomAccessCollection<UInt8>) -> (CellDate, Int?)? {
    var rest = text[...]

    func skip(_ character: Unicode.Scalar) -> Bool {
      guard rest.first == UInt8(ascii: character) else {
        return false
      }
      rest.removeFirst()
      return true
    }

    /// Reads as many digits as possible and returns nil if `count` does not contain their number.
    func digits(_ count: ClosedRange<Int>) -> (number: Int, count: Int)? {
      var result = (number: 0, count: 0)
      while let byte = rest.first, UInt8(ascii: "0")...UInt8(ascii: "9") ~= byte {
        guard result.count < count.upperBound else {
          return nil
        }
        result = (result.number * 10 + Int(byte - UInt8(ascii: "0")), result.count + 1)
        rest.removeFirst()
      }
      return result.count < count.lowerBound ? nil : result
    }

    func twoDigits(_ range: ClosedRange<Int> = 0...99) -> Int? {
      return digits(2...2).flatMap { range.contains($0.number) ? $0.number : nil }
    }

    let isNegative = skip("-")
    guard let year = digits(4...9)?.number, skip("-"), let month = twoDigits(1...12), skip("-"),
          let day = twoDigits(1...31) else {
      return nil
    }
    var date = CellDate(year: isNegative ? -year : year, month: month, day: day)
    guard !rest.isEmpty else {
      return (date, nil)
    }
    guard skip("T"), let hour = twoDigits(0...23), skip(":"), let minute = twoDigits(0...59) else {
      return nil
    }
    var time = Time(hour: hour, minute: minute)
    if skip(":") {
      guard let second = twoDigits(0...60) else {
        return nil
      }
      time.second = second
      if skip(".") {
        guard let fraction = digits(1...9) else {
          return nil
        }
        time.nanosecond = (fraction.count..<9).reduce(fraction.number) { number, _ in number * 10 }
      }
    }
    date.time = time
    if rest.isEmpty {
      return (date, nil)
    } else if skip("Z") {
      date.zone = Zone(offset: 0)
      return rest.isEmpty ? (date, nil) : nil
    }
    let isWest = skip("-")
    guard isWest || skip("+"), let hours = twoDigits(), skip(":"), let minutes = twoDigits() else {
      return nil
    }
    var offset = hours * 3600 + minutes * 60
    if skip(":") {
      guard let seconds = twoDigits() else {
        return nil
      }
      offset += seconds
    }
    date.zone = Zone(offset: isWest ? -offset : offset)
    if rest.isEmpty {
      return (date, nil)
    }
    let brackets = [UInt8(ascii: "["), UInt8(ascii: "]")]
    guard skip("["), rest.count > 1, rest.last == brackets[1],
          !rest.dropLast().contains(where: { brackets.contains($0) }) else {
      return nil
    }
    return (date, text.distance(from: text.startIndex, to: rest.startIndex))
  }
}

// MARK: - Calendar

nonisolated extension Calendar {

  private static let sharedGregorian = Calendar(identifier: .gregorian)

  /// The calendar of all dates in workbooks, in the time zone of the device. This is the only
  /// place that creates it. The zone can change while the app runs, so it is set for each use;
  /// this takes less time than a calendar that follows the zone itself.
  static var gregorian: Calendar {
    return Calendar.gregorian(in: .current)
  }

  static func gregorian(in timeZone: TimeZone) -> Calendar {
    var calendar = Calendar.sharedGregorian
    calendar.timeZone = timeZone
    return calendar
  }
}
