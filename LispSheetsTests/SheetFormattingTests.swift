//
//  SheetFormattingTests.swift
//  LispSheetsTests
//

import Foundation
import LispKitCS
import Testing
@testable import LispSheets

struct SheetFormattingTests {

  private let red = StyleColor(red: 255, green: 0, blue: 0)
  private let blue = StyleColor(red: 0, green: 0, blue: 255)

  private func position(_ name: String) throws -> CellPosition {
    return try #require(CellPosition(name))
  }

  private func area(_ name: String) throws -> StyleArea {
    let area = try #require(CellArea(name))
    return StyleArea(columns: area.columns, rows: area.rows)
  }

  private func style(_ name: String,
                     _ sheet: WorkbookSheet,
                     _ workbookStyle: CellStyle = CellStyle()) throws -> CellStyle {
    return sheet.effectiveStyle(at: try self.position(name), workbookStyle: workbookStyle)
  }

  // MARK: - Styles

  @Test func changesTheStylesOfCells() throws {
    var sheet = WorkbookSheet(name: "Data")
    sheet.cells[try self.position("A1")] = Cell(style: CellStyle(italic: true))
    try sheet.changeStyles(in: self.area("A1:B2")) { $0.bold = true }
    #expect(sheet.cells.count == 4)
    #expect(try self.style("A1", sheet) == CellStyle(bold: true, italic: true))
    // Cells without a style and content are not stored
    try sheet.changeStyles(in: self.area("A1:B2")) { $0.bold = nil }
    #expect(sheet.cells.count == 1)
  }

  @Test func insertedRowsLookLikeTheSourceRow() throws {
    var sheet = WorkbookSheet(name: "Data")
    sheet.changeStyles(in: StyleArea(columns: 0...0, rows: nil)) { $0.background = self.blue }
    sheet.changeStyles(in: StyleArea(columns: nil, rows: 1...1)) { $0.background = self.red }
    try sheet.changeStyles(in: self.area("C2:C2")) { $0.bold = true }
    sheet.cells[try self.position("C2")]?.content = try CellContent(input: "7")
    sheet.layout.rowHeights[1] = 50
    let row = try ["A2", "B2", "C2"].map { try self.style($0, sheet) }
    let next = try ["A3", "B3", "C3"].map { try self.style($0, sheet) }
    // Above the source, which moves down
    var above = sheet
    above.apply(.insertRows(at: 1, count: 2), likeIndex: 1)
    for index in 2...4 {
      #expect(try ["A", "B", "C"].map { try self.style("\($0)\(index)", above) } == row)
      #expect(above.layout.rowHeights[index - 1] == 50)
    }
    #expect(try ["A5", "B5", "C5"].map { try self.style($0, above) } == next)
    #expect(try above.cells[self.position("C2")]?.content == nil)
    #expect(try above.cells[self.position("C4")]?.content != nil)
    // Below it
    var below = sheet
    below.apply(.insertRows(at: 2, count: 1), likeIndex: 1)
    #expect(try ["A3", "B3", "C3"].map { try self.style($0, below) } == row)
    #expect(try ["A4", "B4", "C4"].map { try self.style($0, below) } == next)
    #expect(try below.cells[self.position("C3")]?.content == nil)
    // Programs insert rows without a format
    var plain = sheet
    plain.apply(.insertRows(at: 2, count: 1))
    #expect(try ["A3", "B3", "C3"].map { try self.style($0, plain) } == next)
    #expect(plain.layout.rowHeights[2] == nil)
  }

