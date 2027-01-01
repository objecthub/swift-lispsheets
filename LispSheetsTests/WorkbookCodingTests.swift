//
//  WorkbookCodingTests.swift
//  LispSheetsTests
//

import Foundation
import LispKitCS
import SwiftProtobuf
import Testing
@testable import LispSheets

/// Tests of the messages and texts in workbook documents
@MainActor
struct WorkbookCodingTests {

  /// Encodes and decodes a message.
  private func reread<M: Message>(_ message: M) throws -> M {
    return try M(reading: message.data)
  }

  /// A field that no message of the format has: number 1000 with the value 7
  nonisolated private static let unknownField = Data([0xC0, 0x3E, 0x07])

  /// Returns `message` with a field that this version of the app does not know.
  private func extended<M: Message>(_ message: M) throws -> M {
    return try M(reading: message.data + WorkbookCodingTests.unknownField)
  }

  // MARK: - Positions

  @Test(arguments: [("A1", 0, 0), ("Z9", 25, 8), ("AA10", 26, 9), ("AZ1", 51, 0), ("BA1", 52, 0),
                    ("ZZ1", 701, 0), ("AAA1", 702, 0), ("ZZZ1", CellPosition.maxColumn, 0)])
  func positions(name: String, column: Int, row: Int) {
    #expect(CellPosition(name) == CellPosition(column: column, row: row))
    #expect(CellPosition(column: column, row: row).description == name)
  }

  @Test(arguments: ["", "A", "1", "A0", "A01", "a1", "AAAA1", "A1B", "A-1", "$A$1",
                    "A99999999999999999999"])
  func invalidPositions(_ name: String) {
    #expect(CellPosition(name) == nil)
  }

  @Test func areas() throws {
    let area = try #require(CellArea("D20:A1"))
    #expect(area == CellArea(columns: 0...3, rows: 0...19))
    #expect(area.description == "A1:D20")
    #expect(CellArea("A1") == nil)
  }

  // MARK: - Dates

  @Test(arguments: [
    "2026-12-25", "0800-01-31", "-0044-03-15", "2026-12-25T08:30:00", "2026-12-25T08:30:05.25",
    "2026-12-25T08:30:00Z", "2026-12-25T08:30:00-03:30", "2026-07-01T08:30:00+02:00[Europe/Zurich]",
    "2026-07-01T08:30:00+01:00[Mars/Olympus]", "1850-01-01T00:00:00+00:34:08[Europe/Zurich]"
  ])
  func dates(_ text: String) throws {
    #expect(try #require(CellDate(text: text)).text == text)
  }

  @Test(arguments: ["", "2026", "2026-13-01", "2026-00-01", "2026-12-32", "26-12-25", "2026-12-25T",
                    "2026-12-25T24:00:00", "2026-12-25Z", "2026-12-25 08:30:00"])
  func invalidDates(_ text: String) {
    #expect(CellDate(text: text) == nil)
  }

