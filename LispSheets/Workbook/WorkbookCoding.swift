//
//  WorkbookCoding.swift
//  LispSheets
//

import CryptoKit
import Foundation
@preconcurrency import LispKitCS

//
// The JSON representation of the model. Every type is read with an initializer `init(json:)`,
// or a function if it needs more than one file, and written by its property `json`. Members
// are written in a fixed order, followed by the unknown ones.
//

// MARK: - Helpers

nonisolated extension JSONObject {

  /// Appends a member if there is a value.
  fileprivate mutating func add(_ key: String, _ value: JSONValue?) {
    if let value {
      self[key] = value
    }
  }

  fileprivate mutating func add(_ key: String, _ value: String?) {
    self.add(key, value.map { .string($0) })
  }

  fileprivate mutating func add(_ key: String, _ value: Bool?) {
    self.add(key, value.map { .bool($0) })
  }

  fileprivate mutating func add(_ key: String, _ value: Int?) {
    self.add(key, value.map { JSONValue($0) })
  }

  fileprivate mutating func add(_ key: String, _ value: Double?) {
    self.add(key, value.map { JSONValue($0) })
  }

  /// Appends an object unless it is empty.
  fileprivate mutating func add(_ key: String, unlessEmpty object: JSONObject) {
    if !object.isEmpty {
      self[key] = .object(object)
    }
  }
}

nonisolated extension JSONValue {

  /// The strings of an array that contains nothing else
  fileprivate var strings: [String]? {
    let strings = self.array?.compactMap { $0.string }
    return strings?.count == self.array?.count ? strings : nil
  }

  fileprivate var syntax: CSSyntax? {
    switch self.string {
      case "cs":
        return .cs
      case "lispkit":
        return .lispkit
      default:
        return nil
    }
  }

  fileprivate init(_ syntax: CSSyntax) {
    self = .string(syntax == .lispkit ? "lispkit" : "cs")
  }

  fileprivate func requireObject(_ name: String) throws -> JSONObject {
    guard let object = self.object else {
      throw JSONError("\(name) is not an object")
    }
    return object
  }
}

/// Reads a dictionary whose keys are the names of columns or rows. Returns nil if a key or a
/// value is not valid.
nonisolated private func indexed<T>(_ json: JSONValue,
                                    index: (String) -> Int?,
                                    value: (JSONValue) -> T?) -> [Int: T]? {
  guard let object = json.object else {
    return nil
  }
  var result: [Int: T] = [:]
  for member in object.members {
    guard let i = index(member.key), let value = value(member.value) else {
      return nil
    }
    result[i] = value
  }
  return result
}

nonisolated private func indexedJSON<T>(_ values: [Int: T],
                                        name: (Int) -> String,
                                        value: (T) -> JSONValue) -> JSONObject {
  return JSONObject(uniqueMembers: values.sorted { $0.key < $1.key }.map {
    JSONObject.Member(key: name($0.key), value: value($0.value))
  })
}

nonisolated private func columnIndex(_ name: String) -> Int? {
  return CellPosition.column(named: name)
}

nonisolated private func rowIndex(_ name: String) -> Int? {
  return CellPosition.row(named: name)
}

nonisolated private func rowName(_ row: Int) -> String {
  return String(row + 1)
}

nonisolated private func nonNegativeDouble(_ json: JSONValue) -> Double? {
  return json.double.flatMap { $0 >= 0 ? $0 : nil }
}

nonisolated private func nonNegativeInt(_ json: JSONValue) -> Int? {
  return json.int.flatMap { $0 >= 0 ? $0 : nil }
}

// MARK: - Styles

nonisolated extension StyleColor {

  init?(json: JSONValue) {
    guard let text = json.string else {
      return nil
    }
    self.init(text)
  }
}

