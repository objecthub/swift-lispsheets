//
//  WorkbookCoding.swift
//  LispSheets
//

import Foundation
@preconcurrency import LispKitCS
import SwiftProtobuf

//
// Converts between the model and the messages of the file format, whose types are generated
// from Format/WorkbookFormat.proto. Every type is created with an initializer `init(message)`
// and written by its property `message`.
//

// MARK: - Helpers

nonisolated extension CSSyntax {

  fileprivate init(_ message: ProtoSyntax) throws {
    switch message {
      case .cs:
        self = .cs
      case .lispkit:
        self = .lispkit
      case .UNRECOGNIZED:
        throw FormatError("the code has an unknown syntax")
    }
  }

  fileprivate var message: ProtoSyntax {
    return self == .lispkit ? .lispkit : .cs
  }
}

nonisolated extension ProtoCode {

  fileprivate init(_ source: String, _ syntax: CSSyntax) {
    self.init()
    self.source = source
    self.syntax = syntax.message
  }
}

nonisolated extension WorkbookIdentifier {

  fileprivate init(checking name: String) throws {
    guard let id = Self(name) else {
      throw FormatError("“\(name)” is not a valid identifier")
    }
    self = id
  }
}

/// Lengths that make no sense are ignored.
nonisolated private func length(_ value: Double) -> Double? {
  return value.isFinite && value >= 0 ? value : nil
}

// MARK: - Styles

nonisolated extension CellStyle {

  /// Values of enumerations that this version of the app does not know are kept as unknown.
  init(_ message: ProtoStyle) {
    var rest = message.withUnknownFields
    self.font = message.hasFont ? message.font : nil
    self.size = message.hasSize ? length(message.size) : nil
    self.bold = message.hasBold ? message.bold : nil
    self.italic = message.hasItalic ? message.italic : nil
    self.underline = message.hasUnderline ? message.underline : nil
    self.strikethrough = message.hasStrikethrough ? message.strikethrough : nil
    self.color = message.hasColor ? StyleColor(rgba: message.color) : nil
    self.background = message.hasBackground ? StyleColor(rgba: message.background) : nil
    if message.hasAlign {
      self.align = Alignment(message.align)
      if self.align == nil {
        rest.align = message.align
      }
    }
    if message.hasValign {
      self.valign = VerticalAlignment(message.valign)
      if self.valign == nil {
        rest.valign = message.valign
      }
    }
    self.wrap = message.hasWrap ? message.wrap : nil
    if message.hasFormat {
      self.format = ValueFormat(message.format)
      if self.format == nil {
        rest.format = message.format
      }
    }
    self.borders = message.hasBorders ? CellBorders(message.borders) : nil
    for property in message.automatic {
      if let property = StyleProperties(property) {
        self.automatic.insert(property)
      } else {
        rest.automatic.append(property)
      }
    }
    self.unknown = UnknownFields(rest)
    self.automatic.subtract(self.properties)
  }

  var message: ProtoStyle {
    var message = self.unknown.message(ProtoStyle.self)
    if let font = self.font {
      message.font = font
    }
    if let size = self.size {
      message.size = size
    }
    if let bold = self.bold {
      message.bold = bold
    }
    if let italic = self.italic {
      message.italic = italic
    }
    if let underline = self.underline {
      message.underline = underline
    }
    if let strikethrough = self.strikethrough {
      message.strikethrough = strikethrough
    }
    if let color = self.color {
      message.color = color.rgba
    }
    if let background = self.background {
      message.background = background.rgba
    }
    if let align = self.align {
      message.align = align.message
    }
    if let valign = self.valign {
      message.valign = valign.message
    }
    if let wrap = self.wrap {
      message.wrap = wrap
    }
    if let format = self.format {
      message.format = format.message
    }
    if let borders = self.borders {
      message.borders = borders.message
    }
    message.automatic = StyleProperties.messages.filter {
      self.automatic.contains($0.property)
    }.map(\.message) + message.automatic
    return message
  }

  /// The message, or nil if there is nothing to write
  fileprivate var messageUnlessEmpty: ProtoStyle? {
    return self.isEmpty ? nil : self.message
  }
}