  /// SplitMix64, so that failures can be repeated
  private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
      self.state &+= 0x9E3779B97F4A7C15
      var z = self.state
      z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
      z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
      return z ^ (z >> 31)
    }
  }

  /// The format as a regular expression, which is too slow for the app
  private static func match(_ text: String) -> CellDate? {
    guard let match = text.wholeMatch(of: #/
      (-?[0-9]{4,9})-([0-9]{2})-([0-9]{2})
      (?:T([0-9]{2}):([0-9]{2})(?::([0-9]{2})(?:\.([0-9]{1,9}))?)?
        (?:(Z)|([+\-])([0-9]{2}):([0-9]{2})(?::([0-9]{2}))?(?:\[([^\[\]]+)\])?)?
      )?
      /#) else {
      return nil
    }
    let (_, year, month, day, hour, minute, second, fraction, utc, sign, zoneHour, zoneMinute,
         zoneSecond, identifier) = match.output
    func number(_ digits: Substring?) -> Int {
      return digits.flatMap { Int($0) } ?? 0
    }
    guard 1...12 ~= number(month), 1...31 ~= number(day), 0...23 ~= number(hour),
          0...59 ~= number(minute), 0...60 ~= number(second) else {
      return nil
    }
    var date = CellDate(year: number(year), month: number(month), day: number(day))
    if hour != nil {
      let digits = (fraction ?? "").padding(toLength: 9, withPad: "0", startingAt: 0)
      date.time = CellDate.Time(hour: number(hour), minute: number(minute), second: number(second),
                                nanosecond: number(digits[...]))
    }
    if utc != nil {
      date.zone = CellDate.Zone(offset: 0)
    } else if let sign {
      let offset = number(zoneHour) * 3600 + number(zoneMinute) * 60 + number(zoneSecond)
      date.zone = CellDate.Zone(offset: sign == "-" ? -offset : offset,
                                identifier: identifier.map { String($0) })
    }
    return date
  }

  @Test(arguments: 1...4) func datesLikeRegularExpression(_ seed: UInt64) {
    var generator = SeededGenerator(state: seed)
    func pick(_ options: [String]) -> String {
      return options.randomElement(using: &generator)!
    }
    func number(_ range: ClosedRange<Int>, _ count: Int = 2) -> String {
      let digits = String(Int.random(in: range, using: &generator))
      return String(repeating: "0", count: max(0, count - digits.count)) + digits
    }
    let parts = ["-", "+", ":", ".", "T", "Z", "[", "]", " ", "0", "9", "12", "t", "z", "\n",
                 "\r\n", "\u{301}", "\u{200D}", "\u{FE0F}", "\u{600}", "\u{661}", "\u{FF11}",
                 "\u{FF1A}", "\u{2212}", "é", "👍🏽", "\0", "/", "a"]
    let names = ["Europe/Zurich", "Mars/Olympus", "é", "Zu\u{308}rich", "a\r\nb", " ", "東京",
                 "\u{301}"]
    var validCount = 0
    for _ in 0..<5_000 {
      var text = pick(["", "", "", "-"]) +
        pick([number(0...9999, 4), number(10_000...999_999_999)]) +
        "-" + number(1...13) + "-" + number(1...32)
      if Bool.random(using: &generator) {
        text += "T" + number(0...24) + ":" + number(0...60)
        text += pick(["", ":" + number(0...61), ":" + number(0...60) + "." + number(0...999, 1),
                      ":" + number(0...60) + "." + number(0...999_999_999, 9)])
        let offset = pick(["+", "-"]) + number(0...99) + ":" + number(0...99)
        text += pick(["", "Z", offset, offset + ":" + number(0...99),
                      offset + "[" + pick(names) + "]"])
      }
      // Most mistakes are small
      for _ in 0..<Int(pick(["0", "0", "1", "2"]))! {
        var scalars = Array(text.unicodeScalars)
        let index = Int.random(in: 0...scalars.count, using: &generator)
        let end = min(scalars.count, index + Int.random(in: 0...1, using: &generator))
        scalars.replaceSubrange(index..<end, with: Array(pick(parts + [""]).unicodeScalars))
        text = String(String.UnicodeScalarView(scalars))
      }
      let expected = WorkbookCodingTests.match(text)
      let date = CellDate(text: text)
      // Equal strings can have different characters
      #expect(date == expected && date?.zone?.identifier.map { Array($0.utf8) } ==
                expected?.zone?.identifier.map { Array($0.utf8) }, "\(text.debugDescription)")
      validCount += expected == nil ? 0 : 1
    }
    #expect(1_000...4_000 ~= validCount)
  }

  @Test func calendarsHaveTimeZones() throws {
    #expect(Calendar.gregorian == Calendar(identifier: .gregorian))
    #expect(Calendar.gregorian.timeZone == .current)
    let timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
    #expect(Calendar.gregorian(in: timeZone).timeZone == timeZone)
    #expect(Calendar.gregorian.timeZone == .current)
  }

  @Test func datesFromComponents() throws {
    var components = DateComponents(year: 2026, month: 7, day: 1, hour: 8, minute: 30)
    #expect(CellDate(components)?.text == "2026-07-01T08:30:00")
    components.timeZone = TimeZone(identifier: "Europe/Zurich")
    #expect(CellDate(components)?.text == "2026-07-01T08:30:00+02:00[Europe/Zurich]")
    components.month = 1
    #expect(CellDate(components)?.text == "2026-01-01T08:30:00+01:00[Europe/Zurich]")
    components.timeZone = TimeZone(secondsFromGMT: -12600)
    #expect(CellDate(components)?.text == "2026-01-01T08:30:00-03:30")
    components.timeZone = TimeZone(secondsFromGMT: 0)
    #expect(CellDate(components)?.text == "2026-01-01T08:30:00Z")
    #expect(CellDate(DateComponents(year: 2026)) == nil)
  }

  @Test func componentsFromDates() throws {
    let date = try #require(CellDate(text: "2026-07-01T08:30:05.5+02:00[Europe/Zurich]"))
    #expect(date.components.timeZone?.identifier == "Europe/Zurich")
    #expect(date.components.nanosecond == 500_000_000)
    #expect(CellDate(date.components) == date)
    let unknown = try #require(CellDate(text: "2026-07-01T08:30:00+01:00[Mars/Olympus]"))
    #expect(unknown.components.timeZone?.secondsFromGMT() == 3600)
    #expect(try #require(CellDate(text: "2026-07-01")).components.hour == nil)
  }

  // MARK: - Styles

  @Test func colors() {
    #expect(StyleColor("#DDEBF7") == StyleColor(red: 0xDD, green: 0xEB, blue: 0xF7))
    #expect(StyleColor("#0a0B0c80")?.description == "#0A0B0C80")
    for text in ["", "#", "#FFF", "DDEBF7", "#GGGGGG", "#+12345", "#1234567"] {
      #expect(StyleColor(text) == nil)
    }
  }

  @Test func laterStylesWin() {
    var sheet = WorkbookSheet(name: "Data")
    sheet.styles.sheet = CellStyle(size: 10, bold: true)
    sheet.styles.columns[1] = CellStyle(size: 11, italic: true)
    sheet.styles.rows[2] = CellStyle(size: 13,
                                     borders: CellBorders(top: CellBorders.Edge(width: 2)))
    let pos = CellPosition(column: 1, row: 2)
    sheet.cells[pos] = Cell(style: CellStyle(
      italic: false, borders: CellBorders(bottom: CellBorders.Edge(width: 3))))
    let style = sheet.effectiveStyle(at: pos, workbookStyle: CellStyle(font: "Menlo", size: 9))
    #expect(style == CellStyle(font: "Menlo", size: 13, bold: true, italic: false,
                               borders: CellBorders(top: CellBorders.Edge(width: 2),
                                                    bottom: CellBorders.Edge(width: 3))))
    #expect(sheet.effectiveStyle(at: CellPosition(column: 0, row: 0), workbookStyle: CellStyle())
              == CellStyle(size: 10, bold: true))
  }

  @Test func stylesAreReadBack() throws {
    var format = ValueFormat(.currency)
    format.decimals = 0
    format.currency = "CHF"
    let edge = CellBorders.Edge(color: StyleColor("#00000080"), width: 0.5)
    let style = CellStyle(font: "Menlo", size: 12, bold: false, underline: true,
                          color: StyleColor("#DDEBF7"), align: .left, valign: .bottom,
                          format: format, borders: CellBorders(left: edge))
    #expect(CellStyle(try self.reread(style.message)) == style)
    #expect(CellStyle(ProtoStyle()).isEmpty)
  }

  @Test func automaticPropertiesAreReadBack() throws {
    var style = CellStyle(bold: true, align: .left)
    style.setAutomatic([.font, .size, .color, .background, .format, .italic])
    #expect(style.automatic == [.font, .size, .color, .background, .format])
    #expect(style.italic == false)
    #expect(CellStyle(try self.reread(style.message)) == style)
    // A value counts more, and unknown properties are kept
    var message = ProtoStyle.with {
      $0.color = 0xFF0000FF
      $0.automatic = [.color, .align, .UNRECOGNIZED(99)]
    }
    style = CellStyle(message)
    #expect(style.color == StyleColor("#FF0000") && style.automatic == .align)
    message.automatic = [.align, .UNRECOGNIZED(99)]
    #expect(style.message == message)
    #expect(!style.isEmpty)
  }

  @Test func unknownValuesOfStylesAreKept() throws {
    var message = ProtoStyle.with {
      $0.bold = true
      $0.align = .UNRECOGNIZED(9)
      $0.format.kind = .number
    }
    message.format = try self.extended(message.format)
    message = try self.extended(message)
    let style = CellStyle(message)
    #expect(style.bold == true)
    #expect(style.align == nil)
    #expect(style.format?.kind == .number)
    #expect(try self.reread(style.message) == message)
    // A value that the user chose replaces the unknown one
    var changed = style
    changed.align = .right
    #expect(changed.message.align == .right)
    #expect(changed.message.unknownFields == message.unknownFields)
    message.format.kind = .UNRECOGNIZED(9)
    #expect(CellStyle(message).format == nil)
    #expect(CellStyle(message).message == message)
  }

  @Test func formatForCheckboxesIsStored() throws {
    let style = CellStyle(format: ValueFormat(.checkbox))
    #expect(style.message.format.kind == .checkbox)
    #expect(CellStyle(try self.reread(style.message)) == style)
  }

  // MARK: - Cells

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  private func reread(_ sheet: WorkbookSheet) throws -> WorkbookSheet {
    return try WorkbookSheet(id: sheet.id, self.reread(sheet.message))
  }

  @Test func cellsAreWrittenByRow() throws {
    let bold = CellStyle(bold: true)
    var sheet = WorkbookSheet(name: "Data")
    sheet.cells = [
      try self.position("B2"): Cell(.formula("sum(self.Sales.amount)", syntax: .cs)),
      try self.position("A1"): Cell(.value(CellValue("Region")), style: bold),
      try self.position("AA1"): Cell(style: CellStyle(italic: true)),
      try self.position("B1"): Cell(.value(CellValue(3), input: "@3"), style: bold),
      try self.position("B4"): Cell(.formula("(* B2 2)", syntax: .lispkit)),
      try self.position("C3"): Cell()
    ]
    let message = sheet.message
    #expect(message.rows.map(\.row) == [0, 1, 3])
    #expect(message.rows[0].cells.map(\.column) == [0, 1, 26])
    #expect(message.rows[0].cells.map(\.style) == [0, 0, 1])
    #expect(!message.rows[1].cells[0].hasStyle)
    #expect(message.cellStyles.count == 2)
    #expect(message.rows[0].cells[1].input == "@3")
    #expect(message.rows[2].cells[0].formula.syntax == .lispkit)
    sheet.cells[try self.position("C3")] = nil
    #expect(try self.reread(sheet) == sheet)
  }

  @Test func sizesAreStored() throws {
    var sheet = WorkbookSheet(name: "Data")
    #expect(sheet.message.columnCount == 26 && sheet.message.rowCount == 200)
    sheet.layout.columnCount = 3
    sheet.layout.rowCount = 1000
    #expect(try self.reread(sheet) == sheet)
    // Contents are always visible
    var message = sheet.message
    message.rows = [.with {
      $0.row = 1999
      $0.cells = [.with {
        $0.column = 4
        $0.value.integer = 5
      }]
    }]
    let layout = try WorkbookSheet(id: sheet.id, message).layout
    #expect(layout.columnCount == 5 && layout.rowCount == 2000)
  }

  @Test func contentOfNewerVersionsIsKept() throws {
    var message = WorkbookSheet(name: "Data").message
    message.cellStyles = [.with { $0.bold = true }]
    // A value of an unknown kind, a new kind of content, and more about a known one
    let cells = [
      try ProtoCell.with {
        $0.style = 0
        $0.input = "?"
        $0.value.list.elements = [try self.extended(ProtoValue())]
      },
      try self.extended(ProtoCell()),
      try self.extended(ProtoCell.with { $0.value.integer = 5 })
    ]
    message.rows = [.with { row in
      row.cells = cells.enumerated().map { index, cell in
        var cell = cell
        cell.column = UInt32(index)
        return cell
      }
    }]
    var sheet = try WorkbookSheet(id: SheetID(), self.reread(message))
    for name in ["A1", "B1"] {
      guard case .unavailable = sheet.cells[try self.position(name)]?.content else {
        Issue.record("\(name) is available")
        return
      }
    }
    let c1 = try self.position("C1")
    #expect(sheet.cells[c1]?.content == .value(CellValue(5)))
    #expect(try self.reread(sheet.message) == self.reread(message))
    // Styles can be changed, and other content replaces the unknown one
    let a1 = try self.position("A1")
    sheet.cells[a1]?.style = nil
    #expect(sheet.message.rows[0].cells[0].value == cells[0].value)
    #expect(!sheet.message.rows[0].cells[0].hasStyle)
    sheet.cells[a1]?.content = .value(CellValue(1))
    #expect(sheet.message.rows[0].cells[0].value == CellValue(1).message.value)
  }

  @Test func invalidSheets() throws {
    var messages = Array(repeating: WorkbookSheet(name: "Data").message, count: 6)
    messages[0].name = ""
    messages[1].initializer.id = "../x"
    messages[2].rows = [.with { $0.cells = [.with { $0.style = 0 }] }]
    messages[3].rows = [.with { $0.cells = [.with {
      $0.column = UInt32(CellPosition.maxColumn) + 1
    }] }]
    messages[4].rows = [.with { $0.cells = [.with {
      $0.formula.syntax = .UNRECOGNIZED(9)
    }] }]
    messages[5].rows = [.with {
      $0.row = UInt32(CellPosition.maxRow) + 1
      $0.cells = [ProtoCell()]
    }]
    for message in messages {
      #expect(throws: FormatError.self) {
        try WorkbookSheet(id: SheetID(), message)
      }
    }
  }

  @Test func results() throws {
    var results = SheetResults()
    results.cells[try self.position("B2")] = .value("12.50")
    results.cells[try self.position("B3")] = .error("division by zero")
    results.cells[try self.position("B4")] = .value("")
    #expect(SheetResults(try self.reread(results.message)) == results)
  }

  // MARK: - Tables

  nonisolated private static let sources: [TableSource] = [
    .csv(asset: "a.tsv", delimiter: "\t", hasHeader: false), .json(asset: "a.json"),
    .yaml(asset: "a.yaml"), .sqliteTable(asset: "a.sqlite", table: "orders"),
    .sqliteQuery(asset: "a.sqlite", query: "SELECT 1 WHERE ?", parameters: [CellValue("x")]),
    .region(CellArea(columns: 0...3, rows: 0...19)),
    .region(CellArea(columns: 0...3, rows: 0...19), hasNames: false), .program("(f)", syntax: .lispkit)
  ]

  @Test(arguments: sources)
  func tableSources(_ source: TableSource) throws {
    let table = TableDefinition(name: "Sales",
                                columns: [TableColumn("a", .double), TableColumn("b", .other(99))],
                                invariant: TableInvariant(columns: ["a"], predicate: "a => a > 0"),
                                source: source)
    #expect(try TableDefinition(self.reread(table.message)) == table)
  }

  @Test func tableInvariants() throws {
    var table = TableDefinition(name: "Sales", source: .json(asset: "x"))
    #expect(!table.message.hasTableInvariant)
    table.tableInvariant = WholeTableInvariant(predicate: "(lambda (t) #t)", syntax: .lispkit)
    #expect(try TableDefinition(self.reread(table.message)) == table)
    table.tableInvariant?.isOn = false
    #expect(try TableDefinition(self.reread(table.message)) == table)
    table.tableInvariant?.isOnRequest = true
    #expect(try TableDefinition(self.reread(table.message)) == table)
    #expect(table.copy(named: "Copy").tableInvariant == table.tableInvariant)
    var message = table.message
    message.tableInvariant = try self.extended(message.tableInvariant)
    #expect(try TableDefinition(message).message == message)
  }

  @Test func columnsOfTheSourceAndWidths() throws {
    var table = TableDefinition(name: "Sales", columns: [
      TableColumn("Amount", .double, sourceName: "Betrag"), TableColumn("b", .automatic)
    ], source: .csv(asset: "x.csv"))
    table.columnWidths = ["b": 50, "Amount": 120.5]
    #expect(try TableDefinition(self.reread(table.message)) == table)
    #expect(table.message.columnWidths.map(\.column) == ["Amount", "b"])
    #expect(table.copy(named: "Copy").columnWidths == table.columnWidths)
    var message = table.message
    message.columns[0] = try self.extended(message.columns[0])
    #expect(try TableDefinition(message).message == message)
  }

  @Test func unknownTableSourcesAreKept() throws {
    var message = TableDefinition(name: "Sales", source: .json(asset: "x")).message
    message.source = try self.extended(ProtoTableSource())
    message = try self.extended(message)
    let table = try TableDefinition(message)
    #expect(table.source == .other)
    #expect(table.message == message)
  }

  // MARK: - Names

  @Test func assetNames() {
    for name in ["Orders.csv", "Images/Logo 1.png", "a..b", "日本.txt"] {
      #expect(AssetCatalog.isValid(name))
    }
    for name in ["", "/etc/passwd", "../x", "a/../b", "a//b", "a/", ".hidden", "a/.b", "a:b",
                 "a\nb"] {
      #expect(!AssetCatalog.isValid(name))
    }
    var catalog = AssetCatalog([AssetCatalog.Entry(name: "Caf\u{E9}.CSV")])
    #expect(catalog["cafe\u{301}.csv"]?.name == "Café.CSV")
    catalog.remove("CAFÉ.csv")
    #expect(catalog.entries.isEmpty)
  }

  @Test func identifiers() {
    #expect(SheetID() != SheetID())
    #expect(SheetID().name.hasPrefix("s-"))
    #expect(SheetID(SheetID().name) != nil)
    for name in ["", "..", "a/b", "A", "a.b", String(repeating: "a", count: 65)] {
      #expect(SheetID(name) == nil)
    }
  }
}