nonisolated extension CellStyle {

  /// Returns nil if the value is not an object. Properties with values that this version of
  /// the app does not understand count as unknown.
  init?(json: JSONValue) {
    guard var object = json.object else {
      return nil
    }
    self.font = object.take("font") { $0.string }
    self.size = object.take("size", nonNegativeDouble)
    self.bold = object.take("bold") { $0.bool }
    self.italic = object.take("italic") { $0.bool }
    self.underline = object.take("underline") { $0.bool }
    self.strikethrough = object.take("strikethrough") { $0.bool }
    self.color = object.take("color") { StyleColor(json: $0) }
    self.background = object.take("background") { StyleColor(json: $0) }
    self.align = object.take("align") { $0.string.flatMap { Alignment(rawValue: $0) } }
    self.valign = object.take("valign") { $0.string.flatMap { VerticalAlignment(rawValue: $0) } }
    self.wrap = object.take("wrap") { $0.bool }
    self.format = object.take("format") { ValueFormat(json: $0) }
    self.borders = object.take("borders") { CellBorders(json: $0) }
    self.unknown = object
  }

  var json: JSONObject {
    var object = JSONObject()
    object.add("font", self.font)
    object.add("size", self.size)
    object.add("bold", self.bold)
    object.add("italic", self.italic)
    object.add("underline", self.underline)
    object.add("strikethrough", self.strikethrough)
    object.add("color", self.color?.description)
    object.add("background", self.background?.description)
    object.add("align", self.align?.rawValue)
    object.add("valign", self.valign?.rawValue)
    object.add("wrap", self.wrap)
    object.add("format", (self.format?.json).map { .object($0) })
    object.add("borders", (self.borders?.json).map { .object($0) })
    object.addUnknown(self.unknown)
    return object
  }
}

nonisolated extension ValueFormat {

  init?(json: JSONValue) {
    guard var object = json.object,
          let kind = object.take("kind", { $0.string.flatMap { Kind(rawValue: $0) } }) else {
      return nil
    }
    self.init(kind)
    self.decimals = object.take("decimals", nonNegativeInt)
    self.grouping = object.take("grouping") { $0.bool }
    self.currency = object.take("currency") { $0.string }
    self.pattern = object.take("pattern") { $0.string }
    self.unknown = object
  }

  var json: JSONObject {
    var object: JSONObject = ["kind": .string(self.kind.rawValue)]
    object.add("decimals", self.decimals)
    object.add("grouping", self.grouping)
    object.add("currency", self.currency)
    object.add("pattern", self.pattern)
    object.addUnknown(self.unknown)
    return object
  }
}

nonisolated extension CellBorders {

  init?(json: JSONValue) {
    guard var object = json.object else {
      return nil
    }
    self.top = object.take("top") { Edge(json: $0) }
    self.left = object.take("left") { Edge(json: $0) }
    self.bottom = object.take("bottom") { Edge(json: $0) }
    self.right = object.take("right") { Edge(json: $0) }
    self.unknown = object
  }

  var json: JSONObject {
    var object = JSONObject()
    object.add("top", (self.top?.json).map { .object($0) })
    object.add("left", (self.left?.json).map { .object($0) })
    object.add("bottom", (self.bottom?.json).map { .object($0) })
    object.add("right", (self.right?.json).map { .object($0) })
    object.addUnknown(self.unknown)
    return object
  }
}

nonisolated extension CellBorders.Edge {

  init?(json: JSONValue) {
    guard var object = json.object else {
      return nil
    }
    self.color = object.take("color") { StyleColor(json: $0) }
    self.width = object.take("width", nonNegativeDouble) ?? 1
    self.unknown = object
  }

  var json: JSONObject {
    var object = JSONObject()
    object.add("color", self.color?.description)
    object.add("width", self.width)
    object.addUnknown(self.unknown)
    return object
  }
}

// MARK: - Manifest