nonisolated extension StyleProperties {

  fileprivate static let messages: [(property: StyleProperties, message: ProtoStyle.Property)] = [
    (.font, .font), (.size, .size), (.color, .color), (.background, .background),
    (.align, .align), (.format, .format)
  ]

  fileprivate init?(_ message: ProtoStyle.Property) {
    guard let entry = StyleProperties.messages.first(where: { $0.message == message }) else {
      return nil
    }
    self = entry.property
  }
}

nonisolated extension CellStyle.Alignment {

  fileprivate init?(_ message: ProtoStyle.Alignment) {
    switch message {
      case .left:
        self = .left
      case .center:
        self = .center
      case .right:
        self = .right
      case .UNRECOGNIZED:
        return nil
    }
  }

  fileprivate var message: ProtoStyle.Alignment {
    switch self {
      case .left:
        return .left
      case .center:
        return .center
      case .right:
        return .right
    }
  }
}

nonisolated extension CellStyle.VerticalAlignment {

  fileprivate init?(_ message: ProtoStyle.VerticalAlignment) {
    switch message {
      case .top:
        self = .top
      case .middle:
        self = .middle
      case .bottom:
        self = .bottom
      case .UNRECOGNIZED:
        return nil
    }
  }

  fileprivate var message: ProtoStyle.VerticalAlignment {
    switch self {
      case .top:
        return .top
      case .middle:
        return .middle
      case .bottom:
        return .bottom
    }
  }
}

nonisolated extension ValueFormat {

  /// Returns nil for a kind that this version of the app does not know.
  fileprivate init?(_ message: ProtoValueFormat) {
    switch message.kind {
      case .number:
        self.init(.number)
      case .percent:
        self.init(.percent)
      case .scientific:
        self.init(.scientific)
      case .currency:
        self.init(.currency)
      case .date:
        self.init(.date)
      case .checkbox:
        self.init(.checkbox)
      case .UNRECOGNIZED:
        return nil
    }
    self.decimals = message.hasDecimals ? Int(message.decimals) : nil
    self.grouping = message.hasGrouping ? message.grouping : nil
    self.currency = message.hasCurrency ? message.currency : nil
    self.pattern = message.hasPattern ? message.pattern : nil
    self.unknown = UnknownFields(message.withUnknownFields)
  }

  fileprivate var message: ProtoValueFormat {
    var message = self.unknown.message(ProtoValueFormat.self)
    switch self.kind {
      case .number:
        message.kind = .number
      case .percent:
        message.kind = .percent
      case .scientific:
        message.kind = .scientific
      case .currency:
        message.kind = .currency
      case .date:
        message.kind = .date
      case .checkbox:
        message.kind = .checkbox
    }
    if let decimals = self.decimals {
      message.decimals = UInt32(clamping: decimals)
    }
    if let grouping = self.grouping {
      message.grouping = grouping
    }
    if let currency = self.currency {
      message.currency = currency
    }
    if let pattern = self.pattern {
      message.pattern = pattern
    }
    return message
  }
}

nonisolated extension CellBorders {

  fileprivate init(_ message: ProtoBorders) {
    self.top = message.hasTop ? Edge(message.top) : nil
    self.left = message.hasLeft ? Edge(message.left) : nil
    self.bottom = message.hasBottom ? Edge(message.bottom) : nil
    self.right = message.hasRight ? Edge(message.right) : nil
    self.unknown = UnknownFields(message.withUnknownFields)
  }

  fileprivate var message: ProtoBorders {
    var message = self.unknown.message(ProtoBorders.self)
    if let top = self.top {
      message.top = top.message
    }
    if let left = self.left {
      message.left = left.message
    }
    if let bottom = self.bottom {
      message.bottom = bottom.message
    }
    if let right = self.right {
      message.right = right.message
    }
    return message
  }
}

nonisolated extension CellBorders.Edge {

  fileprivate init(_ message: ProtoBorders.Edge) {
    self.color = message.hasColor ? StyleColor(rgba: message.color) : nil
    self.width = length(message.width) ?? 1
    self.unknown = UnknownFields(message.withUnknownFields)
  }

  fileprivate var message: ProtoBorders.Edge {
    var message = self.unknown.message(ProtoBorders.Edge.self)
    if let color = self.color {
      message.color = color.rgba
    }
    message.width = self.width
    return message
  }
}

// MARK: - Manifest

