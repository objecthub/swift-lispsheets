//
//  PlainValue.swift
//  LispSheets
//

import Foundation
import LispKit

///
/// A value that is shown in the format of its cell: a number or a date
///
nonisolated enum PlainValue: Hashable, Sendable {
  case integer(Int64)
  case number(Double)
  case date(CellDate)
  /// A number that no format can show, e.g. a complex one, or one whose digits would get lost
  case otherNumber

  /// Returns nil for values that are neither a number nor a date.
  init?(_ expr: Expr) {
    switch expr {
      case .fixnum(let number):
        self = .integer(number)
      case .flonum(let number):
        self = .number(number)
      case .rational:
        self = (try? expr.asDouble(coerce: true)).map { .number($0) } ?? .otherNumber
      case .bignum, .complex:
        self = .otherNumber
      case .object(let object):
        guard let date = (object as? NativeDateTime).flatMap({ CellDate($0.value) }) else {
          return nil
        }
        self = .date(date)
      default:
        return nil
    }
  }

  init?(_ value: CellValue) {
    guard let plain = value.withExpr({ expr, _ in PlainValue(expr) }) else {
      return nil
    }
    self = plain
  }
}

///
/// Shows numbers and dates in the format of their cells. Formatters are kept, since creating them
/// takes time. An instance must not be used by several threads at the same time.
///
nonisolated final class ValueFormatter {

  private struct Key: Hashable {
    let format: ValueFormat
    let locale: String
  }

  private struct DateKey: Hashable {
    let pattern: String?
    let hasTime: Bool
    let locale: String
    let timeZone: TimeZone
  }

  /// For the interface
  @MainActor static let shared = ValueFormatter()

  private var numberFormatters: [Key: NumberFormatter] = [:]
  private var dateFormatters: [DateKey: DateFormatter] = [:]

  /// Returns the text for `value`, or nil if `format` does not apply to it. `locale` is the
  /// identifier of the locale of the workbook; if it is nil, the locale of the user is used.
  func text(_ value: PlainValue, _ format: ValueFormat, locale: String?) -> String? {
    let locale = locale ?? Locale.current.identifier
    switch (value, format.kind) {
      case (.date(let date), .date):
        return self.text(date, format, locale)
      case (.date, _), (_, .date), (_, .checkbox), (.otherNumber, _):
        return nil
      case (.integer(let number), _):
        // Other numbers are converted to `Double`, which cannot represent all integers
        return self.numberFormatter(format, locale)
          .string(from: NSDecimalNumber(decimal: Decimal(number)))
      case (.number(let number), _):
        guard number.isFinite else {
          return nil
        }
        return self.numberFormatter(format, locale).string(from: NSNumber(value: number))
    }
  }

  /// The highest number of characters of the result of `shortText`
  static let maxShortLength = 16

  /// Returns a text with a limited length for a number. If it is too long in `format`, it gets fewer
  /// decimals or an exponent.
  func shortText(_ number: Double, _ format: ValueFormat?, locale: String?) -> String {
    let value = PlainValue.number(number)
    let size = abs(number)
    var formats: [ValueFormat] = []
    // Without a format, tiny numbers must not look like zero
    if format != nil || size == 0 || size >= 1e-6 {
      formats.append(format ?? ValueFormat(.number))
    }
    if size >= 1, var rounded = formats.first {
      rounded.decimals = min(rounded.decimals ?? 2, 2)
      formats.append(rounded)
    }
    for format in formats {
      if let text = self.text(value, format, locale: locale),
         text.count <= ValueFormatter.maxShortLength {
        return text
      }
    }
    var scientific = ValueFormat(.scientific)
    scientific.decimals = 5
    // Infinity has no format
    return self.text(value, scientific, locale: locale) ?? number.formatted()
  }

  private func numberFormatter(_ format: ValueFormat, _ locale: String) -> NumberFormatter {
    let key = Key(format: format, locale: locale)
    if let formatter = self.numberFormatters[key] {
      return formatter
    }
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: locale)
    switch format.kind {
      case .percent:
        formatter.numberStyle = .percent
      case .scientific:
        formatter.numberStyle = .scientific
      case .currency:
        formatter.numberStyle = .currency
        if let currency = format.currency {
          formatter.currencyCode = currency
        }
      case .number, .date, .checkbox:
        formatter.numberStyle = .decimal
    }
    formatter.roundingMode = .halfUp
    if let grouping = format.grouping {
      formatter.usesGroupingSeparator = grouping
    } else {
      formatter.usesGroupingSeparator = format.kind == .currency
    }
    if let decimals = format.decimals {
      let decimals = max(0, min(decimals, ValueFormat.maxDecimals))
      if format.kind == .scientific {
        // With fraction digits, this style shows one decimal too few
        formatter.usesSignificantDigits = true
        formatter.minimumSignificantDigits = decimals + 1
        formatter.maximumSignificantDigits = decimals + 1
      } else {
        formatter.minimumFractionDigits = decimals
        formatter.maximumFractionDigits = decimals
      }
    } else if format.kind != .currency {
      formatter.minimumFractionDigits = 0
      formatter.maximumFractionDigits = format.kind == .percent ? 2 : 10
    }
    self.numberFormatters[key] = formatter
    return formatter
  }

  /// Dates are shown in their own time zone.
  private func text(_ date: CellDate, _ format: ValueFormat, _ locale: String) -> String? {
    let timeZone = date.components.timeZone ?? .gmt
    let hasTime = date.time != nil && date.time != CellDate.Time(hour: 0, minute: 0)
    let key = DateKey(pattern: format.pattern, hasTime: hasTime, locale: locale,
                      timeZone: timeZone)
    let formatter: DateFormatter
    if let known = self.dateFormatters[key] {
      formatter = known
    } else {
      formatter = DateFormatter()
      formatter.locale = Locale(identifier: locale)
      formatter.calendar = Calendar(identifier: .gregorian)
      formatter.timeZone = timeZone
      if let pattern = format.pattern {
        formatter.dateFormat = pattern
      } else {
        formatter.dateStyle = .medium
        formatter.timeStyle = hasTime ? .short : .none
      }
      self.dateFormatters[key] = formatter
    }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return calendar.date(from: date.components).map { formatter.string(from: $0) }
  }
}