///
/// The content of `workbook.json`: what a workbook consists of
///
nonisolated struct WorkbookManifest: Hashable, Sendable {

  /// A program without its source, which is in a file of its own
  nonisolated struct Program: Hashable, Sendable {
    let id: ProgramID
    var name: String
    var syntax: CSSyntax
    var unknown = JSONObject()
  }

  /// The version of the file format that this version of the app writes and can read
  static let currentVersion = 1

  static var generatorName: String {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
    return "LispSheets \(version as? String ?? "")".trimmingCharacters(in: .whitespaces)
  }

  /// The version of the file format of the app that wrote the document
  var version = WorkbookManifest.currentVersion
  /// The oldest version that can read the document
  var minimumReader = 1
  /// The app that wrote the document
  var generator: String? = WorkbookManifest.generatorName
  var initializer: Program
  var programs: [Program]
  var libraries: [LibraryID]
  var sheets: [SheetID]
  var settings: WorkbookSettings
  var unknownFormat = JSONObject()
  var unknown = JSONObject()

  init(_ workbook: Workbook) {
    self.initializer = Program(workbook.initializer)
    self.programs = workbook.programs.map { Program($0) }
    self.libraries = workbook.libraries.map(\.id)
    self.sheets = workbook.sheets.map(\.id)
    self.settings = workbook.settings
    self.unknown = workbook.unknown
  }

  init(json: JSONValue) throws {
    var object = try json.requireObject("workbook.json")
    var format = try object.require("format") { $0.object }
    self.version = try format.require("version") { $0.int }
    self.minimumReader = try format.require("minimumReader") { $0.int }
    self.unknownFormat = format
    self.generator = object.take("generator") { $0.string }
    guard self.minimumReader <= WorkbookManifest.currentVersion else {
      throw WorkbookBundle.BundleError.newerFormat(version: self.minimumReader,
                                                   generator: self.generator)
    }
    self.initializer = try Program(json: try object.require("initializer") { $0 })
    self.programs = try object.require("programs") { $0.array }.map { try Program(json: $0) }
    self.libraries = try object.require("libraries") { $0.strings }.map { name in
      guard let id = LibraryID(name) else {
        throw JSONError("“\(name)” is not a valid identifier")
      }
      return id
    }
    self.sheets = try object.require("sheets") { $0.strings }.map { name in
      guard let id = SheetID(name) else {
        throw JSONError("“\(name)” is not a valid identifier")
      }
      return id
    }
    guard Set(self.programs.map(\.id) + [self.initializer.id]).count == self.programs.count + 1,
          Set(self.libraries).count == self.libraries.count,
          Set(self.sheets).count == self.sheets.count else {
      throw JSONError("an identifier is used twice")
    }
    self.settings = object.take("settings") { WorkbookSettings(json: $0) } ?? WorkbookSettings()
    self.unknown = object
  }

  var json: JSONObject {
    var format: JSONObject = ["version": JSONValue(self.version),
                              "minimumReader": JSONValue(self.minimumReader)]
    format.addUnknown(self.unknownFormat)
    var object: JSONObject = ["format": .object(format)]
    object.add("generator", self.generator)
    object.add("initializer", .object(self.initializer.json))
    object.add("programs", .array(self.programs.map { .object($0.json) }))
    object.add("libraries", .array(self.libraries.map { .string($0.name) }))
    object.add("sheets", .array(self.sheets.map { .string($0.name) }))
    object.add("settings", unlessEmpty: self.settings.json)
    object.addUnknown(self.unknown)
    return object
  }
}

nonisolated extension WorkbookManifest.Program {

  init(_ program: WorkbookProgram) {
    self.init(id: program.id, name: program.name, syntax: program.syntax, unknown: program.unknown)
  }

  init(json: JSONValue) throws {
    var object = try json.requireObject("a program")
    self.id = try object.require("id") { $0.string.flatMap { ProgramID($0) } }
    self.name = try object.require("name") { $0.string }
    self.syntax = try object.require("syntax") { $0.syntax }
    self.unknown = object
  }

  var json: JSONObject {
    var object: JSONObject = ["id": .string(self.id.name),
                              "name": .string(self.name),
                              "syntax": JSONValue(self.syntax)]
    object.addUnknown(self.unknown)
    return object
  }

  func program(source: String) -> WorkbookProgram {
    var program = WorkbookProgram(id: self.id, name: self.name, syntax: self.syntax,
                                  source: source)
    program.unknown = self.unknown
    return program
  }
}

