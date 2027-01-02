//
//  TextEncodingTests.swift
//  LispSheetsTests
//

import Foundation
import LispKitCS
import Testing
@testable import LispSheets

/// Tests of the encodings of text files: how they are detected, and that everything that reads or
/// writes the text of an asset uses the same one
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct TextEncodingTests {

  private let undoManager = UndoManager()

  nonisolated private static func encode(_ text: String,
                                         _ encoding: TextEncoding,
                                         mark: [UInt8] = []) throws -> Data {
    let empty = try #require(TextFile(Data(), encoding))
    return Data(mark) + (try #require(empty.data(for: text)))
  }

  // MARK: - Detection

  nonisolated private static let german = "Name,Ort\nMüller,Köln\nGroß,Österreich\n"
  nonisolated private static let sentence =
    "Die Größe der Straße überrascht schöne Mädchen. Ärger über Öl.\n"
  nonisolated private static let polish = "Zażółć gęślą jaźń, Łódź, źdźbło, święta\n"
  nonisolated private static let russian = "id,имя\n1,Иван\n2,Привет, мир. Это короткий текст.\n"
  nonisolated private static let japanese = "名前,値段\nりんご,100\nこんにちは世界。日本語のテキストです。\n"

  @Test(arguments: [
    (german, .utf8), (german, .utf16LittleEndian), (german, .utf16BigEndian),
    (german, .windows1252), (german, .macRoman), ("Äpfel", .windows1252), ("Äpfel", .macRoman),
    ("id,name\n1,Müller\n2,Smith\n", .windows1252), ("id,name\n1,Müller\n2,Smith\n", .macRoman),
    (sentence, .windows1252), (sentence, .macRoman), ("für 5 € „gut“ – schön", .windows1252),
    ("für 5 € im Café", .isoLatin9), ("Été à la forêt, garçon déjà là. L’été", .windows1252),
    ("Été à la forêt, garçon déjà là. L’été", .macRoman), ("El niño comió aquí", .windows1252),
    (polish, .windows1250), ("Příliš žluťoučký kůň úpěl ďábelské ódy\n", .windows1250),
    (russian, .windows1251), (japanese, .shiftJIS), (japanese, .eucJP),
    ("名称,价格\n苹果,一百\n这是一个中文文本文件。\n", .gb18030),
    ("名稱,價格\n蘋果,一百\n這是一個中文文字檔案。\n", .big5),
    ("이름,가격\n사과,백\n안녕하세요 세계. 한국어 텍스트입니다.\n", .eucKR)
  ] as [(String, TextEncoding)])
  func detects(text: String, encoding: TextEncoding) throws {
    let data = try TextEncodingTests.encode(text, encoding)
    #expect(TextEncoding.detect(data) == encoding)
    let file = try #require(TextFile(data, nil))
    #expect(file.text == text && file.isLossless(data))
    // The slice of some other data has other indices
    #expect(TextEncoding.detect((Data([0x41]) + data).dropFirst()) == encoding)
  }

  @Test func detectsUnicodeAndBinaryFiles() throws {
    #expect(TextEncoding.detect(Data()) == .utf8)
    #expect(TextEncoding.detect(Data("a,b\r\n1,2\r\n".utf8)) == .utf8)
    // A mark at the start, which the text does not contain and which stays
    for (encoding, mark) in [(TextEncoding.utf8, [0xEF, 0xBB, 0xBF]),
                             (.utf16LittleEndian, [0xFF, 0xFE]),
                             (.utf16BigEndian, [0xFE, 0xFF])] as [(TextEncoding, [UInt8])] {
      let data = try TextEncodingTests.encode("日本", encoding, mark: mark)
      for chosen in [nil, encoding] {
        let file = try #require(TextFile(data, chosen))
        #expect(file.text == "日本" && file.encoding == encoding && file.isLossless(data))
        #expect(file.data(for: "é") ==
                  (try TextEncodingTests.encode("é", encoding, mark: mark)))
      }
    }
    for bytes in [[0xFF, 0xFE, 0x41], [0x41, 0, 0x42], [0, 0, 0, 0],
                  [0x50, 0x4B, 3, 4, 20, 0, 6, 0, 8, 0, 0, 0, 33, 0, 0x9F, 0xE8],
                  [0x89, 1, 2, 3, 4, 0xFF, 0xD8]] as [[UInt8]] {
      #expect(TextEncoding.detect(Data(bytes)) == nil)
    }
    var random = SystemRandomNumberGenerator()
    for _ in 0..<50 {
      let data = Data((0..<2000).map { _ in UInt8.random(in: 0...255, using: &random) })
      #expect(TextEncoding.detect(data) == nil)
    }
  }

  @Test(arguments: TextEncoding.allCases)
  func readsAndWritesAllEncodings(encoding: TextEncoding) throws {
    #expect(TextEncoding(rawValue: encoding.rawValue) == encoding)
    let data = try TextEncodingTests.encode("a,b\r\n1,2\n", encoding)
    let file = try #require(TextFile(data, encoding))
    #expect(file.text == "a,b\r\n1,2\n" && file.isLossless(data))
    #expect((file.data(for: "😀") == nil) ==
              ![.utf8, .utf16LittleEndian, .utf16BigEndian, .gb18030].contains(encoding))
    #expect(encoding.canEncode("😀") == (file.data(for: "😀") != nil))
  }

  @Test func titles() {
    #expect(TextEncoding.utf8.shortTitle == "UTF-8")
    #expect(TextEncoding.windows1252.shortTitle == "Windows-1252")
  }

  // MARK: - Assets

  private func makeModel(_ files: [String: Data]) throws -> WorkbookModel {
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let model = WorkbookModel(codeTrust: CodeTrust(defaults: defaults))
    model.trust()
    try model.addAssets(files.map { ImportedFile(path: $0.key, data: $0.value) })
    for name in files.keys {
      try model.setAsset(name, isLocked: false)
    }
    self.undoManager.groupsByEvent = false
    return model
  }

  /// Makes a change that can be undone. All others cannot.
  private func step(_ model: WorkbookModel, _ change: () throws -> Void) rethrows {
    model.undoManager = self.undoManager
    self.undoManager.beginUndoGrouping()
    defer {
      self.undoManager.endUndoGrouping()
      model.undoManager = nil
    }
    try change()
  }

  private func reopen(_ model: WorkbookModel) throws -> WorkbookModel {
    let root = try WorkbookFiles().write(
      WorkbookSnapshot(workbook: model.savedWorkbook, newAssets: model.newAssets), previous: nil)
    let files = WorkbookFiles()
    let snapshot = try files.read(root)
    #expect(snapshot.problems.map(\.description) == [])
    let defaults = try #require(UserDefaults(suiteName: "test." + UUID().uuidString))
    let opened = WorkbookModel(snapshot.workbook, assets: files,
                               codeTrust: CodeTrust(defaults: defaults))
    opened.trust()
    return opened
  }

  @Test func changesTheEncodingButNotTheData() throws {
    let data = try TextEncodingTests.encode(TextEncodingTests.german, .windows1252)
    let model = try self.makeModel(["a.csv": data])
    #expect(model.text(ofAsset: "a.csv") == TextEncodingTests.german)
    // Also if the file is locked
    try model.setAsset("a.csv", isLocked: true)
    try self.step(model) { try model.setEncoding(.macRoman, ofAsset: "a.csv") }
    #expect(model.text(ofAsset: "a.csv")?.contains("M¸ller") ?? false)
    #expect(try model.assets.data(ofAsset: "a.csv") == data)
    #expect(model.workbook.assets["a.csv"]?.isLocked == true)
    // It is saved, and the file keeps it with another name
    let opened = try self.reopen(model)
    #expect(opened.workbook.assets["a.csv"]?.encoding == .macRoman)
    _ = try opened.moveAsset(at: "a.csv", to: "Texts/b.csv")
    #expect(opened.workbook.assets["Texts/b.csv"]?.encoding == .macRoman)
    _ = try opened.duplicateAsset(at: "Texts/b.csv")
    #expect(opened.workbook.assets.entries.map(\.encoding) == [.macRoman, .macRoman])
    // Other data has its own encoding
    try opened.replaceAsset("Texts/b.csv", with: Data("ü".utf8))
    #expect(opened.workbook.assets["Texts/b.csv"]?.encoding == nil)
    self.undoManager.undo()
    #expect(model.workbook.assets["a.csv"]?.encoding == nil)
    #expect(model.text(ofAsset: "a.csv") == TextEncodingTests.german)
    // A file that is not text in this encoding has no text, but the encoding can be changed
    try model.setEncoding(.utf8, ofAsset: "a.csv")
    #expect(model.text(ofAsset: "a.csv") == nil)
    try model.setEncoding(nil, ofAsset: "a.csv")
    #expect(model.text(ofAsset: "a.csv") == TextEncodingTests.german)
  }

  @Test func keepsTheEncodingOfEditedText() throws {
    let model = try self.makeModel([
      "a.txt": try TextEncodingTests.encode("Müller\r\n", .windows1252),
      "b.txt": try TextEncodingTests.encode("für", .utf16LittleEndian, mark: [0xFF, 0xFE]),
      "c.txt": Data("abc".utf8)
    ])
    try model.setText("Müller\r\nGroß\r\n", ofAsset: "a.txt")
    #expect(try model.assets.data(ofAsset: "a.txt") ==
              (try TextEncodingTests.encode("Müller\r\nGroß\r\n", .windows1252)))
    #expect(model.workbook.assets["a.txt"]?.encoding == nil)
    // Without umlauts, the file would seem to be UTF-8. The next one is still written as before.
    try model.setText("Muller\r\n", ofAsset: "a.txt")
    #expect(model.workbook.assets["a.txt"]?.encoding == .windows1252)
    try model.setText("Möller\r\n", ofAsset: "a.txt")
    #expect(try model.assets.data(ofAsset: "a.txt") ==
              (try TextEncodingTests.encode("Möller\r\n", .windows1252)))
    try model.setText("ü日", ofAsset: "b.txt")
    #expect(try model.assets.data(ofAsset: "b.txt") ==
              (try TextEncodingTests.encode("ü日", .utf16LittleEndian, mark: [0xFF, 0xFE])))
    #expect(model.workbook.assets["b.txt"]?.encoding == nil)
    try model.setText("abü", ofAsset: "c.txt")
    #expect(try model.assets.data(ofAsset: "c.txt") == Data("abü".utf8))
    #expect(model.workbook.assets["c.txt"]?.encoding == nil)
  }

  @Test func offersUTF8ForOtherCharacters() throws {
    let data = try TextEncodingTests.encode("Müller", .windows1252)
    let model = try self.makeModel(["a.txt": data, "b.txt": Data("b".utf8)])
    let draft = AssetDraft()
    let entry = try #require(model.workbook.assets["a.txt"])
    let other = try #require(model.workbook.assets["b.txt"])
    #expect(draft.encoding(of: entry, in: model) == .windows1252)
    draft.set("Müller 日本", of: entry)
    draft.set("bb", of: other)
    #expect(throws: WorkbookModel.ModelError.self) {
      try draft.commit(to: model)
    }
    // Nothing is lost: the text is still there, and the other file has its own
    #expect(draft.error(of: entry)?.needsUTF8 == true && draft.error(of: other) == nil)
    #expect(draft.text(of: entry, in: model) == "Müller 日本")
    #expect(try model.assets.data(ofAsset: "a.txt") == data)
    #expect(model.text(ofAsset: "b.txt") == "bb")
    try self.step(model) { try draft.convertToUTF8(entry, model) }
    #expect(draft.error(of: entry) == nil && !draft.hasChanges(of: entry))
    #expect(try model.assets.data(ofAsset: "a.txt") == Data("Müller 日本".utf8))
    let converted = try #require(model.workbook.assets["a.txt"])
    #expect(draft.encoding(of: converted, in: model) == .utf8)
    self.undoManager.undo()
    #expect(model.text(ofAsset: "a.txt") == "Müller")
    try model.setAsset("a.txt", isLocked: true)
    #expect(throws: WorkbookModel.ModelError.self) {
      try model.convertToUTF8(asset: "a.txt")
    }
    #expect(try model.assets.data(ofAsset: "a.txt") == data)
  }

  // MARK: - Tables and programs

  private func rows(_ model: WorkbookModel, _ id: TableID) -> [String] {
    guard let content = model.shownContent(ofTable: id) else {
      return [model.tableState(id).error ?? "nothing"]
    }
    return (0..<content.rowCount).map { row in
      content.columns.indices.map { content.original(row: row, column: $0).text }
        .joined(separator: " ")
    }
  }

  private func edit(_ model: WorkbookModel,
                    _ id: TableID,
                    _ inputs: [TablePosition: String]) throws {
    let sheet = model.workbook.sheets[0]
    let table = try #require(sheet.tables.first { $0.id == id })
    try self.step(model) {
      try model.rowEditor(of: table, ofSheet: sheet.id).set(inputs.mapValues { .typed($0) })
    }
  }

  @Test(arguments: [(.windows1252, []), (.utf16LittleEndian, [0xFF, 0xFE]),
                    (.utf16BigEndian, [])] as [(TextEncoding, [UInt8])])
  func savesTables(encoding: TextEncoding, mark: [UInt8]) async throws {
    func encode(_ text: String) throws -> Data {
      return try TextEncodingTests.encode(text, encoding, mark: mark)
    }
    let model = try self.makeModel(["a.csv": try encode("Name;Ort\r\n\"Müller\";Köln\r\nX;Y\r\n")])
    let sheet = try model.addSheet(named: "S")
    // The delimiter is detected, too
    let id = try model.addTable(fromAsset: "a.csv", toSheet: sheet)
    await model.waitUntilIdle()
    #expect(self.rows(model, id) == ["Müller Köln", "X Y"])
    try self.edit(model, id, [TablePosition(row: 1, column: 1): "Zürich",
                              TablePosition(row: 2, column: 0): "Groß"])
    #expect(self.rows(model, id) == ["Müller Köln", "X Zürich", "Groß "])
    // The encoding cannot be changed now
    #expect(throws: WorkbookModel.ModelError.self) {
      try model.setEncoding(.macRoman, ofAsset: "a.csv")
    }
    let opened = try self.reopen(model)
    await opened.waitUntilIdle()
    for model in [model, opened] {
      try model.saveTable(id)
      await model.waitUntilIdle()
      #expect(try model.assets.data(ofAsset: "a.csv") ==
                (try encode("Name;Ort\r\n\"Müller\";Köln\r\nX;Zürich\r\nGroß;\r\n")))
      #expect(self.rows(model, id) == ["Müller Köln", "X Zürich", "Groß "])
    }
    // Deleting all rows with umlauts must not change the encoding
    let table = model.workbook.sheets[0].tables[0]
    try await model.rowEditor(of: table, ofSheet: sheet).delete([0, 1, 2])
    try model.saveTable(id)
    await model.waitUntilIdle()
    #expect(try model.assets.data(ofAsset: "a.csv") == (try encode("Name;Ort\r\n")))
    try self.edit(model, id, [TablePosition(row: 0, column: 0): "Ä"])
    try model.saveTable(id)
    await model.waitUntilIdle()
    #expect(try model.assets.data(ofAsset: "a.csv") == (try encode("Name;Ort\r\nÄ;\r\n")))
  }

  @Test func refusesCharactersInTables() async throws {
    let data = try TextEncodingTests.encode("Name,Ort\nMüller,Köln\n", .windows1252)
    let model = try self.makeModel(["a.csv": data])
    let sheet = try model.addSheet(named: "S")
    let id = try model.addTable(fromAsset: "a.csv", toSheet: sheet)
    await model.waitUntilIdle()
    #expect(throws: (any Error).self) {
      try self.edit(model, id, [TablePosition(row: 0, column: 0): "日本"])
    }
    #expect(!model.isModified(id))
    #expect(throws: (any Error).self) {
      try model.renameFileColumn("Ort", to: "場所", ofTable: id, sheet: sheet)
    }
    try model.renameFileColumn("Ort", to: "Größe", ofTable: id, sheet: sheet)
    await model.waitUntilIdle()
    #expect(try model.assets.data(ofAsset: "a.csv") ==
              (try TextEncodingTests.encode("Name,Größe\nMüller,Köln\n", .windows1252)))
    // Another encoding shows the table in another way, and undoing it restores this
    try self.step(model) { try model.setEncoding(.macRoman, ofAsset: "a.csv") }
    await model.waitUntilIdle()
    #expect(self.rows(model, id) == ["M¸ller Kˆln"])
    self.undoManager.undo()
    await model.waitUntilIdle()
    #expect(self.rows(model, id) == ["Müller Köln"])
    try model.convertToUTF8(asset: "a.csv")
    await model.waitUntilIdle()
    try self.edit(model, id, [TablePosition(row: 0, column: 0): "日本"])
    try model.saveTable(id)
    #expect(try model.assets.data(ofAsset: "a.csv") == Data("Name,Größe\n日本,Köln\n".utf8))
  }

  @Test func savesJSON() async throws {
    let json = "[{\"Ort\": \"Köln\", \"n\": 1}]"
    let model = try self.makeModel(["a.json": try TextEncodingTests.encode(json, .windows1252)])
    let sheet = try model.addSheet(named: "S")
    let id = try model.addTable(fromAsset: "a.json", toSheet: sheet)
    await model.waitUntilIdle()
    #expect(self.rows(model, id) == ["Köln 1"])
    try self.edit(model, id, [TablePosition(row: 0, column: 0): "Zürich"])
    try model.saveTable(id)
    #expect(try model.assets.data(ofAsset: "a.json") ==
              (try TextEncodingTests.encode("[{\"Ort\": \"Zürich\", \"n\": 1}]", .windows1252)))
  }

  /// The table of a file that was edited in the meantime is saved with the encoding of its version.
  @Test func keepsTheEncodingOfAnOlderVersion() async throws {
    let model = try self.makeModel([
      "a.csv": try TextEncodingTests.encode("Name\nM¸\n", .macRoman)
    ])
    try model.setEncoding(.macRoman, ofAsset: "a.csv")
    let sheet = try model.addSheet(named: "S")
    let id = try model.addTable(fromAsset: "a.csv", toSheet: sheet)
    try model.setSource("""
      (add-command! "Test" (lambda () (write-asset! "a.csv" "Name\\nß\\n")))
      """, syntax: .lispkit, of: .program(model.workbook.initializer.id))
    try await model.runPrograms()
    await model.waitUntilIdle()
    try self.edit(model, id, [TablePosition(row: 1, column: 0): "ä"])
    // The string of a program is written in UTF-8
    try await model.runCommand(try #require(model.commands.first), sheet: sheet)
    await model.waitUntilIdle()
    #expect(model.workbook.assets["a.csv"]?.encoding == nil)
    let opened = try self.reopen(model)
    await opened.waitUntilIdle()
    for model in [model, opened] {
      try model.saveTable(id, replacesNewer: true)
      #expect(try model.assets.data(ofAsset: "a.csv") ==
                (try TextEncodingTests.encode("Name\nM¸\nä\n", .macRoman)))
      #expect(model.workbook.assets["a.csv"]?.encoding == .macRoman)
    }
  }

  @Test func loadsPrograms() async throws {
    let source = "(define city \"Zürich\")"
    let model = try self.makeModel(["a.scm": try TextEncodingTests.encode(source, .windows1252)])
    model.trust()
    _ = try model.addSheet(named: "S")
    try model.setSource("(load \"a.scm\")", syntax: .lispkit,
                        of: .program(model.workbook.initializer.id))
    try await model.runPrograms()
    await model.waitUntilIdle()
    #expect(model.error(of: .program(model.workbook.initializer.id)) == nil)
    #expect(model.code.contains { $0.contains("Zürich") })
  }
}
