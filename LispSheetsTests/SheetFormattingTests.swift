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
    #expect(try sheet.effectiveStyles(in: self.area("A1:A4"), workbookStyle: CellStyle()).count == 2)
    sheet.changeStyles(in: StyleArea(columns: 1...1, rows: nil)) { $0.italic = true }
    #expect(try sheet.effectiveStyles(in: self.area("B1:C1"), workbookStyle: CellStyle()) ==
              [CellStyle(), CellStyle(italic: true)])
  }

  // MARK: - Borders

  /// The sides at which a cell shows a border: `t`, `l`, `b` and `r`
  private func borders(_ name: String,
                       _ sheet: WorkbookSheet,
                       _ workbookStyle: CellStyle = CellStyle()) throws -> String {
    let borders = try self.style(name, sheet, workbookStyle).borders
    return zip(CellBorders.Side.allCases, ["t", "l", "b", "r"]).filter {
      (borders?[$0.0]?.width ?? 0) > 0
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
    // Shared edges are drawn once
    self.setBorders(.all, CellBorders.Edge(width: 2), try self.area("B2:C3"), &sheet)
    #expect(try self.borders("B2", sheet) == "tlbr" && self.borders("C2", sheet) == "tbr")
    #expect(try self.borders("B3", sheet) == "lbr" && self.borders("C3", sheet) == "br")
    #expect(try self.borders("A2", sheet) == "" && self.borders("B4", sheet) == "")
  }

  @Test func removesTheBordersOfNeighbors() throws {
    var sheet = WorkbookSheet(name: "Data")
    self.setBorders(.all, CellBorders.Edge(), try self.area("A1:C3"), &sheet)
    self.setBorders(.all, nil, try self.area("B2:B2"), &sheet)
    #expect(try self.borders("B2", sheet) == "")
    // These cells had the common edges
    #expect(try self.borders("B1", sheet) == "tr" && self.borders("A2", sheet) == "lb")
    #expect(try self.borders("C2", sheet) == "br" && self.borders("B3", sheet) == "br")
    // The edge of B3 is above it and belongs to it
    self.setBorders(.top, CellBorders.Edge(), try self.area("B3:B3"), &sheet)
    self.setBorders(.bottom, nil, try self.area("B2:B2"), &sheet)
    #expect(try self.borders("B3", sheet) == "br")
  }

  @Test func removedBordersHideDefaults() throws {
    let workbookStyle = CellStyle(borders: CellBorders(bottom: CellBorders.Edge()))
    var sheet = WorkbookSheet(name: "Data")
    let columns = StyleArea(columns: 1...2, rows: nil)
    self.setBorders(.all, CellBorders.Edge(), columns, &sheet, workbookStyle)
    #expect(try self.borders("B5", sheet, workbookStyle) == "lbr")
    #expect(try self.borders("C5", sheet, workbookStyle) == "br")
    self.setBorders(.all, nil, try self.area("B5:B5"), &sheet, workbookStyle)
    #expect(try self.borders("B5", sheet, workbookStyle) == "")
    #expect(try self.borders("B4", sheet, workbookStyle) == "lr")
    #expect(try self.borders("B6", sheet, workbookStyle) == "lbr")
    self.setBorders(.all, nil, columns, &sheet, workbookStyle)
    #expect(try self.borders("B9", sheet, workbookStyle) == "")
    #expect(try self.borders("D9", sheet, workbookStyle) == "b")
  }

  @Test func bordersOfColumnsCrossRows() throws {
    var sheet = WorkbookSheet(name: "Data")
    self.setBorders(.all, CellBorders.Edge(), StyleArea(columns: nil, rows: 1...1), &sheet)
    #expect(try self.borders("B2", sheet) == "tbr")
    self.setBorders(.all, nil, StyleArea(columns: 1...1, rows: nil), &sheet)
    #expect(try self.borders("B2", sheet) == "")
    #expect(try self.borders("A2", sheet) == "tb" && self.borders("C2", sheet) == "tbr")
  }
}