nonisolated extension WorkbookSettings {

  init?(json: JSONValue) {
    guard var object = json.object else {
      return nil
    }
    self.locale = object.take("locale") { $0.string }
    self.style = object.take("style") { CellStyle(json: $0) } ?? CellStyle()
    self.tableRefresh = object.take("tableRefresh") {
      $0.string.flatMap { TableRefresh(rawValue: $0) }
    } ?? .automatic
    self.unknown = object
  }

  var json: JSONObject {
    var object = JSONObject()
    object.add("locale", self.locale)
    object.add("style", unlessEmpty: self.style.json)
    // An unknown value of a newer version stays unless the user chose another one
    if self.tableRefresh != .automatic {
      object.add("tableRefresh", self.tableRefresh.rawValue)
    }
    object.addUnknown(self.unknown)
    return object
  }
}

// MARK: - Sheets

nonisolated extension WorkbookSheet {

  /// Creates a sheet from the content of `sheet.json`. Its cells, tables and the source of its
  /// initializer are in files of their own.
  init(id: SheetID, json: JSONValue) throws {
    var object = try json.requireObject("sheet.json")
    self.init(id: id, name: try object.require("name") { $0.string })
    self.isPopulated = try object.require("isPopulated") { $0.bool }
    self.initializer = try WorkbookManifest.Program(json: try object.require("initializer") { $0 })
      .program(source: "")
    self.layout = object.take("layout") { SheetLayout(json: $0) } ?? SheetLayout()
    self.styles = object.take("styles") { SheetStyles(json: $0) } ?? SheetStyles()
    self.unknown = object
  }

  var json: JSONObject {
    var object: JSONObject = [
      "name": .string(self.name),
      "isPopulated": .bool(self.isPopulated),
      "initializer": .object(WorkbookManifest.Program(self.initializer).json)
    ]
    object.add("layout", unlessEmpty: self.layout.json)
    object.add("styles", unlessEmpty: self.styles.json)
    object.addUnknown(self.unknown)
    return object
  }
}

nonisolated extension SheetLayout {

  init?(json: JSONValue) {
    guard var object = json.object else {
      return nil
    }
    self.columnWidths = object.take("columnWidths") {
      indexed($0, index: columnIndex, value: nonNegativeDouble)
    } ?? [:]
    self.rowHeights = object.take("rowHeights") {
      indexed($0, index: rowIndex, value: nonNegativeDouble)
    } ?? [:]
    self.frozenColumns = object.take("frozenColumns", nonNegativeInt) ?? 0
    self.frozenRows = object.take("frozenRows", nonNegativeInt) ?? 0
    self.unknown = object
  }

  var json: JSONObject {
    var object = JSONObject()
    object.add("columnWidths",
               unlessEmpty: indexedJSON(self.columnWidths, name: CellPosition.columnName,
                                        value: { JSONValue($0) }))
    object.add("rowHeights",
               unlessEmpty: indexedJSON(self.rowHeights, name: rowName, value: { JSONValue($0) }))
    object.add("frozenColumns", self.frozenColumns == 0 ? nil : self.frozenColumns)
    object.add("frozenRows", self.frozenRows == 0 ? nil : self.frozenRows)
    object.addUnknown(self.unknown)
    return object
  }
}

