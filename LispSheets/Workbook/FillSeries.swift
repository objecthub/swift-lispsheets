//
//  FillSeries.swift
//  LispSheets
//

import Foundation
import LispKit
import NumberKit

///
/// What the new cells get when cells are filled
///
nonisolated enum FillMode: Hashable, Sendable {
  /// Values with a pattern continue as a series, all others are copied. A single number is copied.
  case series
  /// The opposite: a single number counts up by 1, and everything else is copied
  case opposite
  /// Everything is copied
  case copies
}

///
/// The names of days and months in a language, which continue as a series
///
nonisolated struct FillNames: Sendable {
  let lists: [[String]]

  init(_ locale: Locale) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = locale
    // In some languages, a name has another form if it is not part of a date
    self.lists = [calendar.standaloneWeekdaySymbols, calendar.weekdaySymbols,
                  calendar.shortStandaloneWeekdaySymbols, calendar.shortWeekdaySymbols,
                  calendar.standaloneMonthSymbols, calendar.monthSymbols,
                  calendar.shortStandaloneMonthSymbols, calendar.shortMonthSymbols]
  }
}

///
/// The continuation of cells that are below or next to each other. The given cells have the indices
/// from 0 on. The ones after them have larger indices, and the ones before them negative ones.
///
nonisolated struct FillSeries {

  private typealias Element = (Int) -> CellContent?

  private let element: Element

  /// Returns nil if `contents` have no pattern, so that they are repeated.
  init?(_ contents: [CellContent?], _ mode: FillMode, names: FillNames) {
    guard mode != .copies, !contents.isEmpty else {
      return nil
    }
    var values: [CellValue] = []
    for content in contents {
      // The common case that there is no pattern should not take time
      guard case .value(let value, _) = content,
            value.isNumber || value.string != nil || value.date != nil else {
        return nil
      }
      values.append(value)
    }
    let element: Element?
    if values[0].isNumber {
      element = FillSeries.numbers(values, countsUp: mode == .opposite)
    } else if mode == .opposite {
      element = nil
    } else if values[0].string != nil {
      element = FillSeries.texts(values.compactMap(\.string), count: values.count, names)
    } else {
      element = FillSeries.dates(contents)
    }
    guard let element else {
      return nil
    }
    self.element = element
  }

  /// Nil if there is no such value, e.g. a date before the year 1
  subscript(index: Int) -> CellContent? {
    return self.element(index)
  }

  /// Returns the difference between neighbors if it is always the same. There are at least two
  /// numbers.
  private static func step<T: Equatable>(_ numbers: [T], _ minus: (T, T) -> T) -> T? {
    let steps = zip(numbers.dropFirst(), numbers).map { minus($0, $1) }
    return steps.allSatisfy { $0 == steps[0] } ? steps[0] : nil
  }

  // MARK: - Numbers

  private static func numbers(_ values: [CellValue], countsUp: Bool) -> Element? {
    // Several numbers have a step of their own, which the opposite does not use
    guard countsUp == (values.count == 1) else {
      return nil
    }
    let exact = values.compactMap { $0.withExpr { expr, _ in FillSeries.exact(expr) } }
    if exact.count == values.count {
      guard let step = countsUp ? Rational(BigInt(1)) : FillSeries.step(exact, { $0 - $1 }) else {
        return nil
      }
      let start = exact[0]
      return { index in
        let number = start + Rational(BigInt(index)) * step
        // Small fractions have small integers, as if they were typed
        if let numerator = number.numerator.intValue,
           let denominator = number.denominator.intValue {
          return FillSeries.content(.makeNumber(Rational<Int64>(numerator, denominator)))
        }
        return FillSeries.content(.makeNumber(number))
      }
    }
    // Decimal numbers, since 0.1 + 0.2 is not 0.3 with floating-point numbers
    let decimals = values.compactMap { $0.withExpr { expr, _ in FillSeries.decimal(expr) } }
    guard decimals.count == values.count,
          let step = countsUp ? Decimal(1) : FillSeries.step(decimals, { $0 - $1 }) else {
      return nil
    }
    let start = decimals[0]
    return { index in
      let number = start + Decimal(index) * step
      return number.isNaN ? nil : Double(number.description).flatMap {
        FillSeries.content(.makeNumber($0))
      }
    }
  }

  private static func exact(_ expr: Expr) -> Rational<BigInt>? {
    switch expr {
      case .fixnum(let number):
        return Rational(BigInt(number))
      case .bignum(let number):
        return Rational(number)
      case .rational(.fixnum(let numerator), .fixnum(let denominator)):
        return Rational(BigInt(numerator), BigInt(denominator))
      case .rational(.bignum(let numerator), .bignum(let denominator)):
        return Rational(numerator, denominator)
      default:
        return nil
    }
  }

  private static func decimal(_ expr: Expr) -> Decimal? {
    let decimal: Decimal?
    switch expr {
      case .fixnum(let number):
        decimal = Decimal(number)
      case .flonum(let number):
        decimal = number.isFinite ? Decimal(string: number.description) : nil
      default:
        decimal = nil
    }
    return decimal.flatMap { $0.isNaN ? nil : $0 }
  }

  private static func content(_ expr: Expr) -> CellContent? {
    return (try? CellValue(copying: expr)).map { .value($0) }
  }

  // MARK: - Texts

  /// Numbers with more digits are improbable, and calculating with them could overflow
  private static let maxDigits = 12

  private static func texts(_ texts: [String], count: Int, _ names: FillNames) -> Element? {
    guard texts.count == count else {
      return nil
    }
    for list in names.lists {
      let indices = texts.compactMap { list.firstIndex(of: $0) }
      if indices.count == texts.count {
        guard let step = count == 1 ? 1 : FillSeries.step(indices, {
          ($0 - $1 + list.count) % list.count
        }) else {
          return nil
        }
        return { index in
          let position = (indices[0] + index * step) % list.count
          return .value(CellValue(list[position < 0 ? position + list.count : position]))
        }
      }
    }
    var prefix: Substring? = nil
    var numbers: [Int] = []
    var width = 0
    for text in texts {
      let digits = text.reversed().prefix { "0"..."9" ~= $0 && $0.isASCII }.count
      let start = text.dropLast(digits)
      guard 1...FillSeries.maxDigits ~= digits, prefix == nil || prefix == start,
            let number = Int(text.suffix(digits)) else {
        return nil
      }
      if prefix == nil && text.suffix(digits).hasPrefix("0") {
        width = digits
      }
      prefix = start
      numbers.append(number)
    }
    guard let prefix, let step = count == 1 ? 1 : FillSeries.step(numbers, { $0 - $1 }) else {
      return nil
    }
    let start = numbers[0]
    return { index in
      // There is no “Week -1”
      let digits = String((start + index * step).magnitude)
      let zeros = String(repeating: "0", count: max(0, width - digits.count))
      return .value(CellValue(String(prefix) + zeros + digits))
    }
  }

  // MARK: - Dates

  private static let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
  }()

  private static let years = 1...99_999

  private static func dates(_ contents: [CellContent?]) -> Element? {
    let dates = contents.compactMap { $0.flatMap { FillSeries.date($0) } }
    guard let first = dates.first, dates.count == contents.count, dates.allSatisfy({ date in
      date.time == first.time && date.zone?.identifier == first.zone?.identifier &&
        (date.zone?.identifier != nil || date.zone?.offset == first.zone?.offset)
    }) else {
      return nil
    }
    if let months = FillSeries.months(dates) {
      return months
    }
    let days = dates.compactMap { FillSeries.dayNumber($0) }
    guard days.count == dates.count,
          let step = days.count == 1 ? 1 : FillSeries.step(days, { $0 - $1 }) else {
      return nil
    }
    return { index in
      let date = Date(timeIntervalSinceReferenceDate: Double(days[0] + index * step) * 86_400)
      let day = FillSeries.calendar.dateComponents([.era, .year, .month, .day], from: date)
      guard day.era == 1, let year = day.year, let month = day.month, let day = day.day else {
        return nil
      }
      return FillSeries.content(first, year, month, day)
    }
  }

  /// Dates on the same day of the month, or at the end of the month. If a month is too short, it is
  /// its last day.
  private static func months(_ dates: [CellDate]) -> Element? {
    let months = dates.map { $0.year * 12 + $0.month - 1 }
    guard dates.count > 1, let step = FillSeries.step(months, { $0 - $1 }), step != 0 else {
      return nil
    }
    let lengths = dates.compactMap { FillSeries.length(ofMonth: $0.month, year: $0.year) }
    guard lengths.count == dates.count, let last = dates.map(\.day).max() else {
      return nil
    }
    // The same day in different years is no end of a month: after February 28 in 2026 and 2027,
    // there is February 28 in 2028
    let isAnniversary = step % 12 == 0 && dates.allSatisfy { $0.day == last }
    let isEnd = !isAnniversary && zip(dates, lengths).allSatisfy { $0.day == $1 }
    guard isEnd || zip(dates, lengths).allSatisfy({ $0.day == min(last, $1) }) else {
      return nil
    }
    return { index in
      let number = months[0] + index * step
      let (year, month) = (number / 12, number % 12 + 1)
      guard number >= 12, let length = FillSeries.length(ofMonth: month, year: year) else {
        return nil
      }
      return FillSeries.content(dates[0], year, month, isEnd ? length : min(last, length))
    }
  }

  /// Returns the date in a cell. What the user has typed tells whether it has a time.
  private static func date(_ content: CellContent) -> CellDate? {
    guard case .value(let value, let input) = content, let date = value.date else {
      return nil
    }
    let typed = input.flatMap { CellDate(text: $0) }.flatMap { $0.zone == nil ? $0 : nil } ?? date
    return FillSeries.years.contains(typed.year) ? typed : nil
  }

  /// Returns the content for another day with the time of `date`.
  private static func content(_ date: CellDate,
                              _ year: Int,
                              _ month: Int,
                              _ day: Int) -> CellContent? {
    var date = date
    (date.year, date.month, date.day) = (year, month, day)
    guard FillSeries.years.contains(year), let dateTime = date.dateTime,
          let value = try? CellValue(copying: .object(dateTime)) else {
      return nil
    }
    // The offset of a zone can change, so a date with a zone is in the standard form
    let input = date.zone == nil ? date.text : nil
    return .value(value, input: input == value.input ? nil : input)
  }

  private static func dayNumber(_ date: CellDate) -> Int? {
    return FillSeries.calendar.date(from: DateComponents(year: date.year, month: date.month,
                                                         day: date.day)).map {
      Int(($0.timeIntervalSinceReferenceDate / 86_400).rounded(.down))
    }
  }

  private static func length(ofMonth month: Int, year: Int) -> Int? {
    guard FillSeries.years.contains(year) else {
      return nil
    }
    return FillSeries.calendar.date(from: DateComponents(year: year, month: month, day: 1))
      .flatMap { FillSeries.calendar.range(of: .day, in: .month, for: $0)?.count }
  }
}
