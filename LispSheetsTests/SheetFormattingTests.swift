//
//  SheetFormattingTests.swift
//  LispSheetsTests
//

import Foundation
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