nonisolated extension SheetStyles {

  init?(json: JSONValue) {
    guard var object = json.object else {
      return nil
    }
    self.sheet = object.take("sheet") { CellStyle(json: $0) } ?? CellStyle()
    self.columns = object.take("columns") {
      indexed($0, index: columnIndex, value: { CellStyle(json: $0) })
    } ?? [:]
    self.rows = object.take("rows") {
      indexed($0, index: rowIndex, value: { CellStyle(json: $0) })
    } ?? [:]
    self.unknown = object
  }

  var json: JSONObject {
    var object = JSONObject()
    object.add("sheet", unlessEmpty: self.sheet.json)
    object.add("columns",
               unlessEmpty: indexedJSON(self.columns, name: CellPosition.columnName,
                                        value: { .object($0.json) }))
    object.add("rows",
               unlessEmpty: indexedJSON(self.rows, name: rowName, value: { .object($0.json) }))
    object.addUnknown(self.unknown)
    return object
  }
}

// MARK: - Cells

nonisolated extension CellContent {

  /// Removes the content from the members of a cell. Returns nil if there is none.
  init?(from object: inout JSONObject) throws {
    let kinds = ["t", "x", "d", "b", "i", "f"].filter { object[$0] != nil }
    guard kinds.count <= 1 else {
      throw JSONError("a cell has more than one content")
    }
    guard let kind = kinds.first else {
      return nil
    }
    let text = try object.require(kind) { $0.string }
    switch kind {
      case "t":
        self = .text(text)
      case "x":
        self = .datum(text)
      case "d":
        guard let date = CellDate(text: text) else {
          throw JSONError("“\(text)” is not a date")
        }
        self = .date(date)
      case "b":
        guard let data = Data(base64Encoded: text) else {
          throw JSONError("a serialized value is not Base64 encoded")
        }
        self = .serialized(data)
      case "i":
        self = .image(asset: text)
      default:
        let syntax = object["l"] == nil ? .cs : try object.require("l") { $0.syntax }
        self = .formula(text, syntax: syntax)
    }
  }

  func add(to object: inout JSONObject) {
    switch self {
      case .text(let text):
        object.add("t", text)
      case .datum(let text):
        object.add("x", text)
      case .date(let date):
        object.add("d", date.text)
      case .serialized(let data):
        object.add("b", data.base64EncodedString())
      case .image(let asset):
        object.add("i", asset)
      case .formula(let text, let syntax):
        object.add("f", text)
        if syntax == .lispkit {
          object.add("l", JSONValue(syntax))
        }
    }
  }
}