  @Test func insertedColumnsLookLikeTheSourceColumn() throws {
    var sheet = WorkbookSheet(name: "Data")
    sheet.changeStyles(in: StyleArea(columns: 1...1, rows: nil)) { $0.background = self.blue }
    try sheet.changeStyles(in: self.area("B3:B3")) { $0.italic = true }
    sheet.layout.columnWidths[1] = 200
    sheet.layout.hiddenColumns.insert(1...1)
    for index in [1, 2] {
      var changed = sheet
      changed.apply(.insertColumns(at: index, count: 1), likeIndex: 1)
      for name in ["B", "C"] {
        #expect(try self.style("\(name)1", changed) == CellStyle(background: self.blue))
        #expect(try self.style("\(name)3", changed) ==
                  CellStyle(italic: true, background: self.blue))
      }
      #expect(try self.style("D1", changed) == CellStyle())
      #expect(changed.layout.columnWidths == [1: 200, 2: 200])
      // The new one is visible
      #expect(!changed.layout.hiddenColumns.contains(index))
    }
  }

  @Test func insertedRowsContinueBorders() throws {
    let line = CellBorders.Edge(color: nil, width: 1)
    func border(_ side: CellBorders.Side, _ name: String, _ sheet: WorkbookSheet) throws
        -> CellBorders.Edge? {
      return sheet.border(side, at: try self.position(name), workbookStyle: CellStyle())
    }
    var sheet = WorkbookSheet(name: "Data")
    try sheet.setBorders([.top, .left], line, in: self.area("B2:B2"), workbookStyle: CellStyle())
    // The line above the source is not repeated below it
    var below = sheet
    below.apply(.insertRows(at: 2, count: 1), likeIndex: 1)
    #expect(try border(.top, "B2", below) == line && border(.top, "B3", below) == nil)
    #expect(try border(.bottom, "B3", below) == nil && border(.left, "B3", below) == line)
    // In a grid, all lines continue
    try sheet.setBorders(.all, line, in: self.area("B2:C4"), workbookStyle: CellStyle())
    sheet.apply(.insertRows(at: 2, count: 2), likeIndex: 1)
    for row in 2...6 {
      for side in CellBorders.Side.allCases {
        #expect(try border(side, "B\(row)", sheet) == line)
      }
    }
  }

  @Test func theLastChangeWinsWhereAColumnCrossesARow() throws {
    var sheet = WorkbookSheet(name: "Data")
    sheet.changeStyles(in: StyleArea(columns: nil, rows: 1...1)) {
      $0.background = self.blue
      $0.bold = true
    }
    sheet.changeStyles(in: StyleArea(columns: 2...2, rows: nil)) { $0.background = self.red }
    #expect(try self.style("C2", sheet) == CellStyle(bold: true, background: self.red))
    #expect(try self.style("C3", sheet).background == self.red)
    #expect(try self.style("D2", sheet).background == self.blue)
    // Only the property that has changed belongs to the cell
    #expect(sheet.cells == [try self.position("C2"): Cell(style: CellStyle(background: self.red))])
    sheet.changeStyles(in: StyleArea(columns: nil, rows: 1...1)) { $0.background = self.blue }
    #expect(try self.style("C2", sheet).background == self.blue)
  }

  @Test func defaultsReplaceMoreSpecificStyles() throws {
    var sheet = WorkbookSheet(name: "Data")
    try sheet.changeStyles(in: self.area("B2:B2")) { $0.color = self.blue }
    sheet.changeStyles(in: StyleArea(columns: 1...1, rows: nil)) {
      $0.color = self.red
      $0.bold = true
    }
    // The cell gets the property that it does not have from its column
    #expect(sheet.cells[try self.position("B2")]?.style == CellStyle(color: self.red))
    #expect(try self.style("B2", sheet) == CellStyle(bold: true, color: self.red))
    sheet.changeStyles(in: StyleArea(columns: nil, rows: nil)) { $0.color = self.blue }
    #expect(sheet.styles.sheet == CellStyle(color: self.blue))
    #expect(try self.style("B2", sheet) == CellStyle(bold: true, color: self.blue))
    sheet.changeStyles(in: StyleArea(columns: nil, rows: nil)) { $0 = CellStyle() }
    #expect(sheet.cells.isEmpty && sheet.styles == SheetStyles())
  }

  @Test func findsTheStylesOfAnArea() throws {
    var sheet = WorkbookSheet(name: "Data")
    let column = StyleArea(columns: 0...0, rows: nil)
    #expect(sheet.effectiveStyles(in: column, workbookStyle: CellStyle(size: 12)) ==
              [CellStyle(size: 12)])
    try sheet.changeStyles(in: self.area("A1:A3")) { $0.bold = true }
    #expect(sheet.effectiveStyles(in: column, workbookStyle: CellStyle()) ==
              [CellStyle(), CellStyle(bold: true)])
    // All of these cells have a style themselves, so the default is not visible
    #expect(try sheet.effectiveStyles(in: self.area("A1:A3"), workbookStyle: CellStyle()) ==
              [CellStyle(bold: true)])
    #expect(try sheet.effectiveStyles(in: self.area("A1:A4"), workbookStyle: CellStyle()) ==
              [CellStyle(), CellStyle(bold: true)])
    sheet.changeStyles(in: StyleArea(columns: 1...1, rows: nil)) { $0.italic = true }
    #expect(try sheet.effectiveStyles(in: self.area("B1:C1"), workbookStyle: CellStyle()) ==
              [CellStyle(), CellStyle(italic: true)])
  }

  // MARK: - Resetting styles

  /// A style with a visible value for every property
  private var colorful: CellStyle {
    return CellStyle(font: "Menlo", size: 20, bold: true, italic: true, underline: true,
                     strikethrough: true, color: self.blue, background: self.red, align: .right,
                     valign: .top, wrap: true, format: ValueFormat(.percent))
  }

  private let columnA = StyleArea(columns: 0...0, rows: nil)
  private let rowTwo = StyleArea(columns: nil, rows: 1...1)
  private let everything = StyleArea(columns: nil, rows: nil)

  private func reset(_ properties: StyleProperties,
                     _ area: StyleArea,
                     _ sheet: inout WorkbookSheet,
                     _ workbookStyle: CellStyle = CellStyle()) {
    sheet.resetStyles(properties, in: area, workbookStyle: workbookStyle)
  }

  /// Does the cell look as if there were no styles?
  private func isPlain(_ name: String,
                       _ sheet: WorkbookSheet,
                       _ workbookStyle: CellStyle = CellStyle()) throws -> Bool {
    return try self.style(name, sheet, workbookStyle).visibleProperties.isEmpty &&
      self.borders(name, sheet, workbookStyle) == ""
  }

  @Test func cellsCanLoseTheColorOfTheirColumn() throws {
    var sheet = WorkbookSheet(name: "Data")
    sheet.changeStyles(in: self.columnA) { $0.background = self.red }
    self.reset(.background, try self.area("A1:A1"), &sheet)
    #expect(try self.style("A1", sheet) == CellStyle())
    #expect(try self.style("A2", sheet).background == self.red)
    #expect(sheet.effectiveStyles(in: self.columnA, workbookStyle: CellStyle()) ==
              [CellStyle(), CellStyle(background: self.red)])
    // The last change wins
    sheet.changeStyles(in: self.columnA) { $0.background = self.blue }
    #expect(try self.style("A1", sheet).background == self.blue)
    #expect(sheet.cells[try self.position("A1")]?.style == CellStyle(background: self.blue))
  }

  @Test func everyPropertyCanBeReset() throws {
    let properties = (0..<12).map { StyleProperties(rawValue: 1 << $0) }
    #expect(properties.reduce(into: StyleProperties()) { $0.formUnion($1) } == .all)
    #expect(self.colorful.visibleProperties == .all)
    for property in properties {
      var sheet = WorkbookSheet(name: "Data")
      sheet.changeStyles(in: self.columnA) { $0 = self.colorful }
      self.reset(property, try self.area("A1:A1"), &sheet)
      let style = try self.style("A1", sheet)
      #expect(style.visibleProperties == StyleProperties.all.subtracting(property))
      #expect(style.automatic.isEmpty)
      #expect(sheet.cells[try self.position("A1")]?.style?.ownProperties == property)
    }
  }

  @Test func resettingRowsColumnsAndTheSheet() throws {
    // A row hides the columns that it crosses
    var sheet = WorkbookSheet(name: "Data")
    sheet.changeStyles(in: self.columnA) { $0.background = self.red }
    self.reset(.background, self.rowTwo, &sheet)
    #expect(try self.style("A2", sheet) == CellStyle())
    #expect(try self.style("A3", sheet).background == self.red)
    sheet.changeStyles(in: self.columnA) { $0.background = self.blue }
    #expect(try self.style("A2", sheet).background == self.blue)
    #expect(try self.style("B2", sheet) == CellStyle())
    // A column crosses a formatted row, and has a cell with a color
    sheet = WorkbookSheet(name: "Data")
    sheet.changeStyles(in: self.rowTwo) { $0.background = self.red }
    try sheet.changeStyles(in: self.area("A5:B5")) { $0.background = self.blue }
    self.reset(.background, self.columnA, &sheet)
    for name in ["A1", "A2", "A5"] {
      #expect(try self.style(name, sheet) == CellStyle())
    }
    #expect(try self.style("B2", sheet).background == self.red)
    #expect(try self.style("B5", sheet).background == self.blue)
    #expect(sheet.styles.columns.isEmpty)
    #expect(sheet.cells[try self.position("A5")] == nil)
    // The style of the sheet, and that of the workbook
    sheet = WorkbookSheet(name: "Data")
    let workbookStyle = CellStyle(background: self.blue)
    sheet.changeStyles(in: self.everything) { $0.color = self.red }
    self.reset([.color, .background], self.columnA, &sheet, workbookStyle)
    #expect(try self.style("A1", sheet, workbookStyle) == CellStyle())
    #expect(try self.style("B1", sheet, workbookStyle) ==
              CellStyle(color: self.red, background: self.blue))
    self.reset([.color, .background], self.everything, &sheet, workbookStyle)
    #expect(try self.style("B1", sheet, workbookStyle) == CellStyle())
    #expect(sheet.styles.columns.isEmpty)
    #expect(sheet.styles.sheet.ownProperties == .background)
  }

  @Test func resetCellsAreOnlyStoredOverDefaults() throws {
    var sheet = WorkbookSheet(name: "Data")
    for area in [try self.area("A1:B2"), self.columnA, self.rowTwo, self.everything] {
      sheet.changeStyles(in: area) { $0 = self.colorful }
      self.reset(.all, area, &sheet)
      #expect(sheet.cells.isEmpty && sheet.styles == SheetStyles())
      sheet.clearStyles(in: area, workbookStyle: CellStyle())
      #expect(sheet.cells.isEmpty && sheet.styles == SheetStyles())
    }
    // A default that looks like the automatic one is not hidden
    sheet.styles.sheet = CellStyle(bold: false, valign: .middle)
    self.reset(.all, try self.area("A1:A1"), &sheet)
    #expect(sheet.cells.isEmpty)
  }

  @Test func clearingFormatsGivesPlainCells() throws {
    var style = self.colorful
    style.borders = CellBorders(top: CellBorders.Edge(), left: CellBorders.Edge(),
                                bottom: CellBorders.Edge(), right: CellBorders.Edge())
    let areas = [("A2", try self.area("A2:A2")), ("A2", self.columnA), ("A2", self.rowTwo),
                 ("A2", self.everything)]
    for (name, area) in areas {
      for formatted in [self.columnA, self.rowTwo, self.everything] {
        var sheet = WorkbookSheet(name: "Data")
        sheet.changeStyles(in: formatted) { $0 = style }
        sheet.clearStyles(in: area, workbookStyle: CellStyle())
        #expect(try self.isPlain(name, sheet))
      }
      var sheet = WorkbookSheet(name: "Data")
      sheet.clearStyles(in: area, workbookStyle: style)
      #expect(try self.isPlain(name, sheet, style))
    }
    // The other cells of the column keep their style
    var sheet = WorkbookSheet(name: "Data")
    sheet.changeStyles(in: self.columnA) { $0 = style }
    try sheet.clearStyles(in: self.area("A2:A2"), workbookStyle: CellStyle())
    #expect(try self.style("A4", sheet) == style)
  }

  // MARK: - Borders

  /// The sides at which there is a border: `t`, `l`, `b` and `r`
  private func borders(_ name: String,
                       _ sheet: WorkbookSheet,
                       _ workbookStyle: CellStyle = CellStyle()) throws -> String {
    let pos = try self.position(name)
    return zip(CellBorders.Side.allCases, ["t", "l", "b", "r"]).filter {
      sheet.border($0.0, at: pos, workbookStyle: workbookStyle) != nil
    }.map(\.1).joined()
  }

  private func setBorders(_ edges: BorderEdges,
                          _ edge: CellBorders.Edge?,
                          _ area: StyleArea,
                          _ sheet: inout WorkbookSheet,
                          _ workbookStyle: CellStyle = CellStyle()) {
    sheet.setBorders(edges, edge, in: area, workbookStyle: workbookStyle)
  }

  @Test func setsBordersOfAnArea() throws {
    var sheet = WorkbookSheet(name: "Data")
    self.setBorders(.outside, CellBorders.Edge(), try self.area("B2:C3"), &sheet)
    #expect(try self.borders("B2", sheet) == "tl" && self.borders("C2", sheet) == "tr")
    #expect(try self.borders("B3", sheet) == "lb" && self.borders("C3", sheet) == "br")
    self.setBorders(.all, CellBorders.Edge(), try self.area("B2:C3"), &sheet)
    for name in ["B2", "C2", "B3", "C3"] {
      #expect(try self.borders(name, sheet) == "tlbr")
    }
    // The neighbors share an edge
    #expect(try self.borders("A2", sheet) == "r" && self.borders("B4", sheet) == "t")
    #expect(try self.borders("A1", sheet) == "")
    self.setBorders(.all, nil, try self.area("B2:C3"), &sheet)
    #expect(sheet.cells.isEmpty)
  }

  @Test func neighborsShareABorder() throws {
    let (thin, thick) = (CellBorders.Edge(color: self.red), CellBorders.Edge(width: 3))
    let (b2, c2) = (try self.position("B2"), try self.position("C2"))
    var sheet = WorkbookSheet(name: "Data")
    func edges() -> [CellBorders.Edge?] {
      return [sheet.effectiveStyle(at: b2, workbookStyle: CellStyle()).borders?.right,
              sheet.effectiveStyle(at: c2, workbookStyle: CellStyle()).borders?.left,
              sheet.border(.right, at: b2, workbookStyle: CellStyle()),
              sheet.border(.left, at: c2, workbookStyle: CellStyle())]
    }
    self.setBorders(.right, thick, try self.area("B2:B2"), &sheet)
    #expect(edges() == [thick, thick, thick, thick])
    self.setBorders(.left, thin, try self.area("C2:C2"), &sheet)
    #expect(edges() == [thin, thin, thin, thin])
    // As programs do it
    try sheet.changeStyles(in: self.area("B2:B2")) { $0.borders = CellBorders(right: thick) }
    #expect(edges() == [thick, thick, thick, thick])
    sheet.changeStyles(in: StyleArea(columns: 2...2, rows: nil)) { $0.setBorder(thin, .left) }
    #expect(edges() == [thin, thin, thin, thin])
    #expect(sheet.styles.columns[1]?.borders == CellBorders(right: thin))
    self.setBorders(.right, nil, StyleArea(columns: 1...1, rows: nil), &sheet)
    #expect(edges() == [nil, nil, nil, nil])
  }

  @Test func rowsShareABorder() throws {
    let (thin, thick) = (CellBorders.Edge(), CellBorders.Edge(width: 3))
    var sheet = WorkbookSheet(name: "Data")
    self.setBorders(.bottom, thick, StyleArea(columns: nil, rows: 1...1), &sheet)
    self.setBorders(.top, thin, StyleArea(columns: nil, rows: 2...2), &sheet)
    #expect(sheet.border(.bottom, at: try self.position("D2"), workbookStyle: CellStyle()) == thin)
    #expect(try self.borders("D3", sheet) == "t")
    // All cells of a row have both sides of its vertical edges
    sheet.changeStyles(in: StyleArea(columns: nil, rows: 5...5)) { $0.setBorder(thick, .left) }
    #expect(sheet.styles.rows[5]?.borders == CellBorders(left: thick, right: thick))
  }

  @Test func removesTheBordersOfNeighbors() throws {
    var sheet = WorkbookSheet(name: "Data")
    self.setBorders(.all, CellBorders.Edge(), try self.area("A1:C3"), &sheet)
    self.setBorders(.all, nil, try self.area("B2:B2"), &sheet)
    #expect(try self.borders("B2", sheet) == "")
    #expect(try self.borders("B1", sheet) == "tlr" && self.borders("A2", sheet) == "tlb")
    #expect(try self.borders("C2", sheet) == "tbr" && self.borders("B3", sheet) == "lbr")
  }

  @Test func removedBordersHideDefaults() throws {
    // Only one side of each edge, unlike in the styles that the app creates
    let workbookStyle = CellStyle(borders: CellBorders(bottom: CellBorders.Edge()))
    var sheet = WorkbookSheet(name: "Data")
    let columns = StyleArea(columns: 1...2, rows: nil)
    #expect(try self.borders("B5", sheet, workbookStyle) == "tb")
    self.setBorders(.all, CellBorders.Edge(), columns, &sheet, workbookStyle)
    #expect(try self.borders("B5", sheet, workbookStyle) == "tlbr")
    self.setBorders(.all, nil, try self.area("B5:B5"), &sheet, workbookStyle)
    #expect(try self.borders("B5", sheet, workbookStyle) == "")
    #expect(try self.borders("B4", sheet, workbookStyle) == "tlr")
    #expect(try self.borders("B6", sheet, workbookStyle) == "lbr")
    self.setBorders(.all, nil, columns, &sheet, workbookStyle)
    #expect(try self.borders("B9", sheet, workbookStyle) == "")
    #expect(try self.borders("B5", sheet, workbookStyle) == "")
    #expect(try self.borders("D9", sheet, workbookStyle) == "tb")
  }

  @Test func bordersOfColumnsCrossRows() throws {
    var sheet = WorkbookSheet(name: "Data")
    self.setBorders(.all, CellBorders.Edge(), StyleArea(columns: nil, rows: 1...1), &sheet)
    #expect(try self.borders("B2", sheet) == "tlbr")
    self.setBorders(.all, nil, StyleArea(columns: 1...1, rows: nil), &sheet)
    #expect(try self.borders("B2", sheet) == "")
    #expect(try self.borders("A2", sheet) == "tlb" && self.borders("C2", sheet) == "tbr")
    #expect(try self.borders("B1", sheet) == "" && self.borders("B3", sheet) == "")
    #expect(try self.borders("C1", sheet) == "b" && self.borders("C3", sheet) == "t")
  }
}
