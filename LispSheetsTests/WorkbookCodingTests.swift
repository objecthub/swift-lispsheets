//
//  WorkbookCodingTests.swift
//  LispSheetsTests
//

import Foundation
import LispKitCS
import Testing
@testable import LispSheets

/// Tests of the text formats in workbook documents
@MainActor
struct WorkbookCodingTests {

  // MARK: - JSON

  private func parse(_ text: String) throws -> JSONValue {
    return try JSONValue(parsing: text.utf8)
  }

  @Test func jsonKeepsOrderAndNumbers() throws {
    let text = #"{"z":1.0,"a":[1e3,-0.50,null,true,{}],"m":{"b":"x","a":[]}}"#
    #expect(try self.parse(text).compactText == text)
    #expect(try self.parse(self.parse(text).prettyText) == self.parse(text))
  }

  @Test func jsonIsPrintedWithOneMemberPerLine() throws {
    #expect(try self.parse(#"{"a":[1,2],"b":{},"c":{"d":"e"}}"#).prettyText == """
      {
        "a": [
          1,
          2
        ],
        "b": {},
        "c": {
          "d": "e"
        }
      }

      """)
  }

  @Test func jsonStrings() throws {
    let string = "\"\\/\u{8}\u{C}\n\r\t\r\n\u{1}\u{7F}\u{2028}é😀 日本"
    #expect(try self.parse(JSONValue.string(string).compactText) == .string(string))
    #expect(!JSONValue.string(string).compactText.contains { $0.isNewline })
    #expect(try self.parse(#""\u00e9\ud83d\ude00\/""#) == .string("é😀/"))
  }

  @Test(arguments: [
    "", "{", "[1,]", "{\"a\":1,}", "{\"a\" 1}", "01", "1.", "-", "+1", "1e", "tru", "nul", "1 2",
    "\"a", "\"\\x\"", "\"\\u12\"", "\"\\ud83d\"", "\"\\ude00\"", "\"\n\"",
    "{\"a\":1,\"a\":2}", "NaN"
  ])
  func invalidJSON(_ text: String) {
    #expect(throws: JSONError.self) {
      try self.parse(text)
    }
  }

  @Test func deeplyNestedJSONIsRejected() {
    #expect(throws: JSONError.self) {
      try self.parse(String(repeating: "[", count: 100_000))
    }
  }

  @Test func jsonMustBeUTF8() {
    #expect(throws: JSONError.self) {
      try JSONValue(parsing: [0x22, 0xFF, 0x22])
    }
  }

  @Test func jsonNumbers() {
    #expect(JSONValue(3.0).compactText == "3")
    #expect(JSONValue(2.5).compactText == "2.5")
    #expect(JSONValue(Double.infinity).compactText == "null")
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

  @Test func unknownValuesOfStylesAreKept() throws {
    let text = #"{"bold":true,"align":"justify","glow":3,"# +
      #""format":{"kind":"number","sign":"always"}}"#
    let style = try #require(CellStyle(json: self.parse(text)))
    #expect(style.bold == true)
    #expect(style.align == nil)
    #expect(style.format?.kind == .number)
    let written = JSONValue.object(style.json)
    #expect(CellStyle(json: written) == style)
    #expect(written.object?["align"] == .string("justify"))
    #expect(written.object?["glow"] == JSONValue(3))
    #expect(written.object?["format"]?.object?["sign"] == .string("always"))
    // A value that the user chose replaces the unknown one
    var changed = style
    changed.align = .right
    #expect(changed.json["align"] == .string("right"))
  }

  // MARK: - Cells

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  @Test func cellsAreWrittenByRow() throws {
    let bold = CellStyle(bold: true)
    let cells = [
      try self.position("B2"): Cell(.formula("sum(self.Sales.amount)", syntax: .cs)),
      try self.position("A1"): Cell(.text("Region"), style: bold),
      try self.position("AA1"): Cell(.image(asset: "Logo.png")),
      try self.position("B1"): Cell(.text("Total"), style: bold),
      try self.position("A3"): Cell(.datum("3.0")),
      try self.position("B3"): Cell(.formula("(* B2 2)", syntax: .lispkit)),
      try self.position("C3"): Cell()
    ]
    let encoded = CellCoding.encode(cells)
    let key = try #require(encoded.styles.members.first?.key)
    #expect(encoded.styles.members.count == 1)
    #expect(String(decoding: encoded.cells, as: UTF8.self) == """
      {"r":1,"c":{"A":{"t":"Region","s":"\(key)"},"B":{"t":"Total","s":"\(key)"},\
      "AA":{"i":"Logo.png"}}}
      {"r":2,"c":{"B":{"f":"sum(self.Sales.amount)"}}}
      {"r":3,"c":{"A":{"x":"3.0"},"B":{"f":"(* B2 2)","l":"lispkit"}}}

      """)
  }

  @Test func newStylesDoNotChangeTheKeysOfOthers() throws {
    let a2 = try self.position("A2")
    var cells = [a2: Cell(style: CellStyle(bold: true))]
    let key = CellCoding.encode(cells).styles.members.map(\.key)
    cells[try self.position("A1")] = Cell(style: CellStyle(italic: true))
    let keys = CellCoding.encode(cells).styles.members.map(\.key)
    #expect(keys.count == 2)
    #expect(keys.contains(key[0]))
  }

  @Test func keysOfMissingStylesAreKept() throws {
    let data = Data((#"{"r":1,"c":{"A":{"t":"x","s":"zz"}}}"# + "\n").utf8)
    var cells = try CellCoding.cells(from: data, styles: [:])
    #expect(CellCoding.encode(cells).cells == data)
    let a1 = try self.position("A1")
    cells[a1]?.style = CellStyle(bold: true)
    let encoded = CellCoding.encode(cells)
    let styles = try CellCoding.styles(json: .object(encoded.styles))
    #expect(try CellCoding.cells(from: encoded.cells, styles: styles)[a1]?.style ==
              CellStyle(bold: true))
  }

  @Test(arguments: [
    #"{"r":0,"c":{}}"#, #"{"c":{}}"#, #"{"r":1}"#, #"{"r":1,"c":{"1":{}}}"#,
    #"{"r":1,"c":{"A":3}}"#,
    #"{"r":1,"c":{"A":{"t":3}}}"#, #"{"r":1,"c":{"A":{"t":"a","x":"1"}}}"#,
    #"{"r":1,"c":{"A":{"d":"today"}}}"#, #"{"r":1,"c":{"A":{"b":"*"}}}"#,
    #"{"r":1,"c":{"A":{"f":"1","l":"basic"}}}"#, "{\"r\":1,\"c\":{}}\n{\"r\":1,\"c\":{}}",
    #"{"r":1,"c":{},"height":3}"#
  ])
  func invalidCells(_ text: String) {
    #expect(throws: JSONError.self) {
      try CellCoding.cells(from: Data(text.utf8), styles: [:])
    }
  }

  @Test func results() throws {
    var results = SheetResults()
    results.cells[try self.position("B2")] = .value("12.50")
    results.cells[try self.position("B3")] = .error("division by zero")
    #expect(try CellCoding.results(from: CellCoding.encode(results)) == results)
  }

  // MARK: - Tables

  @Test(arguments: [
    #"{"kind":"csv","asset":"a.tsv","delimiter":"\t","header":false}"#,
    #"{"kind":"json","asset":"a.json"}"#,
    #"{"kind":"yaml","asset":"a.yaml"}"#,
    #"{"kind":"sqlite","asset":"a.sqlite","table":"orders"}"#,
    ##"{"kind":"sqlite","asset":"a.sqlite","query":"SELECT 1 WHERE ?","parameters":["#t"]}"##,
    #"{"kind":"region","area":"A1:D20"}"#,
    #"{"kind":"program","syntax":"lispkit","code":"(f)"}"#,
    #"{"kind":"web","url":"https://example.com","asset":"x"}"#
  ])
  func tableSources(_ source: String) throws {
    let text = #"{"id":"t-1","name":"Sales","columns":[{"name":"a","type":"double"},"# +
      #"{"name":"b","type":"color","unit":"nm"}],"invariant":{"columns":["a"],"syntax":"cs","# +
      #""predicate":"a => a > 0"},"source":\#(source),"note":"x"}"#
    let table = try TableDefinition(json: self.parse(text))
    #expect(JSONValue.object(table.json).compactText == text)
    #expect(table.columns.map(\.type) == [.double, .other("color")])
    #expect((table.source == .other) == source.contains("web"))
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