///
/// Reads and writes `cells.jsonl` and `styles.json`. The cells refer to their styles by keys,
/// which are derived from the content of the style: a new style does not change other keys.
///
nonisolated enum CellCoding {

  /// The styles by their keys
  static func styles(json: JSONValue) throws -> [String: CellStyle] {
    var styles: [String: CellStyle] = [:]
    for member in try json.requireObject("styles.json").members {
      guard let style = CellStyle(json: member.value) else {
        throw JSONError("the style “\(member.key)” is not an object")
      }
      styles[member.key] = style
    }
    return styles
  }

  /// Reads the cells. A key without a style is kept as unknown content of the cell.
  static func cells(from data: Data, styles: [String: CellStyle]) throws -> [CellPosition: Cell] {
    var cells: [CellPosition: Cell] = [:]
    try self.forEachCell(in: data) { pos, object in
      var object = object
      var cell = Cell(try CellContent(from: &object))
      cell.style = object.take("s") { json in
        json.string.map { styles[$0] } ?? CellStyle(json: json)
      }
      cell.unknown = object
      cells[pos] = cell
    }
    return cells
  }

  /// Returns the content of `cells.jsonl` and the styles for `styles.json`. If the styles
  /// cannot be written since their file is damaged, `inlineStyles` puts them into the cells.
  static func encode(_ cells: [CellPosition: Cell],
                     inlineStyles: Bool = false) -> (cells: Data, styles: JSONObject) {
    // Keys which are in use, but whose style is missing, must not get a new meaning
    let missing = Set(cells.values.compactMap { $0.unknown["s"]?.string })
    var keys: [CellStyle: String] = [:]
    var styles: [String: CellStyle] = [:]
    let sorted = cells.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }
    let data = self.encodeRows(sorted) { cell in
      var object = JSONObject()
      cell.content?.add(to: &object)
      if let style = cell.style, !style.isEmpty {
        if inlineStyles {
          object.add("s", .object(style.json))
        } else if let key = keys[style] {
          object.add("s", key)
        } else {
          let digest = self.digest(of: style)
          var length = 6
          while length < digest.count, missing.contains(String(digest.prefix(length))) ||
                  styles[String(digest.prefix(length))] != nil {
            length += 1
          }
          let key = String(digest.prefix(length))
          keys[style] = key
          styles[key] = style
          object.add("s", key)
        }
      }
      object.addUnknown(cell.unknown)
      return object
    }
    let members = styles.sorted { $0.key < $1.key }.map {
      JSONObject.Member(key: $0.key, value: .object($0.value.json))
    }
    return (data, JSONObject(uniqueMembers: members))
  }

  private static func digest(of style: CellStyle) -> String {
    let text = JSONValue.object(style.json).compactText
    return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  static func results(from data: Data) throws -> SheetResults {
    var results = SheetResults()
    try self.forEachCell(in: data) { pos, object in
      if let text = object["v"]?.string {
        results.cells[pos] = .value(text)
      } else if let text = object["e"]?.string {
        results.cells[pos] = .error(text)
      }
    }
    return results
  }

  static func encode(_ results: SheetResults) -> Data {
    return self.encodeRows(results.cells.sorted { $0.key < $1.key }) { result in
      switch result {
        case .value(let text):
          return ["v": .string(text)]
        case .error(let text):
          return ["e": .string(text)]
      }
    }
  }

  /// Every line is one row: `{"r":1,"c":{"A":…,"B":…}}`.
  private static func encodeRows<T>(_ cells: [(key: CellPosition, value: T)],
                                    json: (T) -> JSONObject) -> Data {
    var text = ""
    var index = 0
    while index < cells.count {
      let row = cells[index].key.row
      var members: [JSONObject.Member] = []
      while index < cells.count, cells[index].key.row == row {
        members.append(JSONObject.Member(key: CellPosition.columnName(cells[index].key.column),
                                         value: .object(json(cells[index].value))))
        index += 1
      }
      let line: JSONObject = ["r": JSONValue(row + 1),
                              "c": .object(JSONObject(uniqueMembers: members))]
      text += JSONValue.object(line).compactText + "\n"
    }
    return Data(text.utf8)
  }

  private static func forEachCell(in data: Data,
                                  _ body: (CellPosition, JSONObject) throws -> Void) throws {
    var rows: Set<Int> = []
    for (i, line) in data.split(separator: UInt8(ascii: "\n")).enumerated() {
      do {
        var object = try JSONValue(parsing: line).requireObject("a row")
        let row = try object.require("r") { $0.int }
        guard row >= 1, rows.insert(row).inserted else {
          throw JSONError("the row \(row) is not valid or occurs twice")
        }
        for member in try object.require("c", { $0.object }).members {
          guard let column = CellPosition.column(named: member.key) else {
            throw JSONError("“\(member.key)” is not a column")
          }
          let pos = CellPosition(column: column, row: row - 1)
          try body(pos, try member.value.requireObject("the cell \(pos)"))
        }
        // Rows have no place for unknown content. It must not get lost silently.
        guard object.isEmpty else {
          throw JSONError("the row \(row) has unknown content")
        }
      } catch let error as JSONError {
        throw JSONError("row \(i + 1) of the file: \(error.message)")
      }
    }
  }
}

// MARK: - Tables

