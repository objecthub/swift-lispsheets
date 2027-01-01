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
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = timeZone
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

  init?(text: String) {
    // Compiling the pattern takes long, and large sheets have many texts that are no dates
    guard let first = text.unicodeScalars.first, first == "-" || "0"..."9" ~= first else {
      return nil
    }
    let pattern = #/
      (-?[0-9]{4,9})-([0-9]{2})-([0-9]{2})
      (?:T([0-9]{2}):([0-9]{2})(?::([0-9]{2})(?:\.([0-9]{1,9}))?)?
        (?:(Z)|([+\-])([0-9]{2}):([0-9]{2})(?::([0-9]{2}))?(?:\[([^\[\]]+)\])?)?
      )?
      /#
    guard let match = text.wholeMatch(of: pattern) else {
      return nil
    }
    func number(_ digits: Substring?) -> Int {
      return digits.flatMap { Int($0) } ?? 0
    }
    let (_, year, month, day, hour, minute, second, fraction, utc, sign, zoneHour, zoneMinute,
         zoneSecond, identifier) = match.output
    guard 1...12 ~= number(month), 1...31 ~= number(day), 0...23 ~= number(hour),
          0...59 ~= number(minute), 0...60 ~= number(second) else {
      return nil
    }
    self.init(year: number(year), month: number(month), day: number(day))
    guard hour != nil else {
      return
    }
    let nanosecond = fraction.map { $0 + String(repeating: "0", count: 9 - $0.count) }
    self.time = Time(hour: number(hour), minute: number(minute), second: number(second),
                     nanosecond: number(nanosecond.map { Substring($0) }))
    if utc != nil {
      self.zone = Zone(offset: 0)
    } else if let sign {
      let offset = number(zoneHour) * 3600 + number(zoneMinute) * 60 + number(zoneSecond)
      self.zone = Zone(offset: sign == "-" ? -offset : offset,
                       identifier: identifier.map { String($0) })
    }
  }
}
