//
//  CellEditingTests.swift
//  LispSheetsTests
//

import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import LispSheets

/// Tests of the state while the user types into a cell
@MainActor
struct CellEditingTests {
  private let first = CellInput.Target(sheet: SheetID(), position: CellPosition(column: 1, row: 2))
  private let second = CellInput.Target(sheet: SheetID(), position: CellPosition(column: 0, row: 0))

  @Test func draftStaysWithItsCell() {
    let input = CellInput()
    input.type("1", into: self.first)
    input.error = "Wrong"
    input.type("12", into: self.second)
    #expect(input.draft == "12")
    #expect(input.target == self.first)
    #expect(input.error == nil)
    input.reset()
    #expect(input.draft == nil)
    #expect(input.target == nil)
    input.type("2", into: self.second)
    #expect(input.target == self.second)
  }

  @Test func straightensQuotesInFormulas() {
    let input = CellInput()
    input.type("=f(\u{201C}a\u{201D})", into: self.first)
    #expect(input.draft == "=f(\"a\")")
  }

  @Test(arguments: [("12", true), ("Text", true), ("", true), ("=A1", false), ("@=A1", false),
                    ("@(1 2)", false)])
  func arrowsEndInputThatReplaces(_ text: String, _ expected: Bool) {
    let input = CellInput()
    input.type(text, into: self.first)
    #expect(!input.arrowsEndInput)
    input.isReplacing = true
    #expect(input.arrowsEndInput == expected)
    input.reset()
    #expect(!input.arrowsEndInput)
  }

  // MARK: - References

  private let clicked = GridSelection(CellPosition(column: 1, row: 1))

  /// Inserts a reference into what was typed. Returns false if there is no place for it.
  private func insert(_ name: String, into input: CellInput) throws -> Bool {
    let formula = try #require(FormulaText(input.draft ?? "", sheet: "Main"))
    return input.insert(name, to: self.clicked, of: self.first.sheet, into: formula,
                        for: self.first)
  }

  @Test func replacesInsertedReference() throws {
    let input = CellInput()
    input.type("=A1*", into: self.first)
    #expect(try self.insert("B2", into: input))
    #expect(input.draft == "=A1 * B2")
    #expect(input.cursor == NSRange(location: 8, length: 0))
    #expect(try self.insert("B2:B9", into: input))
    #expect(input.draft == "=A1 * B2:B9")
    #expect(input.inserted?.range == NSRange(location: 6, length: 5))
    // Typing keeps the reference
    input.type("=A1 * B2:B9 ", into: self.first)
    #expect(input.inserted == nil)
    #expect(try !self.insert("C3", into: input))
    #expect(input.draft == "=A1 * B2:B9 ")
  }

  @Test func insertsAtCursor() throws {
    let input = CellInput()
    input.type("=f(, 1)", into: self.first)
    #expect(try !self.insert("B2", into: input))
    input.moveCursor(to: NSRange(location: 3, length: 0))
    #expect(try self.insert("B2", into: input))
    #expect(input.draft == "=f(B2, 1)")
    input.moveCursor(to: NSRange(location: 9, length: 0))
    #expect(input.inserted == nil)
  }

  @Test func togglesDollarsOfInsertedReference() throws {
    let input = CellInput()
    input.type("=", into: self.first)
    #expect(try self.insert("B2", into: input))
    input.toggleDollars(in: try #require(FormulaText("=B2", sheet: "Main")), for: self.first)
    #expect(input.draft == "=$B$2")
    // It is still the one that another click replaces
    #expect(try self.insert("C3", into: input))
    #expect(input.draft == "=C3")
  }

  @Test func keepsOpenedFormula() throws {
    let input = CellInput()
    input.moveCursor(to: NSRange(location: 3, length: 0), afterTyping: true)
    input.keep("=f(, 1)", of: self.first)
    #expect(input.draft == "=f(, 1)")
    #expect(input.target == self.first)
    #expect(input.cursor == NSRange(location: 3, length: 0))
    #expect(input.choosesCells)
    #expect(try self.insert("Data.B2", into: input))
    #expect(input.draft == "=f(Data.B2, 1)")
    // What the user has typed stays as it is
    input.keep("=1", of: self.second)
    #expect(input.draft == "=f(Data.B2, 1)")
    #expect(input.target == self.first)
    #expect(input.inserted != nil)
  }

  @Test(arguments: [("=", true), ("=A1 + ", true), ("=A1 + A2", true), ("@", true),
                    ("@=(+ 1", true), ("@(1 2", true), ("", false), ("12", false), ("Text", false),
                    ("'=A1", false)])
  func knowsWhetherFormulaIsTyped(_ text: String, _ isFormula: Bool) {
    let input = CellInput()
    #expect(!input.isTypingFormula)
    input.type(text, into: self.first)
    #expect(input.isTypingFormula == isFormula)
    input.reset()
    #expect(!input.isTypingFormula)
  }

  /// Everything else is always complete, so that commands can finish the input.
  @Test(arguments: ["", " ", "12", "1 +", "Text (", "'=A1 +", "\"", "#", "#date[", "-", "/"])
  func otherInputIsComplete(_ text: String) {
    #expect(!CellContent.isExpression(text))
    #expect(throws: Never.self) {
      try CellContent(input: text)
    }
  }