///
/// The content of `workbook.pb`: what a workbook consists of
///
nonisolated struct WorkbookManifest: Hashable, Sendable {

  /// A program without its source, which is in a file of its own
  nonisolated struct Program: Hashable, Sendable {
    let id: ProgramID
    var name: String
    var syntax: CSSyntax
    var unknown = UnknownFields()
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
  var generator = WorkbookManifest.generatorName
  var initializer: Program
  var programs: [Program]
  var libraries: [LibraryID]
  var sheets: [SheetID]
  var settings: WorkbookSettings
  /// The paths of the folders of the assets that contain nothing
  var emptyAssetFolders: [String]
  /// The names of the assets that programs cannot change
  var lockedAssets: [String]
  /// How assets are read as text, by their names
  var assetEncodings: [String: String]
  var unknown = UnknownFields()

  init(_ workbook: Workbook) {
    self.initializer = Program(workbook.initializer)
    self.programs = workbook.programs.map { Program($0) }
    self.libraries = workbook.libraries.map(\.id)
    self.sheets = workbook.sheets.map(\.id)
    self.settings = workbook.settings
    self.emptyAssetFolders = workbook.assets.emptyFolders
    self.lockedAssets = workbook.assets.entries.filter(\.isLocked).map(\.name)
    self.assetEncodings = Dictionary(uniqueKeysWithValues: workbook.assets.entries.compactMap {
      entry in entry.encoding.map { (entry.name, $0.rawValue) }
    })
    self.unknown = workbook.unknown
  }

  init(_ message: ProtoWorkbook) throws {
    self.version = Int(message.version)
    self.minimumReader = Int(message.minimumReader)
    self.generator = message.generator
    // The version also shows whether this is a workbook at all
    guard self.version >= 1, self.minimumReader >= 1 else {
      throw FormatError("the version of the format is missing")
    }
    guard self.minimumReader <= WorkbookManifest.currentVersion else {
      throw WorkbookBundle.BundleError.newerFormat(
        version: self.minimumReader,
        generator: self.generator.isEmpty ? nil : self.generator)
    }
    self.initializer = try Program(message.initializer)
    self.programs = try message.programs.map { try Program($0) }
    self.libraries = try message.libraries.map { try LibraryID(checking: $0) }
    self.sheets = try message.sheets.map { try SheetID(checking: $0) }
    guard Set(self.programs.map(\.id) + [self.initializer.id]).count == self.programs.count + 1,
          Set(self.libraries).count == self.libraries.count,
          Set(self.sheets).count == self.sheets.count else {
      throw FormatError("an identifier is used twice")
    }
    self.settings = WorkbookSettings(message.settings)
    self.emptyAssetFolders = message.emptyAssetFolders
    self.lockedAssets = message.lockedAssets
    self.assetEncodings = message.assetEncodings
    self.unknown = UnknownFields(message.withUnknownFields)
  }

  var message: ProtoWorkbook {
    var message = self.unknown.message(ProtoWorkbook.self)
    message.version = UInt32(self.version)
    message.minimumReader = UInt32(self.minimumReader)
    message.generator = self.generator
    message.initializer = self.initializer.message
    message.programs = self.programs.map(\.message)
    message.libraries = self.libraries.map(\.name)
    message.sheets = self.sheets.map(\.name)
    message.settings = self.settings.message
    message.emptyAssetFolders = self.emptyAssetFolders
    message.lockedAssets = self.lockedAssets
    message.assetEncodings = self.assetEncodings
    return message
  }
}

nonisolated extension WorkbookManifest.Program {

  init(_ program: WorkbookProgram) {
    self.init(id: program.id, name: program.name, syntax: program.syntax, unknown: program.unknown)
  }

  init(_ message: ProtoProgram) throws {
    self.init(id: try ProgramID(checking: message.id), name: message.name,
              syntax: try CSSyntax(message.syntax),
              unknown: UnknownFields(message.withUnknownFields))
  }

  var message: ProtoProgram {
    var message = self.unknown.message(ProtoProgram.self)
    message.id = self.id.name
    message.name = self.name
    message.syntax = self.syntax.message
    return message
  }

  func program(source: String) -> WorkbookProgram {
    var program = WorkbookProgram(id: self.id, name: self.name, syntax: self.syntax,
                                  source: source)
    program.unknown = self.unknown
    return program
  }
}

nonisolated extension WorkbookSettings {

  init(_ message: ProtoSettings) {
    var rest = message.withUnknownFields
    self.locale = message.hasLocale ? message.locale : nil
    self.style = CellStyle(message.style)
    switch message.tableRefresh {
      case .automatic:
        self.tableRefresh = .automatic
      case .manual:
        self.tableRefresh = .manual
      case .UNRECOGNIZED:
        // The value stays unless the user chooses another one
        self.tableRefresh = .automatic
        rest.tableRefresh = message.tableRefresh
    }
    self.unknown = UnknownFields(rest)
  }

  var message: ProtoSettings {
    var message = self.unknown.message(ProtoSettings.self)
    if let locale = self.locale {
      message.locale = locale
    }
    if let style = self.style.messageUnlessEmpty {
      message.style = style
    }
    if self.tableRefresh == .manual {
      message.tableRefresh = .manual
    }
    return message
  }
}

// MARK: - Sheets

nonisolated extension WorkbookSheet {

  /// Creates a sheet from the content of `sheet.pb`. The source of its initializer is in a file
  /// of its own.
  init(id: SheetID, _ message: ProtoSheet) throws {
    guard !message.name.isEmpty else {
      throw FormatError("the name of the sheet is missing")
    }
    self.init(id: id, name: message.name)
    self.isPopulated = message.isPopulated
    self.initializer = try WorkbookManifest.Program(message.initializer).program(source: "")
    for column in message.columnWidths {
      self.layout.columnWidths[Int(column.column)] = length(column.width)
    }
    for row in message.rowHeights {
      self.layout.rowHeights[Int(row.row)] = length(row.height)
    }
    if message.columnCount > 0 {
      self.layout.columnCount = min(Int(message.columnCount), SheetLayout.maxColumnCount)
    }
    if message.rowCount > 0 {
      self.layout.rowCount = min(Int(message.rowCount), SheetLayout.maxRowCount)
    }
    self.layout.frozenColumns = Int(message.frozenColumns)
    self.layout.frozenRows = Int(message.frozenRows)
    self.layout.mergedAreas = MergedAreas(message.mergedAreas.compactMap { CellArea($0) })
    self.styles.sheet = CellStyle(message.style)
    for column in message.columnStyles {
      self.styles.columns[Int(column.column)] = CellStyle(column.style)
    }
    for row in message.rowStyles {
      self.styles.rows[Int(row.row)] = CellStyle(row.style)
    }
    let cellStyles = message.cellStyles.map { CellStyle($0) }
    for row in message.rows {
      guard row.row <= CellPosition.maxRow else {
        throw FormatError("a cell has an invalid row")
      }
      for cell in row.cells {
        guard cell.column <= CellPosition.maxColumn else {
          throw FormatError("a cell has an invalid column")
        }
        let pos = CellPosition(column: Int(cell.column), row: Int(row.row))
        self.cells[pos] = try Cell(cell, styles: cellStyles)
      }
    }
    // All contents have to be visible, even if another program has written the file
    self.growToContent()
    self.layout.hiddenColumns = IndexRanges(message.hiddenColumns, count: self.layout.columnCount)
    self.layout.hiddenRows = IndexRanges(message.hiddenRows, count: self.layout.rowCount)
    self.layout.showSomething()
    self.tables = try message.tables.map { try TableDefinition($0) }
    self.views = try message.views.map { try SheetView($0, layout: self.layout) }
    self.unknown = UnknownFields(message.withUnknownFields)
  }

  var message: ProtoSheet {
    var message = self.unknown.message(ProtoSheet.self)
    message.name = self.name
    message.isPopulated = self.isPopulated
    message.initializer = WorkbookManifest.Program(self.initializer).message
    message.columnWidths = self.layout.columnWidths.sorted { $0.key < $1.key }.map { entry in
      .with {
        $0.column = UInt32(entry.key)
        $0.width = entry.value
      }
    }
    message.rowHeights = self.layout.rowHeights.sorted { $0.key < $1.key }.map { entry in
      .with {
        $0.row = UInt32(entry.key)
        $0.height = entry.value
      }
    }
    message.frozenColumns = UInt32(self.layout.frozenColumns)
    message.frozenRows = UInt32(self.layout.frozenRows)
    message.columnCount = UInt32(self.layout.columnCount)
    message.rowCount = UInt32(self.layout.rowCount)
    message.hiddenColumns = self.layout.hiddenColumns.message
    message.hiddenRows = self.layout.hiddenRows.message
    message.mergedAreas = self.layout.mergedAreas.areas.map(\.description)
    if let style = self.styles.sheet.messageUnlessEmpty {
      message.style = style
    }
    message.columnStyles = self.styles.columns.sorted { $0.key < $1.key }.map { entry in
      .with {
        $0.column = UInt32(entry.key)
        $0.style = entry.value.message
      }
    }
    message.rowStyles = self.styles.rows.sorted { $0.key < $1.key }.map { entry in
      .with {
        $0.row = UInt32(entry.key)
        $0.style = entry.value.message
      }
    }
    self.addCells(to: &message)
    message.tables = self.tables.map(\.message)
    message.views = self.views.map(\.message)
    return message
  }

  /// Adds the cells row by row, and each of their styles once. Changing a list in `message`
  /// copies it, so both lists are complete before they are set.
  private func addCells(to message: inout ProtoSheet) {
    var styles: [CellStyle: UInt32] = [:]
    var styleMessages: [ProtoStyle] = []
    var rows: [ProtoRow] = []
    var row = ProtoRow()
    for (pos, cell) in self.cells.sorted(by: { $0.key < $1.key }) where !cell.isEmpty {
      if pos.row != Int(row.row) {
        if !row.cells.isEmpty {
          rows.append(row)
        }
        row = ProtoRow()
        row.row = UInt32(pos.row)
      }
      var cellMessage = cell.message
      cellMessage.column = UInt32(pos.column)
      if let style = cell.style, !style.isEmpty {
        if let index = styles[style] {
          cellMessage.style = index
        } else {
          let index = UInt32(styles.count)
          styles[style] = index
          styleMessages.append(style.message)
          cellMessage.style = index
        }
      }
      row.cells.append(cellMessage)
    }
    if !row.cells.isEmpty {
      rows.append(row)
    }
    message.cellStyles = styleMessages
    message.rows = rows
  }
}

nonisolated extension Cell {

  fileprivate init(_ message: ProtoCell, styles: [CellStyle]) throws {
    self.init()
    let rest = message.withUnknownFields
    if message.hasStyle {
      guard message.style < styles.count else {
        throw FormatError("the style of a cell is missing")
      }
      self.style = styles[Int(message.style)]
    }
    switch message.content {
      case .value(let value):
        if let value = try? CellValue(value, objects: message.objects) {
          self.content = .value(value, input: message.hasInput ? message.input : nil)
          self.unknown = UnknownFields(rest)
        } else {
          var rest = rest
          rest.value = value
          rest.objects = message.objects
          if message.hasInput {
            rest.input = message.input
          }
          self.content = .unavailable(UnknownFields(rest))
        }
      case .formula(let code):
        self.content = .formula(code.source, syntax: try CSSyntax(code.syntax))
        self.unknown = UnknownFields(rest)
      case nil:
        // A newer version of the app may have another kind of content
        let unknown = UnknownFields(rest)
        self.content = unknown.isEmpty ? nil : .unavailable(unknown)
    }
  }

  /// The message without the position and the style
  fileprivate var message: ProtoCell {
    var message = self.unknown.message(ProtoCell.self)
    switch self.content {
      case .value(let value, let input):
        let literal = value.message
        message.value = literal.value
        message.objects = literal.objects
        if let input {
          message.input = input
        }
      case .formula(let source, let syntax):
        message.formula = ProtoCode(source, syntax)
      case .unavailable(let content):
        message = content.message(ProtoCell.self)
      case nil:
        break
    }
    return message
  }
}

// MARK: - Tables

nonisolated extension TableDefinition {

  init(_ message: ProtoTable) throws {
    self.id = try TableID(checking: message.id)
    self.name = message.name
    self.columns = message.columns.map { message in
      var column = TableColumn(message.name, ColumnType(message.type),
                               sourceName: message.sourceName.isEmpty ? nil : message.sourceName)
      column.unknown = UnknownFields(message.withUnknownFields)
      return column
    }
    self.columnWidths = Dictionary(message.columnWidths.map { ($0.column, $0.width) }) {
      first, _ in first
    }
    if message.hasInvariant {
      let code = message.invariant.predicate
      self.invariant = TableInvariant(columns: message.invariant.columns, predicate: code.source,
                                      syntax: try CSSyntax(code.syntax))
      self.invariant?.isOn = !message.invariant.off
      self.invariant?.unknown = UnknownFields(message.invariant.withUnknownFields)
    } else {
      self.invariant = nil
    }
    if message.hasTableInvariant {
      let code = message.tableInvariant.predicate
      self.tableInvariant = WholeTableInvariant(predicate: code.source,
                                                syntax: try CSSyntax(code.syntax))
      self.tableInvariant?.isOn = !message.tableInvariant.off
      self.tableInvariant?.isOnRequest = message.tableInvariant.onRequest
      self.tableInvariant?.unknown = UnknownFields(message.tableInvariant.withUnknownFields)
    } else {
      self.tableInvariant = nil
    }
    self.source = try TableSource(message.source)
    self.unknownSource = UnknownFields(message.source.withUnknownFields)
    self.unknown = UnknownFields(message.withUnknownFields)
  }

  var message: ProtoTable {
    var message = self.unknown.message(ProtoTable.self)
    message.id = self.id.name
    message.name = self.name
    message.columns = self.columns.map { column in
      var message = column.unknown.message(ProtoTable.Column.self)
      message.name = column.name
      message.type = column.type.message
      message.sourceName = column.sourceName ?? ""
      return message
    }
    message.columnWidths = self.columnWidths.sorted { $0.key < $1.key }.map { entry in
      .with {
        $0.column = entry.key
        $0.width = entry.value
      }
    }
    if let invariant = self.invariant {
      var invariantMessage = invariant.unknown.message(ProtoTable.Invariant.self)
      invariantMessage.columns = invariant.columns
      invariantMessage.predicate = ProtoCode(invariant.predicate, invariant.syntax)
      invariantMessage.off = !invariant.isOn
      message.invariant = invariantMessage
    }
    if let invariant = self.tableInvariant {
      var invariantMessage = invariant.unknown.message(ProtoTable.TableInvariant.self)
      invariantMessage.predicate = ProtoCode(invariant.predicate, invariant.syntax)
      invariantMessage.off = !invariant.isOn
      invariantMessage.onRequest = invariant.isOnRequest
      message.tableInvariant = invariantMessage
    }
    var source = self.unknownSource.message(ProtoTableSource.self)
    if let kind = self.source.message {
      source.kind = kind
    }
    source.regionWithoutNames = self.source.isRegion && self.source.nameRow == nil
    message.source = source
    return message
  }
}

nonisolated extension ColumnType {

  private static let messages: [(ColumnType, ProtoTable.ColumnType)] = [
    (.automatic, .unspecified), (.integer, .integer), (.double, .double),
    (.boolean, .boolean), (.string, .string),
    (.date, .date), (.data, .data), (.array, .array), (.object, .object)
  ]

  fileprivate init(_ message: ProtoTable.ColumnType) {
    self = ColumnType.messages.first { $0.1 == message }?.0 ?? .other(message.rawValue)
  }

  fileprivate var message: ProtoTable.ColumnType {
    if case .other(let number) = self {
      return ProtoTable.ColumnType(rawValue: number) ?? .unspecified
    }
    return ColumnType.messages.first { $0.0 == self }?.1 ?? .unspecified
  }
}

nonisolated extension TableSource {

  fileprivate init(_ message: ProtoTableSource) throws {
    switch message.kind {
      case .csv(let file):
        self = .csv(asset: file.asset, delimiter: file.delimiter, hasHeader: file.header)
      case .jsonAsset(let asset):
        self = .json(asset: asset)
      case .yamlAsset(let asset):
        self = .yaml(asset: asset)
      case .sqliteTable(let table):
        self = .sqliteTable(asset: table.asset, table: table.table)
      case .sqliteQuery(let query):
        self = .sqliteQuery(asset: query.asset, query: query.query,
                            parameters: try query.parameters.map { try CellValue($0) })
      case .region(let name):
        guard let area = CellArea(name) else {
          throw FormatError("“\(name)” is not an area")
        }
        self = .region(area, hasNames: !message.regionWithoutNames)
      case .program(let code):
        self = .program(code.source, syntax: try CSSyntax(code.syntax))
      case nil:
        self = .other
    }
  }

  /// Nil for a source that this version of the app does not know
  fileprivate var message: ProtoTableSource.OneOf_Kind? {
    switch self {
      case .csv(let asset, let delimiter, let hasHeader):
        return .csv(.with {
          $0.asset = asset
          $0.delimiter = delimiter
          $0.header = hasHeader
        })
      case .json(let asset):
        return .jsonAsset(asset)
      case .yaml(let asset):
        return .yamlAsset(asset)
      case .sqliteTable(let asset, let table):
        return .sqliteTable(.with {
          $0.asset = asset
          $0.table = table
        })
      case .sqliteQuery(let asset, let query, let parameters):
        return .sqliteQuery(.with {
          $0.asset = asset
          $0.query = query
          $0.parameters = parameters.map(\.message)
        })
      case .region(let area, _):
        return .region(area.description)
      case .program(let source, let syntax):
        return .program(ProtoCode(source, syntax))
      case .other:
        return nil
    }
  }
}

// MARK: - Views

nonisolated extension IndexRanges {

  /// Leaves out what is not in a sheet with `count` columns or rows.
  fileprivate init(_ message: [ProtoIndexRange], count: Int) {
    self.init(message.compactMap { range in
      range.first <= range.last && range.first < count ?
        Int(range.first)...min(Int(range.last), count - 1) : nil
    })
  }

  fileprivate var message: [ProtoIndexRange] {
    return self.ranges.map { range in
      .with {
        $0.first = UInt32(range.lowerBound)
        $0.last = UInt32(range.upperBound)
      }
    }
  }
}

nonisolated extension SheetView {

  /// `layout` is the one of the sheet.
  init(_ message: ProtoView, layout: SheetLayout) throws {
    self.init(id: try ViewID(checking: message.id), name: message.name)
    if message.hasRows, message.rows.first <= message.rows.last {
      self.rows = Int(message.rows.first)...Int(message.rows.last)
    }
    self.rowInvariant = message.hasRowInvariant ? try RowInvariant(message.rowInvariant) : nil
    for filter in message.filters {
      guard filter.column <= CellPosition.maxColumn else {
        throw FormatError("a filter has an invalid column")
      }
      self.filters[Int(filter.column)] = ColumnFilter(filter)
    }
    self.hiddenColumns = IndexRanges(message.hiddenColumns, count: layout.columnCount)
    self.hiddenRows = IndexRanges(message.hiddenRows, count: layout.rowCount)
    self.unknown = UnknownFields(message.withUnknownFields)
  }

  var message: ProtoView {
    var message = self.unknown.message(ProtoView.self)
    message.id = self.id.name
    message.name = self.name
    if let rows = self.rows {
      message.rows = .with {
        $0.first = UInt32(rows.lowerBound)
        $0.last = UInt32(rows.upperBound)
      }
    }
    if let invariant = self.rowInvariant {
      message.rowInvariant = invariant.message
    }
    message.filters = self.filters.sorted { $0.key < $1.key }.map { column, filter in
      var message = filter.message
      message.column = UInt32(column)
      return message
    }
    message.hiddenColumns = self.hiddenColumns.message
    message.hiddenRows = self.hiddenRows.message
    return message
  }
}

nonisolated extension RowInvariant {

  fileprivate init(_ message: ProtoView.RowInvariant) throws {
    self.isOn = message.on
    self.columns = message.columns.map { argument in
      if case .column(let column) = argument.kind, column <= CellPosition.maxColumn {
        return .column(Int(column))
      }
      return .deleted(argument.deleted)
    }
    self.predicate = message.predicate.source
    self.syntax = try CSSyntax(message.predicate.syntax)
    self.unknown = UnknownFields(message.withUnknownFields)
  }

  fileprivate var message: ProtoView.RowInvariant {
    var message = self.unknown.message(ProtoView.RowInvariant.self)
    message.on = self.isOn
    message.columns = self.columns.map { argument in
      .with {
        switch argument {
          case .column(let column):
            $0.column = UInt32(column)
          case .deleted(let name):
            $0.deleted = name
        }
      }
    }
    message.predicate = ProtoCode(self.predicate, self.syntax)
    return message
  }
}

nonisolated extension ColumnFilter {

  /// A filter that this version of the app does not understand is kept as a whole.
  fileprivate init(_ message: ProtoView.Filter) {
    let hasValues = message.hasOnly || message.hasExcept
    self.init()
    if message.hasOnly {
      self.values = .only(Set(message.only.values.compactMap { FilterValue($0) }))
    } else {
      self.values = .except(Set(message.except.values.compactMap { FilterValue($0) }))
    }
    if message.hasCondition {
      self.condition = FilterCondition(message.condition)
    }
    // Before both were kept, there was only one of them
    self.usesCondition = message.usesCondition || !hasValues
    if message.hasCondition ? self.condition == nil : !hasValues {
      var rest = message
      rest.column = 0
      self = ColumnFilter(unavailable: UnknownFields(rest))
    }
  }

  /// The message without the column
  fileprivate var message: ProtoView.Filter {
    if let content = self.unavailable {
      return content.message(ProtoView.Filter.self)
    }
    // Equal filters give the same bytes
    func message(_ values: Set<FilterValue>) -> ProtoView.Values {
      return .with {
        $0.values = values.map(\.message).sorted { $0.data.lexicographicallyPrecedes($1.data) }
      }
    }
    return .with {
      switch self.values {
        case .only(let values):
          $0.only = message(values)
        case .except(let values):
          $0.except = message(values)
      }
      if let condition = self.condition {
        $0.condition = condition.message
      }
      $0.usesCondition = self.usesCondition
    }
  }
}

nonisolated extension FilterCondition {

  private static let messages: [(Comparison, ProtoView.Condition.Comparison)] = [
    (.equal, .equal), (.notEqual, .notEqual), (.greater, .greater), (.less, .less),
    (.between, .between), (.isText, .isText), (.isNotText, .isNotText), (.contains, .contains),
    (.doesNotContain, .doesNotContain), (.startsWith, .startsWith), (.endsWith, .endsWith),
    (.isBlank, .isBlank), (.isNotBlank, .isNotBlank)
  ]

  /// Returns nil for a condition that this version of the app does not know.
  fileprivate init?(_ message: ProtoView.Condition) {
    let operands = message.operands.compactMap { FilterValue($0) }
    guard let entry = FilterCondition.messages.first(where: { $0.1 == message.comparison }),
          operands.count == entry.0.operandCount else {
      return nil
    }
    self.init(entry.0)
    self.operands = operands
  }

  fileprivate var message: ProtoView.Condition {
    return .with {
      $0.comparison = FilterCondition.messages.first { $0.0 == self.comparison }?.1 ?? .unspecified
      $0.operands = self.operands.map(\.message)
    }
  }
}

nonisolated extension FilterValue {

  fileprivate init?(_ message: ProtoView.Value) {
    switch message.content {
      case .kind(.blank):
        self = .blank
      case .kind(.error):
        self = .error
      case .kind(.other):
        self = .other
      case .number(let number):
        self = FilterValue(number: number)
      case .date(let text):
        guard let date = CellDate(text: text) else {
          return nil
        }
        self = FilterValue(day: date)
      case .text(let text):
        self = FilterValue(text: text)
      case .boolean(let value):
        self = .boolean(value)
      case .kind, nil:
        return nil
    }
  }

  fileprivate var message: ProtoView.Value {
    return .with {
      switch self {
        case .number(let number):
          $0.number = number
        case .date(let date):
          $0.date = date.text
        case .text(let text):
          $0.text = text
        case .boolean(let value):
          $0.boolean = value
        case .other:
          $0.kind = .other
        case .error:
          $0.kind = .error
        case .blank:
          $0.kind = .blank
      }
    }
  }
}

// MARK: - Results

nonisolated extension SheetResults {

  init(_ message: ProtoResults) {
    for cell in message.cells {
      let pos = CellPosition(column: Int(cell.column), row: Int(cell.row))
      switch cell.outcome {
        case .value(let text):
          self.cells[pos] = .value(text)
        case .error(let text):
          self.cells[pos] = .error(text)
        case nil:
          break
      }
    }
  }

  var message: ProtoResults {
    return .with {
      $0.cells = self.cells.sorted { $0.key < $1.key }.map { pos, result in
        .with {
          $0.column = UInt32(pos.column)
          $0.row = UInt32(pos.row)
          switch result {
            case .value(let text):
              $0.outcome = .value(text)
            case .error(let text):
              $0.outcome = .error(text)
          }
        }
      }
    }
  }
}