nonisolated extension TableDefinition {

  init(json: JSONValue) throws {
    var object = try json.requireObject("a table")
    self.id = try object.require("id") { $0.string.flatMap { TableID($0) } }
    self.name = try object.require("name") { $0.string }
    self.columns = try object.require("columns") { $0.array }.map { json in
      var object = try json.requireObject("a column")
      var column = TableColumn(try object.require("name") { $0.string },
                               ColumnType(name: try object.require("type") { $0.string }))
      column.unknown = object
      return column
    }
    self.invariant = nil
    if let json = object.take("invariant") {
      var object = try json.requireObject("an invariant")
      self.invariant = TableInvariant(columns: try object.require("columns") { $0.strings },
                                      predicate: try object.require("predicate") { $0.string },
                                      syntax: try object.require("syntax") { $0.syntax })
      self.invariant?.unknown = object
    }
    var source = try object.require("source") { $0.object }
    self.source = try TableSource(from: &source)
    self.unknownSource = source
    self.unknown = object
  }

  var json: JSONObject {
    var object: JSONObject = ["id": .string(self.id.name), "name": .string(self.name)]
    object.add("columns", .array(self.columns.map { column in
      var object: JSONObject = ["name": .string(column.name), "type": .string(column.type.name)]
      object.addUnknown(column.unknown)
      return .object(object)
    }))
    if let invariant = self.invariant {
      var json: JSONObject = ["columns": .array(invariant.columns.map { .string($0) }),
                              "syntax": JSONValue(invariant.syntax),
                              "predicate": .string(invariant.predicate)]
      json.addUnknown(invariant.unknown)
      object.add("invariant", .object(json))
    }
    var source = self.source.json
    source.addUnknown(self.unknownSource)
    object.add("source", .object(source))
    object.addUnknown(self.unknown)
    return object
  }
}

nonisolated extension TableSource {

  /// Removes the known members from `object`. A source of an unknown kind leaves all of them.
  init(from object: inout JSONObject) throws {
    var rest = object
    switch try rest.require("kind", { $0.string }) {
      case "csv":
        self = .csv(asset: try rest.require("asset") { $0.string },
                    delimiter: rest.take("delimiter") { $0.string } ?? ",",
                    hasHeader: rest.take("header") { $0.bool } ?? true)
      case "json":
        self = .json(asset: try rest.require("asset") { $0.string })
      case "yaml":
        self = .yaml(asset: try rest.require("asset") { $0.string })
      case "sqlite":
        let asset = try rest.require("asset") { $0.string }
        if let table = rest.take("table", { $0.string }) {
          self = .sqliteTable(asset: asset, table: table)
        } else {
          self = .sqliteQuery(asset: asset,
                              query: try rest.require("query") { $0.string },
                              parameters: rest.take("parameters") { $0.strings } ?? [])
        }
      case "region":
        self = .region(try rest.require("area") { $0.string.flatMap { CellArea($0) } })
      case "program":
        self = .program(try rest.require("code") { $0.string },
                        syntax: try rest.require("syntax") { $0.syntax })
      default:
        self = .other
        return
    }
    object = rest
  }

  var json: JSONObject {
    switch self {
      case .csv(let asset, let delimiter, let hasHeader):
        var object: JSONObject = ["kind": .string("csv"), "asset": .string(asset),
                                  "delimiter": .string(delimiter)]
        object.add("header", hasHeader ? nil : false)
        return object
      case .json(let asset):
        return ["kind": .string("json"), "asset": .string(asset)]
      case .yaml(let asset):
        return ["kind": .string("yaml"), "asset": .string(asset)]
      case .sqliteTable(let asset, let table):
        return ["kind": .string("sqlite"), "asset": .string(asset), "table": .string(table)]
      case .sqliteQuery(let asset, let query, let parameters):
        var object: JSONObject = ["kind": .string("sqlite"), "asset": .string(asset),
                                  "query": .string(query)]
        if !parameters.isEmpty {
          object.add("parameters", .array(parameters.map { .string($0) }))
        }
        return object
      case .region(let area):
        return ["kind": .string("region"), "area": .string(area.description)]
      case .program(let code, let syntax):
        return ["kind": .string("program"), "syntax": JSONValue(syntax), "code": .string(code)]
      case .other:
        return JSONObject()
    }
  }
}