  @Test(arguments: [("=", true), ("=A1 + ", true), ("@=(+ 1 2)", true), ("", false), ("12", false),
                    ("Text", false), ("@(1 2)", false), ("'=A1", false)])
  func formulasHaveNoStyle(_ text: String, _ isFormula: Bool) {
    var style = CellStyle()
    style.size = 20
    style.bold = true
    style.align = .right
    style.wrap = true
    style.background = StyleColor(red: 255, green: 0, blue: 0)
    #expect(CellEditor.style(for: text, in: style) == (isFormula ? CellStyle() : style))
  }

  @Test func arrowsChooseCellsWhileTyping() {
    let input = CellInput()
    input.type("=A1 + ", into: self.first)
    #expect(input.choosesCells)
    input.moveCursor(to: NSRange(location: 3, length: 0))
    #expect(!input.choosesCells)
    input.toggleArrows()
    #expect(input.choosesCells)
    input.beginMovingCursor()
    #expect(!input.choosesCells)
  }
}

/// Tests of the size of the text field on top of a cell
struct CellEditorLayoutTests {
  private let cell = CGSize(width: 80, height: 24)

  /// Measures a text in one line of the given length and the height 16. It can break anywhere.
  private func layout(_ length: CGFloat,
                      room: CGSize = CGSize(width: 300, height: 200),
                      wraps: Bool = false,
                      _ alignment: CellStyle.VerticalAlignment? = nil) -> CellEditorLayout {
    return CellEditorLayout(cell: self.cell, room: room, wraps: wraps,
                            alignment: alignment) { width in
      let lines = max(1, (length / width).rounded(.up))
      return CGSize(width: min(length, width), height: 16 * lines)
    }
  }

  @Test func shortTextFitsIntoCell() {
    #expect(self.layout(20).size == self.cell)
  }

  @Test func growsToTheRight() {
    let layout = self.layout(150)
    #expect(layout.size == CGSize(width: 150 + 2 * CellText.padding + CellEditorLayout.slack,
                                  height: 24))
  }

  @Test func growsDownwardsAtTheEdge() {
    let layout = self.layout(700)
    #expect(layout.size == CGSize(width: 300, height: 48 + CellText.rowMargin))
    #expect(layout.inset == CellText.rowMargin / 2)
  }

  @Test func growsAwayFromTheAlignedSide() {
    func layout(_ length: CGFloat, _ alignment: HorizontalAlignment) -> CellEditorLayout {
      return CellEditorLayout(cell: self.cell, room: CGSize(width: 180, height: 200),
                              roomBefore: 100, horizontal: alignment) { width in
        CGSize(width: min(length, width), height: 16 * max(1, (length / width).rounded(.up)))
      }
    }
    let extra = 2 * CellText.padding + CellEditorLayout.slack
    #expect(layout(20, .trailing).offset == 0)
    #expect(layout(100, .trailing).size.width == 100 + extra)
    #expect(layout(100, .trailing).offset == 80 - 100 - extra)
    #expect(layout(1000, .trailing).size.width == 180)
    #expect(layout(1000, .trailing).offset == -100)
    #expect(layout(100, .center).offset == (80 - 100 - extra) / 2)
    #expect(layout(1000, .center).size.width == 280)
    #expect(layout(1000, .center).offset == -100)
  }

  @Test func growsDownwardsWithWrapping() {
    #expect(self.layout(150, wraps: true).size ==
              CGSize(width: 80, height: 48 + CellText.rowMargin))
  }

  @Test func isNotSmallerThanTheCell() {
    // The cell is only partly visible
    #expect(self.layout(500, room: CGSize(width: 30, height: 10)).size == self.cell)
  }

  @Test func alignsVertically() {
    #expect(self.layout(20).inset == 4)
    #expect(self.layout(20, .top).inset == 0)
    #expect(self.layout(20, .bottom).inset == 8)
  }
}

/// Tests of text with several lines
@MainActor
struct CellTextTests {

  @Test func splitsLines() {
    #expect(CellText.lines(of: "One") == nil)
    #expect(CellText.lines(of: "One\nTwo\r\n\n") == ["One", "Two", "", ""])
  }

  @Test func measuresAllLines() {
    func text(_ text: String, wrap: Bool = false) -> CellText {
      return CellText(CellState(text: text), style: CellStyle(wrap: wrap), locale: nil)
    }
    let line = text("Longer").height(inWidth: 200)
    #expect(text("Longer\nX").height(inWidth: 200) > line)
    #expect(text("Longer\nX").height(inWidth: 200) ==
              text("Longer\nX", wrap: true).height(inWidth: 200))
    #expect(text("Longer\n").height(inWidth: 200) == text("Longer\nX").height(inWidth: 200))
    #expect(text("X\nLonger").width == text("Longer").width)
  }

  @Test func alignsLikeTheValue() {
    let number = CellState(value: .integer(1))
    #expect(CellText.alignment(of: nil, CellStyle()) == .leading)
    #expect(CellText.alignment(of: number, CellStyle()) == .trailing)
    #expect(CellText.alignment(of: number, CellStyle(align: .center)) == .center)
    #expect(CellText.alignment(of: CellState(boolean: true), CellStyle()) == .center)
  }
}
