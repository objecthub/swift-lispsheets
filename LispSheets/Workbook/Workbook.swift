//
//  Workbook.swift
//  LispSheets
//

import Foundation
@preconcurrency import LispKitCS

///
/// The content of a workbook document: plain values without references into the interpreter.
/// `WorkbookBundle` reads and writes it.
///
/// Many of the types have a property `unknown`. It holds the content of the file which this
/// version of the app does not know, so that saving a document of a newer version loses
/// nothing.
///
nonisolated struct Workbook: Hashable, Sendable {

  /// The program that runs each time the workbook opens
  var initializer = WorkbookProgram(name: "Initializer")

  /// Programs that run only when other code loads them, e.g. with `(load "Rates")`
  var programs: [WorkbookProgram] = []

  /// Libraries that all code of the workbook can import
  var libraries: [WorkbookLibrary] = []

  /// The sheets in the order of the tabs
  var sheets: [WorkbookSheet] = []

  /// The names of the assets; their data stays in files
  var assets = AssetCatalog()

  var settings = WorkbookSettings()

  /// Parts of the document that could not be read. Their files are kept as they are when the
  /// workbook is saved. To replace such a part, remove it from this set.
  var damagedParts: Set<WorkbookBundle.Part> = []

  var unknown = JSONObject()

  subscript(sheet id: SheetID) -> WorkbookSheet? {
    return self.sheets.first { $0.id == id }
  }
}

// MARK: - Identifiers

///
/// Identifies a sheet, program, library or table for its whole life. Identifiers are part of
/// file names, so renaming a sheet changes no paths.
///
nonisolated protocol WorkbookIdentifier: Hashable, Sendable, CustomStringConvertible {
  static var prefix: String { get }
  var name: String { get }
  init(uncheckedName: String)
}

nonisolated extension WorkbookIdentifier {

  /// Creates a new identifier.
  init() {
    let hex = String(UInt32.random(in: .min ... .max), radix: 16)
    self.init(uncheckedName: "\(Self.prefix)-" + String(repeating: "0", count: 8 - hex.count) + hex)
  }

  /// Returns nil for names that cannot be used safely as the name of a file on all platforms.
  init?(_ name: String) {
    let isValid = name.utf8.allSatisfy {
      UInt8(ascii: "a")...UInt8(ascii: "z") ~= $0 || UInt8(ascii: "0")...UInt8(ascii: "9") ~= $0 ||
        $0 == UInt8(ascii: "-")
    }
    guard isValid && 1...64 ~= name.utf8.count else {
      return nil
    }
    self.init(uncheckedName: name)
  }

  var description: String {
    return self.name
  }
}

nonisolated struct SheetID: WorkbookIdentifier {
  static let prefix = "s"
  let name: String

  init(uncheckedName: String) {
    self.name = uncheckedName
  }
}

nonisolated struct ProgramID: WorkbookIdentifier {
  static let prefix = "p"
  let name: String

  init(uncheckedName: String) {
    self.name = uncheckedName
  }
}

nonisolated struct LibraryID: WorkbookIdentifier {
  static let prefix = "l"
  let name: String

  init(uncheckedName: String) {
    self.name = uncheckedName
  }
}

nonisolated struct TableID: WorkbookIdentifier {
  static let prefix = "t"
  let name: String

  init(uncheckedName: String) {
    self.name = uncheckedName
  }
}

// MARK: - Programs

nonisolated struct WorkbookProgram: Identifiable, Hashable, Sendable {
  let id: ProgramID

  /// Unique among the programs of the workbook
  var name: String
  var syntax: CSSyntax
  var source: String
  var unknown = JSONObject()

  init(id: ProgramID = ProgramID(), name: String, syntax: CSSyntax = .cs, source: String = "") {
    self.id = id
    self.name = name
    self.syntax = syntax
    self.source = source
  }
}

nonisolated struct WorkbookLibrary: Identifiable, Hashable, Sendable {
  let id: LibraryID

  /// `(define-library (budget tax) …)`; the name of the library is part of the source
  var source: String

  init(id: LibraryID = LibraryID(), source: String) {
    self.id = id
    self.source = source
  }
}

// MARK: - Sheets

nonisolated struct WorkbookSheet: Identifiable, Hashable, Sendable {
  let id: SheetID

  /// Unique among the sheets; formulas refer to it, e.g. `Data.A1`
  var name: String

  /// The cells that have content or a style
  var cells: [CellPosition: Cell] = [:]
  var layout = SheetLayout()
  var styles = SheetStyles()

  /// Runs as part of the sheet population process
  var initializer = WorkbookProgram(name: "Initializer")

  /// Has the procedure `populate` of the initializer run successfully?
  var isPopulated = false
  var tables: [TableDefinition] = []
  var unknown = JSONObject()

  init(id: SheetID = SheetID(), name: String) {
    self.id = id
    self.name = name
  }

  /// Returns how the cell at `pos` looks in a workbook with the given default style.
  func effectiveStyle(at pos: CellPosition, workbookStyle: CellStyle) -> CellStyle {
    var style = workbookStyle
    for other in [self.styles.sheet, self.styles.columns[pos.column], self.styles.rows[pos.row],
                  self.cells[pos]?.style] {
      if let other {
        style.merge(other)
      }
    }
    return style
  }
}

nonisolated struct SheetLayout: Hashable, Sendable {
  /// Widths of columns in points, for columns that do not have the default width
  var columnWidths: [Int: Double] = [:]
  var rowHeights: [Int: Double] = [:]
  var frozenColumns = 0
  var frozenRows = 0
  var unknown = JSONObject()
}

///
/// The default styles of a sheet, its columns and its rows
///
nonisolated struct SheetStyles: Hashable, Sendable {
  var sheet = CellStyle()
  var columns: [Int: CellStyle] = [:]
  var rows: [Int: CellStyle] = [:]
  var unknown = JSONObject()
}

nonisolated struct WorkbookSettings: Hashable, Sendable {

  nonisolated enum TableRefresh: String, Sendable {
    /// Tables are read again when their source changes
    case automatic
    /// Tables are read again only on request
    case manual
  }

  /// Identifier of the locale for formatting, e.g. `de_CH`; nil for the locale of the user
  var locale: String? = nil
  var style = CellStyle()
  var tableRefresh = TableRefresh.automatic
  var unknown = JSONObject()
}

// MARK: - Results

///
/// The last shown results of the formulas of a sheet. They are not part of the document, but
/// cached in it, so that it can be shown before its code runs.
///
nonisolated struct SheetResults: Hashable, Sendable {

  nonisolated enum Result: Hashable, Sendable {
    /// The text that the cell shows
    case value(String)
    case error(String)
  }

  var cells: [CellPosition: Result] = [:]
}
