//
//  TableFileTextTests.swift
//  LispSheetsTests
//

import Foundation
import Testing
@testable import LispSheets

///
/// Edits of the bytes of CSV, TSV and JSON files. Everything beside the edited values has to stay.
///
struct TableFileTextTests {

  private struct Generator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
      self.state &+= 0x9E3779B97F4A7C15
      var z = self.state
      z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
      z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
      return z ^ (z >> 31)
    }
  }

  private func apply(_ patch: DataPatch, to text: String) -> String {
    let data = Data(text.utf8)
    let (new, inverse) = patch.applied(to: data)
    #expect(inverse.applied(to: new).data == data)
    return String(decoding: new, as: UTF8.self)
  }

  private func csv(_ text: String, _ delimiter: String = ",") throws -> DelimitedText {
    return try DelimitedText(Data(text.utf8), delimiter: delimiter)
  }

  private func records(_ text: String, _ delimiter: String = ",") throws -> [[String]] {
    let file = try self.csv(text, delimiter)
    return (0..<file.recordCount).map { file.texts(ofRecord: $0) }
  }

  // MARK: - Patches

  @Test func patchesWorkOnPartsOfData() {
    let data = Data("--abcdef".utf8).dropFirst(2)
    var patch = DataPatch()
    patch.replace(1..<2, with: Array("XYZ".utf8))
    patch.remove(2..<3)
    patch.insert(Array("!".utf8), at: 6)
    let (new, inverse) = patch.applied(to: data)
    #expect(new == Data("aXYZdef!".utf8))
    #expect(inverse.applied(to: new).data == Data("abcdef".utf8))
    #expect(DataPatch().applied(to: data).data == Data("abcdef".utf8))
  }

  // MARK: - CSV

  @Test func replacesFields() throws {
    let text = "\u{FEFF}a,b,c\r\n\r\n1,\"x\",3\n4\n\"5\"\"\",6,7,8"
    let file = try self.csv(text)
    #expect(file.recordCount == 4)
    let edits: [(Int, Int, String, String)] = [
      (1, 0, "10", "\u{FEFF}a,b,c\r\n\r\n10,\"x\",3\n4\n\"5\"\"\",6,7,8"),
      // Quotes stay, and others are only added if they are necessary
      (1, 1, "y", "\u{FEFF}a,b,c\r\n\r\n1,\"y\",3\n4\n\"5\"\"\",6,7,8"),
      (1, 2, "3,5", "\u{FEFF}a,b,c\r\n\r\n1,\"x\",\"3,5\"\n4\n\"5\"\"\",6,7,8"),
      (1, 2, "a\"b", "\u{FEFF}a,b,c\r\n\r\n1,\"x\",\"a\"\"b\"\n4\n\"5\"\"\",6,7,8"),
      (1, 2, " 3", "\u{FEFF}a,b,c\r\n\r\n1,\"x\",\" 3\"\n4\n\"5\"\"\",6,7,8"),
      // Short records get the missing fields
      (2, 2, "z", "\u{FEFF}a,b,c\r\n\r\n1,\"x\",3\n4,,z\n\"5\"\"\",6,7,8"),
      // An empty line would be no record
      (2, 0, "", "\u{FEFF}a,b,c\r\n\r\n1,\"x\",3\n\"\"\n\"5\"\"\",6,7,8"),
      (3, 3, "", "\u{FEFF}a,b,c\r\n\r\n1,\"x\",3\n4\n\"5\"\"\",6,7,"),
      (3, 0, "5\"", text)
    ]
    for (record, field, new, expected) in edits {
      let result = self.apply(file.patch([record: [field: new]]), to: text)
      #expect(result == expected)
      #expect(try self.records(result)[record][field] == new)
    }
  }

  @Test func addsRecords() throws {
    func add(_ text: String, _ count: Int = 1, fields: Int = 2) throws -> String {
      let records = Array(repeating: [1: "x"], count: count)
      return self.apply(try self.csv(text).patch([:], adding: records, fieldCount: fields), to: text)
    }
    #expect(try add("a,b\n1,2\n") == "a,b\n1,2\n,x\n")
    #expect(try add("a,b\r\n1,2", 2) == "a,b\r\n1,2\r\n,x\r\n,x")
    #expect(try add("a,b") == "a,b\n,x")
    #expect(try add("a,b,c\n\n\n", fields: 3) == "a,b,c\n,x,\n\n\n")
    #expect(try add("") == ",x\n")
    #expect(try add("\u{FEFF}") == "\u{FEFF},x\n")
    let file = try self.csv("a\n1\n")
    #expect(self.apply(file.patch([:], adding: [[:]], fieldCount: 1), to: "a\n1\n") ==
              "a\n1\n\"\"\n")
  }

  @Test func removesRecords() throws {
    func remove(_ text: String, _ records: Set<Int>) throws -> String {
      return self.apply(try self.csv(text).patch(removing: records), to: text)
    }
    let text = "a\n1\n\n\"2\n\"\r\n3"
    #expect(try remove(text, [1]) == "a\n\n\"2\n\"\r\n3")
    #expect(try remove(text, [2]) == "a\n1\n\n3")
    #expect(try remove(text, [3]) == "a\n1\n\n\"2\n\"")
    #expect(try remove(text, [1, 2, 3]) == "a\n")
    #expect(try remove("a\n1\n2", [1, 2]) == "a")
    #expect(try remove("1\n2\n", [0, 1]) == "")
    #expect(try remove("1", [0]) == "")
  }

  @Test func changesFieldsOfAllRecords() throws {
    let text = "a,b,c\r\n1,\"2\",3\n4\n5,6\n,7"
    let file = try self.csv(text)
    #expect(self.apply(file.patch(insertingField: 1, name: "n,m"), to: text) ==
              "a,\"n,m\",b,c\r\n1,,\"2\",3\n4,\n5,,6\n,,7")
    #expect(self.apply(file.patch(insertingField: 0, name: nil), to: text) ==
              ",a,b,c\r\n,1,\"2\",3\n,4\n,5,6\n,,7")
    #expect(self.apply(file.patch(insertingField: 3, name: "n"), to: text) ==
              "a,b,c,n\r\n1,\"2\",3,\n4\n5,6\n,7")
    #expect(self.apply(file.patch(removingField: 1), to: text) == "a,c\r\n1,3\n4\n5\n\"\"")
    #expect(self.apply(file.patch(removingField: 0), to: text) == "b,c\r\n\"2\",3\n\"\"\n6\n7")
    #expect(self.apply(file.patch(removingField: 2), to: text) == "a,b\r\n1,\"2\"\n4\n5,6\n,7")
  }

  /// A file whose parts are known, so that the expected result does not depend on the parser
  private struct RandomFile {
    var start: String
    var delimiter: String
    /// The fields as they are in the file, and what follows each record
    var records: [(fields: [String], end: String)]

    var text: String {
      return self.start + self.records.map {
        $0.fields.joined(separator: self.delimiter) + $0.end
      }.joined()
    }

    init(_ random: inout Generator) {
      self.start = ["", "", "\u{FEFF}"].randomElement(using: &random)!
      self.delimiter = [",", ";", "\t", "|", "§", "→", "🙂"].randomElement(using: &random)!
      let plain = ["", "a", "12", "é", " x", "y ", "a\"b", "🙃", "3.5"]
      let quoted = ["\"\"", "\"a\"", "\"\(self.delimiter)\"", "\"x\"\"y\"", "\"1\n2\"", "\"\r\n\"",
                    "\"a\"b"]
      let ends = ["\n", "\n", "\r\n", "\r", "\n\n", "\r\n\r\n"]
      let count = Int.random(in: 1...6, using: &random)
      self.records = (0..<count).map { _ in
        var fields = (0..<Int.random(in: 1...4, using: &random)).map { _ in
          (Bool.random(using: &random) ? plain : quoted).randomElement(using: &random)!
        }
        if fields == [""] {
          fields = ["z"]
        }
        return (fields, ends.randomElement(using: &random)!)
      }
      if Bool.random(using: &random) {
        self.records[count - 1].end = ""
      }
    }
  }

  @Test func randomEditsKeepAllOtherBytes() throws {
    var random = Generator(state: 20270101)
    let values = ["", "b", "1,5", "x;y", "t\tt", "|", "§", "→", "🙂", "\"", "q\"q", "l\nl", "\r",
                  " s", "s ", "漢字"]
    for _ in 0..<4000 {
      let file = RandomFile(&random)
      let parsed = try self.csv(file.text, file.delimiter)
      try #require(parsed.recordCount == file.records.count)
      let old = try self.records(file.text, file.delimiter)
      let record = Int.random(in: 0..<file.records.count, using: &random)
      let field = Int.random(in: 0..<5, using: &random)
      let value = values.randomElement(using: &random)!
      // An edit
      let edited = self.apply(parsed.patch([record: [field: value]]), to: file.text)
      var expected = old
      while !value.isEmpty && expected[record].count <= field {
        expected[record].append("")
      }
      if field < expected[record].count {
        expected[record][field] = value
      }
      #expect(try self.records(edited, file.delimiter) == expected)
      if field < old[record].count {
        // What is before and after the field
        var head = file
        head.records[record...] = []
        let fields = file.records[record].fields
        let before = head.text + fields[..<field].map { $0 + file.delimiter }.joined()
        var tail = file
        tail.start = ""
        tail.records[...record] = []
        let after = fields[(field + 1)...].map { file.delimiter + $0 }.joined() +
          file.records[record].end + tail.text
        #expect(Array(edited.utf8).starts(with: before.utf8))
        #expect(Array(edited.utf8).reversed().starts(with: after.utf8.reversed()))
      }
      // Deleting a record
      var rest = old
      rest.remove(at: record)
      let removed = self.apply(parsed.patch(removing: [record]), to: file.text)
      #expect(try self.records(removed, file.delimiter) == rest)
      if record < file.records.count - 1 {
        // Empty lines behind a record stay
        var other = file
        let end = file.records[record].end
        let lineEnd = end.hasPrefix("\r\n") ? "\r\n" : String(end.unicodeScalars.prefix(1))
        other.records.remove(at: record)
        let left = String(end.unicodeScalars.dropFirst(lineEnd.unicodeScalars.count))
        let prefix = file.start + file.records[..<record].map {
          $0.fields.joined(separator: file.delimiter) + $0.end
        }.joined()
        #expect(Array(removed.utf8) == Array(prefix.utf8) + Array(left.utf8) +
                  Array(other.text.utf8).dropFirst(prefix.utf8.count))
      }
      // A new record
      let added = self.apply(parsed.patch([:], adding: [[1: value]], fieldCount: 3), to: file.text)
      #expect(try self.records(added, file.delimiter) == old + [["", value, ""]])
      // Columns
      let inserted = self.apply(parsed.patch(insertingField: field, name: value), to: file.text)
      let expectedRecords = old.enumerated().map { index, texts in
        var texts = texts
        if field <= texts.count {
          texts.insert(index == 0 ? value : "", at: field)
        }
        return texts
      }
      #expect(try self.records(inserted, file.delimiter) == expectedRecords)
      let narrowed = self.apply(parsed.patch(removingField: field), to: file.text)
      #expect(try self.records(narrowed, file.delimiter) == old.map { texts in
        var texts = texts
        if field < texts.count {
          texts.remove(at: field)
        }
        return texts.isEmpty ? [""] : texts
      })
    }
  }

  // MARK: - JSON

  private func json(_ text: String) throws -> JSONTableText {
    return try JSONTableText(Data(text.utf8))
  }

  private func literal(_ text: String) -> [UInt8] {
    return Array(text.utf8)
  }

  @Test func replacesValuesInJSON() throws {
    let text = """
      [
        {"a": 1.50, "b" : "x\\u00e9",   "c": [1, {"a": 2}]},
        { "b": null, "a": 1e3 },
        {}
      ]

      """
    let file = try self.json(text)
    #expect(file.literal(object: 0, key: "a") == self.literal("1.50"))
    #expect(file.literal(object: 1, key: "c") == nil)
    func set(_ object: Int, _ key: String, _ new: String) throws -> String {
      return self.apply(try file.patch([object: [(key, self.literal(new))]]), to: text)
    }
    #expect(try set(0, "a", "2") == text.replacing("1.50", with: "2"))
    #expect(try set(0, "b", "\"y\"") == text.replacing("\"x\\u00e9\"", with: "\"y\""))
    #expect(try set(1, "b", "true") == text.replacing("null", with: "true"))
    // A new key gets its place from the other objects, or the end
    #expect(try set(1, "c", "3") == text.replacing("1e3 }", with: "1e3, \"c\": 3 }"))
    #expect(try set(1, "new", "3") == text.replacing("1e3 }", with: "1e3, \"new\": 3 }"))
    #expect(try set(2, "a", "3") == text.replacing("{}", with: "{ \"a\": 3 }"))
  }

  @Test func addsAndRemovesObjects() throws {
    let pretty = "[\n  {\n    \"a\": 1,\n    \"b\": 2\n  },\n  {\n    \"a\": 3\n  }\n]\n"
    let compact = "[{\"b\":1,\"a\":2},{\"b\":3,\"a\":4}]"
    func add(_ text: String) throws -> String {
      let object = [(key: "a", literal: self.literal("7")), (key: "b", literal: self.literal("8"))]
      return self.apply(try self.json(text).patch([:], adding: [object]), to: text)
    }
    #expect(try add(pretty) == "[\n  {\n    \"a\": 1,\n    \"b\": 2\n  },\n  {\n    \"a\": 3\n  }," +
              "\n  {\n    \"a\": 7,\n    \"b\": 8\n  }\n]\n")
    #expect(try add(compact) == "[{\"b\":1,\"a\":2},{\"b\":3,\"a\":4},{\"b\":8,\"a\":7}]")
    #expect(try add("[]") == "[\n  {\"a\": 7, \"b\": 8}\n]")
    #expect(try add("[ {\"a\": 1} ]\n") == "[ {\"a\": 1}, {\"a\": 7, \"b\": 8} ]\n")
    func remove(_ text: String, _ objects: Set<Int>) throws -> String {
      return self.apply(try self.json(text).patch(removing: objects), to: text)
    }
    #expect(try remove(compact, [0]) == "[{\"b\":3,\"a\":4}]")
    #expect(try remove(compact, [1]) == "[{\"b\":1,\"a\":2}]")
    #expect(try remove(pretty, [1]) == "[\n  {\n    \"a\": 1,\n    \"b\": 2\n  }\n]\n")
    #expect(try remove(pretty, [0, 1]) == "[]\n")
    #expect(try remove("[1, 2, 3, 4]", [1, 2]) == "[1, 4]")
    #expect(try remove("[1, 2, 3, 4]", [0, 2, 3]) == "[2]")
  }

  @Test func refusesWhatIsNotClear() throws {
    let file = try self.json("[{\"a\": 1, \"\\u0061\": 2, \"b\": 3}]")
    #expect(throws: TableError.self) { try file.patch([0: [("a", self.literal("5"))]]) }
    #expect(throws: TableError.self) { try self.json("{\"a\": 1}") }
    let utf16 = try #require("[{\"a\": 1}]".data(using: .utf16LittleEndian))
    #expect(throws: TableError.self) { try JSONTableText(utf16) }
  }

  @Test func writesText() throws {
    for text in ["", "a\"b\\c", "l\n\r\t\u{1}", "é🙂\u{2028}", "/"] {
      #expect(JSONTableText.string(JSONTableText.literal(text)) == text)
    }
    #expect(["0", "-1.50", "1e3", "2E-7"].allSatisfy { JSONTableText.isNumber($0) })
    #expect(!["", "+1", ".5", "01", "1.", "nan", "0x1", "1 "].contains { JSONTableText.isNumber($0) })
  }

  @Test func randomEditsKeepAllOtherBytesOfJSON() throws {
    var random = Generator(state: 7)
    let literals = ["1", "-2.50", "1E+2", "null", "true", "\"\"", "\"a,}]\\\"\"", "\"\\\\\"", "[]",
                    "[1, {\"a\": \"]\"}]", "{\"b\" : 1}", "\"é🙂\""]
    for _ in 0..<3000 {
      func space() -> String {
        return ["", "", " ", "\n  ", "\r\n\t"].randomElement(using: &random)!
      }
      var objects: [String] = []
      var spans: [(object: Int, key: String, before: Int, count: Int)] = []
      var text = space() + "["
      let count = Int.random(in: 1...5, using: &random)
      for object in 0..<count {
        var keys = ["a", "b", "c d", "é"].shuffled(using: &random)
        keys.removeLast(Int.random(in: 0...3, using: &random))
        text += space()
        let start = text.utf8.count
        text += "{" + space()
        for (index, key) in keys.enumerated() {
          text += "\"\(key)\"" + space() + ":" + space()
          let literal = literals.randomElement(using: &random)!
          spans.append((object, key, text.utf8.count, literal.utf8.count))
          text += literal + space() + (index < keys.count - 1 ? "," + space() : "")
        }
        text += "}"
        objects.append(String(decoding: Array(text.utf8)[start...], as: UTF8.self))
        text += space() + (object < count - 1 ? "," : "")
      }
      text += "]" + space()
      let file = try self.json(text)
      let bytes = Array(text.utf8)
      let span = spans.randomElement(using: &random)!
      let new = self.literal(literals.randomElement(using: &random)!)
      let edited = self.apply(try file.patch([span.object: [(span.key, new)]]), to: text)
      #expect(Array(edited.utf8) == bytes[..<span.before] + new +
                bytes[(span.before + span.count)...])
      // A key that is missing, a new object, and deleting
      func rows(_ text: String) throws -> [NSDictionary] {
        return try #require(JSONSerialization.jsonObject(with: Data(text.utf8))
                              as? [NSDictionary])
      }
      let old = try rows(text)
      let value = self.literal("42")
      let changed = self.apply(try file.patch([span.object: [("b", value)]],
                                              adding: [[("x", value)]]), to: text)
      let object = try #require(old[span.object].mutableCopy() as? NSMutableDictionary)
      object["b"] = 42
      var expected = old
      expected[span.object] = object
      #expect(try rows(changed) == expected + [NSDictionary(dictionary: ["x": 42])])
      for (index, object) in objects.enumerated() where index != span.object {
        #expect(changed.contains(object))
      }
      let removed = self.apply(try file.patch(removing: [span.object]), to: text)
      var rest = old
      rest.remove(at: span.object)
      #expect(try rows(removed) == rest)
    }
  }
}
