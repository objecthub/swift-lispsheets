//
//  TableReaderTests.swift
//  LispSheetsTests
//

import Foundation
import SQLite3
import Testing
@testable import LispSheets

/// Tests of reading the sources of tables and of converting them to the types of the columns
struct TableReaderTests {

  private func csv(_ text: String,
                   delimiter: String = ",",
                   hasHeader: Bool = true,
                   columns: [TableColumn] = []) throws -> TableContent {
    return try TableContent(TableReader.csv(Data(text.utf8), delimiter: delimiter,
                                            hasHeader: hasHeader), columns: columns)
  }

  private func column(_ name: String, _ content: TableContent) throws -> [TableValue] {
    return content.values[try #require(content.index(of: name))]
  }

  private func date(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
    return try #require(Calendar(identifier: .gregorian)
      .date(from: DateComponents(year: year, month: month, day: day)))
  }

  // MARK: - CSV

  @Test func readsCSV() throws {
    let content = try self.csv("""
      \u{FEFF}region,amount,units,paid,due,code\r
      "North, East",10.5,1,true,2026-12-25,007\r
      "a ""b""\nc",2,2,FALSE,2026-12-26,008\r
      \r
      ,,,,,\r

      """)
    #expect(content.columns.map(\.name) == ["region", "amount", "units", "paid", "due", "code"])
    #expect(content.columns.map(\.type) == [.string, .double, .integer, .boolean, .date, .string])
    #expect(content.rowCount == 3 && content.invalidRows.isEmpty)
    #expect(try self.column("region", content) ==
              [.string("North, East"), .string("a \"b\"\nc"), .missing])
    #expect(try self.column("amount", content) == [.double(10.5), .double(2), .missing])
    #expect(try self.column("paid", content) == [.boolean(true), .boolean(false), .missing])
    #expect(try self.column("due", content).first == .date(try self.date(2026, 12, 25)))
  }

  @Test func readsCSVWithoutHeader() throws {
    let content = try self.csv("1;x\n2;y", delimiter: ";", hasHeader: false)
    #expect(content.columns == [TableColumn("column1", .integer), TableColumn("column2", .string)])
    let named = try self.csv("1;x\n2;y", delimiter: ";", hasHeader: false,
                             columns: [TableColumn("id", .integer)])
    #expect(named.values == [[.integer(1), .integer(2)]])
  }

  @Test(arguments: [
    ("a,b,c\n1,2,3\n", ","), ("a\tb\n1,5\t2,5\n", "\t"), ("a|b\n1|2\n", "|"),
    // Commas are also in numbers and names, here in every record
    ("name;price\nA;1,5\nB;2,25\n", ";"), ("price, EUR;weight, kg\n1,5;2,5\n3,5;4,5\n", ";"),
    // What is in quotes does not count
    ("a,b\n\"1;2\",x\n\"3;4\",y\n\"5;6\",z\n", ","), ("a;b\n\"1\n,2\n,3\";x\n\"4,5\";y\n", ";"),
    // A few records can have another number of fields
    ("a,b\n" + String(repeating: "1,2\n", count: 20) + "3\n", ","),
    // There is nothing to separate, or no delimiter fits
    ("a\n1\n2\n", "."), ("text\nhello\nyes, no\nno\n", "."), ("", "."), ("\"a", ".")
  ]) func findsDelimiters(_ text: String, _ delimiter: String) {
    #expect(TableReader.delimiter(of: Data(text.utf8), standard: ".") == delimiter)
    #expect(TableReader.delimiter(of: Data(("\u{FEFF}" + text).utf8), standard: ".") == delimiter)
  }

  @Test func findsDelimitersOfLongFiles() {
    // Only the start is read, and it can end in the middle of a character
    let text = "name;n\n" + String(repeating: "äöü, \u{1F600};1\n", count: 40_000)
    #expect(TableReader.delimiter(of: Data(text.utf8), standard: ",") == ";")
    #expect(TableReader.delimiter(of: Data([0x61, 0xff, 0x3b]), standard: ",") == ",")
  }

  @Test(arguments: ["|", "§", " ", "→"]) func readsOtherDelimiters(_ delimiter: String) throws {
    let text = "a\(delimiter)b\n1\(delimiter)\"x\(delimiter)y\"\n¢\(delimiter)\n"
    let content = try self.csv(text, delimiter: delimiter)
    #expect(content.columns.map(\.name) == ["a", "b"])
    #expect(try self.column("a", content) == [.string("1"), .string("¢")])
    #expect(try self.column("b", content) == [.string("x\(delimiter)y"), .missing])
  }

  @Test(arguments: ["", "::", "\"", "\n", "\r\n"]) func refusesDelimiters(_ delimiter: String) {
    #expect(throws: TableError.self) { try TableReader.checkDelimiter(delimiter) }
    #expect(throws: TableError.self) { try self.csv("a\n1", delimiter: delimiter) }
  }

  @Test func marksRowsThatDoNotFit() throws {
    let content = try self.csv("a,b\n1,x\ntwo,y\n3\n4,z,!\n,",
                               columns: [TableColumn("a", .integer), TableColumn("b", .string)])
    #expect(content.valid == [true, false, false, false, true])
    #expect(try self.column("a", content) ==
              [.integer(1), .missing, .integer(3), .integer(4), .missing])
  }

  @Test func reportsInvalidCSV() {
    #expect(throws: TableError.self) { try self.csv("") }
    #expect(throws: TableError.self) { try self.csv("a\n\"b") }
    #expect(throws: TableError.self) { try self.csv("a,a\n1,2") }
    #expect(throws: TableError.self) { try self.csv("a\n1", delimiter: "::") }
    #expect(throws: TableError.self) { try self.csv("a\n1", columns: [TableColumn("b", .string)]) }
    #expect(throws: TableError.self) {
      try self.csv("a,valid?\n1,2", columns: [TableColumn("valid?", .integer)])
    }
    #expect(throws: TableError.self) {
      try TableReader.csv(Data([0x61, 0xff]), delimiter: ",", hasHeader: true)
    }
  }

  @Test func acceptsDelimitersAtTheEndOfLines() throws {
    let content = try self.csv("a,b,\n1,2,\n3,4\n")
    #expect(content.columns.map(\.name) == ["a", "b"])
    #expect(content.valid == [true, true])
  }

  // MARK: - JSON and YAML

  @Test func readsJSON() throws {
    let content = try TableContent(TableReader.json(Data("""
      [{"id": 1, "ok": true, "x": 1.5, "tags": ["a", null], "due": "2026-12-25"},
       {"id": 2.0, "ok": false, "x": 2, "info": {"k": 1}, "due": null}]
      """.utf8)), columns: [])
    #expect(Dictionary(uniqueKeysWithValues: content.columns.map { ($0.name, $0.type) }) ==
              ["id": .integer, "ok": .boolean, "x": .double, "tags": .array, "due": .date,
               "info": .object])
    #expect(content.invalidRows.isEmpty)
    #expect(try self.column("tags", content) == [.array([.string("a"), .missing]), .missing])
    #expect(try self.column("info", content) == [.missing, .object(["k": .integer(1)])])
    #expect(throws: TableError.self) { try TableReader.json(Data("{}".utf8)) }
    #expect(throws: TableError.self) { try TableReader.json(Data("[1]".utf8)) }
    #expect(throws: TableError.self) { try TableReader.json(Data("[".utf8)) }
  }

  @Test func readsYAML() throws {
    let content = try TableContent(TableReader.yaml(Data("""
      - name: Tea
        price: 2.5
        stock: 10
        sold: true
      - name: Mate
        price: 3
        stock: many
      """.utf8)), columns: [])
    #expect(content.columns.map(\.name) == ["name", "price", "stock", "sold"])
    #expect(try self.column("price", content) == [.double(2.5), .double(3)])
    #expect(try self.column("sold", content) == [.boolean(true), .missing])
    // Both types are equally frequent
    #expect(content.columns[2].type == .integer && content.valid == [true, false])
    #expect(throws: TableError.self) { try TableReader.yaml(Data("a: 1".utf8)) }
    #expect(throws: TableError.self) { try TableReader.yaml(Data("a: [".utf8)) }
  }

  // MARK: - SQLite

  /// Creates a database with SQL statements.
  static func database(_ sql: String) throws -> Data {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer {
      try? FileManager.default.removeItem(at: url)
    }
    var database: OpaquePointer? = nil
    #expect(sqlite3_open(url.path(percentEncoded: false), &database) == SQLITE_OK)
    #expect(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
    #expect(sqlite3_close(database) == SQLITE_OK)
    return try Data(contentsOf: url)
  }

  static let shop = """
    CREATE TABLE "odd ""name" (id INTEGER, note TEXT);
    CREATE TABLE items (name TEXT, price REAL, active INTEGER, added TEXT, image BLOB);
    INSERT INTO items VALUES ('Tea', 2.5, 1, '2026-12-25', x'0102'), ('Mate', 3, 0, NULL, NULL);
    CREATE VIEW cheap AS SELECT name FROM items WHERE price < 3;
    """

  @Test func rowsKnowWhereTheyComeFrom() throws {
    let csv = try TableReader.csv(Data("a\n1\n\n2\n".utf8), delimiter: ",", hasHeader: true)
    #expect(csv.origins[1] == .record(1))
    #expect(try TableReader.json(Data("[{}]".utf8)).origins[0] == .record(0))
    let reader = try DatabaseReader(try TableReaderTests.database("""
      CREATE TABLE plain (name TEXT);
      INSERT INTO plain VALUES ('a'), ('b'), ('c');
      DELETE FROM plain WHERE name = 'b';
      CREATE TABLE odd (rowid TEXT, _ROWID_ TEXT);
      INSERT INTO odd VALUES ('x', 'y');
      CREATE TABLE full (rowid TEXT, _rowid_ TEXT, oid TEXT);
      INSERT INTO full VALUES ('x', 'y', 'z');
      CREATE TABLE keyed (v TEXT, "b ""c" INTEGER, a TEXT, PRIMARY KEY (a, "b ""c")) WITHOUT ROWID;
      INSERT INTO keyed VALUES ('v', 2, 'k');
      CREATE VIEW names AS SELECT name FROM plain;
      """))
    let plain = try reader.rows(ofTable: "plain")
    #expect(plain.columns.names == ["name"] && plain.rows == [[.string("a")], [.string("c")]])
    #expect(plain.origins == .keys([[.integer(1)], [.integer(3)]], names: ["rowid"]))
    let odd = try reader.rows(ofTable: "odd")
    #expect(odd.columns.names == ["rowid", "_ROWID_"])
    #expect(odd.origins[0] == .key([.integer(1)], names: ["oid"]))
    #expect(try reader.rows(ofTable: "full").origins == .none)
    let keyed = try reader.rows(ofTable: "keyed")
    #expect(keyed.columns.names == ["v", "b \"c", "a"])
    #expect(keyed.origins[0] == .key([.string("k"), .integer(2)], names: ["a", "b \"c"]))
    #expect(try reader.rows(ofTable: "names").origins == .none)
    #expect(try reader.rows("SELECT * FROM plain").origins == .none)
  }

  @Test func readsDatabases() throws {
    let reader = try DatabaseReader(try TableReaderTests.database(TableReaderTests.shop))
    #expect(try reader.tableNames() == ["cheap", "items", "odd \"name"])
    #expect(try reader.rows(ofTable: "odd \"name").columns.names == ["id", "note"])
    let items = try TableContent(reader.rows(ofTable: "items"), columns: [
      TableColumn("name", .string), TableColumn("active", .boolean), TableColumn("added", .date),
      TableColumn("image", .data)
    ])
    #expect(items.invalidRows.isEmpty)
    #expect(items.values == [[.string("Tea"), .string("Mate")], [.boolean(true), .boolean(false)],
                             [.date(try self.date(2026, 12, 25)), .missing],
                             [.data(Data([1, 2])), .missing]])
  }

  @Test func queriesDatabases() throws {
    let reader = try DatabaseReader(try TableReaderTests.database(TableReaderTests.shop))
    let rows = try reader.rows("SELECT name, price * ? AS total FROM items WHERE name = ?;",
                               parameters: [CellValue(2), CellValue("Mate")])
    #expect(rows.columns.names == ["name", "total"])
    #expect(rows.rows == [[.string("Mate"), .double(6)]])
    for query in ["", "SELECT", "SELECT * FROM missing", "DELETE FROM items", "SELECT ?",
                  "SELECT 1; SELECT 2", "CREATE TABLE t (a)"] {
      #expect(throws: TableError.self) { try reader.rows(query) }
    }
  }

  @Test func readsDatabasesWithLogsAndEmptyOnes() throws {
    let data = try TableReaderTests.database("PRAGMA journal_mode = WAL;" + TableReaderTests.shop)
    // The versions in the header say that the database uses a write-ahead log
    #expect(data[18] == 2 && data[19] == 2)
    #expect(try DatabaseReader(data).rows(ofTable: "items").rows.count == 2)
    #expect(try DatabaseReader(Data()).tableNames() == [])
  }

  @Test func stopsQueries() throws {
    let reader = try DatabaseReader(try TableReaderTests.database(TableReaderTests.shop),
                                    isCancelled: { true })
    #expect(throws: TableError.self) {
      try reader.rows("""
        WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n) SELECT max(i) FROM n
        """)
    }
  }

  @Test func rejectsFilesThatAreNoDatabases() {
    #expect(throws: TableError.self) {
      try DatabaseReader(Data("This is text, not a database.".utf8)).tableNames()
    }
  }

  // MARK: - Regions

  @Test func findsRegions() throws {
    var sheet = WorkbookSheet(name: "Data")
    for name in ["B2", "C2", "B3", "C4", "E2", "B6"] {
      sheet.cells[try #require(CellPosition(name))] = Cell(.value(CellValue(1)))
    }
    let area = CellArea("B2:C4")
    #expect(sheet.region(around: try #require(CellPosition("B2"))) == area)
    #expect(sheet.region(around: try #require(CellPosition("C3"))) == area)
    #expect(sheet.region(around: try #require(CellPosition("H9"))) == nil)
  }
}
